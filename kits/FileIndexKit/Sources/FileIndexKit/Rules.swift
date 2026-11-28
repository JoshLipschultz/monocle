import Foundation

/// Exclusion rules, as plain data (Codable, so the app can persist and edit them).
public struct ExclusionRules: Codable, Sendable, Equatable {
    /// Skip entries whose name starts with "." or that carry the BSD `UF_HIDDEN` flag.
    public var skipHidden: Bool
    /// Treat packages as leaves: the package itself is indexed, its contents are not.
    public var packagesAsLeaves: Bool
    /// Directories with one of these extensions (no dot, compared ASCII case-insensitively) are packages.
    public var packageExtensions: Set<String>
    /// Also treat directories with the Finder bundle bit set as packages.
    public var honorBundleBit: Bool
    /// Directories with exactly one of these names (case-sensitive) are skipped with their subtree.
    public var skippedDirectoryNames: Set<String>
    /// Glob patterns (see `GlobPattern`). A pattern without "/" is matched against the name of
    /// every entry; a pattern with "/" is matched against the path relative to the root.
    public var globPatterns: [String]

    public init(
        skipHidden: Bool = true,
        packagesAsLeaves: Bool = true,
        packageExtensions: Set<String> = ExclusionRules.defaultPackageExtensions,
        honorBundleBit: Bool = true,
        skippedDirectoryNames: Set<String> = ExclusionRules.defaultSkippedDirectoryNames,
        globPatterns: [String] = []
    ) {
        self.skipHidden = skipHidden
        self.packagesAsLeaves = packagesAsLeaves
        self.packageExtensions = packageExtensions
        self.honorBundleBit = honorBundleBit
        self.skippedDirectoryNames = skippedDirectoryNames
        self.globPatterns = globPatterns
    }

    /// The default rule set.
    public static let standard = ExclusionRules()

    /// Indexes everything (nothing hidden, no packages, no skipped names).
    public static let none = ExclusionRules(
        skipHidden: false, packagesAsLeaves: false, packageExtensions: [], honorBundleBit: false,
        skippedDirectoryNames: [], globPatterns: [])

    public static let defaultPackageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "xpc", "appex", "prefpane", "qlgenerator",
        "mdimporter", "saver", "component", "action", "workflow", "wdgt",
        "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "aplibrary", "imovielibrary",
        "fcpbundle", "logicx", "band", "theater",
        "xcodeproj", "xcworkspace", "xcassets", "xcdatamodeld", "xcdatamodel", "playground",
        "xcarchive", "docc", "dsym", "lproj",
        "rtfd", "pages", "numbers", "key", "sparsebundle", "download", "scptd",
        "pkg", "mpkg", "vmwarevm", "pvm", "utm", "parallels",
    ]

    public static let defaultSkippedDirectoryNames: Set<String> = [
        "node_modules", ".git", ".svn", ".hg", "build", "target", "venv", ".venv",
        "DerivedData", "Pods", "Carthage", "__pycache__", "dist", "site-packages",
        ".build", ".swiftpm", ".gradle", ".idea", ".tox", ".mypy_cache", ".pytest_cache",
        ".next", ".nuxt", ".cache", "bower_components", ".terraform", ".cargo",
        "xcuserdata", ".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd",
        ".DocumentRevisions-V100", ".TemporaryItems",
    ]

    /// The rules for one root: `self` with `overrides` applied.
    public func applying(_ overrides: RuleOverrides?) -> ExclusionRules {
        guard let o = overrides else { return self }
        var r = self
        if let v = o.skipHidden { r.skipHidden = v }
        if let v = o.packagesAsLeaves { r.packagesAsLeaves = v }
        if let v = o.honorBundleBit { r.honorBundleBit = v }
        r.packageExtensions.formUnion(o.addedPackageExtensions)
        r.packageExtensions.subtract(o.removedPackageExtensions)
        r.skippedDirectoryNames.formUnion(o.addedSkippedDirectoryNames)
        r.skippedDirectoryNames.subtract(o.removedSkippedDirectoryNames)
        r.globPatterns.removeAll { o.removedGlobPatterns.contains($0) }
        for p in o.addedGlobPatterns where !r.globPatterns.contains(p) { r.globPatterns.append(p) }
        return r
    }

    /// Stable fingerprint of the rule set; a root is rescanned when its fingerprint changes.
    public var fingerprint: UInt64 {
        var text = "v1|\(skipHidden)|\(packagesAsLeaves)|\(honorBundleBit)|"
        text += packageExtensions.map { $0.lowercased() }.sorted().joined(separator: ",") + "|"
        text += skippedDirectoryNames.sorted().joined(separator: "\u{0}") + "|"
        text += globPatterns.sorted().joined(separator: "\u{0}")
        return text.withUTF8 { fnv1a($0) }
    }
}

