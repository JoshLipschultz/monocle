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
    /// provider that owns the keyword, `raw` itself for everyone else. The
    /// router hands it over with leading and trailing whitespace removed, so
    /// "chess " still finds Chess; `raw` keeps every character.
    public let text: String
    /// The keyword this provider declared and the text starts with, if any.
    /// For the ranker: the EXCLUSIVE keyword that is active, if any (then only
    /// its owner answered, and usage learned without a keyword does not apply).
    public let keyword: ProviderKeyword?

    public init(raw: String, text: String? = nil, keyword: ProviderKeyword? = nil) {
        self.raw = raw
        self.text = text ?? raw
        self.keyword = keyword
    }
    public var isEmpty: Bool { text.isEmpty }

    /// The form under which a typed text is remembered: whitespace trimmed and
    /// lowercased, so "Ch", "ch" and "ch " are one abbreviation. `PickEvent.query`
    /// is the raw field text; a ranker keys its memory on `Query.key(for:)` of it
    /// and looks up `Query.key(for: query.raw)`.
    public static func key(for raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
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
    /// For signals that must never outvote the text score or the kind order.
    /// The scale is shared, see `TieBreak`: a provider writes 0...65535 (the
    /// same number it gave the engine as the slot's priority, e.g. a file's
    /// modified date in days), and the ranker ADDS usage on top in steps of
    /// `TieBreak.usageStep`, so any usage outranks any date and the date still
    /// orders items with equal usage. 0 when there is nothing to say.
    public var tieBreak: Int32

    public init(item: Item, score: Int32, pin: Int32 = PinLevel.none, tieBreak: Int32 = 0) {
        self.item = item
        self.score = score
        self.pin = pin
        self.tieBreak = tieBreak
    }
}

/// The agreed scale of `Candidate.tieBreak` (and of the engine's per-slot priority).
public enum TieBreak {
    /// A provider's own value is 0...providerMax.
    public static let providerMax: Int32 = 0xFFFF
    /// The ranker adds whole multiples of this for usage and recency (up to `maxUsageSteps`).
    public static let usageStep: Int32 = 0x1_0000
    public static let maxUsageSteps: Int32 = 0x7FFF

    /// A date as a provider value: whole days since 1970, clamped to 0...65535
    /// (good until the year 2149). Newer is larger, so newer files come first.
    public static func days(_ date: Date) -> UInt16 {
        let d = (date.timeIntervalSince1970 / 86_400).rounded(.down)
        return UInt16(min(max(d, 0), 65_535))
    }

