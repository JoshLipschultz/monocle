import Foundation

/// Stable identifier of a catalogue command. Persisted in settings, so never renamed.
public struct SystemCommandID: RawRepresentable, Hashable, Sendable, Codable,
    ExpressibleByStringLiteral, CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let lock: SystemCommandID = "system.lock"
    public static let sleep: SystemCommandID = "system.sleep"
    public static let restart: SystemCommandID = "system.restart"
    public static let shutDown: SystemCommandID = "system.shut-down"
    public static let logOut: SystemCommandID = "system.log-out"
    public static let screenSaver: SystemCommandID = "system.screen-saver"
    public static let sleepDisplays: SystemCommandID = "system.sleep-displays"
    public static let emptyTrash: SystemCommandID = "system.empty-trash"
    public static let toggleAppearance: SystemCommandID = "system.toggle-appearance"
    public static let ejectAll: SystemCommandID = "system.eject-all"
    public static let mute: SystemCommandID = "system.mute"
    public static let unmute: SystemCommandID = "system.unmute"
    public static let showDesktop: SystemCommandID = "system.show-desktop"
    public static let toggleHiddenFiles: SystemCommandID = "system.toggle-hidden-files"
    public static let restartFinder: SystemCommandID = "system.restart-finder"
    public static let restartDock: SystemCommandID = "system.restart-dock"
}

/// The wording of the "are you sure?" step for a command that needs one.
public struct SystemCommandConfirmation: Sendable, Equatable {
    /// Short question, e.g. "Restart this Mac?".
    public var title: String
    /// One sentence saying what will be lost or changed.
    public var message: String
    /// Label of the confirming button, e.g. "Restart".
    public var confirmButtonTitle: String

    public init(title: String, message: String, confirmButtonTitle: String) {
        self.title = title
        self.message = message
        self.confirmButtonTitle = confirmButtonTitle
    }

    /// Generic wording used when a command must confirm but was built without its own.
    public static func standard(forCommandTitled title: String) -> SystemCommandConfirmation {
        SystemCommandConfirmation(
            title: "\(title)?",
            message: "This may lose unsaved work or data and cannot be undone.",
            confirmButtonTitle: title)
    }
}

/// One entry of the catalogue: pure data plus the action it maps to.
public struct SystemCommand: Sendable, Equatable, Identifiable {
    public let id: SystemCommandID
    /// Row title, e.g. "Shut Down".
    public let title: String
    /// Extra phrases the command answers to, e.g. "power off". The title is always
    /// matched too and need not be repeated here.
    public let aliases: [String]
    /// SF Symbol name for the row icon.
    public let symbolName: String
    /// True when running it can lose data or unsaved work; the UI styles the row and the
    /// confirm button accordingly. Always true when ``SystemAction/isDestructive`` is.
    public let isDestructive: Bool
    /// Non-nil when the command must be confirmed before it runs. Guaranteed non-nil when
    /// ``isDestructive`` is true or the action has ``SystemAction/requiresConfirmation``.
    public let confirmation: SystemCommandConfirmation?
    /// Non-nil when the command should be hidden unless a machine condition holds.
    public let requirement: SystemRequirement?
    /// What ``execute(using:)`` asks the ``SystemControl`` to do.
    public let action: SystemAction
    /// Title followed by aliases: every phrase the command matches. Built once at init,
    /// so reading it per keystroke costs one array retain and no allocation; feed it to
    /// the app's own matcher.
    public let searchTerms: [String]

    /// Safety rule enforced here, so it holds for custom commands too: a command that is
    /// destructive (flagged, or by its action) or whose action
    /// ``SystemAction/requiresConfirmation`` always ends up with a confirmation. If
    /// `confirmation` is nil in that case, ``SystemCommandConfirmation/standard(forCommandTitled:)``
    /// is used; `isDestructive: false` is overridden when the action is destructive.
    public init(
        id: SystemCommandID,
        title: String,
        aliases: [String] = [],
        symbolName: String,
        isDestructive: Bool = false,
        confirmation: SystemCommandConfirmation? = nil,
        requirement: SystemRequirement? = nil,
        action: SystemAction
    ) {
        self.id = id
        self.title = title
        self.aliases = aliases
        self.symbolName = symbolName
        let destructive = isDestructive || action.isDestructive
        self.isDestructive = destructive
        if confirmation == nil, destructive || action.requiresConfirmation {
            self.confirmation = .standard(forCommandTitled: title)
        } else {
            self.confirmation = confirmation
        }
        self.requirement = requirement
        self.action = action
        self.searchTerms = [title] + aliases
    }

    /// True when ``confirmation`` is present.
    public var needsConfirmation: Bool { confirmation != nil }

    /// Performs the command immediately, with NO enabled, availability, confirmation or
    /// cancellation checks: this is the one deliberate way past the gates. Use
    /// ``SystemCommandRunner`` unless those checks have already been done.
    public func execute(using control: any SystemControl) async throws {
        try await control.perform(action)
    }
}
