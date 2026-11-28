import Foundation

/// Grapheme-safe string helpers for emoji: skin tones, variation selectors
/// and ZWJ sequences are handled at the Unicode-scalar level so every result
/// is still one user-perceived character.
public enum EmojiText {
    static let variationSelector16: Unicode.Scalar = "\u{FE0F}"

    static func isToneModifier(_ s: Unicode.Scalar) -> Bool {
        s.value >= 0x1F3FB && s.value <= 0x1F3FF
    }

    /// The first skin tone found in `string`, or `.none`.
    public static func skinTone(of string: String) -> EmojiSkinTone {
        for s in string.unicodeScalars where isToneModifier(s) {
            return EmojiSkinTone(rawValue: UInt8(s.value - 0x1F3FA)) ?? .none
        }
        return .none
    }

    /// Returns `string` with `tone` applied to every person in it, replacing
    /// any tone already present. `.none` removes tones.
    ///
    /// The modifier goes directly after each modifier-base scalar and replaces
    /// a variation selector there ("☝️" becomes "☝🏽", not "☝️🏽"); removing a
    /// tone puts the selector back where the base needs it. ZWJ joiners and
    /// the other scalars are kept as they are, so in "🧑‍🤝‍🧑" both people
    /// get the tone and the handshake between them does not. Whether the result is an emoji
    /// the system can draw is a property of the entry: see
    /// `EmojiEntry.supportsSkinTone`.
    public static func applying(_ tone: EmojiSkinTone, to string: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingBase: Unicode.Scalar? = nil
        var hadSelector = false

        func finishBase() {
            guard let base = pendingBase else { return }
            if let m = tone.modifier {
                out.append(m)
            } else if hadSelector || !base.properties.isEmojiPresentation {
                out.append(variationSelector16)
            }
            pendingBase = nil
            hadSelector = false
        }

        var afterJoiner = false
        for s in string.unicodeScalars {
            if isToneModifier(s) { continue }
            if pendingBase != nil, s == variationSelector16 { hadSelector = true; continue }
            finishBase()
            out.append(s)
            // The handshake that joins two people ("🧑‍🤝‍🧑") is a modifier base
            // on its own but takes no tone inside the sequence.
            let joiningHandshake = afterJoiner && s.value == 0x1F91D
            if s.properties.isEmojiModifierBase && !joiningHandshake { pendingBase = s }
            afterJoiner = s.value == 0x200D
        }
        finishBase()
        return String(out)
    }

    /// `string` without any skin tone.
    public static func base(of string: String) -> String { applying(.none, to: string) }

    /// A comparison key that ignores skin tones and variation selectors, so
    /// "👍🏽", "👍" and "☺"/"☺️" find their table entry.
    public static func lookupKey(_ string: String) -> String {
        var out = String.UnicodeScalarView()
        for s in string.unicodeScalars where !isToneModifier(s) && s != variationSelector16 && s.value != 0xFE0E {
            out.append(s)
        }
        return String(out)
    }

    /// True if `string` is exactly one grapheme cluster.
    public static func isSingleGrapheme(_ string: String) -> Bool { string.count == 1 }
}

/// Folding of names, keywords and queries into the bytes the matcher compares.
package enum EmojiFold {
    /// Appends the search words of `text` to `out`: lower-case ASCII letters
    /// and digits, each word followed by one space (0x20). Apostrophes are
    /// dropped ("o'clock" is "oclock"), "&" becomes the word "and", every other
    /// ASCII character separates words, accents are removed ("São Tomé" is "sao tome"). Letters that
    /// stay non-ASCII after that are kept as their UTF-8 bytes.
    package static func appendWords(of text: some StringProtocol, to out: inout [UInt8]) {
        let start = out.count
        var ascii = true
        for b in text.utf8 where b >= 0x80 { ascii = false; break }
        if ascii {
            for b in text.utf8 { appendASCII(b, to: &out, start: start) }
        } else {
            let folded = String(text).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            for s in folded.unicodeScalars {
                if s.isASCII {
                    appendASCII(UInt8(s.value), to: &out, start: start)
                } else if s.value == 0x2019 || s.value == 0x2018 {
                    continue
                } else if s.properties.isAlphabetic || s.properties.numericType != nil {
                    out.append(contentsOf: String(s).utf8)
                } else if out.count > start, out[out.count - 1] != 0x20 {
                    out.append(0x20)
                }
            }
        }
        if out.count > start, out[out.count - 1] != 0x20 { out.append(0x20) }
    }

    @inline(__always)
    private static func appendASCII(_ b: UInt8, to out: inout [UInt8], start: Int) {
        if (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) {
            out.append(b)
        } else if b >= 0x41 && b <= 0x5A {
            out.append(b | 0x20)
        } else if b == 0x27 {
            return
        } else {
            if out.count > start, out[out.count - 1] != 0x20 { out.append(0x20) }
            // "Trinidad & Tobago" is searched as "trinidad and tobago".
            if b == 0x26 { out.append(contentsOf: [0x61, 0x6E, 0x64, 0x20]) }
        }
    }

    /// True if `scalars` hold nothing a search could use: only whitespace,
    /// punctuation, control and format characters (a lone joiner, tag
    /// characters) and variation selectors. Letters, digits, symbols and
    /// emoji are content. The one definition of a blank query, shared by
    /// `EmojiIndex` and `EmojiSearcher`.
    package static func isBlank(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        for s in scalars {
            let v = s.value
            if v < 0x80 {
                let c = v | 0x20
                if (c >= 0x61 && c <= 0x7A) || (v >= 0x30 && v <= 0x39) { return false }
                // The ASCII symbols: $ + < = > ^ ` | ~
                if v == 0x24 || v == 0x2B || (v >= 0x3C && v <= 0x3E) || v == 0x5E || v == 0x60 || v == 0x7C || v == 0x7E { return false }
                continue
            }
            if (v >= 0xFE00 && v <= 0xFE0F) || (v >= 0xE0100 && v <= 0xE01EF) { continue }
            switch s.properties.generalCategory {
            case .control, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator,
                 .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation:
                continue
            default:
                return false
            }
        }
        return true
    }

    /// The search words of `text` as strings.
    package static func words(of text: some StringProtocol) -> [String] {
        var bytes: [UInt8] = []
        appendWords(of: text, to: &bytes)
        return bytes.split(separator: 0x20).map { String(decoding: $0, as: UTF8.self) }
    }
}
