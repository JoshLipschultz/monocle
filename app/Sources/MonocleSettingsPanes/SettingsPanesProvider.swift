import Foundation
import MonocleCore
import SettingsPanesKit

public extension ItemKind {
    /// A page of System Settings: a whole pane ("Bluetooth") or a section inside one
    /// ("Full Disk Access"). Minted and owned by MonocleSettingsPanes.
    static let settingsPane: ItemKind = "settingsPane"
}

/// Maps SettingsPanesKit's score bands onto the engine's scale, so pane rows sit sensibly among
/// apps and files (the kit's README, "Relation to the app's matcher", option 1).
///
/// - A pane whose **title** is the query or starts with it gets exactly what the engine gives an
///   application whose name starts with the query (`ScoreScale.prefixMatch`). The scores tie and
///   the kind rank puts the application first.
/// - Everything else (keywords, sections, later words, initials, substrings, subsequences) is
///   spread, in the kit's order, between `ScoreScale.weakMatch` and one point under that, so no
///   keyword or section match ever ties with or passes an application's name-prefix match.
public enum SettingsPaneScore {
    /// The kit's lowest score for a pane title that is the query or starts with it.
    static let paneTitleFloor = 1830
    /// The kit's lowest score of all (the subsequence tier).
    static let kitFloor = 300
    /// Under this the kit matched in its last tier: letters in order, not adjacent (at most
    /// 300 + 100 + 80; a substring match is at least 600 - 60).
    static let subsequenceCeiling = 540
    /// The engine matches nothing over 64 bytes; the scale stops growing there too.
    static let maxQueryLength = 64

    public static func score(kitScore: Int, queryLength: Int) -> Int32 {
        let n = min(max(1, queryLength), maxQueryLength)
        let top = ScoreScale.prefixMatch(queryLength: n)
        if kitScore >= paneTitleFloor { return top }
        let low = min(ScoreScale.weakMatch(queryLength: n), top - 1)
        let span = Int(top - 1 - low)
        let position = min(max(0, kitScore - kitFloor), paneTitleFloor - kitFloor)
        return low + Int32(span * position / (paneTitleFloor - kitFloor))
    }
}

/// System Settings panes and sections as results, over `SettingsPaneCatalog`.
///
/// The keystroke path is `catalog.search` (one pass over a small in-memory table, about 10 µs)
/// plus, per hit, two dictionary lookups and a few byte comparisons that decide whether the row
/// explains itself (`explainedMatches`): no file access, no scanning. The rows are built once per
/// installed catalogue. `start(host:)` installs nothing new on the main thread; it asks the
/// scanner, on a background task, which settings extensions this Mac has, and swaps the
/// reconciled catalogue in when the answer arrives (one `indexDidChange`, and only if something
/// changed).
@MainActor
public final class SettingsPanesProvider: Provider {
    public static let providerID: ProviderID = "settingsPanes"
    /// Rows offered per query. Sixteen panes share a first letter at most; nobody reads that far.
    public static let defaultLimit = 8

    public let id: ProviderID = SettingsPanesProvider.providerID

    /// Off: the provider answers nothing.
    public var isEnabled: Bool { didSet { if isEnabled != oldValue { host?.indexDidChange(id) } } }
    /// Off: whole panes only, no sections ("Full Disk Access", "Firewall").
    public var includesSections: Bool { didSet { if includesSections != oldValue { rebuildSearchCatalog(); host?.indexDidChange(id) } } }

    /// The table before any scan: what `reindex()` starts again from.
    private let baseCatalog: SettingsPaneCatalog
    private let scanner: (any SettingsPaneScanning)?
    private let limit: Int

    /// Everything known (answers `item(for:)`), and what is searched (panes only when sections are off).
    private var catalog: SettingsPaneCatalog
    private var searchCatalog: SettingsPaneCatalog
    private var items: [String: Item] = [:]
    /// Each destination's title and keywords as words, for `explainedMatches`.
    private var words: [String: (title: SettingsPaneWords, keywords: [(display: String, words: SettingsPaneWords)])] = [:]
    private weak var host: (any ProviderHost)?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var lastRefreshNote: String?

    /// - Parameters:
    ///   - catalog: the table to answer from at once. The app passes `.bundled`.
    ///   - scanner: asked once after `start` and again on `reindex`, off the main thread. nil: never scan.
    public init(catalog: SettingsPaneCatalog = .bundled, scanner: (any SettingsPaneScanning)? = nil,
                isEnabled: Bool = true, includesSections: Bool = true, limit: Int = SettingsPanesProvider.defaultLimit) {
        self.baseCatalog = catalog
        self.scanner = scanner
        self.catalog = catalog
        self.searchCatalog = catalog
        self.isEnabled = isEnabled
        self.includesSections = includesSections
        self.limit = max(1, limit)
        self.items = Self.makeItems(catalog)
        self.words = Self.makeWords(catalog)
        rebuildSearchCatalog()
    }

