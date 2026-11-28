import Foundation

/// The cheap gate in front of the parser: does this query look like maths?
enum Detector {
    /// Longest word the vocabulary contains is 12 bytes; 15 keeps the
    /// temporary `String` inline (no heap allocation).
    private static let maxWord = 15

    private enum SymbolClass {
        case digit, space, letter, opener, operatorSign, neutral, currency, constant, function, invalid
    }

    private static func classify(_ c: Unicode.Scalar) -> SymbolClass {
        let v = c.value
        if v >= 0x30 && v <= 0x39 { return .digit }
        if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) { return .letter }
        switch c {
        case " ", "\t", "\u{A0}", "\u{202F}", "\u{2009}": return .space
        case "(", "-", "\u{2212}", "+": return .opener
        case "*", "/", "^", "%", "!", "\u{D7}", "\u{F7}", "\u{B7}", "\u{22C5}", "\u{2219}", "\u{2215}", "\u{2013}":
            return .operatorSign
        case ".", ",", ";", ")", "'", "\u{2019}", "=", ">", "\u{2192}", "\u{B2}", "\u{B3}", "\u{B0}", "\u{B5}", "\u{3BC}":
            return .neutral
        case "\u{3C0}": return .constant
        case "\u{221A}": return .function
        default:
            return Vocab.currencyCode(forSymbol: c) != nil ? .currency : .invalid
        }
    }

    /// See `Calculator.looksLikeMath(_:)`.
    static func looksLikeMath(_ query: String) -> Bool {
        let utf8Count = query.utf8.count
        guard utf8Count > 0, utf8Count <= Lexer.maxScalars * 4 else { return false }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxWord) { word -> Bool in
            var wordLength = 0
            var wordTooLong = false
            var seenFirst = false          // first non-space symbol has been judged
            var forced = false             // leading "="
            var needDigitNext = false      // first word was a possible currency code
            var hasDigit = false
            var hasOperator = false
            var hasConstant = false
            var hasFunction = false
            var ok = true

            // Judges the word collected so far. `isFirst`: it opened the query.
            func endWord(isFirst: Bool) {
                guard wordLength > 0 || wordTooLong else { return }
                defer { wordLength = 0; wordTooLong = false }
                if wordTooLong { ok = false; return }
                let text = String(decoding: UnsafeBufferPointer(rebasing: word[0..<wordLength]), as: UTF8.self)
                let isFunction = Vocab.functions[text] != nil
                let isConstant = Vocab.constant(text) != nil
                if isFunction { hasFunction = true }
                if isConstant { hasConstant = true }
                if isFirst && !forced {
                    if isFunction || isConstant { return }
                    if wordLength == 3 { needDigitNext = true; return }
                    ok = false
                    return
                }
                if !Vocab.isKnownWord(text) { ok = false }
            }

            var firstWordOpen = false
            for c in query.unicodeScalars {
                let cls = classify(c)
                if cls == .letter {
                    if !seenFirst { seenFirst = true; firstWordOpen = true }
                    if wordLength < maxWord {
                        let v = UInt8(c.value)
                        word[wordLength] = v >= 0x41 && v <= 0x5A ? v | 0x20 : v
                        wordLength += 1
                    } else {
                        wordTooLong = true
                    }
                    continue
                }
                endWord(isFirst: firstWordOpen)
                firstWordOpen = false
                if !ok { return false }
                if cls == .space { continue }
                if needDigitNext {
                    if cls != .digit { return false }
                    needDigitNext = false
                }
                switch cls {
                case .digit: hasDigit = true
                case .opener, .operatorSign:
                    if !seenFirst && cls == .operatorSign && !forced { return false }
                    hasOperator = true
                case .constant: hasConstant = true
                case .function: hasFunction = true
                case .currency: break
                case .neutral:
                    if !seenFirst {
                        if c == "=" {
                            forced = true
                            continue  // the next symbol is judged as the first one
                        }
                        if !(c == "." || c == ",") && !forced { return false }
                    }
                case .invalid: return false
                case .space, .letter: break
                }
                seenFirst = true
            }
            endWord(isFirst: firstWordOpen)
            if !ok || needDigitNext { return false }
            if forced { return seenFirst }
            return hasDigit || (hasConstant && (hasOperator || hasFunction))
        }
    }
}
