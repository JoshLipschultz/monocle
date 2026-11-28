import Foundation

/// An sRGB colour for an engine tile, parsed from `#RRGGBB`.
public struct EngineTileColor: Sendable, Hashable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Accepts `#RRGGBB`, `RRGGBB`, `#RGB` or `RGB` in any case, with
    /// surrounding whitespace. Anything else is nil.
    public init?(hex: String) {
        var text = Substring(hex.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("#") { text = text.dropFirst() }
        guard text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) }) else {
            return nil
        }
        let digits: String
        switch text.utf8.count {
        case 6: digits = String(text)
        case 3: digits = text.map { "\($0)\($0)" }.joined()
        default: return nil
        }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: UInt8(value >> 16 & 0xFF), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
    }

    /// `#RRGGBB`, uppercase: the stored form.
    public var hex: String {
        let value = Int(red) << 16 | Int(green) << 8 | Int(blue)
        let digits = String(value, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }

    public var description: String { hex }

    public static let white = EngineTileColor(red: 0xFF, green: 0xFF, blue: 0xFF)
    /// The dark text colour (Apple's near-black label colour on light
    /// backgrounds), used when it reads better than white.
    public static let darkText = EngineTileColor(red: 0x1D, green: 0x1D, blue: 0x1F)

    /// WCAG 2.x relative luminance, 0 (black) to 1 (white).
    public var relativeLuminance: Double {
        func linear(_ c: UInt8) -> Double {
            let v = Double(c) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio with another colour, 1 to 21.
    public func contrastRatio(with other: EngineTileColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// How an engine is drawn: a rounded tile in `color` with `monogram` in
/// `textColor`, or `symbolName` where a tile does not fit. Everything is
/// local; no logo or site icon is fetched.
public struct EnginePresentation: Sendable, Hashable {
    public enum TextStyle: Sendable, Hashable {
        case white, dark
    }

    public var color: EngineTileColor
    public var monogram: String
    public var symbolName: String
    /// Which of white or dark text to draw on `color` (see `textStyle(on:)`).
    public var textStyle: TextStyle
    /// True for each part that was derived rather than stored.
    public var isColorDerived: Bool
    public var isMonogramDerived: Bool
    public var isSymbolDerived: Bool

    public var textColor: EngineTileColor { textStyle == .white ? .white : .darkText }
    /// Contrast of the monogram against the tile.
    public var contrastRatio: Double { color.contrastRatio(with: textColor) }

    /// Longest monogram, in characters ("Ali" and "DDG" fit; a tile has room
    /// for little more).
    public static let maxMonogramLength = 3
    public static let defaultSymbolName = "magnifyingglass"

    /// The WCAG rule: whichever of white and dark text has the higher contrast
    /// ratio with the tile; white on a tie. Every shipped colour, and every
    /// colour in `derivedPalette`, reaches at least 4.5:1 (WCAG AA for normal
    /// text) this way. A colour the user picks can be as low as about 4.1:1
    /// (a mid-grey, where neither text colour does better).
    public static func textStyle(on color: EngineTileColor) -> TextStyle {
        color.contrastRatio(with: .white) >= color.contrastRatio(with: .darkText) ? .white : .dark
    }

    /// Colours for engines with none stored, picked by a fixed hash of the
    /// engine's host (or name), so the same engine gets the same colour in
    /// every process. All reach 4.5:1 with their text colour.
    public static let derivedPalette: [EngineTileColor] = [
        "#0A84FF", "#30A46C", "#8E44AD", "#C2410C", "#0F766E", "#BE185D",
        "#4F46E5", "#B45309", "#475569", "#15803D", "#9333EA", "#0369A1",
    ].map { EngineTileColor(hex: $0)! }

    /// The stored form of a user-entered monogram: trimmed, at most
    /// `maxMonogramLength` characters, no whitespace or control characters
    /// inside. nil (derive one) when nothing usable is left.
    public static func normalizedMonogram(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = trimmed.unicodeScalars.contains {
            $0.properties.isWhitespace || $0.properties.generalCategory == .control
                || $0.properties.generalCategory == .format
        } ? "" : String(trimmed.prefix(maxMonogramLength))
        return kept.isEmpty ? nil : kept
    }

    /// A monogram from a name: the initials of the first two words
    /// ("Hacker News" -> "HN"), else the first letter and the next capital of
    /// a camel-case word ("GitHub" -> "GH", "YouTube" -> "YT"), else the first
    /// letter, uppercased ("Kagi" -> "K"). Falls back to the keyword, then "?".
    public static func derivedMonogram(name: String, keyword: String = "") -> String {
        let words = name.split(whereSeparator: { !($0.isLetter || $0.isNumber) })
        if words.count >= 2, let a = words[0].first, let b = words[1].first {
            return (String(a) + String(b)).uppercased()
        }
        if let word = words.first, let first = word.first {
            let rest = word.dropFirst()
            if first.isUppercase || !first.isLetter,
               let i = rest.indices.first(where: { rest[$0].isUppercase && $0 > rest.startIndex && rest[rest.index(before: $0)].isLowercase }) {
                return String(first) + String(rest[i])
            }
            return String(first).uppercased()
        }
        if let k = keyword.first { return String(k).uppercased() }
        return "?"
    }

    /// The palette colour for an engine with no stored colour.
    public static func derivedColor(for engine: SearchEngine) -> EngineTileColor {
        var key = (try? SearchTemplate(engine.urlTemplate)).flatMap { URL(string: $0.expand(""))?.host?.lowercased() } ?? ""
        if key.hasPrefix("www.") { key.removeFirst(4) }
        if key.isEmpty { key = engine.name.lowercased() }
        // FNV-1a: fixed across processes, unlike `Hasher`.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return derivedPalette[Int(hash % UInt64(derivedPalette.count))]
    }

    /// Stored values where usable, derived ones otherwise.
    public init(engine: SearchEngine) {
        let stored = engine.colorHex.flatMap(EngineTileColor.init(hex:))
        color = stored ?? Self.derivedColor(for: engine)
        isColorDerived = stored == nil
        let monogram = engine.monogram.flatMap(Self.normalizedMonogram)
        self.monogram = monogram ?? Self.derivedMonogram(name: engine.name, keyword: engine.keyword)
        isMonogramDerived = monogram == nil
        let symbol = engine.symbolName?.trimmingCharacters(in: .whitespacesAndNewlines)
        symbolName = (symbol?.isEmpty == false ? symbol : nil) ?? Self.defaultSymbolName
        isSymbolDerived = symbol?.isEmpty != false
        textStyle = Self.textStyle(on: color)
    }
}

extension SearchEngine {
    /// The tile to draw for this engine (stored values, or derived ones).
    /// Deriving a colour compiles the URL template, so the UI should compute
    /// this once per table change, not per keystroke or per frame.
    public var presentation: EnginePresentation { EnginePresentation(engine: self) }
}
