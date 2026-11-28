import Foundation
import MonocleCore
import SystemCommandsKit
import SystemCommandsKitSystem

/// One row of the command list, for a settings window.
public struct SystemCommandEntry: Identifiable, Equatable, Sendable {
    public let id: SystemCommandID
    public let title: String
    /// One line saying what the command does.
    public let detail: String
    public let symbolName: String
    public let isEnabled: Bool
    /// The launcher asks before running it.
    public let needsConfirmation: Bool
    /// Running it can lose unsaved work or data.
    public let isDestructive: Bool
}

/// The model of the module: the catalogue, which commands are switched on (the kit's
/// settings file under the module's storage folder), what the machine can do right now,
/// and the one place a command is run from.
///
/// Published with `registrar.provide(SystemCommandsService.self, ...)`. The settings window
/// gets the same switches as data through the module's `SettingsPane`.
@MainActor
public final class SystemCommandsService {
    /// Every command, in display order, whether switched on or not.
    public let catalogue: SystemCommandCatalogue
    public private(set) var settings = SystemCommandSettings()
    /// Requirements as last captured (Eject All Disks needs an ejectable volume). Everything
    /// counts as available until the first capture has come back.
    public private(set) var availability = SystemAvailability.assumeAll
    /// Why the settings file is not in use as it is on disk, or nil.
    public private(set) var settingsProblem: String?
    /// What went wrong the last time a command ran, or nil if it worked. The launcher has
    /// hidden by then, so the settings page and the status line are where this shows.
    public private(set) var lastFailure: String?
    public private(set) var isLoaded = false

    private let store: SystemCommandSettingsStore
    private let control: any SystemControl
    private let stateQuery: any SystemStateQuery
    /// false while the file on disk could not be understood: it is then left alone.
    private var canSave = true
    private var observers: [@MainActor () -> Void] = []
    private var availabilityGeneration = 0

    /// - Parameter directory: where `system-commands.json` lives (the module's storage folder).
    ///   Nothing is read or written until `load()`.
    init(directory: URL, catalogue: SystemCommandCatalogue = .monocle,
         control: any SystemControl, stateQuery: any SystemStateQuery) {
        self.catalogue = catalogue
        self.store = SystemCommandSettingsStore(directory: directory)
        self.control = control
        self.stateQuery = stateQuery
    }

    /// The file the switches are kept in.
    public var settingsFile: URL { store.fileURL }

    /// Called on the main actor whenever the switches, the availability or the last failure changed.
    public func observe(_ handler: @escaping @MainActor () -> Void) { observers.append(handler) }

    private func notify() { for o in observers { o() } }

    // MARK: Settings

    /// Reads the settings file (one small read). At launch, and again on Rescan Now so a hand
    /// edit is picked up.
    public func load() {
        let loaded = store.load()
        isLoaded = true
        let old = settings
        settings = loaded.settings
        switch loaded.issue {
        case nil:
            canSave = true
            settingsProblem = nil
        case .ignoredEntries(let count):
            canSave = true
            settingsProblem = "\(count) \(count == 1 ? "entry" : "entries") in system-commands.json could not be read and \(count == 1 ? "was" : "were") ignored."
        case .unsupportedVersion(let version):
            canSave = false
            settingsProblem = "system-commands.json was written by a newer version of Monocle (format \(version)). "
                + "Every command is on, and changes made here last until Monocle quits."
        case .tooLarge, .malformed:
            canSave = false
            settingsProblem = "system-commands.json is not a valid settings file. "
                + "Every command is on, and changes made here last until Monocle quits. Delete the file to start afresh."
        case .unreadable(let reason):
            canSave = false
            settingsProblem = "system-commands.json could not be read (\(reason)). "
                + "Every command is on, and changes made here last until Monocle quits."
        }
        if old != settings { notify() }
    }

    private func loadIfNeeded() { if !isLoaded { load() } }

    public func isEnabled(_ id: SystemCommandID) -> Bool { settings.isEnabled(id) }

    /// Switches one command on or off and saves. A file that could not be understood is
    /// never overwritten: the change then holds for this session only (`settingsProblem` says so).
    public func setEnabled(_ enabled: Bool, for id: SystemCommandID) {
        loadIfNeeded()
        guard settings.isEnabled(id) != enabled else { return }
        settings.setEnabled(enabled, for: id)
        if canSave {
            do {
                try store.save(settings)
            } catch {
                settingsProblem = "The change could not be saved (\(error.localizedDescription)). It lasts until Monocle quits."
                Log.line("system commands: settings could not be saved")
            }
        }
        notify()
    }

    /// The whole catalogue with each command's switch: the list a settings window shows.
    public var entries: [SystemCommandEntry] {
        catalogue.commands.map {
            SystemCommandEntry(id: $0.id, title: $0.title, detail: SystemCommandText.detail(for: $0),
                               symbolName: SystemCommandText.symbolName(for: $0), isEnabled: settings.isEnabled($0.id),
                               needsConfirmation: $0.needsConfirmation, isDestructive: $0.isDestructive)
        }
    }

