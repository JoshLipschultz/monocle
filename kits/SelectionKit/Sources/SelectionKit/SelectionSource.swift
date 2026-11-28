import Foundation
import os

/// The two permissions selection reading can need.
public enum SelectionPermission: Sendable, Hashable {
    /// Automation (Apple Events) for Finder: "Monocle wants to control Finder".
    case finderAutomation
    /// Accessibility, for selected text in other apps.
    case accessibility
}

/// What is known about one permission.
public enum PermissionStatus: Sendable, Hashable {
    case granted
    /// The user said no (Automation: -1743). Only System Settings can change it.
    case denied
    /// Never asked yet (Automation: -1744 from a non-prompting probe or send).
    case notDetermined
    /// Accessibility only: `AXIsProcessTrusted()` is false, which cannot tell "never
    /// asked" from "switched off".
    case notGranted
    /// Could not be determined (for example the target app is not running).
    case unknown
}

/// Checks and requests the permissions. Real implementation: `SystemPermissions` in
/// SelectionKitSystem.
public protocol PermissionChecking: Sendable {
    /// Never shows a prompt.
    func status(of permission: SelectionPermission) async -> PermissionStatus
    /// May show the system prompt. Call only from a deliberate user action (Settings, or
    /// the panel's "Allow…" button), never from the hold path.
    func request(_ permission: SelectionPermission) async -> PermissionStatus
}

/// Why a reader failed (other than permission).
public enum SelectionReadError: Error, Sendable, Hashable {
    /// The system call's own timeout (Apple Event -1712, AX cannotComplete).
    case timedOut
    /// The target app is not running (-600, -609) or has no pid.
    case appNotRunning
    /// The reply had an unexpected shape.
    case unexpectedReply
    /// The user cancelled (-128).
    case userCancelled
    /// Any other Apple Event OSStatus.
    case appleEvent(Int)
    /// Any other AXError raw value.
    case accessibility(Int)
}

/// One read, as asked by the coordinator. Only ``SelectionCoordinator`` can create one
/// (the initialiser is internal), so a reader cannot be driven without a hold token
/// having been accepted first.
public struct SelectionRequest: Sendable {
    public let app: SourceApp
    /// The coordinator's deadline. Readers should bound their own system calls by
    /// `systemCallTimeout`, which may be longer: a late answer is discarded, not waited for.
    public let deadline: TimeInterval
    public let systemCallTimeout: TimeInterval
    public let maximumTextLength: Int
    public let maximumFileCount: Int
    private let abandonment: Abandonment

    /// True once the coordinator has stopped waiting (deadline passed, caller cancelled,
    /// or it already returned). A reader that queues work must check this when the work
    /// starts and return without touching the target app.
    public var isAbandoned: Bool { abandonment.isSet }

    init(app: SourceApp, deadline: TimeInterval, systemCallTimeout: TimeInterval, maximumTextLength: Int, maximumFileCount: Int) {
        self.app = app
        self.deadline = deadline
        self.systemCallTimeout = systemCallTimeout
        self.maximumTextLength = maximumTextLength
        self.maximumFileCount = maximumFileCount
        self.abandonment = Abandonment()
    }

    func abandon() { abandonment.set() }

    final class Abandonment: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        var isSet: Bool { flag.withLock { $0 } }
        func set() { flag.withLock { $0 = true } }
    }
}

/// What a reader found.
public enum SelectionReadResult: Sendable, Hashable {
    case files([URL])
    case text(String)
    case nothingSelected
    case permissionNeeded(PermissionStatus)
    case failed(SelectionReadError)
}

/// Reads the current selection of one app. Implementations may block a thread of their
/// own, but must not block the caller's executor, and must not keep what they read.
public protocol SelectionSource: Sendable {
    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult
}

/// Supplies the frontmost app. The host should capture it at the moment the hold is
/// recognised (before its panel can take focus) and pass it to the coordinator.
public protocol FrontmostAppProviding: Sendable {
    @MainActor func frontmostApp() -> SourceApp?
}
