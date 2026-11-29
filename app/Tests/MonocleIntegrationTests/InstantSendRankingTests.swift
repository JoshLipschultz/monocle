import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// With selected text held, an abbreviation offers the rows that take the text as their query
/// first (SPEC 20, `PinLevel.subjectQuery`), over every real module and the real learning ranker.
/// As in `Wave4ReviewTests`, a second `SubjectTargets` over the web-search module's real engine
/// table stands in for the app's (the fixture's own has no engines).
@MainActor
final class InstantSendRankingTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.confirm = { _, _ in true }
        c.onRequestHide = { c.reset() }
        send.session.liveSubject = { [weak c] in c?.subject }
        let registrar = h.registrar
        let environment = InstantSendEnvironment(
            transfer: send.environment.transfer, folders: send.environment.folders,
            claudeApplication: { AppHarness.claudeApp },
            engines: { registrar.service(SearchEngineSettingsSource.self)?.engines ?? [] },
            permissions: send.environment.permissions)
        registrar.actions.registerSubjectTargets(SubjectTargets(session: send.session, environment: environment))
        return c
    }

    private func presentText(_ text: String, _ c: LauncherController, _ send: InstantSend) {
        let item = SelectedItem.text(text)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: [], hold: 42)!
        send.session.begin(made.subject, made.contents)
        c.present(subject: made.subject)
    }

    private func titles(_ c: LauncherController) -> [String] { c.results.map(\.item.title) }

    func testWWithTextHeldOffersWikipediaFirst() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        c.type("w")
        XCTAssertEqual(titles(c).first, "WhatsApp", "without a subject the app is first")
        XCTAssertTrue(titles(c).contains("Wikipedia"))

        presentText("the history of the monocle", c, send)
        c.type("w")
        XCTAssertEqual(titles(c).first, "Wikipedia", "\(titles(c))")
        c.handle(.returnKey)
        let url = try XCTUnwrap(h.actionHost.effects.compactMap { if case .openURL(let u) = $0 { return u } else { return nil } }.last)
        XCTAssertEqual(url.host, "en.wikipedia.org")
        XCTAssertTrue(url.absoluteString.contains("monocle"), "Return searched Wikipedia for the selection: \(url)")

        // Escape drops the subject, and the order is the ordinary one again.
        presentText("the history of the monocle", c, send)
        c.clearSubject()
        c.type("w")
        XCTAssertEqual(titles(c).first, "WhatsApp")
    }

    func testALearnedPickOfWhatsAppForWStillWins() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        // Picked twice running for "w", without a subject: the learning ranker's override.
        for _ in 0..<2 {
            c.type("w")
            while c.selectedItem?.title != "WhatsApp" { c.handle(.down) }
            c.handle(.returnKey)
        }
        presentText("the history of the monocle", c, send)
        c.type("w")
        XCTAssertEqual(titles(c).first, "WhatsApp", "\(titles(c))")
        XCTAssertEqual(c.results.first?.pin, PinLevel.learned)
        XCTAssertEqual(titles(c).dropFirst().first, "Wikipedia", "the engine is still next, above the other name matches")
    }

    /// A send the rule put on top is not learned: two text sends to Wikipedia with "w" leave a
    /// bare "w" opening WhatsApp, as before.
    func testSendsTheRuleRaisedDoNotTeachTheBareText() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        c.type("w")
        let plain = c.results.map(\.item.id)
        for _ in 0..<2 {
            presentText("the history of the monocle", c, send)
            c.type("w")
            XCTAssertEqual(titles(c).first, "Wikipedia")
            c.handle(.returnKey)
            c.reset()
        }
        c.type("w")
        XCTAssertEqual(c.results.map(\.item.id), plain, "\(titles(c))")
        XCTAssertEqual(titles(c).first, "WhatsApp")
    }

    func testAFileSubjectLeavesTheOrderAsItIs() throws {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        c.type("w")
        let plain = c.results.map(\.item.id)
        let subject = InstantSendFixture.pickUp([report], in: send)
        send.session.liveSubject = { [weak c] in c?.subject }
        c.present(subject: subject)
        c.type("w")
        XCTAssertEqual(c.results.map(\.item.id), plain)
    }
}
