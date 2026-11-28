import Foundation
import MonocleCore
import SettingsPanesKit

/// System Settings panes as results: type a pane's name ("displays", "full disk", "wifi") and
/// Return opens that page of System Settings. Not to be confused with MonocleSettingsUI, which
/// is Monocle's own settings window.
///
/// Registers:
/// - `SettingsPanesProvider` (id "settingsPanes") over `SettingsPaneCatalog.bundled`. It answers
///   from the synchronous `query(_:into:)` only. After `start(host:)` it reads, once and off the
///   main thread, which settings extensions this Mac has (`SettingsExtensionScanner`, read-only,
///   under /System) and drops the panes that are positively not installed.
/// - the kind `.settingsPane`, ranked after applications (and after calculations, text and
///   actions) among equal scores, ahead of clipboard entries, web searches, folders and files.
/// - that kind's actions: Open in System Settings (the default, through `host.openURL`) and
///   Copy Link.
/// - a settings page with two switches, stored in `Settings.modules["SettingsPanes"]`.
///
/// The kit cannot tell whether a pane that depends on hardware (Mouse, Trackpad, Game
/// Controllers, CDs & DVDs, Headphones) is showing on this Mac: it only carries a note saying
/// when the pane appears. Those rows are therefore kept; only the scan removes rows.
///
/// Kit linked to this target: `SettingsPanesKit`. See ../kits/SettingsPanesKit/README.md.
public enum SettingsPanesModule: MonocleModule {
    public static let moduleName = "SettingsPanes"
    public static let isImplemented = true

    /// Where `.settingsPane` stands among equal scores: after applications (0), inline answers
    /// (1, 2), action rows (3) and commands (4: system commands and the assistants' commands), so
    /// "lock" lists Lock Screen the command before Lock Screen the pane; before web searches (6),
    /// folders and files.
    public static let kindRank = 5

    public struct Options: Codable, Equatable, Sendable {
        /// Show System Settings panes in results.
        public var enabled = true
        /// Also show sections inside panes (Full Disk Access, Firewall, Night Shift).
        public var includeSections = true

        public init(enabled: Bool = true, includeSections: Bool = true) {
            self.enabled = enabled
            self.includeSections = includeSections
        }

        /// Tolerant: a missing or mistyped key takes its default.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
            includeSections = (try? c.decode(Bool.self, forKey: .includeSections)) ?? true
        }
    }

    @MainActor
    static func options(in settings: Settings) -> Options {
        settings.moduleSettings(moduleName, as: Options.self) ?? Options()
    }

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, scanner: SettingsExtensionScanner())
    }

    /// The same, with the scanner injected (tests pass a fake, or nil for no scan at all).
    @MainActor
    static func register(in registrar: ModuleRegistrar, catalog: SettingsPaneCatalog = .bundled,
                         scanner: (any SettingsPaneScanning)?) {
        let store = registrar.settings
        let initial = options(in: store.settings)
        let provider = SettingsPanesProvider(catalog: catalog, scanner: scanner,
                                             isEnabled: initial.enabled, includesSections: initial.includeSections)
        registrar.add(provider: provider)
        registrar.setKindRank(kindRank, for: .settingsPane)
        registrar.add(actions: SettingsPaneActions(), for: [.settingsPane])

        // The store keeps the handler for the life of the app; the provider is held weakly.
        store.observe { [weak provider] _, new in
            let o = options(in: new)
            provider?.isEnabled = o.enabled
            provider?.includesSections = o.includeSections
        }

        func change(_ edit: (inout Options) -> Void) {
            var o = options(in: store.settings)
            edit(&o)
            store.update { $0.setModuleSettings(moduleName, o) }
        }
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "System Settings", symbol: "gearshape") {
            [SettingsField(id: "enabled", label: "Show System Settings panes in results",
                           help: "Type a pane’s name, such as Displays or Bluetooth, and press Return to open it.",
                           kind: .toggle,
                           get: { .bool(options(in: store.settings).enabled) },
                           set: { v in change { $0.enabled = v.boolValue ?? true } }),
             SettingsField(id: "includeSections", label: "Include sections inside panes",
                           help: "Pages such as Full Disk Access, Firewall and Night Shift.",
                           kind: .toggle,
                           get: { .bool(options(in: store.settings).includeSections) },
                           set: { v in change { $0.includeSections = v.boolValue ?? true } })]
        })
    }
}
