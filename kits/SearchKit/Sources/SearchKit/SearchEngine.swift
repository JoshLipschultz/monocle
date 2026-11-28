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

    // Presentation (see `presentation`). nil means "derive it": a user-added
    // engine needs none of these, and an invalid stored value is ignored
    // rather than dropping the row.

    /// Tile colour, sRGB `#RRGGBB`.
    public var colorHex: String?
    /// One to three characters drawn on the tile ("G", "eB", "Ali").
    public var monogram: String?
    /// SF Symbol name the UI may use where a monogram tile does not fit.
    public var symbolName: String?

    // Per-engine settings (see `settings` on `SearchTable`). nil means the
    // default, so only a change from it is stored.

    /// Live suggestions. Default false for every engine: turning it on means
    /// the app sends each keystroke typed in this engine's mode to the site.
    public var suggestionsEnabled: Bool?
    /// Recent searches kept on this Mac. Default true.
    public var historyEnabled: Bool?

    public init(
        id: String = UUID().uuidString,
        keyword: String,
        name: String,
        urlTemplate: String,
        suggestionsTemplate: String? = nil,
        iconHint: String? = nil,
        colorHex: String? = nil,
        monogram: String? = nil,
        symbolName: String? = nil,
        suggestionsEnabled: Bool? = nil,
        historyEnabled: Bool? = nil
    ) {
        self.id = id
        self.keyword = keyword
        self.name = name
        self.urlTemplate = urlTemplate
        self.suggestionsTemplate = suggestionsTemplate
        self.iconHint = iconHint
        self.colorHex = colorHex
        self.monogram = monogram
        self.symbolName = symbolName
        self.suggestionsEnabled = suggestionsEnabled
        self.historyEnabled = historyEnabled
    }

    /// Whether live suggestions are on (default false).
    public var isSuggestionsEnabled: Bool { suggestionsEnabled ?? false }
    /// Whether searches on this engine are remembered (default true).
    public var isHistoryEnabled: Bool { historyEnabled ?? true }
}

/// The shipped table. Templates are written from memory of each site's public
/// search URL and have NOT been fetched; the README lists the less certain
/// ones.
public enum DefaultEngines {
    /// Bump when the table changes (informational; stored in the JSON file).
    public static let version = 2

    public static let defaultFallbackIDs = ["google"]

