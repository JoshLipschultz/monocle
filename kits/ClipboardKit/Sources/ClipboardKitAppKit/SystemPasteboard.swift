import AppKit
import ClipboardKit

/// `ClipboardPasteboard` backed by an `NSPasteboard` (the general one by default).
///
/// Not exercised by the test suite: tests use a fake so the real clipboard is
/// never read or written. `NSPasteboard` is not formally Sendable; use this
/// from one queue (the poller's scheduler queue, main by default).
public final class SystemPasteboard: ClipboardPasteboard, @unchecked Sendable {
    private let pasteboard: NSPasteboard

    public init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { pasteboard.changeCount }

    public func types() -> [String] {
        pasteboard.types?.map(\.rawValue) ?? []
    }

    public func data(forType type: String) -> Data? {
        pasteboard.data(forType: NSPasteboard.PasteboardType(type))
    }

    public func string(forType type: String) -> String? {
        pasteboard.string(forType: NSPasteboard.PasteboardType(type))
    }

    /// Replaces the pasteboard contents with the given representations (as
    /// returned by `ClipboardHistory.pasteboardRepresentations(for:)`).
    /// Returns the new change count, or nil when there was nothing to write.
    @discardableResult
    public func write(_ representations: [PasteboardRepresentation]) -> Int? {
        guard !representations.isEmpty else { return nil }
        pasteboard.clearContents()
        pasteboard.declareTypes(representations.map { NSPasteboard.PasteboardType($0.type) }, owner: nil)
        for rep in representations {
            pasteboard.setData(rep.data, forType: NSPasteboard.PasteboardType(rep.type))
        }
        return pasteboard.changeCount
    }
}
