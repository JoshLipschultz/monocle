import Foundation

public struct AppRecord: Sendable, Equatable {
    /// The bundle's path as listed (symlinks are not resolved, so the id is stable).
    public var path: String
    /// Localized display name without ".app".
    public var name: String
    public init(path: String, name: String) { self.path = path; self.name = name }
}

/// Finds application bundles. Only ever lists the folders it is given; the
/// defaults are the standard application folders, never a user document folder,
/// so no privacy prompt is raised.
public enum AppScanner {
    public static var standardFolders: [String] {
        ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
         NSHomeDirectory() + "/Applications"]
    }

    /// Apps outside the standard folders that people still expect to launch.
    public static let defaultAllowList = [
        "/System/Library/CoreServices/Finder.app",
        "/System/Library/CoreServices/Applications/Keychain Access.app",
        "/System/Library/CoreServices/Applications/Screen Sharing.app",
    ]

    /// Top-level bundles of each folder plus bundles one folder down (vendors
    /// that install "Name/Name.app"), plus the allow-list entries that exist.
    /// Left out: dot-prefixed or hidden bundles and background-only helpers.
    /// Sorted by name, then path.
    public static func scan(folders: [String], allowList: [String] = []) -> [AppRecord] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [AppRecord] = []

        func consider(_ path: String) {
            guard seen.insert(path).inserted, !isHiddenHelper(path) else { return }
            var name = fm.displayName(atPath: path)
            if name.lowercased().hasSuffix(".app") { name.removeLast(4) }
            guard !name.isEmpty else { return }
            out.append(AppRecord(path: path, name: name))
        }
        func list(_ dir: String, depth: Int) {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for item in items where !item.hasPrefix(".") {
                let path = dir + "/" + item
                if item.hasSuffix(".app") {
                    consider(path)
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    // Bundles of other kinds (.bundle, .localized folders with a dot) are not descended into.
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                       !item.contains(".") || item.hasSuffix(".localized") {
                        list(path, depth: depth - 1)
                    }
                }
            }
        }
        for dir in folders { list(dir, depth: 1) }
        for path in allowList where fm.fileExists(atPath: path) { consider(path) }
        out.sort {
            let c = $0.name.localizedCaseInsensitiveCompare($1.name)
            return c == .orderedSame ? $0.path < $1.path : c == .orderedAscending
        }
        return out
    }

    /// A bundle the user would not think of as an app: hidden in Finder, or
    /// declared background-only (no UI at all). Menu-bar apps (LSUIElement) stay.
    ///
    /// A symbolic link is judged by the bundle it points at, not by the link's
    /// own flags: /Applications/Safari.app is a link into the Safari cryptex and
    /// the LINK carries the Finder "hidden" flag while Safari itself does not.
    /// The listed path stays the item's id either way.
    static func isHiddenHelper(_ path: String) -> Bool {
        let listed = URL(fileURLWithPath: path)
        if listed.lastPathComponent.hasPrefix(".") { return true }
        let isLink = (try? listed.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
        let url = isLink ? listed.resolvingSymlinksInPath() : listed
        if url.lastPathComponent.hasPrefix(".") { return true }
        if (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true { return true }
        let plist = url.appendingPathComponent("Contents/Info.plist")
        if let info = NSDictionary(contentsOf: plist) {
            if let flag = info["LSBackgroundOnly"] as? Bool, flag { return true }
            if let flag = info["LSBackgroundOnly"] as? String, flag == "1" || flag.lowercased() == "yes" { return true }
        }
        return false
    }
}
