import Foundation

/// Stable identifier of an indexed entry.
///
/// An id stays attached to its entry for the entry's whole life: across renames, moves
/// inside a root (including into a folder created at the same moment), metadata changes and
/// relaunches (ids are stored in the snapshot). The exceptions are listed in the README
/// under "Known limits".
/// After an entry's removal has been delivered to the consumer its id may be reused for a
/// later entry; the `removed` change always precedes the reusing `added` change.
public struct EntryID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: UInt32
    @inlinable public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    @inlinable public static func < (a: EntryID, b: EntryID) -> Bool { a.rawValue < b.rawValue }
    public var description: String { "#\(rawValue)" }
}

/// What an entry is. Symbolic links are never followed and are reported as `.file`.
public enum EntryKind: UInt8, Sendable, Codable {
    /// Regular file, symbolic link or any other non-directory object.
    case file = 0
    /// Directory whose contents are indexed.
    case folder = 1
    /// Directory treated as a leaf (bundle bit or package extension); its interior is not indexed.
    case package = 2
}

/// Bits of an entry's flags column, persisted in the snapshot.
enum EntryFlags {
    /// A folder that holds a ".git" folder or file: the working tree of a repository (a
    /// worktree or submodule has a ".git" file). Found while listing the folder, never by
    /// reading inside ".git".
    static let repository: UInt8 = 1
}

/// A fully materialised entry. Building one allocates the name string; hot paths should use
/// the byte accessors on `IndexView` instead.
public struct EntryRecord: Sendable, Equatable {
    public var id: EntryID
    /// The containing directory's entry id; `nil` for a root folder entry.
    public var parent: EntryID?
    /// Name exactly as the file system returned it (for a root entry: the canonical root path).
    public var name: String
    public var kind: EntryKind
    public var modificationDate: Date
    /// Logical size in bytes of the data fork; 0 for folders, packages, symbolic links and
    /// other non-regular files.
    public var size: UInt64
}

/// Source of "now"; injected so tests are deterministic.
public protocol IndexClock: Sendable {
    func now() -> Date
}

/// The wall clock.
public struct SystemIndexClock: IndexClock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - Internal helpers

@usableFromInline let noEntry: UInt32 = .max

@inline(__always) func nanoseconds(_ ts: timespec) -> Int64 {
    Int64(ts.tv_sec) &* 1_000_000_000 &+ Int64(ts.tv_nsec)
}

@inline(__always) func date(fromNanoseconds ns: Int64) -> Date {
    Date(timeIntervalSince1970: Double(ns) / 1_000_000_000)
}

/// A tiny lock-protected box (os_unfair_lock would need allocation management; NSLock is fine
/// at the frequencies used here: status reads and cancellation flags).
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}

/// Cooperative cancellation flag shared between the caller and a running scan.
public final class CancellationFlag: @unchecked Sendable {
    private let state = Locked(false)
    public init() {}
    public func cancel() { state.withLock { $0 = true } }
    public var isCancelled: Bool { state.withLock { $0 } }
}

@inline(__always) func fnv1a(_ bytes: UnsafeBufferPointer<UInt8>, seed: UInt64 = 0xcbf2_9ce4_8422_2325) -> UInt64 {
    var h = seed
    for b in bytes { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
    return h
}
