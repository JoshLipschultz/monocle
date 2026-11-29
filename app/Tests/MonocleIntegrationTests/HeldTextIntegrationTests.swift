import Foundation
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleSelection
@testable import MonocleUI

/// Wave 6's held text among every real module (design/WAVE6.md, Stream B): the real calculator
/// answers held text, the real templates take it, and nothing is opened or fetched.
@MainActor
final class HeldTextIntegrationTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness(appNames: fixtureAppNames + ["Claude", "Summit"]) }
    override func tearDown() async throws { h.remove(); h = nil }

    private func launcher(_ send: InstantSend) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        send.session.liveSubject = { [weak c] in c?.subject }
        return c
    }

    private func hold(_ text: String) throws -> (LauncherController, InstantSend) {
        let send = try XCTUnwrap(h.instantSend)
        let c = launcher(send)
        c.present(subject: InstantSendFixture.pickUp(text: text, in: send))
        return (c, send)
    }

    func testHeldMathsIsAnsweredByTheCalculatorAndReturnCopiesIt() throws {
        let requests = h.transport.requests
        let (c, _) = try hold("1,299 * 0.8")
        XCTAssertEqual(c.subject?.answer, "1,039.2")
        guard case .item(let header) = c.content.header else { return XCTFail("no header") }
        XCTAssertEqual(header.name, "= 1,039.2")
        XCTAssertEqual(c.selectedItem?.kind, .calculation)
        XCTAssertEqual(c.selectedItem?.title, "1,039.2")
        c.handle(.returnKey)
        XCTAssertEqual(h.actionHost.effects, [.copy("1,039.2")])
        XCTAssertEqual(h.transport.requests, requests, "a hold never fetches rates")
    }

    func testAHeldAmountIsConvertedFromTheCachedRates() throws {
        let requests = h.transport.requests
        let (c, _) = try hold("45 eur")
        // The harness's region is en_US: the amount is shown in dollars, from the rates already loaded.
        XCTAssertTrue(c.subject?.answer?.hasSuffix("USD") ?? false, "\(String(describing: c.subject?.answer))")
        XCTAssertEqual(h.transport.requests, requests)
    }

    func testHeldWordsAndALoneNumberHaveNoAnswer() throws {
        for text in ["hello world", "42"] {
            let (c, _) = try hold(text)
            XCTAssertNil(c.subject?.answer, text)
            XCTAssertNotEqual(c.selectedItem?.kind, .calculation, text)
        }
    }

    func testSumPutsTheTemplateBeforeSummitAndReturnPrefillsClaudeUnlearned() throws {
        let (c, _) = try hold("Monocle is a launcher for the Mac.")
        c.type("sum")
        XCTAssertEqual(c.selectedItem?.title, "Summarise with Claude")
        XCTAssertTrue(c.results.contains { $0.item.title == "Summit" })
        let row = try XCTUnwrap(c.selectedItem)
        c.handle(.returnKey)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("\(h.actionHost.effects)") }
        XCTAssertEqual(url.scheme, "claude")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "Summarise in 5 short bullets:\n\nMonocle is a launcher for the Mac.")
        XCTAssertFalse(h.pipeline.ranker.hasMemory(of: row.id, query: "sum"), "a template send is not learned")
    }

    func testTheHeldTextTabListWithEveryModule() throws {
        let (c, _) = try hold("hello world")
        c.handle(.tab)
        let titles = c.shownActions.map(\.title)
        XCTAssertEqual(titles.first, "Copy")
        XCTAssertEqual(titles[1], "Summarise with Claude", "\(titles)")
        XCTAssertTrue(titles.contains("UPPERCASE"))
        XCTAssertTrue(titles.contains("Large Type"))
        XCTAssertFalse(titles.contains { $0.hasPrefix("Forget") }, "\(titles)")
    }

    func testNoTemplateRowsWithoutASubject() {
        h.pipeline.setQuery("sum")
        XCTAssertFalse(h.pipeline.results.contains { $0.item.kind == ItemKind("ai.template") })
    }
}
