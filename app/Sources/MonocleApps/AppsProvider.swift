import Foundation
import CoreServices
import MonocleCore

/// Watches folders with FSEvents and calls back (on its own queue) after changes settle.
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "app.monocle.personal.apps-watch", qos: .utility)
    private let onChange: @Sendable () -> Void

    init?(folders: [String], latency: Double, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, existing as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }

    deinit { stop() }
}

/// Applications: the synchronous, same-frame provider. Its index is a
/// `MatchEngine` with the apps tuning, updated in place when the folders change.
@MainActor
public final class AppsProvider: Provider {
    public static let providerID: ProviderID = "apps"
    public let id = AppsProvider.providerID

    public let folders: [String]
    public let allowList: [String]
    private let watchFolders: Bool
    private let home: String

    private var engine = MatchEngine(config: .apps)
    /// Slot id -> the prebuilt item (nothing is allocated per keystroke but the candidates).
    private var items: [Item?] = []
    private var names: [String?] = []
    private var slotByPath: [String: Int] = [:]
    private var hits: [Hit] = []
    private weak var host: (any ProviderHost)?
    private var watcher: FolderWatcher?
    private var scanGeneration = 0
    private var isScanning = false
    /// Completed scans, for tests and the status line.
    public private(set) var scanCount = 0
    /// Called on the main actor after each scan has been applied.
    public var onIndexChanged: (() -> Void)?

    public init(folders: [String] = AppScanner.standardFolders, allowList: [String] = AppScanner.defaultAllowList,
                watchFolders: Bool = true, home: String = NSHomeDirectory()) {
        self.folders = folders
        self.allowList = allowList
        self.watchFolders = watchFolders
        self.home = home
        hits.reserveCapacity(MatchEngine.topK)
    }

    public var status: ProviderStatus {
        ProviderStatus(itemCount: engine.count, isIndexing: isScanning, message: "\(engine.count) applications")
    }

    public var appCount: Int { engine.count }

    // MARK: Lifecycle

    public func start(host: any ProviderHost) {
        self.host = host
        rescanInBackground()
        guard watchFolders, watcher == nil else { return }
        watcher = FolderWatcher(folders: folders, latency: 1.0) { [weak self] in
            Task { @MainActor in self?.rescanInBackground() }
        }
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        scanGeneration += 1
    }

    public func reindex() { rescanInBackground() }

    /// Lists the folders off the main thread, then applies the difference on it.
    public func rescanInBackground() {
        scanGeneration += 1
        let gen = scanGeneration
        isScanning = true
        let folders = self.folders, allowList = self.allowList
        DispatchQueue.global(qos: .userInitiated).async {
            let records = AppScanner.scan(folders: folders, allowList: allowList)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard gen == self.scanGeneration else { return }
                    self.apply(records)
                }
            }
        }
    }

    /// Lists the folders and applies the result before returning. For tests and tools.
    public func rescanNow() {
        scanGeneration += 1
        apply(AppScanner.scan(folders: folders, allowList: allowList))
    }

    /// An application row is its icon and name only (SPEC 19): no path, no subtitle. Where it
    /// lives is one Tab away, in Show in Finder's subtitle.
    private func makeItem(_ r: AppRecord) -> Item {
        Item(id: ItemID(provider: id, key: r.path), kind: .app, title: r.name,
             icon: .fileIcon(path: r.path), payload: .file(URL(fileURLWithPath: r.path)))
    }

    /// Applies a fresh listing as add / remove / rename on the live index, so ids and slots of unchanged apps stay.
    func apply(_ records: [AppRecord]) {
        var incoming: [String: AppRecord] = [:]
        for r in records { incoming[r.path] = r }
        var changed = false
        for (path, slot) in slotByPath where incoming[path] == nil {
            engine.remove(slot)
            items[slot] = nil
            names[slot] = nil
            slotByPath[path] = nil
            changed = true
        }
        var added: [ItemIcon] = []
        for r in records {
            if let slot = slotByPath[r.path] {
                if names[slot] != r.name {
                    engine.rename(slot, to: r.name)
                    names[slot] = r.name
                    items[slot] = makeItem(r)
                    changed = true
                }
            } else {
                let slot = engine.add(r.name)
                if slot >= items.count {
                    items.append(contentsOf: repeatElement(nil, count: slot - items.count + 1))
                    names.append(contentsOf: repeatElement(nil, count: slot - names.count + 1))
                }
                let item = makeItem(r)
                items[slot] = item
                names[slot] = r.name
                slotByPath[r.path] = slot
                added.append(item.icon)
                changed = true
            }
        }
        isScanning = false
        scanCount += 1
        if !added.isEmpty { host?.prewarmIcons(added) }
        if changed { host?.indexDidChange(id) }
        onIndexChanged?()
    }

    // MARK: Query

    public func query(_ query: Query, into results: inout [Candidate]) {
        guard !query.isEmpty else { return }  // an empty field shows no apps (never a default Return target)
        _ = engine.query(query.text, into: &hits)
        for h in hits {
            if let item = items[h.id] { results.append(Candidate(item: item, score: h.score)) }
        }
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, let slot = slotByPath[id.key] else { return nil }
        return items[slot]
    }

    /// One app with its real text score, also when the top 50 cut it off (a learned pick).
    public func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, !query.isEmpty, let slot = slotByPath[id.key], let item = items[slot],
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: item, score: score)
    }

    /// Every indexed app's icon, for prewarming.
    public var allIcons: [ItemIcon] { items.compactMap { $0?.icon } }
}

/// Open and Show in Finder for applications. Open is the default action of
/// the `.app` kind (what Return runs): this module owns the kind. MonocleActions
/// adds Quit and Show Info after these, at the same priority and never as a default.
@MainActor
public final class AppActions: ActionProvider {
    /// The home folder, shown as "~" in Show in Finder's subtitle.
    private let home: String

    public init(home: String = NSHomeDirectory()) { self.home = home }

    /// The folder Show in Finder opens, as every Show in Finder row in the app shows it: the
    /// enclosing folder, the home folder as "~".
    static func enclosingFolder(of url: URL, home: String) -> String {
        let path = url.deletingLastPathComponent().path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard let url = item.payload.fileURL else { return [] }
        return [
            Action(id: .open, title: "Open", subtitle: item.title, icon: .symbol("arrow.up.forward.app"), isDefault: true) { ctx in
                ctx.host.open(url)
                return .dismiss
            },
            Action(id: .showInFinder, title: "Show in Finder", subtitle: AppActions.enclosingFolder(of: url, home: home),
                   icon: .symbol("folder")) { ctx in
                ctx.host.reveal(url)
                return .dismiss
            },
        ]
    }
}

public enum AppsModule: MonocleModule {
    public static let moduleName = "Apps"

    public static func register(in registrar: ModuleRegistrar) {
        registrar.add(provider: AppsProvider())
        registrar.add(actions: AppActions(), for: [.app])
    }
}