/// Per-root adjustments layered over the global `ExclusionRules`.
public struct RuleOverrides: Codable, Sendable, Equatable {
    public var skipHidden: Bool?
    public var packagesAsLeaves: Bool?
    public var honorBundleBit: Bool?
    public var addedPackageExtensions: Set<String>
    public var removedPackageExtensions: Set<String>
    public var addedSkippedDirectoryNames: Set<String>
    /// Names to index in this root although the global rules skip them (e.g. `build`).
    public var removedSkippedDirectoryNames: Set<String>
    public var addedGlobPatterns: [String]
    public var removedGlobPatterns: [String]

    public init(
        skipHidden: Bool? = nil,
        packagesAsLeaves: Bool? = nil,
        honorBundleBit: Bool? = nil,
        addedPackageExtensions: Set<String> = [],
        removedPackageExtensions: Set<String> = [],
        addedSkippedDirectoryNames: Set<String> = [],
        removedSkippedDirectoryNames: Set<String> = [],
        addedGlobPatterns: [String] = [],
        removedGlobPatterns: [String] = []
    ) {
        self.skipHidden = skipHidden
        self.packagesAsLeaves = packagesAsLeaves
        self.honorBundleBit = honorBundleBit
        self.addedPackageExtensions = addedPackageExtensions
        self.removedPackageExtensions = removedPackageExtensions
        self.addedSkippedDirectoryNames = addedSkippedDirectoryNames
        self.removedSkippedDirectoryNames = removedSkippedDirectoryNames
        self.addedGlobPatterns = addedGlobPatterns
        self.removedGlobPatterns = removedGlobPatterns
    }
}

/// One indexed root folder.
public struct RootConfiguration: Codable, Sendable, Equatable {
    /// Absolute path of the folder. The kit never expands `~` and ships no default roots.
    public var path: String
    public var overrides: RuleOverrides?
    public init(path: String, overrides: RuleOverrides? = nil) {
        self.path = path
        self.overrides = overrides
    }
}

/// Everything that decides what is indexed.
public struct IndexConfiguration: Codable, Sendable, Equatable {
    public var roots: [RootConfiguration]
    public var rules: ExclusionRules
    public init(roots: [RootConfiguration], rules: ExclusionRules = .standard) {
        self.roots = roots
        self.rules = rules
    }
}

// MARK: - Compiled form used by the crawler and the event filter

enum Classification: UInt8 {
    case skip = 255
    case file = 0
    case folder = 1
    case package = 2
}

/// Byte-level, allocation-free evaluation of `ExclusionRules`.
///
/// Cost per entry: one byte test for hidden entries; for directories additionally a hash of the
/// name and of the extension (two set lookups); plus one glob match per configured pattern.
struct CompiledRules: Sendable {
    let skipHidden: Bool
    let packagesAsLeaves: Bool
    let honorBundleBit: Bool
    private let packageExtensionHashes: Set<UInt64>   // hashes of lowercased extensions
    private let skippedNameHashes: Set<UInt64>
    private let skippedNames: [[UInt8]]
    let nameGlobs: [GlobPattern]
    let pathGlobs: [GlobPattern]
    /// Canonical absolute paths of other roots nested inside this one: they belong to the inner root.
    let excludedAbsolutePaths: [[UInt8]]

    var hasPathGlobs: Bool { !pathGlobs.isEmpty }

