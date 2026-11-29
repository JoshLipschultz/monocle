import Foundation
import MonocleCore

/// The user's Shortcuts as rows (design/WAVE6.md, shortcuts-items), plus the rows that tell how a
/// background run ended (`ShortcutNotices`).
///
/// The library is listed off the main thread by `ShortcutsListing`: at start and when the
/// launcher is shown, at most once every `refreshInterval`. Until the first listing is in there are
/// no rows; the keystroke path only ever reads the last list (a small `MatchEngine`), never waits.
@MainActor
public final class ShortcutsProvider: Provider {
    public static let providerID: ProviderID = "shortcuts"
    public let id = ShortcutsProvider.providerID

    /// Seconds between two listings of the library.
    static let refreshInterval: TimeInterval = 60

    /// "sc" and a space enters the "Shortcuts" scope: the shortcuts alone. Not exclusive, like
    /// every word keyword: typing it enters the scope, which is what takes the field.
    static let keyword = ProviderKeyword(
        prefix: "sc", requiresSpace: true, exclusive: false, title: "Shortcuts",
        scope: ScopeToken(title: "Shortcuts", tile: MonogramTile(colorHex: "#D9437A", monogram: "Sc")))

    private let lister: any ShortcutsListing
    private let clock: any MonocleClock
    private let icon: ItemIcon
    let notices: ShortcutNotices
    private weak var host: (any ProviderHost)?

    private var engine = MatchEngine(config: .apps)
    private var hits: [Hit] = []
    /// Engine slot -> row, built once per listing.
    private var items: [Item] = []
    /// By name, for the scope's empty field.
    private var sortedSlots: [Int] = []
    /// By UUID: the entry and its engine slot (`candidate(for:)` is on the keystroke path).
    private var byIdentifier: [String: (entry: ShortcutEntry, slot: Int)] = [:]
    private var lastRefresh: Date?
    private var loggedFailure = false
    /// The listing under way, if any (tests wait on it).
    private(set) var refreshTask: Task<Void, Never>?
    /// Listings started, for the throttle's tests.
    private(set) var listingCount = 0

    init(lister: any ShortcutsListing, clock: any MonocleClock, icon: ItemIcon, notices: ShortcutNotices) {
        self.lister = lister
        self.clock = clock
        self.icon = icon
        self.notices = notices
        hits.reserveCapacity(MatchEngine.topK)
        notices.onChange = { [weak self] in
            guard let self else { return }
            self.host?.indexDidChange(self.id)
        }
    }

    public var keywords: [ProviderKeyword] { [ShortcutsProvider.keyword] }

    public var status: ProviderStatus {
        ProviderStatus(itemCount: items.count, isIndexing: refreshTask != nil, message: items.count == 1 ? "1 shortcut" : "\(items.count) shortcuts")
    }

    /// The shortcuts as last listed, in the library's order.
    var shortcuts: [ShortcutEntry] { items.compactMap { byIdentifier[$0.id.key]?.entry } }

    func entry(for item: Item) -> ShortcutEntry? {
        guard item.id.provider == id else { return nil }
        return byIdentifier[item.id.key]?.entry
    }

    // MARK: Lifecycle

    public func start(host: any ProviderHost) {
        self.host = host
        refresh(force: true)
    }

    public func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    public func reindex() { refresh(force: true) }

    public func launcherDidShow() {
        let hadNotices = !notices.notices.isEmpty
        notices.launcherDidShow()
        refresh(force: false)
        // A notice came up or went with this show: the empty field is asked again.
        if hadNotices { host?.indexDidChange(id) }
    }

