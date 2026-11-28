import Foundation
import MonocleCore

/// "Forget Learned Pick" in the Tab list of any row the ranker ranks higher for the typed text.
/// Registered for all kinds at the agreed low priority, so it sits under the row's own actions.
/// It asks and acts through `context.host.ranker` only.
@MainActor
final class ForgetActionProvider: ActionProvider {
    static let symbol = "arrow.uturn.backward"

    func actions(for context: ActionContext) -> [Action] {
        let ranker = context.host.ranker
        let remembers = (ranker as? LearnedRanker)?.hasMemory(of: context.item, query: context.query)
            ?? ranker.hasMemory(of: context.item.id, query: context.query)
        guard remembers else { return [] }
        let typed = Query.key(for: context.query)
        return [Action(id: .forget, title: "Forget Learned Pick",
                       subtitle: "Stops ranking this result higher for “\(typed)”",
                       icon: .symbol(ForgetActionProvider.symbol), countsAsPick: false) { context in
            context.host.ranker.forget(itemID: context.item.id, query: context.query)
            return .keepOpen
        }]
    }
}
