import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// A provider that only explains: one reason row for text that finds nothing, counted, and a
/// helping row of its own (as MonocleAI's Ask Claude).
@MainActor
private final class ReasonProvider: Provider {
    let id: ProviderID = "reasons"
    var reason = "Files aren\u{2019}t searched"
    var helps = true
    private(set) var asked = 0
    func query(_ query: Query, into results: inout [Candidate]) {}
    func noMatchRows(for query: Query, into results: inout [Candidate]) {
        asked += 1
        if helps {
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "ask"), kind: .text, title: "Ask about “\(query.text)”"),
                                     score: 0))
        }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "why"), kind: .noMatchReason, title: reason,
                                            subtitle: "Turn on in Settings…", icon: .symbol("lock")), score: 0))
        // A second reason is one too many: the pipeline keeps the first.
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "why2"), kind: .noMatchReason, title: "Another reason"),
                                 score: 0))
    }
}

/// A fallback row for any text, as the web search's "Search Google for …".
@MainActor
private final class FallbackProvider: Provider {
    let id: ProviderID = "fallback"
    func query(_ query: Query, into results: inout [Candidate]) {
        guard !query.text.isEmpty else { return }
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "g"), kind: .webSearch, title: "Search for “\(query.text)”"),
                                 score: 1, pin: PinLevel.fallback))
    }
}

@MainActor
final class NoResultsRowsTests: XCTestCase {
    private func titles(_ c: LauncherController) -> [String] { c.results.map(\.item.title) }

    func testTheRowsComeOnceTheTextHasStoodUnderTheFallbacksWithOneReason() {
        let timer = ManualSettleTimer()
        let reasons = ReasonProvider()
        let rig = Rig(theme: .fallback, extraProviders: [FallbackProvider(), reasons], settleDelay: 0.35, timer: timer)
        let c = rig.controller
        c.type("zzq")
        XCTAssertEqual(titles(c), ["Search for “zzq”"], "nothing more while the text may still change")
        XCTAssertEqual(reasons.asked, 0, "never asked on a keystroke")
        timer.fire()
        XCTAssertEqual(titles(c), ["Search for “zzq”", "Ask about “zzq”", "Files aren\u{2019}t searched"])
        XCTAssertEqual(reasons.asked, 1)
        XCTAssertEqual(c.content.list.shownDetails.last?.subtitle, "Turn on in Settings…", "the reason says what fixes it")
        // Typing replaces them at once.
        c.type("sa")
        XCTAssertFalse(c.results.contains { $0.pin == PinLevel.noMatch })
    }

    func testTextWithResultsNeverAsksForReasons() {
        let reasons = ReasonProvider()
        let rig = Rig(theme: .fallback, extraProviders: [FallbackProvider(), reasons])
        rig.controller.type("sa")
        rig.controller.type("saf")
        XCTAssertEqual(reasons.asked, 0, "a real row on top: the no-match path is not entered")
        XCTAssertEqual(rig.controller.results.first?.item.title, "Safari")
    }

    func testOnlyNoMatchRowsKeepTheNoResultsHeaderWhicheverIsSelected() throws {
        let rig = Rig(theme: .fallback, extraProviders: [ReasonProvider()])
        let c = rig.controller
        c.type("zzq")
        XCTAssertEqual(titles(c), ["Ask about “zzq”", "Files aren\u{2019}t searched"])
        guard case .item(let header) = c.content.header else { return XCTFail("an item header") }
        XCTAssertEqual(header.name, LauncherController.noResultsTitle)
        XCTAssertEqual(header.typed, "zzq", "the typed text, in small capitals")
        c.handle(.down)
        guard case .item(let after) = c.content.header else { return XCTFail("an item header") }
        XCTAssertEqual(after.name, LauncherController.noResultsTitle, "a reason is not shown as what was found")
    }

    func testAnIndexChangeBringsTheReasonUpToDate() {
        let reasons = ReasonProvider()
        reasons.helps = false
        let rig = Rig(theme: .fallback, extraProviders: [FallbackProvider(), reasons])
        let c = rig.controller
        c.type("zzq")
        XCTAssertEqual(titles(c).last, "Files aren\u{2019}t searched")
        reasons.reason = "Still indexing"
        c.indexChanged("reasons")
        XCTAssertEqual(titles(c), ["Search for “zzq”", "Still indexing"])
        c.indexChanged()
        XCTAssertEqual(titles(c).filter { $0 == "Still indexing" }.count, 1, "never twice")
    }

    func testNotInsideAScopeNorWithAnInstantSendSubject() {
        let reasons = ReasonProvider()
        let rig = Rig(theme: .fallback, extraProviders: [reasons])
        let c = rig.controller
        c.present(subject: LauncherSubject(item: Item(id: ItemID(provider: "instantSend", key: "1"), kind: .text, title: "hello",
                                                      payload: .text("hello")), title: "hello"))
        c.type("zzq")
        XCTAssertEqual(reasons.asked, 0)
        XCTAssertTrue(c.results.isEmpty)
    }

    func testAPresentedFailureNoticeShowsItsFixAndReturnRunsIt() throws {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1; c.reset() }
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
        let fix = Action(id: "fix", title: "Allow in Privacy & Security…", countsAsPick: false) { ctx in ctx.host.openURL(url); return .dismiss }
        c.type("sa")
        c.present(notice: .failure("Monocle can’t read Finder’s selection", fix: fix))
        XCTAssertEqual(c.itemQuery, "", "what was there before goes")
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.shownActions.map(\.title), ["Allow in Privacy & Security…"])
        guard case .item(let header) = c.content.header else { return XCTFail("an item header") }
        XCTAssertEqual(header.name, "Instant Send")
        XCTAssertEqual(header.notice, HeaderNotice(message: "Monocle can’t read Finder’s selection", isFailure: true))
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [.openURL(url)], "recorded, not opened")
        XCTAssertEqual(hides, 1)
        XCTAssertTrue(rig.ranker.events.isEmpty, "a fix is never learned")
    }

    func testTabOnAPresentedNoticeReturnsToTheResults() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.present(notice: .failure("Something went wrong", fix: Action(id: "fix", title: "Fix") { _ in .dismiss }))
        XCTAssertEqual(c.mode, .actions)
        c.handle(.tab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertNil(c.notice)
    }
}
