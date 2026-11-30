import AppKit
import Foundation
import MonocleCore
import ClipboardKit
import ClipboardKitAppKit

/// Clipboard history (SPEC 10): what was copied recently, found again under the keywords
/// "clip" and "clipboard", and put back on the clipboard with Return.
///
/// **Off until the user turns it on.** `Settings.modules["Clipboard"].enabled` is false by
/// default. While it is false no pasteboard object exists at all: the adapter over
/// `NSPasteboard` (`SystemPasteboard`), the timer and the frontmost-app question are made by
/// factories that run only when the switch goes on, and are dropped when it goes off. Nothing is
/// written to disk either until then.
///
/// Registers:
/// - the provider "clipboard" (`ClipboardProvider`): rows of kind `.clipboard` under the two
///   keywords (most recent first for an empty text, filtered by what follows), and two commands
///   of kind `clipboardCommand`, Show Clipboard History and Clear Clipboard History, which answer
///   to their names only while there is a history;
/// - the actions of both kinds (`ClipboardActions`): Copy (the default), Copy Path, Pin or Unpin,
///   Delete from Clipboard History; Clear asks first;
/// - a settings page that says in plain words what is kept, where, what is skipped and how to
///   clear it, with the switch, the size, the age limit and the excluded apps;
/// - the status-menu switch "Clipboard History".
///
/// **What v1 keeps: text and copied files (as paths).** `ActionHost` can put a string or one file
/// on the clipboard and nothing else (ARCHITECTURE section 12), so formatted text is kept as
/// plain text, images are not kept, and several files copied together go back as their paths.
/// See `ClipboardRestore`.
///
/// The history itself is ClipboardKit's: `<storage>/Modules/Clipboard/` with mode 0700,
/// `index.json` and the blobs 0600. See ../kits/ClipboardKit/README.md.
///
/// UNVERIFIED (never run: tests use a fake pasteboard and a hand-driven scheduler):
/// `SystemPasteboard`, the Dispatch timer, the frontmost-application answer, and whether macOS
/// shows a privacy alert for reading the pasteboard in the background.
public enum ClipboardModule: MonocleModule {
    public static let moduleName = "Clipboard"
    public static let isImplemented = true

    /// The status menu's switch. Also the label tests look for.
    static let menuCommandTitle = "Clipboard History"

    public static func register(in registrar: ModuleRegistrar) {
        // The one place the real pasteboard, timer and workspace are named. None of the three
        // closures runs here: the store calls them when the user has turned the history on.
        register(in: registrar, environment: ClipboardEnvironment(
            makePasteboard: { SystemPasteboard() },
            makeScheduler: { DispatchClipboardScheduler() },
            sourceApp: {
                guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
                return SourceApp(bundleID: id, name: app.localizedName)
            }))
    }

    /// Everything `register` does, over injected seams. Tests pass a fake pasteboard and a
    /// scheduler they fire by hand.
    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar, environment: ClipboardEnvironment) -> ClipboardProvider {
        let settings = registrar.settings
        let store = ClipboardStore(directory: registrar.storage.moduleDirectory(moduleName), clock: registrar.clock,
                                   environment: environment)
        let provider = ClipboardProvider(store: store, clock: registrar.clock, options: { ClipboardOptions.read(settings.settings) })
        registrar.add(provider: provider)
        registrar.setKindRank(3, for: ClipboardProvider.commandKind)        // with the other commands
        registrar.add(actions: ClipboardActions(store: store), for: [.clipboard, ClipboardProvider.commandKind])

        // A copy arrived, or a row was pinned, deleted or cleared: the rows and the page's count follow.
        store.onChange = { [weak provider, weak registrar] in
            provider?.historyDidChange()
            registrar?.settingsPaneDidChange(moduleName)
        }
        // The token is not kept: the observation lasts as long as the settings store, like the provider.
        settings.observe { [weak store] _, new in
            let options = ClipboardOptions.read(new)
            guard let store, store.options != options else { return }
            store.apply(options)
        }

        // The app's second shortcut opens the launcher in the history (Settings.clipboardHotkey).
        let history = ClipboardHistoryService(settings: settings, store: store, registrar: registrar)
        registrar.provide(ClipboardHistorySource.self, history)
        registrar.add(settingsPane: ClipboardSettings.pane(store: store, settings: settings,
                                                           hotkey: { [weak registrar] in registrar?.service(HotkeyStatusSource.self) }))
        registrar.add(menuCommand: MenuCommand(title: menuCommandTitle,
                                               isChecked: { ClipboardOptions.read(settings.settings).enabled }) {
            ClipboardOptions.change(in: settings) { $0.enabled.toggle() }
        })
        return provider
    }
}

