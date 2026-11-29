import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI
@testable import MonocleFiles

/// Helpful No Results with every module registered (SPEC 24): text that finds nothing real gets
/// the fallback searches, then Ask Claude, then at most one honest reason.
@MainActor
final class NoResultsIntegrationTests: XCTestCase {
    private var harnesses: [AppHarness] = []

    override func tearDown() async throws {
        for h in harnesses { h.remove() }
        harnesses = []
    }

    private func harness(fileSearch: Bool) async -> AppHarness {
        let h = await AppHarness(fileSearch: fileSearch)
        harnesses.append(h)
        return h
    }

    private func launcher(_ h: AppHarness) -> LauncherController {
        let c = LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                                   actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                                   actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
        c.ask.handoff = h.registrar.service(AskHandoff.self)
        return c
    }

    private static let unmatched = "xqzvj"

    func testWithFileSearchOffAnUnmatchedTextGetsFallbacksAskClaudeAndOneReason() async throws {
        let h = await harness(fileSearch: false)
        let c = launcher(h)
        c.type(Self.unmatched)
        let kinds = c.results.map(\.item.kind)
        let firstReason = try XCTUnwrap(kinds.firstIndex(of: .noMatchReason))
        XCTAssertTrue(kinds.prefix(while: { $0 == .webSearch }).count >= 1, "the fallback searches come first: \(kinds)")
        XCTAssertEqual(kinds.filter { $0 == .noMatchReason }.count, 1, "exactly one reason")
        XCTAssertEqual(firstReason, kinds.count - 1, "the reason is the last row")
        let ask = try XCTUnwrap(c.results.first { $0.item.kind == ItemKind("ai.prompt") })
        XCTAssertTrue(ask.item.title.hasPrefix("Ask Claude"), ask.item.title)
        XCTAssertEqual(c.results.filter { $0.item.kind == ItemKind("ai.prompt") }.count, 1, "Claude's alone")
        XCTAssertEqual(c.results.last?.item.title, "Files aren\u{2019}t searched")
        XCTAssertEqual(c.results.last?.pin, PinLevel.noMatch)

        // Selecting the reason keeps the header honest: the field (a search of the text), not
        // the reason as if it were what was found.
        c.handle(.end)
        if case .item(let header) = c.content.header {
            XCTAssertNotEqual(header.name, "Files aren\u{2019}t searched")
        }
        // Typing something that matches takes the rows away at once.
        c.type("Safari")
        XCTAssertFalse(c.results.contains { $0.pin == PinLevel.noMatch })
    }

    func testWithFileSearchOnAndIndexedThereIsNoReasonRow() async throws {
        let h = await harness(fileSearch: true)
        let c = launcher(h)
        c.type(Self.unmatched)
        XCTAssertFalse(c.results.contains { $0.item.kind == .noMatchReason }, "\(c.results.map(\.item.title))")
        XCTAssertTrue(c.results.contains { $0.item.kind == ItemKind("ai.prompt") }, "Ask Claude is still offered")
    }

    func testTextThatReadsAsMathsGetsNoNoMatchRows() async throws {
        let h = await harness(fileSearch: false)
        let c = launcher(h)
        c.type("100 usd in")
        XCTAssertFalse(c.results.contains { $0.pin == PinLevel.noMatch }, "nothing under a conversion being typed")
    }

    func testTabOnTheAskRowEntersAskMode() async throws {
        let h = await harness(fileSearch: false)
        let c = launcher(h)
        c.type(Self.unmatched)
        let row = try XCTUnwrap(c.results.firstIndex { $0.item.kind == ItemKind("ai.prompt") })
        for _ in 0..<row { c.handle(.down) }
        c.handle(.tab)
        XCTAssertTrue(c.ask.isActive, "the ask-mode entry, as any Ask row")
    }
}
