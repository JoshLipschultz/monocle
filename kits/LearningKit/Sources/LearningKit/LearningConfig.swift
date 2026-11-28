import Foundation

/// Tuning for the learning store. Every constant is documented with the
/// reason for its default. Out-of-range values are forced into range by
/// `sanitized`, which the store applies on construction.
///
/// All score bonuses are expressed as multiples of `clearTextMargin`, the
/// host's own unit for "clearly better text match". The kit never needs to
/// know the engine's score scale beyond that one number.
public struct LearningConfig: Sendable, Equatable {

    // MARK: Score scale (required)

    /// The difference in engine text score that counts as a *clearly* better
    /// match, in the engine's own units (for an fzf-style scorer, roughly the
    /// value of one word-start bonus). Required because the engine's scale is
    /// not known to the kit. Must be positive and finite; a bad value becomes 1.
    public var clearTextMargin: Double

    // MARK: Per-query picks

    /// Picks of the same item in a row, for the same exact query, that make it
    /// a hard override (ranked first regardless of text score). Default 2,
    /// straight from the requirement ("after the same pick twice running it
    /// becomes the top result"). The same run length of a *different* item is
    /// needed to take the override away, which is the anti-flapping rule.
    public var overrideRunLength: Int = 2

    /// Bonus, in margins, for a fully saturated learned pick (boost 1). Default
    /// 2: one pick (boost 0.5) adds one margin, enough to overtake a slightly
    /// better match but not a much better one; repeated picks approach two
    /// margins. Before the override kicks in, learning is a nudge, not a rule.
    public var boostWeight: Double = 2

    /// Growth of the per-query boost: after n picks the boost is
    /// `1 - (1 - boostGrowth)^n`. Default 0.5 gives 0.5, 0.75, 0.875, ...:
    /// each pick helps, the first the most, and it saturates below 1.
    public var boostGrowth: Double = 0.5

    /// Half-life of a learned pick's boost since that pair was last picked.
    /// Default 90 days: a habit from last season still helps, but fades unless
    /// it is reinforced. This is the kit's own choice (the brief only asks for
    /// decay with distance); the override itself never decays.
    public var boostHalfLife: TimeInterval = 90 * 86_400

    // MARK: Neighbour carry

    /// Share of a learned boost carried to a query one character shorter or
    /// longer; at distance d the share is `carryFactor^d`. Default 0.5, so
    /// learning "ch" gives "c" and "chr" half the boost and "chro" a quarter.
    /// Carried boosts combine by maximum, never sum, and never make an override.
    public var carryFactor: Double = 0.5

    /// Furthest distance, in characters (Unicode scalars of the normalised
    /// query), that a boost carries. Default 3: beyond that the share is at
    /// most 1/16 and the queries are different words. Clamped to 0...8.
    public var maxCarryDistance: Int = 3

    /// Upper bound on learned longer queries examined per keystroke when
    /// carrying boosts down to a short query ("c" may have many learned
    /// extensions). Default 32 keeps the worst case bounded; see the README
    /// for the cost.
    public var maxExtensionsScanned: Int = 32

    // MARK: Global usage (frecency)

    /// Half-life of the per-item usage score. Default 30 days, from the spec.
    public var usageHalfLife: TimeInterval = 30 * 86_400

    /// Decayed pick count at which the usage bonus reaches half its maximum:
    /// bonus share = s / (s + usageHalfSaturation). Default 3 picks, so a
    /// handful of recent uses separates an item from a never-used one, while
    /// heavy use cannot run away.
    public var usageHalfSaturation: Double = 3

    /// Maximum usage bonus, in margins. Default 0.5. Clamped to
    /// 0...`maxUsageWeight`, so usage alone can never overturn a clearly
    /// better text match: it is tie-breaker-sized by construction.
    public var usageWeight: Double = 0.5

    /// Hard ceiling for `usageWeight` (0.9 margins, strictly below one).
    public static let maxUsageWeight: Double = 0.9

    // MARK: Bounds

