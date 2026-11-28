import XCTest
import MonocleCore
import MonocleTestSupport
import SystemCommandsKit
@testable import MonocleAI
@testable import MonocleCalc
@testable import MonocleEmoji
@testable import MonocleRunningApps
@testable import MonocleSettingsPanes
@testable import MonocleSystemCommands

/// Every module registered together (over fakes; see `AppHarness`): what the user gets for
/// typical queries, who stays quiet when, and that the modules do not trip over each other.
@MainActor
final class PipelineIntegrationTests: XCTestCase {
    private var h: AppHarness!

    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private func summary(_ rows: [Candidate]) -> String {
        rows.prefix(6).map { "\($0.item.title) <\($0.item.kind.rawValue)>" }.joined(separator: ", ")
    }

    // MARK: Composition

    /// The harness registers the modules in the order the app does. If `Modules.swift` changes,
    /// this fails and `AppHarness.moduleOrder` is to be brought in line.
    func testHarnessRegistersTheModulesInTheAppsOrder() throws {
        let source = try String(contentsOf: packageRoot.appendingPathComponent("Sources/Monocle/Modules.swift"), encoding: .utf8)
        let list = try XCTUnwrap(source.range(of: "allModules")).upperBound
        var names: [String] = []
        for line in source[list...].split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasSuffix("Module.self,") { names.append(String(t.dropLast("Module.self,".count))) }
        }
        XCTAssertEqual(names, AppHarness.moduleOrder)
        XCTAssertEqual(h.registered, AppHarness.moduleOrder)
    }

    func testProvidersKeywordsAndPagesDoNotClash() {
        XCTAssertEqual(h.registrar.providers.map(\.id.rawValue),
                       ["apps", "runningApps", "calc", "emoji", "system", "settingsPanes", "ai"])
        XCTAssertEqual(h.pipeline.keywordConflicts, [], "two providers claim the same exclusive keyword")
        // No keyword at all is claimed twice, exclusive or not.
        var owners: [String: [String]] = [:]
        for p in h.registrar.providers {
            for k in p.keywords { owners[k.prefix.lowercased() + (k.requiresSpace ? " " : ""), default: []].append(p.id.rawValue) }
        }
        XCTAssertEqual(owners.filter { $0.value.count > 1 }.keys.sorted(), [])
        XCTAssertEqual(owners.keys.sorted(), [":", "=", "ask ", "claude ", "emoji ", "gemini ", "quit ", "running ", "switch "])

        // One page of settings per module, each with its own title.
        let panes = h.registrar.settingsPanes
        XCTAssertEqual(panes.map(\.id), ["RunningApps", "Calc", "Currency", "Emoji", "SystemCommands", "SettingsPanes", "Actions", "AI"])
        XCTAssertEqual(Set(panes.map(\.title)).count, panes.count)
        XCTAssertEqual(h.registrar.menuCommands.map(\.title), ["Update Exchange Rates"])
        XCTAssertNil(h.registrar.ranker, "learning is not in this build: the pipeline passes results through")
    }

    /// The order of kinds among equal scores, as the modules set it.
    func testKindRanks() {
        let rank = h.pipeline.kindRank
        XCTAssertEqual(rank[.app], 0)
        XCTAssertEqual(rank[RunningAppsProvider.appKind], 0)
        XCTAssertEqual(rank[RunningAppsProvider.commandKind], 3)
        XCTAssertEqual(rank[.systemCommand], 4)
        XCTAssertEqual(rank[.aiCommand], 4)
        XCTAssertEqual(rank[.settingsPane], 5)
        XCTAssertEqual(rank[.aiPrompt], 7)
        XCTAssertLessThan(rank[.systemCommand]!, rank[.settingsPane]!, "a command before the pane of the same name")
    }

    // MARK: Typical queries

    func testAnApplicationNamePrefixPutsTheApplicationFirst() {
        XCTAssertEqual(h.top("saf")?.title, "Safari")
        XCTAssertEqual(h.top("saf")?.kind, .app)
        XCTAssertEqual(h.top("term")?.title, "Terminal")
        XCTAssertEqual(h.top("ch")?.title, "Chess")
        XCTAssertEqual(h.top("mu")?.title, "Music", "Music the app before Mute the command")
        XCTAssertEqual(h.top("no")?.title, "Notes", "Notes the app before Notifications the pane")
        // "sa": every application whose name starts with it, before anything else.
        let sa = h.rows("sa")
        XCTAssertEqual(sa.prefix(6).map(\.item.kind), Array(repeating: .app, count: 6), summary(sa))
        XCTAssertEqual(sa.first?.item.title, "Safari")
    }

    /// For every fixture application and every prefix of its name up to six letters, an
    /// application is on row 0: no command, pane or assistant row gets ahead of a name prefix.
    func testNoProviderOutranksAnApplicationNamePrefix() {
        var checked = 0
        for name in fixtureAppNames {
            for n in 1...min(6, name.count) {
                let prefix = String(name.prefix(n)).lowercased()
                guard prefix.last != " " else { continue }
                let rows = h.rows(prefix)
                checked += 1
                guard rows.first?.item.kind == .app else {
                    XCTFail("\"\(prefix)\": \(summary(rows))")
                    continue
                }
            }
        }
        XCTAssertGreaterThan(checked, 1000)
    }

    func testQuickMaths() {
        let rows = h.rows("2+2")
        XCTAssertEqual(rows.map(\.item.title), ["4"], "an answer and nothing else")
        XCTAssertEqual(rows[0].item.kind, .calculation)
        XCTAssertEqual(rows[0].pin, PinLevel.answer)
        let copy = h.actions(for: rows[0].item, query: "2+2")[0]
        XCTAssertEqual(copy.perform(ActionContext(item: rows[0].item, query: "2+2", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.copy("4")])
    }

    /// Currency goes from MonocleCalc through the service MonocleCurrency registered: the real
    /// modules on both sides, with a scripted answer in place of the network (1 EUR = 2 USD).
    func testCurrencyConversionUsesTheRatesService() {
        XCTAssertEqual(h.transport.requests, 1, "one request at start, none per keystroke")
        let rows = h.rows("100 usd in eur")
        XCTAssertEqual(rows.first?.item.title, "50.00 EUR", summary(rows))
        XCTAssertEqual(rows.first?.item.kind, .calculation)
        XCTAssertEqual(h.top("100 usd in gbp")?.title, "40.00 GBP")
        XCTAssertEqual(h.top("10 eur in usd")?.title, "20.00 USD")
        XCTAssertNil(h.rows("100 usd in xyz").first { $0.item.kind == .calculation }, "an unknown code gives no answer")
        XCTAssertEqual(h.transport.requests, 1)
    }

    func testASettingsPaneByName() throws {
        let rows = h.rows("bluetooth")
        let top = try XCTUnwrap(rows.first).item
        XCTAssertEqual(top.title, "Bluetooth")
        XCTAssertEqual(top.kind, .settingsPane)
        XCTAssertEqual(top.subtitle, "System Settings")
        let open = try XCTUnwrap(h.actions(for: top).first)
        XCTAssertEqual(open.title, "Open in System Settings")
        XCTAssertEqual(open.perform(ActionContext(item: top, query: "bluetooth", host: h.actionHost)), .dismiss)
        guard case .openURL(let url)? = h.actionHost.effects.first else { return XCTFail("expected a link") }
        XCTAssertEqual(url.scheme, "x-apple.systempreferences")
        // With an application of a similar name, the application is first and the pane right behind.
        XCTAssertEqual(h.rows("blue").prefix(2).map(\.item.title), ["Bluebird", "Bluetooth"])
        XCTAssertEqual(h.top("wifi")?.title, "Wi-Fi")
    }

    func testLockFindsTheCommandBeforeThePaneOfTheSameName() async throws {
        let rows = h.rows("lock")
        XCTAssertEqual(rows.prefix(3).map(\.item.title), ["Lockbox", "Lock Screen", "Lock Screen"], summary(rows))
        XCTAssertEqual(rows.prefix(3).map(\.item.kind), [.app, .systemCommand, .settingsPane])
        XCTAssertNotEqual(rows[1].item.subtitle, rows[2].item.subtitle, "the two rows say which is which")

        // Spelled out, the command is on row 0, and Return locks without asking.
        let top = try XCTUnwrap(h.top("lock screen"))
        XCTAssertEqual(top.kind, .systemCommand)
        let run = try XCTUnwrap(h.actions(for: top).first)
        XCTAssertFalse(run.needsConfirmation)
        XCTAssertEqual(run.perform(ActionContext(item: top, query: "lock screen", host: h.actionHost)), .dismiss)
        for _ in 0..<200 where h.systemControl.actions.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(h.systemControl.actions, [.lockScreen], "recorded by the fake control: nothing was locked")
    }

    func testSystemCommandsAndPanesSideBySide() throws {
        XCTAssertEqual(h.rows("sleep").prefix(2).map(\.item.title), ["Sleep", "Sleep Displays"])
        // A command found by another name does not push down the pane whose title was typed.
        XCTAssertEqual(h.rows("display").prefix(2).map(\.item.title), ["Displays", "Sleep Displays"])
        XCTAssertEqual(h.rows("display").prefix(2).map(\.item.kind), [.settingsPane, .systemCommand])
        XCTAssertEqual(h.rows("restart").map(\.item.title), ["Restart", "Restart Finder", "Restart Dock"])
        XCTAssertEqual(h.top("empty trash")?.kind, .systemCommand)
        XCTAssertEqual(h.top("dark")?.title, "Toggle Dark Mode")
        // The ones that end the session or lose something ask first, with the full wording.
        let restart = try XCTUnwrap(h.actions(for: try XCTUnwrap(h.top("restart"))).first)
        XCTAssertTrue(restart.needsConfirmation)
        XCTAssertTrue(restart.isDestructive)
        XCTAssertEqual(restart.confirmationMessage, "Restart this Mac?")
        XCTAssertFalse((restart.confirmationDetail ?? "").isEmpty)
        XCTAssertEqual(restart.confirmationButton, "Restart")
    }

    func testEmojiByKeyword() throws {
        let rows = h.rows(":smile")
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.item.kind == EmojiProvider.kind }, "under \":\" only emoji answer")
        let top = try XCTUnwrap(rows.first).item
        XCTAssertTrue(top.title.lowercased().contains("smil"), top.title)
        guard case .glyph(let glyph) = top.icon else { return XCTFail("the emoji is the row's icon") }
        XCTAssertEqual(top.payload, .text(glyph))
        let copy = try XCTUnwrap(h.actions(for: top, query: ":smile").first)
        XCTAssertEqual(copy.perform(ActionContext(item: top, query: ":smile", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.copy(glyph)])
        XCTAssertEqual(h.rows("emoji smile").map(\.item.id), rows.map(\.item.id), "the word keyword is the same list")
    }

    func testAskingAnAssistant() throws {
        let rows = h.rows("ask why is the sky blue?")
        XCTAssertEqual(rows.map(\.item.title), ["Ask Claude: why is the sky blue?", "Ask Gemini: why is the sky blue?"], summary(rows))
        XCTAssertTrue(rows.allSatisfy { $0.item.kind == .aiPrompt && $0.pin == PinLevel.fallback })
        let claude = rows[0].item
        XCTAssertTrue(claude.subtitle.contains("Press Return in Claude"), "the row says the text is filled in, not sent")
        let ask = try XCTUnwrap(h.actions(for: claude, query: "ask why is the sky blue?").first)
        XCTAssertEqual(ask.perform(ActionContext(item: claude, query: "ask why is the sky blue?", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.openURL(URL(string: "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F")!)],
                       "recorded only: no link was opened")
        // Without the keyword a question still offers both, under everything else.
        XCTAssertEqual(h.rows("why is the sky blue?").map(\.item.kind), [.aiPrompt, .aiPrompt])
        XCTAssertEqual(h.rows("claude hello there").map(\.item.title), ["Ask Claude: hello there"])
        XCTAssertEqual(h.top("new gem")?.title, "New Gemini chat")
    }

    func testQuitAndTheRunningApps() throws {
        // The word alone finds the command by name; nothing is quit without the confirmation.
        let plain = h.rows("quit")
        XCTAssertEqual(plain.first?.item.title, "Quit All Other Apps", summary(plain))
        XCTAssertEqual(plain.first?.item.kind, RunningAppsProvider.commandKind)
        let quitAll = try XCTUnwrap(h.actions(for: plain[0].item, query: "quit").first)
        XCTAssertTrue(quitAll.needsConfirmation)
        XCTAssertEqual(quitAll.confirmationMessage, "Quit Notes and Slack?")
        XCTAssertEqual(quitAll.confirmationDetail, "Safari stays open.")
        XCTAssertEqual(quitAll.confirmationButton, "Quit 2 Apps")

        // With a space it is the keyword: the apps that are running, and only this provider.
        let listed = h.rows("quit ")
        XCTAssertEqual(Set(listed.map(\.item.title)), ["Safari", "Notes", "Slack", "Quit All Other Apps"])
        XCTAssertEqual(h.rows("quit sl").first?.item.title, "Slack")
        let slack = try XCTUnwrap(h.rows("quit sl").first).item
        let actions = h.actions(for: slack, query: "quit sl")
        XCTAssertEqual(actions.map(\.title), ["Quit", "Switch To", "Hide", "Show in Finder", "Force Quit"])
        XCTAssertEqual(actions[0].perform(ActionContext(item: slack, query: "quit sl", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.appControl.calls, ["terminate Slack"], "recorded by the fake control: nothing was quit")
        XCTAssertEqual(h.rows("running ").first?.item.kind, RunningAppsProvider.appKind)
        XCTAssertEqual(h.rows("switch ").last { $0.item.kind == RunningAppsProvider.appKind }?.item.title, "Safari",
                       "the app in front goes last under switch")
    }

    // MARK: Staying quiet

    /// Providers that work behind a keyword say nothing without it, and inline answers appear
    /// only for what they are sure about.
    func testKeywordScopedProvidersStaySilentWithoutTheirKeyword() {
        let plain = ["s", "sa", "safari", "smile", "rocket", "thumbs up", "heart", "notes", "slack", "running", "switch",
                     "emoji", "quit", "claude", "gemini", "ask", "mail", "5 km", "42", "e-mail", "max 3", "terminal", "xy"]
        for text in plain {
            let rows = h.rows(text)
            XCTAssertFalse(rows.contains { $0.item.kind == EmojiProvider.kind }, "emoji for \"\(text)\"")
            XCTAssertFalse(rows.contains { $0.item.kind == RunningAppsProvider.appKind }, "running apps for \"\(text)\"")
            XCTAssertFalse(rows.contains { $0.item.kind == .calculation }, "a calculation for \"\(text)\"")
            XCTAssertFalse(rows.contains { $0.item.kind == .aiPrompt }, "an ask row for \"\(text)\"")
        }
        // The two running-app commands answer to their names only from two letters on, and never to an app's name.
        XCTAssertFalse(h.rows("q").contains { $0.item.kind == RunningAppsProvider.commandKind })
        XCTAssertFalse(h.rows("safari").contains { $0.item.kind == RunningAppsProvider.commandKind })
        // Nothing at all for an empty field: Return there can never run anything.
        XCTAssertEqual(h.rows(""), [])
        XCTAssertEqual(h.rows("   "), [])
    }

    func testAnExclusiveKeywordSilencesEveryoneElse() {
        for (text, provider) in [(":smile", "emoji"), ("emoji smile", "emoji"), ("=2+2", "calc"), ("=saf", "calc"),
                                 ("quit s", "runningApps"), ("running ", "runningApps"), ("switch sl", "runningApps")] {
            let rows = h.rows(text)
            XCTAssertTrue(rows.allSatisfy { $0.item.id.provider.rawValue == provider }, "\"\(text)\": \(summary(rows))")
        }
        XCTAssertFalse(h.rows(":safari").contains { $0.item.kind == .app })
        // The assistants' keywords are not exclusive: an app called Claude would still be found.
        XCTAssertTrue(h.rows("ask safari").isEmpty == false)
        XCTAssertEqual(h.rows("=2+2").map(\.item.title), ["4"])
    }

    // MARK: Lifecycle

    func testShowingTheLauncherIsPassedToEveryProvider() async {
        // Only the providers that depend on the moment react; nobody answers differently because of it.
        let before = h.titles("sa")
        h.pipeline.launcherDidShow()
        XCTAssertEqual(h.titles("sa"), before)
    }

    func testEveryProviderStatusAndItemLookupWork() {
        for p in h.registrar.providers {
            _ = p.status
            for row in h.rows(p.id == "emoji" ? ":smile" : p.id == "calc" ? "2+2" : p.id == "runningApps" ? "running " : "s")
            where row.item.id.provider == p.id {
                // Calculations are answers, not things: they are not looked up again.
                if p.id != "calc" { XCTAssertEqual(p.item(for: row.item.id)?.id, row.item.id, "\(p.id) cannot find its own row again") }
            }
        }
    }
}
