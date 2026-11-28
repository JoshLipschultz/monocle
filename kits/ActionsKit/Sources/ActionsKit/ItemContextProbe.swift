import Foundation

extension ItemContext {
    /// Build a context by looking at the disk. Call once per Tab press, never
    /// per keystroke.
    ///
    /// Every call reads the disk afresh (`lstat`/`stat`, never the resource
    /// values cached on the `URL`), so a host may keep `URL` values in its
    /// index and probe the same one again after the item changed or went.
    ///
    /// Cost: one `lstat` and one deletability check for a file; a directory
    /// adds one uncached `resourceValues` read for the package flag; a symbolic
    /// link adds one `stat`; an app whose `bundleIdentifier` was not passed in
    /// adds one read and parse of its `Info.plist`. Measured here in a debug
    /// build at about 12 µs for a file, 35 µs for an app bundle with the
    /// identifier passed in and 55 µs when it is read from `Info.plist`
    /// (`testProbeCostMeasurement`, `testProbeAppBundleCostMeasurement`).
    ///
    /// Rules:
    /// - **Only file URLs are looked up.** Any other URL gives `exists == false`
    ///   and `isWritable == false` (kind `.file` unless `kind` is passed).
    /// - **Kind inference** when `kind` is nil: a `.app` package is `.app`, any
    ///   other package is `.file` with `isPackage == true` (as the Finder shows
    ///   it), a plain directory is `.folder`, everything else (including a
    ///   missing item) is `.file`.
    /// - **Symbolic links** are classified by what they point at (a link to a
    ///   folder is a `.folder`), while `url` stays the link itself, so Trash
    ///   and Copy act on the link. A link whose target is missing gives
    ///   `exists == false`.
    /// - **`isWritable`** is about the item itself (the link, not its target):
    ///   `FileManager.isDeletableFile`, and not locked (user- or
    ///   system-immutable flag).
    /// - **Bundle identifier:** an explicitly passed one wins. Otherwise, for
    ///   an item whose kind is `.app`, it is read from the bundle's
    ///   `Info.plist` (nil if there is none or it is malformed).
    /// - A missing item gets `exists == false` and `isWritable == false`.
    ///
    /// Running state and the process id are not something the file system
    /// knows: pass them in.
    public static func probe(
        url: URL,
        kind: ItemKind? = nil,
        isRunning: Bool = false,
        bundleIdentifier: String? = nil,
        processIdentifier: Int32? = nil
    ) -> ItemContext {
        func absent() -> ItemContext {
            ItemContext(
                kind: kind ?? .file, url: url, isRunning: isRunning, isPackage: false,
                exists: false, isWritable: false,
                bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier
            )
        }
        guard url.isFileURL else { return absent() }
        let path = url.path
        var own = stat()
        guard !path.isEmpty, lstat(path, &own) == 0 else { return absent() }
        let isLink = (own.st_mode & S_IFMT) == S_IFLNK
        var target = own
        if isLink {
            // Follow the link; a dangling (or looping) one counts as missing.
            guard stat(path, &target) == 0 else { return absent() }
        }
        let isDirectory = (target.st_mode & S_IFMT) == S_IFDIR

        // The bundle to inspect: the link's destination, or the item itself.
        var resolved = url
        var isPackage = false
        if isDirectory {
            // A URL built here from the path carries no cached resource values.
            resolved = isLink
                ? URL(fileURLWithPath: path).resolvingSymlinksInPath()
                : URL(fileURLWithPath: path, isDirectory: true)
            resolved.removeAllCachedResourceValues()
            isPackage = (try? resolved.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
        }

        let inferred: ItemKind
        if isPackage && (url.pathExtension.lowercased() == "app" || resolved.pathExtension.lowercased() == "app") {
            inferred = .app
        } else if isDirectory && !isPackage {
            inferred = .folder
        } else {
            inferred = .file
        }
        let finalKind = kind ?? inferred

        let locked = (own.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE)) != 0
        let isWritable = !locked && FileManager.default.isDeletableFile(atPath: path)

        var identifier = bundleIdentifier
        if identifier == nil, finalKind == .app, isDirectory {
            identifier = readBundleIdentifier(ofBundleAt: resolved)
        }
        return ItemContext(
            kind: finalKind,
            url: url,
            isRunning: isRunning,
            isPackage: isPackage,
            exists: true,
            isWritable: isWritable,
            bundleIdentifier: identifier,
            processIdentifier: processIdentifier
        )
    }

    /// `CFBundleIdentifier` from a bundle's `Contents/Info.plist` (or a
    /// top-level `Info.plist`), read from disk on every call: no `Bundle`
    /// object is made, so nothing is cached. Returns nil for a non-file URL, a
    /// missing or malformed plist, or an empty or non-string identifier.
    /// Cost: one file read and one property-list parse; safe on any thread.
    public static func readBundleIdentifier(ofBundleAt bundleURL: URL) -> String? {
        guard bundleURL.isFileURL else { return nil }
        let path = bundleURL.path
        for relative in ["/Contents/Info.plist", "/Info.plist"] {
            guard let data = FileManager.default.contents(atPath: path + relative) else { continue }
            guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let dictionary = plist as? [String: Any],
                  let identifier = dictionary["CFBundleIdentifier"] as? String,
                  !identifier.isEmpty
            else { return nil }
            return identifier
        }
        return nil
    }
}
