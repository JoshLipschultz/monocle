import Foundation

// Every side effect goes through one of these. All requirements are
// `async throws` so real conformers can hop to the main actor.

/// Opening, revealing and app lifecycle (NSWorkspace / NSRunningApplication).
public protocol WorkspaceActing: Sendable {
    /// Open a file or folder with its default app, or launch/activate an app bundle.
    func open(_ url: URL) async throws
    /// Select the item in a Finder window.
    func reveal(_ url: URL) async throws
    /// Open `url` with a specific application.
    func open(_ url: URL, withApplicationAt applicationURL: URL) async throws
    /// Ask the app to quit (it may prompt for unsaved changes).
    func quit(_ app: AppTarget) async throws
    /// Hide the app's windows.
    func hide(_ app: AppTarget) async throws
    /// Force-terminate the app. Unsaved changes are lost.
    func terminate(_ app: AppTarget) async throws
    /// Show the Finder's Get Info window for the item. Not in the brief's
    /// list; added because Get Info / Show Info need somewhere to go.
    func showInfo(_ url: URL) async throws
}

public protocol PasteboardWriting: Sendable {
    /// Replace the pasteboard contents with a plain string.
    func setString(_ string: String) async throws
    /// Replace the pasteboard contents with file references (pasteable in Finder).
    func setFileURLs(_ urls: [URL]) async throws
}

public protocol FileOperating: Sendable {
    /// Move the item to the Trash.
    func trash(_ url: URL) async throws
}

public protocol QuickLookPreviewing: Sendable {
    func preview(_ url: URL) async throws
}

public protocol TerminalOpening: Sendable {
    /// Open a terminal window whose working directory is `directory`.
    func open(at directory: URL) async throws
}

public protocol Confirming: Sendable {
    /// Ask the user. `true` proceeds; `false` cancels with nothing executed.
    func confirm(_ request: ConfirmationRequest) async -> Bool
}

public protocol OpenWithProviding: Sendable {
    /// Applications able to open `url`, default handler flagged.
    func applications(toOpen url: URL) async throws -> [ApplicationCandidate]
}

/// Optional hook the host implements to start a Claude Code session in a
/// folder. The kit knows nothing about how (no URL scheme lives here).
public protocol ClaudeCodeHandingOff: Sendable {
    func startSession(in directory: URL) async throws
}

/// Usage weighting for ordering the Tab list. Called synchronously once per
/// listed action each time the list is built, so it must be a cheap lookup.
public protocol UsageScoring: Sendable {
    /// Higher means used more. NaN is treated as 0.
    func score(for action: ActionID, kind: ItemKind) -> Double
}

/// The injected executors. Optional members are capabilities: actions that
/// need a missing one are not listed and cannot be run.
public struct ActionEnvironment: Sendable {
    public var workspace: any WorkspaceActing
    public var pasteboard: any PasteboardWriting
    public var fileOps: any FileOperating
    public var confirm: any Confirming
    public var quickLook: (any QuickLookPreviewing)?
    public var terminal: (any TerminalOpening)?
    public var openWith: (any OpenWithProviding)?
    public var claudeCode: (any ClaudeCodeHandingOff)?
    /// Capabilities owned by other modules (`ActionCapabilities.custom(_:)`)
    /// that the host provides. The kit's own four bits are ignored here: they
    /// are present only when the matching service above is non-nil.
    public var additionalCapabilities: ActionCapabilities = []

    public init(
        workspace: any WorkspaceActing,
        pasteboard: any PasteboardWriting,
        fileOps: any FileOperating,
        confirm: any Confirming,
        quickLook: (any QuickLookPreviewing)? = nil,
        terminal: (any TerminalOpening)? = nil,
        openWith: (any OpenWithProviding)? = nil,
        claudeCode: (any ClaudeCodeHandingOff)? = nil,
        additionalCapabilities: ActionCapabilities = []
    ) {
        self.workspace = workspace
        self.pasteboard = pasteboard
        self.fileOps = fileOps
        self.confirm = confirm
        self.quickLook = quickLook
        self.terminal = terminal
        self.openWith = openWith
        self.claudeCode = claudeCode
        self.additionalCapabilities = additionalCapabilities
    }

    /// Which optional services are present. Pass to `ActionRegistry.actions`.
    public var capabilities: ActionCapabilities {
        var c = additionalCapabilities.subtracting(.builtIn)
        if quickLook != nil { c.insert(.quickLook) }
        if terminal != nil { c.insert(.terminal) }
        if openWith != nil { c.insert(.openWith) }
        if claudeCode != nil { c.insert(.claudeCode) }
        return c
    }
}
