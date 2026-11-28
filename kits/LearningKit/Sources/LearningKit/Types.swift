import Foundation

/// What kind of thing a result is. Apps rank ahead of files on equal final
/// scores (spec section 13), and files ahead of anything else.
public enum ItemKind: UInt8, Sendable, Equatable, CaseIterable {
    case app = 0
    case file = 1
    case other = 2
}

/// One row of the engine's top-K, going into and coming out of
/// `LearningStore.adjust(query:candidates:)`.
public struct Candidate: Sendable, Equatable {
    /// Stable item id (file path or bundle id). Compared with `String`
    /// equality, so NFC and NFD spellings of a path are the same item.
    public let id: String
    /// The engine's text score. NaN is treated as the lowest possible score.
    public let textScore: Double
    public let kind: ItemKind

    /// Final score: text score plus learned and usage bonuses. Set by
    /// `adjust`; equal to `textScore` before. After `adjust` the array is in
    /// descending `score` order, so re-sorting by score keeps the order.
    public internal(set) var score: Double
    /// The learned (exact or neighbour) part of `score`, in engine units.
    public internal(set) var learnedBonus: Double
    /// The usage (frecency) part of `score`, in engine units. Always below
    /// `config.clearTextMargin`.
    public internal(set) var usageBonus: Double
    /// True for the one candidate that is the hard override for this exact
    /// query. It is placed first and its score is raised to at least one
    /// margin above every other candidate.
    public internal(set) var isOverride: Bool

    public init(id: String, textScore: Double, kind: ItemKind) {
        self.id = id
        self.textScore = textScore
        self.kind = kind
        self.score = textScore
        self.learnedBonus = 0
        self.usageBonus = 0
        self.isOverride = false
    }
}

/// One stored "typed this, picked that" pair, for a settings screen.
public struct LearnedPick: Sendable, Equatable {
    /// The normalised query.
    public let query: String
    public let item: String
    /// Times this item was picked for this exact query.
    public let count: Int
    public let lastUsed: Date
    /// This item is the hard override for this query.
    public let isOverride: Bool

    public init(query: String, item: String, count: Int, lastUsed: Date, isOverride: Bool) {
        self.query = query
        self.item = item
        self.count = count
        self.lastUsed = lastUsed
        self.isOverride = isOverride
    }
}

/// Global usage of one item, for a settings screen.
public struct UsageEntry: Sendable, Equatable {
    public let item: String
    /// Decayed pick count now (one pick today = 1, halves every 30 days).
    public let score: Double
    public let lastUsed: Date
}

/// What `recordPick` did.
public struct PickOutcome: Sendable, Equatable {
    /// False when only usage was updated (empty or over-long query), or
    /// nothing at all (empty or over-long item id).
    public let learned: Bool
    /// Consecutive picks of this item for this query, including this one.
    public let runLength: Int
    /// The override owner for this query after the pick, if any.
    public let overrideItem: String?

    public init(learned: Bool, runLength: Int, overrideItem: String?) {
        self.learned = learned
        self.runLength = runLength
        self.overrideItem = overrideItem
    }
}

/// What happened when the store read its storage at start-up. The store is
/// usable whatever the outcome.
public enum LoadOutcome: Sendable, Equatable {
    /// Nothing saved yet (or a zero-length file); started empty.
    case empty
    /// Read successfully.
    case loaded(queries: Int, items: Int)
    /// The bytes were unreadable (not JSON, wrong shape, oversized) or from
    /// an unknown format version; started empty. The first write moves the
    /// old file aside instead of overwriting it.
    case recovered(reason: String)
    /// Storage could not be read at all (an I/O or permission error). Started
    /// empty, and writes are disabled for the life of this store so the file,
    /// which may be perfectly good, is never overwritten.
    case readFailed(reason: String)
}
