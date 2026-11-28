import Foundation

/// The one agreed form of "Browse Into" (SPEC 4): how a folder becomes text
/// in the search field, and how that text is read back.
///
/// - MonocleActions' Browse Into action for a `.folder` item returns
///   `.setQuery(BrowseQuery.text(forFolder: path))` with `countsAsPick: false`.
/// - MonocleFiles declares `BrowseQuery.keywords` (exclusive, no space needed),
///   so while the field starts with "~/" or "/" only the files provider
///   answers. It calls `BrowseQuery.parse(query)` and lists the children of
///   `folder` whose names match `filter` (all of them, by name, when the filter
///   is empty). Tab on a child folder offers Browse Into again; deleting back
///   over a "/" goes up a level.
public enum BrowseQuery {
    /// "~/" (the home folder) and "/" (an absolute path). Longest first, as the router matches.
    public static let keywords = [
        ProviderKeyword(prefix: "~/", requiresSpace: false, exclusive: true, title: "Browse the home folder"),
        ProviderKeyword(prefix: "/", requiresSpace: false, exclusive: true, title: "Browse a folder"),
    ]

    /// The search-field text that browses into `path`: home-relative when it is
    /// inside the home folder, always ending in "/".
    public static func text(forFolder path: String, home: String = NSHomeDirectory()) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        if p == home { return "~/" }
        if p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
        return p == "/" ? "/" : p + "/"
    }

    /// The folder to list and the text to filter its children by, from a query
    /// routed through one of `keywords`; nil for any other query.
    public static func parse(_ query: Query, home: String = NSHomeDirectory()) -> (folder: String, filter: String)? {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return nil }
        let base = keyword.prefix == "~/" ? home : ""
        // `query.text` is what follows the keyword: "Documents/Plans/bud".
        guard let slash = query.text.lastIndex(of: "/") else {
            return (base.isEmpty ? "/" : base, query.text)
        }
        let dir = String(query.text[..<slash]), filter = String(query.text[query.text.index(after: slash)...])
        return (base + "/" + dir, filter)
    }
}
