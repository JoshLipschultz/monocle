import Foundation

/// A keyword or prefix a provider claims in the search field ("=" for maths,
/// "w" for Wikipedia). The input parser routes on these (SPEC 8.5).
public struct ProviderKeyword: Hashable, Sendable {
    /// What the text must start with. Compared case-insensitively.
    public var prefix: String
    /// true: "w cats" (the prefix must be followed by a space). false: "=2+2".
    public var requiresSpace: Bool
    /// true: only the declaring provider answers while the keyword is active.
    /// false: the provider gets `Query.keyword` set and everyone else still answers the raw text.
    public var exclusive: Bool
    /// Shown by settings and help.
    public var title: String

    public init(prefix: String, requiresSpace: Bool, exclusive: Bool = true, title: String = "") {
        self.prefix = prefix
        self.requiresSpace = requiresSpace
        self.exclusive = exclusive
        self.title = title
    }
}

/// What the user typed, after keyword routing.
public struct Query: Sendable, Equatable {
    /// Exactly the text of the search field.
    public let raw: String
    /// The text to match: `raw` without the keyword (and its space) for the
    /// provider that owns the keyword, `raw` itself for everyone else.
    public let text: String
    /// The keyword this provider declared and the text starts with, if any.
    public let keyword: ProviderKeyword?

    public init(raw: String, text: String? = nil, keyword: ProviderKeyword? = nil) {
        self.raw = raw
        self.text = text ?? raw
        self.keyword = keyword
    }
    public var isEmpty: Bool { text.isEmpty }
}

/// How rows from different providers are ordered against each other.
///
/// The final order is: `pin` descending, then `score` descending, then the
/// kind's rank (apps before everything else, files and folders last), then
/// `tieBreak` descending, then the shorter title, then the id. Scores are on the engine scale: roughly
/// `ScoringConfig.matchBase` plus bonuses per matched query character
/// (about 16-50 per character with the shipped configs). A provider without an
/// engine uses `ScoreScale` to place its rows.
public struct Candidate: Sendable, Equatable {
    public var item: Item
    public var score: Int32
    /// 0 for ordinary rows. See `PinLevel`.
    public var pin: Int32
    /// Orders rows of the same kind whose scores are equal; higher is earlier.
    /// For signals that must never outvote the text score or the kind order: a
    /// file's modified date (days since 1970, say) when it has no usage history,
    /// or recency from the ranker. 0 when there is nothing to say.
    public var tieBreak: Int32

    public init(item: Item, score: Int32, pin: Int32 = PinLevel.none, tieBreak: Int32 = 0) {
        self.item = item
        self.score = score
        self.pin = pin
        self.tieBreak = tieBreak
    }
}

/// Tiers that override the score.
public enum PinLevel {
    /// "Search the web for ...": always below real matches.
    public static let fallback: Int32 = -100
    public static let none: Int32 = 0
    /// An inline answer the provider is sure about (2+2 = 4): above ordinary matches.
    public static let answer: Int32 = 100
    /// A learned pick for exactly this query (the ranker's override): above everything.
    public static let learned: Int32 = 200
}

/// Scores for providers that do not run the engine.
public enum ScoreScale {
    /// About what the engine gives a query matched as a prefix of a name.
    public static func prefixMatch(queryLength: Int, config: ScoringConfig = .apps) -> Int32 {
        let n = Int32(max(1, queryLength))
        return config.matchBase * n + Int32(config.bonusNameStart) * config.firstCharMultiplier + config.consecutive * (n - 1)
    }
    /// A weak match: below any prefix match of the same query.
    public static func weakMatch(queryLength: Int) -> Int32 { ScoringConfig.apps.matchBase * Int32(max(1, queryLength)) / 2 }
}

public struct ProviderStatus: Sendable, Equatable {
    public var itemCount: Int
    public var isIndexing: Bool
    /// One line for the status menu or the index window, if the provider has something to say.
    public var message: String?
    public init(itemCount: Int = 0, isIndexing: Bool = false, message: String? = nil) {
        self.itemCount = itemCount
        self.isIndexing = isIndexing
        self.message = message
    }
}