    public var status: ProviderStatus {
        ProviderStatus(itemCount: isEnabled ? searchCatalog.destinations.count : 0, isIndexing: scanTask != nil, message: lastRefreshNote)
    }

    // MARK: Lifecycle

    public func start(host: any ProviderHost) {
        self.host = host
        beginScan()
    }

    public func stop() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration += 1
    }

    public func reindex() {
        if install(baseCatalog) { host?.indexDidChange(id) }
        lastRefreshNote = nil
        beginScan()
    }

    private func beginScan() {
        guard let scanner else { return }
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        let base = baseCatalog
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let refresh = base.refreshed(with: scanner.scan())
            await self?.finishScan(refresh, generation: generation)
        }
    }

    private func finishScan(_ refresh: SettingsCatalogRefresh, generation: Int) {
        guard generation == scanGeneration else { return }
        scanTask = nil
        if !refresh.removed.isEmpty || !refresh.added.isEmpty {
            lastRefreshNote = "\(refresh.added.count) added, \(refresh.removed.count) not on this Mac"
        }
        if install(refresh.catalog) { host?.indexDidChange(id) }
    }

    /// Swaps the catalogue in. False when it holds the same destinations as before.
    @discardableResult
    private func install(_ new: SettingsPaneCatalog) -> Bool {
        guard new.destinations != catalog.destinations else { return false }
        catalog = new
        items = Self.makeItems(new)
        words = Self.makeWords(new)
        rebuildSearchCatalog()
        return true
    }

    private func rebuildSearchCatalog() {
        searchCatalog = includesSections ? catalog : SettingsPaneCatalog(destinations: catalog.panes)
    }

    // MARK: Rows

    static func makeItems(_ catalog: SettingsPaneCatalog) -> [String: Item] {
        var out: [String: Item] = [:]
        out.reserveCapacity(catalog.destinations.count)
        for d in catalog.destinations { out[d.id] = makeItem(d) }
        return out
    }

    static func makeWords(_ catalog: SettingsPaneCatalog)
        -> [String: (title: SettingsPaneWords, keywords: [(display: String, words: SettingsPaneWords)])] {
        var out: [String: (title: SettingsPaneWords, keywords: [(display: String, words: SettingsPaneWords)])] = [:]
        out.reserveCapacity(catalog.destinations.count)
        for d in catalog.destinations {
            out[d.id] = (SettingsPaneWords(d.title), d.keywords.map { ($0, SettingsPaneWords($0)) })
        }
        return out
    }

    /// Panes whose name is also the name of a command in the list ("Lock Screen" locks the
    /// screen): the pane's row says it is the settings, as Spotlight lists them. Shown title
    /// only; the pane is still found by its own name.
    static let titlesNamingACommand: Set<String> = ["Lock Screen"]

    static func shownTitle(_ d: SettingsDestination) -> String {
        titlesNamingACommand.contains(d.title) ? d.title + " Settings" : d.title
    }

    /// The id is the kit's stable destination id (the URL payload), so it survives relaunches and refreshes.
    static func makeItem(_ d: SettingsDestination) -> Item {
        Item(id: ItemID(provider: providerID, key: d.id), kind: .settingsPane, title: shownTitle(d), subtitle: d.subtitle,
             icon: .symbol(d.symbolName.isEmpty ? "gearshape" : d.symbolName), payload: .url(d.url))
    }

    // MARK: Queries

    public func query(_ query: Query, into results: inout [Candidate]) {
        guard isEnabled, !query.text.isEmpty else { return }
        let length = query.text.utf8.count
        for (index, row) in explainedMatches(query.text, limit: limit).enumerated() {
            results.append(candidate(row.item, match: row.match, index: index, queryLength: length))
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        return items[id.key]
    }

    /// A learned pick beyond the first `limit` rows comes back with the score it would have had.
    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard isEnabled, id.provider == self.id, !query.text.isEmpty, items[id.key] != nil else { return nil }
        let rows = explainedMatches(query.text, limit: searchCatalog.destinations.count)
        guard let index = rows.firstIndex(where: { $0.match.destination.id == id.key }) else { return nil }
        return candidate(rows[index].item, match: rows[index].match, index: index, queryLength: query.text.utf8.count)
    }

    /// `tieBreak` keeps the kit's order among rows whose mapped scores are equal (it depends on
    /// the row and the query only, as the ranker contract asks).
    private func candidate(_ item: Item, match: SettingsMatch, index: Int, queryLength: Int) -> Candidate {
        Candidate(item: item, score: SettingsPaneScore.score(kitScore: match.score, queryLength: queryLength),
                  tieBreak: TieBreak.value(provider: UInt16(max(0, 1024 - index))))
    }

    // MARK: Why a row is in the list

    /// The kit's matches for `text`, each one explainable from its row, in the kit's order.
    ///
    /// The kit also matches hidden keywords (old names, synonyms), down to scattered letters:
    /// "blue" found Startup Disk through the keyword "Boot Volume", and nothing on the row said
    /// why. Two things are done about that here, since the kit says only that a row matched:
    /// - a row found through a keyword (the typed text starts the keyword or a word in it, and
    ///   the title does not show it) names the keyword after its place: "System Settings ›
    ///   Displays · Blue Light";
    /// - a row the kit found in its last tier (letters in order, not adjacent) is kept only
    ///   when the TITLE has those letters in order, as an application's name would; scattered
    ///   letters of a keyword are dropped. Only for a single typed word: with more words the
    ///   kit's "and" and optional-last-word rules are in play and its answer is taken as it is.
    private func explainedMatches(_ text: String, limit: Int) -> [(match: SettingsMatch, item: Item)] {
        // A few more than asked for, so that dropping a row does not shorten the list.
        let matches = searchCatalog.search(text, limit: limit == Int.max ? limit : limit + 8)
        let typed = SettingsPaneWords(text)
        var rows: [(match: SettingsMatch, item: Item)] = []
        rows.reserveCapacity(min(limit, matches.count))
        for match in matches {
            guard rows.count < limit else { break }
            let id = match.destination.id
            guard var item = items[id], let words = words[id] else { continue }
            if !typed.compact.isEmpty, !words.title.shows(typed) {
                if let keyword = words.keywords.first(where: { $0.words.shows(typed) }) {
                    item.subtitle += " · " + keyword.display
                } else if match.score < SettingsPaneScore.subsequenceCeiling, typed.words.count == 1,
                          !words.title.hasInOrder(typed) {
                    continue
                }
            }
            rows.append((match, item))
        }
        return rows
    }
}

