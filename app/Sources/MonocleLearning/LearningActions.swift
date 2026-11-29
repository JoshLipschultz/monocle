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
        // A recent item on the empty field (SPEC 24): nothing was typed, so what there is to
        // forget is its use, which is what lists it there. Only in the Tab list: Return's
        // default-action lookup never runs it, so it does not pay for the usage sort.
        if context.listing, context.query.isEmpty, let learned = ranker as? LearnedRanker,
           learned.recentItemIDs(limit: LearnedRanker.recentIDsChecked).contains(context.item.id) {
            return [Action(id: .forget, title: "Remove from Recents", subtitle: "Forgets that you used it",
                           icon: .symbol(ForgetActionProvider.symbol), countsAsPick: false) { context in
                (context.host.ranker as? LearnedRanker)?.forgetUse(of: context.item.id)
                return .keepOpen
            }]
        }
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

/// "Assign Abbreviation…" in the Tab list of any item worth coming back to (SPEC 24), beside
/// Forget: the action list's field becomes the input ("Abbreviation for Downloads") and Return
/// saves it, checked against every keyword and abbreviation (`KeywordCatalog`). An item that has
/// one shows "Abbreviation: ff" instead, with Change… and Remove.
@MainActor
final class AbbreviationActionProvider: ActionProvider {
    static let symbol = "textformat.abc"
    /// Rows that are passing content or stand for whatever was typed: nothing to name.
    static let hiddenKinds: Set<MonocleCore.ItemKind> = [.clipboard, .calculation, .text, .action, .noMatchReason,
                                                         MonocleCore.ItemKind("ai.prompt"), MonocleCore.ItemKind("monocle.notice")]

    private let catalog: KeywordCatalog

    init(catalog: KeywordCatalog) { self.catalog = catalog }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard let store = catalog.abbreviations, !AbbreviationActionProvider.hiddenKinds.contains(item.kind),
              !LearnedRanker.learnsUsageOnly(item) else { return [] }
        let catalog = self.catalog
        guard let existing = store.abbreviation(for: item.id) else {
            return [Action(id: .assignAbbreviation, title: "Assign Abbreviation\u{2026}",
                           subtitle: "Typing it always puts \(item.title) first", icon: .symbol(Self.symbol),
                           countsAsPick: false, opensList: true) { context in
                .showActions(title: Self.inputTitle(for: context.item), actions: [Self.save(catalog)])
            }]
        }
        return [Action(id: .assignAbbreviation, title: "Abbreviation: \(existing.text)", icon: .symbol(Self.symbol),
                       countsAsPick: false, opensList: true) { context in
            .showActions(title: "Abbreviation \u{201C}\(existing.text)\u{201D}", actions: [
                Action(id: "abbreviation.change", title: "Change\u{2026}", icon: .symbol("pencil"), countsAsPick: false,
                       opensList: true) { context in
                    .showActions(title: Self.inputTitle(for: context.item), actions: [Self.save(catalog, initial: existing.text)])
                },
                Action(id: "abbreviation.remove", title: "Remove", icon: .symbol("minus.circle"), countsAsPick: false) { context in
                    catalog.abbreviations?.remove(context.item.id)
                    return .notice(.success("\u{201C}\(existing.text)\u{201D} no longer opens \(context.item.title)"))
                },
            ])
        }]
    }

    /// The input list's placeholder.
    static func inputTitle(for item: Item) -> String { "Abbreviation for \(item.title)" }

    /// The one row of the input list: Return saves what is typed, or says why it cannot.
    /// `initial`: the field starts with it, selected (Change…).
    static func save(_ catalog: KeywordCatalog, initial: String = "") -> Action {
        Action(id: "abbreviation.save", title: "Save Abbreviation", icon: .symbol(symbol), countsAsPick: false,
               takesText: true, initialInput: initial) { context in
            if let problem = catalog.assignAbbreviation(context.input, to: context.item) {
                return .notice(.failure(problem.message))
            }
            let typed = KeywordCatalog.normalized(context.input)
            return .notice(.success("Typing \u{201C}\(typed)\u{201D} now opens \(context.item.title)"))
        }
    }
}
