import Foundation

/// Hand-written operator-precedence (Pratt-style) parser that evaluates as
/// it goes; there is no syntax tree. Binding powers are fixed, so the two
/// binary levels are folded into one loop (`parseExpr`) instead of one
/// recursive call per level, and the per-operator work lives in helpers
/// that do not recurse: that keeps the stack used per level of nesting
/// small (see README, "Stack use"). Lowest to highest binding:
///
/// 1. conversion: `<expr> in|to|as|-> <unit>` (whole expression only)
/// 2. `+` `-`
/// 3. `*` `/` `%` (modulo) `mod` `of` `off`, and implicit multiplication
/// 4. unary minus
/// 5. `^` (right-associative)
/// 6. postfix `!`, `%` (percent), `°`, and a unit after a value
///
/// Failure is a nil return, never a trap. When the failure is only that the
/// input stopped where an operand was expected ("2+", "(3*", "max(1,"), the
/// value of what came before is returned and `partial` is set.
struct Parser {
    private let toks: [Token]
    private let ev: Evaluator
    private var pos = 0
    /// An operand was wanted but the input had ended.
    private var failedAtEnd = false
    private var depth = 0
    /// Addresses below this are too close to the end of the thread's stack
    /// to recurse any further; 0 when the stack bounds are unknown.
    private let stackFloor: UInt
    /// Input was incomplete; the result covers the part that could be evaluated.
    private(set) var partial = false
    /// Number of operations, functions and conversions actually applied.
    /// A constant on its own is not one ("e-" computes nothing).
    private(set) var ops = 0
    /// A constant (pi, e) was read.
    private(set) var usedConstant = false

    /// Total nesting allowed: parentheses, function calls, prefix currency
    /// symbols and "^" chains all count, because each one is a level of
    /// recursion. The figure comes from measured stack use (see README,
    /// "Stack use"): the worst input at this depth must fit a 512 KB
    /// secondary-thread stack in a debug build with room to spare.
    static let maxDepth = 24

    /// Stack kept free below the deepest parser frame, for the arithmetic
    /// and the host's `RateProvider` calls made from it.
    private static let stackReserve: UInt = 48 * 1024

    init(tokens: [Token], evaluator: Evaluator) {
        self.toks = tokens
        self.ev = evaluator
        let thread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let size = UInt(pthread_get_stacksize_np(thread))
        self.stackFloor = (size > 0 && top > size) ? top - size + Parser.stackReserve : 0
    }

    /// Enters one level of recursion; false when the nesting limit is
    /// reached or the thread is nearly out of stack. Pair with `depth -= 1`.
    private mutating func descend() -> Bool {
        depth += 1
        guard depth <= Parser.maxDepth else { return false }
        var marker: UInt8 = 0
        let here = withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
        return here >= stackFloor
    }

    private enum BinaryOp {
        case add, sub, mul, div, mod, of, off, implicitMul
    }

    // MARK: Top level

    mutating func parseTop() -> Num? {
        guard var value = parseExpr() else { return nil }
        while pos < toks.count {
            guard isConversionKeyword(at: pos) else { return nil }
            pos += 1
            if pos >= toks.count {
                partial = true  // "5 km in"
                break
            }
            guard let (target, used) = sterling(at: pos, from: value) ?? unit(at: pos, attaching: false) else {
                // A unit name still being typed ("5 km in mil"): keep the value so far.
                if pos == toks.count - 1, case .word = toks[pos] {
                    partial = true
                    pos = toks.count
                    break
                }
                return nil
            }
            pos += used
            guard let converted = ev.convert(value, to: target) else { return nil }
            value = converted
            ops += 1
        }
        return value
    }

    private func isConversionKeyword(at index: Int) -> Bool {
        guard index < toks.count else { return false }
        switch toks[index] {
        case .arrow: return true
        case .word(let lower, _): return Vocab.isConversionKeyword(lower)
        default: return false
        }
    }

    // MARK: Binary operators

