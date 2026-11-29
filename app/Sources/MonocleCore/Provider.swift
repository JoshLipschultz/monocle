import Foundation

/// A keyword or prefix a provider claims in the search field ("=" for maths,
/// "w" for Wikipedia). The input parser routes on these (SPEC 8.5).
///
/// The prefix is the one the provider DECLARES. The user may rename or switch off a keyword
/// (`Settings.keywordOverrides`, edited through `KeywordCatalog`); the router then matches the
/// user's prefix but still hands the provider this value as `Query.keyword`, and spells
/// `Query.raw` with the declared prefix, so a provider never sees the difference.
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
    /// The keyword opens a search scope (SPEC 16): typing it and a space puts a token for it at
    /// the left of the field, and from then on the field holds only the query, which goes to
    /// this provider alone. Only for keywords that require a space. nil for ordinary keywords.
    public var scope: ScopeToken?

    public init(prefix: String, requiresSpace: Bool, exclusive: Bool = true, title: String = "", scope: ScopeToken? = nil) {
        self.prefix = prefix
        self.requiresSpace = requiresSpace
        self.exclusive = exclusive
        self.title = title
        self.scope = scope
    }
}

/// How a search scope looks while it is active: the token at the left of the field ("eBay ›"
/// on the engine's tile), the placeholder of the empty field, and the accent of the field's
/// border and caret (the tile's colour). Declared by a provider on a `ProviderKeyword`.
public struct ScopeToken: Hashable, Sendable {
    /// The name on the token ("eBay").
    public var title: String
    /// The tile on the token, and the accent colour of the field while the scope is active.
    public var tile: MonogramTile
    /// The empty field's placeholder ("Search eBay").
    public var placeholder: String
    /// Typing the keyword and a space enters the scope (for a one-letter keyword: the space and
    /// one more character, so "g" alone and "g " are still ordinary text). false: only Tab on a
    /// row that names the scope (`Item.scopeEntry`) enters it, for a keyword that application
    /// names or common words start with.
    public var entersWhenTyped: Bool

    public init(title: String, tile: MonogramTile, placeholder: String? = nil, entersWhenTyped: Bool = true) {
        self.title = title
        self.tile = tile
        self.placeholder = placeholder ?? "Search \(title)"
        self.entersWhenTyped = entersWhenTyped
    }
}

/// An active, or enterable, search scope: which provider answers, under which of its keywords
/// (as declared, with `scope` set), and how it looks. Made by the router from the providers'
/// keywords; the launcher holds one while scoped.
public struct SearchScope: Hashable, Sendable {
    public var provider: ProviderID
    /// The declared keyword. The scoped query reaches the provider as if this keyword, a space
    /// and the query had been typed: `Query.keyword` is this value, `Query.raw` is
    /// "<prefix> <query>" and `Query.text` the query, trimmed.
    public var keyword: ProviderKeyword
    public var token: ScopeToken

    public init(provider: ProviderID, keyword: ProviderKeyword, token: ScopeToken) {
        self.provider = provider
        self.keyword = keyword
        self.token = token
    }

