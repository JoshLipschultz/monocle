/// The numbers the best-alignment scorer runs on. `bench` is exactly
/// bench/BENCH.md ("Score A"); `apps` and `files` are the launcher tunings.
///
/// Score of an alignment = sum over matched query characters of
/// `matchBase + bonus(position)`, plus `consecutive` for each character matched
/// right after the previous one, minus `gapOpen + gapExtend * (skipped - 1)` for
/// each run of skipped name bytes between two matched characters. The bonus of
/// the position the FIRST query character lands on is multiplied by
/// `firstCharMultiplier`, which is what makes "sa" prefer Safari and Slack
/// (query starts at a word start) over WhatsApp (query starts mid-word).
public struct ScoringConfig: Sendable, Equatable {
    /// Every matched character.
    public var matchBase: Int32
    /// Position 0 of the name.
    public var bonusNameStart: UInt8
    /// First non-delimiter byte after a delimiter (space and all ASCII
    /// punctuation, so '-', '_' and '.' are word breaks).
    public var bonusAfterDelimiter: UInt8
    /// Uppercase after lowercase.
    public var bonusCamel: UInt8
    /// A digit after a non-digit.
    public var bonusDigitStart: UInt8
    /// A letter after a digit ("mp3player": the p). 0 in the benchmark.
    public var bonusAfterDigit: UInt8
    /// Applied to the bonus under the first query character. 1...8.
    public var firstCharMultiplier: Int32
    public var consecutive: Int32
    public var gapOpen: Int32
    public var gapExtend: Int32
    /// Names and queries with non-ASCII characters are matched through
    /// `MatchEngine.searchKey`: one normal form, accents removed, letters lowercased, so
    /// "e" and "é" find "École" however it is stored. false compares the UTF-8 bytes as
    /// they are (ASCII A-Z still folded), which is the benchmark's definition: only `bench`
    /// turns it off. A text of ASCII alone is handled the same either way.
    public var foldsAccents: Bool

    public init(matchBase: Int32, bonusNameStart: UInt8, bonusAfterDelimiter: UInt8, bonusCamel: UInt8,
                bonusDigitStart: UInt8, bonusAfterDigit: UInt8, firstCharMultiplier: Int32,
                consecutive: Int32, gapOpen: Int32, gapExtend: Int32, foldsAccents: Bool = true) {
        self.matchBase = matchBase
        self.bonusNameStart = bonusNameStart
        self.bonusAfterDelimiter = bonusAfterDelimiter
        self.bonusCamel = bonusCamel
        self.bonusDigitStart = bonusDigitStart
        self.bonusAfterDigit = bonusAfterDigit
        self.firstCharMultiplier = min(8, max(1, firstCharMultiplier))
        self.consecutive = consecutive
        self.gapOpen = gapOpen
        self.gapExtend = gapExtend
        self.foldsAccents = foldsAccents
    }

    /// bench/BENCH.md, unchanged. Used to prove the port against the verified scorer.
    public static let bench = ScoringConfig(
        matchBase: 16, bonusNameStart: 10, bonusAfterDelimiter: 8, bonusCamel: 7, bonusDigitStart: 6,
        bonusAfterDigit: 0, firstCharMultiplier: 1, consecutive: 6, gapOpen: 3, gapExtend: 1, foldsAccents: false)

    /// Application names: clean word breaks and meaningful capitals.
    public static let apps = ScoringConfig(
        matchBase: 16, bonusNameStart: 12, bonusAfterDelimiter: 10, bonusCamel: 8, bonusDigitStart: 6,
        bonusAfterDigit: 6, firstCharMultiplier: 2, consecutive: 8, gapOpen: 4, gapExtend: 1)

    /// File names: capitals are less reliable, separators and digits matter more.
    /// Every bonus is at or below the apps value, so an app never loses to a file
    /// on an equally good match.
    public static let files = ScoringConfig(
        matchBase: 16, bonusNameStart: 11, bonusAfterDelimiter: 9, bonusCamel: 5, bonusDigitStart: 6,
        bonusAfterDigit: 6, firstCharMultiplier: 2, consecutive: 8, gapOpen: 4, gapExtend: 1)

    /// The largest bonus a position other than 0 can carry.
    @inlinable var maxInnerBonus: UInt8 {
        max(max(bonusAfterDelimiter, bonusCamel), max(bonusDigitStart, bonusAfterDigit))
    }

    /// 0 upper, 1 lower (and every byte >= 0x80), 2 digit, 3 delimiter.
    @inlinable static func charClass(_ c: UInt8) -> Int {
        if c >= 65 && c <= 90 { return 0 }
        if (c >= 97 && c <= 122) || c >= 128 { return 1 }
        if c >= 48 && c <= 57 { return 2 }
        return 3
    }

    /// Bonus of a position given the ORIGINAL (not lowercased) previous and current byte.
    @inlinable func bonus(index: Int, previous: UInt8, current: UInt8) -> UInt8 {
        if index == 0 { return bonusNameStart }
        let a = ScoringConfig.charClass(previous), b = ScoringConfig.charClass(current)
        if a == 3 && b != 3 { return bonusAfterDelimiter }
        if a == 1 && b == 0 { return bonusCamel }
        if a != 2 && b == 2 { return bonusDigitStart }
        if a == 2 && b < 2 { return bonusAfterDigit }
        return 0
    }
}
