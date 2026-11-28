import Foundation

/// File operations for the history, confined to one injected directory.
///
/// Layout:
///   <dir>/index.json            the index (mode 0600)
///   <dir>/index.corrupt.json    never written; a leftover from an earlier
///                               version of the kit is deleted on open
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

    /// True when something (a file, a directory, a dangling link) is at `url`.
    func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    /// Deletes a file. Returns nil on success (a file that is already absent
    /// counts as success), otherwise a description of the failure.
    /// An empty directory in the file's place is removed too (`rmdir`, which
    /// cannot delete anything that has contents).
    @discardableResult
    func remove(_ url: URL) -> String? {
        if unlink(url.path) == 0 { return nil }
        let code = errno
        if code == ENOENT { return nil }
        if code == EPERM || code == EISDIR, rmdir(url.path) == 0 { return nil }
        return "unlink failed for \(url.path): \(String(cString: strerror(code)))"
    }

    /// Removes `url` only when it is an empty directory (a stray one in the
    /// index's place holds nothing and is safe to clear away).
    func removeEmptyDirectory(_ url: URL) -> Bool {
        rmdir(url.path) == 0
    }

    func removeBlobs(of item: ClipboardItem) {
        for role in BlobRole.allCases { remove(blobURL(id: item.id, role: role)) }
    }

    /// Overwrites a file's contents in place, without creating or renaming
    /// anything. Only for the case where the directory refuses a delete but
    /// the file itself is still writable. Returns false when that fails too.
    func overwriteInPlace(_ url: URL, with data: Data) -> Bool {
        let fd = open(url.path, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let ok = data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
            var offset = 0
            while offset < buf.count {
                let n = write(fd, buf.baseAddress! + offset, buf.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        return ok && fsync(fd) == 0
    }

    /// Removes leftover temporary files and blobs that no item refers to.
    /// `keep` holds blob file names. Returns the number of files removed and
    /// the first failure, if any file could not be removed.
    @discardableResult
    func removeStrayFiles(keeping keep: Set<String>) -> (removed: Int, failure: String?) {
        var removed = 0
        var failure: String?
        let fm = FileManager.default
        func drop(_ url: URL) {
            if unlink(url.path) == 0 {
                removed += 1
            } else {
                let code = errno
                if code != ENOENT, failure == nil {
                    failure = "unlink failed for \(url.path): \(String(cString: strerror(code)))"
                }
            }
        }
        for name in (try? fm.contentsOfDirectory(atPath: blobDirectory.path)) ?? [] where !keep.contains(name) {
            drop(blobDirectory.appendingPathComponent(name))
        }
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(Self.tempPrefix) {
            drop(directory.appendingPathComponent(name))
        }
        return (removed, failure)
    }
}
