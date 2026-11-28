import Foundation

/// The kind of a result, used only as the last tie-breaker: on equal final
/// scores a lower `rawValue` ranks first (apps ahead of files, per SPEC §13).
public struct ItemKind: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let app = ItemKind(rawValue: 0)
    public static let folder = ItemKind(rawValue: 1)
    public static let file = ItemKind(rawValue: 2)
    public static let other = ItemKind(rawValue: 255)
}

/// One row of the engine's top-K, going into ``LearningStore/adjust(query:candidates:)``.
///
/// Inputs: ``id``, ``textScore``, ``kind``. Outputs (written by `adjust`):
/// ``score``, ``learnedBoost``, ``usageBonus``, ``isOverride``.
/// The struct holds one `String` and plain values, so reordering it moves a
/// reference, never copies text.
public struct Candidate: Sendable, Equatable {
    /// Stable item id: a file path or a bundle id.
    public var id: String
    /// The engine's text score (higher is better). NaN ranks last.
    public var textScore: Double
    public var kind: ItemKind

    /// Final score: `textScore + learnedBoost + usageBonus`, or for the
    /// override, the best other score plus one unit.
    public internal(set) var score: Double
    /// Boost from picks for this query or a neighbouring one, in score points.
    public internal(set) var learnedBoost: Double
    /// Tie-breaker from global usage, in score points (always < one unit).
    public internal(set) var usageBonus: Double
    /// True for the one item that is the hard override for this exact query.
    public internal(set) var isOverride: Bool

    public init(id: String, textScore: Double, kind: ItemKind = .other) {
        self.id = id
        self.textScore = textScore
        self.kind = kind
        self.score = textScore
        self.learnedBoost = 0
        self.usageBonus = 0
        self.isOverride = false
    }
}
