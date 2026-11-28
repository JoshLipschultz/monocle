import Foundation

/// A group of entries. The first eight are the emoji picker's groups; the
/// last five hold the plain-text symbols (arrows, maths, currency,
/// punctuation, key glyphs).
public enum EmojiCategory: UInt8, CaseIterable, Sendable, Codable {
    case smileysAndPeople, animalsAndNature, foodAndDrink, activity
    case travelAndPlaces, objects, symbols, flags
    case arrows, math, currency, punctuation, keyboard

    /// A short English title for a section header.
    public var title: String {
        switch self {
        case .smileysAndPeople: "Smileys & People"
        case .animalsAndNature: "Animals & Nature"
        case .foodAndDrink: "Food & Drink"
        case .activity: "Activity"
        case .travelAndPlaces: "Travel & Places"
        case .objects: "Objects"
        case .symbols: "Symbols"
        case .flags: "Flags"
        case .arrows: "Arrows"
        case .math: "Maths"
        case .currency: "Currency"
        case .punctuation: "Punctuation"
        case .keyboard: "Keyboard"
        }
    }

    /// True for the plain-text symbol groups, false for emoji groups.
    public var isTextSymbol: Bool { rawValue >= EmojiCategory.arrows.rawValue }

    /// The one-letter code used in the bundled table.
    package var code: UInt8 { EmojiCategory.codes[Int(rawValue)] }

    package init?(code: UInt8) {
        guard let i = EmojiCategory.codes.firstIndex(of: code) else { return nil }
        self.init(rawValue: UInt8(i))
    }

    private static let codes: [UInt8] = Array("pnfatosgrmcuk".utf8)
}

/// A Fitzpatrick skin tone. `none` is the default yellow form.
public enum EmojiSkinTone: UInt8, CaseIterable, Sendable, Codable {
    case none = 0, light, mediumLight, medium, mediumDark, dark

    /// The modifier scalar (U+1F3FB to U+1F3FF), or nil for `none`.
    public var modifier: Unicode.Scalar? {
        self == .none ? nil : Unicode.Scalar(0x1F3FA + UInt32(rawValue))
    }
}

/// One searchable emoji or text symbol.
public struct EmojiEntry: Sendable, Hashable {
    /// The string to insert: exactly one grapheme cluster, default skin tone.
    /// This is also the stable identity of the entry (used in the usage file).
    public let string: String
    /// An English name, never empty ("thumbs up", "em dash"). Mostly lower
    /// case; proper nouns and letters keep their capitals ("flag of France",
    /// "blood type A").
    public let name: String
    public let category: EmojiCategory
    /// True if `EmojiText.applying(_:to:)` yields a valid emoji for all five tones.
    public let supportsSkinTone: Bool
    /// The system's popularity rank (1 is the most used), or 0 if unranked.
    public let popularityRank: Int
    /// Extra search words, space separated, already lower-case.
    package let keywordText: String

    /// Extra search words beyond those in `name`.
    public var keywords: [String] { keywordText.split(separator: " ").map(String.init) }

    public init(string: String, name: String, category: EmojiCategory,
                supportsSkinTone: Bool = false, popularityRank: Int = 0, keywords: [String] = []) {
        self.string = string
        self.name = name
        self.category = category
        self.supportsSkinTone = supportsSkinTone
        self.popularityRank = popularityRank
        self.keywordText = keywords.joined(separator: " ")
    }

    package init(string: String, name: String, category: EmojiCategory,
                 supportsSkinTone: Bool, popularityRank: Int, keywordText: String) {
        self.string = string
        self.name = name
        self.category = category
        self.supportsSkinTone = supportsSkinTone
        self.popularityRank = popularityRank
        self.keywordText = keywordText
    }
}
