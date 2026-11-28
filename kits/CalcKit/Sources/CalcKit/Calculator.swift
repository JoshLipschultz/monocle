import Foundation

/// Quick maths for a launcher: evaluates what has been typed so far on every
/// keystroke. Never throws and never traps; anything it cannot make sense of
/// is simply "no answer" (nil).
///
/// A value type with no mutable state: safe to share across threads.
public struct Calculator: Sendable {
    /// How numbers are read and written.
    public let format: NumberFormat
    /// Exchange rates for currency conversion; nil disables currencies.
    public let rates: (any RateProvider)?

    public init(format: NumberFormat = .standard, rates: (any RateProvider)? = nil) {
        self.format = format
        self.rates = rates
    }

    /// Decides cheaply whether a query looks like maths at all, so the host
    /// can skip the calculator for ordinary searches.
    ///
    /// True when the query starts like an expression (digit, separator,
    /// sign, parenthesis, currency symbol, function or constant name),
    /// contains a digit (or a constant together with an operator or
    /// function), and every word in it is one the calculator knows.
    /// "2+2", "5km in mi", "sqrt 2", "€20 to gbp" are maths; "safari", "v2",
    /// "pi", "e" and "3d printer" are not. A leading "=" forces maths mode.
    ///
    /// True does not promise an answer: `evaluate` may still return nil.
    ///
    /// Cost: one pass over the text, no heap allocation, and one dictionary
    /// lookup per word. Measured on an M4 Max, release build: about 40 ns for
    /// "safari", about 200 ns for "5 km in miles".
    public static func looksLikeMath(_ query: String) -> Bool {
        Detector.looksLikeMath(query)
    }

    /// Evaluates a query, or returns nil when there is nothing to show
    /// (not maths, invalid, division by zero, unknown currency or rate).
    ///
    /// Incomplete input gives the value of the part that is complete, with
    /// `isPartial` set ("2+3*" is 5); when nothing is complete ("(", "sqrt(")
    /// the result is nil. Two inputs on their way to something else have no
    /// answer of their own: a number followed by a bare "e" at the very end
    /// ("1e", "2e", "1e-" while "1e-3" is being typed; the number is left out,
    /// so "1e" is nil and "2+3*1e" is 5), and a percentage followed by "of" or
    /// "off" with nothing after it ("50% off", on its way to "50% off 80").
    ///
    /// Cost: `looksLikeMath` runs first, so a non-maths query returns in
    /// about 40 ns. A real expression costs a handful of small allocations
    /// (scalar and token arrays, short strings) and 1 to 6 microseconds in a
    /// release build; `BenchmarkTests` prints the figures.
    public func evaluate(_ query: String) -> CalcResult? {
        guard Detector.looksLikeMath(query) else { return nil }
        guard let (tokens, forced, truncated) = Lexer.tokenize(query, format: format), !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens, evaluator: Evaluator(rates: rates))
        guard let value = parser.parseTop() else { return nil }
        // A constant counts as an answer only when it was asked for ("=pi").
        let trivial = parser.ops == 0 && !(forced && parser.usedConstant)
        // A number the input ended inside of ("(2+3)*1e") was left out: what is shown is partial.
        return Formatter.result(value, partial: parser.partial || truncated, trivial: trivial, format: format)
    }
}