/// The clipboard history as the app's Clipboard History shortcut needs it.
@MainActor
final class ClipboardHistoryService: ClipboardHistorySource {
    /// The launcher in the history with the field empty: the clipboard provider alone, handed the
    /// text as if "clip " had been typed before it. Not declared on the keyword, so typing "clip "
    /// stays as it was (the keyword is not a scope), and switching the keyword off in
    /// Index & Keywords leaves the shortcut working.
    nonisolated static let scope = SearchScope(
        provider: ClipboardProvider.providerID, keyword: ClipboardProvider.keywordList[0],
        token: ScopeToken(title: "Clipboard History", tile: MonogramTile(colorHex: "#6E6E78", monogram: "Cl"),
                          placeholder: "Search Clipboard History", entersWhenTyped: false))

    private let settings: SettingsStore
    private let store: ClipboardStore
    private weak var registrar: ModuleRegistrar?

    init(settings: SettingsStore, store: ClipboardStore, registrar: ModuleRegistrar?) {
        self.settings = settings
        self.store = store
        self.registrar = registrar
    }

    var isEnabled: Bool { ClipboardOptions.read(settings.settings).enabled }
    var scope: SearchScope { ClipboardHistoryService.scope }
    func hotkeyStatusDidChange() { registrar?.settingsPaneDidChange(ClipboardModule.moduleName) }
}

/// What the module needs from the machine. Each closure is called only while the history is on.
struct ClipboardEnvironment: Sendable {
    /// The pasteboard to watch. Called when the history is turned on; the result is dropped when it is turned off.
    var makePasteboard: @Sendable () -> any ClipboardPasteboard
    var makeScheduler: @Sendable () -> any ClipboardScheduler
    /// The application a copy is attributed to (the frontmost one). Asked once per copy.
    var sourceApp: @Sendable () -> SourceApp?
    var poller = ClipboardPollerConfiguration()
}

/// `Settings.modules["Clipboard"]`. A missing or mistyped key takes its default.
struct ClipboardOptions: Codable, Equatable, Sendable {
    static let sizeRange = 10...1000
    static let daysRange = 1...365

    /// Record what is copied. Default off: nothing reads the clipboard until this is true.
    var enabled = false
    /// How many unpinned items are kept.
    var historySize = 200
    /// Unpinned items older than this many days are deleted.
    var retentionDays = 30
    /// Bundle identifiers whose copies are never recorded. Starts as the kit's list of password managers.
    var excludedApps = ClipboardConfiguration.defaultExcludedBundleIDs.sorted()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        if let n = try? c.decodeIfPresent(Int.self, forKey: .historySize) { historySize = Self.clamp(n, Self.sizeRange) }
        if let n = try? c.decodeIfPresent(Int.self, forKey: .retentionDays) { retentionDays = Self.clamp(n, Self.daysRange) }
        if let list = try? c.decodeIfPresent([String].self, forKey: .excludedApps) { excludedApps = Self.cleaned(list) }
    }

    static func clamp(_ n: Int, _ range: ClosedRange<Int>) -> Int { min(max(n, range.lowerBound), range.upperBound) }

    /// Trimmed, without empty lines, each identifier once (compared without case), in the order given.
    static func cleaned(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func read(_ settings: Settings) -> ClipboardOptions {
        settings.moduleSettings(ClipboardModule.moduleName, as: ClipboardOptions.self) ?? ClipboardOptions()
    }

    @MainActor static func change(in store: SettingsStore, _ edit: (inout ClipboardOptions) -> Void) {
        var options = read(store.settings)
        edit(&options)
        options.historySize = clamp(options.historySize, sizeRange)
        options.retentionDays = clamp(options.retentionDays, daysRange)
        options.excludedApps = cleaned(options.excludedApps)
        guard options != read(store.settings) else { return }
        store.update { $0.setModuleSettings(ClipboardModule.moduleName, options) }
    }

    /// The kit's configuration for these options. Formatted text and images are not captured:
    /// the launcher could not give them back (see `ClipboardRestore`).
    var configuration: ClipboardConfiguration {
        ClipboardConfiguration(excludedBundleIDs: Set(excludedApps), captureRichText: false, captureFiles: true,
                               captureImages: false, storeImageBlobs: false, maxItems: historySize,
                               maxAge: TimeInterval(retentionDays) * 86_400)
    }
}

/// Monocle's clock as the kit's, so tests move time through the registrar's clock.
struct ClipboardClockAdapter: ClipboardClock {
    let clock: any MonocleClock
    func now() -> Date { clock.now() }
}
