import Foundation

/// The one place actions are executed from. Every action, built-in or
/// registered by another module, gets the same guard rails:
///
/// 1. the availability predicate must hold for the context, else `ActionError.unavailable`;
/// 2. the environment must provide what the action requires, else `ActionError.missingCapability`;
/// 3. if the action needs confirmation, the injected `Confirming` is asked;
///    a "no" returns `.cancelled` and nothing else is called;
/// 4. the action's body runs; its errors propagate unchanged.
public enum ActionRunner {
    public static func run(
        _ action: Action,
        on context: ItemContext,
        in environment: ActionEnvironment
    ) async throws -> ActionOutcome {
        guard action.isAvailable(for: context) else { throw ActionError.unavailable(action.id) }
        guard environment.capabilities.isSuperset(of: action.requires) else {
            throw ActionError.missingCapability(action.id)
        }
        if let request = action.confirmationRequest(for: context) {
            guard await environment.confirm.confirm(request) else { return .cancelled }
        }
        return try await action.executeUnchecked(context, in: environment)
    }
}