    private func binaryOp(at index: Int) -> (op: BinaryOp, additive: Bool, consumes: Bool)? {
        switch toks[index] {
        case .plus: return (.add, true, true)
        case .minus: return (.sub, true, true)
        case .star: return (.mul, false, true)
        case .slash: return (.div, false, true)
        case .percent: return (.mod, false, true)
        case .lparen: return (.implicitMul, false, false)
        case .word(let lower, _):
            switch lower {
            case "of": return (.of, false, true)
            case "off": return (.off, false, true)
            case "mod": return (.mod, false, true)
            default:
                if Vocab.isConversionKeyword(lower) { return nil }
                if Vocab.functions[lower] != nil || Vocab.constant(lower) != nil {
                    return (.implicitMul, false, false)
                }
                return nil
            }
        default:
            return nil
        }
    }

    /// Sums and products in one frame: `term` is the product being built,
    /// `sum` the terms already added up. (One frame instead of one per
    /// precedence level keeps the stack per nesting level small.)
    private mutating func parseExpr() -> Num? {
        guard var term = parseUnary() else { return nil }
        var sum: Num?
        var subtract = false  // the operator waiting between `sum` and `term`
        while pos < toks.count {
            guard let (op, additive, consumes) = binaryOp(at: pos) else { break }
            if consumes { pos += 1 }
            if additive {
                if let s = sum {
                    guard let r = apply(subtract ? .sub : .add, s, term, rhsStart: 0) else { return nil }
                    ops += 1
                    sum = r
                } else {
                    sum = term
                }
                subtract = op == .sub
                guard let next = parseUnary() else { return endPartial() ? sum : nil }
                term = next
            } else {
                let rhsStart = pos
                guard let rhs = parseUnary() else {
                    // "50% off", "20% of": a share of something that is not typed yet. The
                    // percentage alone (0.5) is not the answer on its way, so there is none.
                    if op == .of || op == .off { return nil }
                    if endPartial() { break }
                    return nil
                }
                guard let r = apply(op, term, rhs, rhsStart: rhsStart) else { return nil }
                ops += 1
                term = r
            }
        }
        guard let s = sum else { return term }
        guard let r = apply(subtract ? .sub : .add, s, term, rhsStart: 0) else { return nil }
        ops += 1
        return r
    }

    /// An operand was missing because the input ended: keep what there is.
    private mutating func endPartial() -> Bool {
        guard failedAtEnd else { return false }
        failedAtEnd = false
        partial = true
        pos = toks.count
        return true
    }

    /// Kept out of `parseExpr` so that its temporaries are not part of
    /// every recursive frame.
    private func apply(_ op: BinaryOp, _ lhs: Num, _ rhs: Num, rhsStart: Int) -> Num? {
        let result: Num?
        switch op {
        case .add: result = ev.add(lhs, rhs, subtract: false)
        case .sub: result = ev.add(lhs, rhs, subtract: true)
        case .mul, .implicitMul: result = ev.mul(lhs, rhs)
        case .of:
            // "20% of 150", "1/2 of 30", "0.5 of 30". A whole number is not
            // a share of anything ("7 of 9" is not 63).
            result = lhs.isPercent || lhs.d != lhs.d.rounded() ? ev.mul(lhs, rhs) : nil
        case .div:
            if lhs.unit == nil, let unit = rhs.unit, rhsStart < toks.count, case .number = toks[rhsStart] {
                // "1/2 cup", "3/4 in": a fraction of the unit. There are no
                // compound units, so this is the only reading with an answer.
                // "1/(2 cup)" keeps its parentheses and has none.
                var bare = rhs
                bare.unit = nil
                var q = ev.div(lhs, bare)
                q?.unit = unit
                result = q
            } else {
                result = ev.div(lhs, rhs)
            }
        case .mod: result = ev.mod(lhs, rhs)
        case .off:
            // "20% off 150" = 150 - 20% of 150.
            if lhs.isPercent, lhs.unit == nil, let cut = ev.mul(rhs, lhs) {
                result = ev.add(rhs, cut, subtract: true)
            } else {
                result = nil
            }
        }
        guard var r = result else { return nil }
        if op != .add && op != .sub { r.isPercent = false }
        return r
    }

