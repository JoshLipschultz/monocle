import Foundation
import MonocleCore
import ClipboardKit

/// The Clipboard History page of the settings window: the switch (its help says in one breath
/// what is kept, where, what is skipped and how to search it), one status line, the limits, the
/// excluded apps, and clearing last.
@MainActor
enum ClipboardSettings {
    static let title = "Clipboard History"
    static let symbol = "list.clipboard"

    static let enabledHelp = "Monocle remembers text and file paths you copy, on this Mac only. Copies from password managers are skipped. Type “clip” and a space to search it."
    static let clearTitle = "Clear Clipboard History…"
    static let clearHelp = "Deletes every item, pinned ones included. You can also type “clear clipboard history” in Monocle."
    static let excludedHelp = "Copies made while one of these apps is in front are skipped. The list starts with the usual password managers, whether or not they are installed."

    static func pane(store: ClipboardStore, settings: SettingsStore) -> SettingsPane {
        SettingsPane(id: ClipboardModule.moduleName, title: title, symbol: symbol) { fields(store: store, settings: settings) }
    }

    static func fields(store: ClipboardStore, settings: SettingsStore) -> [SettingsField] {
        func options() -> ClipboardOptions { ClipboardOptions.read(settings.settings) }
        func change(_ edit: (inout ClipboardOptions) -> Void) { ClipboardOptions.change(in: settings, edit) }

        var fields = [
            SettingsField(id: "enabled", label: "Keep a history of what you copy", help: enabledHelp, kind: .toggle,
                          get: { .bool(options().enabled) }, set: { v in change { $0.enabled = v.boolValue ?? false } }),
            SettingsField(id: "status", label: "Status", kind: .info, get: { .string(status(store: store, enabled: options().enabled)) }),
            SettingsField(id: "historySize", label: "Items to keep",
                          help: "The oldest items beyond this number are deleted. Pinned items do not count.",
                          kind: .number(min: Double(ClipboardOptions.sizeRange.lowerBound),
                                        max: Double(ClipboardOptions.sizeRange.upperBound), step: 10),
                          get: { .number(Double(options().historySize)) },
                          set: { v in if let n = v.numberValue { change { $0.historySize = Int(n.rounded()) } } }),
            SettingsField(id: "retentionDays", label: "Days to keep",
                          help: "Items copied longer ago than this are deleted. Pinned items stay.",
                          kind: .number(min: Double(ClipboardOptions.daysRange.lowerBound),
                                        max: Double(ClipboardOptions.daysRange.upperBound), step: 1),
                          get: { .number(Double(options().retentionDays)) },
                          set: { v in if let n = v.numberValue { change { $0.retentionDays = Int(n.rounded()) } } }),
            SettingsField(id: "excludedApps", label: "Never record from", help: excludedHelp,
                          kind: .applicationList,
                          get: { .array(options().excludedApps.map { .string($0) }) },
                          set: { v in
                              let ids = (v.arrayValue ?? []).compactMap(\.stringValue)
                              change { $0.excludedApps = ids }
                          }),
        ]
        if let clear = clearField(store: store) { fields.append(clear) }
        if let problem = store.problem {
            fields.append(SettingsField(id: "problem", label: "Problem", kind: .info, get: { .string(problem) }))
        }
        return fields
    }

    /// Clearing, on the page itself: a button that asks first (the same question as the
    /// launcher's Clear Clipboard History), while there is something to clear. With nothing kept
    /// there is no button; the status line says so.
    static func clearField(store: ClipboardStore) -> SettingsField? {
        guard (store.history?.count ?? 0) > 0 else { return nil }
        return SettingsField(id: "clear", label: clearTitle, help: clearHelp, kind: .button(title: clearTitle),
                             confirmation: ClipboardActions.clearQuestion(store: store),
                             get: { .null }, set: { _ in _ = store.clearAll() })
    }

    /// "Off · Nothing kept" / "Recording · 12 items, 2 pinned · The last copy was skipped: …"
    static func status(store: ClipboardStore, enabled: Bool) -> String {
        let count = store.history?.count ?? 0
        let pinned = store.history?.items.reduce(0) { $0 + ($1.isPinned ? 1 : 0) } ?? 0
        var parts = [enabled ? "Recording" : "Off"]
        if count == 0 {
            parts.append(enabled ? "Nothing kept yet" : "Nothing kept")
        } else {
            parts.append(ClipboardText.count(count, "item") + (pinned > 0 ? ", \(pinned) pinned" : ""))
        }
        if enabled, let reason = store.lastSkip, let words = skipWords(reason) {
            parts.append("The last copy was skipped: \(words)")
        }
        return parts.joined(separator: " · ")
    }

    /// Why a copy was not kept, in the user's words. nil for reasons not worth a line.
    static func skipWords(_ reason: ClipboardSkipReason) -> String? {
        switch reason {
        case .concealed, .passwordManager: return "it was marked as a secret"
        case .transient, .autoGenerated: return "it was marked as temporary"
        case .excludedType: return "its kind is on the skip list"
        case .excludedApp: return "it came from an app under Never record from"
        case .oversize: return "it was too large"
        case .kindDisabled, .unsupported: return "it was not text or a file"
        case .storageUnavailable: return "it could not be saved"
        case .empty, .pasteboardChanged: return nil
        }
    }
}
