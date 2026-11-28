import Foundation

/// What the user is being asked to approve.
public struct SystemCommandConfirmationRequest: Sendable, Equatable {
    public let commandID: SystemCommandID
    public let title: String
    public let message: String
    public let confirmButtonTitle: String
    /// True when the confirm button should use the destructive style.
    public let isDestructive: Bool
}

/// Asks the user to approve a command. The app implements this with its own inline
/// confirmation row or sheet; returning `false` (or anything but an explicit yes) means
/// the command does not run.
public protocol SystemCommandConfirming: Sendable {
    func confirm(_ request: SystemCommandConfirmationRequest) async -> Bool
}

/// The result of asking the runner to run a command. Only ``executed`` means the
/// ``SystemControl`` was called.
public enum SystemCommandOutcome: Sendable, Equatable {
    /// The control was called and returned without error.
    case executed
    /// The user said no at the confirmation step.
    case declined
    /// The task was cancelled before the control was called: either before the run began
    /// (nothing was asked) or while the confirmation was showing (the answer is ignored).
    case cancelled
    /// The command is switched off in settings.
    case disabled
    /// The command's ``SystemCommand/requirement`` does not hold right now.
    case unavailable
}

/// Runs catalogue commands through the gates, in this order:
///
/// 1. enabled in settings, else `.disabled`;
/// 2. task not already cancelled, else `.cancelled` (nothing is asked or shown);
/// 3. requirement holds (asked fresh, not from a snapshot), else `.unavailable`;
/// 4. task still not cancelled;
/// 5. confirmed if the command has a confirmation, else `.declined`;
/// 6. task still not cancelled (a yes given after the panel went away is discarded);
/// 7. the ``SystemControl`` call.
///
/// Failing any gate means the control is never called.
public struct SystemCommandRunner: Sendable {
    private let control: any SystemControl
    private let confirmer: any SystemCommandConfirming
    private let stateQuery: any SystemStateQuery

    public init(
        control: any SystemControl,
        confirmer: any SystemCommandConfirming,
        stateQuery: any SystemStateQuery = AlwaysAvailableStateQuery()
    ) {
        self.control = control
        self.confirmer = confirmer
        self.stateQuery = stateQuery
    }

    /// Runs `command`. Errors thrown by the control propagate unchanged.
    ///
    /// `settings` is required on purpose: pass the user's current settings so a command
    /// they switched off cannot run. (`SystemCommandSettings()` means "everything on".)
    @discardableResult
    public func run(
        _ command: SystemCommand,
        settings: SystemCommandSettings
    ) async throws -> SystemCommandOutcome {
        guard settings.isEnabled(command.id) else { return .disabled }
        guard !Task.isCancelled else { return .cancelled }
        if let requirement = command.requirement {
            guard await stateQuery.isSatisfied(requirement) else { return .unavailable }
            guard !Task.isCancelled else { return .cancelled }
        }
        if let confirmation = command.confirmation {
            let request = SystemCommandConfirmationRequest(
                commandID: command.id,
                title: confirmation.title,
                message: confirmation.message,
                confirmButtonTitle: confirmation.confirmButtonTitle,
                isDestructive: command.isDestructive)
            guard await confirmer.confirm(request) else { return .declined }
        }
        guard !Task.isCancelled else { return .cancelled }
        try await command.execute(using: control)
        return .executed
    }
}
