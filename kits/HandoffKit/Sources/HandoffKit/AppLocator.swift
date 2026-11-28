import Foundation

/// Answers "is this app installed?". Implementations may do disk I/O, so call
/// it off the keystroke path and keep the answer in a `HandoffAvailability`.
public protocol AppLocator: Sendable {
    func isInstalled(bundleIdentifier: String) -> Bool
}

/// A locator with a fixed answer set, for tests and for hosts that already
/// know what is installed.
public struct StaticAppLocator: AppLocator {
    public let installed: Set<String>

    public init(installed: Set<String>) {
        self.installed = installed
    }

    public func isInstalled(bundleIdentifier: String) -> Bool {
        installed.contains(bundleIdentifier)
    }
}

/// Finds apps by scanning directories for `.app` bundles and reading
/// `Contents/Info.plist`. Foundation only; launches nothing.
///
/// It looks at each search directory's direct children and one level of
/// plain subfolders (for example `/Applications/Utilities`). Apps installed
/// anywhere else are not found: a host with AppKit can supply its own
/// `AppLocator` backed by the workspace instead.
///
/// Cost: one directory listing per search directory and one small plist read
/// per bundle until a match. Milliseconds, not microseconds; never call it
/// per keystroke.
public struct DirectoryAppLocator: AppLocator {
    public let searchDirectories: [URL]

    public init(searchDirectories: [URL]) {
        self.searchDirectories = searchDirectories
    }

    /// `/Applications`, `/System/Applications` and `~/Applications`.
    public static var standardDirectories: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    public func isInstalled(bundleIdentifier: String) -> Bool {
        if bundleIdentifier.isEmpty { return false }
        let manager = FileManager.default
        for directory in searchDirectories {
            for entry in Self.children(of: directory, manager) {
                if entry.pathExtension == "app" {
                    if Self.bundleIdentifier(ofApp: entry) == bundleIdentifier { return true }
                } else {
                    for nested in Self.children(of: entry, manager) where nested.pathExtension == "app" {
                        if Self.bundleIdentifier(ofApp: nested) == bundleIdentifier { return true }
                    }
                }
            }
        }
        return false
    }

    private static func children(of directory: URL, _ manager: FileManager) -> [URL] {
        (try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    /// Reads CFBundleIdentifier from a bundle's Info.plist; nil when the
    /// plist is missing, unreadable, malformed or has no string identifier.
    static func bundleIdentifier(ofApp app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any],
              let identifier = dictionary["CFBundleIdentifier"] as? String,
              !identifier.isEmpty
        else { return nil }
        return identifier
    }
}

/// A snapshot of which hand-off apps are installed. Take it once (at launch,
/// or when the app list changes) and reuse it per keystroke.
public struct HandoffAvailability: Sendable, Equatable {
    public var claude: Bool
    public var gemini: Bool

    public init(claude: Bool, gemini: Bool) {
        self.claude = claude
        self.gemini = gemini
    }

    /// Asks the locator about both apps. May do disk I/O.
    public init(locator: some AppLocator) {
        self.claude = locator.isInstalled(bundleIdentifier: HandoffApp.claude.bundleIdentifier)
        self.gemini = locator.isInstalled(bundleIdentifier: HandoffApp.gemini.bundleIdentifier)
    }

    public static let all = HandoffAvailability(claude: true, gemini: true)
    public static let none = HandoffAvailability(claude: false, gemini: false)

    public func isAvailable(_ app: HandoffApp) -> Bool {
        switch app {
        case .claude: return claude
        case .gemini: return gemini
        }
    }
}