    /// Signs, then an operand, then an optional "^" with its exponent.
    /// "^" binds tighter than the sign ("-2^2" is -4) and is
    /// right-associative: the exponent is another `parseUnary`, which is
    /// recursion and therefore counted.
    private mutating func parseUnary() -> Num? {
        var negative = false
        while pos < toks.count {
            if case .minus = toks[pos] {
                negative.toggle()
                pos += 1
            } else if case .plus = toks[pos] {
                pos += 1
            } else {
                break
            }
        }
        guard var value = parsePostfix() else { return nil }
        if pos < toks.count, case .caret = toks[pos] {
            pos += 1
            defer { depth -= 1 }
            guard descend() else { return nil }
            if let exponent = parseUnary() {
                guard let r = ev.pow(value, exponent) else { return nil }
                ops += 1
                value = r
            } else if !endPartial() {
                return nil
            }
        }
        return negative ? ev.negate(value) : value
    }

    // MARK: Postfix

    private enum PostfixStep {
        case applied, done, failed
    }

    private mutating func parsePostfix() -> Num? {
        guard var value = parsePrimary() else { return nil }
        while pos < toks.count {
            switch postfixStep(&value) {
            case .applied: continue
            case .done: return value
            case .failed: return nil
            }
        }
        return value
    }

    /// Applies the postfix operator or unit at `pos` to `value`, if there is one.
    private mutating func postfixStep(_ value: inout Num) -> PostfixStep {
        switch toks[pos] {
        case .bang:
            guard let r = ev.factorial(value) else { return .failed }
            value = r
            pos += 1
            ops += 1
        case .percent:
            guard percentIsPostfix(at: pos) else { return .done }
            guard let r = ev.percent(value) else { return .failed }
            value = r
            pos += 1
            ops += 1
        case .degree:
            if value.unit == nil, isTemperatureUnit(at: pos + 1) {
                pos += 1  // "72° F": the degree sign belongs to the unit
                return .applied
            }
            guard let r = ev.degrees(value) else { return .failed }
            value = r
            pos += 1
            ops += 1
        case .currency(let code):
            guard value.unit == nil, !value.isPercent else { return .done }
            value.unit = .currency(code)  // "100$"
            pos += 1
        case .word(let lower, _):
            if Vocab.isAngleWord(lower) {
                if value.unit == nil, isTemperatureUnit(at: pos + 1) {
                    pos += 1  // "20 degrees celsius"
                    return .applied
                }
                guard let r = ev.degrees(value) else { return .failed }
                value = r
                pos += 1
                ops += 1
                return .applied
            }
            guard value.unit == nil, !value.isPercent,
                  let (unit, used) = unit(at: pos, attaching: true) else { return .done }
            value.unit = unit
            pos += used
        default:
            return .done
        }
        return .applied
    }

    /// "%" is a percent sign unless something that starts an operand follows
    /// it, in which case it is the modulo operator: "150 + 20%" and
    /// "20% of 150" are percentages, "10 % 3" is 1.
    private func percentIsPostfix(at index: Int) -> Bool {
        let next = index + 1
        guard next < toks.count else { return true }
        switch toks[next] {
        case .number, .lparen, .currency: return false
        case .word(let lower, _):
            if lower == "of" || lower == "off" || lower == "mod" || Vocab.isConversionKeyword(lower) {
                return true
            }
            return false
        default: return true
        }
    }

    // MARK: Units

