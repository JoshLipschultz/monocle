import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
import TextKit
@testable import MonocleSelection
@testable import MonocleUI

/// Held text (design/WAVE6.md, Stream B) through the real `LauncherController`: the answer in the
/// header and as the first row, the Tab list's copies, transforms and Large Type, and the
/// transforms' results worked out only for rows on screen. Everything lands in `RecordingActionHost`.
@MainActor
final class InstantSendTextTargetsTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private var send: InstantSend!
    private var launcher: LauncherController!
    private let host = RecordingActionHost()
    /// What the fake calculator answers, by text.
    private var answers: [String: CalcAnswer] = [:]
    private var calculations: [String] = []
    private var templateCalls: [HeldSubject] = []

    override func setUp() async throws {
        storage = TemporaryStorage.make()
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        var environment = makeEnvironment()
        environment.calculate = { [unowned self] text in
            calculations.append(text)
            return answers[text]
        }
        environment.templateActions = { [unowned self] held in
            templateCalls.append(held)
            return [Action(id: "ai.template:0", title: "Summarise with Claude", countsAsPick: false) { _ in .dismiss }]
        }
        InstantSendModule.register(in: registrar, environment: environment)
        registrar.add(provider: DestinationRows([DestinationRows.app(Fixture.viewer)]))
        InstantSendTargetsModule.register(in: registrar)
        send = try XCTUnwrap(registrar.service(InstantSend.self))
        launcher = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: registrar.makePipeline(),
                                      actions: registrar.actions, icons: IconCache(renderer: { _, _ in nil }), actionHost: host,
                                      clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0)
        send.session.liveSubject = { [unowned self] in self.launcher.subject }
    }

    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    /// Holds `text` as a hold would, and shows it.
    @discardableResult
    private func hold(_ text: String) -> LauncherSubject {
        let item = SelectedItem.text(text)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName, files: [], hold: 3)!
        let shown = send.session.begin(made.subject, made.contents, sourceApp: "Notes")
        launcher.present(subject: shown)
        return shown
    }

    private var headerItem: HeaderItem? {
        if case .item(let item) = launcher.content.header { return item }
        return nil
    }

    private let product = CalcAnswer(display: "1,039.2", plain: "1039.2", expression: "1,299 * 0.8")

    // MARK: Instant Calculate

    func testAnAnswerIsInTheHeaderAndIsTheSelectedFirstRow() throws {
        answers["1,299 * 0.8"] = product
        let subject = hold("1,299 * 0.8")
        XCTAssertEqual(calculations, ["1,299 * 0.8"], "one parse, at present time")
        XCTAssertEqual(subject.answer, "1,039.2")
        XCTAssertEqual(headerItem?.name, "= 1,039.2")
        XCTAssertEqual(headerItem?.notice, HeaderNotice(message: subject.title, isFailure: false), "the held text, dimmed under it")
        XCTAssertEqual(headerItem?.sends, false, "Return copies the answer: no Send badge")
        let row = try XCTUnwrap(launcher.selectedItem)
        XCTAssertEqual(row.kind, .calculation)
        XCTAssertEqual(row.title, "1,039.2")
        XCTAssertEqual(row.subtitle, "1,299 \u{00D7} 0.8 \u{00B7} Return copies")
        launcher.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("1,039.2")])
        XCTAssertNil(launcher.subject, "Return copied and hid")
    }

    /// ⌥Return reaches the launcher as Return (the field editor's newline-ignoring-field-editor
    /// command): with nothing written back into the app this wave, it copies like Return.
    func testOptionReturnCopiesTooOnTheAnswerAndOnATransform() {
        let optionReturn = LauncherController.key(for: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        XCTAssertEqual(optionReturn, .returnKey)
        answers["2+2"] = CalcAnswer(display: "4", plain: "4", expression: "2+2")
        hold("2+2")
        XCTAssertTrue(launcher.selectedItem?.subtitle.hasSuffix("Return copies") ?? false)
        launcher.handle(optionReturn!)
        XCTAssertEqual(host.effects, [.copy("4")])
        hold("hello world")
        launcher.handle(.tab)
        launcher.type("upper")
        launcher.handle(optionReturn!)
        XCTAssertEqual(host.effects, [.copy("4"), .copy("HELLO WORLD")])
    }

    /// Once a destination is typed, Return sends the held text, not the answer, and the header
    /// says so (SPEC 21).
    func testTypingADestinationPutsTheHeldTextBackInTheHeader() {
        answers["1,299 * 0.8"] = product
        let subject = hold("1,299 * 0.8")
        launcher.type("w")
        XCTAssertEqual(headerItem?.name, subject.title)
        XCTAssertEqual(headerItem?.sends, true)
        XCTAssertNil(headerItem?.notice)
        launcher.type("")
        XCTAssertEqual(headerItem?.name, "= 1,039.2")
        launcher.handle(.tab)
        XCTAssertEqual(headerItem?.name, subject.title, "the Tab list's Copy is the held text's")
    }

    func testOldRatesAreNamedOnTheRow() throws {
        answers["45 usd"] = CalcAnswer(display: "41.56 EUR", plain: "41.56", expression: "45 usd in EUR", ratesNote: "Rates from Nov 26, 2026")
        hold("45 usd")
        XCTAssertEqual(launcher.selectedItem?.subtitle, "45 usd in EUR \u{00B7} Rates from Nov 26, 2026 \u{00B7} Return copies")
    }

    func testTextWithoutAnAnswerIsAsBefore() {
        hold("hello world")
        XCTAssertNil(launcher.subject?.answer)
        XCTAssertEqual(headerItem?.name, launcher.subject?.title)
        XCTAssertNil(headerItem?.notice)
        XCTAssertNil(launcher.selectedItem, "no answer row")
    }

    func testTypingLeavesTheAnswerRowToTheEmptyField() {
        answers["2+2"] = CalcAnswer(display: "4", plain: "4", expression: "2+2")
        hold("2+2")
        XCTAssertEqual(launcher.selectedItem?.kind, .calculation)
        launcher.type("s")
        XCTAssertNotEqual(launcher.selectedItem?.kind, .calculation, "typing searches for a destination")
        launcher.type("")
        XCTAssertEqual(launcher.selectedItem?.kind, .calculation)
    }

    func testTheAnswerGoesWithTheSubject() {
        answers["2+2"] = CalcAnswer(display: "4", plain: "4", expression: "2+2")
        hold("2+2")
        launcher.handle(.escape)                 // drops the subject
        XCTAssertNil(launcher.subject)
        XCTAssertNil(send.session.liveAnswer)
        XCTAssertNil(registrar.providers.first { $0.id == HeldTextIDs.answerProvider }?.item(for: HeldTextIDs.answerItem))
        XCTAssertNil(launcher.selectedItem)
    }

    func testTheTabListOffersTheThreeCopies() throws {
        answers["1,299 * 0.8"] = product
        hold("1,299 * 0.8")
        launcher.handle(.tab)
        let list = launcher.shownActions
        XCTAssertEqual(Array(list.map(\.title).prefix(5)),
                       ["Copy", "Copy Result", "Copy Without Formatting", "Copy Expression and Result", "Summarise with Claude"])
        XCTAssertEqual(list[1...3].map { $0.detail?.text }, ["1,039.2", "1039.2", "1,299 \u{00D7} 0.8 = 1,039.2"])
        launcher.type("expression")
        launcher.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("1,299 \u{00D7} 0.8 = 1,039.2")])
    }

    // MARK: Text transforms

    private func titles(holding text: String) -> [String] {
        hold(text)
        launcher.handle(.tab)
        return launcher.shownActions.map(\.title)
    }

    func testTheHeldTextListInOrder() {
        let list = titles(holding: "Hello World")
        XCTAssertEqual(list.first, "Copy")
        XCTAssertEqual(list[1], "Summarise with Claude", "templates after Copy (and any answer)")
        XCTAssertEqual(templateCalls, [.text("Hello World", app: "Notes")])
        let upper = try? XCTUnwrap(list.firstIndex(of: "UPPERCASE"))
        let large = try? XCTUnwrap(list.firstIndex(of: "Large Type"))
        XCTAssertLessThan(upper ?? 99, large ?? 0)
        XCTAssertEqual(Array(list.suffix(4)), ["Large Type", "Speak", "Save as Text File\u{2026}", "Wikipedia"])
        XCTAssertTrue(list.contains("lowercase"))
        XCTAssertFalse(list.contains("Title Case"), "already title case: nothing to change")
        XCTAssertFalse(list.contains { $0.contains("JSON") })
    }

    func testJSONGetsItsRows() {
        let list = titles(holding: "{\"a\": 1}")
        XCTAssertTrue(list.contains("Pretty-Print JSON"), "\(list)")
        XCTAssertTrue(list.contains("Minify JSON"), "\(list)")
        XCTAssertFalse(list.contains("camelCase"))
    }

    func testReturnOnUppercaseCopiesTheResultAndHides() {
        hold("hello world")
        launcher.handle(.tab)
        launcher.type("upper")
        XCTAssertEqual(launcher.shownActions.first?.title, "UPPERCASE")
        launcher.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("HELLO WORLD")])
        XCTAssertNil(launcher.subject)
    }

    func testTypingB64NarrowsToTheBase64Rows() {
        hold("aGVsbG8=")
        launcher.handle(.tab)
        launcher.type("b64")
        XCTAssertEqual(launcher.shownActions.map(\.title), ["Base64 Encode", "Base64 Decode"])
        XCTAssertEqual(launcher.shownActions[1].detail?.text, "hello")
    }

    func testResultsAreWorkedOutOnlyForRowsOnScreen() {
        hold("hello big world")
        launcher.handle(.tab)                 // the list is drawn: nine rows
        func transforms(_ list: some Sequence<Action>) -> [TextTransform] {
            list.compactMap { TextTransform(rawValue: $0.id.rawValue.replacingOccurrences(of: "instantSend.transform:", with: "")) }
        }
        let shown = transforms(launcher.shownActions)
        let onScreen = transforms(launcher.shownActions.prefix(9))
        // For this text every transform decided by its result is shown (none was worked out and hidden).
        let decidedAtBuild = shown.filter(\.needsResultToDecide).count
        let lazyOnScreen = onScreen.filter { !$0.needsResultToDecide }.count
        XCTAssertGreaterThan(shown.filter { !$0.needsResultToDecide }.count, lazyOnScreen, "some lazy rows are below the fold")
        XCTAssertEqual(send.session.transformComputations, decidedAtBuild + lazyOnScreen)
        // Drawing again costs nothing: the results are kept for the subject.
        launcher.handle(.down)
        XCTAssertEqual(send.session.transformComputations, decidedAtBuild + lazyOnScreen)
    }

    /// A long list of lines builds its Tab list without sorting it (SPEC 14): Sort Lines is listed
    /// from an in-order check, and the sort runs only when its row is drawn.
    func testALongListOfLinesIsNotSortedToBuildTheList() {
        let text = (0..<2_400).map { String(format: "%03d", (2_400 - $0) % 1_000) }.joined(separator: "\n")
        XCTAssertLessThanOrEqual(text.utf16.count, InstantSendTextTargets.transformLimit)
        hold(text)
        let list = InstantSendTextTargets.transforms(text, session: send.session)
        let decidedNow = TextTransform.allCases.filter { $0.needsResultToDecide && $0.mayApply(to: text) }.count
        XCTAssertEqual(send.session.transformComputations, decidedNow, "only the rows decided by their result")
        let sort = list.first { $0.id == HeldTextIDs.transform(.sortLines) }
        XCTAssertEqual(sort?.detail?.text.hasPrefix("000 000 001"), true)
        XCTAssertEqual(send.session.transformComputations, decidedNow + 1, "sorted once, when drawn")
        let tooLong = String(repeating: "x", count: InstantSendTextTargets.transformLimit + 1)
        XCTAssertTrue(InstantSendTextTargets.transforms(tooLong, session: send.session).isEmpty)
    }

    /// A row that would change nothing is not listed, for the commonest selections too.
    func testRowsThatChangeNothingAreNotListed() {
        XCTAssertFalse(titles(holding: "hello").contains("URL Encode"), "a plain word has nothing to encode")
        XCTAssertFalse(titles(holding: "hello_world").contains("snake_case"))
        XCTAssertFalse(titles(holding: "hello-world").contains("kebab-case"))
        XCTAssertFalse(titles(holding: "b\nc").contains("Sort Lines"), "already in order")
        XCTAssertTrue(titles(holding: "c\nb").contains("Sort Lines"))
    }

    func testLargeTypeSpeakAndSave() {
        for (title, effect) in [("Large Type", RecordingActionHost.Effect.largeType("Meeting notes for Thursday the 4th")),
                                ("Speak", .speak("Meeting notes for Thursday the 4th")),
                                ("Save as Text", .saveText("Meeting notes for Thursday the 4th",
                                                           suggestedName: "Meeting notes for Thursday the.txt"))] {
            host.effects = []
            hold("Meeting notes for Thursday the 4th")
            launcher.handle(.tab)
            launcher.type(title.lowercased())
            launcher.handle(.returnKey)
            XCTAssertEqual(host.effects, [effect], title)
            XCTAssertNil(launcher.subject, title)
        }
    }

    func testTransformsAreNotSendTargetsAndNotLearned() throws {
        hold("hello world")
        launcher.type("t")
        XCTAssertFalse(launcher.results.contains { $0.item.title.contains("Title Case") }, "transforms live in the Tab list only")
        launcher.type("")
        launcher.handle(.tab)
        XCTAssertTrue(launcher.shownActions.allSatisfy { !$0.countsAsPick })
    }
}

/// The controller hands the answered subject to the panel.
@MainActor
final class InstantSendHeldAnswerHoldTests: XCTestCase {
    func testAHoldOfTextThatIsMathsPresentsTheAnswer() async {
        var environment = makeEnvironment()
        environment.calculate = { $0 == "hello there" ? CalcAnswer(display: "42", plain: "42", expression: "6*7") : nil }
        let notes = SourceApp(bundleID: "com.apple.Notes", name: "Notes")
        let rig = HoldRig(frontmost: notes, environment: environment)
        rig.readsText = true
        await rig.hold()
        XCTAssertEqual(rig.panel.presented.last?.answer, "42")
        XCTAssertEqual(rig.send.session.holding, .text("hello there", app: "Notes"))
    }
}