/// A title, a keyword or the typed text as lower-case words of letters and digits ("Wi-Fi" is
/// "wi", "fi"; compact "wifi"), for telling whether a row shows what was typed.
struct SettingsPaneWords: Sendable, Equatable {
    var words: [[UInt8]] = []
    var compact: [UInt8] = []

    init(_ text: String) {
        var word: [UInt8] = []
        for scalar in text.lowercased().unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                word.append(contentsOf: Array(String(scalar).utf8))
            } else if !word.isEmpty {
                words.append(word)
                word = []
            }
        }
        if !word.isEmpty { words.append(word) }
        compact = words.flatMap { $0 }
    }

    /// The typed text starts this phrase or a word in it: "disk" and "full d" in "Full Disk
    /// Access", "wifi" in "Wi-Fi".
    func shows(_ typed: SettingsPaneWords) -> Bool {
        guard !typed.compact.isEmpty else { return false }
        var offset = 0
        for word in words {
            if compact[offset...].starts(with: typed.compact) { return true }
            offset += word.count
        }
        return false
    }

    /// The typed letters occur in this phrase in order.
    func hasInOrder(_ typed: SettingsPaneWords) -> Bool {
        var next = typed.compact.startIndex
        for byte in compact where next < typed.compact.endIndex && byte == typed.compact[next] { next += 1 }
        return next == typed.compact.endIndex
    }
}

/// Return opens the page in System Settings; Tab adds Copy Link. Both go through the host.
@MainActor
public final class SettingsPaneActions: ActionProvider {
    public static let copyLink: ActionID = "copyLink"

    public init() {}

    public func actions(for context: ActionContext) -> [Action] {
        guard context.item.kind == .settingsPane, let url = context.item.payload.url else { return [] }
        return [
            Action(id: .open, title: "Open in System Settings", subtitle: context.item.title,
                   icon: .symbol("arrow.up.forward.app"), isDefault: true) { ctx in
                ctx.host.openURL(url)
                return .dismiss
            },
            // The Link symbol, as every Copy Link row in the app has: it is a link, not a document.
            Action(id: Self.copyLink, title: "Copy Link", subtitle: url.absoluteString, icon: .symbol("link"),
                   countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(url.absoluteString)
                return .dismiss
            },
        ]
    }
}
