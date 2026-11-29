import XCTest
@testable import MonocleCore

/// The Instant Send rule for selected text (SPEC 20, `QueryPipeline.subjectQueryTargets`): for an
/// abbreviation, rows that take the text as their query rank above apps whose names merely
/// match, unless a learned pick says otherwise.
@MainActor
final class SubjectQueryRankingTests: XCTestCase {
    /// An engine's own row as the web search offers it for one letter: in the fallback tier.
    final class Engines: Provider {
        let id: ProviderID = "engines"
        let wikipedia = Item(id: ItemID(provider: "engines", key: "wikipedia"), kind: .webSearch, title: "Wikipedia",
                             scopeEntry: ScopeEntry(provider: "engines", keyword: "w"))
        func query(_ query: Query, into results: inout [Candidate]) {
            guard "wikipedia".hasPrefix(query.text.lowercased()), !query.text.isEmpty else { return }
            results.append(Candidate(item: wikipedia, score: 1, pin: PinLevel.fallback))
        }
        func item(for id: ItemID) -> Item? { id == wikipedia.id ? wikipedia : nil }
    }

    private let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
    private let engines = Engines()
    private let ranker = LearningDouble()
    private lazy var pipeline = QueryPipeline(providers: [apps, engines], ranker: ranker)
    private func takesText(_ row: Item) -> Bool { row.kind == .webSearch }
    private func titles(_ raw: String) -> [String] { pipeline.setQuery(raw).map(\.item.title) }

    func testWithoutASubjectTheAppComesFirst() {
        XCTAssertEqual(titles("w").first, "WhatsApp")
        XCTAssertEqual(titles("w").last, "Wikipedia")
    }

    func testWithTextHeldTheEngineComesBeforeTheApp() {
        pipeline.subjectQueryTargets = { [unowned self] in self.takesText($0) }
        let rows = pipeline.setQuery("w")
        XCTAssertEqual(rows.map(\.item.title).prefix(2), ["Wikipedia", "WhatsApp"])
        XCTAssertEqual(rows[0].pin, PinLevel.subjectQuery)
        XCTAssertEqual(titles("wi").first, "Wikipedia")
    }

    func testALearnedPickOfTheAppStillWins() {
        let whatsApp = apps.makeItem("WhatsApp")
        ranker.picks["w"] = [whatsApp.id: 2]                 // picked twice running: an override for "w"
        pipeline.subjectQueryTargets = { [unowned self] in self.takesText($0) }
        XCTAssertEqual(titles("w").prefix(2), ["WhatsApp", "Wikipedia"])
        // Only for the text it was taught under.
        XCTAssertEqual(titles("wi").first, "Wikipedia")
    }

    func testLongerTextIsLeftToTheTextScore() {
        pipeline.subjectQueryTargets = { _ in true }
        let plain = QueryPipeline(providers: [apps, engines], ranker: LearningDouble())
        XCTAssertEqual(pipeline.setQuery("wiki").map(\.item.id), plain.setQuery("wiki").map(\.item.id))
        XCTAssertTrue(pipeline.results.allSatisfy { $0.pin != PinLevel.subjectQuery })
    }

    func testClearingTheHookRestoresTheOrder() {
        let before = titles("w")
        pipeline.subjectQueryTargets = { [unowned self] in self.takesText($0) }
        XCTAssertNotEqual(titles("w"), before)
        pipeline.subjectQueryTargets = nil
        XCTAssertEqual(titles("w"), before)
    }

    func testAProviderRefreshKeepsTheRule() {
        pipeline.subjectQueryTargets = { [unowned self] in self.takesText($0) }
        pipeline.setQuery("w")
        let rows = pipeline.refresh(changed: "engines")
        XCTAssertEqual(rows.first?.item.title, "Wikipedia")
        XCTAssertEqual(rows.first?.pin, PinLevel.subjectQuery)
    }
}
