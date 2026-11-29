import Foundation
import MonocleCore

/// Developer projects (design/WAVE6.md, dev-projects): the folders that hold a git repository,
/// as rows of kind `.project` matched on their name.
///
/// Two sources, merged by path: the file index's repository flags (`RepositoryFolderSource`, the
/// crawler marks a folder when it lists a ".git" in it), and a shallow look into the project
/// folders of the settings (`ProjectScanner`, off the main thread at start and when the panel
/// shows, at most once a minute), so projects are there with file search off. The rows are a
/// small array and a `MatchEngine`, rebuilt when either source changes; the keystroke only reads
/// them. The branch is not part of the row: it is read when the row is drawn (`BranchReader`).
@MainActor
public final class ProjectsProvider: Provider {
    public static let providerID: ProviderID = "projects"
    public let id = ProjectsProvider.providerID

    /// "cc" and a space enters the "Claude Code" scope: projects alone, and Return always starts
    /// a Claude Code session. Not exclusive, like every word keyword (a name may begin "cc "):
    /// typing it enters the scope, which is what takes the field.
    static let keyword = ProviderKeyword(
        prefix: "cc", requiresSpace: true, exclusive: false, title: "Claude Code",
        scope: ScopeToken(title: "Claude Code", tile: MonogramTile(colorHex: "#D97757", monogram: "CC"),
                          placeholder: "Start Claude Code in a project"))

    /// Seconds between two looks into the project folders.
    static let rescanInterval: TimeInterval = 60

    private let settings: SettingsStore
    private let clock: any MonocleClock
    private let environment: ProjectsEnvironment
    private let repositorySource: @MainActor () -> (any RepositoryFolderSource)?
    private weak var host: (any ProviderHost)?
    private var observation: SettingsStore.Observation?
    let branches = BranchReader()

    private var engine = MatchEngine(config: .files)
    private var hits: [Hit] = []
    /// Engine slot -> row.
    private(set) var items: [Item] = []
    private var sortedSlots: [Int] = []
    private var slotByPath: [String: Int] = [:]
    private var indexed: [String] = []
    private var scanned: [String] = []
    private var scannedFolders: [String] = []
    private var lastScan: Date?
    private var rebuildScheduled = false
    /// The project folders changed while a look was under way: look again when it ends.
    private var rescanPending = false
    /// The look into the project folders under way, if any (tests wait on it).
    private(set) var scanTask: Task<Void, Never>?
    private(set) var scanCount = 0

    init(settings: SettingsStore, clock: any MonocleClock, environment: ProjectsEnvironment,
         repositorySource: @escaping @MainActor () -> (any RepositoryFolderSource)?) {
        self.settings = settings
        self.clock = clock
        self.environment = environment
        self.repositorySource = repositorySource
        hits.reserveCapacity(MatchEngine.topK)
        // A branch checked in the background differs from the one drawn: the rows are asked
        // again (the selection stays where it is) and drawn with it.
        branches.onChange = { [weak self] in
            guard let self else { return }
            self.host?.indexDidChange(self.id)
        }
    }

    public var keywords: [ProviderKeyword] { [ProjectsProvider.keyword] }

    public var status: ProviderStatus {
        ProviderStatus(itemCount: items.count, isIndexing: scanTask != nil, message: items.count == 1 ? "1 project" : "\(items.count) projects")
    }

    // MARK: Lifecycle

    public func start(host: any ProviderHost) {
        self.host = host
        if let source = repositorySource() {
            source.hidesRepositoryFolderRows = true
            source.onRepositoriesChange = { [weak self] in self?.scheduleRebuild() }
            source.repositoryRow = { [weak self] path in
                guard let self, let slot = self.slotByPath[path] else { return nil }
                return self.items[slot]
            }
            indexed = source.repositoryFolders
        }
        observation = settings.observe { [weak self] _, new in
            guard let self else { return }
            if ProjectsOptions.read(new).folders != self.scannedFolders { self.rescan(force: true) }
        }
        rebuild()
        rescan(force: true)
    }

