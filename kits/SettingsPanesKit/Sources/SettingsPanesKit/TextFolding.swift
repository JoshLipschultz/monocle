import Foundation

/// Folds text to the form the matcher compares: lowercase letters and digits
/// in words separated by single spaces. Everything else (spaces, `&`, `-`,
/// the non-breaking hyphen in "Wi‑Fi", the no-break space in "Apple Pay",
/// punctuation) is a word break, so "Wi‑Fi", "wi-fi" and "WI FI" fold alike.
enum TextFolding {
    /// How much of a query `search` looks at: this many UTF-8 bytes (ASCII
    /// text) or this many Unicode scalars (anything else). The rest is ignored.
    static let queryInputLimit = 512

    /// Folds `text`, calling `emit` for each output byte until it returns
    /// `false`. At most `inputLimit` bytes (ASCII) or scalars (non-ASCII) of
    /// `text` are read, so the cost is bounded whatever the length of `text`.
    /// No allocation for ASCII input; non-ASCII input goes through Foundation
    /// folding first (diacritics and width removed), which allocates.
    @inline(__always)
    static func fold(_ text: String, inputLimit: Int = .max, emit: (UInt8) -> Bool) {
        var pendingBreak = false
        var wroteAny = false
        var open = true
        @inline(__always) func word(_ byte: UInt8) {
            if pendingBreak && wroteAny { open = open && emit(0x20) }
            pendingBreak = false
            wroteAny = true
            open = open && emit(byte)
        }
        let head = text.utf8.prefix(inputLimit)
        var ascii = true
        for byte in head where byte >= 0x80 { ascii = false; break }
        if ascii {
            for byte in head {
                switch byte {
                case 0x30...0x39, 0x61...0x7A: word(byte)
                case 0x41...0x5A: word(byte | 0x20)
                default: pendingBreak = true
                }
                if !open { return }
            }
            return
        }
        var bounded = String.UnicodeScalarView()
        bounded.append(contentsOf: text.unicodeScalars.prefix(inputLimit))
        let folded = String(bounded).folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for scalar in folded.unicodeScalars {
            let value = scalar.value
            if value < 0x80 {
                let byte = UInt8(value)
                switch byte {
                case 0x30...0x39, 0x61...0x7A: word(byte)
                case 0x41...0x5A: word(byte | 0x20)
                default: pendingBreak = true
                }
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                for byte in String(scalar).utf8 { word(byte) }
            } else {
                pendingBreak = true
            }
            if !open { return }
        }
    }

    /// Folded bytes of `text` as an array (index-building path).
    static func folded(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        fold(text) { out.append($0); return true }
        return out
    }

    /// Removes the word "and" from folded bytes, in place, so "Privacy &
    /// Security" and "privacy and security" compare alike. A text that is
    /// nothing but "and" is left alone. Returns the new count.
    @inline(__always)
    static func dropAnd(_ bytes: UnsafeMutableBufferPointer<UInt8>, count: Int) -> Int {
        var read = 0
        var write = 0
        while read < count {
            var end = read
            while end < count, bytes[end] != 0x20 { end += 1 }
            let isAnd = end - read == 3 && bytes[read] == 0x61 && bytes[read + 1] == 0x6E && bytes[read + 2] == 0x64
            if !isAnd {
                if write > 0 { bytes[write] = 0x20; write += 1 }
                for i in read..<end { bytes[write] = bytes[i]; write += 1 }
            }
            read = end + 1
        }
        return write == 0 ? count : write
    }

    /// `folded` with `dropAnd` applied: the form every index key is stored in.
    static func key(_ text: String) -> [UInt8] {
        var out = folded(text)
        let count = out.withUnsafeMutableBufferPointer { dropAnd($0, count: $0.count) }
        out.removeLast(out.count - count)
        return out
    }
}
