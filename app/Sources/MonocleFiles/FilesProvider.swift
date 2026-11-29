import Foundation
import FileIndexKit
import MonocleCore

/// Files and folders (SPEC 4): the synchronous, same-frame provider over an in-memory
/// `MatchEngine`, fed by FileIndexKit.
///
/// **Nothing is read until file search is switched on** (`FilesOptions.enabled`, off by
/// default). Until then no index exists: no folder is listed, no snapshot is loaded, no event
/// stream is opened, and every entry point of this class returns without touching the disk.
///
/// The kit crawls, loads its snapshot and follows FSEvents on its own queue. Its change feed
/// is copied into plain operations there (`IndexBridge`) and applied here on the main actor in
/// short time-boxed slices with a pause between them, so a key press never waits behind more
/// than one slice.
@MainActor
public final class FilesProvider: Provider, IndexStatusSource, ExcludedFolderSource, FolderIndex, RepositoryFolderSource {
    public static let providerID: ProviderID = "files"
    public let id = FilesProvider.providerID

    /// One folder of `Settings.indexedFolders`, as the index sees it.
    struct FolderState: Equatable {
        var status: IndexFolderStatus
    }

    /// What applying the change feed cost the main thread.
    struct ApplyStats: Equatable {
        var batches = 0
        var operations = 0
        var snapshotOperations = 0
        var slices = 0
        var totalNanoseconds: UInt64 = 0
        var longestSliceNanoseconds: UInt64 = 0
    }

    private let settings: SettingsStore
    private let storage: StorageRoot
    private let clock: any MonocleClock
    private let environment: FilesEnvironment
    private weak var host: (any ProviderHost)?
    private var observation: SettingsStore.Observation?
    private var started = false

    // The index, present only while file search is on.
    private var backend: (any FileIndexBackend)?
    private var bridge: IndexBridge?
    private var generation = 0
    private var configuration: IndexConfiguration?
    /// How the excluded folders map onto the folders the kit reads (SPEC 22).
    private(set) var plan = ExclusionPlan()
    /// Starts and stops of indexes run here one after another, off the main thread.
    private let lifecycle = DispatchQueue(label: "app.monocle.personal.files-lifecycle", qos: .utility)

    private var catalog = FileCatalog()
    private var hits: [Hit] = []
    private var rootStatuses: [RootStatus] = []
    private(set) var folderStates: [FolderState] = []

    /// What each excluded folder took out of the index when it took effect, by its settings
    /// spelling (SPEC 22). Counted in the catalogue, never by reading the folder; kept next to
    /// the snapshot so it survives a relaunch.
    private var hiddenCounts: [String: Int] = [:]
    static let hiddenCountsFileName = "excluded-folder-counts.json"
    /// A count still to be made: the entries an exclusion takes out, and the catalogue's links
    /// frozen just before those entries leave it.
    private struct CountJob: Sendable {
        var token: Int
        var tops: [UInt32]
        var tree: FileCatalog.Tree
    }
    /// Exclusions whose count is being made, with the job that will answer, kept until its
    /// result is taken (so a quit can still finish it). A result whose token is no longer here
    /// (the exclusion was removed, or made again) is dropped.
    private var counting: [String: CountJob] = [:]
    /// Those of `counting` still waiting out `exclusionCountDelay`, so a burst of changes is
    /// counted in one pass.
    private var queuedCounts: Set<String> = []
    private var countToken = 0
    private var countTimer = 0
    /// How many passes of `counter` have been started: the wait coalesces a burst into one.
    private(set) var countPasses = 0
    /// Counting walks a whole subtree, tens of thousands of entries for a big folder: never on
    /// the main thread, where it would hold up a key press in the launcher.
    private let counter = DispatchQueue(label: "app.monocle.personal.files-excluded-counts", qos: .utility)

    // Changes waiting to be applied.
    private var pending: [FileOpBatch] = []
    private var pendingBatch = 0
    private var pendingOp = 0
    private var pendingBatchChanged = false
    private var drainScheduled = false
    private(set) var applyStats = ApplyStats()

    public var onChange: (@MainActor () -> Void)?