    /// The commands to offer now: switched on and available.
    var visibleCatalogue: SystemCommandCatalogue {
        catalogue.filtered(settings: settings, availability: availability)
    }

    // MARK: Availability

    /// Asks the state query again, off the main actor (listing volumes can block on a
    /// network mount), and tells the observers if the answer changed.
    func refreshAvailability() async {
        availabilityGeneration += 1
        let generation = availabilityGeneration
        let query = stateQuery
        let captured = await Task.detached(priority: .utility) {
            await SystemAvailability.capture(from: query)
        }.value
        guard generation == availabilityGeneration, captured != availability else { return }
        availability = captured
        notify()
    }

    @discardableResult
    func refreshAvailabilityInBackground() -> Task<Void, Never> {
        Task { [weak self] in await self?.refreshAvailability() }
    }

    // MARK: Running

    /// Why the command cannot be run right now, in one line for the launcher, or nil.
    /// Cheap: settings and the availability snapshot only.
    func refusal(for command: SystemCommand) -> String? {
        if !settings.isEnabled(command.id) { return "“\(command.title)” is turned off in Monocle’s settings" }
        if !availability.isAvailable(command) { return SystemCommandText.unavailable(command) }
        return nil
    }

    /// Runs the command through the kit's runner, which checks once more that it is
    /// switched on and (asked fresh) that its requirement holds before the control is called.
    ///
    /// The launcher has asked the user by the time this is called: the `Action` carries
    /// `needsConfirmation` exactly when the command does, and MonocleCore refuses such an
    /// action when it has no way to ask. The runner's own confirmation step is therefore
    /// answered with a yes for this one command id and nothing else.
    ///
    /// The task is not tied to the panel: hiding the launcher after Return must not cancel
    /// the command. The returned task is for tests to wait on.
    @discardableResult
    func run(_ command: SystemCommand) -> Task<SystemCommandOutcome?, Never> {
        let runner = SystemCommandRunner(
            control: control,
            confirmer: ConfirmedByLauncher(commandID: command.needsConfirmation ? command.id : nil),
            stateQuery: stateQuery)
        let settings = self.settings
        return Task { [weak self] () -> SystemCommandOutcome? in
            do {
                let outcome = try await runner.run(command, settings: settings)
                self?.finished(command, outcome)
                return outcome
            } catch {
                self?.failed(command, error)
                return nil
            }
        }
    }

    private func finished(_ command: SystemCommand, _ outcome: SystemCommandOutcome) {
        var failure: String?
        switch outcome {
        case .executed: failure = nil
        case .unavailable: failure = SystemCommandText.unavailable(command)
        case .disabled: failure = "“\(command.title)” is turned off in Monocle’s settings"
        case .declined, .cancelled: failure = lastFailure
        }
        if command.requirement != nil { refreshAvailabilityInBackground() }
        guard failure != lastFailure else { return }
        lastFailure = failure
        notify()
    }

    private func failed(_ command: SystemCommand, _ error: any Error) {
        // No volume names, script text or paths in the log.
        Log.line("system commands: \(command.id.rawValue) failed")
        lastFailure = SystemCommandText.failure(command, error)
        if command.requirement != nil { refreshAvailabilityInBackground() }
        notify()
    }
}

/// The runner's confirmation step when the launcher has already asked (see `SystemCommandsService.run`).
struct ConfirmedByLauncher: SystemCommandConfirming {
    /// The one command the launcher's confirmation covered, or nil if it asked about none.
    let commandID: SystemCommandID?
    func confirm(_ request: SystemCommandConfirmationRequest) async -> Bool {
        commandID != nil && request.commandID == commandID
    }
}

/// The module's own wording: the kit has titles and confirmations, not descriptions.
///
/// Subtitles follow the app's one rule (MODULE_GUIDE, "Wording"): a third-person fragment that
/// says what Return does, without a full stop.
enum SystemCommandText {
    /// The one command whose effect cannot be taken back: what was in the Trash is gone. Its
    /// question is shown as a critical alert (`Action.losesData`); Restart, Shut Down and Log
    /// Out are not (the apps themselves ask about unsaved changes).
    static func losesData(_ command: SystemCommand) -> Bool { command.id == .emptyTrash }

    private static let details: [SystemCommandID: String] = [
        .lock: "Locks the screen; apps keep running",
        .sleep: "Puts this Mac to sleep",
        .sleepDisplays: "Turns the displays off; the Mac stays awake",
        .screenSaver: "Starts the screen saver",
        .restart: "Quits all apps and restarts this Mac",
        .shutDown: "Quits all apps and turns this Mac off",
        .logOut: "Quits all apps and logs out of this account",
        .emptyTrash: "Permanently deletes the items in the Trash",
        .ejectAll: "Ejects every external disk and disk image",
        .toggleAppearance: "Switches between Light and Dark appearance",
        .mute: "Mutes sound output",
        .unmute: "Turns sound output back on",
        .showDesktop: "Moves all windows aside to show the desktop",
        .toggleHiddenFiles: "Shows or hides hidden files; Finder relaunches",
        .restartFinder: "Quits and reopens Finder",
        .restartDock: "Quits and reopens the Dock",
    ]