/// What a provider may ask of the app. Passed to `start(host:)`.
@MainActor
public protocol ProviderHost: AnyObject {
    var storage: StorageRoot { get }
    var settings: Settings { get }
    var clock: any MonocleClock { get }
    /// The provider's index or its keywords changed: keywords are read again and,
    /// if the panel is showing a query, it is re-run.
    func providerDidChange(_ id: ProviderID)
    /// Ask the UI to render these icons now, off the keystroke path.
    func prewarmIcons(_ icons: [ItemIcon])
}

/// A source of result rows (SPEC 8.1, 8.2).
///
/// Everything here runs on the main actor. `query(_:into:)` is the same-frame
/// path: it is called inside the keystroke, so it must not block, do I/O or
/// load icons; budget well under a millisecond. Anything slower (disk, network,
/// a subprocess) goes through `queryStream`, whose batches are merged below the
/// rows the user already sees.
@MainActor
public protocol Provider: AnyObject {
    var id: ProviderID { get }
    /// Keywords or prefixes this provider claims. Read at registration, and again
    /// each time the provider calls `host.providerDidChange` (a user-edited keyword table).
    var keywords: [ProviderKeyword] { get }
    var status: ProviderStatus { get }

    /// Build or load the index. Called once at launch; return quickly and index in the background.
    func start(host: any ProviderHost)
    func stop()
    /// Throw the index away and rebuild it (status menu > Reindex).
    func reindex()

    /// Synchronous, same-frame results. Append to `results`; do not reorder or remove what is there.
    func query(_ query: Query, into results: inout [Candidate])
    /// Streamed results, or nil if this provider has none for the query. The
    /// stream is cancelled (its task is cancelled and the stream dropped) when the query changes.
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>?
    /// The current item for an id this provider issued earlier, or nil if it is
    /// gone. Lets the ranker bring back a learned pick that the top-K cut off.
    func item(for id: ItemID) -> Item?
}

public extension Provider {
    var keywords: [ProviderKeyword] { [] }
    var status: ProviderStatus { ProviderStatus() }
    func start(host: any ProviderHost) {}
    func stop() {}
    func reindex() {}
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? { nil }
    func item(for id: ItemID) -> Item? { nil }
}

/// The prefix-routing hook of SPEC 8.5: decides which providers see a text and in what form.
public struct QueryRouter: Sendable {
    public struct Route: Sendable, Equatable {
        public var provider: ProviderID
        public var query: Query
    }
    private var entries: [(provider: ProviderID, keyword: ProviderKeyword)] = []
    private var order: [ProviderID] = []

    public init() {}

    public mutating func register(provider: ProviderID, keywords: [ProviderKeyword]) {
        order.append(provider)
        for k in keywords where !k.prefix.isEmpty { entries.append((provider, k)) }
        // Longest prefix first, so "wiki" wins over "w".
        entries.sort { $0.keyword.prefix.count > $1.keyword.prefix.count }
    }

    /// The text after the keyword if `raw` starts with it, else nil.
    public static func strip(_ keyword: ProviderKeyword, from raw: String) -> String? {
        guard raw.count >= keyword.prefix.count,
              raw.prefix(keyword.prefix.count).caseInsensitiveCompare(keyword.prefix) == .orderedSame else { return nil }
        let rest = raw.dropFirst(keyword.prefix.count)
        if keyword.requiresSpace {
            guard rest.first == " " else { return nil }
            return String(rest.dropFirst())
        }
        return String(rest)
    }

    /// One route per provider that should answer `raw`, in registration order.
    public func routes(for raw: String) -> [Route] {
        var claimed: [ProviderID: Query] = [:]
        var exclusiveOwner: ProviderID?
        for e in entries {
            guard claimed[e.provider] == nil, let rest = QueryRouter.strip(e.keyword, from: raw) else { continue }
            claimed[e.provider] = Query(raw: raw, text: rest, keyword: e.keyword)
            if e.keyword.exclusive && exclusiveOwner == nil { exclusiveOwner = e.provider }
        }
        if let owner = exclusiveOwner, let q = claimed[owner] { return [Route(provider: owner, query: q)] }
        return order.map { Route(provider: $0, query: claimed[$0] ?? Query(raw: raw)) }
    }
}