    /// Lists the library in the background unless that was done less than `refreshInterval` ago
    /// (or a listing is under way). Returns at once.
    func refresh(force: Bool) {
        guard refreshTask == nil else { return }
        let now = clock.now()
        if !force, let last = lastRefresh, now.timeIntervalSince(last) < ShortcutsProvider.refreshInterval { return }
        lastRefresh = now
        listingCount += 1
        let lister = self.lister
        refreshTask = Task { [weak self] in
            let listed = await Task.detached(priority: .utility) { () -> [ShortcutEntry]? in
                try? lister.list()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            self.apply(listed)
        }
    }

    private func apply(_ listed: [ShortcutEntry]?) {
        guard let listed else {
            if !loggedFailure { Log.line("shortcuts: the shortcuts tool is missing or failed; no shortcut rows") }
            loggedFailure = true
            install([])
            return
        }
        loggedFailure = false
        install(listed)
    }

    /// Replaces the rows. Internal so tests can install a list without a listing.
    func install(_ list: [ShortcutEntry]) {
        if list == shortcuts { return }
        var seen = Set<String>()
        let unique = list.filter { seen.insert($0.identifier).inserted }
        items = unique.map { entry in
            Item(id: ItemID(provider: id, key: entry.identifier), kind: .shortcut, title: entry.name, icon: icon)
        }
        engine.build(names: unique.map(\.name), priorities: [])
        byIdentifier = Dictionary(uniqueKeysWithValues: unique.enumerated().map { ($1.identifier, ($1, $0)) })
        sortedSlots = unique.indices.sorted {
            unique[$0].name.localizedStandardCompare(unique[$1].name) == .orderedAscending
        }
        host?.prewarmIcons([icon])
        host?.indexDidChange(id)
    }

    // MARK: Rows

    public func query(_ query: Query, into results: inout [Candidate]) {
        if let keyword = query.keyword {
            guard keyword.prefix == ShortcutsProvider.keyword.prefix else { return }
            if query.text.isEmpty {
                // The scope's empty field: every shortcut, by name.
                for (rank, slot) in sortedSlots.prefix(MatchEngine.topK).enumerated() {
                    results.append(Candidate(item: items[slot], score: Int32(MatchEngine.topK - rank)))
                }
                return
            }
        } else if query.text.isEmpty {
            appendNotices(into: &results)
            return
        }
        guard !items.isEmpty else { return }
        _ = engine.query(query.text, into: &hits)
        for hit in hits where hit.id < items.count {
            results.append(Candidate(item: items[hit.id], score: hit.score))
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        if let slot = byIdentifier[id.key]?.slot { return items[slot] }
        return noticeItems().first { $0.id == id }
    }

    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, !query.text.isEmpty,
              query.keyword.map({ $0.prefix == ShortcutsProvider.keyword.prefix }) ?? true,
              let slot = byIdentifier[id.key]?.slot,
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: items[slot], score: score)
    }

    // MARK: Notices

    static let failureKey = "failure:"
    static let resultKey = "result:"

    /// The notice rows of this show. Their ids name the shortcut, never what it printed.
    func noticeItems() -> [Item] {
        notices.current.map { notice in
            switch notice.kind {
            case .failure(let reason):
                // The reason is one of the runner's few fixed phrases ("Timed out after 60
                // seconds"), never the tool's own output, which may name the user's files.
                // Return opens the shortcut in Shortcuts.
                return Item(id: ItemID(provider: id, key: ShortcutsProvider.failureKey + notice.shortcut.identifier),
                            kind: .shortcutFailure, title: "\u{201C}\(notice.shortcut.name)\u{201D} failed",
                            subtitle: reason, icon: .symbol("exclamationmark.triangle"))
            case .result(let output):
                return Item(id: ItemID(provider: id, key: ShortcutsProvider.resultKey + notice.shortcut.identifier),
                            kind: .shortcutResult, title: ShortcutNotices.firstLine(output),
                            subtitle: "Copy Result", icon: icon, payload: .text(output))
            }
        }
    }

    private func appendNotices(into results: inout [Candidate]) {
        guard !notices.notices.isEmpty else { return }
        for item in noticeItems() {
            results.append(Candidate(item: item, score: ScoreScale.prefixMatch(queryLength: 1), pin: PinLevel.answer))
        }
    }

    /// The shortcut a notice row is about.
    func shortcut(forNotice item: Item) -> ShortcutEntry? {
        guard item.id.provider == id else { return nil }
        let key = item.id.key
        for prefix in [ShortcutsProvider.failureKey, ShortcutsProvider.resultKey] where key.hasPrefix(prefix) {
            let identifier = String(key.dropFirst(prefix.count))
            return notices.notices.first { $0.shortcut.identifier == identifier }?.shortcut
        }
        return nil
    }
}

public extension ItemKind {
    /// A notice that a shortcut run in the background failed.
    static let shortcutFailure: ItemKind = "shortcut.failure"
    /// A shortcut's text result, offered while the panel is open.
    static let shortcutResult: ItemKind = "shortcut.result"
}
