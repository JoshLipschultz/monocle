import Foundation
import HandoffKit
import MonocleCore

/// Claude and Gemini hand-off (SPEC 10), built on HandoffKit. Nothing is answered inside the
/// launcher; every row hands something to the assistant's own app.
///
/// `register` adds:
/// - "Send to Claude" on `.file` and `.folder` items and "Open in Claude Code" on `.folder` items,
///   never marked `isDefault` (MonocleActions owns those kinds), shown only while Claude is
///   installed;
/// - a provider (`AIProvider`, id "ai") with the non-exclusive keywords "ask", "claude" and
///   "gemini", issuing "Ask Claude: <text>" / "Ask Gemini: <text>" rows (`ItemKind("ai.prompt")`)
///   in the fallback tier, and the command rows "New Gemini chat", "New temporary Gemini chat"
///   and, only when unconfirmed routes are switched on, "New Claude chat" (`ItemKind("ai.command")`);
/// - the default action of those two kinds;
/// - a settings pane ("Assistants") over `Settings.modules["AI"]`.
///
/// Side effects are `context.host.openURL(...)` and, for Gemini text, `copyToPasteboard` first
/// (HandoffKit's two-step plan: no way to pass Gemini a prompt by URL is confirmed). Which
/// assistants are installed is a read-only Launch Services lookup (`WorkspaceAppResolver`), made
/// at start, on Reindex and at most once a minute when an action list opens; nothing is launched.
///
/// SPEC 15's ask mode (Command-Return, the assistant's accent in the field) is not part of this
/// module: the launcher's key set is closed.
public enum AIModule: MonocleModule {
    public static let moduleName = "AI"
    public static let isImplemented = true

    /// Where the module's kinds stand among equal scores: commands next to actions (3), ask rows
    /// after web searches (6).
    static let commandKindRank = 4
    static let promptKindRank = 7

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, resolver: WorkspaceAppResolver())
    }

    /// The same with an injected resolver (tests pass `FixedAppResolver`).
    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar, resolver: any HandoffAppResolver) -> AIProvider {
        let settings = registrar.settings
        func options() -> AIOptions { settings.settings.moduleSettings(moduleName, as: AIOptions.self) ?? AIOptions() }
        func change(_ edit: (inout AIOptions) -> Void) {
            var o = options()
            edit(&o)
            settings.update { $0.setModuleSettings(moduleName, o) }
        }

        let environment = HandoffEnvironment(resolver: resolver, clock: registrar.clock)
        environment.setOptions(options())
        let provider = AIProvider(environment: environment)
        environment.onChange = { [weak provider] in provider?.environmentDidChange() }
        settings.observe { [weak environment] _, new in
            environment?.setOptions(new.moduleSettings(moduleName, as: AIOptions.self) ?? AIOptions())
        }

        registrar.add(provider: provider)
        registrar.setKindRank(commandKindRank, for: .aiCommand)
        registrar.setKindRank(promptKindRank, for: .aiPrompt)
        registrar.add(actions: AIRowActions(environment: environment, provider: provider), for: [.aiPrompt, .aiCommand])
        registrar.add(actions: FileHandoffActions(environment: environment), for: [.file, .folder])

        let names = HandoffApp.allCases.map(\.displayName)
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Assistants", symbol: "bubble.left.and.text.bubble.right") {
            [SettingsField(id: "installed", label: "Installed", kind: .info,
                           get: { .string(installedLine(environment.availability)) }),
             SettingsField(id: "defaultAssistant", label: "Default assistant",
                           help: "Listed first when both are offered.",
                           kind: .choice(names),
                           get: { .string(options().defaultApp.displayName) },
                           set: { v in
                               guard let app = HandoffApp.allCases.first(where: { $0.displayName == v.stringValue }) else { return }
                               change { $0.defaultAssistant = app.rawValue }
                           }),
             SettingsField(id: "askFallback", label: "Offer to ask about typed questions",
                           help: "Adds “Ask Claude” and “Ask Gemini” under the results for three or more words, or text ending in “?”. The keywords ask, claude and gemini always work.",
                           kind: .toggle,
                           get: { .bool(options().askFallback) },
                           set: { v in change { $0.askFallback = v.boolValue ?? true } }),
             SettingsField(id: "showUnconfirmedRoutes", label: "Show “New Claude chat”",
                           help: "The link for an empty Claude chat has not been confirmed to work, so it is hidden by default.",
                           kind: .toggle,
                           get: { .bool(options().showUnconfirmedRoutes) },
                           set: { v in change { $0.showUnconfirmedRoutes = v.boolValue ?? false } })]
        })
        return provider
    }

    nonisolated static func installedLine(_ availability: HandoffAvailability) -> String {
        let installed = HandoffApp.allCases.filter { availability.isAvailable($0) }.map(\.displayName)
        switch installed.count {
        case 0: return "Neither Claude nor Gemini was found on this Mac."
        case 1: return "\(installed[0]) is installed."
        default: return installed.joined(separator: " and ") + " are installed."
        }
    }
}
