import Foundation

/// An immutable picture of the running apps, built when an event arrives (not when it is
/// read), so the per-keystroke path only copies a few array references.
public struct RunningAppsSnapshot: Sendable {
    /// A filtered list in most-recently-used order: index 0 is the app used last (normally
    /// the active one), index 1 the one before it. `titles[i]` is `apps[i].name`, kept as a
    /// separate contiguous array so a matcher can scan names without touching the apps.
    public struct View: Sendable {
        public let apps: [RunningApp]
        public let titles: [String]
    }

    /// Increases by one each time the model's contents actually change.
    public let generation: UInt64
    /// Regular (Dock-visible) apps only. The default view.
    public let regular: View
    /// Regular apps plus the accessory apps a user would recognise (menu-bar apps and the
    /// like). Left out: background-only processes, and accessory processes that are not a
    /// standalone ".app" (XPC services, bundle-less processes, helpers nested inside another
    /// bundle or framework), that live under /System (other than /System/Applications) or
    /// /usr (loginwindow, Dock, SystemUIServer, Control Center), or that are on
    /// `Configuration.unlistedAccessoryBundleIDs`. Those stay in `all`.
    public let withAccessory: View
    /// Every tracked process in MRU order, including background-only and unlisted ones.
    /// The launcher itself is never in here.
    public let all: [RunningApp]
    /// The default target of actions: the app the user was last in. It is the front app
    /// when that is a regular app, or a listed accessory app that was actually activated;
    /// otherwise the most recently used regular app. Never a background-only process, a
    /// system agent or a helper; nil when no regular app is running.
    public var mostRecent: RunningApp? { mostRecentIndex.map { all[$0] } }

    /// Index into `all`; kept as an index so copying the snapshot stays a few retains.
    private let mostRecentIndex: Int?
    private let indexByBundleID: [FoldedID: Int]
    private let bundlePaths: Set<String>

    public static let empty = RunningAppsSnapshot(generation: 0, order: [], defaultTarget: nil, unlisted: [])

    init(generation: UInt64, order: [RunningApp], defaultTarget: Int?, unlisted: Set<FoldedID>) {
        self.generation = generation
        self.all = order
        self.mostRecentIndex = defaultTarget
        var regular: [RunningApp] = [], accessory: [RunningApp] = []
        // Per bundle id: the best instance so far and its rank (0 regular, 1 listed
        // accessory, 2 unlisted accessory, 3 background-only). MRU order breaks ties.
        var index: [FoldedID: Int] = [:]
        var rank: [FoldedID: UInt8] = [:]
        var paths: Set<String> = []
        for (i, app) in order.enumerated() {
            let r: UInt8
            switch app.activationPolicy {
            case .regular: regular.append(app); accessory.append(app); r = 0
            case .accessory:
                if ModelState.isListable(app, unlisted: unlisted) { accessory.append(app); r = 1 } else { r = 2 }
            case .prohibited: r = 3
            }
            if let id = app.bundleID, !id.isEmpty {
                let key = FoldedID(id)
                if let best = rank[key] {
                    if r < best { rank[key] = r; index[key] = i }
                } else {
                    rank[key] = r; index[key] = i
                }
            }
            if let url = app.bundleURL, url.isFileURL { paths.insert(Self.normalise(path: url.path)) }
        }
        self.regular = View(apps: regular, titles: regular.map(\.name))
        self.withAccessory = View(apps: accessory, titles: accessory.map(\.name))
        self.indexByBundleID = index
        self.bundlePaths = paths
    }

    /// The default view, or the wider one when accessory apps are wanted.
    public func view(includeAccessory: Bool = false) -> View {
        includeAccessory ? withAccessory : regular
    }

    /// Running indicator by bundle id. ASCII case-insensitive, any activation policy.
    /// Cost: one hash of the id plus one dictionary probe; no allocation.
    public func isRunning(bundleID: String) -> Bool {
        indexByBundleID[FoldedID(bundleID)] != nil
    }

    /// Running indicator by bundle path (for example "/Applications/Foo.app"; one trailing
    /// slash is tolerated). Exact, case-sensitive comparison; no allocation unless a slash
    /// has to be trimmed. Prefer `isRunning(bundleID:)`: a running system app may report a
    /// different path from the one found by scanning /Applications.
    public func isRunning(bundlePath: String) -> Bool {
        if bundlePath.utf8.last == UInt8(ascii: "/"), bundlePath.utf8.count > 1 {
            return bundlePaths.contains(Self.normalise(path: bundlePath))
        }
        return bundlePaths.contains(bundlePath)
    }

    /// The running instance with this bundle id that a "Quit" on an installed-app result
    /// should hit, if any: a regular app before an accessory one before a background-only
    /// process, and the most recently used within the same kind.
    public func app(bundleID: String) -> RunningApp? {
        indexByBundleID[FoldedID(bundleID)].map { all[$0] }
    }

    /// The tracked app with this pid, if any. Linear in the number of running apps.
    public func app(pid: Int32) -> RunningApp? {
        all.first { $0.pid == pid }
    }

    private static func normalise(path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
