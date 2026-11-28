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
/// plus a dictionary lookup per hit: no file access, no scanning. The rows are built once per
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

    /// The id is the kit's stable destination id (the URL payload), so it survives relaunches and refreshes.
    static func makeItem(_ d: SettingsDestination) -> Item {
        Item(id: ItemID(provider: providerID, key: d.id), kind: .settingsPane, title: d.title, subtitle: d.subtitle,
             icon: .symbol(d.symbolName.isEmpty ? "gearshape" : d.symbolName), payload: .url(d.url))
    }

    // MARK: Queries

    public func query(_ query: Query, into results: inout [Candidate]) {
        guard isEnabled, !query.text.isEmpty else { return }
        let matches = searchCatalog.search(query.text, limit: limit)
        let length = query.text.utf8.count
        for (index, match) in matches.enumerated() {
            guard let item = items[match.destination.id] else { continue }
            results.append(candidate(item, match: match, index: index, queryLength: length))
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        return items[id.key]
    }

    /// A learned pick beyond the first `limit` rows comes back with the score it would have had.
    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard isEnabled, id.provider == self.id, !query.text.isEmpty, let item = items[id.key] else { return nil }
        let matches = searchCatalog.search(query.text, limit: searchCatalog.destinations.count)
        guard let index = matches.firstIndex(where: { $0.destination.id == id.key }) else { return nil }
        return candidate(item, match: matches[index], index: index, queryLength: query.text.utf8.count)
    }

    /// `tieBreak` keeps the kit's order among rows whose mapped scores are equal (it depends on
    /// the row and the query only, as the ranker contract asks).
    private func candidate(_ item: Item, match: SettingsMatch, index: Int, queryLength: Int) -> Candidate {
        Candidate(item: item, score: SettingsPaneScore.score(kitScore: match.score, queryLength: queryLength),
                  tieBreak: TieBreak.value(provider: UInt16(max(0, 1024 - index))))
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
            Action(id: Self.copyLink, title: "Copy Link", subtitle: url.absoluteString, icon: .symbol("link")) { ctx in
                ctx.host.copyToPasteboard(url.absoluteString)
                return .dismiss
            },
        ]
    }
}
