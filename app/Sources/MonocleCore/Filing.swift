import Foundation

// Filing: moving, copying and making aliases of files into a folder (SPEC 24, design/WAVE6.md
// "move-copy-to-folder"). The values here cross between `FileFiling` (which decides what to do
// and words the notices) and the `ActionHost` filing methods (which do it). `FilingCore` is the
// one implementation over FileManager: the app's host runs it with the real Trash, the tests'
// `TempDirActionHost` with a trash folder of its own, so the same code is tested on temporary
// folders and never touches the user's files or Trash.

/// What is done with the items.
public enum FilingOperation: String, Sendable, Equatable {
    case move, copy, alias
}

/// One item to file, and the name it takes in the folder.
public struct FilingItem: Sendable, Equatable {
    public var source: URL
    /// Its name in the destination: its own, a Keep Both name ("Report 2.pdf"), or an alias's.
    public var name: String
    /// An item of that name is in the folder and goes to the Trash first (Replace).
    public var replacesExisting: Bool

    public init(source: URL, name: String, replacesExisting: Bool = false) {
        self.source = source
        self.name = name
        self.replacesExisting = replacesExisting
    }
}

/// One item as it was filed: enough to put it back.
public struct FiledItem: Sendable, Equatable {
    /// Where the item was (a move), or the original (a copy, an alias).
    public var source: URL
    /// The moved item, the copy or the alias, where it is now.
    public var result: URL
    /// Where the item it replaced went in the Trash, for undo to bring it back.
    public var trashedExisting: URL?

    public init(source: URL, result: URL, trashedExisting: URL? = nil) {
        self.source = source
        self.result = result
        self.trashedExisting = trashedExisting
    }
}

/// What one filing did, handed back to `ActionHost.undoFiling(_:)` by the notice's Undo.
public struct FilingRecord: Sendable, Equatable {
    public var operation: FilingOperation
    public var folder: URL
    public var items: [FiledItem]

    public init(operation: FilingOperation, folder: URL, items: [FiledItem]) {
        self.operation = operation
        self.folder = folder
        self.items = items
    }
}

/// Why filing did not happen. Whatever was done before the failure has been put back, except
/// for `.partial`.
public enum FilingFailure: Error, Sendable, Equatable {
    /// The host has no filing (the default implementations).
    case unsupported
    case sourceMissing(URL)
    case folderMissing
    case readOnly
    /// A move cannot take this item out of the folder it is in (that folder is not writable).
    case unmovable(URL)
    case noSpace
    /// Every item is in the folder already: there is nothing to file.
    case alreadyThere
    /// Two of the items would take the same name in the folder (two 'a.txt' from different
    /// folders): one would land on the other, so neither is filed.
    case sameName(String)
    /// Something of that name turned up in the folder after the clash check (or differs only in
    /// case): nothing is ever written over without Replace.
    case nameTaken(String)
    /// It failed part way and what was done could not all be put back.
    case partial
    /// Any other error, with the system's description, never logged (it may name the item).
    case other(String)

    /// The case alone, for the log: never a name or a path (`Log.line` holds none).
    public var logLabel: String {
        switch self {
        case .unsupported: return "unsupported"
        case .sourceMissing: return "sourceMissing"
        case .folderMissing: return "folderMissing"
        case .readOnly: return "readOnly"
        case .unmovable: return "unmovable"
        case .noSpace: return "noSpace"
        case .alreadyThere: return "alreadyThere"
        case .sameName: return "sameName"
        case .nameTaken: return "nameTaken"
        case .partial: return "partial"
        case .other: return "other"
        }
    }
}

/// How a filing call went.
public enum FilingResult: Sendable, Equatable {
    case done(FilingRecord)
    case failed(FilingFailure)
    /// A large copy, or a move to another disk, goes on off the main thread; its end is reported
    /// through `progress`.
    case started
}

/// Filing on its way off the main thread (`ActionHost.copyItems(_:to:progress:)`, `moveItems`).
public enum FilingProgress: Sendable, Equatable {
    /// `item` of `total` is being filed; `fraction` of the bytes are done (0...1), counted as
    /// each item before it finished.
    case filing(item: Int, total: Int, fraction: Double)
    case finished(FilingResult)
}

