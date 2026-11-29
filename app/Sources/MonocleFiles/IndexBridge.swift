import Foundation
import FileIndexKit
import MonocleCore

/// The part of `FileIndex` the provider uses, so a test can stand a recording double in its
/// place and prove that nothing is asked of the file system while file search is off.
protocol FileIndexBackend: AnyObject, Sendable {
    var consumer: FileIndexConsumer? { get set }
    func start()
    func stop()
    func setConfiguration(_ configuration: IndexConfiguration)
    func rescan(root path: String?)
    func flushEvents()
    func waitUntilIdle()
}

extension FileIndex: FileIndexBackend {}

/// Everything the module takes from outside itself. `live` is the real thing and is used only
/// by `FilesModule.register(in:)`; tests build their own over temporary folders.
struct FilesEnvironment {
    /// The home folder, for "~" in the settings and in subtitles. A string: nothing is read.
    var home: String = NSHomeDirectory()
    var locale: Locale = .current
    /// Makes the index for a configuration, keeping its snapshot in the given folder. Called
    /// only once file search has been switched on.
    var makeIndex: @MainActor (IndexConfiguration, URL, any IndexClock) -> any FileIndexBackend
    /// Deletes the snapshot in the given folder (file search was switched off).
    var removeSnapshot: @Sendable (URL) -> Void
    /// How long one slice of index changes may hold the main thread.
    var sliceBudgetNanoseconds: UInt64 = 500_000
    /// The pause between two slices, during which key presses are handled.
    var slicePause: DispatchTimeInterval = .milliseconds(1)
    /// How long excluded-folder counts wait for the next change before they are made (SPEC 22),
    /// so a burst of exclusions is counted in one pass.
    var exclusionCountDelay: DispatchTimeInterval = .milliseconds(250)

    static var live: FilesEnvironment {
        FilesEnvironment(
            makeIndex: { configuration, directory, clock in
                FileIndex(configuration: configuration, storage: DirectorySnapshotStorage(directory: directory),
                          eventSource: FSEventsSource(), clock: clock)
            },
            removeSnapshot: { directory in try? DirectorySnapshotStorage(directory: directory).remove() })
    }
}

/// The app's clock as the kit's.
struct IndexClockAdapter: IndexClock {
    let clock: any MonocleClock
    func now() -> Date { clock.now() }
}

/// A batch of the kit's changes as catalogue operations.
struct FileOpBatch: Sendable {
    var generation: Int
    var ops: [FileOp]
    /// Entry ids in use are below this.
    var idUpperBound: Int
    /// The batch restores entries from the saved snapshot.
    var isSnapshot: Bool
}

/// Receives the kit's change feed on the index queue, copies what a row needs out of the view
/// and hands it on. Nothing here runs on the main thread.
final class IndexBridge: FileIndexConsumer, @unchecked Sendable {
    let generation: Int
    private let deliver: @Sendable (FileOpBatch) -> Void
    private let deliverStatus: @Sendable (Int, [RootStatus]) -> Void

    init(generation: Int, deliver: @escaping @Sendable (FileOpBatch) -> Void,
         deliverStatus: @escaping @Sendable (Int, [RootStatus]) -> Void) {
        self.generation = generation
        self.deliver = deliver
        self.deliverStatus = deliverStatus
    }

    func fileIndex(_ index: FileIndex, didApply batch: ChangeBatch, view: IndexView) {
        let ops = IndexBridge.operations(for: batch.changes, view: view)
        guard !ops.isEmpty else { return }
        deliver(FileOpBatch(generation: generation, ops: ops, idUpperBound: view.idUpperBound,
                            isSnapshot: batch.cause == .snapshot))
    }

    func fileIndex(_ index: FileIndex, didUpdateStatus statuses: [RootStatus]) {
        deliverStatus(generation, statuses)
    }

    static func operations(for changes: [EntryChange], view: IndexView) -> [FileOp] {
        var ops: [FileOp] = []
        ops.reserveCapacity(changes.count)
        for change in changes {
            switch change {
            case .added(let id):
                guard let record = view.record(of: id) else { continue }
                ops.append(.add(entry: id.rawValue, parent: record.parent?.rawValue ?? FileCatalog.none,
                                name: record.name, matchName: matchName(record.name, isRoot: record.parent == nil),
                                kind: kind(record.kind), days: TieBreak.days(record.modificationDate),
                                repository: view.isRepository(id)))
            case .removed(let id):
                ops.append(.remove(entry: id.rawValue))
            case .renamed(let id, _, _):
                guard let name = view.name(of: id) else { continue }
                let parent = view.parent(of: id)
                ops.append(.rename(entry: id.rawValue, parent: parent?.rawValue ?? FileCatalog.none, name: name,
                                   matchName: matchName(name, isRoot: parent == nil)))
            case .modified(let id):
                guard let date = view.modificationDate(of: id) else { continue }
                ops.append(.modify(entry: id.rawValue, days: TieBreak.days(date)))
                if let flag = repositoryFlagOp(id, view: view) { ops.append(flag) }
            }
        }
        return ops
    }

    /// The catalogue change for an item Monocle itself just filed (Move to…), applied at once so
    /// the item is found at its new place on the next keystroke (`FilesProvider.applyMove`). The
    /// kit's own report of the move follows from FSEvents and lands on the same entry; if the
    /// destination is not indexed the entry leaves the catalogue, as the kit would report.
    static func moveOperation(entry: UInt32, newParent: UInt32?, name: String) -> FileOp {
        guard let newParent else { return .remove(entry: entry) }
        return .rename(entry: entry, parent: newParent, name: name, matchName: matchName(name, isRoot: false))
    }

    /// A folder's repository flag as it is now (dev-projects): sent with every change to a
    /// folder, since a ".git" made or removed inside it is reported as the folder's modification.
    /// The catalogue ignores it when nothing changed.
    static func repositoryFlagOp(_ id: EntryID, view: IndexView) -> FileOp? {
        guard view.kind(of: id) == .folder else { return nil }
        return .setRepository(entry: id.rawValue, isRepository: view.isRepository(id))
    }

    static func kind(_ kind: EntryKind) -> UInt8 {
        switch kind {
        case .file: return FileCatalog.fileKind
        case .folder: return FileCatalog.folderKind
        case .package: return FileCatalog.packageKind
        }
    }

    /// What the engine matches, when it is not the stored name: a root folder is matched by its
    /// last path component, and a name with non-ASCII characters in composed form, which is
    /// what a keyboard types (the engine compares those bytes exactly).
    static func matchName(_ name: String, isRoot: Bool) -> String? {
        let base = isRoot ? FileCatalog.lastComponent(name) : name
        if base.utf8.allSatisfy({ $0 < 0x80 }) { return isRoot ? base : nil }
        let composed = base.precomposedStringWithCanonicalMapping
        return isRoot || composed.utf8.elementsEqual(base.utf8) == false ? composed : nil
    }
}
