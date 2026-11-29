import Foundation
import MonocleCore

/// The panel's material for the System themes (SPEC 18): Liquid Glass or the classic vibrancy.
/// The setting itself is MonocleCore's (`Settings.panelMaterial`).
typealias PanelMaterialChoice = PanelMaterialSetting

extension PanelMaterialSetting {
    var title: String {
        switch self {
        case .glass: return "Glass"
        case .clearGlass: return "Clear Glass"
        case .vibrancy: return "Vibrancy"
        }
    }
}

/// The General tab's wave-4 values: `panelMaterial` ("glass" or "vibrancy"), `showRowShortcuts`
/// and `instantSendText`, typed properties of `Settings` that are written to settings.json only
/// once changed (an absent key reads as its default).
enum ExtraSettings {
    static let panelMaterialKey = "panelMaterial"
    static let showRowShortcutsKey = "showRowShortcuts"
    static let instantSendTextKey = "instantSendText"

    /// What an absent `panelMaterial` means (SPEC 18: glass).
    static let defaultPanelMaterial = PanelMaterialSetting.standard
    static let defaultShowRowShortcuts = false
    static let defaultInstantSendText = false

    /// Writes a top-level key as raw JSON, as a hand edit of settings.json would (nil removes it).
    /// Use inside `SettingsStore.update`; the typed setters above are for the page itself.
    static func set(_ value: JSONValue?, for key: String, in settings: inout Settings) {
        guard var object = JSONValue(encoding: settings)?.objectValue else { return }
        object[key] = value
        guard var updated = JSONValue.object(object).decoded(as: Settings.self) else { return }
        updated.problems = settings.problems
        settings = updated
    }

    static func panelMaterial(in settings: Settings) -> PanelMaterialChoice { settings.panelMaterial }
    static func showRowShortcuts(in settings: Settings) -> Bool { settings.showRowShortcuts }
    static func instantSendText(in settings: Settings) -> Bool { settings.instantSendText }

    static func setPanelMaterial(_ choice: PanelMaterialChoice, in settings: inout Settings) { settings.panelMaterial = choice }
    static func setShowRowShortcuts(_ on: Bool, in settings: inout Settings) { settings.showRowShortcuts = on }
    static func setInstantSendText(_ on: Bool, in settings: inout Settings) { settings.instantSendText = on }

    /// The System themes, the only ones the material choice applies to.
    static let systemThemeNames = ["System", "System Light", "System Dark"]

    static func isSystemTheme(_ name: String) -> Bool {
        systemThemeNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}
