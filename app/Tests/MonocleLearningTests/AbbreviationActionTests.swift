import XCTest
import LearningKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleLearning

/// "Assign Abbreviation…" beside Forget (SPEC 24): the action list's input, the clash check,
/// Change… and Remove, and abbreviations outliving Forget Everything.
@MainActor
final class AbbreviationActionTests: XCTestCase {
    private var storage: StorageRoot!
    override func setUp() async throws { storage = TemporaryStorage.make("monocle-abbreviation-actions") }
    override func tearDown() async throws { TemporaryStorage.remove(storage) }

    private func actions(_ rig: Rig, _ item: Item) -> [Action] {
        rig.registrar.actions.actions(for: item, query: "bud", host: rig.host)
    }

    private func assign(_ rig: Rig, _ text: String, to item: Item) throws -> ActionOutcome {
        let assign = try XCTUnwrap(actions(rig, item).first { $0.id == .assignAbbreviation })
        guard case .showActions(let title, let list) = assign.perform(ActionContext(item: item, query: "bud", host: rig.host)) else {
            XCTFail("a list whose field is the input"); return .dismiss
        }
        XCTAssertEqual(title, "Abbreviation for \(item.title)", "the field's placeholder")
        let save = try XCTUnwrap(list.first)
        XCTAssertTrue(save.takesText)
        XCTAssertFalse(save.countsAsPick)
        return save.perform(ActionContext(item: item, query: "bud", host: rig.host, input: text))
    }

    func testAssigningSavesItAndSaysSo() throws {
        let rig = Rig(storage: storage)
        let budget = try XCTUnwrap(rig.row("Budget.xlsx", for: "bud")).item
        let offer = try XCTUnwrap(actions(rig, budget).first { $0.id == .assignAbbreviation })
        XCTAssertEqual(offer.title, "Assign Abbreviation\u{2026}")
        XCTAssertEqual(offer.icon, .symbol("textformat.abc"))
        XCTAssertTrue(offer.opensList)
        XCTAssertEqual(try assign(rig, "tax", to: budget), .notice(.success("Typing \u{201C}tax\u{201D} now opens Budget.xlsx")))
        XCTAssertEqual(rig.registrar.abbreviations.itemID(forQuery: "tax"), budget.id)
        XCTAssertEqual(rig.pipeline.setQuery("tax").first?.item.id, budget.id, "typing it puts the item first")

        // An existing one shows as such, with Change… and Remove.
        let shown = try XCTUnwrap(actions(rig, budget).first { $0.id == .assignAbbreviation })
        XCTAssertEqual(shown.title, "Abbreviation: tax")
        guard case .showActions(_, let sub) = shown.perform(ActionContext(item: budget, query: "", host: rig.host)) else {
            return XCTFail("a sub-list")
        }
        XCTAssertEqual(sub.map(\.title), ["Change\u{2026}", "Remove"])
        XCTAssertEqual(sub[1].perform(ActionContext(item: budget, query: "", host: rig.host)),
                       .notice(.success("\u{201C}tax\u{201D} no longer opens Budget.xlsx")))
        XCTAssertNil(rig.registrar.abbreviations.itemID(forQuery: "tax"))
    }

    func testARefusedAbbreviationIsAFailureNoticeAndStoresNothing() throws {
        let rig = Rig(storage: storage)
        let budget = try XCTUnwrap(rig.row("Budget.xlsx", for: "bud")).item
        let chess = try XCTUnwrap(rig.row("Chess", for: "ch")).item
        XCTAssertEqual(try assign(rig, "ch", to: chess), .notice(.success("Typing \u{201C}ch\u{201D} now opens Chess")))
        XCTAssertEqual(try assign(rig, "CH", to: budget), .notice(.failure("\u{201C}ch\u{201D} already opens Chess")))
        XCTAssertEqual(try assign(rig, "two words", to: budget), .notice(.failure("An abbreviation can\u{2019}t contain spaces")))
        XCTAssertNil(rig.registrar.abbreviations.abbreviation(for: budget.id))
    }

    func testHiddenForPassingContentAndForRowsThatStandForTheText() {
        let rig = Rig(storage: storage)
        for kind in [MonocleCore.ItemKind.clipboard, .calculation, .text, ItemKind("ai.prompt")] {
            let item = Item(id: ItemID(provider: "x", key: "1"), kind: kind, title: "x")
            XCTAssertFalse(actions(rig, item).contains { $0.id == .assignAbbreviation }, kind.rawValue)
        }
        let fallback = Item(id: ItemID(provider: "websearch", key: "fallback:google"), kind: .webSearch, title: "Search Google for “x”")
        XCTAssertFalse(actions(rig, fallback).contains { $0.id == .assignAbbreviation })
    }

    func testTheyPersistAcrossARelaunchAndOutliveForgetEverything() throws {
        let rig = Rig(storage: storage)
        let budget = try XCTUnwrap(rig.row("Budget.xlsx", for: "bud")).item
        _ = try assign(rig, "tax", to: budget)
        rig.pick("Budget.xlsx", for: "bud")
        rig.ranker.resetAll()
        XCTAssertEqual(rig.registrar.abbreviations.itemID(forQuery: "tax"), budget.id, "hand-made: Forget Everything keeps them")
        XCTAssertTrue(LearningSettingsPage.resetQuestion.detail.contains("Abbreviations you assigned are kept"))

        let relaunched = Rig(storage: storage)
        XCTAssertEqual(relaunched.registrar.abbreviations.itemID(forQuery: "tax"), budget.id, "read back from the same storage")
        XCTAssertEqual(relaunched.pipeline.setQuery("tax").first?.item.id, budget.id)
    }
}