/// What filing needs to know about the folder and the items before it starts, asked once on
/// Return (`ActionHost.filingState(of:in:)`).
public struct FilingState: Sendable, Equatable {
    /// Items that are not there any more.
    public var missing: [URL]
    public var folderExists: Bool
    public var folderWritable: Bool
    /// The names already in the folder, for clashes and Keep Both names.
    public var namesInFolder: Set<String>
    /// The folder's volume tells 'A.txt' from 'a.txt' (most Mac disks do not): when false,
    /// names clash whatever their case, as the file system would refuse them.
    public var caseSensitive: Bool
    /// The sources that are folders (not packages, which Finder names as files): their Keep Both
    /// name keeps any dot ('My.Project 2'). Standardized paths.
    public var folders: Set<String>
    /// Sources whose own folder is not writable, so a move cannot take them out of it.
    public var unmovable: [URL]

    public init(missing: [URL] = [], folderExists: Bool = true, folderWritable: Bool = true, namesInFolder: Set<String> = [],
                caseSensitive: Bool = false, folders: Set<String> = [], unmovable: [URL] = []) {
        self.missing = missing
        self.folderExists = folderExists
        self.folderWritable = folderWritable
        self.namesInFolder = namesInFolder
        self.caseSensitive = caseSensitive
        self.folders = folders
        self.unmovable = unmovable
    }
}

/// The modifier keys held with Return (`ActionContext.modifiers`): Instant Send's ⌘Return moves
/// into a folder at once, ⌥Return copies, ⌘⌥Return makes an alias.
public struct ActionModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = ActionModifiers(rawValue: 1)
    public static let option = ActionModifiers(rawValue: 2)
    public static let shift = ActionModifiers(rawValue: 4)
    public static let control = ActionModifiers(rawValue: 8)
}

/// The filing work over FileManager, for the app's host and the tests' temporary-folder host.
/// `trash` puts an item in the Trash and says where it went: the real Trash in the app, a
/// folder of its own in tests.
public struct FilingCore: Sendable {
    public typealias Trash = @Sendable (URL) throws -> URL
    /// Whether two items are on the same volume (a move between volumes is a copy and a delete).
    public typealias SameVolume = @Sendable (URL, URL) -> Bool

    /// Copies larger than this run off the main thread (design: "A copy over 50 MB").
    public static let backgroundCopyBytes: Int64 = 50_000_000
    /// Copies of more items than this (counting what is inside folders) run off the main
    /// thread too, however few bytes: 30,000 small files of a checkout take seconds to copy.
    public static let backgroundCopyEntries = 200

    public var trash: Trash
    public var backgroundCopyBytes: Int64
    public var backgroundCopyEntries: Int
    public var sameVolume: SameVolume

    public init(backgroundCopyBytes: Int64 = FilingCore.backgroundCopyBytes,
                backgroundCopyEntries: Int = FilingCore.backgroundCopyEntries,
                sameVolume: @escaping SameVolume = FilingCore.onSameVolume, trash: @escaping Trash) {
        self.trash = trash
        self.backgroundCopyBytes = backgroundCopyBytes
        self.backgroundCopyEntries = backgroundCopyEntries
        self.sameVolume = sameVolume
    }

    /// The volumes' identifiers compared; unknown counts as another volume (the safe side: the
    /// work then goes off the main thread).
    public static let onSameVolume: SameVolume = { a, b in
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let x = volume(a), let y = volume(b) else { return false }
        return x.isEqual(y)
    }

