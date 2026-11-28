import Foundation
import FileIndexKit
import MonocleCore

/// Excluded folders (SPEC 22) onto FileIndexKit's rules.
///
/// The kit has no rule for "this absolute folder", but it has per-root glob patterns matched
/// against the path relative to the root, and a skipped folder is skipped with its subtree
/// (on the crawl, on rescans and for FSEvents, which drops events under a matching path
/// before touching the disk). So:
///
/// - a folder strictly inside an indexed folder becomes an anchored, fully escaped pattern
///   ("/Old Projects/2019") in that root's `RuleOverrides.addedGlobPatterns`, in every root
///   that contains it (a nested root has its own);
/// - an indexed folder that is excluded, or lies inside an excluded folder, is left out of the
///   kit's configuration altogether (exclusion beats inclusion);
/// - an excluded folder outside every indexed folder changes nothing and is reported as such.
///
/// Changing a root's overrides changes its rules fingerprint, which makes the kit reconcile
/// that root against the disk: what is now excluded is removed at once, other ids are kept.
/// The fingerprint is persisted with the snapshot, so a relaunch with the same exclusions
/// replays events instead of rescanning, and one with different exclusions rescans.
///
/// Nothing inside an excluded folder is read, not even to count it: what it hides is counted
/// in the index's own list at the moment it takes effect (see `FilesProvider`).
struct ExclusionPlan: Equatable {
    /// Indexes into the settings' folders that are excluded (not given to the kit).
    var excludedRoots: Set<Int> = []
    /// Per settings folder, the glob patterns that keep its excluded subfolders out.
    var patterns: [Int: [String]] = [:]
    /// Per settings exclusion, how it relates to the indexed folders.
    var exclusions: [Exclusion] = []
    /// The settings' folders ("~" expanded) and their resolved spellings, resolved once when the
    /// plan is made (on a change of the settings), so nothing here asks the disk again.
    var roots: [String] = []
    var rootsCanonical: [String] = []

    struct Exclusion: Equatable {
        /// As written in the settings.
        var path: String
        var expanded: String
        /// The resolved spelling, made when the plan was.
        var canonical: String
        /// It lies inside one of the indexed folders the kit still reads.
        var isInsideIndexedFolder: Bool
        /// It lies inside an indexed folder that is itself excluded (it hides nothing more).
        var isInsideExcludedRoot: Bool
        /// The indexed folders it keeps out by containing them or being them (expanded spellings).
        var containsRoots: [String]
        var isOutside: Bool { !isInsideIndexedFolder && !isInsideExcludedRoot && containsRoots.isEmpty }
        /// It takes something out of the index.
        var isInEffect: Bool { isInsideIndexedFolder || !containsRoots.isEmpty }
    }

    /// The path of a folder relative to another, when it is that folder or lies inside it.
    enum Relation: Equatable {
        case same
        case inside(String)
        case unrelated
    }

    init() {}

    /// - Parameters:
    ///   - roots: the settings' folders, "~" expanded.
    ///   - excluded: (as written, expanded) for each settings exclusion.
    ///   - canonical: how a path is resolved (symbolic links, "/var" and "/private/var", and the
    ///     case and Unicode form the disk uses for names).
    init(roots: [String], excluded: [(path: String, expanded: String)], canonical: (String) -> String = FolderExclusions.canonical) {
        self.roots = roots
        rootsCanonical = roots.map(canonical)
        let excludedCanon = excluded.map { canonical($0.expanded) }
        for (r, root) in roots.enumerated() {
            for (e, ex) in excluded.enumerated() {
                switch FolderExclusions.relation(of: root, rootsCanonical[r], to: ex.expanded, excludedCanon[e]) {
                case .same, .inside: excludedRoots.insert(r)
                case .unrelated: break
                }
            }
        }
        for (e, ex) in excluded.enumerated() {
            var inside = false, insideExcluded = false
            var contains: [String] = []
            for (r, root) in roots.enumerated() {
                switch FolderExclusions.relation(of: ex.expanded, excludedCanon[e], to: root, rootsCanonical[r]) {
                case .same:
                    contains.append(root)
                case .inside(let relative):
                    if excludedRoots.contains(r) { insideExcluded = true } else {
                        inside = true
                        for form in FolderExclusions.unicodeForms(relative) {
                            patterns[r, default: []].append("/" + FolderExclusions.escapeGlob(form))
                        }
                    }
                case .unrelated:
                    if case .inside = FolderExclusions.relation(of: root, rootsCanonical[r], to: ex.expanded, excludedCanon[e]) {
                        contains.append(root)
                    }
                }
            }
            exclusions.append(Exclusion(path: ex.path, expanded: ex.expanded, canonical: excludedCanon[e],
                                       isInsideIndexedFolder: inside, isInsideExcludedRoot: insideExcluded,
                                       containsRoots: contains))
        }
    }
}