    /// `provider` (0...65535) plus `usageSteps` steps of usage, clamped.
    public static func value(provider: UInt16, usageSteps: Int = 0) -> Int32 {
        Int32(provider) + Int32(min(max(usageSteps, 0), Int(maxUsageSteps))) * usageStep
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
    /// What the engine gives a query matched as a prefix of a LATER word of a name ("light" in
    /// "Adobe Lightroom"): under `prefixMatch`, above a match in the middle of a word. A row that
    /// does not show the typed text in its title at all (found through another name, a hidden
    /// keyword) belongs strictly under this, so it never pushes down a row that does.
    public static func wordStartMatch(queryLength: Int, config: ScoringConfig = .apps) -> Int32 {
        let n = Int32(max(1, queryLength))
        return config.matchBase * n + Int32(config.bonusAfterDelimiter) * config.firstCharMultiplier + config.consecutive * (n - 1)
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
    /// The settings at this moment. To hear about changes (indexed folders,
    /// exclusion rules, your module's own settings) keep the `ModuleRegistrar`
    /// from `register(in:)` and call `registrar.settings.observe`.
    var settings: Settings { get }
    var clock: any MonocleClock { get }
    /// The provider's index changed (items added, removed or renamed). Cheap to
    /// call often: if the panel is showing a query, only this provider is asked
    /// again and its rows are folded in WITHOUT moving the selected row or
    /// anything above it (the rule late results follow). Call it once per
    /// applied batch of changes, not once per file.
    func indexDidChange(_ id: ProviderID)
    /// The provider's `keywords` changed (a user-edited keyword table): they are read again.
    func keywordsDidChange(_ id: ProviderID)
    /// Ask the UI to render these icons now, off the keystroke path.
    func prewarmIcons(_ icons: [ItemIcon])
}

/// A source of result rows (SPEC 8.1, 8.2).
///
/// Everything here runs on the main actor. `query(_:into:)` is the same-frame
/// path: it is called inside the keystroke, so it must not block, do I/O or
/// load icons. An in-memory index answers here, INCLUDING the file index
/// (56,000 names take about a millisecond; SPEC 12): build the `MatchEngine`
/// in the background and install it on the main actor.
///
/// `queryStream` is only for sources that are slow by nature (network, a
/// subprocess). Its rows can never displace what is already shown: a streamed
/// row lands below the selected row however good it is, and every keystroke
/// starts again from the synchronous rows alone, so a provider that answers
/// only by stream makes the list empty and refill on each key. Do not use it
/// as the main path of an index.
@MainActor
public protocol Provider: AnyObject {
    var id: ProviderID { get }
    /// Keywords or prefixes this provider claims. Read at registration, and again
    /// each time the provider calls `host.keywordsDidChange` (a user-edited keyword table).
    var keywords: [ProviderKeyword] { get }
    var status: ProviderStatus { get }

    /// Build or load the index. Called once at launch; return quickly and index in the background.
    func start(host: any ProviderHost)
    func stop()
    /// Throw the index away and rebuild it (status menu > Rescan Now).
    func reindex()
    /// The launcher was just shown. For a provider whose answers depend on the state of the
    /// machine at this moment (which apps are running, whether a disk is mounted): the cue
    /// to bring that state up to date. It runs on the main actor right after the panel is on
    /// screen and before the first keystroke, so return at once: start the work in the
    /// background and report a change with `host.indexDidChange`. The default does nothing.
    func launcherDidShow()

    /// Synchronous, same-frame results. Append to `results`; do not reorder or remove what is there.
    func query(_ query: Query, into results: inout [Candidate])
    /// Streamed results, or nil if this provider has none for the query. The
    /// stream is cancelled (its task is cancelled and the stream dropped) when the query changes.
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>?
    /// The current item for an id this provider issued earlier, or nil if it is
    /// gone (a learning store resolving the ids it persisted).
    func item(for id: ItemID) -> Item?
    /// The row `query(query, into:)` would produce for this one item, with its
    /// real text score, or nil when the item is gone or does not match the
    /// query. The pipeline calls it for items the ranker remembers that the
    /// synchronous results did not contain (cut off by the top 50), and only
    /// when this provider is routed for the text.
    ///
    /// The default runs `query` and looks the id up in what it returns, which is
    /// right for any provider that does not cut its results. A provider over a
    /// `MatchEngine` overrides it with `engine.score(query.text, slot:)`, so an
    /// item beyond the top 50 comes back too.
    func candidate(for id: ItemID, query: Query) -> Candidate?
}

public extension Provider {
    var keywords: [ProviderKeyword] { [] }
    var status: ProviderStatus { ProviderStatus() }
    func start(host: any ProviderHost) {}
    func stop() {}
    func reindex() {}
    func launcherDidShow() {}
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? { nil }
    func item(for id: ItemID) -> Item? { nil }
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id else { return nil }
        var rows: [Candidate] = []
        self.query(query, into: &rows)
        return rows.first { $0.item.id == id }
    }
}

/// The prefix-routing hook of SPEC 8.5: decides which providers see a text and in what form.
public struct QueryRouter: Sendable {
    public struct Route: Sendable, Equatable {
        public var provider: ProviderID
        public var query: Query
    }
    /// The routes for one text, plus the exclusive keyword that is active, if any.
    public struct Resolution: Sendable, Equatable {
        public var routes: [Route]
        /// Set when an exclusive keyword is active: `routes` then holds its owner alone.
        public var exclusive: Route?
    }

    private var entries: [(provider: ProviderID, keyword: ProviderKeyword, order: Int)] = []
    private var order: [ProviderID] = []
    /// One line per exclusive prefix claimed by more than one provider. The
    /// provider registered first wins; the others never see that keyword.
    public private(set) var conflicts: [String] = []

    public init() {}

    public mutating func register(provider: ProviderID, keywords: [ProviderKeyword]) {
        order.append(provider)
        for k in keywords where !k.prefix.isEmpty {
            if k.exclusive, let other = entries.first(where: {
                $0.keyword.exclusive && $0.provider != provider && $0.keyword.requiresSpace == k.requiresSpace
                    && $0.keyword.prefix.caseInsensitiveCompare(k.prefix) == .orderedSame
            }) {
                conflicts.append("keyword \"\(k.prefix)\" is claimed by \(other.provider) and \(provider); \(other.provider) keeps it")
            }
            entries.append((provider, k, entries.count))
        }
        // Longest prefix first, so "wiki" wins over "w"; equal lengths keep registration order.
        entries.sort { ($0.keyword.prefix.count, -$0.order) > ($1.keyword.prefix.count, -$1.order) }
    }

    static func trimmed(_ s: String) -> String {
        guard let f = s.first, let l = s.last, f.isWhitespace || l.isWhitespace else { return s }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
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
    public func routes(for raw: String) -> [Route] { resolve(raw).routes }

    /// The routes, and whether an exclusive keyword is active. `Query.text` of
    /// every route has its leading and trailing whitespace removed.
    public func resolve(_ raw: String) -> Resolution {
        var claimed: [ProviderID: Query] = [:]
        var exclusiveOwner: ProviderID?
        for e in entries {
            guard claimed[e.provider] == nil, let rest = QueryRouter.strip(e.keyword, from: raw) else { continue }
            claimed[e.provider] = Query(raw: raw, text: QueryRouter.trimmed(rest), keyword: e.keyword)
            if e.keyword.exclusive && exclusiveOwner == nil { exclusiveOwner = e.provider }
        }
        if let owner = exclusiveOwner, let q = claimed[owner] {
            let route = Route(provider: owner, query: q)
            return Resolution(routes: [route], exclusive: route)
        }
        let plain = Query(raw: raw, text: QueryRouter.trimmed(raw))
        return Resolution(routes: order.map { Route(provider: $0, query: claimed[$0] ?? plain) }, exclusive: nil)
    }
}