    /// Normalised queries longer than this many UTF-8 bytes are not learned
    /// (the pick still counts toward usage). Default 64: real launcher queries
    /// are short, and this bounds the keystroke work and the file size.
    public var maxQueryBytes: Int = 64

    /// Item ids longer than this many UTF-8 bytes are ignored. Default 4096,
    /// the longest path macOS accepts (PATH_MAX is 1024, but bundle-relative
    /// ids can be built on top of it); anything longer is malformed input.
    public var maxItemIDBytes: Int = 4_096

    /// Items remembered per query; the least recently picked (never the
    /// override owner) is dropped. Default 8: nobody habitually picks more
    /// than a few different things for one exact abbreviation.
    public var maxPicksPerQuery: Int = 8

    /// Learned queries kept; when exceeded, the least recently picked tenth
    /// is evicted in one pass. Default 2000. With 60-byte path ids, a store
    /// of about 1500 queries and 3400 usage items is about 600 KB of JSON.
    public var maxQueries: Int = 2_000

    /// Items with usage kept; when exceeded, the lowest-scoring tenth is
    /// evicted. Default 5000.
    public var maxUsageItems: Int = 5_000

    /// A learned query not picked for this long is dropped, override included.
    /// Default 365 days: it also cleans up items that have disappeared.
    public var learnedLifetime: TimeInterval = 365 * 86_400

    /// Usage entries whose decayed score falls below this are dropped.
    /// Default 0.01: a single pick reaches it after about 200 days.
    public var minimumUsageScore: Double = 0.01

    // MARK: Persistence

    /// Delay between the first unsaved mutation and the write. Default 2 s:
    /// a burst of picks costs one write, and at most two seconds of learning
    /// is at risk if the process dies without `flush()`. Forget and reset
    /// write at once regardless.
    public var debounceInterval: TimeInterval = 2

    public init(clearTextMargin: Double) {
        self.clearTextMargin = clearTextMargin
    }

    /// A copy with every value forced into its valid range.
    public var sanitized: LearningConfig {
        var c = self
        func finitePositive(_ v: Double, _ fallback: Double) -> Double {
            v.isFinite && v > 0 ? v : fallback
        }
        func unit(_ v: Double, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, 0), 1) : fallback
        }
        c.clearTextMargin = finitePositive(c.clearTextMargin, 1)
        c.overrideRunLength = min(max(1, c.overrideRunLength), 1_000)
        c.boostWeight = c.boostWeight.isFinite ? min(max(c.boostWeight, 0), 100) : 2
        c.boostGrowth = unit(c.boostGrowth, 0.5)
        c.boostHalfLife = c.boostHalfLife.isNaN || c.boostHalfLife <= 0 ? .infinity : max(c.boostHalfLife, 1)
        c.carryFactor = unit(c.carryFactor, 0)
        c.maxCarryDistance = min(max(0, c.maxCarryDistance), 8)
        c.maxExtensionsScanned = min(max(0, c.maxExtensionsScanned), 1_024)
        c.usageHalfLife = finitePositive(c.usageHalfLife, 30 * 86_400)
        c.usageHalfSaturation = finitePositive(c.usageHalfSaturation, 3)
        c.usageWeight = c.usageWeight.isFinite
            ? min(max(c.usageWeight, 0), LearningConfig.maxUsageWeight) : 0.5
        c.maxQueryBytes = min(max(1, c.maxQueryBytes), 1_024)
        c.maxItemIDBytes = min(max(1, c.maxItemIDBytes), 65_536)
        c.maxPicksPerQuery = min(max(1, c.maxPicksPerQuery), 256)
        c.maxQueries = max(1, c.maxQueries)
        c.maxUsageItems = max(1, c.maxUsageItems)
        c.learnedLifetime = c.learnedLifetime.isNaN || c.learnedLifetime <= 0 ? .infinity : c.learnedLifetime
        c.minimumUsageScore = c.minimumUsageScore.isFinite ? max(c.minimumUsageScore, 0) : 0
        c.debounceInterval = c.debounceInterval.isFinite ? min(max(c.debounceInterval, 0), 3_600) : 2
        return c
    }
}
