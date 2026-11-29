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
///   in the fallback tier, and the command rows "New Gemini Chat", "New Temporary Gemini Chat"
///   and, only when unconfirmed routes are switched on in settings.json, "New Claude Chat"
///   (`ItemKind("ai.command")`);
/// - the default action of those two kinds;
/// - a settings pane ("Assistants") over `Settings.modules["AI"]`.
///
/// Side effects are `context.host.openURL(...)` and, for Gemini text, `copyToPasteboard` first
/// (HandoffKit's two-step plan: no way to pass Gemini a prompt by URL is confirmed). Which
/// assistants are installed is a read-only Launch Services lookup (`WorkspaceAppResolver`), made
/// at start, on Rescan Now and at most once a minute when an action list opens; nothing is launched.
///
/// SPEC 15's ask mode is drawn by the launcher (MonocleUI/AskMode.swift); this module publishes its
/// hand-off as `AskHandoff` (AskHandoffService.swift) and adds "Ask Claude about this" (ASK HOOK).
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
        let provider = AIProvider(environment: environment, readsAsMaths: { [weak registrar] text in
            registrar?.service(MathsDetecting.self)?.readsAsMaths(text) ?? false
        })
        environment.onChange = { [weak provider] in provider?.environmentDidChange() }
        settings.observe { [weak environment] _, new in
            environment?.setOptions(new.moduleSettings(moduleName, as: AIOptions.self) ?? AIOptions())
        }

        registrar.add(provider: provider)
        registrar.setKindRank(commandKindRank, for: .aiCommand)
        registrar.setKindRank(promptKindRank, for: .aiPrompt)
        registrar.add(actions: AIRowActions(environment: environment, provider: provider), for: [.aiPrompt, .aiCommand])
        registrar.add(actions: FileHandoffActions(environment: environment), for: [.file, .folder, .project])
        let askField = registerAsk(in: registrar, environment: environment)  // ASK HOOK (AskHandoffService.swift)

        let names = HandoffApp.allCases.map(\.displayName)
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Assistants", symbol: "bubble.left.and.text.bubble.right") {
            [SettingsField(id: "installed", label: "Apps", kind: .info,
                           get: { .string(installedLine(environment.availability)) }),
             SettingsField(id: "defaultAssistant", label: "Default assistant",
                           help: "Listed first when both are offered.",
                           kind: .choice(names),
                           get: { .string(options().defaultApp.displayName) },
                           set: { v in
                               guard let app = HandoffApp.allCases.first(where: { $0.displayName == v.stringValue }) else { return }
                               change { $0.defaultAssistant = app.rawValue }
                           }),
             SettingsField(id: "askFallback", label: "Offer Ask Claude and Ask Gemini",
                           help: "Shown under the results for a question: three or more words, or text ending in a question mark. The keywords ask, claude and gemini always work.",
                           kind: .toggle,
                           get: { .bool(options().askFallback) },
                           set: { v in change { $0.askFallback = v.boolValue ?? true } }),
             askField]  // ASK HOOK: Clear Recent Prompts…
            // `showUnconfirmedRoutes` ("New Claude Chat", whose link is not confirmed to work) has no
            // control here: a setting that says it may not work is not one to ship. The key stays in
            // settings.json (`modules.AI.showUnconfirmedRoutes`) for whoever wants to try the link.
        })
        return provider
    }

    /// Which of the two apps are on this Mac, as the value next to the label "Apps".
    nonisolated static func installedLine(_ availability: HandoffAvailability) -> String {
        let installed = HandoffApp.allCases.filter { availability.isAvailable($0) }.map(\.displayName)
        switch installed.count {
        case 0: return "Neither Claude nor Gemini is installed"
        case 1: return installed[0]
        default: return installed.joined(separator: " and ")
        }
    }
}

/// The module's wording where it differs from the kit's.
enum AIText {
    /// Command rows are Title Case, like every other command in the list ("Lock Screen",
    /// "Hide Others"); the kit writes them in sentence case.
    private static let titles: [String: String] = [
        "handoff.claude.newchat": "New Claude Chat",
        "handoff.gemini.newchat": "New Gemini Chat",
        "handoff.gemini.tempchat": "New Temporary Gemini Chat",
    ]

    static func title(for action: HandoffAction) -> String { titles[action.id] ?? action.title }

    /// The app's rule for subtitles (MODULE_GUIDE, "Wording"): a fragment has no full stop; two
    /// sentences keep theirs. The kit ends every line with one.
    static func subtitle(_ text: String) -> String {
        guard text.hasSuffix("."), !text.dropLast().contains(". ") else { return text }
        return String(text.dropLast())
    }

    /// The ask rows' lines, one clause each (DESIGN 9). The kit's are two sentences that nearly
    /// fill the row; what to press next is the assistant's own business once it is in front.
    private static let subtitles: [String: String] = [
        "handoff.claude.ask": "Opens Claude with your text filled in",
        "handoff.gemini.ask": "Copies your text and opens Gemini",
    ]

    static func subtitle(for action: HandoffAction) -> String {
        subtitles[action.id] ?? subtitle(action.subtitle)
    }
}
