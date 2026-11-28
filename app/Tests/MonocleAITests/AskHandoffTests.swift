import XCTest
import HandoffKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI

/// Ask mode's hand-off (`AskHandoffService`): every submit plan as exact strings in a
/// `RecordingActionHost` (nothing is opened, the real pasteboard is never touched), the "Ask Claude
/// about this" Tab action, and the recent prompts' Clear button.
@MainActor
final class AskHandoffTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private let host = RecordingActionHost()

    private static let claudeApp = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    private static let geminiApp = URL(fileURLWithPath: "/Fixtures/Applications/Gemini.app", isDirectory: true)
    private static let both = FixedAppResolver([HandoffApp.claude.bundleIdentifier: claudeApp,
                                                HandoffApp.gemini.bundleIdentifier: geminiApp])

    override func tearDown() async throws {
        if let storage { TemporaryStorage.remove(storage) }
        storage = nil
        registrar = nil
    }

    private func service(_ resolver: FixedAppResolver = AskHandoffTests.both, defaultAssistant: String? = nil) throws -> any AskHandoff {
        storage = TemporaryStorage.make("monocle-ask")
        let settings = SettingsStore(storage: storage)
        if let defaultAssistant {
            var o = AIOptions()
            o.defaultAssistant = defaultAssistant
            settings.update { $0.setModuleSettings("AI", o) }
        }
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        AIModule.register(in: registrar, resolver: resolver)
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        return try XCTUnwrap(registrar.service(AskHandoff.self))
    }

    private let report = AskAttachment(url: URL(fileURLWithPath: "/Fixtures/Docs/Q3 Report.pdf"), isFolder: false)
    private let notes = AskAttachment(url: URL(fileURLWithPath: "/Fixtures/Docs/Notes & Ideas"), isFolder: true)

    func testPublishedWithAvailabilityAndAppBundles() throws {
        let s = try service(FixedAppResolver([HandoffApp.claude.bundleIdentifier: AskHandoffTests.claudeApp]))
        XCTAssertTrue(s.isAvailable(.claude))
        XCTAssertFalse(s.isAvailable(.gemini))
        XCTAssertEqual(s.applicationURL(for: .claude)?.path, "/Fixtures/Applications/Claude.app")
        XCTAssertNil(s.applicationURL(for: .gemini))
        XCTAssertEqual(s.defaultAssistant, .claude)
        XCTAssertEqual(try service(defaultAssistant: "gemini").defaultAssistant, .gemini)
    }

    /// Integrator (review): the limit the hint quotes is the kit's own, for Claude only.
    func testThePrefillLimitIsTheKitsForClaudeAndNoneForGemini() throws {
        let s = try service()
        XCTAssertEqual(s.prefillLimit(for: .claude), HandoffLimits.default.maxTextLength)
        XCTAssertEqual(s.prefillLimit(for: .claude), 14_000)
        XCTAssertNil(s.prefillLimit(for: .gemini), "Gemini's prompt goes on the clipboard, which is never cut")
    }

    func testClaudeTextIsThePrefilledChat() throws {
        let s = try service()
        XCTAssertEqual(s.submit(AskRequest(assistant: .claude, prompt: "why is the sky blue? a&b"), host: host), .dismiss)
        XCTAssertEqual(host.effects, [.openURL(URL(string: "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F%20a%26b")!)])
        guard case .openURL(let url) = host.effects[0] else { return XCTFail() }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F%20a%26b")
    }

    func testClaudeMultiLinePromptKeepsItsLineBreaks() throws {
        let s = try service()
        XCTAssertEqual(s.submit(AskRequest(assistant: .claude, prompt: "one\ntwo"), host: host), .dismiss)
        guard case .openURL(let url)? = host.effects.first else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString, "claude://claude.ai/new?q=one%0Atwo")
    }

    func testClaudeFilesGoByTheCoworkRouteWithThePromptOnTheClipboard() throws {
        let s = try service()
        let request = AskRequest(assistant: .claude, prompt: "Summarise the findings", attachments: [report, notes])
        XCTAssertEqual(s.submit(request, host: host), .dismiss)
        XCTAssertEqual(host.effects.count, 2)
        XCTAssertEqual(host.effects[0], .copy("Summarise the findings"), "the text first: no route carries it with files")
        guard case .openURL(let url) = host.effects[1] else { return XCTFail("expected openURL") }
        XCTAssertEqual(url.absoluteString,
                       "claude://cowork/new?file=%2FFixtures%2FDocs%2FQ3%20Report.pdf&folder=%2FFixtures%2FDocs%2FNotes%20%26%20Ideas")
    }

    func testClaudeFilesWithoutTextLeaveTheClipboardAlone() throws {
        let s = try service()
        XCTAssertEqual(s.submit(AskRequest(assistant: .claude, prompt: "", attachments: [report]), host: host), .dismiss)
        XCTAssertEqual(host.effects.map { if case .openURL(let u) = $0 { return u.absoluteString } else { return "\($0)" } },
                       ["claude://cowork/new?file=%2FFixtures%2FDocs%2FQ3%20Report.pdf"])
    }

    func testGeminiTextIsTheKitsTwoStepPlan() throws {
        let s = try service()
        XCTAssertEqual(s.submit(AskRequest(assistant: .gemini, prompt: "why is the sky blue?"), host: host), .dismiss)
        XCTAssertEqual(host.effects, [.copy("why is the sky blue?"), .openURL(URL(string: "googlegemini://newchat")!)])
    }

    func testGeminiFilesAndMissingAppsAreRefusedWithoutSideEffects() throws {
        let s = try service(FixedAppResolver([HandoffApp.gemini.bundleIdentifier: AskHandoffTests.geminiApp]))
        XCTAssertEqual(s.submit(AskRequest(assistant: .gemini, prompt: "x", attachments: [report]), host: host),
                       .failed("Gemini can’t take files from Monocle yet"))
        XCTAssertEqual(s.submit(AskRequest(assistant: .claude, prompt: "x"), host: host), .failed("Claude is not installed"))
        XCTAssertEqual(s.submit(AskRequest(assistant: .gemini, prompt: " "), host: host),
                       .failed("There is no text to send to Gemini"))
        XCTAssertEqual(host.effects, [])
    }

    func testARelativePathIsRefusedBeforeTheClipboardIsTouched() throws {
        let s = try service()
        let bad = AskAttachment(url: URL(string: "file:relative.txt")!, isFolder: false)
        let outcome = s.submit(AskRequest(assistant: .claude, prompt: "x", attachments: [bad]), host: host)
        if case .failed = outcome {} else { XCTFail("expected a refusal, got \(outcome)") }
        XCTAssertEqual(host.effects, [])
    }

    // MARK: Ask Claude about this

    func testAskAboutThisAppearsOnlyWithAListeningLauncher() throws {
        let s = try service()
        let file = Item(id: ItemID(provider: "files", key: "r"), kind: .file, title: "Q3 Report.pdf", payload: .file(report.url))
        let titles = { self.registrar.actions.actions(for: file, query: "", host: self.host).map(\.title) }
        XCTAssertFalse(titles().contains("Ask Claude about this"))

        var entered: [(AskAssistant, AskAttachment)] = []
        s.onAskAbout = { a, att in entered.append((a, att)); return true }
        let list = registrar.actions.actions(for: file, query: "", host: host)
        let action = try XCTUnwrap(list.first { $0.title == "Ask Claude about this" })
        XCTAssertFalse(action.isDefault)
        XCTAssertFalse(action.countsAsPick)
        XCTAssertEqual(action.perform(ActionContext(item: file, query: "", host: host)), .keepOpen)
        XCTAssertEqual(entered.map(\.0), [.claude])
        XCTAssertEqual(entered.map(\.1), [report])
        XCTAssertEqual(host.effects, [], "entering ask mode hands nothing over")

        let folder = Item(id: ItemID(provider: "files", key: "n"), kind: .folder, title: "Notes", payload: .file(notes.url))
        XCTAssertTrue(registrar.actions.actions(for: folder, query: "", host: host).contains { $0.title == "Ask Claude about this" })
    }

    // MARK: Recent prompts

    func testRecentPromptsLiveUnderTheStorageRootAndClearFromTheAssistantsPage() throws {
        let s = try service()
        s.recents.record("why is the sky blue?")
        let file = AskRecentsStore.file(in: storage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let pane = try XCTUnwrap(registrar.settingsPanes.first { $0.id == "AI" })
        let field = try XCTUnwrap(pane.fields().first { $0.id == "recentPrompts" })
        XCTAssertEqual(field.kind, .button(title: "Clear Recent Prompts…"))
        XCTAssertEqual(field.confirmation?.button, "Clear Prompts")
        field.set(.null)
        XCTAssertEqual(s.recents.prompts, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
