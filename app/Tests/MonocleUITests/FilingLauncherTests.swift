import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// The launcher's side of filing (SPEC 24, design/WAVE6.md "move-copy-to-folder"): background
/// work that reports to its notice later, Right arrow into a destination's subfolders, the
/// header sentence of the selected destination, and the parent shown only on shared names.
/// Generic `Action` hooks, so the actions here are plain closures; nothing touches the disk.
@MainActor
final class FilingLauncherTests: XCTestCase {
    private let host = RecordingHost()
    private let ranker = RecordingRanker()
    /// What the last run of "Act" was handed to report later with.
    private var update: NoticeUpdate?

    private func controller(_ outcome: @escaping @MainActor (ActionContext) -> ActionOutcome) -> LauncherController {
        let registry = sampleActions()
        registry.register(ClosureActionProvider(context: { _ in
            [Action(id: "act", title: "Act", isDefault: true, perform: outcome)]
        }), for: [.app])
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()], ranker: ranker), actions: registry,
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host)
        c.onRequestHide = { [unowned c] in c.reset() }
        c.scheduleUndoExpiry = { _, _ in {} }
        c.content.list.reduceMotion = { true }
        return c
    }

    /// A launcher whose "Act" starts background work and keeps its reporter.
    private func started() -> LauncherController {
        let c = controller { [unowned self] context in
            update = context.updateNotice
            return .notice(.success("Copying to Invoices"))
        }
        c.type("sa")
        c.handle(.returnKey)
        return c
    }

    private var undo: Action { Action(id: "undo", title: "Undo Copy", countsAsPick: false) { _ in .keepOpen } }

    private func headerName(_ c: LauncherController) -> String? {
        if case .item(let h) = c.content.header { return h.name }
        return nil
    }

    // MARK: Background work reports to its notice

    func testBackgroundWorkUpdatesItsNoticeThenEndsWithItsUndo() throws {
        let c = started()
        XCTAssertEqual(c.notice?.message, "Copying to Invoices")
        let report = try XCTUnwrap(update)
        report(.success("Copying 3 of 7 \u{00B7} 42%"))
        XCTAssertEqual(c.notice?.message, "Copying 3 of 7 \u{00B7} 42%", "the progress line replaces the message")
        XCTAssertEqual(c.mode, .results, "a progress line changes nothing else")
        report(.success("Copied to Invoices", undo: undo))
        XCTAssertEqual(c.notice?.message, "Copied to Invoices")
        XCTAssertTrue(c.offersUndo, "the end brings the Undo the copy could not offer when it started")
        XCTAssertEqual(c.shownActions.map(\.title), ["Undo Copy"])
    }

    func testAReportForANoticeThatWentIsNotShownButAFailureWaitsForTheNextShow() throws {
        let c = started()
        let report = try XCTUnwrap(update)
        c.type("sab")  // typing ends the notice
        report(.success("Copied to Invoices", undo: undo))
        XCTAssertNil(c.notice, "a late success does not come back over what is showing now")
        XCTAssertFalse(c.offersUndo)

        c.reset()  // the panel hid
        report(.failure("Couldn\u{2019}t copy to Invoices"))
        XCTAssertNil(c.notice)
        c.launcherDidShow()
        XCTAssertEqual(c.notice, .failure("Couldn\u{2019}t copy to Invoices"), "a failure is never only in the log")
        XCTAssertEqual(c.mode, .actions)
        c.launcherDidShow()
        XCTAssertEqual(c.shownActions.count, 1, "shown once")
    }

    func testTheEndDoesNotPushAnUndoUnderAnotherSelectedRow() throws {
        let c = started()
        let report = try XCTUnwrap(update)
        let before = c.selectedItem?.id
        c.handle(.down)
        XCTAssertNotEqual(c.selectedItem?.id, before)
        report(.success("Copied to Invoices", undo: undo))
        XCTAssertFalse(c.offersUndo, "Return on the row now selected must not meet an Undo")
        XCTAssertEqual(c.mode, .results)
    }

    func testAReportNeverTakesOverAnotherActionsNotice() throws {
        var runs = 0
        let c = controller { [unowned self] context in
            runs += 1
            if runs == 1 { update = context.updateNotice; return .notice(.success("Copying to Invoices")) }
            return .notice(.success("Done something else"))
        }
        c.type("sa")
        c.handle(.returnKey)
        let report = try XCTUnwrap(update)
        c.handle(.returnKey)
        XCTAssertEqual(c.notice?.message, "Done something else")
        report(.success("Copying 3 of 7 \u{00B7} 42%"))
        XCTAssertEqual(c.notice?.message, "Done something else")
    }

    // MARK: Destination lists

    private func destination(_ title: String, parent: String, inside: [Action] = []) -> Action {
        var a = Action(id: ActionID(rawValue: "dest:" + parent + "/" + title), title: title, countsAsPick: false) { _ in .keepOpen }
        a.distinguisher = parent
        a.sentence = "Report.pdf \u{2192} Move to \u{2192} \(title)"
        if !inside.isEmpty { a.browse = { _ in .showActions(title: "Folders in \u{201C}\(title)\u{201D}", actions: inside) } }
        return a
    }

    private func listing(_ rows: [Action]) -> LauncherController {
        let c = controller { _ in .showActions(title: "Move \u{201C}Report.pdf\u{201D} to\u{2026}", actions: rows) }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .actions)
        return c
    }

    func testRightArrowBrowsesIntoADestinationAndLeftComesBack() {
        let c = listing([destination("Invoices", parent: "Work", inside: [destination("2025", parent: "Invoices"),
                                                                           destination("2026", parent: "Invoices")]),
                         destination("Other", parent: "Home")])
        XCTAssertTrue(c.browseIntoAction())
        XCTAssertEqual(c.shownActions.map(\.title), ["2025", "2026"])
        XCTAssertEqual(c.actionDepth, 2)
        XCTAssertFalse(c.browseIntoAction(), "nothing inside 2025")
        XCTAssertTrue(c.browseOutOfAction())
        XCTAssertEqual(c.shownActions.map(\.title), ["Invoices", "Other"])
        XCTAssertFalse(c.browseOutOfAction(), "the list Return opened is left with Escape, not Left arrow")
        c.handle(.down)
        XCTAssertFalse(c.browseIntoAction(), "a row without subfolders: Right arrow moves the caret")
    }

    func testTheHeaderSaysTheSelectedDestinationsSentence() {
        let c = listing([destination("Invoices", parent: "Work"), destination("Other", parent: "Home")])
        XCTAssertEqual(headerName(c), "Report.pdf \u{2192} Move to \u{2192} Invoices")
        c.handle(.down)
        XCTAssertEqual(headerName(c), "Report.pdf \u{2192} Move to \u{2192} Other")
    }

    func testOnlyDestinationsThatShareANameShowTheirParent() {
        let c = listing([destination("Invoices", parent: "Work"), destination("Invoices", parent: "Home"),
                         destination("Other", parent: "Home")])
        XCTAssertEqual(c.content.list.shownModels.map(\.subtitle), ["Work", "Home", ""])
    }
}
