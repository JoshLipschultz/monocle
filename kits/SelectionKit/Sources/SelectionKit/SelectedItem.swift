import Foundation

/// The app that was frontmost when the hold was recognised.
public struct SourceApp: Sendable, Hashable {
    public var bundleID: String?
    public var name: String
    /// Needed by the Accessibility reader. nil when unknown.
    public var pid: Int32?

    public init(bundleID: String?, name: String, pid: Int32? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
    }

    /// Case-insensitive bundle-id comparison.
    public func hasBundleID(_ other: String?) -> Bool {
        guard let mine = bundleID, let other else { return false }
        return mine.caseInsensitiveCompare(other) == .orderedSame
    }
}

/// What was selected.
public enum SelectedItem: Sendable, Hashable {
    case files([URL])
    case text(String)
    case none

    /// `.files([])` and blank text become `.none`; non-file URLs and duplicates are dropped.
    public var normalized: SelectedItem {
        switch self {
        case .none:
            return .none
        case .text(let s):
            return s.allSatisfy(Self.isBlank) ? .none : .text(s)
        case .files(let urls):
            var seen = Set<String>()
            var kept: [URL] = []
            for url in urls where url.isFileURL {
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted { kept.append(url) }
            }
            return kept.isEmpty ? .none : .files(kept)
        }
    }

    public var isNone: Bool { self == .none }

    /// "Report.pdf", "Safari", "3 items", the first words of the text, or "" for `.none`.
    /// Text is cut to `maximumLength` characters plus "…"; a long file name is cut in the
    /// middle, keeping its extension, to at most `maximumLength` characters.
    public func displayTitle(maximumLength: Int = 40) -> String {
        switch normalized {
        case .none:
            return ""
        case .files(let urls) where urls.count == 1:
            return Self.middleTruncated(Self.fileName(urls[0]), maximumLength: maximumLength)
        case .files(let urls):
            return "\(urls.count) items"
        case .text(let s):
            return Self.firstWords(of: s, maximumLength: maximumLength)
        }
    }

    /// An SF Symbol name for the header when no real icon is available.
    public var symbolName: String {
        switch normalized {
        case .none:
            return "questionmark.square.dashed"
        case .text:
            return "text.quote"
        case .files(let urls) where urls.count == 1:
            return Self.symbol(for: urls[0])
        case .files(let urls):
            return urls.allSatisfy(\.hasDirectoryPath) ? "folder" : "doc.on.doc"
        }
    }

    // MARK: - Helpers

    /// The blankness test used by `normalized` and by the coordinator's truncation.
    static func isBlank(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    static func fileName(_ url: URL) -> String {
        var name = url.lastPathComponent
        if name.isEmpty || name == "/" {
            return url.path.isEmpty ? "/" : url.path
        }
        if url.pathExtension.lowercased() == "app", name.count > 4 {
            name.removeLast(4)
        }
        return name
    }

    static func symbol(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "app" { return "app" }
        if url.hasDirectoryPath { return "folder" }
        switch ext {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "tif", "webp", "bmp": return "photo"
        case "mov", "mp4", "m4v", "avi", "mkv": return "film"
        case "mp3", "m4a", "aac", "wav", "aiff", "flac": return "music.note"
        case "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg": return "doc.zipper"
        case "txt", "md", "rtf": return "doc.text"
        default: return "doc"
        }
    }

    /// "Quarterly-rep…final.pdf": at most `maximumLength` (>= 1) characters, the "…" in the
    /// middle, the extension kept whole when it leaves room for at least two characters
    /// of the stem.
    static func middleTruncated(_ name: String, maximumLength: Int) -> String {
        let limit = max(1, maximumLength)
        guard name.count > limit else { return name }
        if limit == 1 { return "…" }
        let budget = limit - 1  // characters left besides the ellipsis
        var suffix = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let ext = String(name[dot...])
            if ext.count + 2 <= budget { suffix = ext }
        }
        let stem = suffix.isEmpty ? name : String(name.dropLast(suffix.count))
        let room = budget - suffix.count
        let head = (room + 1) / 2
        let tail = room - head
        return String(stem.prefix(head)) + "…" + String(stem.suffix(tail)) + suffix
    }

    /// Collapses whitespace and cuts at a word boundary when one is reasonably close.
    static func firstWords(of text: String, maximumLength: Int) -> String {
        let limit = max(1, maximumLength)
        let collapsed = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        let cut = collapsed.prefix(limit)
        if collapsed[cut.endIndex] == " " { return String(cut) + "…" }
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= limit / 2 {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }
}