    public func state(of sources: [URL], in folder: URL) -> FilingState {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: folder.path, isDirectory: &isDir) && isDir.boolValue
        // Listed once on Return (not per keystroke): Keep Both needs every name to find a free one.
        let names = exists ? Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []) : []
        let caseSensitive = (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
        var folders = Set<String>()
        for source in sources {
            let v = try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if v?.isDirectory == true, v?.isPackage != true { folders.insert(source.standardizedFileURL.path) }
        }
        let missing = sources.filter { !fm.fileExists(atPath: $0.path) }
        let unmovable = sources.filter { !missing.contains($0) && !fm.isWritableFile(atPath: $0.deletingLastPathComponent().path) }
        return FilingState(missing: missing, folderExists: exists, folderWritable: exists && fm.isWritableFile(atPath: folder.path),
                           namesInFolder: names, caseSensitive: caseSensitive, folders: folders, unmovable: unmovable)
    }

    /// Files every item, or none: an error puts back what was done before it. `progress` hears
    /// the index of each item as it starts.
    public func file(_ operation: FilingOperation, _ items: [FilingItem], into folder: URL,
                     progress: ((Int) -> Void)? = nil) -> FilingResult {
        var done: [FiledItem] = []
        for (index, item) in items.enumerated() {
            progress?(index)
            do {
                done.append(try fileOne(operation, item, into: folder))
            } catch {
                if undo(FilingRecord(operation: operation, folder: folder, items: done)) != nil {
                    Log.line("filing: an item could not be put back after a failure")
                    return .failed(.partial)
                }
                return .failed(FilingCore.failure(error, operation, item: item, folder: folder))
            }
        }
        return .done(FilingRecord(operation: operation, folder: folder, items: done))
    }

    private func fileOne(_ operation: FilingOperation, _ item: FilingItem, into folder: URL) throws -> FiledItem {
        let fm = FileManager.default
        let target = folder.appendingPathComponent(item.name)
        // Never write over anything unasked. `fileExists` follows the volume's own rules (a
        // case-insensitive disk finds 'A.TXT alias' for 'a.txt alias'), and the bookmark writer
        // below would replace a file silently.
        if !item.replacesExisting, fm.fileExists(atPath: target.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
        }
        var trashed: URL?
        if item.replacesExisting, fm.fileExists(atPath: target.path) { trashed = try trash(target) }
        do {
            switch operation {
            case .move: try fm.moveItem(at: item.source, to: target)
            case .copy: try fm.copyItem(at: item.source, to: target)
            case .alias:
                let data = try item.source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil,
                                                        relativeTo: nil)
                try URL.writeBookmarkData(data, to: target)
            }
        } catch {
            // The item it was to replace comes back out of the Trash.
            if let trashed { try? fm.moveItem(at: trashed, to: target) }
            throw error
        }
        return FiledItem(source: item.source, result: target, trashedExisting: trashed)
    }

    /// Puts a filing back, last item first: a moved item goes home, a copy or an alias goes to
    /// the Trash (never deleted outright), and a replaced item comes back out of the Trash.
    public func undo(_ record: FilingRecord) -> FilingFailure? {
        let fm = FileManager.default
        var failure: FilingFailure?
        for item in record.items.reversed() {
            do {
                switch record.operation {
                case .move: try fm.moveItem(at: item.result, to: item.source)
                case .copy, .alias: _ = try trash(item.result)
                }
                if let trashed = item.trashedExisting { try fm.moveItem(at: trashed, to: item.result) }
            } catch {
                // Named after the item going back and the place it goes to, for the message.
                let back = record.operation == .move ? FilingItem(source: item.result, name: item.source.lastPathComponent) : nil
                let place = record.operation == .move ? item.source.deletingLastPathComponent() : record.folder
                failure = failure ?? FilingCore.failure(error, record.operation, item: back, folder: place)
            }
        }
        return failure
    }

    /// The bytes a copy of these items writes (folders summed through their contents) and how
    /// many items it writes, counted only until either passes its limit: deciding whether a copy
    /// is large never walks a whole tree.
    public static func extent(of urls: [URL], bytesUpTo byteLimit: Int64 = .max,
                              entriesUpTo entryLimit: Int = .max) -> (bytes: Int64, entries: Int) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey]
        var total: Int64 = 0
        var entries = 0
        func size(_ url: URL) -> Int64 {
            let v = try? url.resourceValues(forKeys: Set(keys))
            return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        func past() -> Bool { total > byteLimit || entries > entryLimit }
        for url in urls {
            entries += 1
            total += size(url)
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
                while let child = walk?.nextObject() as? URL {
                    entries += 1
                    total += size(child)
                    if past() { return (total, entries) }
                }
            }
            if past() { return (total, entries) }
        }
        return (total, entries)
    }

    /// A copy: at once when small; above `backgroundCopyBytes` or `backgroundCopyEntries` off
    /// the main thread.
    @MainActor
    public func copy(_ items: [FilingItem], to folder: URL,
                     progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        let size = FilingCore.extent(of: items.map(\.source), bytesUpTo: backgroundCopyBytes, entriesUpTo: backgroundCopyEntries)
        guard size.bytes > backgroundCopyBytes || size.entries > backgroundCopyEntries else { return file(.copy, items, into: folder) }
        return inBackground(.copy, items, into: folder, progress: progress)
    }

    /// A move: at once on the same volume (a rename); to another volume, which copies every
    /// byte and then deletes, off the main thread.
    @MainActor
    public func move(_ items: [FilingItem], to folder: URL,
                     progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        guard items.contains(where: { !sameVolume($0.source, folder) }) else { return file(.move, items, into: folder) }
        return inBackground(.move, items, into: folder, progress: progress)
    }

    /// Files on a utility queue, reporting each item (with the share of bytes done) and the end
    /// to `progress` on the main actor; answers `.started` now.
    @MainActor
    private func inBackground(_ operation: FilingOperation, _ items: [FilingItem], into folder: URL,
                              progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        let core = self
        DispatchQueue.global(qos: .utility).async {
            let sizes = items.map { FilingCore.extent(of: [$0.source]).bytes }
            let total = max(sizes.reduce(0, +), 1)
            var before: [Int64] = []
            var sum: Int64 = 0
            for size in sizes { before.append(sum); sum += size }
            let result = core.file(operation, items, into: folder) { index in
                let report = FilingProgress.filing(item: index + 1, total: items.count, fraction: Double(before[index]) / Double(total))
                DispatchQueue.main.async { MainActor.assumeIsolated { progress(report) } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { progress(.finished(result)) } }
        }
        return .started
    }

    /// The failure an error stands for. `item` is the one being filed when it happened: a
    /// missing item is named from it, since FileManager's errors do not always carry the path.
    static func failure(_ error: any Error, _ operation: FilingOperation, item: FilingItem?, folder: URL) -> FilingFailure {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError: return .noSpace
            case NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError:
                // The folder is the usual cause; when it is writable, something about the item is
                // (a move out of a locked folder, an item that cannot be read), never the folder.
                if !FileManager.default.isWritableFile(atPath: folder.path) { return .readOnly }
                if operation == .move, let item, !FileManager.default.isWritableFile(atPath: item.source.deletingLastPathComponent().path) {
                    return .unmovable(item.source)
                }
            case NSFileWriteFileExistsError: return .nameTaken(item?.name ?? "")
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                if let item, !FileManager.default.fileExists(atPath: item.source.path) { return .sourceMissing(item.source) }
                if !FileManager.default.fileExists(atPath: folder.path) { return .folderMissing }
                if let url = (ns.userInfo[NSURLErrorKey] as? URL) ?? (ns.userInfo[NSFilePathErrorKey] as? String).map({ URL(fileURLWithPath: $0) }) {
                    return .sourceMissing(url)
                }
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return .noSpace }
        return .other(ns.localizedDescription)
    }
}

/// An indexed folder as Move to… lists it: its row, and its path as the index spells it (links
/// resolved), handed over as a string so a list of 50,000 does no URL arithmetic.
public struct IndexedFolder: Sendable {
    public var item: Item
    public var path: String
    public init(item: Item, path: String) {
        self.item = item
        self.path = path
    }
}

/// The index's side of filing, published by MonocleFiles (`registrar.provide(FolderIndex.self, …)`).
@MainActor
public protocol FolderIndex: AnyObject {
    /// Every indexed folder, from memory (no disk read): the destinations to choose from.
    func folderItems() -> [IndexedFolder]
    /// The indexed folder at `url` as its row, or nil: the folder a filing went to is learned
    /// as a pick of that row, however it was chosen (the list, Instant Send).
    func folderItem(at url: URL) -> Item?
    /// A filed item is findable at its new place on the next keystroke, without waiting for the
    /// file-system events (which then confirm it).
    func applyMove(from source: URL, to destination: URL)
}