    /// The field text the provider is handed for a query typed in the scope.
    public func raw(for text: String) -> String { keyword.prefix + (keyword.requiresSpace ? " " : "") + text }
    /// Whether an item's Tab names this scope.
    public func matches(_ entry: ScopeEntry) -> Bool {
        entry.provider == provider && entry.keyword.caseInsensitiveCompare(keyword.prefix) == .orderedSame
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
    /// Rows for text that found nothing real (`Provider.noMatchRows`: Ask Claude, the reason
    /// row): under the fallback searches. Set by the pipeline, never by a provider.
    public static let noMatch: Int32 = -200
    /// "Search the web for ...": always below real matches.
    public static let fallback: Int32 = -100
    public static let none: Int32 = 0
    /// Instant Send with selected text held (SPEC 20): a row that takes the text as its query (an
    /// engine's own row, Claude), for a short abbreviation. Set by the pipeline, never by a
    /// provider (`QueryPipeline.subjectQueryTargets`). Above every name match, so "w" offers
    /// Wikipedia before WhatsApp, which could not take the text; under an answer and under a
    /// learned pick, so a "w" → WhatsApp the user has taught still wins.
    public static let subjectQuery: Int32 = 50
    /// An inline answer the provider is sure about (2+2 = 4): above ordinary matches.
    public static let answer: Int32 = 100
    /// A learned pick for exactly this query (the ranker's override): above everything learned.
    public static let learned: Int32 = 200
    /// The item whose hand-assigned abbreviation the text is exactly (SPEC 24): above a learned
    /// pick, since the user said so in as many words. (The design also asked for it under inline
    /// answers, but a learned pick already stands above them; instead no abbreviation may be text
    /// the calculator reads as a sum, `KeywordCatalog.validateAbbreviation`, and the clash check
    /// keeps keywords and abbreviations apart.) Set by the pipeline, never by a provider.
    public static let abbreviation: Int32 = 300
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
    /// Rows for text that found nothing real: no row above the fallback searches (SPEC 24,
    /// "helpful No Results"). Asked by `QueryPipeline.addNoMatchRows` once the text has stood,
    /// never on a keystroke, and only outside a scope or an exclusive keyword. Answer from
    /// state already in memory (a flag, a count): one row that helps (Ask Claude), or one
    /// `ItemKind.noMatchReason` row that says honestly why ("Files aren’t searched"). The
    /// pipeline places them under everything else and keeps at most one reason. Default: none.
    func noMatchRows(for query: Query, into results: inout [Candidate])
    /// The row a recently used item shows as among the recent items on the empty field (SPEC 24),
    /// or nil when it is gone or is not something to come back to. Asked at hide time for a few
    /// ids the ranker names. A row whose title carries text typed for it (a web search, an Ask
    /// row) must answer with a row that does not (the engine itself), or nil. Default:
    /// `item(for:)`.
    func recentItem(for id: ItemID) -> Item?
}

public extension Provider {
    func noMatchRows(for query: Query, into results: inout [Candidate]) {}
    func recentItem(for id: ItemID) -> Item? { item(for: id) }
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

    private struct Entry: Sendable {
        var provider: ProviderID
        /// As the provider declared it.
        var keyword: ProviderKeyword
        /// What the text must start with: the declared prefix, or the user's own.
        var match: String
        var order: Int
    }
    private var entries: [Entry] = []
    private var order: [ProviderID] = []
    /// Scopes by provider and lowercased declared prefix (Tab on an `Item.scopeEntry`).
    private var scopes: [ProviderID: [String: SearchScope]] = [:]
    /// Scopes typing can enter, by the lowercased prefix the user types (the user's own if renamed).
    private var typedScopes: [String: SearchScope] = [:]
    /// One line per exclusive prefix claimed by more than one provider. The
    /// provider registered first wins; the others never see that keyword.
    public private(set) var conflicts: [String] = []

    public init() {}

    /// Registers a provider's declared keywords. `overrides` are the user's changes
    /// (`Settings.keywordOverrides`); those for this provider rename or switch off a keyword.
    public mutating func register(provider: ProviderID, keywords: [ProviderKeyword], overrides: [KeywordOverride] = []) {
        order.append(provider)
        for k in keywords where !k.prefix.isEmpty {
            let match: String
            switch KeywordOverride.change(for: provider, prefix: k.prefix, in: overrides) {
            case nil: match = k.prefix
            case .rename(let p)?: match = p
            case .disable?: continue
            }
            guard !match.isEmpty else { continue }
            if k.exclusive, let other = entries.first(where: {
                $0.keyword.exclusive && $0.provider != provider && $0.keyword.requiresSpace == k.requiresSpace
                    && $0.match.caseInsensitiveCompare(match) == .orderedSame
            }) {
                conflicts.append("keyword \"\(match)\" is claimed by \(other.provider) and \(provider); \(other.provider) keeps it")
            }
            entries.append(Entry(provider: provider, keyword: k, match: match, order: entries.count))
            if let token = k.scope, k.requiresSpace {
                let scope = SearchScope(provider: provider, keyword: k, token: token)
                if scopes[provider, default: [:]][k.prefix.lowercased()] == nil { scopes[provider, default: [:]][k.prefix.lowercased()] = scope }
                if token.entersWhenTyped, typedScopes[match.lowercased()] == nil { typedScopes[match.lowercased()] = scope }
            }
        }
        // Longest prefix first, so "wiki" wins over "w"; equal lengths keep registration order.
        entries.sort { ($0.match.count, -$0.order) > ($1.match.count, -$1.order) }
    }

