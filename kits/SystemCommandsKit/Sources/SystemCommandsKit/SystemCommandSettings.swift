import Foundation

/// Which commands the user has switched off. Everything is on by default.
public struct SystemCommandSettings: Sendable, Equatable {
    /// Ids of disabled commands. Ids not in the current catalogue are kept untouched, so
    /// a setting survives a command being removed and later restored.
    public var disabledIDs: Set<SystemCommandID>

    public init(disabledIDs: Set<SystemCommandID> = []) {
        self.disabledIDs = disabledIDs
    }

    /// Nothing switched off. Spelled out so that passing it to the runner is a visible
    /// choice rather than a forgotten argument.
    public static let allEnabled = SystemCommandSettings()

    /// O(1) set lookup.
    public func isEnabled(_ id: SystemCommandID) -> Bool { !disabledIDs.contains(id) }

    public mutating func setEnabled(_ enabled: Bool, for id: SystemCommandID) {
        if enabled { disabledIDs.remove(id) } else { disabledIDs.insert(id) }
    }
}

/// Why a settings file could not be used as-is. Nothing here is fatal. Every case except
/// ``ignoredEntries(count:)`` comes with default settings (everything enabled).
public enum SystemCommandSettingsIssue: Sendable, Equatable {
    /// The file could not be opened or read for a reason other than "it does not exist":
    /// permissions on the file or its directory, it is a directory, a symlink loop, ...
    /// The user's real settings may still be on disk, so do not overwrite without asking.
    case unreadable(String)
    /// The file (after following symlinks) is larger than any real settings file could be
    /// and was not parsed.
    case tooLarge(bytes: Int)
    /// Not JSON, or JSON of the wrong shape for its declared version.
    case malformed(String)
    /// Written by a newer version of the kit, whatever the rest of the file looks like.
    /// Saving will overwrite it.
    case unsupportedVersion(Int)
    /// The file was usable, but `count` elements of `disabled` were not strings and were
    /// dropped. The returned settings hold the valid ids, so one bad element does not
    /// switch every disabled command back on.
    case ignoredEntries(count: Int)
}

/// Reads and writes ``SystemCommandSettings`` as JSON in a directory supplied by the
/// caller. Never touches `UserDefaults`.
///
/// File format (`system-commands.json`):
/// ```json
/// { "disabled" : [ "system.restart-dock" ], "version" : 1 }
/// ```
///
/// The file may be a symlink (for example into a dotfiles folder): `load()` reads the
/// target and `save(_:)` rewrites the target, leaving the link in place.
public struct SystemCommandSettingsStore: Sendable {
    public static let currentVersion = 1
    public static let defaultFileName = "system-commands.json"
    static let maximumFileSize = 1 << 20

    public let fileURL: URL

    /// - Parameter directory: where the file lives; created on first save if missing.
    public init(directory: URL, fileName: String = SystemCommandSettingsStore.defaultFileName) {
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
    }

    private struct Header: Decodable {
        var version: Int
    }

    private struct Body: Decodable {
        var disabled: [Element]?
    }

    /// One element of `disabled`: a string, or anything else (remembered only as "bad").
    private enum Element: Decodable {
        case id(String)
        case invalid

        init(from decoder: any Decoder) throws {
            if let string = try? decoder.singleValueContainer().decode(String.self) {
                self = .id(string)
            } else {
                self = .invalid
            }
        }
    }

    private struct File: Encodable {
        var version: Int
        var disabled: [String]
    }