    public static let all: [SearchEngine] = [
        SearchEngine(
            id: "google", keyword: "g", name: "Google",
            urlTemplate: "https://www.google.com/search?q={searchTerms}",
            suggestionsTemplate: "https://suggestqueries.google.com/complete/search?client=firefox&q={searchTerms}",
            iconHint: "google.com",
            colorHex: "#1A73E8", monogram: "G", symbolName: "magnifyingglass"),
        SearchEngine(
            id: "wikipedia", keyword: "w", name: "Wikipedia",
            urlTemplate: "https://en.wikipedia.org/w/index.php?search={searchTerms}",
            suggestionsTemplate: "https://en.wikipedia.org/w/api.php?action=opensearch&format=json&search={searchTerms}",
            iconHint: "wikipedia.org",
            colorHex: "#3A3A3C", monogram: "W", symbolName: "book.closed"),
        SearchEngine(
            id: "youtube", keyword: "yt", name: "YouTube",
            urlTemplate: "https://www.youtube.com/results?search_query={searchTerms}",
            suggestionsTemplate: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q={searchTerms}",
            iconHint: "youtube.com",
            colorHex: "#E00000", monogram: "YT", symbolName: "play.rectangle.fill"),
        SearchEngine(
            id: "google-maps", keyword: "maps", name: "Google Maps",
            urlTemplate: "https://www.google.com/maps/search/?api=1&query={searchTerms}",
            iconHint: "maps.google.com",
            colorHex: "#188038", monogram: "Ma", symbolName: "map"),
        SearchEngine(
            id: "google-images", keyword: "img", name: "Google Images",
            urlTemplate: "https://www.google.com/search?tbm=isch&q={searchTerms}",
            iconHint: "images.google.com",
            colorHex: "#D93025", monogram: "Img", symbolName: "photo"),
        SearchEngine(
            id: "amazon", keyword: "a", name: "Amazon",
            urlTemplate: "https://www.amazon.com/s?k={searchTerms}",
            iconHint: "amazon.com",
            colorHex: "#FF9900", monogram: "Am", symbolName: "cart"),
        SearchEngine(
            id: "ebay", keyword: "ebay", name: "eBay",
            urlTemplate: "https://www.ebay.com/sch/i.html?_nkw={searchTerms}",
            iconHint: "ebay.com",
            colorHex: "#0064D2", monogram: "eB", symbolName: "tag"),
        SearchEngine(
            id: "aliexpress", keyword: "ali", name: "AliExpress",
            urlTemplate: "https://www.aliexpress.com/wholesale?SearchText={searchTerms}",
            iconHint: "aliexpress.com",
            colorHex: "#D72C04", monogram: "Ali", symbolName: "bag"),
        SearchEngine(
            id: "github", keyword: "gh", name: "GitHub",
            urlTemplate: "https://github.com/search?q={searchTerms}",
            iconHint: "github.com",
            colorHex: "#24292F", monogram: "GH", symbolName: "chevron.left.forwardslash.chevron.right"),
        SearchEngine(
            id: "stackoverflow", keyword: "so", name: "Stack Overflow",
            urlTemplate: "https://stackoverflow.com/search?q={searchTerms}",
            iconHint: "stackoverflow.com",
            colorHex: "#F48024", monogram: "SO", symbolName: "questionmark.bubble"),
        SearchEngine(
            id: "duckduckgo", keyword: "ddg", name: "DuckDuckGo",
            urlTemplate: "https://duckduckgo.com/?q={searchTerms}",
            suggestionsTemplate: "https://duckduckgo.com/ac/?type=list&q={searchTerms}",
            iconHint: "duckduckgo.com",
            colorHex: "#C9472A", monogram: "DDG", symbolName: "magnifyingglass"),
        SearchEngine(
            id: "wolframalpha", keyword: "wa", name: "Wolfram Alpha",
            urlTemplate: "https://www.wolframalpha.com/input?i={searchTerms}",
            iconHint: "wolframalpha.com",
            colorHex: "#DD1100", monogram: "WA", symbolName: "function"),
        SearchEngine(
            id: "google-translate", keyword: "tr", name: "Google Translate",
            urlTemplate: "https://translate.google.com/?sl=auto&tl=en&op=translate&text={searchTerms}",
            iconHint: "translate.google.com",
            colorHex: "#4285F4", monogram: "Tr", symbolName: "character.bubble"),
        SearchEngine(
            id: "imdb", keyword: "imdb", name: "IMDb",
            urlTemplate: "https://www.imdb.com/find/?q={searchTerms}",
            iconHint: "imdb.com",
            colorHex: "#F5C518", monogram: "IM", symbolName: "film"),
        SearchEngine(
            id: "reddit", keyword: "r", name: "Reddit",
            urlTemplate: "https://www.reddit.com/search/?q={searchTerms}",
            iconHint: "reddit.com",
            colorHex: "#FF4500", monogram: "R", symbolName: "bubble.left.and.bubble.right"),
        // Added in table version 2 (SPEC §16). Appended so existing indexes hold.
        SearchEngine(
            id: "hackernews", keyword: "hn", name: "Hacker News",
            urlTemplate: "https://hn.algolia.com/?query={searchTerms}",
            iconHint: "news.ycombinator.com",
            colorHex: "#FF6600", monogram: "HN", symbolName: "newspaper"),
        SearchEngine(
            id: "mdn", keyword: "mdn", name: "MDN",
            urlTemplate: "https://developer.mozilla.org/en-US/search?q={searchTerms}",
            iconHint: "developer.mozilla.org",
            colorHex: "#15141A", monogram: "MDN", symbolName: "book"),
        SearchEngine(
            id: "etsy", keyword: "etsy", name: "Etsy",
            urlTemplate: "https://www.etsy.com/search?q={searchTerms}",
            iconHint: "etsy.com",
            colorHex: "#F1641E", monogram: "Et", symbolName: "basket"),
        SearchEngine(
            id: "bing", keyword: "bing", name: "Bing",
            urlTemplate: "https://www.bing.com/search?q={searchTerms}",
            iconHint: "bing.com",
            colorHex: "#00809D", monogram: "B", symbolName: "magnifyingglass"),
    ]
}
