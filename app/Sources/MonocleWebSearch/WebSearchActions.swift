import Foundation
import MonocleCore
import SearchKit

/// The actions of a `.webSearch` row. This module owns the kind, so it marks the default.
///
/// - **Open in Browser** (the default): hands the row's URL to `ActionHost.openURL`.
/// - **Copy Link**: copies the URL its subtitle shows and closes the launcher.
/// - **Search With…**: the same search terms with each of the other engines, as a nested list.
/// - A hint row ("Search Wikipedia", when only the keyword was typed) has one action: it puts the
///   keyword and a space in the search field. Nothing is opened, and it is not a pick.
@MainActor
final class WebSearchActions: ActionProvider {
    private let provider: WebSearchProvider

    init(provider: WebSearchProvider) { self.provider = provider }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.id.provider == WebSearchProvider.providerID else { return [] }
        let result = provider.result(for: item)

        guard let url = item.payload.url else {
            // The hint: there is nothing to open until something follows the keyword.
            guard let keyword = result?.engineID.flatMap({ provider.model.table.engine(id: $0) })?.keyword,
                  !keyword.isEmpty else { return [] }
            let text = keyword + " "
            return [Action(id: "websearch.keyword", title: item.title,
                           subtitle: "Puts “\(keyword)” and a space in the search field",
                           icon: item.icon, isDefault: true, countsAsPick: false) { _ in .setQuery(text) }]
        }

        let link = url.absoluteString
        var list = [
            Action(id: .open, title: "Open in Browser", subtitle: WebSearchActions.openSubtitle(item, result, url),
                   icon: .symbol("globe"), isDefault: true) { ctx in
                ctx.host.openURL(url)
                return .dismiss
            },
            Action(id: "websearch.copyLink", title: "Copy Link", subtitle: link, icon: .symbol("doc.on.doc"),
                   countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(link)
                return .dismiss
            },
        ]
        if let result, !result.query.isEmpty {
            let model = provider.model
            let terms = result.query
            let others = model.searchableEngines().filter { $0.id != result.engineID }
            if !others.isEmpty {
                let hosts = others.map { model.host(of: $0) }
                let table = model.table
                list.append(Action(id: "websearch.searchWith", title: "Search With…",
                                   subtitle: "Looks for the same text somewhere else",
                                   icon: .symbol("text.magnifyingglass")) { _ in
                    .showActions(title: "Search for “\(WebSearchText.shortened(terms))” with",
                                 actions: zip(others, hosts).compactMap { engine, host in
                        guard let target = table.searchURL(engineID: engine.id, query: terms) else { return nil }
                        return Action(id: ActionID(rawValue: "websearch.searchWith:" + engine.id), title: engine.name,
                                      subtitle: host, icon: .symbol("magnifyingglass")) { ctx in
                            ctx.host.openURL(target)
                            return .dismiss
                        }
                    })
                })
            }
        }
        return list
    }

    /// What Return does, said once more in the action list: a search names its site, an address is shown whole.
    private static func openSubtitle(_ item: Item, _ result: SearchResult?, _ url: URL) -> String {
        guard let result, result.kind != .openURL, let host = url.host else { return url.absoluteString }
        return "Searches \(host) for “\(WebSearchText.shortened(result.query))”"
    }
}