    /// Loads the settings. Blocking file I/O (one open, one read of at most 1 MB); call
    /// it at launch or from the settings window, not per keystroke.
    ///
    /// - A file that does not exist (ENOENT from the actual open) is the normal first run:
    ///   defaults, no issue.
    /// - Anything else that stops the read is reported: see ``SystemCommandSettingsIssue``.
    /// - The version is read before the body, so a newer file is reported as
    ///   `.unsupportedVersion` even if its shape changed.
    public func load() -> (settings: SystemCommandSettings, issue: SystemCommandSettingsIssue?) {
        let defaults = SystemCommandSettings()
        let data: Data
        switch Self.read(fileURL) {
        case .missing: return (defaults, nil)
        case .failure(let issue): return (defaults, issue)
        case .data(let contents): data = contents
        }
        let decoder = JSONDecoder()
        let header: Header
        do {
            header = try decoder.decode(Header.self, from: data)
        } catch {
            return (defaults, .malformed(String(describing: error)))
        }
        guard header.version >= 1 else {
            return (defaults, .malformed("version \(header.version) is not valid"))
        }
        guard header.version <= Self.currentVersion else {
            return (defaults, .unsupportedVersion(header.version))
        }
        let body: Body
        do {
            body = try decoder.decode(Body.self, from: data)
        } catch {
            return (defaults, .malformed(String(describing: error)))
        }
        var ids = Set<SystemCommandID>()
        var invalid = 0
        for element in body.disabled ?? [] {
            switch element {
            case .id(let raw): ids.insert(SystemCommandID(rawValue: raw))
            case .invalid: invalid += 1
            }
        }
        return (SystemCommandSettings(disabledIDs: ids), invalid > 0 ? .ignoredEntries(count: invalid) : nil)
    }

    private enum ReadResult {
        case missing
        case failure(SystemCommandSettingsIssue)
        case data(Data)
    }

    /// Opens first and asks questions of the open descriptor, so "missing" means the open
    /// itself said ENOENT, and the type and size are those of the file actually read (the
    /// target, when the path is a symlink). O_NONBLOCK keeps a FIFO from hanging the open.
    private static func read(_ url: URL) -> ReadResult {
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { return .missing }
            return .failure(.unreadable(String(cString: strerror(code))))
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            return .failure(.unreadable(String(cString: strerror(errno))))
        }
        let type = info.st_mode & S_IFMT
        if type == S_IFDIR {
            return .failure(.unreadable("\(url.lastPathComponent) is a directory"))
        }
        guard type == S_IFREG else {
            return .failure(.unreadable("\(url.lastPathComponent) is not a regular file"))
        }
        let size = Int(info.st_size)
        guard size <= maximumFileSize else { return .failure(.tooLarge(bytes: size)) }
        // Read one byte past the limit so a file that grew after fstat is still caught.
        var data = Data(count: maximumFileSize + 1)
        var total = 0
        while total < data.count {
            let count = data.withUnsafeMutableBytes { buffer -> Int in
                Foundation.read(descriptor, buffer.baseAddress! + total, buffer.count - total)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.unreadable(String(cString: strerror(errno))))
            }
            if count == 0 { break }
            total += count
        }
        guard total <= maximumFileSize else { return .failure(.tooLarge(bytes: total)) }
        data.removeSubrange(total...)
        return .data(data)
    }

    /// Writes the settings atomically (temporary file, then rename), creating the
    /// directory if needed. Output is deterministic: sorted keys and sorted ids.
    ///
    /// If the settings path is a symlink, the file it points to is rewritten and the link
    /// is kept. A link that loops, or whose target's folder does not exist, is replaced by
    /// a regular file instead. Blocking file I/O; not for the keystroke path.
    public func save(_ settings: SystemCommandSettings) throws {
        let file = File(
            version: Self.currentVersion,
            disabled: settings.disabledIDs.map(\.rawValue).sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(file)
        data.append(0x0A)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: writeTarget(), options: .atomic)
    }

    /// `fileURL`, or the end of its symlink chain when that is somewhere writable.
    private func writeTarget() -> URL {
        let manager = FileManager.default
        var url = fileURL
        for _ in 0..<16 {
            guard let destination = try? manager.destinationOfSymbolicLink(atPath: url.path) else {
                if url == fileURL { return fileURL }
                var isDirectory: ObjCBool = false
                let parent = url.deletingLastPathComponent().path
                let parentExists = manager.fileExists(atPath: parent, isDirectory: &isDirectory)
                return parentExists && isDirectory.boolValue ? url : fileURL
            }
            url = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent())
                .standardizedFileURL
        }
        return fileURL
    }
}
