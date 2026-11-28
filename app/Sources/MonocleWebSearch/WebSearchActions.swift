import Foundation
import MonocleCore
import SearchKit

/// The actions of a `.webSearch` row. This module owns the kind, so it marks the default.
///
/// - **Open in Browser** (the default): hands the row's URL to `ActionHost.openURL`. A search on
///   a chosen engine (by keyword or in its scope, a recent search, a Search With… target) is
///   remembered in that engine's recent searches, unless its history is off. A fallback search
///   under ordinary text and a typed address are not.
/// - **Copy Link**: copies the URL its subtitle shows and closes the launcher.
/// - **Search With…**: the same search terms with each of the other engines, as a nested list.
/// - **Remove from Recent Searches**, on a recent search.
/// - An engine row ("eBay", Tab ⇥) is entered with Tab by the launcher. Its one action, Return,
///   puts the keyword and a space in the field, which enters the scope for a keyword of two
///   letters or more; for a one-letter keyword the scope begins with the next character typed.
@MainActor
final class WebSearchActions: ActionProvider {
    private let provider: WebSearchProvider

    init(provider: WebSearchProvider) { self.provider = provider }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.id.provider == WebSearchProvider.providerID else { return [] }
        let row = provider.row(for: item)
        let model = provider.model

        guard let url = item.payload.url else {
            // The engine itself: there is nothing to open until something is typed in its scope.
            guard row?.kind == .engine, let engineID = row?.engineID,
                  let keyword = model.keywordByEngine[engineID], !keyword.isEmpty else { return [] }
            let text = keyword + " "
            return [Action(id: "websearch.keyword", title: item.subtitle,
                           subtitle: "Puts “\(keyword)” and a space in the search field",
                           icon: item.icon, isDefault: true) { _ in .setQuery(text) }]
        }

        // Searches on a chosen engine are remembered when opened; a recent search is not learned
        // as a pick, so it never climbs above the submit row of its scope.
        let remembered: (engineID: String, terms: String)? = {
            guard let row, let engineID = row.engineID, row.kind == .search || row.kind == .recent else { return nil }
            return (engineID, row.terms)
        }()
        let link = url.absoluteString
        var list = [
            Action(id: .open, title: "Open in Browser", subtitle: WebSearchActions.openSubtitle(row, url),
                   icon: .symbol("globe"), isDefault: true, countsAsPick: row?.kind != .recent) { ctx in
                ctx.host.openURL(url)
                if let remembered { model.recordSearch(remembered.terms, engineID: remembered.engineID) }
                return .dismiss
            },
            Action(id: "websearch.copyLink", title: "Copy Link", subtitle: link, icon: .symbol("link"),
                   countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(link)
                return .dismiss
            },
        ]
        if let row, !row.terms.isEmpty {
            let terms = row.terms
            let others = model.searchableEngines().filter { $0.id != row.engineID }
            if !others.isEmpty {
                let hosts = others.map { model.host(of: $0) }
                let table = model.active
                list.append(Action(id: "websearch.searchWith", title: "Search With…",
                                   subtitle: "Looks for the same text somewhere else",
                                   icon: .symbol("text.magnifyingglass"), opensList: true) { _ in
                    .showActions(title: "Search for “\(WebSearchText.shortened(terms))” with",
                                 actions: zip(others, hosts).compactMap { engine, host in
                        guard let target = table.searchURL(engineID: engine.id, query: terms) else { return nil }
                        return Action(id: ActionID(rawValue: "websearch.searchWith:" + engine.id), title: engine.name,
                                      subtitle: host, icon: model.icon(engineID: engine.id)) { ctx in
                            ctx.host.openURL(target)
                            model.recordSearch(terms, engineID: engine.id)
                            return .dismiss
                        }
                    })
                })
            }
        }
        if let row, row.kind == .recent, let engineID = row.engineID {
            let terms = row.terms
            list.append(Action(id: "websearch.forget", title: "Remove from Recent Searches",
                               subtitle: "Only from this list; nothing else is changed",
                               icon: .symbol("xmark.circle"), countsAsPick: false) { _ in
                model.forget(terms, engineID: engineID)
                return .keepOpen
            })
        }
        return list
    }

    /// What Return does, said once more in the action list: a search names its site, an address is shown whole.
    private static func openSubtitle(_ row: WebSearchProvider.Row?, _ url: URL) -> String {
        guard let row, row.kind != .address, let host = url.host.map(WebSearchModel.bareHost) else { return url.absoluteString }
        return "Searches \(host) for “\(WebSearchText.shortened(row.terms))”"
    }
}