enum FolderExclusions {
    /// Resolves symbolic links through the longest part of the path that exists, so a folder
    /// that is not there yet is still recognised under either spelling of its parent. The same
    /// resolution the kit applies to its roots; it also gives the case and Unicode form of each
    /// name as the disk has it. A path under /Volumes is left as written: a volume that is slow
    /// or not mounted must not hold up the main thread.
    static func canonical(_ path: String) -> String {
        var out = path
        if isOnOtherVolume(path) {
            // As written.
        } else if let resolved = Crawler.canonicalPath(path) {
            out = resolved
        } else {
            var components = path.split(separator: "/", omittingEmptySubsequences: true)
            var tail: [Substring] = []
            while !components.isEmpty {
                tail.append(components.removeLast())
                if let resolved = Crawler.canonicalPath("/" + components.joined(separator: "/")) {
                    out = (resolved == "/" ? "" : resolved) + "/" + tail.reversed().joined(separator: "/")
                    break
                }
            }
        }
        while out.count > 1, out.hasSuffix("/") { out.removeLast() }
        return out
    }

    static func isOnOtherVolume(_ path: String) -> Bool { path == "/Volumes" || path.hasPrefix("/Volumes/") }

    /// How `path` relates to `folder`, by resolved spelling first (the bytes the index and its
    /// patterns see), then by spelling as written (a symbolic link that is itself excluded).
    static func relation(of path: String, _ pathCanonical: String, to folder: String, _ folderCanonical: String) -> ExclusionPlan.Relation {
        let resolved = relation(of: pathCanonical, to: folderCanonical)
        if resolved != .unrelated { return resolved }
        return relation(of: path, to: folder)
    }

    /// A relative path in each Unicode form its bytes may take (as written, decomposed,
    /// precomposed), each once. The kit's globs compare bytes, and the part of an excluded path
    /// that does not exist yet cannot be resolved to the form the disk will use.
    static func unicodeForms(_ relative: String) -> [String] {
        var out: [String] = []
        for form in [relative, relative.decomposedStringWithCanonicalMapping, relative.precomposedStringWithCanonicalMapping] {
            // `==` on String ignores the normal form; the bytes do not.
            if !out.contains(where: { Array($0.utf8) == Array(form.utf8) }) { out.append(form) }
        }
        return out
    }

    static func relation(of path: String, to folder: String) -> ExclusionPlan.Relation {
        let p = trimmed(path), f = trimmed(folder)
        guard p.hasPrefix("/"), f.hasPrefix("/") else { return .unrelated }
        if p == f { return .same }
        let prefix = f == "/" ? "/" : f + "/"
        guard p.hasPrefix(prefix) else { return .unrelated }
        return .inside(String(p.dropFirst(prefix.count)))
    }

    static func trimmed(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// A relative path as a glob that matches exactly it: every character the kit's globs treat
    /// specially (`\`, `*`, `?`, `[`) is escaped.
    static func escapeGlob(_ relative: String) -> String {
        var out = ""
        for c in relative {
            if c == "\\" || c == "*" || c == "?" || c == "[" { out.append("\\") }
            out.append(c)
        }
        return out
    }

    /// The plan for a set of settings.
    static func plan(for settings: Settings, home: String, canonical: (String) -> String = FolderExclusions.canonical) -> ExclusionPlan {
        let roots = settings.indexedFolders.map { FilesRules.expand($0, home: home) }
        let excluded = zip(settings.exclusions.excludedFolders, settings.exclusions.expandedExcludedFolders(home: home)).map { ($0, $1) }
        return ExclusionPlan(roots: roots, excluded: excluded, canonical: canonical)
    }

    /// A folder as the settings write it: the home folder as "~".
    static func abbreviate(_ path: String, home: String) -> String {
        let p = trimmed(path)
        if p == home { return "~" }
        if !home.isEmpty, p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }
}
