import XCTest
import MonocleCore
import MonocleTestSupport
import CalcKit
@testable import MonocleCalc

@MainActor
final class CalcActionsTests: XCTestCase {
    private func run(_ id: ActionID, on item: Item, query: String, in f: CalcFixture, host: RecordingActionHost) throws -> ActionOutcome {
        let action = try XCTUnwrap(f.registrar.actions.actions(for: item, query: query, host: host).first { $0.id == id })
        return action.perform(ActionContext(item: item, query: query, host: host))
    }

    func testReturnCopiesTheResultAsShownAndDismisses() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let host = RecordingActionHost()
        let item = try XCTUnwrap(f.row("1234.5 * 2"))
        let action = try XCTUnwrap(f.registrar.actions.defaultAction(for: item, query: "1234.5 * 2", host: host))
        XCTAssertEqual(action.id, "copyResult")
        XCTAssertEqual(action.title, "Copy Result")
        XCTAssertEqual(action.subtitle, "2,469")
        XCTAssertTrue(action.isDefault)
        XCTAssertFalse(action.needsConfirmation)
        XCTAssertEqual(host.effects, [], "building the list does nothing")
        XCTAssertEqual(action.perform(ActionContext(item: item, query: "1234.5 * 2", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.copy("2,469")])
    }

    func testActionListAndCopyNumber() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let host = RecordingActionHost()
        let item = try XCTUnwrap(f.row("5 km in miles"))
        let list = f.registrar.actions.actions(for: item, query: "5 km in miles", host: host)
        XCTAssertEqual(list.map(\.id), ["copyResult", "copyNumber", "continueCalculating"])
        XCTAssertEqual(list.map(\.title), ["Copy Result", "Copy Number", "Continue Calculating"])
        XCTAssertEqual(list.map(\.subtitle), ["3.106855961 mi", "3.106855961", "Puts the result in the search field"])
        XCTAssertEqual(list.filter(\.isDefault).map(\.id), ["copyResult"])
        XCTAssertTrue(list.allSatisfy { !$0.countsAsPick && !$0.needsConfirmation })
        for action in list {
            guard case .symbol(let name) = action.icon else { return XCTFail("\(action.id) has no symbol") }
            XCTAssertFalse(name.isEmpty)
        }
        XCTAssertEqual(try run("copyNumber", on: item, query: "5 km in miles", in: f, host: host), .dismiss)
        XCTAssertEqual(host.effects, [.copy("3.106855961")])
    }

    func testCopyNumberIsOfferedOnlyWhenItDiffers() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let host = RecordingActionHost()
        let plain = try XCTUnwrap(f.row("2+2"))
        XCTAssertEqual(f.registrar.actions.actions(for: plain, query: "2+2", host: host).map(\.id), ["copyResult", "continueCalculating"])
        let grouped = try XCTUnwrap(f.row("2^10"))
        XCTAssertEqual(f.registrar.actions.actions(for: grouped, query: "2^10", host: host).map(\.id),
                       ["copyResult", "copyNumber", "continueCalculating"])
    }

    func testContinueCalculatingPutsTheResultBackAsTheQuery() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        f.registrar.provide(CurrencyRateSource.self, FakeRates())
        let host = RecordingActionHost()
        let pipeline = f.pipeline()
        let cases: [(String, String, String)] = [
            ("1234.5 * 2", "2,469", "2,469 / 3"),
            ("=1234.5 * 2", "=2,469", "=2,469 / 3"),
            ("5 km in miles", "3.106855961 mi", "3.106855961 mi in km"),
            ("100 usd in eur", "92.35 EUR", "92.35 EUR in gbp"),
            ("72 f to c", "22.22222222 °C", "22.22222222 °C to k"),
        ]
        for (typed, back, next) in cases {
            let item = try XCTUnwrap(pipeline.setQuery(typed).first?.item, typed)
            XCTAssertEqual(try run("continueCalculating", on: item, query: typed, in: f, host: host), .setQuery(back), typed)
            // The text put back is something to carry on from: it reads, and a further step answers.
            XCTAssertTrue(f.provider.canRead(back.hasPrefix("=") ? String(back.dropFirst()) : back), back)
            XCTAssertEqual(pipeline.setQuery(next).count, 1, next)
        }
        XCTAssertEqual(pipeline.setQuery("2,469 / 3").first?.item.title, "823")
        XCTAssertEqual(host.effects, [], "nothing is copied or opened")
    }

    func testContinueFallsBackToTheNumberWhenTheDisplayDoesNotReadBack() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let host = RecordingActionHost()
        // A row whose title the calculator cannot read: the bare number goes back instead.
        let item = Item(id: CalcProvider.answerID, kind: .calculation, title: "12 parsecs?", subtitle: "x", payload: .text("12"))
        XCTAssertEqual(try run("continueCalculating", on: item, query: "x", in: f, host: host), .setQuery("12"))
    }

    func testOtherModulesActionsNeverTakeReturn() throws {
        let f = CalcFixture(); defer { f.tearDown() }
        let host = RecordingActionHost()
        f.registrar.actions.registerForAllKinds(ClosureActionProvider { _, _ in
            [Action(id: "askAssistant", title: "Ask") { _ in .dismiss }]
        })
        f.registrar.add(actions: ClosureActionProvider { _, _ in [Action(id: "pin", title: "Pin") { _ in .keepOpen }] }, for: [.calculation])
        let item = try XCTUnwrap(f.row("2^10"))
        XCTAssertEqual(f.registrar.actions.actions(for: item, query: "2^10", host: host).map(\.id),
                       ["copyResult", "copyNumber", "continueCalculating", "pin", "askAssistant"])
        // Rows of the kind from another provider are not ours to act on.
        let foreign = Item(id: ItemID(provider: "other", key: "x"), kind: .calculation, title: "1")
        XCTAssertEqual(f.registrar.actions.actions(for: foreign, query: "x", host: host).map(\.id), ["pin", "askAssistant"])
    }
}
