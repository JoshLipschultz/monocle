import Foundation
import HandoffKit
import MonocleCore

extension ItemKind {
    /// "Summarise with Claude": a prompt template, offered only while Instant Send holds something.
    static let aiTemplate: ItemKind = "ai.template"
}

/// Prompt templates as Instant Send targets (design/WAVE6.md "prompt-templates"): select an error
/// message, hold the shortcut, type "exp", and Return hands Claude "Explain this error and how to
/// fix it:" with the text under it.
///
/// - **Rows** (through `AIProvider.query`): one per template that takes what is held, for an
///   installed assistant, matched by name. Never without a subject, never under a keyword.
/// - **Return** (`SubjectTargetProvider`): the filled prompt goes by the routes ask mode uses
///   (`AskHandoff.submit`): Claude with text, prefilled; Claude with files, Cowork with the
///   files and the prompt on the clipboard; Gemini, the prompt on the clipboard and a new chat.
///   Each row's line says which. Not learned: the rows exist only while something is held.
/// - **The rule for short text** (SPEC 20): the rows take the text, so "sum" puts "Summarise
///   with Claude" before an app named Summit.
/// - **The Tab list of held text** (`PromptTemplateSource`): the same hand-offs as rows of the list.
///
/// Templates are stored in `Settings.modules["AI"].prompts` and edited in Settings > Assistants.
@MainActor
final class PromptTemplateRows: SubjectTargetProvider, PromptTemplateSource {
    private struct Entry {
        var index: Int
        var template: PromptTemplate
        var item: Item
    }

    private let environment: HandoffEnvironment
    private let holding: @MainActor () -> HeldSubject?
    private let handoff: @MainActor () -> (any AskHandoff)?
    private var entries: [Entry] = []
    private var engine = MatchEngine(config: .apps)
    private var hits: [Hit] = []

    static let keyPrefix = "template:"

    init(environment: HandoffEnvironment, holding: @escaping @MainActor () -> HeldSubject?,
         handoff: @escaping @MainActor () -> (any AskHandoff)?) {
        self.environment = environment
        self.holding = holding
        self.handoff = handoff
        rebuild()
    }

    /// The templates or the installed assistants changed: the rows and their matcher are made again.
    func rebuild() {
        let options = environment.options
        let language = options.language
        entries = options.templates.enumerated().compactMap { index, template in
            let app = template.assistant
            guard environment.availability.isAvailable(app) else { return nil }
            let title = "\(template.displayName(language: language)) with \(app.displayName)"
            let item = Item(id: ItemID(provider: AIProvider.providerID, key: PromptTemplateRows.keyPrefix + String(index)),
                            kind: .aiTemplate, title: title, icon: environment.icon(for: app, fallback: "text.bubble"))
            return Entry(index: index, template: template, item: item)
        }
        // Matched on the template's name only: " with Claude" would let nearly any letters match.
        engine.build(names: entries.map { $0.template.displayName(language: language) }, priorities: [])
    }

    /// The row's line: what Return does, honestly (SPEC 21).
    static func hint(for app: HandoffApp, files: Bool) -> String {
        switch (app, files) {
        case (.claude, false): return "Opens Claude with the prompt filled in"
        case (.claude, true): return "Opens Claude with the files \u{00B7} your prompt is on the clipboard"
        case (.gemini, _): return "Opens a new Gemini chat \u{00B7} your prompt is on the clipboard"
        }
    }

    /// Whether a template is offered for what is held: it takes that kind, and its assistant can
    /// receive it (Gemini has no confirmed route for files).
    private static func offers(_ entry: Entry, for held: HeldSubject) -> Bool {
        if held.isText { return entry.template.takes.acceptsText }
        return entry.template.takes.acceptsFiles && entry.template.assistant == .claude
    }

    private func row(_ entry: Entry, for held: HeldSubject) -> Item {
        var item = entry.item
        item.subtitle = PromptTemplateRows.hint(for: entry.template.assistant, files: !held.isText)
        return item
    }

    // MARK: Rows (called from AIProvider.query, inside the keystroke)

    func append(_ query: Query, into results: inout [Candidate]) {
        // Without a subject (nearly every keystroke) this is one stored-value read.
        guard query.keyword == nil, !query.text.isEmpty, !entries.isEmpty, let held = holding() else { return }
        _ = engine.query(query.text, into: &hits)
        // Only a match from the start of a word of the name ("sum", "err", "fix"): a letter met in
        // the middle of one ("w" in "Review") is not the user asking for a template.
        let least = ScoreScale.wordStartMatch(queryLength: query.text.count)
        for h in hits where h.score >= least && entries.indices.contains(h.id)
            && PromptTemplateRows.offers(entries[h.id], for: held) {
            results.append(Candidate(item: row(entries[h.id], for: held), score: h.score))
        }
    }

