import Foundation

/// Finds repositories in the project folders the user named (Settings > Projects), so projects
/// are there with file search switched off. A shallow look: the folder itself, the folders in
/// it and the folders in those, with a repository's own folders never entered. A few hundred
/// directory listings at most; run off the main thread.
enum ProjectScanner {
    /// Levels below a project folder that are looked at ("~/dev/monocle", "~/dev/work/api").
    static let depth = 2

    /// Folders that never hold a project of their own and can be large.
    static let skippedNames: Set<String> = ["node_modules", "build", "dist", "target", "Pods", "Carthage",
                                            "DerivedData", "vendor", "venv", "__pycache__"]

    /// The repositories found, as absolute paths in no particular order.
    static func scan(roots: [String], depth: Int = ProjectScanner.depth) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        for root in roots {
            visit(root, level: 0, depth: depth, found: &found, seen: &seen)
        }
        return found
    }

    private static func visit(_ folder: String, level: Int, depth: Int, found: inout [String], seen: inout Set<String>) {
        guard seen.insert(folder).inserted else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: (folder as NSString).appendingPathComponent(".git")) {
            // Spelled as the file index spells it (symbolic links resolved), so the two sources merge.
            found.append(canonical(folder))
            return
        }
        guard level < depth, let names = try? fm.contentsOfDirectory(atPath: folder) else { return }
        for name in names where !name.hasPrefix(".") && !skippedNames.contains(name) {
            let child = (folder as NSString).appendingPathComponent(name)
            // Not through a symbolic link (it could lead anywhere, or back up), not into a package.
            guard let attributes = try? fm.attributesOfItem(atPath: child),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  !isPackageName(name) else { continue }
            visit(child, level: level + 1, depth: depth, found: &found, seen: &seen)
        }
    }

    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isPackageName(_ name: String) -> Bool {
        ["app", "xcodeproj", "xcworkspace", "bundle", "framework", "photoslibrary"].contains((name as NSString).pathExtension.lowercased())
    }
}
