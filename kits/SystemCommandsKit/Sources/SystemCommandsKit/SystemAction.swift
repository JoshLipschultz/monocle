import Foundation

/// One concrete thing the system can be asked to do. This is the whole vocabulary between
/// the catalogue and a ``SystemControl``; arguments travel in the case payload, so a fake
/// can record `[SystemAction]` and compare with `==`.
public enum SystemAction: Sendable, Hashable {
    case lockScreen
    case sleep
    case restart
    case shutDown
    case logOut
    case startScreenSaver
    case sleepDisplays
    case emptyTrash
    case toggleAppearance
    case ejectAllDisks
    /// `true` mutes the default output, `false` unmutes it.
    case setMuted(Bool)
    case showDesktop
    case toggleFinderHiddenFiles
    case restartFinder
    case restartDock

    /// Every action, with both values of ``setMuted(_:)``.
    public static let allCases: [SystemAction] = [
        .lockScreen, .sleep, .restart, .shutDown, .logOut, .startScreenSaver, .sleepDisplays,
        .emptyTrash, .toggleAppearance, .ejectAllDisks, .setMuted(true), .setMuted(false),
        .showDesktop, .toggleFinderHiddenFiles, .restartFinder, .restartDock,
    ]

    /// True for actions that can lose data or unsaved work: restart, shut down, log out,
    /// empty trash.
    public var isDestructive: Bool {
        switch self {
        case .restart, .shutDown, .logOut, .emptyTrash: true
        default: false
        }
    }

    /// True for actions that must never run without the user saying yes: the destructive
    /// ones plus eject. The rule lives on the action, not on the catalogue entry, so a
    /// custom ``SystemCommand`` cannot map a harmless-looking row to `.restart` and skip
    /// the question: ``SystemCommand/init(id:title:aliases:symbolName:isDestructive:confirmation:requirement:action:)``
    /// supplies a default confirmation when one is required and none was given.
    public var requiresConfirmation: Bool {
        isDestructive || self == .ejectAllDisks
    }
}

/// The side-effect seam. The app injects a real implementation
/// (`SystemCommandsKitSystem.LiveSystemControl`); tests inject a recording fake.
public protocol SystemControl: Sendable {
    /// Carries out `action`, throwing if the mechanism reports failure.
    func perform(_ action: SystemAction) async throws
}

/// A fact about the machine that decides whether a command is worth showing.
public enum SystemRequirement: String, Sendable, Hashable, CaseIterable {
    /// At least one mounted volume can be ejected.
    case ejectableVolumeMounted
}

/// Answers ``SystemRequirement`` questions. May be slow (volume enumeration can block on a
/// network mount), so it is never called per keystroke: see ``SystemAvailability``.
public protocol SystemStateQuery: Sendable {
    func isSatisfied(_ requirement: SystemRequirement) async -> Bool
}

/// A ``SystemStateQuery`` that says yes to everything; use when no query is wired up.
public struct AlwaysAvailableStateQuery: SystemStateQuery {
    public init() {}
    public func isSatisfied(_ requirement: SystemRequirement) async -> Bool { true }
}

/// A point-in-time answer to every ``SystemRequirement``, captured once (when the panel
/// shows, or on a volume mount/unmount notification) and then consulted for free.
public struct SystemAvailability: Sendable, Equatable {
    /// Requirements known not to hold. Anything absent is treated as available.
    public var unsatisfied: Set<SystemRequirement>

    public init(unsatisfied: Set<SystemRequirement> = []) {
        self.unsatisfied = unsatisfied
    }

    /// Everything available.
    public static let assumeAll = SystemAvailability()

    /// Asks `query` about each requirement once.
    public static func capture(
        from query: any SystemStateQuery,
        requirements: [SystemRequirement] = SystemRequirement.allCases
    ) async -> SystemAvailability {
        var unsatisfied = Set<SystemRequirement>()
        for requirement in requirements where !(await query.isSatisfied(requirement)) {
            unsatisfied.insert(requirement)
        }
        return SystemAvailability(unsatisfied: unsatisfied)
    }

    /// O(1): one set lookup, no allocation.
    public func isAvailable(_ command: SystemCommand) -> Bool {
        guard let requirement = command.requirement else { return true }
        return !unsatisfied.contains(requirement)
    }
}
