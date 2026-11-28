import Foundation

/// One row of the custom-search table.
public struct SearchEngine: Codable, Sendable, Hashable, Identifiable {
    /// Stable identifier. Shipped defaults use short fixed ids ("google");
    /// user-created engines default to a UUID.
    public var id: String
    /// What the user types before the query ("w"). Stored lowercased.
    public var keyword: String
    /// Display name ("Wikipedia").
    public var name: String
    /// http(s) URL containing `{searchTerms}`.
    public var urlTemplate: String
    /// Optional suggestions endpoint template. SearchKit only builds the URL;
    /// it never fetches it.
    public var suggestionsTemplate: String?
    /// Optional hint for the UI's icon lookup (a host, an image URL from an
    /// OpenSearch document, or a symbol name). Opaque to SearchKit.
    public var iconHint: String?

    public init(
        id: String = UUID().uuidString,
        keyword: String,
        name: String,
        urlTemplate: String,
        suggestionsTemplate: String? = nil,
        iconHint: String? = nil
    ) {
        self.id = id
        self.keyword = keyword
        self.name = name
        self.urlTemplate = urlTemplate
        self.suggestionsTemplate = suggestionsTemplate
        self.iconHint = iconHint
    }
}

/// The shipped table. Templates are written from memory of each site's public
/// search URL and have NOT been fetched; the README lists the less certain
/// ones.
public enum DefaultEngines {
    /// Bump when the table changes (informational; stored in the JSON file).
    public static let version = 1

    public static let defaultFallbackIDs = ["google"]

    public static let all: [SearchEngine] = [
        SearchEngine(
            id: "google", keyword: "g", name: "Google",
            urlTemplate: "https://www.google.com/search?q={searchTerms}",
            suggestionsTemplate: "https://suggestqueries.google.com/complete/search?client=firefox&q={searchTerms}",
            iconHint: "google.com"),
        SearchEngine(
            id: "wikipedia", keyword: "w", name: "Wikipedia",
            urlTemplate: "https://en.wikipedia.org/w/index.php?search={searchTerms}",
            suggestionsTemplate: "https://en.wikipedia.org/w/api.php?action=opensearch&format=json&search={searchTerms}",
            iconHint: "wikipedia.org"),
        SearchEngine(
            id: "youtube", keyword: "yt", name: "YouTube",
            urlTemplate: "https://www.youtube.com/results?search_query={searchTerms}",
            suggestionsTemplate: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q={searchTerms}",
            iconHint: "youtube.com"),
        SearchEngine(
            id: "google-maps", keyword: "maps", name: "Google Maps",
            urlTemplate: "https://www.google.com/maps/search/?api=1&query={searchTerms}",
            iconHint: "maps.google.com"),
        SearchEngine(
            id: "google-images", keyword: "img", name: "Google Images",
            urlTemplate: "https://www.google.com/search?tbm=isch&q={searchTerms}",
            iconHint: "images.google.com"),
        SearchEngine(
            id: "amazon", keyword: "a", name: "Amazon",
            urlTemplate: "https://www.amazon.com/s?k={searchTerms}",
            iconHint: "amazon.com"),
        SearchEngine(
            id: "ebay", keyword: "ebay", name: "eBay",
            urlTemplate: "https://www.ebay.com/sch/i.html?_nkw={searchTerms}",
            iconHint: "ebay.com"),
        SearchEngine(
            id: "aliexpress", keyword: "ali", name: "AliExpress",
            urlTemplate: "https://www.aliexpress.com/wholesale?SearchText={searchTerms}",
            iconHint: "aliexpress.com"),
        SearchEngine(
            id: "github", keyword: "gh", name: "GitHub",
            urlTemplate: "https://github.com/search?q={searchTerms}",
            iconHint: "github.com"),
        SearchEngine(
            id: "stackoverflow", keyword: "so", name: "Stack Overflow",
            urlTemplate: "https://stackoverflow.com/search?q={searchTerms}",
            iconHint: "stackoverflow.com"),
        SearchEngine(
            id: "duckduckgo", keyword: "ddg", name: "DuckDuckGo",
            urlTemplate: "https://duckduckgo.com/?q={searchTerms}",
            suggestionsTemplate: "https://duckduckgo.com/ac/?type=list&q={searchTerms}",
            iconHint: "duckduckgo.com"),
        SearchEngine(
            id: "wolframalpha", keyword: "wa", name: "Wolfram Alpha",
            urlTemplate: "https://www.wolframalpha.com/input?i={searchTerms}",
            iconHint: "wolframalpha.com"),
        SearchEngine(
            id: "google-translate", keyword: "tr", name: "Google Translate",
            urlTemplate: "https://translate.google.com/?sl=auto&tl=en&op=translate&text={searchTerms}",
            iconHint: "translate.google.com"),
        SearchEngine(
            id: "imdb", keyword: "imdb", name: "IMDb",
            urlTemplate: "https://www.imdb.com/find/?q={searchTerms}",
            iconHint: "imdb.com"),
        SearchEngine(
            id: "reddit", keyword: "r", name: "Reddit",
            urlTemplate: "https://www.reddit.com/search/?q={searchTerms}",
            iconHint: "reddit.com"),
    ]
}
