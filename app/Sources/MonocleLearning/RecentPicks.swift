import Foundation
import LearningKit
import MonocleCore

extension LearnedRanker {
    /// The items picked under exactly `query`, most recent first (`Ranker.recentPicks`): Move
    /// to…'s recent destinations are the folders picked under 'monocle.dest'. Read from the
    /// learned picks, which are ordered by when each was last picked (the kit's own order for a
    /// query is by count, which would not put the last choice first). Asked when a list is
    /// shown, never on a keystroke.
    func recentPicks(forQuery query: String, limit: Int) -> [ItemID] {
        guard isEnabled, limit > 0 else { return [] }
        let key = QueryNormalizer.normalize(query)
        var out: [ItemID] = []
        for row in learnedPicks() where row.query == key {
            guard let id = row.itemID else { continue }
            out.append(id)
            if out.count == limit { break }
        }
        return out
    }
}
