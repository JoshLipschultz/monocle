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
/// - prompt templates ("Summarise with Claude") as Instant Send targets while something is held
///   (PromptTemplates.swift), edited in the pane's Prompts table;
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
        // Prompt templates (PromptTemplates.swift): rows and Tab-list rows while Instant Send holds
        // something, handed over through ask mode's routes. The held subject is looked up when
        // asked: Instant Send registers before this module, its service is there by then.
        let templates = PromptTemplateRows(environment: environment,
                                           holding: { [weak registrar] in registrar?.service(HeldSubjectSource.self)?.holding },
                                           handoff: { [weak registrar] in registrar?.service(AskHandoff.self) })
        provider.templates = templates
        registrar.add(subjectTargets: templates)
        registrar.provide(PromptTemplateSource.self, templates as any PromptTemplateSource)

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
             askField] + promptFields(options: options, change: change)  // ASK HOOK: Clear Recent Prompts…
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

// MARK: The Prompts table (design/WAVE6.md "prompt-templates")

extension AIModule {
    static let promptColumns = ["Name", "Template", "Takes", "Assistant"]

    /// A template as a row of the table: Takes and Assistant spelled as their menus would be.
    nonisolated static func row(_ t: PromptTemplate) -> [String] {
        [t.name, t.template, t.takes.rawValue.capitalized, t.assistant.displayName]
    }

    /// The Takes column's choices, as `row` spells them.
    nonisolated static let takesChoices = PromptTemplate.Takes.allCases.map { $0.rawValue.capitalized }

    /// A row of the table read back; nil for a row with neither a name nor a template (one just
    /// added). The table's menus give Takes and Assistant as `row` spells them; settings.json
    /// edited by hand is read leniently ("files", "gem"), anything else meaning Text and Claude.
    /// Gemini has no route for files, so a Gemini template takes text whatever the row says.
    nonisolated static func template(fromRow cells: [String]) -> PromptTemplate? {
        func cell(_ i: Int) -> String { i < cells.count ? cells[i].trimmingCharacters(in: .whitespaces) : "" }
        // The template cell as typed: its line breaks are the prompt's own, so it is not trimmed.
        let name = cell(0), template = cells.count > 1 ? cells[1] : ""
        guard !name.isEmpty || !template.isEmpty else { return nil }
        let takes = PromptTemplate.Takes.allCases.first { !cell(2).isEmpty && $0.rawValue.hasPrefix(cell(2).lowercased()) } ?? .text
        let app = HandoffApp.allCases.first { !cell(3).isEmpty && $0.rawValue.hasPrefix(cell(3).lowercased()) } ?? .claude
        return PromptTemplate(name: name.isEmpty ? "Untitled" : name, template: template,
                              takes: app == .claude ? takes : .text, assistant: app)
    }

    /// The table, the language `{lang}` stands for, and Restore Defaults.
    @MainActor
    static func promptFields(options: @escaping @MainActor () -> AIOptions,
                             change: @escaping @MainActor ((inout AIOptions) -> Void) -> Void) -> [SettingsField] {
        [SettingsField(id: "prompts", label: "Prompts",
                       help: "Offered while text or files are held. {text} is the selection, {app} the app it came from, {lang} the language below. Gemini prompts take text only.",
                       kind: .table(columns: promptColumns), multilineColumns: [1],
                       choiceColumns: [2: takesChoices, 3: HandoffApp.allCases.map(\.displayName)],
                       get: { .array(options().templates.map { .array(row($0).map { .string($0) }) }) },
                       set: { value in
                           let rows = (value.arrayValue ?? []).map { ($0.arrayValue ?? []).map { $0.stringValue ?? "" } }
                           let edited = rows.compactMap(template(fromRow:))
                           change { $0.prompts = edited == PromptTemplate.defaults ? nil : edited }
                       }),
         SettingsField(id: "translateInto", label: "Translate into",
                       help: "What {lang} means in a template.",
                       kind: .text(placeholder: PromptTemplate.language(setting: "")),
                       get: { .string(options().translateInto) },
                       set: { v in change { $0.translateInto = v.stringValue ?? "" } }),
         SettingsField(id: "restorePrompts", label: "Built-in prompts", kind: .button(title: "Restore Defaults\u{2026}"),
                       confirmation: SettingsConfirmation(message: "Restore the built-in prompts?",
                                                          detail: "Your edits to the prompts are replaced by the six built-in ones.",
                                                          button: "Restore"),
                       get: { .null }, set: { _ in change { $0.prompts = nil } })]
    }
}
