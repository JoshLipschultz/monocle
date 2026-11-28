import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// Off-screen renders of the wave 5 merge: ask mode under wave 4's LaunchBar header and rows, and
/// with Instant Send subjects, in System Light, System Dark and Claude Dark. The assistants'
/// bundles are the fixture paths, whose icons are `askFixtureIcon` stand-ins laid out as real app
/// icons (a clay squircle for Claude, a blue-violet one for Gemini, the body 824/1024 of the
/// canvas), so the real-icon path (SPEC 21) is what is drawn: the field's mark, the Ask rows, the
/// header and Claude's own row. One shot keeps the neutral tile (no icon to read). Written to
/// build/snapshots as `ask-merge-<theme>-<n>-<state>.png` and one sheet per theme. Nothing is
/// shown on screen.
@MainActor
final class AskMergeRenderTests: XCTestCase {
    private var storages: [StorageRoot] = []
    override func tearDown() async throws {
        for s in storages { TemporaryStorage.remove(s) }
        storages = []
    }

    private static let claudeApp = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    private static let files = [AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Report.pdf"), isFolder: false),
                                AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Budget 2026.xlsx"), isFolder: false),
                                AskAttachment(url: URL(fileURLWithPath: "/tmp/fixture/Garden Shed", isDirectory: true), isFolder: true)]

