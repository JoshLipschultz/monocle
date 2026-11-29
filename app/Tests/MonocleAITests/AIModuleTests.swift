import XCTest
import HandoffKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI

/// Nothing here opens a URL, touches the pasteboard or asks the real machine what is installed:
/// the resolver is `FixedAppResolver` and every effect lands in `RecordingActionHost`.
@MainActor
final class AIModuleTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private var provider: AIProvider!
    private var providerHost: RecordingProviderHost!
    private let host = RecordingActionHost()

    private static let claudeApp = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    private static let geminiApp = URL(fileURLWithPath: "/Fixtures/Applications/Gemini.app", isDirectory: true)
    private static let both = FixedAppResolver([HandoffApp.claude.bundleIdentifier: claudeApp,
                                                HandoffApp.gemini.bundleIdentifier: geminiApp])
    private static let claudeOnly = FixedAppResolver([HandoffApp.claude.bundleIdentifier: claudeApp])
    private static let geminiOnly = FixedAppResolver([HandoffApp.gemini.bundleIdentifier: geminiApp])

    private static let claudeAskSubtitle = "Opens Claude with your text filled in"
    private static let geminiAskSubtitle = "Copies your text and opens Gemini"

    override func tearDown() async throws {
        if let storage { TemporaryStorage.remove(storage) }
        storage = nil
        registrar = nil
        provider = nil
        providerHost = nil
    }

    private func setUpModule(_ resolver: FixedAppResolver = AIModuleTests.both, options: AIOptions? = nil) {
        storage = TemporaryStorage.make("monocle-ai")
        let settings = SettingsStore(storage: storage)
        if let options { settings.update { $0.setModuleSettings("AI", options) } }
        registrar = ModuleRegistrar(storage: storage, settings: settings,
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        provider = AIModule.register(in: registrar, resolver: resolver)
        providerHost = RecordingProviderHost(storage: storage)
        registrar.startAll(host: providerHost)
    }

    private func pipeline(with others: [any Provider] = []) -> QueryPipeline {
        let p = QueryPipeline(providers: others + registrar.providers)
        for (kind, rank) in registrar.kindRanks { p.kindRank[kind] = rank }
        return p
    }

    private func rows(_ text: String, others: [any Provider] = []) -> [Candidate] {
        let p = pipeline(with: others)
        p.setQuery(text)
        return p.results
    }

    private func actions(_ item: Item, query: String = "") -> [MonocleCore.Action] {
        registrar.actions.actions(for: item, query: query, host: host)
    }

    @discardableResult
    private func runDefault(_ item: Item, query: String = "") -> ActionOutcome? {
        guard let action = registrar.actions.defaultAction(for: item, query: query, host: host) else { return nil }
        return action.perform(ActionContext(item: item, query: query, host: host))
    }

    private func fileItem(_ path: String, kind: ItemKind) -> Item {
        Item(id: ItemID(provider: "files", key: path), kind: kind, title: (path as NSString).lastPathComponent,
             payload: .file(URL(fileURLWithPath: path, isDirectory: kind == .folder)))
    }

    // MARK: Registration

    func testRegistersProviderActionsPaneAndWritesNothing() throws {
        setUpModule()
        XCTAssertTrue(AIModule.isImplemented)
        XCTAssertEqual(registrar.registeredModules, [])  // registered through the test overload, not by name
        XCTAssertEqual(registrar.providers.map(\.id), ["ai"])
        XCTAssertEqual(registrar.kindRanks[.aiCommand], 4)
        XCTAssertEqual(registrar.kindRanks[.aiPrompt], 7)
        XCTAssertNil(registrar.ranker)
        XCTAssertEqual(registrar.settingsPanes.map(\.title), ["Assistants"])
        XCTAssertEqual(provider.keywords.map(\.prefix), ["ask", "claude", "gemini"])
        XCTAssertTrue(provider.keywords.allSatisfy { $0.requiresSpace && !$0.exclusive })
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [])
        XCTAssertEqual(host.effects, [])
    }

    // MARK: Ask rows

    func testQuestionGetsBothAskRowsAsFallbacks() {
        setUpModule()
        let found = rows("why is the sky blue?")
        XCTAssertEqual(found.map(\.item.title), ["Ask Claude: why is the sky blue?", "Ask Gemini: why is the sky blue?"])
        XCTAssertEqual(found.map(\.item.subtitle), [Self.claudeAskSubtitle, Self.geminiAskSubtitle])
        XCTAssertTrue(found.allSatisfy { $0.pin == PinLevel.fallback && $0.item.kind == .aiPrompt })
        XCTAssertEqual(found.map(\.item.id.key), ["handoff.claude.ask", "handoff.gemini.ask"])
        XCTAssertEqual(found[0].item.icon, .fileIcon(path: "/Fixtures/Applications/Claude.app"))
        XCTAssertEqual(found[1].item.icon, .fileIcon(path: "/Fixtures/Applications/Gemini.app"))
    }

    func testPlainTextNeedsThreeWordsOrAQuestionMark() {
        setUpModule()
        XCTAssertEqual(rows("safari").count, 0)
        XCTAssertEqual(rows("two words").count, 0)
        XCTAssertEqual(rows("three whole words").map(\.item.title),
                       ["Ask Claude: three whole words", "Ask Gemini: three whole words"])
        XCTAssertEqual(rows("  padded   three   words  ").map(\.item.payload.text), ["padded   three   words", "padded   three   words"])
        XCTAssertEqual(rows("sky?").map(\.item.title), ["Ask Claude: sky?", "Ask Gemini: sky?"])
        XCTAssertEqual(rows("?").count, 0, "a lone question mark is not a prompt")
        XCTAssertEqual(rows("").count, 0)
        XCTAssertEqual(rows("   ").count, 0)
        XCTAssertFalse(AIProvider.readsLikeAQuestion("~/Documents/My Plans 2026/"))
        XCTAssertFalse(AIProvider.readsLikeAQuestion("/Volumes/a b c"))
        XCTAssertFalse(AIProvider.readsLikeAQuestion("=1 + 2 + 3"))
    }

    func testAskRowsRankBelowRealResults() {
        setUpModule()
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["What Is New", "Notes"])
        let found = rows("what is new", others: [apps])
        XCTAssertEqual(found.map(\.item.title), ["What Is New", "Ask Claude: what is new", "Ask Gemini: what is new"])
    }

    func testKeywords() {
        setUpModule()
        XCTAssertEqual(rows("ask rust").map(\.item.title), ["Ask Claude: rust", "Ask Gemini: rust"])
        XCTAssertEqual(rows("ask rust").map(\.item.payload.text), ["rust", "rust"], "the keyword is not part of the prompt")
        XCTAssertEqual(rows("claude rust").map(\.item.title), ["Ask Claude: rust"])
        XCTAssertEqual(rows("gemini rust").map(\.item.title), ["Ask Gemini: rust"])
        XCTAssertEqual(rows("ASK rust").map(\.item.title), ["Ask Claude: rust", "Ask Gemini: rust"])
        XCTAssertEqual(rows("ask ").count, 0)
        XCTAssertEqual(rows("ask").count, 0)
        XCTAssertEqual(rows("claude").count, 0)
        XCTAssertTrue(rows("ask rust").allSatisfy { $0.pin == PinLevel.fallback })
    }

    func testKeywordRowsStayBelowAnAppOfThatName() {
        setUpModule()
        let apps = FixtureProvider(id: "apps", kind: .app, names: ["Claude Code", "Calendar"])
        XCTAssertEqual(rows("claude co", others: [apps]).map(\.item.title), ["Claude Code", "Ask Claude: co"])
    }

    func testKeywordRowsComeBeforePlainFallbacks() {
        setUpModule()
        let keyword = rows("ask one two three")
        let plain = rows("one two three")
        XCTAssertGreaterThan(keyword[0].score, plain[0].score)
    }

    func testOnlyInstalledAssistantsAreOffered() {
        setUpModule(Self.claudeOnly)
        XCTAssertEqual(rows("why is the sky blue?").map(\.item.title), ["Ask Claude: why is the sky blue?"])
        XCTAssertEqual(rows("gemini rust").count, 0)
        XCTAssertEqual(rows("new gemini").count, 0)
    }

    func testNothingWithoutEitherAssistant() {
        setUpModule(FixedAppResolver())
        XCTAssertEqual(rows("why is the sky blue?").count, 0)
        XCTAssertEqual(rows("ask rust").count, 0)
        XCTAssertEqual(rows("new chat").count, 0)
        XCTAssertEqual(actions(fileItem("/Fixtures/Work", kind: .folder)).count, 0)
    }

    func testDefaultAssistantComesFirstAndFallbackCanBeSwitchedOff() {
        var options = AIOptions()
        options.defaultAssistant = "gemini"
        setUpModule(options: options)
        XCTAssertEqual(rows("why is the sky blue?").map(\.item.id.key), ["handoff.gemini.ask", "handoff.claude.ask"])

        registrar.settings.update { s in
            var o = AIOptions()
            o.askFallback = false
            s.setModuleSettings("AI", o)
        }
        XCTAssertEqual(rows("why is the sky blue?").count, 0)
        XCTAssertEqual(rows("ask why is the sky blue?").map(\.item.id.key), ["handoff.claude.ask", "handoff.gemini.ask"],
                       "the keyword works with the fallback off")
    }

    func testReturnOnAskClaudeOpensThePrefilledChatURL() throws {
        setUpModule()
        let row = try XCTUnwrap(rows("why is the sky blue?").first).item
        XCTAssertEqual(runDefault(row, query: "why is the sky blue?"), .dismiss)
        XCTAssertEqual(host.effects.count, 1)
        guard case .openURL(let url) = host.effects[0] else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F")
    }

    func testClaudePromptIsStrictlyEncoded() throws {
        setUpModule()
        let row = try XCTUnwrap(rows("claude a b&c=d + é/#?").first).item
        XCTAssertEqual(row.payload.text, "a b&c=d + é/#?")
        runDefault(row)
        guard case .openURL(let url)? = host.effects.first else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new?q=a%20b%26c%3Dd%20%2B%20%C3%A9%2F%23%3F")
    }

    func testReturnOnAskGeminiCopiesThenOpensANewChat() throws {
        setUpModule()
        let row = try XCTUnwrap(rows("why is the sky blue?").last).item
        XCTAssertEqual(row.title, "Ask Gemini: why is the sky blue?")
        XCTAssertEqual(runDefault(row), .dismiss)
        XCTAssertEqual(host.effects, [.copy("why is the sky blue?"), .openURL(URL(string: "googlegemini://newchat")!)])
        guard case .openURL(let url) = host.effects[1] else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "googlegemini://newchat", "none of the prompt is in the URL")
    }

    func testAskRowActionList() throws {
        setUpModule()
        let row = try XCTUnwrap(rows("ask rust").first).item
        let list = actions(row)
        XCTAssertEqual(list.map(\.title), ["Ask Claude", "Copy Prompt"])
        XCTAssertEqual(list.map(\.isDefault), [true, false])
        XCTAssertEqual(list[0].subtitle, Self.claudeAskSubtitle)
        XCTAssertEqual(list[1].perform(ActionContext(item: row, query: "ask rust", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.copy("rust")])
        XCTAssertFalse(list[1].countsAsPick)
    }

    func testLongPromptSaysItWillBeCutAndIsCut() throws {
        setUpModule()
        let long = "tell me " + String(repeating: "a", count: 14_100)
        let row = try XCTUnwrap(rows("ask " + long).first).item
        XCTAssertEqual(row.subtitle, "Opens Claude with the first 14,000 characters filled in")
        XCTAssertEqual(row.title.count, "Ask Claude: ".count + AIProvider.titlePromptLimit + 1)
        XCTAssertTrue(row.title.hasSuffix("…"))
        XCTAssertEqual(runDefault(row), .dismiss)
        guard case .openURL(let url)? = host.effects.first else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new?q=tell%20me%20" + String(repeating: "a", count: 14_000 - 8))

        // Gemini's text goes over the clipboard and is never shortened.
        host.effects = []
        let gemini = try XCTUnwrap(rows("gemini " + long).first).item
        XCTAssertEqual(gemini.subtitle, Self.geminiAskSubtitle)
        runDefault(gemini)
        XCTAssertEqual(host.effects, [.copy(long), .openURL(URL(string: "googlegemini://newchat")!)])
    }

    func testTitleIsOneLine() {
        XCTAssertEqual(AIProvider.titlePrompt("a\nb\t\tc"), "a b c")
    }

    func testAskItemIDsAreStableAcrossTexts() {
        setUpModule()
        XCTAssertEqual(rows("ask one").map(\.item.id), rows("what about this one?").map(\.item.id))
    }

    // MARK: Command rows

    func testNewChatCommands() {
        setUpModule()
        XCTAssertEqual(rows("new").map(\.item.title), ["New Gemini Chat", "New Temporary Gemini Chat"])
        XCTAssertEqual(rows("new").map(\.item.subtitle), ["Opens a new, empty chat in Gemini", "Opens a temporary chat in Gemini"])
        XCTAssertTrue(rows("new").allSatisfy { $0.item.kind == .aiCommand && $0.pin == PinLevel.none })
        XCTAssertEqual(rows("temp").map(\.item.title), ["New Temporary Gemini Chat"])
        XCTAssertEqual(rows("gemini chat").map(\.item.title),
                       ["New Gemini Chat", "New Temporary Gemini Chat", "Ask Gemini: chat"],
                       "typing the assistant's name still finds its commands, above the ask row")
        XCTAssertEqual(rows("").count, 0)
    }

    func testNewClaudeChatIsHiddenUntilUnconfirmedRoutesAreOn() throws {
        setUpModule()
        XCTAssertFalse(rows("new claude").contains { $0.item.title == "New Claude Chat" })
        XCTAssertFalse(HandoffCapabilities.capability(for: .claudeNewBlankChat).isOfferable)

        registrar.settings.update { s in
            var o = AIOptions()
            o.showUnconfirmedRoutes = true
            s.setModuleSettings("AI", o)
        }
        XCTAssertEqual(providerHost.indexChanges, ["ai"], "the provider says its rows changed")
        let row = try XCTUnwrap(rows("new claude").first).item
        XCTAssertEqual(row.title, "New Claude Chat")
        XCTAssertEqual(row.subtitle, "Opens a new, empty chat in Claude")
        XCTAssertEqual(runDefault(row), .dismiss)
        guard case .openURL(let url)? = host.effects.first else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new")
    }

    func testReturnOnGeminiCommandsOpensTheirURLs() throws {
        setUpModule(Self.geminiOnly)
        let found = rows("new")
        XCTAssertEqual(found.map(\.item.id.key), ["handoff.gemini.newchat", "handoff.gemini.tempchat"])
        for row in found { XCTAssertEqual(runDefault(row.item), .dismiss) }
        let urls = host.effects.map { effect -> String in
            if case .openURL(let url) = effect { return url.absoluteString }
            return "not a URL"
        }
        XCTAssertEqual(urls, ["googlegemini://newchat", "googlegemini://newtempchat"])
        XCTAssertEqual(actions(found[0].item).map(\.title), ["New Gemini Chat"])
        XCTAssertEqual(provider.item(for: found[1].item.id), found[1].item)
    }

    func testCommandsAppearWhenAnAssistantIsInstalledLater() {
        final class Box: @unchecked Sendable { var apps: [String: URL] = [:] }
        struct Late: HandoffAppResolver {
            let box: Box
            func applicationURL(bundleIdentifier: String) -> URL? { box.apps[bundleIdentifier] }
        }
        let box = Box()
        storage = TemporaryStorage.make("monocle-ai")
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                    clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        provider = AIModule.register(in: registrar, resolver: Late(box: box))
        providerHost = RecordingProviderHost(storage: storage)
        registrar.startAll(host: providerHost)
        XCTAssertEqual(rows("new").count, 0)
        box.apps[HandoffApp.gemini.bundleIdentifier] = Self.geminiApp
        XCTAssertEqual(rows("new").count, 0, "the keystroke path never asks the machine")
        registrar.reindexAll()
        XCTAssertEqual(rows("new").map(\.item.title), ["New Gemini Chat", "New Temporary Gemini Chat"])
        XCTAssertEqual(providerHost.indexChanges, ["ai"])
    }

    // MARK: File and folder actions

    func testSendFileToClaude() throws {
        setUpModule()
        let item = fileItem("/Fixtures/Notes/plan & budget.txt", kind: .file)
        let list = actions(item)
        XCTAssertEqual(list.map(\.title), ["Send to Claude"])
        XCTAssertEqual(list.map(\.subtitle), ["Hands the selection to a new Cowork task in Claude"])
        XCTAssertFalse(list[0].isDefault, "MonocleActions owns .file: Return keeps opening it")
        XCTAssertEqual(list[0].perform(ActionContext(item: item, query: "plan", host: host)), .dismiss)
        guard case .openURL(let url)? = host.effects.first, host.effects.count == 1 else { return XCTFail("expected one openURL") }
        XCTAssertEqual(url.absoluteString, "claude://cowork/new?file=%2FFixtures%2FNotes%2Fplan%20%26%20budget.txt")
    }

    func testFolderGetsSendAndClaudeCode() throws {
        setUpModule()
        let item = fileItem("/Fixtures/dev/My Project", kind: .folder)
        let list = actions(item)
        XCTAssertEqual(list.map(\.title), ["Send to Claude", "Open in Claude Code"])
        XCTAssertEqual(list.map(\.id.rawValue), ["handoff.claude.send", "handoff.claude.code"])
        XCTAssertEqual(list[1].subtitle, "Starts a new Code session on this folder in Claude")
        XCTAssertTrue(list.allSatisfy { !$0.isDefault })
        for action in list { XCTAssertEqual(action.perform(ActionContext(item: item, query: "", host: host)), .dismiss) }
        let urls = host.effects.map { effect -> String in
            if case .openURL(let url) = effect { return url.absoluteString }
            return "not a URL"
        }
        XCTAssertEqual(urls, ["claude://cowork/new?folder=%2FFixtures%2Fdev%2FMy%20Project",
                              "claude://code/new?folder=%2FFixtures%2Fdev%2FMy%20Project"])
    }

    func testFileActionsNeedClaudeAndAFile() {
        setUpModule(Self.geminiOnly)
        XCTAssertEqual(actions(fileItem("/Fixtures/a.txt", kind: .file)).count, 0, "Gemini has no confirmed file route")
        XCTAssertEqual(actions(fileItem("/Fixtures/dev", kind: .folder)).count, 0)
    }

    func testFileActionsSitAfterTheOwnersDefault() {
        setUpModule()
        registrar.add(actions: ClosureActionProvider { _, _ in
            [MonocleCore.Action(id: .open, title: "Open", isDefault: true) { _ in .dismiss }]
        }, for: [.file, .folder])
        let item = fileItem("/Fixtures/dev", kind: .folder)
        XCTAssertEqual(actions(item).map(\.title), ["Open", "Send to Claude", "Open in Claude Code"])
        XCTAssertEqual(registrar.actions.defaultAction(for: item, query: "", host: host)?.id, .open)
        let noPayload = Item(id: ItemID(provider: "files", key: "x"), kind: .file, title: "x")
        XCTAssertEqual(actions(noPayload).map(\.title), ["Open"])
    }

    // MARK: Settings

    func testSettingsPane() throws {
        setUpModule(Self.claudeOnly)
        let fields = try XCTUnwrap(registrar.settingsPanes.first).fields()
        // No switch for the unconfirmed "New Claude Chat" link: the key stays in settings.json only.
        // ASK HOOK: + Clear Recent Prompts…; wave 6: + the Prompts table, its language and Restore.
        XCTAssertEqual(fields.map(\.id), ["installed", "defaultAssistant", "askFallback", "recentPrompts",
                                          "prompts", "translateInto", "restorePrompts"])
        XCTAssertEqual(fields.map(\.label), ["Apps", "Default assistant", "Offer Ask Claude and Ask Gemini", "Recent prompts",
                                             "Prompts", "Translate into", "Built-in prompts"])
        XCTAssertEqual(fields[0].get(), .string("Claude"))
        XCTAssertEqual(fields[1].kind, .choice(["Claude", "Gemini"]))
        XCTAssertEqual(fields[1].get(), .string("Claude"))
        fields[1].set(.string("Gemini"))
        fields[2].set(.bool(false))
        let stored = try XCTUnwrap(registrar.settings.settings.moduleSettings("AI", as: AIOptions.self))
        XCTAssertEqual(stored.defaultAssistant, "gemini")
        XCTAssertFalse(stored.askFallback)
        XCTAssertFalse(stored.showUnconfirmedRoutes)
        fields[1].set(.string("Someone else"))
        XCTAssertEqual(fields[1].get(), .string("Gemini"), "an unknown choice is ignored")
        XCTAssertEqual(AIModule.installedLine(.all), "Claude and Gemini")
        XCTAssertEqual(AIModule.installedLine(.none), "Neither Claude nor Gemini is installed")
        // A fragment loses the kit's full stop; two sentences keep theirs.
        XCTAssertEqual(AIText.subtitle("Opens a temporary chat in Gemini."), "Opens a temporary chat in Gemini")
        XCTAssertEqual(AIText.subtitle("Opens a new chat with your text filled in. Press Return in Claude to send it."),
                       "Opens a new chat with your text filled in. Press Return in Claude to send it.")
    }

    func testOptionsDecodeTolerantly() throws {
        let decoded = try JSONDecoder().decode(AIOptions.self, from: Data(#"{"defaultAssistant":"hal","askFallback":"yes"}"#.utf8))
        XCTAssertEqual(decoded, AIOptions())
    }

    // MARK: Honesty

    func testOnlyOfferableRoutesAreEverShown() {
        var options = AIOptions()
        options.showUnconfirmedRoutes = false
        setUpModule(options: options)
        let shown = Set((rows("why is the sky blue?") + rows("new") + rows("chat")).map(\.item.id.key))
            .union(actions(fileItem("/Fixtures/dev", kind: .folder)).map(\.id.rawValue))
        for id in shown {
            let action = HandoffCatalog.allActions.first { $0.id == id }
            XCTAssertNotNil(action, id)
            if let action { XCTAssertTrue(HandoffCapabilities.capability(for: action.route).isOfferable, id) }
        }
        XCTAssertEqual(shown.count, 6)
    }
}