    static func trimmed(_ s: String) -> String {
        guard let f = s.first, let l = s.last, f.isWhitespace || l.isWhitespace else { return s }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The text after the keyword if `raw` starts with it, else nil.
    public static func strip(_ keyword: ProviderKeyword, from raw: String) -> String? {
        strip(prefix: keyword.prefix, requiresSpace: keyword.requiresSpace, from: raw)
    }

    static func strip(prefix: String, requiresSpace: Bool, from raw: String) -> String? {
        guard raw.count >= prefix.count,
              raw.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else { return nil }
        let rest = raw.dropFirst(prefix.count)
        if requiresSpace {
            guard rest.first == " " else { return nil }
            return String(rest.dropFirst())
        }
        return String(rest)
    }

    /// One route per provider that should answer `raw`, in registration order.
    public func routes(for raw: String) -> [Route] { resolve(raw).routes }

    /// The routes, and whether an exclusive keyword is active. `Query.text` of
    /// every route has its leading and trailing whitespace removed. A keyword the user renamed
    /// reaches its owner as declared: `Query.keyword` is the declared value and `Query.raw` is
    /// spelled with the declared prefix ("eb lego" typed, "ebay lego" handed over).
    public func resolve(_ raw: String) -> Resolution {
        var claimed: [ProviderID: Query] = [:]
        var exclusiveOwner: ProviderID?
        for e in entries {
            guard claimed[e.provider] == nil,
                  let rest = QueryRouter.strip(prefix: e.match, requiresSpace: e.keyword.requiresSpace, from: raw) else { continue }
            let spelled = e.match == e.keyword.prefix ? raw : e.keyword.prefix + (e.keyword.requiresSpace ? " " : "") + rest
            claimed[e.provider] = Query(raw: spelled, text: QueryRouter.trimmed(rest), keyword: e.keyword)
            if e.keyword.exclusive && exclusiveOwner == nil { exclusiveOwner = e.provider }
        }
        if let owner = exclusiveOwner, let q = claimed[owner] {
            let route = Route(provider: owner, query: q)
            return Resolution(routes: [route], exclusive: route)
        }
        let plain = Query(raw: raw, text: QueryRouter.trimmed(raw))
        return Resolution(routes: order.map { Route(provider: $0, query: claimed[$0] ?? plain) }, exclusive: nil)
    }

    /// The routes for text typed inside a search scope: the scope's provider alone, handed the
    /// text as if its keyword and a space had been typed before it.
    public func resolve(_ text: String, in scope: SearchScope) -> Resolution {
        let route = Route(provider: scope.provider,
                          query: Query(raw: scope.raw(for: text), text: QueryRouter.trimmed(text), keyword: scope.keyword))
        return Resolution(routes: [route], exclusive: route)
    }

    /// The scope a provider declared under this keyword (its declared prefix), if any. Renamed
    /// keywords keep their scope; a switched-off keyword has none.
    public func scope(provider: ProviderID, keyword: String) -> SearchScope? {
        scopes[provider]?[keyword.lowercased()]
    }

    /// The scope an `Item.scopeEntry` names, if it was declared.
    public func scope(for entry: ScopeEntry) -> SearchScope? { scope(provider: entry.provider, keyword: entry.keyword) }

    /// Whether typing `raw` enters a scope: it starts with a scope keyword (as the user spells it)
    /// and a space, and, for a one-letter keyword, at least one more character that is not a
    /// space ("w c", not "w "). Returns the scope and the text after the keyword and its space,
    /// with leading spaces dropped. Cheap: nothing is done for text without a space.
    public func scopeEntered(byTyping raw: String) -> (scope: SearchScope, rest: String)? {
        guard !typedScopes.isEmpty, let space = raw.firstIndex(of: " ") else { return nil }
        let word = raw[..<space]
        guard !word.isEmpty, let scope = typedScopes[word.lowercased()] else { return nil }
        let rest = raw[raw.index(after: space)...].drop { $0 == " " }
        if word.count == 1, rest.isEmpty { return nil }
        return (scope, String(rest))
    }
}