    /// The provider is only ever asked about three ASCII letters, upper-cased.
    private func currencyCode(_ lower: String) -> String? {
        if let named = Vocab.currencyNames[lower] {
            return ev.rates?.isCurrency(named) == true ? named : nil
        }
        guard lower.utf8.count == 3, lower.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }),
              let rates = ev.rates else { return nil }
        let code = lower.uppercased()
        return rates.isCurrency(code) ? code : nil
    }

    private func isTemperatureUnit(at index: Int) -> Bool {
        guard index < toks.count, case .word(let lower, let raw) = toks[index],
              let i = Units.lookup(lower: lower, raw: raw) else { return false }
        return Units.table[i].kind == .temperature
    }

    /// "pounds" as a conversion target is sterling when the value is money
    /// ("100 usd in pounds"): a mass is impossible there.
    private func sterling(at index: Int, from value: Num) -> (UnitRef, Int)? {
        guard case .currency? = value.unit, case .word(let lower, _) = toks[index],
              lower == "pound" || lower == "pounds",
              ev.rates?.isCurrency("GBP") == true else { return nil }
        return (.currency("GBP"), 1)
    }

    /// The unit or currency named at `index`, and how many tokens it spans.
    ///
    /// `attaching` is true when the word follows a value ("5 km"). There the
    /// word "in" is ambiguous: it is inches only when no unit name follows
    /// it ("5 in", "5 in + 2", "5 in to cm"); otherwise it is the conversion
    /// keyword.
    private func unit(at index: Int, attaching: Bool) -> (UnitRef, Int)? {
        guard index < toks.count else { return nil }
        if case .currency(let code) = toks[index] { return (.currency(code), 1) }
        guard case .word(let lower, let raw) = toks[index] else { return nil }
        if attaching {
            if lower == "to" || lower == "as" || lower == "of" || lower == "off" || lower == "mod" { return nil }
            if lower == "in", index + 1 < toks.count {
                if !isConversionKeyword(at: index + 1), unit(at: index + 1, attaching: false) != nil {
                    return nil
                }
                // A unit name still being typed after "in" also means keyword.
                if index + 2 == toks.count, case .word(let next, _) = toks[index + 1],
                   !Vocab.isConversionKeyword(next) {
                    return nil
                }
            }
        }
        if index + 1 < toks.count, case .word(let next, let nextRaw) = toks[index + 1] {
            switch lower {
            case "sq", "square", "cubic":
                if let base = Units.lookup(lower: next, raw: nextRaw),
                   let derived = Units.derived(fromLength: base, power: lower == "cubic" ? 3 : 2) {
                    return (.unit(derived), 2)
                }
            case "fl", "fluid", "nautical":
                if let joined = Units.byName[lower + " " + next] { return (.unit(joined), 2) }
            default:
                break
            }
        }
        if let i = Units.lookup(lower: lower, raw: raw) { return (.unit(i), 1) }
        if let code = currencyCode(lower) { return (.currency(code), 1) }
        return nil
    }

    // MARK: Primary

    /// What `parsePrimary` found, worked out without recursion so that the
    /// recursive function itself stays small.
    private enum Leaf {
        case value(Num)
        case fail
        case paren
        case prefixCurrency(String)
        case call(Vocab.Fn)
    }

    private mutating func leaf() -> Leaf {
        switch toks[pos] {
        case .number(let n):
            pos += 1
            return .value(n)
        case .lparen:
            pos += 1
            return .paren
        case .currency(let code):
            pos += 1
            return .prefixCurrency(code)  // "$100", "€(20 + 5)"
        case .word(let lower, _):
            if let fn = Vocab.functions[lower] {
                pos += 1
                return .call(fn)
            }
            if let c = Vocab.constant(lower) {
                pos += 1
                usedConstant = true
                return .value(Num(d: c, dec: nil, exact: false))
            }
            // Prefix currency code: "usd 100". Units win over codes ("cup 5").
            if pos + 1 < toks.count, case .number(var amount) = toks[pos + 1],
               Units.byName[lower] == nil, let code = currencyCode(lower) {
                pos += 2
                amount.unit = .currency(code)
                return .value(amount)
            }
            return .fail
        default:
            return .fail
        }
    }

    /// Every unbounded nesting (parentheses, function calls, prefix
    /// currency symbols) passes through here, so this is where depth and
    /// remaining stack are checked.
    private mutating func parsePrimary() -> Num? {
        guard pos < toks.count else {
            failedAtEnd = true
            return nil
        }
        defer { depth -= 1 }
        guard descend() else { return nil }
        switch leaf() {
        case .value(let n):
            return n
        case .fail:
            return nil
        case .paren:
            guard let inner = parseExpr() else { return nil }
            return closeParen() ? inner : nil
        case .prefixCurrency(let code):
            guard let amount = parsePrimary() else { return nil }
            return attach(code, to: amount)
        case .call(let fn):
            return parseCall(fn)
        }
    }

    private mutating func closeParen() -> Bool {
        if pos >= toks.count {
            partial = true  // unclosed parenthesis
            return true
        }
        if case .rparen = toks[pos] {
            pos += 1
            return true
        }
        return false
    }

    private func attach(_ code: String, to amount: Num) -> Num? {
        guard amount.unit == nil, !amount.isPercent else { return nil }
        var r = amount
        r.unit = .currency(code)
        return r
    }

    // MARK: Function calls

    private struct CallArgs {
        var first: Num?
        var second: Num?
        var count = 0
    }

    private enum ArgStep {
        case more, done, failed
    }

    /// A function with parenthesised arguments ("max(1, 2)") or applied to
    /// the next operand ("sqrt 2", "sin pi", "sin 2pi").
    private mutating func parseCall(_ fn: Vocab.Fn) -> Num? {
        var args = CallArgs()
        let opsBefore = ops
        if pos < toks.count, case .lparen = toks[pos] {
            pos += 1
            list: while true {
                guard let arg = parseExpr() else {
                    if args.count > 0, endPartial() { break list }
                    return nil
                }
                switch take(arg, into: &args, fn) {
                case .more: continue list
                case .done: break list
                case .failed: return nil
                }
            }
        } else {
            guard var arg = parseUnary() else { return nil }
            // "sin 2pi" is sin(2 * pi): a number directly followed by a
            // constant is one operand. An explicit "*" is not ("sin 2 * pi").
            while constantFollowsNumber() {
                guard let factor = parseUnary(), let product = ev.mul(arg, factor) else { return nil }
                arg = product
                ops += 1
            }
            args.first = arg
            args.count = 1
        }
        return finishCall(fn, args, opsBefore: opsBefore)
    }

    private func constantFollowsNumber() -> Bool {
        guard pos > 0, pos < toks.count, case .number = toks[pos - 1],
              case .word(let lower, _) = toks[pos] else { return false }
        return Vocab.constant(lower) != nil
    }

    /// Stores one parsed argument and reads the "," or ")" after it.
    private mutating func take(_ arg: Num, into args: inout CallArgs, _ fn: Vocab.Fn) -> ArgStep {
        args.count += 1
        if args.count == 1 {
            args.first = arg
        } else if fn == .min || fn == .max {
            guard let f = args.first, let e = ev.extreme(f, arg, wantMax: fn == .max) else { return .failed }
            args.first = e
        } else if args.count == 2 {
            args.second = arg
        } else {
            return .failed
        }
        if pos >= toks.count {
            partial = true
            return .done
        }
        switch toks[pos] {
        case .comma, .semicolon:
            pos += 1
            return .more
        case .rparen:
            pos += 1
            return .done
        default:
            return .failed
        }
    }

    private mutating func finishCall(_ fn: Vocab.Fn, _ args: CallArgs, opsBefore: Int) -> Num? {
        guard var a = args.first else { return nil }
        a.isPercent = false
        let result: Num?
        if fn == .min || fn == .max {
            result = a
        } else if args.count == 2, fn != .round && fn != .log {
            result = nil
        } else {
            result = ev.call(fn, a, args.second)
        }
        guard let r = result else { return nil }
        // "max 3", "round 2", "abs 2": the typed number comes straight back,
        // so nothing was computed. Only for the functions whose job is to
        // pick or tidy a number: sin(0) = 0 and sqrt(1) = 1 are real answers.
        var identity = false
        switch fn {
        case .min, .max, .abs, .round, .floor, .ceil:
            identity = args.count == 1 && ops == opsBefore && r.d == a.d && r.unit == a.unit
        default:
            break
        }
        if !identity { ops += 1 }
        return r
    }
}