    func item(for id: ItemID) -> Item? {
        guard let held = holding(), let entry = entry(for: id), PromptTemplateRows.offers(entry, for: held) else { return nil }
        return row(entry, for: held)
    }

    private func entry(for id: ItemID) -> Entry? {
        guard id.provider == AIProvider.providerID, id.key.hasPrefix(PromptTemplateRows.keyPrefix),
              let index = Int(id.key.dropFirst(PromptTemplateRows.keyPrefix.count)) else { return nil }
        return entries.first { $0.index == index }
    }

    // MARK: Handing over

    /// The request Return sends for `template` with what is held: the filled prompt, and the
    /// files as attachments (their `{text}` removed).
    func request(_ template: PromptTemplate, for held: HeldSubject) -> AskRequest {
        let assistant = AskAssistant(rawValue: template.assistant.rawValue) ?? .claude
        let language = environment.options.language
        switch held {
        case .text(let text, let app):
            return AskRequest(assistant: assistant, prompt: PromptTemplate.fill(template.template, text: text, app: app, language: language))
        case .files(let files, let app):
            let prompt = PromptTemplate.fill(template.template, text: nil, app: app, language: language)
            return AskRequest(assistant: assistant, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), attachments: files)
        }
    }

    private func send(_ entry: Entry, id: ActionID, isDefault: Bool, title: String, icon: ItemIcon) -> Action {
        let template = entry.template
        let holding = self.holding
        let handoff = self.handoff
        // The hint is both the subtitle (Return's notice line) and the row's drawn detail, so the
        // Tab list says honestly where the prompt goes (SPEC 21).
        let hint = PromptTemplateRows.hint(for: template.assistant, files: holding()?.isText == false)
        return Action(id: id, title: title, subtitle: hint, icon: icon, isDefault: isDefault, countsAsPick: false,
                      detail: ActionDetail(text: hint)) { [weak self] ctx in
            guard let self, let held = holding(), let handoff = handoff() else { return .failed("There is nothing to send") }
            var sent = template
            // ⌥Return: the same prompt to the other assistant (design/WAVE6.md "prompt-templates").
            if ctx.modifiers.contains(.option) {
                switch self.otherAssistant(for: template, held: held) {
                case .success(let other): sent.assistant = other
                case .failure(let refusal): return .failed(refusal.message)
                }
            }
            return handoff.submit(self.request(sent, for: held), host: ctx.host)
        }
    }

    /// Why ⌥Return cannot send a template to the other assistant.
    struct SwitchRefusal: Error, Equatable {
        var message: String
    }

    /// The assistant ⌥Return sends `template` to: the other one, when it is installed and can take
    /// what is held (Gemini has no confirmed route for files).
    func otherAssistant(for template: PromptTemplate, held: HeldSubject) -> Result<HandoffApp, SwitchRefusal> {
        let other: HandoffApp = template.assistant == .claude ? .gemini : .claude
        if other == .gemini, !held.isText {
            return .failure(SwitchRefusal(message: "Only Claude takes files"))
        }
        guard environment.availability.isAvailable(other) else {
            return .failure(SwitchRefusal(message: "\(other.displayName) isn\u{2019}t installed"))
        }
        return .success(other)
    }

    // MARK: SubjectTargetProvider

    func sendAction(subject: Item, to context: ActionContext) -> Action? {
        let row = context.item
        guard row.kind == .aiTemplate, let entry = entry(for: row.id) else { return nil }
        return send(entry, id: "ai.template.send", isDefault: true, title: row.title, icon: row.icon)
    }

    /// With text held, every template row takes it (SPEC 20's rule for a short abbreviation).
    func queryTargets(for subject: Item) -> (@MainActor (Item) -> Bool)? {
        guard subject.kind == .text else { return nil }
        return { $0.kind == .aiTemplate }
    }

    // MARK: PromptTemplateSource

    func templateActions(for held: HeldSubject) -> [Action] {
        entries.filter { PromptTemplateRows.offers($0, for: held) }.map { entry in
            send(entry, id: ActionID(rawValue: "ai.template:\(entry.index)"), isDefault: false, title: entry.item.title,
                 icon: entry.item.icon)
        }
    }
}