    /// The Claude app's row (found by "claude"), beside the Ask rows and a file.
    final class AppRows: Provider {
        let id: ProviderID = "apps"
        func query(_ query: Query, into results: inout [Candidate]) {
            guard !query.text.isEmpty, "claude".hasPrefix(query.text.lowercased()) else { return }
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "claude"), kind: .app, title: "Claude",
                                                icon: .fileIcon(path: AskMergeRenderTests.claudeApp.path),
                                                payload: .file(AskMergeRenderTests.claudeApp)), score: 20_000))
        }
        func item(for id: ItemID) -> Item? { nil }
    }

    private func make(_ themeName: String) async throws -> (LauncherController, IconCache, FakeAskHandoff) {
        let storage = TemporaryStorage.make("monocle-ask-merge-render")
        storages.append(storage)
        let handoff = FakeAskHandoff(recents: AskRecentsStore(file: AskRecentsStore.file(in: storage)))
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(themeName))
        // Both assistants "installed" at the fixture paths; their icons are the fixture stand-ins.
        let icons = IconCache(renderer: { icon, px in askFixtureIcon(icon, px) ?? syntheticIcon(icon, px) })
        let ask = FakeAskProvider()
        for a in AskAssistant.allCases {
            if let url = handoff.apps[a] { ask.appIcons[a] = .fileIcon(path: url.path) }   // as MonocleAI's rows carry them
        }
        let pipeline = QueryPipeline(providers: [AppRows(), ask, FileRowProvider()], ranker: RecordingRanker())
        let c = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: pipeline, actions: ActionRegistry(),
                                   icons: icons, actionHost: RecordingHost(),
                                   clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0)
        c.panelMaterial = theme.material?.lowercased() == "glass" ? PanelMaterial.glass : PanelMaterial.standard
        c.ask.handoff = handoff
        let appIcons = AskAssistant.allCases.compactMap { handoff.apps[$0] }.map { ItemIcon.fileIcon(path: $0.path) }
        icons.prewarm(appIcons + [.symbol("magnifyingglass"), .symbol(AskMode.recentSymbol), .symbol("text.bubble"), .symbol("doc.on.doc"),
                                  .fileIcon(path: "/tmp/fixture/Report.pdf")])
        icons.prewarmHeader(appIcons + [.symbol("doc.on.doc"), .symbol("text.bubble")])
        try await settle(icons)
        return (c, icons, handoff)
    }

    private func settle(_ icons: IconCache) async throws {
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 2_000_000)
            if icons.pendingCount == 0 { break }
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    private func shot(_ c: LauncherController, _ icons: IconCache) async throws -> CGImage {
        try await settle(icons)
        c.ask.refresh()
        return try XCTUnwrap(c.content.renderImage())
    }

    private func threeItems() -> LauncherSubject {
        LauncherSubject(item: Item(id: ItemID(provider: "instantSend", key: "hold-1"), kind: "instantSend.items", title: "3 items",
                                   icon: .symbol("doc.on.doc")),
                        title: "3 items", files: AskMergeRenderTests.files)
    }

    func testAskStatesAfterTheMergeInThreeThemes() async throws {
        for (name, slug) in [("System Light", "system-light"), ("System Dark", "system-dark"), ("Claude Dark", "claude-dark")] {
            var shots: [(String, CGImage)] = []
            let (c, icons, handoff) = try await make(name)
            func keep(_ state: String) async throws {
                let image = try await shot(c, icons)
                try writeSnapshot(image, "ask-merge-\(slug)-\(state).png")
                shots.append((state, image))
            }

            // 1. Entering under wave 4's header: "Ask Claude" selected, the item header, ⌘↩ and the chevron.
            c.type(AskRenderTests.shortPrompt)
            while c.selectedItem.flatMap(AskAssistant.of(askRow:)) != .claude, c.selectedItem != nil { c.handle(.down) }
            try await keep("1-entering")
            XCTAssertEqual(c.headerName, "Ask Claude")

            // 2. Ask mode for Claude: the mark is Claude's own (fixture) icon, its body 24 pt.
            c.handle(.tab)
            c.ask.typePrompt(AskRenderTests.longPrompt)
            try await keep("2-ask-claude")
            XCTAssertNotNil(c.ask.panel?.shownMark)

            // 3. One file attached and a prompt: SPEC 21's corrected hint.
            c.reset()
            _ = handoff.onAskAbout?(.claude, AskMergeRenderTests.files[0])
            c.ask.typePrompt("Summarise the findings and list the three biggest risks")
            try await keep("3-file-and-prompt")
            XCTAssertEqual(c.ask.session?.hint,
                           "Return opens Claude with the files · your prompt is on the clipboard · ⌥Return switches to Gemini")

            // 4. Instant Send: three items held, "claude" finds Claude's row (its own icon), which
            // carries the chevron.
            c.present(subject: threeItems())
            c.type("claude")
            try await keep("4-send-claude-row")
            XCTAssertEqual(c.content.list.shownDetails.first?.browsable, true)

            // 5. Tab: ask mode with the three items as chips and an empty prompt.
            c.handle(.tab)
            try await keep("5-send-chips")
            XCTAssertEqual(c.ask.session?.attachments.count, 3)
            XCTAssertEqual(c.ask.session?.hint, "Return opens Claude with these items attached · ⌥Return switches to Gemini")

            // 6. A prompt typed: the clipboard sentence.
            c.ask.typePrompt("Which of these mention the shed?")
            try await keep("6-send-chips-prompt")

            // 7. Escape: back to the Instant Send search, the subject and its Send badge still there.
            c.handle(.escape)
            try await keep("7-after-escape")
            guard case .item(let header) = c.content.header else { return XCTFail("\(slug): item header expected") }
            XCTAssertTrue(header.sends)
            XCTAssertEqual(header.name, "3 items")

            // 8. Gemini with the chips: the hint says it cannot take them.
            c.handle(.tab)
            c.ask.typePrompt("Which of these mention the shed?")
            c.ask.switchAssistant()
            try await keep("8-gemini-chips")
            XCTAssertEqual(c.ask.session?.hint,
                           "Gemini can’t take files from Monocle yet · remove them to send the text · ⌥Return switches to Claude")

            // 9. Recent prompts under wave 4's rows (mockup 5): an empty prompt, four recents, the first highlighted.
            c.reset()
            for p in ["Plan a three-day trip to Lisbon in March", "What changed in Swift 6.2 concurrency?",
                      "Rewrite this paragraph so it reads more plainly", AskRenderTests.shortPrompt] { handoff.recents.record(p) }
            c.type("claude ")
            try await keep("9-recent")
            XCTAssertEqual(c.ask.session?.shownRecents.count, 4)
            XCTAssertEqual(c.ask.session?.selectedRecent, 0)

            // 10. The switch pair (mockup 6): Claude, then ⌥Return to Gemini, side by side.
            c.reset()
            c.type("claude " + AskRenderTests.shortPrompt)
            let left = try await shot(c, icons)
            c.ask.switchAssistant()
            let right = try await shot(c, icons)
            let pair = try XCTUnwrap(AskRenderTests.pair(left, right, dark: c.content.style.theme.isDark))
            try writeSnapshot(pair, "ask-merge-\(slug)-10-switch.png")
            shots.append(("10-switch", pair))
            XCTAssertEqual(c.ask.session?.assistant, .gemini)

            // 11. The neutral tile, for an assistant whose icon cannot be read: a tile in the accent,
            // not a made-up logo. (Not on the sheet.)
            c.reset()
            handoff.apps[.claude] = nil
            c.type("claude " + AskRenderTests.shortPrompt)
            try writeSnapshot(try await shot(c, icons), "ask-merge-\(slug)-11-neutral-mark.png")
            XCTAssertNil(c.ask.panel?.shownMark)
            handoff.apps[.claude] = AskMergeRenderTests.claudeApp

            try writeSnapshot(try XCTUnwrap(AskRenderTests().sheet(shots, dark: c.content.style.theme.isDark)), "ask-merge-sheet-\(slug).png")
        }
    }
}
