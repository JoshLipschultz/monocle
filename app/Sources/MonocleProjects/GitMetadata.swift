import Foundation

/// Where a repository's HEAD points.
enum GitHead: Equatable, Sendable {
    /// On a branch ("feature/x" for "ref: refs/heads/feature/x").
    case branch(String)
    /// A detached HEAD: the commit's full hash.
    case detached(String)

    /// What the row shows: the branch, or the first seven characters of the hash.
    var display: String {
        switch self {
        case .branch(let name): return name
        case .detached(let hash): return String(hash.prefix(7))
        }
    }

    var branchName: String? { if case .branch(let name) = self { return name } else { return nil } }
}

/// The few things read from a repository, each by reading one small file and never by running
/// git: the git folder (following a worktree's or submodule's `.git` file), the HEAD, the
/// "origin" remote. Every read is bounded in size.
enum GitMetadata {
    /// Small files only: HEAD is one line, a `.git` file one line, a config a few hundred bytes.
    static let maxSmallFile = 4096
    static let maxConfig = 64 * 1024

    static func read(_ path: String, limit: Int) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The repository's git folder: `<repo>/.git` when that is a folder, or the folder a `.git`
    /// file names ("gitdir: ../.git/worktrees/x", relative to the repository). nil when neither.
    static func gitDirectory(ofRepository repo: String) -> String? {
        let dotGit = (repo as NSString).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return dotGit }
        guard let text = read(dotGit, limit: maxSmallFile), let line = text.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("gitdir:") else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let absolute = target.hasPrefix("/") ? target : (repo as NSString).appendingPathComponent(target)
        return (absolute as NSString).standardizingPath
    }

    /// The folder that holds the config and refs shared by worktrees (`commondir`), or the git
    /// folder itself.
    static func commonDirectory(ofGitDirectory gitDir: String) -> String {
        guard let text = read((gitDir as NSString).appendingPathComponent("commondir"), limit: maxSmallFile) else { return gitDir }
        let target = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return gitDir }
        let absolute = target.hasPrefix("/") ? target : (gitDir as NSString).appendingPathComponent(target)
        return (absolute as NSString).standardizingPath
    }

    /// HEAD's contents: "ref: refs/heads/<branch>", or a 40- (or 64-) character hash.
    static func parseHead(_ contents: String) -> GitHead? {
        let line = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref:") {
            let ref = line.dropFirst("ref:".count).trimmingCharacters(in: .whitespaces)
            let prefix = "refs/heads/"
            guard ref.hasPrefix(prefix), ref.count > prefix.count else { return nil }
            return .branch(String(ref.dropFirst(prefix.count)))
        }
        guard line.count == 40 || line.count == 64, line.allSatisfy(\.isHexDigit) else { return nil }
        return .detached(line)
    }

    /// The `url` of `[remote "origin"]` in a git config, or nil.
    static func originURL(inConfig config: String) -> String? {
        var inOrigin = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.replacingOccurrences(of: " ", with: "")
                inOrigin = header == "[remote\"origin\"]"
                continue
            }
            guard inOrigin, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard key.lowercased() == "url" else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// The web page of a remote: "git@github.com:o/r.git", "ssh://git@github.com/o/r.git" and
    /// "https://github.com/o/r.git" are all "https://github.com/o/r". A user or password in the
    /// remote is left out; a local path or an unknown scheme has no page.
    static func browserURL(forRemote remote: String) -> URL? {
        var host: String
        var path: String
        if let schemeEnd = remote.range(of: "://") {
            let scheme = remote[..<schemeEnd.lowerBound].lowercased()
            guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(scheme) else { return nil }
            let rest = remote[schemeEnd.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            host = String(rest[..<slash])
            path = String(rest[rest.index(after: slash)...])
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            // ssh's port is not the web server's; an https port is kept.
            if scheme != "https" && scheme != "http", let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
            let web = scheme == "http" ? "http" : "https"
            return make(web, host, path)
        }
        // scp-like: [user@]host:path, with no slash before the colon.
        guard let colon = remote.firstIndex(of: ":"), !remote[..<colon].contains("/") else { return nil }
        host = String(remote[..<colon])
        path = String(remote[remote.index(after: colon)...])
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        return make("https", host, path)
    }

    private static func make(_ scheme: String, _ host: String, _ path: String) -> URL? {
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        if p.hasSuffix(".git") { p.removeLast(4) }
        while p.hasPrefix("/") { p.removeFirst() }
        guard !host.isEmpty, !p.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        if let colon = host.lastIndex(of: ":"), let port = Int(host[host.index(after: colon)...]) {
            c.host = String(host[..<colon])
            c.port = port
        } else {
            c.host = host
        }
        c.path = "/" + p
        return c.url
    }

    /// The repository's origin as a web page, or nil (no origin, or one with no web page).
    static func remoteBrowserURL(ofRepository repo: String) -> URL? {
        guard let gitDir = gitDirectory(ofRepository: repo) else { return nil }
        let config = (commonDirectory(ofGitDirectory: gitDir) as NSString).appendingPathComponent("config")
        guard let text = read(config, limit: maxConfig), let origin = originURL(inConfig: text) else { return nil }
        return browserURL(forRemote: origin)
    }

    /// The project files at the top of the folder Xcode opens it by, best first: a workspace, a
    /// project, a Swift package. Listed once, when the Tab list is asked for.
    static func xcodeDocument(inRepository repo: String) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: repo) else { return nil }
        let base = URL(fileURLWithPath: repo, isDirectory: true)
        for ext in ["xcworkspace", "xcodeproj"] {
            if let name = names.filter({ ($0 as NSString).pathExtension == ext }).sorted().first {
                return base.appendingPathComponent(name, isDirectory: true)
            }
        }
        return names.contains("Package.swift") ? base.appendingPathComponent("Package.swift") : nil
    }
}