    // MARK: Repositories (dev-projects)

    public var onRepositoriesChange: (@MainActor () -> Void)?
    /// Set by MonocleProjects once it shows these folders as project rows.
    public var hidesRepositoryFolderRows = false
    public var repositoryRow: (@MainActor (String) -> Item?)?

    /// Rebuilt from the catalogue when asked: a path walk per repository, a few hundred at most.
    public var repositoryFolders: [String] { catalog.repositories.compactMap { catalog.path(of: $0) }.sorted() }

    /// A folder row the projects module shows as a project instead (one Set lookup per folder hit).
    private func isHiddenRepository(_ entry: UInt32) -> Bool {
        hidesRepositoryFolderRows && catalog.isRepository(entry)
    }

    init(settings: SettingsStore, storage: StorageRoot, clock: any MonocleClock, environment: FilesEnvironment) {
        self.settings = settings
        self.storage = storage
        self.clock = clock
        self.environment = environment
        hits.reserveCapacity(MatchEngine.topK)
    }

    // MARK: State

    /// File search is switched on and an index exists.
    var isActive: Bool { backend != nil }
    /// The master switch (`IndexStatusSource`): `Settings.modules["Files"].enabled`.
    public var isEnabled: Bool { FilesOptions.read(settings.settings).enabled }

