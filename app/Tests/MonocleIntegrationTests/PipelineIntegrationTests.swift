import XCTest
@testable import MonocleProjects
@testable import MonocleShortcuts
import MonocleCore
import MonocleTestSupport
import SystemCommandsKit
import SettingsPanesKit
import HandoffKit
@testable import MonocleAI
@testable import MonocleActions
@testable import MonocleApps
@testable import MonocleCalc
@testable import MonocleClipboard
@testable import MonocleCurrency
@testable import MonocleEmoji
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleSettingsUI
@testable import MonocleWebSearch
@testable import MonocleRunningApps
@testable import MonocleSettingsPanes
@testable import MonocleSystemCommands
@testable import MonocleSelection
import SelectionKit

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

    /// The entry points the app itself calls (`register(in:)` of every module, which hold the
    /// real mechanisms), in the app's order. They only register, so nothing is started, read or
    /// sent here; a provider or settings page registered twice would stop the app at launch,
    /// and would stop this test.
    func testTheAppsOwnRegistrationsFitTogether() throws {
        let storage = TemporaryStorage.make("monocle-composition")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: AppHarness.now))
        let modules: [any MonocleModule.Type] = [
            InstantSendModule.self,
            AppsModule.self, RunningAppsModule.self, FilesModule.self, CalcModule.self, CurrencyModule.self,
            WebSearchModule.self, ClipboardModule.self, EmojiModule.self, SystemCommandsModule.self,
            SettingsPanesModule.self, ProjectsModule.self, ShortcutsModule.self, ActionsModule.self, AIModule.self,
            InstantSendTargetsModule.self,
            LearningModule.self, SettingsUIModule.self,
        ]
        registrar.register(modules: modules)
        XCTAssertEqual(registrar.registeredModules, AppHarness.moduleOrder)
        XCTAssertEqual(registrar.providers.map(\.id), h.registrar.providers.map(\.id), "the harness stands for the same providers")
        XCTAssertEqual(registrar.settingsPanes.map(\.id), h.registrar.settingsPanes.map(\.id))
        XCTAssertEqual(registrar.settingsPanes.map(\.title), h.registrar.settingsPanes.map(\.title))
        XCTAssertEqual(registrar.menuCommands.map(\.title), h.registrar.menuCommands.map(\.title))
        XCTAssertEqual(registrar.kindRanks, h.registrar.kindRanks)
        XCTAssertNotNil(registrar.settingsPresenter, "the settings window is registered")
        XCTAssertNotNil(registrar.service(CurrencyRateSource.self))
        XCTAssertEqual(registrar.makePipeline().keywordConflicts, [])
        // Registering wrote nothing: files appear only once the modules are started or used.
        let written = try FileManager.default.contentsOfDirectory(atPath: storage.url.path)
        XCTAssertEqual(written, [], "registration left files behind")
    }

    func testProvidersKeywordsAndPagesDoNotClash() {
        XCTAssertEqual(h.registrar.providers.map(\.id.rawValue),
                       ["instantSend", "instantSend.answer", "apps", "runningApps", "files", "calc", "websearch", "clipboard", "emoji", "system",
                        "settingsPanes", "projects", "shortcuts", "ai"])
        XCTAssertEqual(h.pipeline.keywordConflicts, [], "two providers claim the same exclusive keyword")
        // No keyword at all is claimed twice, exclusive or not.
        var owners: [String: [String]] = [:]
        for p in h.registrar.providers {
            for k in p.keywords { owners[k.prefix.lowercased() + (k.requiresSpace ? " " : ""), default: []].append(p.id.rawValue) }
        }
        XCTAssertEqual(owners.filter { $0.value.count > 1 }.keys.sorted(), [])
        // "~/" and "/" are file search's (Browse Into), declared only while it is switched on;
        // the one- to four-letter words are the web searches' (none of them exclusive).
        // (SearchKit ships bing, etsy, hn and mdn as well since SPEC 16.)
        XCTAssertEqual(owners.keys.sorted(), ["/", ":", "=", "a ", "ali ", "ask ", "bing ", "cc ", "claude ", "clip ", "clipboard ", "ddg ",
                                              "ebay ", "emoji ", "etsy ", "g ", "gemini ", "gh ", "hn ", "imdb ", "img ", "maps ",
                                              "mdn ", "quit ", "r ", "running ", "sc ", "so ", "switch ", "tr ", "w ", "wa ", "yt ", "~/"])
        XCTAssertEqual(Set(h.registrar.providers.first { $0.id == "websearch" }!.keywords.map(\.exclusive)), [false],
                       "a one-letter web keyword never takes the field from the applications")

        // One page of settings per module, each with its own title.
        let panes = h.registrar.settingsPanes
        XCTAssertEqual(panes.map(\.id), ["RunningApps", "Calc", "Currency", "WebSearch", "Clipboard", "Emoji", "SystemCommands",
                                         "SettingsPanes", "Projects", "Actions", "AI", "Learning"])
        XCTAssertEqual(Set(panes.map(\.title)).count, panes.count)
        XCTAssertEqual(h.registrar.menuCommands.map(\.title), ["Update Exchange Rates", "Clipboard History"])
        XCTAssertTrue(h.registrar.ranker is LearnedRanker, "the pipeline ranks through MonocleLearning")
        XCTAssertTrue(h.pipeline.ranker is LearnedRanker)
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
        XCTAssertEqual(rows.first?.item.subtitle, "100 usd in eur · Rates from Nov 27, 2026", "the day in the rates file, not today")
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
        XCTAssertEqual(rows.prefix(3).map(\.item.title), ["Lockbox", "Lock Screen", "Lock Screen Settings"], summary(rows))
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
        // Restart is the Mac; the other two are found by their old names and are called Relaunch.
        // Under them, in the fallback tier, the web search every plain text ends with.
        XCTAssertEqual(h.rows("restart").map(\.item.title), ["Restart", "Relaunch Finder", "Relaunch Dock", "Search Google for “restart”"])
        XCTAssertEqual(h.rows("restart").last?.pin, PinLevel.fallback)
        XCTAssertEqual(h.top("empty trash")?.kind, .systemCommand)
        XCTAssertEqual(h.top("dark")?.title, "Turn Dark Mode On or Off")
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
        // The word keyword lists the same emoji, fewer of them (it leaves rows for the others), on top.
        let word = h.rows("emoji smile")
        let emoji = word.prefix { $0.item.kind == EmojiProvider.kind }
        XCTAssertEqual(emoji.map(\.item.id), Array(rows.prefix(EmojiProvider.wordKeywordLimit).map(\.item.id)), "the word keyword is the same list")
        XCTAssertFalse(word.dropFirst(emoji.count).contains { $0.item.kind == EmojiProvider.kind })
    }

    func testAskingAnAssistant() throws {
        let rows = h.rows("ask why is the sky blue?")
        // The keyword asks for the assistants, so they come first; the web search is still the
        // last row, and searches the question, not the keyword.
        XCTAssertEqual(rows.map(\.item.title), ["Ask Claude: why is the sky blue?", "Ask Gemini: why is the sky blue?",
                                                "Search Google for “why is the sky blue?”"], summary(rows))
        XCTAssertEqual(rows.map(\.item.kind), [.aiPrompt, .aiPrompt, .webSearch])
        XCTAssertTrue(rows.allSatisfy { $0.pin == PinLevel.fallback })
        let claude = rows[0].item
        XCTAssertTrue(claude.subtitle.contains("filled in"), "the row says the text is filled in, not sent")
        let ask = try XCTUnwrap(h.actions(for: claude, query: "ask why is the sky blue?").first)
        XCTAssertEqual(ask.perform(ActionContext(item: claude, query: "ask why is the sky blue?", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.actionHost.effects, [.openURL(URL(string: "claude://claude.ai/new?q=why%20is%20the%20sky%20blue%3F")!)],
                       "recorded only: no link was opened")
        // Without the keyword a question still offers both, under everything else.
        // A plain question: the web search first (it is what Return most likely means), the assistants under it.
        XCTAssertEqual(h.rows("why is the sky blue?").map(\.item.kind), [.webSearch, .aiPrompt, .aiPrompt])
        XCTAssertEqual(h.rows("claude hello there").map(\.item.title), ["Ask Claude: hello there", "Search Google for “hello there”"])
        XCTAssertEqual(h.top("new gem")?.title, "New Gemini Chat")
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

        // With a space it is the keyword: the apps that are running come first (pinned); the
        // keyword is not exclusive, so what else matches "quit" follows them.
        let listed = h.rows("quit ")
        XCTAssertEqual(Set(listed.prefix(4).map(\.item.title)), ["Safari", "Notes", "Slack", "Quit All Other Apps"])
        XCTAssertTrue(listed.prefix(4).allSatisfy { $0.pin == PinLevel.answer }, summary(listed))
        XCTAssertTrue(listed.dropFirst(4).allSatisfy { $0.item.id.provider.rawValue != "runningApps" }, summary(listed))
        XCTAssertEqual(h.rows("quit sl").first?.item.title, "Slack")
        let slack = try XCTUnwrap(h.rows("quit sl").first).item
        let actions = h.actions(for: slack, query: "quit sl")
        XCTAssertEqual(actions.map(\.title), ["Quit", "Switch To", "Hide", "Show in Finder", "Assign Abbreviation\u{2026}", "Force Quit"])
        XCTAssertEqual(actions[0].perform(ActionContext(item: slack, query: "quit sl", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.appControl.calls, ["terminate Slack"], "recorded by the fake control: nothing was quit")
        XCTAssertEqual(h.rows("running ").first?.item.kind, RunningAppsProvider.appKind)
        XCTAssertEqual(h.rows("switch ").last { $0.item.kind == RunningAppsProvider.appKind }?.item.title, "Safari",
                       "the app in front goes last under switch")
        // Under "quit" Return quits, and every app row says so; under "running" it does not.
        XCTAssertEqual(h.rows("quit ").filter { $0.item.kind == RunningAppsProvider.appKind }.map(\.item.subtitle).sorted(),
                       ["Return quits Notes · Hidden", "Return quits Safari · Current app", "Return quits Slack"])
        XCTAssertFalse(h.rows("running ").contains { $0.item.subtitle.contains("Return quits") })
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
            XCTAssertFalse(rows.contains { $0.item.kind == .clipboard }, "a clipboard item for \"\(text)\"")
        }
        // The two running-app commands answer to their names only from two letters on, and never to an app's name.
        XCTAssertFalse(h.rows("q").contains { $0.item.kind == RunningAppsProvider.commandKind })
        XCTAssertFalse(h.rows("safari").contains { $0.item.kind == RunningAppsProvider.commandKind })
        // Nothing at all for an empty field: Return there can never run anything.
        XCTAssertEqual(h.rows(""), [])
        XCTAssertEqual(h.rows("   "), [])
    }

    func testAnExclusiveKeywordSilencesEveryoneElse() {
        for (text, provider) in [(":smile", "emoji"), ("=2+2", "calc"), ("=saf", "calc")] {
            let rows = h.rows(text)
            XCTAssertTrue(rows.allSatisfy { $0.item.id.provider.rawValue == provider }, "\"\(text)\": \(summary(rows))")
        }
        // The word keywords are not exclusive (a file or a phrase may start with the word), but
        // the rows they ask for come first.
        for (text, provider) in [("emoji smile", "emoji"), ("quit s", "runningApps"), ("running ", "runningApps"),
                                 ("switch ", "runningApps")] {
            let rows = h.rows(text)
            XCTAssertEqual(rows.first?.item.id.provider.rawValue, provider, "\"\(text)\": \(summary(rows))")
            let owned = rows.prefix { $0.item.id.provider.rawValue == provider }
            XCTAssertTrue(owned.allSatisfy { $0.pin == PinLevel.answer }, "\"\(text)\": \(summary(rows))")
            XCTAssertFalse(rows.dropFirst(owned.count).contains { $0.item.id.provider.rawValue == provider && $0.pin == PinLevel.answer },
                           "\"\(text)\": the keyword's rows are not all on top: \(summary(rows))")
        }
        XCTAssertFalse(h.rows(":safari").contains { $0.item.kind == .app })
        // The assistants' keywords are not exclusive: an app called Claude would still be found.
        XCTAssertTrue(h.rows("ask safari").isEmpty == false)
        XCTAssertEqual(h.rows("=2+2").map(\.item.title), ["4"])
    }

    /// "switch" is not exclusive (a System Settings page is called Switch Control), but the
    /// running apps it asks for stay on top: Return still switches.
    func testSwitchListsRunningAppsFirstAndLetsOthersAnswer() throws {
        let bare = h.rows("switch ")
        XCTAssertEqual(bare.prefix(3).map(\.item.title), ["Notes", "Slack", "Safari"], "the previous app first, the one in front last")
        XCTAssertEqual(bare.prefix(3).map(\.item.kind), Array(repeating: RunningAppsProvider.appKind, count: 3))
        XCTAssertTrue(bare.dropFirst(3).contains { $0.item.title == "Switch Control" })
        for text in ["switch s", "switch sl", "switch c", "switch n"] {
            let rows = h.rows(text)
            XCTAssertEqual(rows.first?.item.kind, RunningAppsProvider.appKind, "\"\(text)\": \(summary(rows))")
        }
        let slack = try XCTUnwrap(h.top("switch sl"))
        XCTAssertEqual(slack.title, "Slack")
        let go = try XCTUnwrap(h.actions(for: slack, query: "switch sl").first)
        XCTAssertEqual(go.title, "Switch To")
        XCTAssertEqual(go.perform(ActionContext(item: slack, query: "switch sl", host: h.actionHost)), .dismiss)
        XCTAssertEqual(h.appControl.calls, ["activate Slack"], "recorded by the fake control")
        // No running app answers: the page is on row 0.
        XCTAssertEqual(h.top("switch con")?.title, "Switch Control")
    }

    /// No row is shadowed by an exclusive keyword: nothing any provider can list (a pane, a
    /// section, a command or one of its other names) starts with an exclusive keyword and the
    /// space that arms it. ("Switch Control" was, until "switch" stopped being exclusive.)
    func testNoTitleStartsWithAnExclusiveKeyword() {
        var exclusive: [String] = []
        for p in h.registrar.providers {
            for k in p.keywords where k.exclusive && k.requiresSpace { exclusive.append(k.prefix.lowercased() + " ") }
        }
        // None any more: "running ", "quit " and "emoji " began phrases and file names ("Running
        // Log", "quit smoking"), so like "switch " they pin their rows instead. The sweep stays,
        // for any word keyword made exclusive later.
        XCTAssertEqual(exclusive.sorted(), [])
        var names = SettingsPaneCatalog.bundled.destinations.flatMap { [$0.title] + $0.keywords }
        names += SystemCommandCatalogue.monocle.commands.flatMap(\.searchTerms)
        names += HandoffCatalog.allActions.map { AIText.title(for: $0) }
        XCTAssertGreaterThan(names.count, 400)
        for name in names {
            for keyword in exclusive where name.lowercased().hasPrefix(keyword) {
                // The owner's own rows are found under its keyword.
                if keyword == "quit ", name == "Quit All Other Apps" { continue }
                XCTFail("\"\(name)\" cannot be typed in full: \"\(keyword)\" hands the field to one provider")
            }
        }
        // The running-app commands themselves: "Quit All Other Apps" is listed under "quit ".
        XCTAssertEqual(h.top("quit all")?.title, "Quit All Other Apps")
    }

    // MARK: Explaining a row

    /// A pane found through a hidden keyword names it; one found only through scattered letters
    /// of a keyword is not listed ("blue" used to find Startup Disk through "Boot Volume").
    func testAPaneFoundThroughAKeywordSaysWhich() {
        let blue = h.rows("blue")
        XCTAssertFalse(blue.contains { $0.item.title == "Startup Disk" }, summary(blue))
        XCTAssertEqual(blue.first { $0.item.title == "Night Shift" }?.item.subtitle, "System Settings › Displays · Blue Light")
        XCTAssertEqual(h.top("boot")?.title, "Startup Disk")
        XCTAssertEqual(h.top("boot")?.subtitle, "System Settings › General · Boot Disk")
        // Found by its own title, a row has nothing to add.
        XCTAssertEqual(h.top("night")?.subtitle, "System Settings › Displays")
        XCTAssertEqual(h.top("bluetooth")?.subtitle, "System Settings")
        XCTAssertEqual(h.top("wifi")?.subtitle, "System Settings", "\"wifi\" is the title Wi-Fi without its hyphen")
        // The item itself is unchanged: the same id, and looked up again without the note.
        let night = blue.first { $0.item.title == "Night Shift" }!.item
        XCTAssertEqual(h.registrar.providers.first { $0.id == "settingsPanes" }?.item(for: night.id)?.subtitle, "System Settings › Displays")
    }

    /// One wording rule for every subtitle in the launcher (MODULE_GUIDE, "Wording"): no full
    /// stop at the end unless the line is more than one sentence.
    func testSubtitlesEndAlike() {
        var seen = 0
        for text in ["s", "lock", "restart", "dark", "quit ", "running ", "switch ", ":smile", "2+2", "100 usd in eur", "new",
                     "ask why is the sky blue?", "blue", "hide", "screen", "empty", "eject", "relaunch",
                     "budget", "garden", "~/Projects/", "w cats", "w", "example.com", "zzzzqq", "clip ", "clip", "clear clip"] {
            for row in h.rows(text).prefix(12) {
                var lines = [("row \(row.item.title)", row.item.subtitle)]
                for action in h.actions(for: row.item, query: text) { lines.append(("action \(action.title)", action.subtitle)) }
                for (what, line) in lines where line.hasSuffix(".") {
                    seen += 1
                    XCTAssertTrue(line.dropLast().contains(". "), "\(what): \"\(line)\" is one sentence with a full stop")
                }
                seen += lines.count
            }
        }
        XCTAssertGreaterThan(seen, 200)
    }

    // MARK: Lifecycle

    /// Showing the launcher reaches the providers that depend on the moment: the running-app
    /// list is read again and the system commands ask the machine again, once their snapshots are
    /// older than a moment. (The harness's clock is moved by hand; the re-read and the state
    /// query are the harness's recording seams.)
    func testShowingTheLauncherIsPassedToEveryProvider() async throws {
        let running = try XCTUnwrap(h.runningApps), system = try XCTUnwrap(h.system)
        let before = h.titles("sa")
        let resyncs = running.resyncCount, scheduled = h.resyncs.count, asked = h.stateQuery.calls
        let firstCheck = system.availabilityTask
        XCTAssertNotNil(firstCheck, "asked once at start")

        // Shown straight after start: both snapshots are fresh, nothing is asked again.
        h.pipeline.launcherDidShow()
        XCTAssertEqual(running.resyncCount, resyncs)
        XCTAssertEqual(system.availabilityTask, firstCheck)

        // Shown again a while later.
        h.clock.advance(by: max(RunningAppsProvider.resyncInterval, SystemCommandsProvider.availabilityMaxAge) + 1)
        h.pipeline.launcherDidShow()
        XCTAssertEqual(running.resyncCount, resyncs + 1, "the running-app list is read again")
        XCTAssertEqual(h.resyncs.count, scheduled + 1, "through the scheduler, off the keystroke path")
        XCTAssertNotEqual(system.availabilityTask, firstCheck, "a new availability check was started")
        await system.availabilityTask?.value
        XCTAssertGreaterThan(h.stateQuery.calls, asked, "and it asked the machine")

        // Nobody answers differently because of it.
        XCTAssertEqual(h.titles("sa"), before)
    }

    func testEveryProviderStatusAndItemLookupWork() {
        let texts: [ProviderID: [String]] = ["emoji": [":smile"], "calc": ["2+2"], "runningApps": ["running ", "quit "],
                                             "ai": ["new gem", "ask x", "why is the sky blue?"],
                                             "files": ["budget", "garden", "~/Projects/"],
                                             "websearch": ["w cats", "example.com", "w", "zzzzqq"],
                                             "clipboard": ["clip ", "clip meeting", "clear clip"],
                                             "instantSend": [""], "instantSend.answer": [""], "shortcuts": ["resize"],
                                             // The harness's tree holds no repository: Wave6SourcesTests looks one up.
                                             "projects": []]
        h.shortcuts?.install([ShortcutEntry(name: "Resize Images", identifier: "6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23")])
        // Instant Send's only row is the explainer after a hold that needed a permission.
        h.instantSend?.notices.show(PermissionNotice(permission: .finderAutomation, status: .denied))
        // The held answer's row shows for held text that is a calculation, on the empty field.
        if let send = h.instantSend {
            send.session.calculate = { _ in CalcAnswer(display: "4", plain: "4", expression: "2+2") }
            let made = InstantSendSubjects.make(item: .text("2+2"), displayTitle: "2+2", symbolName: "text.quote", files: [], hold: 9)!
            let held = send.session.begin(made.subject, made.contents)
            send.session.liveSubject = { held }
        }
        for p in h.registrar.providers {
            _ = p.status
            for text in texts[p.id] ?? ["s"] {
                let own = h.rows(text).filter { $0.item.id.provider == p.id }
                XCTAssertFalse(own.isEmpty, "\(p.id) has no row for \"\(text)\": the loop below would check nothing")
                for row in own {
                    // A calculation and an ask row carry what was typed: the provider gives back
                    // the one it issued last, which is this one.
                    XCTAssertEqual(p.item(for: row.item.id)?.id, row.item.id, "\(p.id) cannot find its own row again for \"\(text)\"")
                }
            }
        }
        // The ask row found again is the one for the text typed last.
        _ = h.rows("ask first question")
        let ask = h.rows("ask second question").first { $0.item.kind == .aiPrompt }!
        XCTAssertEqual(h.registrar.providers.first { $0.id == "ai" }?.item(for: ask.item.id)?.payload, .text("second question"))
    }
}
