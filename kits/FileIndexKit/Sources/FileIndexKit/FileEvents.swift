import CoreServices
import Foundation

/// Flags of one file-system event. Raw values are the `kFSEventStreamEventFlag...` bits, so
/// a real FSEvents flag word converts with `FileEventFlags(rawValue:)`.
public struct FileEventFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let mustScanSubDirs = FileEventFlags(rawValue: 0x0000_0001)
    public static let userDropped = FileEventFlags(rawValue: 0x0000_0002)
    public static let kernelDropped = FileEventFlags(rawValue: 0x0000_0004)
    public static let eventIDsWrapped = FileEventFlags(rawValue: 0x0000_0008)
    public static let historyDone = FileEventFlags(rawValue: 0x0000_0010)
    public static let rootChanged = FileEventFlags(rawValue: 0x0000_0020)
    public static let mount = FileEventFlags(rawValue: 0x0000_0040)
    public static let unmount = FileEventFlags(rawValue: 0x0000_0080)
    public static let itemCreated = FileEventFlags(rawValue: 0x0000_0100)
    public static let itemRemoved = FileEventFlags(rawValue: 0x0000_0200)
    public static let itemInodeMetaMod = FileEventFlags(rawValue: 0x0000_0400)
    public static let itemRenamed = FileEventFlags(rawValue: 0x0000_0800)
    public static let itemModified = FileEventFlags(rawValue: 0x0000_1000)
    public static let itemFinderInfoMod = FileEventFlags(rawValue: 0x0000_2000)
    public static let itemChangeOwner = FileEventFlags(rawValue: 0x0000_4000)
    public static let itemXattrMod = FileEventFlags(rawValue: 0x0000_8000)
    public static let itemIsFile = FileEventFlags(rawValue: 0x0001_0000)
    public static let itemIsDir = FileEventFlags(rawValue: 0x0002_0000)
    public static let itemIsSymlink = FileEventFlags(rawValue: 0x0004_0000)
    public static let itemCloned = FileEventFlags(rawValue: 0x0040_0000)

    /// Flags that mean "content or attributes of an existing item changed" and nothing else.
    static let modifyOnly: FileEventFlags = [.itemInodeMetaMod, .itemModified, .itemChangeOwner]
    /// Flags that change which names exist, or an item's kind.
    static let structural: FileEventFlags = [
        .itemCreated, .itemRemoved, .itemRenamed, .itemFinderInfoMod, .itemXattrMod, .itemCloned,
    ]
}

/// One file-level event.
public struct FileEvent: Sendable, Equatable {
    /// Absolute canonical path the event is about.
    public var path: String
    public var flags: FileEventFlags
    /// Monotonic event id (FSEvents event id).
    public var id: UInt64
    /// Inode number of the item when the source knows it, else 0. Both halves of a rename
    /// carry the same value, which is how renames are paired.
    public var fileID: UInt64

    public init(path: String, flags: FileEventFlags, id: UInt64, fileID: UInt64 = 0) {
        self.path = path
        self.flags = flags
        self.id = id
        self.fileID = fileID
    }
}

/// A running event stream.
public protocol FileEventStream: AnyObject, Sendable {
    /// Asks the source to deliver pending events soon (asynchronously, on the stream's queue).
    func flush()
    /// Stops the stream. No handler call starts after this returns, provided it is called on
    /// the stream's delivery queue or the caller afterwards drains that queue.
    func stop()
}

/// Source of file-system events; `FSEventsSource` in production, a fake in tests.
public protocol FileEventSource: Sendable {
    /// The most recent event id the system has issued.
    func currentEventID() -> UInt64
    /// Identity of the event history of the volume containing `path`. It changes when the
    /// history is discarded, in which case stored event ids are meaningless. Nil when the
    /// volume keeps no history.
    func historyUUID(forPath path: String) -> String?
    /// Starts watching `path` recursively.
    /// - Parameters:
    ///   - sinceEventID: replay everything after this id first; nil means "from now".
    ///   - latency: seconds the source may hold events back to coalesce them.
    ///   - queue: serial queue on which `handler` is called.
    /// - Returns: nil when the stream could not be created.
    func makeStream(
        path: String,
        sinceEventID: UInt64?,
        latency: TimeInterval,
        queue: DispatchQueue,
        handler: @escaping @Sendable ([FileEvent]) -> Void
    ) -> FileEventStream?
}

/// The real FSEvents-backed source: file-level events (`kFSEventStreamCreateFlagFileEvents`),
/// root watching, and extended data so that every event carries its inode.
public struct FSEventsSource: FileEventSource {
    public init() {}

    public func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    public func historyUUID(forPath path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        guard let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    public func makeStream(
        path: String,
        sinceEventID: UInt64?,
        latency: TimeInterval,
        queue: DispatchQueue,
        handler: @escaping @Sendable ([FileEvent]) -> Void
    ) -> FileEventStream? {
        FSEventsStream(path: path, sinceEventID: sinceEventID, latency: latency, queue: queue, handler: handler)
    }
}

private final class FSEventsHandlerBox: Sendable {
    let handler: @Sendable ([FileEvent]) -> Void
    init(_ handler: @escaping @Sendable ([FileEvent]) -> Void) { self.handler = handler }
}

private func fsEventsCallback(
    _ stream: ConstFSEventStreamRef,
    _ info: UnsafeMutableRawPointer?,
    _ count: Int,
    _ paths: UnsafeMutableRawPointer,
    _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let box = Unmanaged<FSEventsHandlerBox>.fromOpaque(info).takeUnretainedValue()
    // With UseCFTypes | UseExtendedData, `paths` is a CFArray of CFDictionary.
    let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
    var events: [FileEvent] = []
    events.reserveCapacity(count)
    for i in 0..<count {
        guard i < array.count, let entry = array[i] as? NSDictionary,
              let path = entry[kFSEventStreamEventExtendedDataPathKey as String] as? String else { continue }
        let fileID = (entry[kFSEventStreamEventExtendedFileIDKey as String] as? NSNumber)?.uint64Value ?? 0
        events.append(FileEvent(path: path, flags: FileEventFlags(rawValue: flags[i]), id: ids[i], fileID: fileID))
    }
    if !events.isEmpty { box.handler(events) }
}

private final class FSEventsStream: FileEventStream, @unchecked Sendable {
    private let state = Locked<FSEventStreamRef?>(nil)
    private let box: Unmanaged<FSEventsHandlerBox>
    private let queue: DispatchQueue

    init?(
        path: String, sinceEventID: UInt64?, latency: TimeInterval, queue: DispatchQueue,
        handler: @escaping @Sendable ([FileEvent]) -> Void
    ) {
        box = Unmanaged.passRetained(FSEventsHandlerBox(handler))
        self.queue = queue
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagUseExtendedData)
        // Deliberately not NoDefer: with it the first half of a rename is delivered alone and
        // the pair could not be matched within one batch.
        guard let stream = FSEventStreamCreate(
            nil, fsEventsCallback, &context, [path] as CFArray,
            sinceEventID ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else {
            box.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            box.release()
            return nil
        }
        state.withLock { $0 = stream }
    }

    func flush() {
        state.withLock { stream in
            if let stream { _ = FSEventStreamFlushAsync(stream) }
        }
    }

    func stop() {
        let stream = state.withLock { s -> FSEventStreamRef? in
            let current = s
            s = nil
            return current
        }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // After invalidation no new callback is scheduled, but one may be running or already
        // queued; releasing the handler behind them on the same serial queue makes stop()
        // safe from any thread.
        let box = self.box
        queue.async { box.release() }
    }

    deinit { stop() }
}
