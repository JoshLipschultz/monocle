import Foundation
import MonocleCore
import SystemCommandsKit

/// The one action of a system command row: run it. Return runs it; the Tab list shows it
/// under the command's own name.
///
/// Confirmation is MonocleCore's: the action carries `needsConfirmation` for every command
/// of the app's catalogue that has a confirmation (the kit's restart, shut down, log out,
/// empty the Trash and eject all disks, and the three the app adds in
/// `SystemCommandCatalogue.rewordings`), so the launcher asks with the command's question, its
/// sentence about what will be lost or changed and its button name before `perform` is called,
/// and refuses the action outright when it has no way to ask.
///
/// The command itself does not go through `ActionContext.host`: `ActionHost` has no call
/// for locking, sleeping and the rest, so the seam is the kit's `SystemControl`, which the
/// module injects (the real one in the app, a recording fake in tests).
@MainActor
final class SystemCommandActions: ActionProvider {
    static let runID: ActionID = "system.run"

    private let service: SystemCommandsService

    init(service: SystemCommandsService) { self.service = service }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.kind == .systemCommand, item.id.provider == SystemCommandsModule.providerID,
              let command = service.catalogue.command(id: SystemCommandID(rawValue: item.id.key)) else { return [] }
        let service = self.service
        return [Action(id: Self.runID, title: command.title, subtitle: SystemCommandText.detail(for: command),
                       icon: .symbol(SystemCommandText.symbolName(for: command)), isDefault: true,
                       needsConfirmation: command.needsConfirmation,
                       confirmationMessage: command.confirmation?.title,
                       confirmationDetail: command.confirmation?.message,
                       confirmationButton: command.confirmation?.confirmButtonTitle,
                       isDestructive: command.isDestructive,
                       losesData: SystemCommandText.losesData(command)) { _ in
            // A row that outlived its command (switched off, or the last disk went away
            // while the list was showing) says why instead of doing nothing.
            if let refusal = service.refusal(for: command) { return .failed(refusal) }
            service.run(command)
            return .dismiss
        }]
    }
}
