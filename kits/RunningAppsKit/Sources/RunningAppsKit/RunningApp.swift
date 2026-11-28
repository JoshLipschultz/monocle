import Foundation

/// One running application, as a plain value. Mirrors the read-only parts of
/// `NSRunningApplication` without importing AppKit.
public struct RunningApp: Sendable, Hashable {
    /// How the app presents itself. Mirrors `NSApplication.ActivationPolicy`.
    public enum ActivationPolicy: Sendable, Hashable {
        /// Ordinary app: Dock icon, may own the menu bar.
        case regular
        /// No Dock icon, but may show windows or a menu-bar item (LSUIElement).
        case accessory
        /// Background-only process; cannot be activated.
        case prohibited
    }

    /// Process identifier. Values `<= 0` are treated as malformed and ignored by the model.
    public var pid: Int32
    /// Bundle identifier, if the process has one. Compared ASCII case-insensitively.
    public var bundleID: String?
    /// Display name. The model replaces a blank name with a fallback (bundle file name,
    /// bundle id, then "pid N").
    public var name: String
    /// Location of the app bundle, if any.
    public var bundleURL: URL?
    public var activationPolicy: ActivationPolicy
    /// True for the app that currently receives key events.
    public var isActive: Bool
    public var isHidden: Bool
    /// When the app was launched. Together with `pid` this identifies a process even if the
    /// pid is later reused. May be nil for processes not launched through LaunchServices.
    public var launchDate: Date?

    public init(
        pid: Int32,
        bundleID: String? = nil,
        name: String,
        bundleURL: URL? = nil,
        activationPolicy: ActivationPolicy = .regular,
        isActive: Bool = false,
        isHidden: Bool = false,
        launchDate: Date? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.bundleURL = bundleURL
        self.activationPolicy = activationPolicy
        self.isActive = isActive
        self.isHidden = isHidden
        self.launchDate = launchDate
    }

    /// Whether `other` describes the same process (not merely the same pid).
    ///
    /// Same pid and, when both launch dates are known, the same launch date. When a launch
    /// date is missing on either side the bundle ids must not disagree.
    public func isSameProcess(as other: RunningApp) -> Bool {
        guard pid == other.pid else { return false }
        if let a = launchDate, let b = other.launchDate { return a == b }
        if let a = bundleID, let b = other.bundleID { return FoldedID(a) == FoldedID(b) }
        return true
    }
}

/// A change reported by a `RunningAppsSource`. Every case carries the app's value as the
/// source saw it when the event fired, so the model never has to call back into the source.
public enum RunningAppEvent: Sendable, Hashable {
    case launched(RunningApp)
    case terminated(RunningApp)
    case activated(RunningApp)
    case deactivated(RunningApp)
    case hidden(RunningApp)
    case unhidden(RunningApp)
}

/// A live subscription to a source's events.
public protocol RunningAppsObservation: Sendable {
    /// Stops delivery. Safe to call more than once.
    func cancel()
}

/// Where the list of running apps comes from. Read-only by contract: implementations must
/// never activate, hide or terminate anything.
public protocol RunningAppsSource: Sendable {
    /// The apps running right now, in any order.
    func runningApps() -> [RunningApp]
    /// Starts delivering events to `handler`, which may be called on any thread.
    func observe(_ handler: @escaping @Sendable (RunningAppEvent) -> Void) -> any RunningAppsObservation
}

/// What happened to one request made through `AppControl`.
public enum AppControlResult: Sendable, Hashable {
    /// The request was delivered. For `terminate` this does not mean the app has quit: it
    /// may still ask the user to save documents.
    case sent
    /// The process no longer exists (or the pid now belongs to a different process).
    case notRunning
    /// The system or the app refused the request.
    case refused
}

/// The side-effecting half: everything that changes another app's state goes through here,
/// so tests can substitute a recording fake. Implementations receive the full app value and
/// should re-verify it (`isSameProcess`) before acting.
public protocol AppControl: Sendable {
    func activate(_ app: RunningApp) -> AppControlResult
    func hide(_ app: RunningApp) -> AppControlResult
    func unhide(_ app: RunningApp) -> AppControlResult
    /// Polite quit (the app may refuse or prompt).
    func terminate(_ app: RunningApp) -> AppControlResult
    /// Force quit: unsaved changes are lost.
    func forceTerminate(_ app: RunningApp) -> AppControlResult
}

/// A bundle identifier compared and hashed ASCII case-insensitively, without allocating.
struct FoldedID: Hashable, Sendable {
    let raw: String
    init(_ raw: String) { self.raw = raw }

    @inline(__always) private static func fold(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? b | 0x20 : b
    }

    static func == (l: FoldedID, r: FoldedID) -> Bool {
        let a = l.raw.utf8, b = r.raw.utf8
        guard a.count == b.count else { return false }
        var i = a.startIndex, j = b.startIndex
        while i != a.endIndex {
            if fold(a[i]) != fold(b[j]) { return false }
            i = a.index(after: i); j = b.index(after: j)
        }
        return true
    }

    func hash(into hasher: inout Hasher) {
        // FNV-1a over the folded bytes, then one combine: cheaper than a combine per byte.
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in raw.utf8 { h = (h ^ UInt64(Self.fold(b))) &* 0x0000_0100_0000_01b3 }
        hasher.combine(h)
    }
}