    public func stop() {
        observation?.cancel()
        observation = nil
        scanTask?.cancel()
        scanTask = nil
        if let source = repositorySource() {
            source.onRepositoriesChange = nil
            source.repositoryRow = nil
            source.hidesRepositoryFolderRows = false
        }
    }

    public func reindex() { rescan(force: true) }

    public func launcherDidShow() {
        branches.launcherDidShow()
        rescan(force: false)
    }

    /// The index's list changed: read it once, after the batch that changed it.
    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildScheduled = false
                self.indexed = self.repositorySource()?.repositoryFolders ?? []
                self.rebuild()
            }
        }
    }

    /// Looks into the project folders in the background, unless that was done less than
    /// `rescanInterval` ago or a look is under way. Returns at once.
    func rescan(force: Bool) {
        guard scanTask == nil else {
            if force { rescanPending = true }
            return
        }
        let now = clock.now()
        if !force, let last = lastScan, now.timeIntervalSince(last) < ProjectsProvider.rescanInterval { return }
        lastScan = now
        scanCount += 1
        let options = ProjectsOptions.read(settings.settings)
        // Set now, not when the look ends: a settings change meanwhile that leaves the folders as
        // they are must not start a second look.
        scannedFolders = options.folders
        let roots = options.expandedFolders(home: environment.home)
        let scan = environment.scan
        scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { scan(roots) }.value
            guard let self, !Task.isCancelled else { return }
            self.scanTask = nil
            self.scanned = found
            self.rebuild()
            if self.rescanPending {
                self.rescanPending = false
                self.rescan(force: true)
            }
        }
    }

    /// Makes the rows again from both sources; nothing happens when the list is the same.
    private func rebuild() {
        let paths = Array(Set(indexed).union(scanned)).sorted()
        guard paths != items.map(\.id.key) else { return }
        items = paths.map { path in
            Item(id: ItemID(provider: id, key: path), kind: .project, title: (path as NSString).lastPathComponent,
                 icon: .fileIcon(path: path), payload: .file(URL(fileURLWithPath: path, isDirectory: true)))
        }
        engine.build(names: items.map(\.title), priorities: [])
        slotByPath = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($1, $0) })
        sortedSlots = items.indices.sorted {
            items[$0].title.localizedStandardCompare(items[$1].title) == .orderedAscending
        }
        branches.keep(only: Set(paths))
        host?.indexDidChange(id)
    }

    // MARK: Rows

    public func query(_ query: Query, into results: inout [Candidate]) {
        if let keyword = query.keyword {
            guard keyword.prefix == ProjectsProvider.keyword.prefix else { return }
            if query.text.isEmpty {
                // The scope's empty field: every project, by name.
                for (rank, slot) in sortedSlots.prefix(MatchEngine.topK).enumerated() {
                    results.append(Candidate(item: items[slot], score: Int32(MatchEngine.topK - rank)))
                }
                return
            }
        } else if query.text.isEmpty {
            return
        }
        guard !items.isEmpty else { return }
        _ = engine.query(query.text, into: &hits)
        for hit in hits where hit.id < items.count {
            results.append(Candidate(item: items[hit.id], score: hit.score))
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, let slot = slotByPath[id.key] else { return nil }
        return items[slot]
    }

    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, !query.text.isEmpty,
              query.keyword.map({ $0.prefix == ProjectsProvider.keyword.prefix }) ?? true,
              let slot = slotByPath[id.key], let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: items[slot], score: score)
    }

    /// The row's trailing text: its branch, or a detached HEAD's short hash. From memory only:
    /// a row drawn for the first time this show has its HEAD checked in the background.
    func branchText(for item: Item) -> String {
        guard item.kind == .project, item.id.provider == id else { return "" }
        return branches.cachedHead(ofRepository: item.id.key)?.display ?? ""
    }
}
