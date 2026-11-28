import Foundation

/// One history entry, shaped for a launcher row and for searching.
///
/// Values are small: large payloads (long text, RTF/HTML, image bytes) live in
/// blob files and are only read by `ClipboardHistory.pasteboardRepresentations`.
public struct ClipboardItem: Sendable, Equatable, Identifiable, Codable {
    /// Stable identifier. Survives re-copies (de-duplication), pinning and relaunches.
    public let id: String
    public internal(set) var kind: ClipboardKind
    /// One line: whitespace collapsed, truncated to `titleLength` characters.
    public internal(set) var title: String
    /// When the content was last copied.
    public internal(set) var date: Date
    /// When the content was first copied.
    public internal(set) var firstCopied: Date
    /// How many times this content has been copied.
    public internal(set) var copyCount: Int
    public internal(set) var isPinned: Bool
    /// The app the content was last copied from, if the host knew.
    public internal(set) var sourceApp: SourceApp?
    /// Size of the primary payload in bytes (UTF-8 text, image data, or path bytes).
    public internal(set) var byteCount: Int
    /// Text to match queries against: the plain text, or the file paths one
    /// per line, in both cases cut to `inlineTextBytes`; empty for images.
    /// It can also be empty for a text item whose first character alone is
    /// larger than `inlineTextBytes` (use `title`, which is never empty).
    public internal(set) var searchText: String
    /// True when `searchText` is only a prefix: of a longer text stored in a
    /// blob (text kinds), or of the full path list in `filePaths` (files).
    public internal(set) var isTextTruncated: Bool
    /// Absolute paths, for the files kind.
    public internal(set) var filePaths: [String]
    /// Image metadata, for the image kind.
    public internal(set) var image: ClipboardImageInfo?

    var blobs: [BlobRole]
    var contentHash: UInt64

    /// False for an image whose bytes were not stored (metadata only): there
    /// is nothing to put back on the pasteboard.
    public var isRestorable: Bool {
        kind != .image || blobs.contains(.image)
    }

    /// Structural validity of a record. Anything failing is dropped on load,
    /// and `ClipboardHistory.add` refuses to create a record that fails, so
    /// the writer and the loader cannot disagree about what is storable.
    var isValid: Bool {
        guard ClipboardItem.isSafeID(id), copyCount >= 1, byteCount >= 0, !title.isEmpty,
              date.timeIntervalSinceReferenceDate.isFinite,
              firstCopied.timeIntervalSinceReferenceDate.isFinite else { return false }
        switch kind {
        case .text, .richText:
            // The inline text may only be empty when the full text is in a blob.
            return (isTextTruncated || !searchText.isEmpty) && filePaths.isEmpty && image == nil
                && (isTextTruncated == blobs.contains(.text))
        case .files:
            return !filePaths.isEmpty && filePaths.allSatisfy(ClipboardItem.isUsablePath) && image == nil
        case .image:
            return image != nil && filePaths.isEmpty
        }
    }

    /// Absolute, NUL-free, and not a file-reference URL path ("/.file/id=..."),
    /// which is not a path a person can read or that stays meaningful.
    static func isUsablePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasPrefix("/.file/") && !path.utf8.contains(0)
    }

    /// Ids become file names, so only UUID-like characters are accepted.
    static func isSafeID(_ id: String) -> Bool {
        let utf8 = id.utf8
        guard (1...64).contains(utf8.count) else { return false }
        return utf8.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D
        }
    }
}

/// Payloads stored beside the index, one file per (item, role).
enum BlobRole: String, Codable, Sendable, CaseIterable {
    case text = "txt"
    case rtf
    case html
    case image = "img"
}

/// On-disk index layout.
struct IndexFile: Codable {
    static let currentSchemaVersion = 1
    var schemaVersion: Int
    var items: [ClipboardItem]
}

/// Decodes just enough to learn the schema version.
struct IndexHeader: Decodable {
    var schemaVersion: Int
}

/// Decodes the item array one element at a time so a single bad record does
/// not lose the rest.
struct LossyIndex: Decodable {
    var items: [ClipboardItem] = []
    var dropped = 0

    private enum Keys: String, CodingKey { case items }
    private struct Skip: Decodable {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        var list = try c.nestedUnkeyedContainer(forKey: .items)
        while !list.isAtEnd {
            if let item = try? list.decode(ClipboardItem.self) {
                items.append(item)
            } else {
                _ = try? list.decode(Skip.self)
                dropped += 1
            }
        }
    }
}

/// What happened when the history was opened.
public struct ClipboardLoadReport: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// No index existed; the history starts empty.
        case fresh
        /// The index was read normally.
        case loaded
        /// The index was corrupt or partly invalid. Valid records were kept
        /// and the index rewritten; an index that could not be parsed at all
        /// was deleted together with the payloads only it could reach (no
        /// copy is kept), and the history starts empty.
        case recovered
        /// An index exists but could not be read (permissions, an I/O error,
        /// or something that is not a regular file is in its place). Nothing
        /// on disk was touched; the history is empty and read-only until the
        /// next launch finds it readable, or until `clearAll()` is called.
        case indexUnreadable
        /// The index was written by a newer version of the kit. Nothing on
        /// disk was touched; the history is empty and read-only until
        /// `clearAll()` is called.
        case unsupportedSchema(version: Int)
        /// The storage directory could not be prepared; the history is empty
        /// and captures are refused.
        case storageUnavailable
    }
    public var status: Status
    /// Items loaded.
    public var itemCount: Int
    /// Records dropped as invalid, duplicated or missing a required blob.
    public var droppedItems: Int
    /// Unreferenced blob and temporary files removed.
    public var removedStrayFiles: Int
}
