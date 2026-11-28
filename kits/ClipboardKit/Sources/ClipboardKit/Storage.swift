import Foundation

/// File operations for the history, confined to one injected directory.
///
/// Layout:
///   <dir>/index.json            the index (mode 0600)
///   <dir>/index.corrupt.json    last unreadable index, kept for diagnosis (0600)
///   <dir>/blobs/<id>.<role>     payloads (0600)
/// The directory and `blobs/` are mode 0700. All writes go to a temporary file
/// in the destination directory, are fsynced, then renamed into place.
struct ClipboardStorage: Sendable {
    let directory: URL
    var blobDirectory: URL { directory.appendingPathComponent("blobs", isDirectory: true) }
    var indexURL: URL { directory.appendingPathComponent("index.json") }
    var corruptIndexURL: URL { directory.appendingPathComponent("index.corrupt.json") }

    static let tempPrefix = ".tmp-"

    struct StorageError: Error, CustomStringConvertible {
        var description: String
        static func posix(_ what: String, _ path: String) -> StorageError {
            StorageError(description: "\(what) failed for \(path): \(String(cString: strerror(errno)))")
        }
    }

    func prepare() throws {
        for dir in [directory, blobDirectory] {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // createDirectory leaves an existing directory's mode alone, and is subject to umask.
            guard chmod(dir.path, 0o700) == 0 else { throw StorageError.posix("chmod", dir.path) }
        }
    }

    func blobURL(id: String, role: BlobRole) -> URL {
        blobDirectory.appendingPathComponent("\(id).\(role.rawValue)")
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(Self.tempPrefix + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StorageError.posix("open", temp.path) }
        var ok = false
        defer { if !ok { unlink(temp.path) } }
        do {
            defer { close(fd) }
            // open()'s mode is masked by umask; set it exactly.
            guard fchmod(fd, 0o600) == 0 else { throw StorageError.posix("fchmod", temp.path) }
            try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buf.count {
                    let n = write(fd, buf.baseAddress! + offset, buf.count - offset)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw StorageError.posix("write", temp.path)
                    }
                    offset += n
                }
            }
            guard fsync(fd) == 0 else { throw StorageError.posix("fsync", temp.path) }
        }
        guard rename(temp.path, url.path) == 0 else { throw StorageError.posix("rename", url.path) }
        ok = true
    }

    func read(_ url: URL) -> Data? {
        try? Data(contentsOf: url)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func remove(_ url: URL) {
        unlink(url.path)
    }

    func removeBlobs(of item: ClipboardItem) {
        for role in BlobRole.allCases { remove(blobURL(id: item.id, role: role)) }
    }

    /// Moves an unreadable index aside (replacing any earlier one).
    func quarantineIndex() {
        if rename(indexURL.path, corruptIndexURL.path) != 0 {
            remove(indexURL)
        } else {
            chmod(corruptIndexURL.path, 0o600)
        }
    }

    /// Removes leftover temporary files and blobs that no item refers to.
    /// `keep` holds blob file names. Returns the number of files removed.
    @discardableResult
    func removeStrayFiles(keeping keep: Set<String>) -> Int {
        var removed = 0
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: blobDirectory.path)) ?? [] where !keep.contains(name) {
            if unlink(blobDirectory.appendingPathComponent(name).path) == 0 { removed += 1 }
        }
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(Self.tempPrefix) {
            if unlink(directory.appendingPathComponent(name).path) == 0 { removed += 1 }
        }
        return removed
    }

    /// Deletes everything the kit ever writes in the directory.
    func wipe() {
        removeStrayFiles(keeping: [])
        remove(indexURL)
        remove(corruptIndexURL)
    }
}
