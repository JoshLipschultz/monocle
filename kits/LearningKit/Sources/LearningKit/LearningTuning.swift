import Foundation

/// Every constant LearningKit uses, with the reason for its default.
///
/// Boosts are expressed in **units** of ``scoreUnit``: the smallest gap in the
/// engine's text score that the engine considers "clearly better". The adapter
/// sets ``scoreUnit`` to suit the real scorer; everything else scales with it,
/// so retuning the scorer does not silently change how strong learning is.
public struct LearningTuning: Sendable, Equatable {

    // MARK: Score scale

    /// The smallest text-score gap that counts as a clearly better match.
    /// Default 8: the word-boundary bonus of an fzf-v2-style scorer, i.e. one
    /// word-start hit. Must be finite and > 0.
    public var scoreUnit: Double = 8

    // MARK: Exact-query picks

    /// Saturation ceiling of the per-query pick boost, in units.
    /// `boost(n) = pickBoostMax * (1 - 0.5^n)`: 1 pick = 1.5 units, 2 = 2.25,
    /// 3 = 2.625, approaching 3. Default 3 units: one pick lifts an item over a
    /// rival up to 1.5 units ahead on text (a nudge, not a takeover), a habit
    /// approaches 3 units, and a single stray pick cannot bury a clearly better
    /// match that the user picks the rest of the time.
    public var pickBoostMax: Double = 3

    /// Consecutive picks of the same item for the same query that make it the
    /// hard override for that query, and that a different item needs to take
    /// the override over (anti-flapping). Default 2: from the user's
    /// requirement ("after the same pick twice running it becomes the top
    /// result"). Values < 1 are treated as 1.
    public var overrideRun: Int = 2

    // MARK: Neighbouring queries

    /// Factor applied per character of distance when a pick for query `q` is
    /// carried to a prefix or extension of `q` ("ch" helps "c" and "chr").
    /// Default 0.5: one character away gets half the boost, two get a quarter;
    /// weaker than the exact query so the exact query's learning always wins.
    public var carryPerStep: Double = 0.5

    /// Furthest neighbour distance, in characters (Unicode scalars). Default 2:
    /// at 0.5 per step a third step would be worth 1/8 of the boost, below the
    /// frecency tie-breaker, so it would only cost time.
    public var maxNeighbourDistance: Int = 2

    /// Most neighbour queries consulted per `adjust` call. When more are in
    /// reach, the nearest are kept, then the strongest habit (highest pick
    /// count), then the most recently used; the exact query is not counted.
    /// Default 16: bounds the cost of a short query like "c" in a large store
    /// (each consulted query costs about K x picks integer compares). Clamped
    /// to 0...1,024 (so `Int.max`, "no cap", cannot overflow the walk budget).
    public var maxNeighbourQueries: Int = 16

    // MARK: Global usage (frecency)

    /// Half-life of the usage score. Default 30 days (the user's requirement;
    /// Alfred uses a 4-week window). Stored as one decayed value + timestamp, so
    /// nothing is recomputed on a schedule.
    public var frecencyHalfLife: TimeInterval = 30 * 86_400

    /// Maximum usage bonus, in units. Default 0.5: strictly below 1 unit, so
    /// usage alone can never beat a clearly better text match; it reorders
    /// near-ties only. Values >= 1 are clamped below 1.
    public var frecencyBonusMax: Double = 0.5

    /// Decayed use count at which the usage bonus reaches half of its maximum
    /// (`bonus = max * s / (s + saturation)`). Default 10: an item used about
    /// daily sits near the cap, an item used once a month gets a small nudge.
    public var frecencySaturation: Double = 10

    // MARK: Size bounds and staleness

    /// Most learned queries kept. Default 2,000: years of typing at a few new
    /// abbreviations a day; a few hundred KB of JSON at most.
    public var maxQueries: Int = 2_000

    /// Most items remembered per query. Default 8: the visible result rows; the
    /// override owner and the last-picked item are never the ones evicted.
    public var maxPicksPerQuery: Int = 8

    /// Most items with usage data. Default 5,000: comfortably more than the
    /// apps plus the files a person actually opens. When over the cap,
    /// unreferenced items are evicted first, then items that are only picked,
    /// and override owners last; least used first within each group.
    public var maxItems: Int = 5_000

    /// When over a cap, evict down to this fraction of it, so compaction (which
    /// rebuilds indexes) is amortised rather than run on every pick. Default 0.9.
    public var evictionTarget: Double = 0.9

    /// A query, or one pick inside a query, this much older than the user's
    /// latest activity is forgotten at the next compaction (load, forget, or a
    /// cap crossed). Never a query's override owner or current run holder.
    /// Age is measured against `min(now, newest stored timestamp)`, so a long
    /// absence or one launch with a wrong clock never wipes learning.
    /// Default 365 days: a taught abbreviation survives a long holiday.
    public var maxQueryAge: TimeInterval = 365 * 86_400

    /// Usage score below which an item not referenced by any query is dropped.
    /// Default 0.01: one use decays to this after about 6.6 half-lives (200 days).
    public var frecencyFloor: Double = 0.01

    /// Longest normalised query (UTF-8 bytes) that is learned. Default 64:
    /// launcher queries are short; longer text is not an abbreviation.
    public var maxQueryBytes: Int = 64

    /// Longest item id (UTF-8 bytes) that is stored. Default 1,024: PATH_MAX
    /// on macOS. Also bounds the file: 5,000 items x 1 KB + 2,000 queries is
    /// about 6 MB, under ``maxFileBytes`` (and writes are trimmed to fit anyway).
    public var maxItemIDBytes: Int = 1_024

    // MARK: Persistence

    /// Delay between the first unsaved change and the write. Default 2 s:
    /// several picks in a row cost one write, and at most 2 s of learning is
    /// lost if the process is killed (call `flush()` on normal quit).
    public var saveDebounce: TimeInterval = 2

    /// A stored file larger than this is treated as corrupt, and the store
    /// never writes a larger one (it trims its least valuable entries from the
    /// saved snapshot first). Default 8 MB: about 13x the file the caps produce
    /// with realistic ~100-byte paths, above the ~6 MB worst case of 1 KB ids.
    public var maxFileBytes: Int = 8 * 1_024 * 1_024

    public init() {}

    // MARK: Derived, sanitised values (internal)

    var unit: Double { scoreUnit.isFinite && scoreUnit > 0 ? scoreUnit : 8 }
    var run: Int { max(1, overrideRun) }
    var carry: Double { carryPerStep.isFinite ? min(max(carryPerStep, 0), 1) : 0.5 }
    var distance: Int { min(max(maxNeighbourDistance, 0), 8) }
    var neighbourCap: Int { min(max(0, maxNeighbourQueries), 1_024) }
    var halfLife: Double { frecencyHalfLife.isFinite && frecencyHalfLife > 0 ? frecencyHalfLife : 30 * 86_400 }
    var usageMax: Double {
        guard frecencyBonusMax.isFinite, frecencyBonusMax > 0 else { return 0 }
        return min(frecencyBonusMax, 0.999)
    }
    var usageSaturation: Double { frecencySaturation.isFinite && frecencySaturation > 0 ? frecencySaturation : 10 }
    var pickMax: Double { pickBoostMax.isFinite && pickBoostMax > 0 ? pickBoostMax : 0 }
}
