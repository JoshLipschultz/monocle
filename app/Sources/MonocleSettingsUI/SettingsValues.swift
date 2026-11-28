import Foundation
import MonocleCore

/// The panel's material for the System themes (SPEC 18): Liquid Glass or the classic vibrancy.
enum PanelMaterialChoice: String, CaseIterable, Sendable {
    case glass, vibrancy

    var title: String {
        switch self {
        case .glass: return "Glass"
        case .vibrancy: return "Vibrancy"
        }
    }
}

/// Top-level settings that the General tab writes and that `Settings` has no typed property for
/// in this module's view of MonocleCore: `panelMaterial` ("glass" or "vibrancy"),
/// `showRowShortcuts` and `instantSendText` (Booleans).
///
/// Read and written through the settings' own coding, so the same code works whether a key is
/// one `Settings` keeps as an unknown key (written back unchanged) or a typed property that
/// MonocleCore adds later under the same name. An absent key reads as its default and is not
/// written until the user changes it.
enum ExtraSettings {
    static let panelMaterialKey = "panelMaterial"
    static let showRowShortcutsKey = "showRowShortcuts"
    static let instantSendTextKey = "instantSendText"

    /// What an absent `panelMaterial` means. SPEC 18: glass, unless its show latency is too slow;
    /// keep in step with the panel's own default.
    static let defaultPanelMaterial = PanelMaterialChoice.glass
    static let defaultShowRowShortcuts = false
    static let defaultInstantSendText = false

    /// The value stored under a top-level key, or nil when there is none.
    static func value(_ key: String, in settings: Settings) -> JSONValue? {
        guard let object = JSONValue(encoding: settings)?.objectValue, let v = object[key], v != .null else { return nil }
        return v
    }

    /// Writes a top-level key (nil removes it). Use inside `SettingsStore.update`.
    static func set(_ value: JSONValue?, for key: String, in settings: inout Settings) {
        guard var object = JSONValue(encoding: settings)?.objectValue else { return }
        object[key] = value
        guard var updated = JSONValue.object(object).decoded(as: Settings.self) else { return }
        updated.problems = settings.problems
        settings = updated
    }

    static func panelMaterial(in settings: Settings) -> PanelMaterialChoice {
        value(panelMaterialKey, in: settings)?.stringValue.flatMap { PanelMaterialChoice(rawValue: $0.lowercased()) }
            ?? defaultPanelMaterial
    }

    static func showRowShortcuts(in settings: Settings) -> Bool {
        value(showRowShortcutsKey, in: settings)?.boolValue ?? defaultShowRowShortcuts
    }

    static func instantSendText(in settings: Settings) -> Bool {
        value(instantSendTextKey, in: settings)?.boolValue ?? defaultInstantSendText
    }

    static func setPanelMaterial(_ choice: PanelMaterialChoice, in settings: inout Settings) {
        set(.string(choice.rawValue), for: panelMaterialKey, in: &settings)
    }

    static func setShowRowShortcuts(_ on: Bool, in settings: inout Settings) {
        set(.bool(on), for: showRowShortcutsKey, in: &settings)
    }

    static func setInstantSendText(_ on: Bool, in settings: inout Settings) {
        set(.bool(on), for: instantSendTextKey, in: &settings)
    }

    /// The System themes, the only ones the material choice applies to.
    static let systemThemeNames = ["System", "System Light", "System Dark"]

    static func isSystemTheme(_ name: String) -> Bool {
        systemThemeNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}
