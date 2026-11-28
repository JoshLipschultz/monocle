import Foundation
import MonocleCore
import SystemCommandsKit
import SystemCommandsKitSystem

/// System commands by name: lock, sleep, restart, shut down, log out, screen saver, sleep
/// displays, empty the Trash, dark mode on or off, eject all disks, mute, unmute, show
/// desktop, hidden files in Finder, relaunch Finder, relaunch Dock (SystemCommandsKit's
/// catalogue, under the names in `SystemCommandCatalogue.monocle`).
///
/// What `register` adds:
/// - a provider with id "system" (`SystemCommandsProvider`): one row per command that is
///   switched on and available, of the kind `.systemCommand`, with the kit's SF Symbol;
/// - the kind's rank, 4: for the same text score a command sits below applications (0),
///   inline answers (1, 2) and action rows (3), and above clipboard entries, web searches,
///   folders and files;
/// - the default action of that kind (`SystemCommandActions`): run the command. The kit's
///   confirming commands confirm through MonocleCore's `needsConfirmation`;
/// - `SystemCommandsService`, published with `registrar.provide`: the list of commands with
///   their switches, kept in `<storage>/Modules/SystemCommands/system-commands.json` (the
///   kit's settings file);
/// - a settings page with one switch per command.
///
/// **Lock Screen route.** `lockStrategy` is `.privateLoginFramework`: the kit calls the
/// login framework's lock function directly. The other route synthesises Control-Command-Q
/// through System Events, which needs the Accessibility permission (and Automation), and
/// SPEC 13 holds Accessibility back for explicit say-so; it also breaks if the user remapped
/// the shortcut. The chosen route is expected to need no permission prompt at all. It is a
/// private function, resolved at run time: if a macOS version drops it, Lock Screen fails
/// with a message and nothing else is affected, and the command can be switched off.
///
/// The real mechanisms (`SystemCommandsKitSystem`) are constructed in `register(in:)` below
/// and nowhere else; constructing them does nothing. Tests call
/// `register(in:control:stateQuery:)` with fakes. None of the real mechanisms has been run.
///
/// This file is the module's entry point: the app's composition root already lists
/// `SystemCommandsModule` and calls `register(in:)` at launch.
public enum SystemCommandsModule: MonocleModule {
    public static let moduleName = "SystemCommands"
    public static let isImplemented = true
    public static let providerID: ProviderID = "system"
    /// Where a system command stands among rows with the same score (lower is earlier; apps are 0).
    public static let kindRank = 4
    /// How Lock Screen is carried out: without Accessibility. See the type's comment.
    public static let lockStrategy: LockScreenStrategy = .privateLoginFramework

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar,
                 control: LiveSystemControl.make(lockStrategy: lockStrategy),
                 stateQuery: LiveSystemStateQuery())
    }

    /// The same registration over injected seams. Registers only: the settings file is read
    /// when the app starts the modules, and nothing is written until a switch changes.
    @MainActor
    @discardableResult
    static func register(in registrar: ModuleRegistrar, control: any SystemControl, stateQuery: any SystemStateQuery,
                         catalogue: SystemCommandCatalogue = .monocle) -> SystemCommandsService {
        let service = SystemCommandsService(directory: registrar.storage.moduleDirectory(moduleName), catalogue: catalogue,
                                            control: control, stateQuery: stateQuery)
        registrar.provide(SystemCommandsService.self, service)
        registrar.onStart { service.load() }
        registrar.add(provider: SystemCommandsProvider(service: service, clock: registrar.clock))
        registrar.setKindRank(kindRank, for: .systemCommand)
        registrar.add(actions: SystemCommandActions(service: service), for: [.systemCommand])
        registrar.add(settingsPane: settingsPane(service))
        // A failure after the panel hid, or a command that became unavailable, shows on the open page.
        service.observe { [weak registrar] in registrar?.settingsPaneDidChange(moduleName) }
        return service
    }

    /// One switch per command, in catalogue order; problems first when there are any.
    @MainActor
    static func settingsPane(_ service: SystemCommandsService) -> SettingsPane {
        SettingsPane(id: moduleName, title: "System Commands", symbol: "power") {
            var fields: [SettingsField] = []
            if let problem = service.settingsProblem {
                fields.append(SettingsField(id: "settingsProblem", label: "Settings file", kind: .info, get: { .string(problem) }))
            }
            if let failure = service.lastFailure {
                fields.append(SettingsField(id: "lastFailure", label: "Last problem", kind: .info, get: { .string(failure) }))
            }
            for entry in service.entries {
                let id = entry.id
                fields.append(SettingsField(
                    id: id.rawValue, label: entry.title,
                    // Whether it asks is said where it is run: the row's title ends in "…" there.
                    help: entry.detail,
                    kind: .toggle,
                    get: { .bool(service.isEnabled(id)) },
                    set: { value in
                        guard let on = value.boolValue else { return }
                        service.setEnabled(on, for: id)
                    }))
            }
            return fields
        }
    }
}