    init(_ rules: ExclusionRules, excludedAbsolutePaths: [String] = []) {
        skipHidden = rules.skipHidden
        packagesAsLeaves = rules.packagesAsLeaves
        honorBundleBit = rules.honorBundleBit
        var ext = Set<UInt64>()
        for e in rules.packageExtensions {
            var lowered = e.lowercased()
            if lowered.hasPrefix(".") { lowered.removeFirst() }
            if lowered.isEmpty { continue }
            ext.insert(lowered.withUTF8 { fnv1a($0) })
        }
        packageExtensionHashes = ext
        skippedNames = rules.skippedDirectoryNames.map { Array($0.utf8) }
        skippedNameHashes = Set(skippedNames.map { $0.withUnsafeBufferPointer { fnv1a($0) } })
        let globs = rules.globPatterns.filter { !$0.isEmpty }.map(GlobPattern.init)
        nameGlobs = globs.filter { !$0.matchesPath }
        pathGlobs = globs.filter { $0.matchesPath }
        self.excludedAbsolutePaths = excludedAbsolutePaths.map { Array($0.utf8) }
    }

    @inline(__always)
    func isHidden(name: UnsafeBufferPointer<UInt8>, bsdFlags: UInt32) -> Bool {
        skipHidden && ((name.count > 0 && name[0] == UInt8(ascii: ".")) || (bsdFlags & UInt32(UF_HIDDEN)) != 0)
    }

    func isSkippedDirectoryName(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !skippedNames.isEmpty, skippedNameHashes.contains(fnv1a(name)) else { return false }
        for candidate in skippedNames where candidate.count == name.count {
            if candidate.withUnsafeBufferPointer({ memcmp($0.baseAddress, name.baseAddress, name.count) == 0 }) || name.count == 0 {
                return true
            }
        }
        return false
    }

    func hasPackageExtension(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !packageExtensionHashes.isEmpty else { return false }
        var dot = -1
        var i = name.count - 1
        while i > 0 { if name[i] == UInt8(ascii: ".") { dot = i; break }; i -= 1 }
        guard dot > 0, dot < name.count - 1 else { return false }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for k in (dot + 1)..<name.count { h = (h ^ UInt64(asciiLower(name[k]))) &* 0x0000_0100_0000_01b3 }
        return packageExtensionHashes.contains(h)
    }

    /// Decides what to do with one directory entry.
    /// - Parameters:
    ///   - directoryRelativePath: path of the containing directory relative to the root ("" for the root).
    ///   - scratch: reusable buffer, only touched when path globs exist.
    func classify(
        name: UnsafeBufferPointer<UInt8>,
        isDirectory: Bool,
        bsdFlags: UInt32,
        hasBundleBit: Bool,
        directoryRelativePath: UnsafeBufferPointer<UInt8>,
        scratch: inout [UInt8]
    ) -> Classification {
        if isHidden(name: name, bsdFlags: bsdFlags) { return .skip }
        if isDirectory, isSkippedDirectoryName(name) { return .skip }
        for g in nameGlobs where g.matches(name) { return .skip }
        if !pathGlobs.isEmpty {
            scratch.removeAll(keepingCapacity: true)
            if directoryRelativePath.count > 0 {
                scratch.append(contentsOf: directoryRelativePath)
                scratch.append(UInt8(ascii: "/"))
            }
            scratch.append(contentsOf: name)
            let hit = scratch.withUnsafeBufferPointer { path -> Bool in
                for g in pathGlobs where g.matches(path) { return true }
                return false
            }
            if hit { return .skip }
        }
        guard isDirectory else { return .file }
        if packagesAsLeaves, (honorBundleBit && hasBundleBit) || hasPackageExtension(name) { return .package }
        return .folder
    }

    func isExcludedAbsolutePath(_ path: UnsafeBufferPointer<UInt8>) -> Bool {
        for p in excludedAbsolutePaths where p.count == path.count {
            if p.withUnsafeBufferPointer({ memcmp($0.baseAddress, path.baseAddress, path.count) == 0 }) { return true }
        }
        return false
    }
}
