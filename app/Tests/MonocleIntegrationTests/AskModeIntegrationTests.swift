import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleAI
@testable import MonocleUI

/// Ask mode with every module registered over the harness's fakes: MonocleAI's published
/// `AskHandoff` wired to the launcher as the app wires it, keys through the launcher, and the hand-off
/// as exact strings in the recording host. Nothing is opened and the real pasteboard is never touched.
@MainActor
final class AskModeIntegrationTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func launcher() throws -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.ask.handoff = try XCTUnwrap(h.registrar.service(AskHandoff.self), "MonocleAI publishes the hand-off")
        return c
    }

    private var opened: [String] {
        h.actionHost.effects.compactMap { if case .openURL(let u) = $0 { return u.absoluteString } else { return nil } }
    }

    func testTypingClaudeAndReturnOpensThePrefilledChat() throws {
        let c = try launcher()
        c.type("claude why is the sky blue?")
        XCTAssertTrue(c.ask.isActive)
        c.handle(.returnKey)
        XCTAssertEqual(opened, ["claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F"])
        XCTAssertFalse(c.ask.isActive, "handed over: the panel hides")
        XCTAssertEqual(try XCTUnwrap(h.registrar.service(AskHandoff.self)).recents.prompts, ["why is the sky blue?"])
    }

    func testTabOnTheAskRowThenOptionReturnGoesToGeminiByTheClipboard() throws {
        let c = try launcher()
        c.type("why is the sky blue?")
        let row = try XCTUnwrap(h.rows("why is the sky blue?").first { $0.item.id.key == "handoff.claude.ask" })
        XCTAssertEqual(AskAssistant.of(askRow: row.item), .claude, "MonocleAI's Ask rows are the ones ask mode knows")
        XCTAssertEqual(row.item.title, "Ask Claude: why is the sky blue?", "MonocleAI's own title is unchanged")
        while c.selectedItem.flatMap(AskAssistant.of(askRow:)) != .claude, c.selectedItem != nil { c.handle(.down) }
        XCTAssertTrue(c.content.list.shownRows.contains { $0.title == "Ask Claude" }, "the row shows the name alone (ask mockup 1)")
        c.handle(.tab)
        XCTAssertEqual(c.ask.session?.prompt, "why is the sky blue?")
        c.ask.switchAssistant()
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [.copy("why is the sky blue?"), .openURL(URL(string: "googlegemini://newchat")!)])
    }

    func testAskClaudeAboutAFileSendsItByCowork() throws {
        let c = try launcher()
        let file = Item(id: ItemID(provider: "files", key: "r"), kind: .file, title: "Report.pdf",
                        payload: .file(URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")))
        let action = try XCTUnwrap(h.actions(for: file, query: "report").first { $0.title == "Ask Claude about this" })
        XCTAssertEqual(action.perform(ActionContext(item: file, query: "report", host: h.actionHost)), .keepOpen)
        XCTAssertEqual(c.ask.session?.attachments.map(\.name), ["Report.pdf"])
        c.ask.typePrompt("Summarise the findings")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects.first, .copy("Summarise the findings"))
        XCTAssertEqual(opened, ["claude://cowork/new?file=%2FFixtures%2FHome%2FDocuments%2FReport.pdf"])
    }

    func testClaudeCodeIsStillFoundAfterEscape() throws {
        let c = try launcher()
        c.type("claude code")
        XCTAssertTrue(c.ask.isActive)
        c.handle(.escape)
        XCTAssertEqual(c.content.text, "claude code")
        XCTAssertFalse(c.ask.isActive)
        XCTAssertEqual(h.actionHost.effects, [])
    }
}