    static func detail(for command: SystemCommand) -> String { details[command.id] ?? "System Command" }

    /// The kit's symbol replaced where another reads better in a list. Restart and Shut Down use
    /// the pair of the login window; the kit's bare "restart" triangle reads as Back next to
    /// Relaunch Finder's circular arrow. (`SystemCommandSymbolTests` checks every name exists.)
    private static let symbolOverrides: [String: String] = ["restart": "restart.circle", "power": "power.circle"]

    static func symbolName(for command: SystemCommand) -> String {
        symbolOverrides[command.symbolName] ?? command.symbolName
    }

    static func unavailable(_ command: SystemCommand) -> String {
        switch command.requirement {
        case .ejectableVolumeMounted: return "There are no disks to eject"
        case nil: return "“\(command.title)” is not available right now"
        }
    }

    static func failure(_ command: SystemCommand, _ error: any Error) -> String {
        let title = command.title
        guard let error = error as? LiveSystemError else { return "\(title) did not work." }
        switch error {
        case .appleScript(let number, _):
            if error.isAutomationDenied {
                return "\(title) needs permission: allow Monocle under System Settings > Privacy & Security > Automation."
            }
            return "\(title) did not work (script error \(number))."
        case .launchFailed, .processFailed:
            return "\(title) did not work: a system tool could not be run."
        case .timedOut:
            return "\(title) did not finish in time. It may still take effect."
        case .powerManagement(let code):
            return "\(title) was refused by power management (code \(code))."
        case .privateSymbolMissing:
            return "\(title) is not available on this version of macOS."
        case .ejectFailed(let volumes):
            return volumes.count == 1 ? "One disk could not be ejected. It may be in use."
                : "\(volumes.count) disks could not be ejected. They may be in use."
        }
    }
}

/// The catalogue the app shows: the kit's standard commands, each under the name macOS itself
/// uses for the thing. The kit's own title stays as another name, so the old words still find
/// the command ("restart finder", "toggle dark mode", "screen saver"); ids, actions, symbols,
/// order and the kit's confirmations are untouched, and the switches in the settings file are
/// keyed by id.
///
/// Three commands ask first here although the kit runs them at once. Two quit Finder, which
/// stops a copy in progress, and the system's own Relaunch (in the Force Quit window) asks too.
/// The third relaunches the Dock: harmless, but "dock" is also what one types to reach the
/// Dock's settings, and Return on a short word should not restart part of the desktop unasked.
/// None of the three is marked destructive. To let one run at once again, drop its
/// `confirmation` from `rewordings`.
extension SystemCommandCatalogue {
    struct Rewording {
        var title: String
        var extraAliases: [String] = []
        var confirmation: SystemCommandConfirmation?
    }

    static let rewordings: [SystemCommandID: Rewording] = [
        .screenSaver: Rewording(title: "Start Screen Saver"),
        .toggleAppearance: Rewording(title: "Turn Dark Mode On or Off"),
        .toggleHiddenFiles: Rewording(
            title: "Show or Hide Hidden Files",
            confirmation: SystemCommandConfirmation(
                title: "Relaunch Finder to show or hide hidden files?",
                message: "Finder quits and reopens. A copy or move in progress may stop.",
                confirmButtonTitle: "Relaunch Finder")),
        .restartFinder: Rewording(
            title: "Relaunch Finder",
            confirmation: SystemCommandConfirmation(
                title: "Relaunch Finder?",
                message: "Finder quits and reopens. A copy or move in progress may stop.",
                confirmButtonTitle: "Relaunch")),
        .restartDock: Rewording(
            title: "Relaunch Dock",
            confirmation: SystemCommandConfirmation(
                title: "Relaunch the Dock?",
                message: "The Dock quits and reopens.",
                confirmButtonTitle: "Relaunch")),
    ]

    /// The standard catalogue as the app words it.
    static let monocle = SystemCommandCatalogue.standard.reworded(rewordings)

    func reworded(_ table: [SystemCommandID: Rewording]) -> SystemCommandCatalogue {
        SystemCommandCatalogue(commands: commands.map { command in
            guard let change = table[command.id] else { return command }
            // The kit's title first among the other names, then its aliases; nothing twice.
            var aliases: [String] = []
            for name in [command.title] + command.aliases + change.extraAliases
            where name.caseInsensitiveCompare(change.title) != .orderedSame
                && !aliases.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                aliases.append(name)
            }
            return SystemCommand(id: command.id, title: change.title, aliases: aliases, symbolName: command.symbolName,
                                 isDestructive: command.isDestructive,
                                 confirmation: change.confirmation ?? command.confirmation,
                                 requirement: command.requirement, action: command.action)
        })
    }
}