    /// The Index tab's switch and the first-run step. The provider follows the store, so
    /// turning it on here is what makes the index (and so what makes macOS ask).
    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        settings.update { settings in
            var options = FilesOptions.read(settings)
            options.enabled = enabled
            settings.setModuleSettings(FilesModule.moduleName, options)
        }
        // Before `start` nothing observes the store: tell the listener ourselves.
        if !started { onChange?() }
    }
    var entryCount: Int { catalog.count }
    /// Changes received from the index and not applied yet.
    var hasPendingChanges: Bool { pendingBatch < pending.count || drainScheduled }
    var snapshotDirectory: URL { storage.moduleDirectory(FilesModule.moduleName) }

    public var keywords: [ProviderKeyword] { isActive ? BrowseQuery.keywords : [] }

    public var status: ProviderStatus {
        guard isActive else { return ProviderStatus() }
        let denied = folderStates.filter { $0.status.accessDenied }.count
        let scanning = folderStates.contains { $0.status.isScanning } || hasPendingChanges
        let message = denied > 0 ? "macOS denied access to \(FilesText.folders(denied))"
            : "\(FilesText.count(catalog.count, locale: environment.locale))"
        return ProviderStatus(itemCount: catalog.count, isIndexing: scanning, message: message)
    }

    public var indexFolders: [IndexFolderStatus] { folderStates.map(\.status) }

    // MARK: Lifecycle

    public func start(host: any ProviderHost) {
        self.host = host
        started = true
        observation = settings.observe { [weak self] _, _ in self?.reconcile() }
        reconcile()
    }

    /// At quit: the index is stopped here and now, so its snapshot and event id are on disk
    /// before the process ends.
    public func stop() {
        observation?.cancel()
        observation = nil
        started = false
        generation += 1
        pending.removeAll()
        pendingBatch = 0
        pendingOp = 0
        // Counts still being made are finished here: once the folder has left the index there
        // is nothing to count after a relaunch. Their save is queued ahead of the stop below.
        if !counting.isEmpty {
            for (path, job) in counting { hiddenCounts[path] = job.tree.subtreeCount(job.tops) }
            saveHiddenCounts()
        }
        counting = [:]
        queuedCounts = []
        guard let old = backend else { return }
        backend = nil
        bridge = nil
        lifecycle.sync { old.stop() }
    }

    /// Status menu > Rescan Now, and the Index tab's button: every folder is checked against
    /// the disk again (a folder macOS denied before is tried again). Entries keep their ids.
    public func reindex() {
        guard let backend else { return }
        backend.rescan(root: nil)
    }
    public func rescan() { reindex() }

    /// Events FSEvents is still holding back are asked for now, so what the panel shows is current.
    public func launcherDidShow() { backend?.flushEvents() }

    /// Brings the index in line with the settings: made when file search is switched on,
    /// reconfigured when folders or rules change, torn down when it is switched off.
    private func reconcile() {
        guard started else { return }
        let current = settings.settings
        guard FilesOptions.read(current).enabled else {
            if backend != nil { tearDown() }
            return
        }
        let newPlan = FolderExclusions.plan(for: current, home: environment.home)
        let wanted = FilesRules.configuration(for: current, home: environment.home, plan: newPlan)
        if let backend {
            let planChanged = newPlan != plan
            // Before the kit is told: the catalogue still holds what is about to leave.
            if planChanged { noteHiddenCounts(newPlan) }
            plan = newPlan
            if wanted != configuration {
                configuration = wanted
                backend.setConfiguration(wanted)
            }
            refreshFolderStates(force: planChanged)
            return
        }
        plan = newPlan
        hiddenCounts = loadHiddenCounts()
        pruneHiddenCounts()
        generation += 1
        let gen = generation
        let bridge = IndexBridge(
            generation: gen,
            deliver: { [weak self] batch in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(batch) } }
            },
            deliverStatus: { [weak self] gen, statuses in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(statuses, generation: gen) } }
            })
        let index = environment.makeIndex(wanted, snapshotDirectory, IndexClockAdapter(clock: clock))
        index.consumer = bridge
        self.bridge = bridge
        backend = index
        configuration = wanted
        rootStatuses = []
        lifecycle.async { index.start() }
        refreshFolderStates(force: true)
        host?.keywordsDidChange(id)
    }

    /// File search was switched off: the index stops, what it held in memory goes, and so does
    /// the snapshot on disk, so no list of the user's file names outlives the switch.
    private func tearDown() {
        guard let old = backend else { return }
        generation += 1
        backend = nil
        bridge = nil
        configuration = nil
        pending.removeAll()
        pendingBatch = 0
        pendingOp = 0
        let discarded = Discarded(catalog)
        let hadRepositories = !catalog.repositories.isEmpty
        catalog = FileCatalog()
        if hadRepositories { onRepositoriesChange?() }
        rootStatuses = []
        plan = ExclusionPlan()
        hiddenCounts = [:]
        counting = [:]
        queuedCounts = []
        let directory = snapshotDirectory, remove = environment.removeSnapshot
        let countsFile = hiddenCountsFile
        lifecycle.async {
            old.stop()
            remove(directory)
            try? FileManager.default.removeItem(at: countsFile)
            // Sixty thousand names are let go here, not on the main thread.
            discarded.release()
        }
        refreshFolderStates(force: true)
        host?.keywordsDidChange(id)
        host?.indexDidChange(id)
    }

    // MARK: The change feed

    private func receive(_ batch: FileOpBatch) {
        guard batch.generation == generation, backend != nil else { return }
        pending.append(batch)
        applyStats.batches += 1
        applyStats.operations += batch.ops.count
        if batch.isSnapshot { applyStats.snapshotOperations += batch.ops.count }
        if !drainScheduled { drain() }
    }

    private func receive(_ statuses: [RootStatus], generation gen: Int) {
        guard gen == generation, backend != nil else { return }
        rootStatuses = statuses
        refreshFolderStates()
    }

    /// Applies waiting changes until the slice's time is used up, then gives the main thread
    /// back and continues after a pause. The host hears of each of the kit's batches once.
    private func drain() {
        drainScheduled = false
        let repositoriesBefore = catalog.repositoriesVersion
        let start = DispatchTime.now().uptimeNanoseconds
        let budget = environment.sliceBudgetNanoseconds
        var applied = 0
        var outOfTime = false
        var notify = false
        loop: while pendingBatch < pending.count {
            if pendingOp == 0 { catalog.reserve(pending[pendingBatch].idUpperBound) }
            let total = pending[pendingBatch].ops.count
            while pendingOp < total {
                if catalog.apply(pending[pendingBatch].ops[pendingOp]) { pendingBatchChanged = true }
                pendingOp += 1
                applied += 1
                if applied & 31 == 0, DispatchTime.now().uptimeNanoseconds - start >= budget {
                    outOfTime = true
                    if pendingOp < total { break loop }
                }
            }
            pending[pendingBatch].ops = []
            pendingBatch += 1
            pendingOp = 0
            if pendingBatchChanged {
                // One call per batch; it makes the panel ask again, so the slice ends here.
                pendingBatchChanged = false
                notify = true
                break
            }
            if outOfTime { break }
        }
        if pendingBatch == pending.count {
            pending.removeAll(keepingCapacity: true)
            pendingBatch = 0
        }
        let spent = DispatchTime.now().uptimeNanoseconds - start
        applyStats.slices += 1
        applyStats.totalNanoseconds += spent
        applyStats.longestSliceNanoseconds = max(applyStats.longestSliceNanoseconds, spent)
        if pendingBatch < pending.count {
            drainScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + environment.slicePause) { [weak self] in
                MainActor.assumeIsolated { self?.continueDraining() }
            }
        }
        if notify { host?.indexDidChange(id) }
        if catalog.repositoriesVersion != repositoriesBefore { onRepositoriesChange?() }
    }

    private func continueDraining() {
        guard drainScheduled else { return }
        drain()
    }

    // MARK: Folder status

    private func refreshFolderStates(force: Bool = false) {
        let new = computeFolderStates()
        guard force || new != folderStates else { return }
        folderStates = new
        onChange?()
    }

    /// One row per folder of the settings, in that order and spelled as it is written there.
    /// Empty while file search is off.
    private func computeFolderStates() -> [FolderState] {
        guard isActive else { return [] }
        let folders = settings.settings.indexedFolders
        let expanded = folders.map { FilesRules.expand($0, home: environment.home) }
        let aligned = rootStatuses.count == folders.count && zip(rootStatuses, expanded).allSatisfy { $0.path == $1 }
        return folders.indices.map { i in
            // Excluded (SPEC 22): the kit was not given it, so it has no status of its own.
            if plan.excludedRoots.contains(i) {
                return FolderState(status: IndexFolderStatus(path: folders[i], entryCount: 0, problem: FilesText.excluded, isExcluded: true))
            }
            let found = aligned ? rootStatuses[i] : rootStatuses.first { $0.path == expanded[i] }
            guard let root = found else {
                return FolderState(status: IndexFolderStatus(path: folders[i], entryCount: 0, isScanning: true))
            }
            var status = IndexFolderStatus(path: folders[i], entryCount: root.entryCount, lastScan: root.lastScan)
            switch root.state {
            case .pending, .scanning: status.isScanning = true
            case .idle: break
            case .accessDenied: status.accessDenied = true
            case .incomplete: status.problem = FilesText.incomplete
            case .missing: status.problem = FilesText.missing
            case .failed: status.problem = FilesText.unreadable
            case .invalidPath: status.problem = FilesText.invalidPath
            case .duplicate: status.problem = FilesText.duplicate
            }
            return FolderState(status: status)
        }
    }

    // MARK: Excluded folders (SPEC 22)

    /// One entry per excluded folder of the settings, in that order. Empty while file search is off.
    public var excludedFolders: [ExcludedFolderStatus] {
        guard isActive else { return [] }
        return plan.exclusions.map { e in
            if e.isOutside { return ExcludedFolderStatus(path: e.path, isOutsideIndexedFolders: true) }
            if !e.isInEffect {
                return ExcludedFolderStatus(path: e.path, problem: FilesText.insideExcludedFolder, isInsideExcludedFolder: true)
            }
            return ExcludedFolderStatus(path: e.path, hiddenCount: hiddenCounts[e.path], isCounting: counting[e.path] != nil)
        }
    }

    /// The folder `path` would be written as in `Settings.exclusions.excludedFolders`, when the
    /// Tab list may offer to exclude it: file search is on, the folder is inside a folder the
    /// index reads (or is one), and no exclusion covers it already. nil otherwise.
    ///
    /// `path` is a row's path, which the index spells as the disk does; it is compared with the
    /// spellings the plan resolved when the settings changed, so nothing here asks the disk.
    func exclusionCandidate(forFolder path: String) -> String? {
        guard isActive else { return nil }
        let current = settings.settings
        let home = environment.home
        for e in plan.exclusions where FolderExclusions.relation(of: path, path, to: e.expanded, e.canonical) != .unrelated {
            return nil
        }
        guard plan.roots.count == current.indexedFolders.count else { return nil }
        for (i, folder) in current.indexedFolders.enumerated() where !plan.excludedRoots.contains(i) {
            let root = plan.roots[i]
            // The spelling of the settings' folder, so "~" survives the index's resolved paths.
            switch FolderExclusions.relation(of: path, path, to: root, plan.rootsCanonical[i]) {
            case .same: return folder
            case .inside(let relative): return FolderExclusions.abbreviate(root + "/" + relative, home: home)
            case .unrelated: continue
            }
        }
        return nil
    }

    /// Adds a folder to `Settings.exclusions.excludedFolders`; the index follows the store.
    func exclude(_ folder: String) {
        let normalized = MonocleCore.ExclusionRules.normalizedFolder(folder)
        guard !normalized.isEmpty, !settings.settings.exclusions.excludedFolders.contains(normalized) else { return }
        settings.update { $0.exclusions.excludedFolders.append(normalized) }
    }

    /// Queues a count, in the catalogue, of what each exclusion that takes effect now is about
    /// to take out: the folder and everything under it, or the indexed folders it is or
    /// contains. Here on the main thread only the top entries are looked up (a short path walk)
    /// and the links frozen, before the kit's removals reach the catalogue; the walk itself runs
    /// on `counter` once `exclusionCountDelay` has passed with no further change. An exclusion
    /// that held nothing the catalogue knows (already hidden, not scanned yet) gets no count.
    /// Nothing is read from the disk.
    private func noteHiddenCounts(_ newPlan: ExclusionPlan) {
        let wasInEffect = Set(plan.exclusions.filter(\.isInEffect).map(\.path))
        var tree: FileCatalog.Tree?
        for e in newPlan.exclusions where e.isInEffect && !wasInEffect.contains(e.path) {
            var tops: [UInt32] = []
            if e.isInsideIndexedFolder {
                if let entry = catalog.entry(forPath: e.canonical) ?? catalog.entry(forPath: e.expanded) { tops.append(entry) }
            }
            for root in e.containsRoots {
                guard let r = newPlan.roots.firstIndex(of: root) else { continue }
                if let entry = catalog.entry(forPath: newPlan.rootsCanonical[r]) ?? catalog.entry(forPath: root) { tops.append(entry) }
            }
            guard !tops.isEmpty else { continue }
            let frozen = tree ?? catalog.tree
            tree = frozen
            countToken += 1
            counting[e.path] = CountJob(token: countToken, tops: tops, tree: frozen)
            queuedCounts.insert(e.path)
        }
        let before = hiddenCounts.count
        pruneHiddenCounts(newPlan)
        if hiddenCounts.count != before { saveHiddenCounts() }
        if !queuedCounts.isEmpty { scheduleCounts() }
    }

    /// Restarts the wait: the counts are made once changes have stopped for `exclusionCountDelay`.
    private func scheduleCounts() {
        countTimer += 1
        let timer = countTimer
        DispatchQueue.main.asyncAfter(deadline: .now() + environment.exclusionCountDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.countTimer == timer else { return }
                self.startCounts()
            }
        }
    }

    /// Internal so tests can end the wait themselves.
    func startCounts() {
        let jobs = counting.filter { queuedCounts.contains($0.key) }
        queuedCounts = []
        guard !jobs.isEmpty else { return }
        countPasses += 1
        let gen = generation
        counter.async { [weak self] in
            let counts = jobs.mapValues { (token: $0.token, count: $0.tree.subtreeCount($0.tops)) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finishCounts(counts, generation: gen) } }
        }
    }

    /// Takes the counts whose exclusion still waits for them, keeps them next to the snapshot
    /// and tells the Folders page.
    private func finishCounts(_ counts: [String: (token: Int, count: Int)], generation gen: Int) {
        guard gen == generation, backend != nil else { return }
        var changed = false
        for (path, result) in counts where counting[path]?.token == result.token {
            counting[path] = nil
            hiddenCounts[path] = result.count
            changed = true
        }
        guard changed else { return }
        saveHiddenCounts()
        onChange?()
    }

    /// Only exclusions still in the settings keep a count, or wait for one.
    private func pruneHiddenCounts(_ plan: ExclusionPlan? = nil) {
        let paths = Set((plan ?? self.plan).exclusions.map(\.path))
        hiddenCounts = hiddenCounts.filter { paths.contains($0.key) }
        counting = counting.filter { paths.contains($0.key) }
        queuedCounts = queuedCounts.filter { paths.contains($0) }
    }

    private var hiddenCountsFile: URL { snapshotDirectory.appendingPathComponent(Self.hiddenCountsFileName) }

    private func loadHiddenCounts() -> [String: Int] {
        guard let data = try? Data(contentsOf: hiddenCountsFile),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return counts
    }

    private func saveHiddenCounts() {
        let counts = hiddenCounts, file = hiddenCountsFile, directory = snapshotDirectory
        lifecycle.async {
            guard let data = try? JSONEncoder().encode(counts) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: Rows

    private func makeItem(_ entry: UInt32) -> Item? {
        guard let name = catalog.displayName(of: entry), let folder = catalog.folderPath(of: entry),
              let kind = catalog.kind(of: entry) else { return nil }
        let path = FileCatalog.join(folder, name)
        // `isDirectory` is given, so making the URL never asks the disk what the path is.
        return Item(id: ItemID(provider: id, key: path), kind: kind == FileCatalog.folderKind ? .folder : .file,
                    title: name, subtitle: FilesText.parentName(folder), icon: .fileIcon(path: path),
                    payload: .file(URL(fileURLWithPath: path, isDirectory: kind != FileCatalog.fileKind)))
    }

    private func tieBreak(_ entry: UInt32) -> Int32 { TieBreak.value(provider: catalog.days(of: entry)) }

    public func query(_ query: Query, into results: inout [Candidate]) {
        guard isActive else { return }
        if query.keyword != nil {
            if let browse = BrowseQuery.parse(query, home: environment.home) {
                browseRows(folder: browse.folder, filter: browse.filter, into: &results)
            }
            return
        }
        guard !query.text.isEmpty else { return }
        _ = catalog.search(query.text, into: &hits)
        for hit in hits {
            guard let entry = catalog.entry(ofSlot: hit.id), !isHiddenRepository(entry), let item = makeItem(entry) else { continue }
            results.append(Candidate(item: item, score: hit.score, tieBreak: tieBreak(entry)))
        }
    }

    // MARK: Text that found nothing (SPEC 24)

    /// The one honest reason why nothing was found, from state already in memory: file search is
    /// off; a chosen folder is not readable (macOS refused it); or the index is still being built.
    /// Asked once the text has stood without a real result, never on a keystroke.
    public func noMatchRows(for query: Query, into results: inout [Candidate]) {
        guard let reason = noMatchReason() else { return }
        results.append(Candidate(item: reason, score: 0))
    }

    func noMatchReason() -> Item? {
        func row(_ key: String, _ title: String, _ subtitle: String, _ symbol: String) -> Item {
            Item(id: ItemID(provider: id, key: key), kind: .noMatchReason, title: title, subtitle: subtitle, icon: .symbol(symbol))
        }
        guard isEnabled else {
            return row(FilesNoMatch.offKey, FilesNoMatch.offTitle, FilesNoMatch.offStep, "doc.text.magnifyingglass")
        }
        guard isActive else { return nil }
        if let denied = folderStates.first(where: { $0.status.accessDenied }) {
            return row(FilesNoMatch.deniedKey, FilesNoMatch.deniedTitle(FilesText.parentName(denied.status.path)),
                       FilesNoMatch.deniedStep, "lock")
        }
        if status.isIndexing {
            return row(FilesNoMatch.indexingKey, FilesNoMatch.indexingTitle,
                       FilesNoMatch.indexingStep(catalog.count, locale: environment.locale), "hourglass")
        }
        return nil
    }

    public func item(for id: ItemID) -> Item? {
        guard isActive, id.provider == self.id, let entry = catalog.entry(forPath: id.key) else { return nil }
        return makeItem(entry)
    }

    /// A recent folder that search now lists as a project (`hidesRepositoryFolderRows`) is that
    /// project's row, so the recent items never show the hidden folder row, nor the repository
    /// twice (QueryPipeline.recentItems keeps the first of equal ids, the newer use).
    public func recentItem(for id: ItemID) -> Item? {
        guard isActive, id.provider == self.id, let entry = catalog.entry(forPath: id.key) else { return nil }
        if isHiddenRepository(entry) { return repositoryRow?(id.key) }
        return makeItem(entry)
    }

    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard isActive, id.provider == self.id else { return nil }
        if query.keyword != nil {
            // Browsing: the text is a path, not a name to score. The row is what browsing shows.
            var rows: [Candidate] = []
            self.query(query, into: &rows)
            return rows.first { $0.item.id == id }
        }
        guard !query.text.isEmpty, let entry = catalog.entry(forPath: id.key), !isHiddenRepository(entry),
              let score = catalog.score(query.text, entry: entry), let item = makeItem(entry) else { return nil }
        return Candidate(item: item, score: score, tieBreak: tieBreak(entry))
    }

    // MARK: Filing (FolderIndex)

    /// Every indexed folder as its row, from memory: Move to…'s destinations. Asked when that
    /// list is shown, never on a keystroke.
    public func folderItems() -> [IndexedFolder] {
        guard isActive else { return [] }
        var out: [IndexedFolder] = []
        catalog.forEachFolder { entry in
            // The row's key is its path (`makeItem`): no second join, no URL arithmetic.
            if let item = makeItem(entry) { out.append(IndexedFolder(item: item, path: item.id.key)) }
        }
        return out
    }

    /// The indexed folder at `url` as its row: the folder a filing went to, learned as a
    /// destination. nil for a folder the index does not hold.
    public func folderItem(at url: URL) -> Item? {
        guard isActive, let entry = indexedEntry(url.path), catalog.kind(of: entry) == FileCatalog.folderKind else { return nil }
        return makeItem(entry)
    }

    /// Monocle just moved an item: the catalogue follows at once (`IndexBridge.moveOperation`),
    /// so a query on the next keystroke finds it at `destination`.
    public func applyMove(from source: URL, to destination: URL) {
        guard isActive, let entry = indexedEntry(source.path), !catalog.isRoot(entry) else { return }
        // A repository moved, or one inside a moved folder, or one replaced: the project rows
        // follow now too (`onRepositoriesChange`, as after a drained batch), not when the
        // file-system report comes.
        let repositoriesBefore = catalog.repositoriesVersion
        defer { if catalog.repositoriesVersion != repositoriesBefore { onRepositoriesChange?() } }
        // A Replace sent the item that was at the destination to the Trash: its entry goes now,
        // so the path is never listed twice while the file-system events are on their way.
        if let replaced = indexedEntry(destination.path), replaced != entry, !catalog.isRoot(replaced) {
            _ = catalog.apply(.remove(entry: replaced))
        }
        let parent = indexedEntry(destination.deletingLastPathComponent().path)
        let op = IndexBridge.moveOperation(entry: entry, newParent: parent.flatMap { catalog.kind(of: $0) == FileCatalog.folderKind ? $0 : nil },
                                           name: destination.lastPathComponent)
        if catalog.apply(op) { host?.indexDidChange(id) }
    }

    /// The entry at a path as the file system gave it, or as it reads with links resolved (the
    /// index spells paths canonically: /private/var, not /var).
    private func indexedEntry(_ path: String) -> UInt32? {
        if let entry = catalog.entry(forPath: path) { return entry }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return resolved == path ? nil : catalog.entry(forPath: resolved)
    }

    // MARK: Browse Into

    /// The indexed folder a typed path means, trying the spellings the index may know it by.
    private func indexedFolder(_ path: String) -> UInt32? {
        var spellings = [path]
        for root in rootStatuses where root.canonicalPath != root.path {
            if FileCatalog.sameIgnoringCase(Substring(path), Substring(root.path)) { spellings.append(root.canonicalPath) }
            else if FileCatalog.sameIgnoringCase(path.prefix(root.path.count + 1), Substring(root.path + "/")) {
                spellings.append(root.canonicalPath + path.dropFirst(root.path.count))
            }
        }
        // The spelling as typed first; then the same path in another case ("~/documents/").
        for ignoringCase in [false, true] {
            for spelling in spellings {
                if let entry = catalog.entry(forPath: spelling, ignoringCase: ignoringCase),
                   catalog.kind(of: entry) == FileCatalog.folderKind { return entry }
            }
        }
        return nil
    }

    /// What is inside `folder`, from memory. A folder outside the index is never read: it
    /// shows the indexed folders that lie under it, so "~/" leads to Documents and the rest.
    private func browseRows(folder: String, filter: String, into results: inout [Candidate]) {
        var folderPath = folder
        while folderPath.count > 1, folderPath.hasSuffix("/") { folderPath.removeLast() }
        var entries: [UInt32] = []
        if let entry = indexedFolder(folderPath) {
            catalog.forEachChild(of: entry) { entries.append($0) }
        } else {
            let prefix = folderPath == "/" ? "/" : folderPath + "/"
            let configured = Dictionary(rootStatuses.map { ($0.canonicalPath, $0.path) }, uniquingKeysWith: { a, _ in a })
            func under(_ path: String) -> Bool { FileCatalog.sameIgnoringCase(path.prefix(prefix.count), Substring(prefix)) }
            for root in catalog.roots {
                guard let path = catalog.path(of: root) else { continue }
                if under(path) || under(configured[path] ?? path) { entries.append(root) }
            }
        }
        let limit = MatchEngine.topK
        if filter.isEmpty {
            // Everything, by name: the 50 first names are picked without sorting the folder.
            var best: [(key: String, entry: UInt32)] = []
            for entry in entries {
                guard let name = catalog.displayName(of: entry) else { continue }
                let key = name.lowercased()
                if best.count == limit, let last = best.last, key >= last.key { continue }
                let at = best.firstIndex { key < $0.key } ?? best.count
                best.insert((key, entry), at: at)
                if best.count > limit { best.removeLast() }
            }
            for (rank, row) in best.enumerated() {
                guard let item = makeItem(row.entry) else { continue }
                results.append(Candidate(item: item, score: Int32(limit - rank), tieBreak: tieBreak(row.entry)))
            }
        } else {
            var matches: [(score: Int32, days: UInt16, entry: UInt32)] = []
            for entry in entries {
                if let score = catalog.score(filter, entry: entry) { matches.append((score, catalog.days(of: entry), entry)) }
            }
            matches.sort { ($0.score, $0.days) > ($1.score, $1.days) }
            for match in matches.prefix(limit) {
                guard let item = makeItem(match.entry) else { continue }
                results.append(Candidate(item: item, score: match.score, tieBreak: TieBreak.value(provider: match.days)))
            }
        }
    }

    // MARK: For tests

    /// Waits until the index has nothing left to do and everything it reported has been applied.
    func settle() async {
        if let backend {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                lifecycle.async {
                    backend.waitUntilIdle()
                    done.resume()
                }
            }
        }
        // What the index queue posted before it went idle is ahead of this in the main queue.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        while hasPendingChanges { try? await Task.sleep(nanoseconds: 500_000) }
    }

    func resetApplyStats() { applyStats = ApplyStats() }

    /// Waits until no excluded-folder count is still being made.
    func countsSettled() async {
        while !counting.isEmpty { try? await Task.sleep(nanoseconds: 500_000) }
    }

    /// The engine alone, without making rows: how many names match.
    func matchCount(_ text: String) -> Int { catalog.search(text, into: &hits) }

    /// Waits for starts and stops of indexes that are still running in the background.
    func lifecycleSettled() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            lifecycle.async { done.resume() }
        }
    }
}

/// Carries the catalogue of an index that was switched off to a background queue, so that its
/// last reference is dropped there.
private final class Discarded: @unchecked Sendable {
    private var catalog: FileCatalog?
    init(_ catalog: FileCatalog) { self.catalog = catalog }
    func release() { catalog = nil }
}
