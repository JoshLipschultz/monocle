import XCTest
import HandoffKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI

/// What Instant Send would hold, set by hand.
@MainActor
final class FakeHeld: HeldSubjectSource {
    var holding: HeldSubject?
}

/// Apps whose names compete with the templates' ("Summit").
@MainActor
final class FakeApps: Provider {
    let id: ProviderID = "apps"
    private let rows: [Item]
    private var engine: MatchEngine
    private var hits: [Hit] = []
    init(_ names: [String]) {
        rows = names.map { Item(id: ItemID(provider: "apps", key: $0), kind: .app, title: $0,
                                payload: .file(URL(fileURLWithPath: "/Fixtures/Applications/\($0).app"))) }
        engine = MatchEngine(config: .apps, names: names)
    }
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits { results.append(Candidate(item: rows[h.id], score: h.score)) }
    }
}

/// Prompt templates as Instant Send targets (design/WAVE6.md "prompt-templates"). Every hand-off
/// lands in `RecordingActionHost`: nothing is opened and the pasteboard is never touched.
@MainActor
final class PromptTemplateTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private let held = FakeHeld()
    private let host = RecordingActionHost()
    private let textSubject = Item(id: ItemID(provider: "instantSend", key: "hold-1"), kind: .text, title: "x")

    private static let claudeApp = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    private static let geminiApp = URL(fileURLWithPath: "/Fixtures/Applications/Gemini.app", isDirectory: true)

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-ai-templates")
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.provide(HeldSubjectSource.self, held as any HeldSubjectSource)
        AIModule.register(in: registrar, resolver: FixedAppResolver([HandoffApp.claude.bundleIdentifier: Self.claudeApp,
                                                                     HandoffApp.gemini.bundleIdentifier: Self.geminiApp]))
        registrar.startAll(host: RecordingProviderHost(storage: storage))
    }

    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private func pipeline(apps: [String] = []) -> QueryPipeline {
        let p = QueryPipeline(providers: (apps.isEmpty ? [] : [FakeApps(apps)]) + registrar.providers)
        for (kind, rank) in registrar.kindRanks { p.kindRank[kind] = rank }
        return p
    }

    private func templateRows(_ text: String) -> [Item] {
        pipeline().setQuery(text).map(\.item).filter { $0.kind == .aiTemplate }
    }

    private func send(_ row: Item, subject: Item? = nil) throws -> (Action, ActionOutcome) {
        let ctx = ActionContext(item: row, query: "", host: host)
        let action = try XCTUnwrap(registrar.actions.sendAction(subject: subject ?? textSubject, to: ctx))
        return (action, action.perform(ctx))
    }

    func testNoTemplateRowsWithoutASubject() {
        XCTAssertTrue(templateRows("sum").isEmpty)
        held.holding = .text("A long paragraph", app: "Mail")
        XCTAssertEqual(templateRows("sum").map(\.title), ["Summarise with Claude"])
        held.holding = nil
        XCTAssertTrue(templateRows("sum").isEmpty)
    }

    func testRowsMatchFromTheStartOfAWordOfTheName() {
        held.holding = .text("Error: x", app: nil)
        XCTAssertEqual(Set(templateRows("exp").map(\.title)), ["Explain with Claude", "Explain This Error with Claude"])
        XCTAssertEqual(templateRows("err").map(\.title), ["Explain This Error with Claude"])
        XCTAssertTrue(templateRows("w").isEmpty, "\"w\" inside \"Review\" or \"with Claude\" is not a template")
        XCTAssertTrue(templateRows("claude").isEmpty)
        XCTAssertTrue(pipeline().setQuery("claude sum").allSatisfy { $0.item.kind != .aiTemplate }, "never under a keyword")
    }

    func testTheShortTextRulePutsATemplateBeforeAnAppThatMerelyMatches() throws {
        held.holding = .text("A long paragraph", app: nil)
        let p = pipeline(apps: ["Summit"])
        p.subjectQueryTargets = registrar.actions.queryTargets(for: textSubject)
        let rows = p.setQuery("sum")
        XCTAssertEqual(rows.first?.item.title, "Summarise with Claude")
        XCTAssertEqual(rows.first?.pin, PinLevel.subjectQuery)
        XCTAssertTrue(rows.contains { $0.item.title == "Summit" })
    }

    func testReturnWithTextPrefillsClaudeAndIsNotLearned() throws {
        held.holding = .text("the sky is blue", app: "Notes")
        let row = try XCTUnwrap(templateRows("sum").first)
        XCTAssertEqual(row.subtitle, "Opens Claude with the prompt filled in")
        let (action, outcome) = try send(row)
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(outcome, .dismiss)
        guard case .openURL(let url)? = host.effects.last, host.effects.count == 1 else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(url.scheme, "claude")
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        XCTAssertEqual(q, "Summarise in 5 short bullets:\n\nthe sky is blue")
    }

    func testReturnWithFilesOpensCoworkAndPutsThePromptOnTheClipboard() throws {
        let report = AskAttachment(url: URL(fileURLWithPath: "/Fixtures/Report.pdf"), isFolder: false)
        held.holding = .files([report], app: "Finder")
        let rows = templateRows("sum") + templateRows("rev")
        XCTAssertEqual(rows.map(\.title), ["Summarise with Claude", "Review This Code with Claude"])
        XCTAssertTrue(rows[0].subtitle.contains("your prompt is on the clipboard"), rows[0].subtitle)
        XCTAssertTrue(templateRows("exp").isEmpty, "Explain takes text only")
        _ = try send(rows[0], subject: Item(id: ItemID(provider: "instantSend", key: "hold-2"), kind: .file, title: "Report.pdf"))
        XCTAssertEqual(host.effects.first, .copy("Summarise in 5 short bullets:"))
        guard case .openURL(let url)? = host.effects.last else { return XCTFail("\(host.effects)") }
        XCTAssertTrue(url.absoluteString.hasPrefix("claude://cowork/new"), url.absoluteString)
        XCTAssertTrue(url.absoluteString.contains("Report.pdf"), url.absoluteString)
    }

    func testAGeminiTemplateUsesTheClipboardThenANewChat() throws {
        var options = AIOptions()
        options.prompts = [PromptTemplate(name: "Shorten", template: "Make this shorter:\n\n{text}", takes: .text, assistant: .gemini)]
        registrar.settings.update { $0.setModuleSettings("AI", options) }
        held.holding = .text("words words words", app: nil)
        let row = try XCTUnwrap(templateRows("sho").first)
        XCTAssertEqual(row.title, "Shorten with Gemini")
        XCTAssertEqual(row.subtitle, "Opens a new Gemini chat \u{00B7} your prompt is on the clipboard")
        _ = try send(row)
        XCTAssertEqual(host.effects.first, .copy("Make this shorter:\n\nwords words words"))
        guard case .openURL(let url)? = host.effects.last else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(url.scheme, "googlegemini")
    }

    func testTheHeldTextTabListGetsOneActionPerTemplate() throws {
        let source = try XCTUnwrap(registrar.service(PromptTemplateSource.self))
        let forText = source.templateActions(for: .text("x", app: nil)).map(\.title)
        XCTAssertEqual(forText, ["Summarise with Claude", "Explain with Claude", "Explain This Error with Claude",
                                 "Fix Grammar with Claude", "Translate to \(PromptTemplate.language(setting: "")) with Claude",
                                 "Review This Code with Claude"])
        let forFiles = source.templateActions(for: .files([AskAttachment(url: URL(fileURLWithPath: "/Fixtures/a.swift"),
                                                                         isFolder: false)], app: "Finder")).map(\.title)
        XCTAssertEqual(forFiles, ["Summarise with Claude", "Review This Code with Claude"])
    }

    /// The Tab list draws an action's detail, not its subtitle: the honest hint must be there.
    func testTabListTemplateRowsDrawTheirHint() throws {
        let source = try XCTUnwrap(registrar.service(PromptTemplateSource.self))
        held.holding = .files([AskAttachment(url: URL(fileURLWithPath: "/Fixtures/a.swift"), isFolder: false)], app: "Finder")
        let files = source.templateActions(for: held.holding!)
        XCTAssertFalse(files.isEmpty)
        for action in files {
            XCTAssertEqual(action.detail?.text, "Opens Claude with the files \u{00B7} your prompt is on the clipboard")
        }
        held.holding = .text("x", app: nil)
        XCTAssertEqual(source.templateActions(for: held.holding!).first?.detail?.text, "Opens Claude with the prompt filled in")
    }

    func testFilesFillAppFromTheSourceApp() throws {
        var options = AIOptions()
        options.prompts = [PromptTemplate(name: "Describe", template: "These came from {app}:\n\n{text}", takes: .files)]
        registrar.settings.update { $0.setModuleSettings("AI", options) }
        held.holding = .files([AskAttachment(url: URL(fileURLWithPath: "/Fixtures/Report.pdf"), isFolder: false)], app: "Path Finder")
        let row = try XCTUnwrap(templateRows("des").first)
        _ = try send(row, subject: Item(id: ItemID(provider: "instantSend", key: "hold-2"), kind: .file, title: "Report.pdf"))
        XCTAssertEqual(host.effects.first, .copy("These came from Path Finder:"))
    }

    func testARowCanBeFoundAgainWhileTheSubjectIsHeld() throws {
        held.holding = .text("x", app: nil)
        let row = try XCTUnwrap(templateRows("fix").first)
        let ai = try XCTUnwrap(registrar.providers.first { $0.id == "ai" })
        XCTAssertEqual(ai.item(for: row.id)?.title, "Fix Grammar with Claude")
        held.holding = nil
        XCTAssertNil(ai.item(for: row.id))
    }

    func testSettingsRoundTripAndRestoreDefaults() throws {
        let fields = try XCTUnwrap(registrar.settingsPanes.first).fields()
        let table = try XCTUnwrap(fields.first { $0.id == "prompts" })
        XCTAssertEqual(table.kind, .table(columns: ["Name", "Template", "Takes", "Assistant"]))
        XCTAssertEqual(table.multilineColumns, [1])
        XCTAssertEqual(table.choiceColumns, [2: ["Text", "Files", "Both"], 3: ["Claude", "Gemini"]],
                       "Takes and Assistant are pop-up menus")
        var rows = try XCTUnwrap(table.get().arrayValue).map { ($0.arrayValue ?? []).compactMap(\.stringValue) }
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows[1], ["Explain", "Explain this simply:\n\n{text}", "Text", "Claude"])
        // Edit Explain's template and add an empty row (just added with +): the empty row is not kept.
        rows[1][1] = "Explain to a child:\n\n{text}"
        rows.append(["", "", "", ""])
        table.set(.array(rows.map { .array($0.map { .string($0) }) }))
        let stored = try XCTUnwrap(registrar.settings.settings.moduleSettings("AI", as: AIOptions.self))
        XCTAssertEqual(stored.prompts?.count, 6)
        XCTAssertEqual(stored.prompts?[1].template, "Explain to a child:\n\n{text}")
        // The next fill uses the edit.
        held.holding = .text("gravity", app: nil)
        let row = try XCTUnwrap(templateRows("explain").first { $0.title == "Explain with Claude" })
        _ = try send(row)
        guard case .openURL(let url)? = host.effects.last else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "Explain to a child:\n\ngravity")
        // Restore Defaults brings the six back.
        let restore = try XCTUnwrap(fields.first { $0.id == "restorePrompts" })
        XCTAssertNotNil(restore.confirmation)
        restore.set(.null)
        XCTAssertNil(registrar.settings.settings.moduleSettings("AI", as: AIOptions.self)?.prompts)
        XCTAssertEqual(try XCTUnwrap(table.get().arrayValue).count, 6)
        XCTAssertEqual(templateRows("explain").count, 2)
    }

    func testRowsReadLeniently() {
        XCTAssertEqual(AIModule.template(fromRow: ["Tidy", "Tidy:\n\n{text}", "both", "claude"]),
                       PromptTemplate(name: "Tidy", template: "Tidy:\n\n{text}", takes: .both, assistant: .claude))
        XCTAssertEqual(AIModule.template(fromRow: ["Tidy", "x", "Files", "gem"]),
                       PromptTemplate(name: "Tidy", template: "x", takes: .text, assistant: .gemini),
                       "Gemini has no route for files: its templates take text")
        for row in AIModule.takesChoices.map({ ["Tidy", "x", $0, "Claude"] }) {
            XCTAssertEqual(AIModule.template(fromRow: row).map(AIModule.row), row, "each menu choice round-trips")
        }
        XCTAssertEqual(AIModule.template(fromRow: ["Tidy", "x", "?", ""])?.takes, .text)
        XCTAssertEqual(AIModule.template(fromRow: ["Tidy", "x", "F", "nobody"])?.assistant, .claude)
        XCTAssertNil(AIModule.template(fromRow: ["  ", ""]))
        XCTAssertEqual(AIModule.row(PromptTemplate.defaults[0]), ["Summarise", "Summarise in 5 short bullets:\n\n{text}", "Both", "Claude"])
    }

    func testTranslateIntoFillsLang() throws {
        var options = AIOptions()
        options.translateInto = "French"
        registrar.settings.update { $0.setModuleSettings("AI", options) }
        held.holding = .text("hello", app: nil)
        let row = try XCTUnwrap(templateRows("tra").first)
        XCTAssertEqual(row.title, "Translate to French with Claude")
        _ = try send(row)
        guard case .openURL(let url)? = host.effects.last else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "Translate into French:\n\nhello")
    }

    // MARK: ⌥Return switches the assistant (Wave 6 merge: Stream A's `ActionContext.modifiers`)

    private func sendWithOption(_ row: Item, subject: Item? = nil, in registrar: ModuleRegistrar? = nil) throws -> ActionOutcome {
        let actions = (registrar ?? self.registrar).actions
        let ctx = ActionContext(item: row, query: "", host: host, modifiers: .option)
        let action = try XCTUnwrap(actions.sendAction(subject: subject ?? textSubject, to: ctx))
        return action.perform(ctx)
    }

    func testOptionReturnSendsAClaudeTemplateToGemini() throws {
        held.holding = .text("the sky is blue", app: nil)
        let row = try XCTUnwrap(templateRows("sum").first)
        XCTAssertEqual(row.title, "Summarise with Claude")
        _ = try sendWithOption(row)
        XCTAssertEqual(host.effects.first, .copy("Summarise in 5 short bullets:\n\nthe sky is blue"))
        guard case .openURL(let url)? = host.effects.last else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(url.scheme, "googlegemini", "the other assistant, by Gemini's route")
    }

    func testOptionReturnSendsAGeminiTemplateToClaude() throws {
        var options = AIOptions()
        options.prompts = [PromptTemplate(name: "Shorten", template: "Make this shorter:\n\n{text}", takes: .text, assistant: .gemini)]
        registrar.settings.update { $0.setModuleSettings("AI", options) }
        held.holding = .text("words words", app: nil)
        let row = try XCTUnwrap(templateRows("sho").first)
        _ = try sendWithOption(row)
        guard case .openURL(let url)? = host.effects.last, host.effects.count == 1 else { return XCTFail("\(host.effects)") }
        XCTAssertEqual(url.scheme, "claude")
    }

    func testOptionReturnNeverSendsFilesToGemini() throws {
        let report = AskAttachment(url: URL(fileURLWithPath: "/Fixtures/Report.pdf"), isFolder: false)
        held.holding = .files([report], app: "Finder")
        let row = try XCTUnwrap(templateRows("sum").first)
        let outcome = try sendWithOption(row, subject: Item(id: ItemID(provider: "instantSend", key: "hold-2"), kind: .file,
                                                            title: "Report.pdf"))
        XCTAssertEqual(outcome, .failed("Only Claude takes files"))
        XCTAssertTrue(host.effects.isEmpty, "nothing handed over")
    }

    func testOptionReturnNeedsTheOtherAssistantInstalled() throws {
        let other = TemporaryStorage.make("monocle-ai-templates-claude-only")
        defer { TemporaryStorage.remove(other) }
        let r = ModuleRegistrar(storage: other, settings: SettingsStore(storage: other),
                                clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        r.provide(HeldSubjectSource.self, held as any HeldSubjectSource)
        AIModule.register(in: r, resolver: FixedAppResolver([HandoffApp.claude.bundleIdentifier: Self.claudeApp]))
        r.startAll(host: RecordingProviderHost(storage: other))
        held.holding = .text("the sky is blue", app: nil)
        let p = QueryPipeline(providers: r.providers)
        let row = try XCTUnwrap(p.setQuery("sum").map(\.item).first { $0.kind == .aiTemplate })
        XCTAssertEqual(try sendWithOption(row, in: r), .failed("Gemini isn\u{2019}t installed"))
        XCTAssertTrue(host.effects.isEmpty)
    }
}
