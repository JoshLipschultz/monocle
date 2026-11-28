import Foundation
import MonocleCore

/// The actions of an answer row. This module owns `.calculation`, so it marks the default.
///
/// - **Copy Result** (Return): the result as shown, "1,234.5" or "92.35 EUR", then the launcher hides.
/// - **Copy Number**: the bare number, "1234.5" or "92.35", for pasting into a spreadsheet or
///   code. Offered only when it differs from the result as shown.
/// - **Continue Calculating**: puts the result in the search field to carry on from ("× 2",
///   "in miles"). It keeps the "=" if the query was typed with one.
///
/// None of them counts as a pick: the answer row is always first, so there is nothing to learn,
/// and every sum ever copied would otherwise become a remembered query.
@MainActor
final class CalcActions: ActionProvider {
    static let copyResult: ActionID = "copyResult"
    static let copyNumber: ActionID = "copyNumber"
    static let continueCalculating: ActionID = "continueCalculating"

    private weak var provider: CalcProvider?

    init(provider: CalcProvider?) { self.provider = provider }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.kind == .calculation, item.providerID == CalcProvider.providerID else { return [] }
        let shown = item.title
        let number = item.payload.text ?? shown

        var list = [
            Action(id: CalcActions.copyResult, title: "Copy Result", subtitle: shown, icon: .symbol("doc.on.doc"),
                   isDefault: true, countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(shown)
                return .dismiss
            },
        ]
        if number != shown {
            list.append(Action(id: CalcActions.copyNumber, title: "Copy Number", subtitle: number,
                               icon: .symbol("number"), countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(number)
                return .dismiss
            })
        }
        list.append(Action(id: CalcActions.continueCalculating, title: "Continue Calculating",
                           subtitle: "Puts the result in the search field", icon: .symbol("text.cursor"),
                           countsAsPick: false) { [weak provider] ctx in
            // The result as shown keeps its unit ("92.35 EUR"); fall back to the bare number
            // should the calculator not read its own display back.
            let text = provider?.canRead(shown) == true ? shown : number
            return .setQuery(ctx.query.hasPrefix(CalcProvider.keyword.prefix) ? CalcProvider.keyword.prefix + text : text)
        })
        return list
    }
}
