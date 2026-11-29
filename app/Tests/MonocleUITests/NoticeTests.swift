import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// A clock the test moves by hand.
private final class HandClock: MonocleClock, @unchecked Sendable {
    var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func now() -> Date { date }
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

/// Action notices (SPEC 24, design/WAVE6.md "helpful-no-results": the seam): a failure keeps the
/// panel open with its fix as the one row, a success offers its Undo for six seconds, and the
/// next text change ends either.
@MainActor
final class NoticeTests: XCTestCase {
    private let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
    private let host = RecordingHost()
    private let ranker = RecordingRanker()
    private let clock = HandClock()
    private var hides = 0
    /// The undo expiries scheduled, with whether each was called off.
    private var expiries: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []

    /// A registry whose "Open" on any sample app answers with `outcome`, built per run.
    private func controller(_ outcome: @escaping @MainActor (ActionContext) -> ActionOutcome) -> LauncherController {
        let registry = sampleActions()
        registry.register(ClosureActionProvider(context: { _ in
            [Action(id: "act", title: "Act", isDefault: true, perform: outcome)]
        }), for: [.app])
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()], ranker: ranker), actions: registry,
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host, clock: clock)
        c.onRequestHide = { [unowned self, unowned c] in hides += 1; c.reset() }
        c.scheduleUndoExpiry = { [unowned self] delay, work in
            let i = expiries.count
            expiries.append((delay, work, false))
            return { [unowned self] in expiries[i].cancelled = true }
        }
        c.content.list.reduceMotion = { false }
        return c
    }

    private var fix: Action {
        let url = settingsURL
        return Action(id: "fix", title: "Open Privacy & Security Settings") { ctx in ctx.host.openURL(url); return .dismiss }
    }

    private func undo(_ text: String = "undone") -> Action {
        Action(id: "undo", title: "Undo Move", countsAsPick: false) { ctx in ctx.host.copyToPasteboard(text); return .keepOpen }
    }

    private func headerNotice(_ c: LauncherController) -> HeaderNotice? {
        if case .item(let h) = c.content.header { return h.notice }
        return nil
    }

    // MARK: Failure

    func testAFailureWithAFixStaysOpenWithTheFixAsTheOneRowAndReturnRunsIt() throws {
        let fix = self.fix
        let c = controller { _ in .notice(.failure("Monocle can\u{2019}t read Finder\u{2019}s selection", fix: fix)) }
        c.type("sa")
        let item = try XCTUnwrap(c.selectedItem)
        c.handle(.returnKey)

        XCTAssertEqual(hides, 0, "the panel stays")
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionItem, item, "about the row the action ran on")
        XCTAssertEqual(c.shownActions.map(\.title), ["Open Privacy & Security Settings"])
        XCTAssertEqual(headerNotice(c), HeaderNotice(message: "Monocle can\u{2019}t read Finder\u{2019}s selection", isFailure: true))
        XCTAssertTrue(c.content.isHeaderNoticeShown)
        XCTAssertEqual(ThemeColor.system("systemRedColor"), .systemRed, "the line's red resolves")
        let row = try XCTUnwrap(c.content.list.shownModels.first)
        XCTAssertTrue(row.browsable, "the fix ends in ›")
        XCTAssertEqual(row.hint, "", "no Command-digit beside it")
        XCTAssertTrue(ranker.events.isEmpty, "a failure is not a pick")

        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.openURL(settingsURL)])
        XCTAssertTrue(ranker.events.isEmpty, "the fix answers the notice, not the query")
        XCTAssertEqual(hides, 1)
        XCTAssertNil(c.notice)
    }

    func testAFailureShakesTheRowOnceUnlessReduceMotionIsOn() throws {
        let fix = self.fix
        let c = controller { _ in .notice(.failure("Nope", fix: fix)) }
        c.type("sa")
        c.handle(.returnKey)
        let shake = try XCTUnwrap(c.content.list.shakeAnimation(slot: 0))
        XCTAssertEqual(shake.duration, 0.25, accuracy: 0.001)
        XCTAssertEqual(shake.values as? [CGFloat], [0, -6, 6, -6, 6, 0], "two cycles of 6 pt")
        XCTAssertTrue(shake.isAdditive)

        c.handle(.escape)
        c.content.list.reduceMotion = { true }
        c.handle(.returnKey)
        XCTAssertNotNil(c.notice)
        XCTAssertNil(c.content.list.shakeAnimation(slot: 0), "no shake with Reduce Motion")
    }

    func testFailedIsAFailureNoticeWhoseMessageIsTheRow() throws {
        let c = controller { _ in .failed("Safari is no longer running") }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.notice, .failure("Safari is no longer running"))
        XCTAssertEqual(c.shownActions.map(\.title), ["Safari is no longer running"])
        XCTAssertNil(headerNotice(c), "the row says it; the header does not repeat it")
        XCTAssertFalse(c.content.isHeaderNoticeShown)
        XCTAssertNotNil(c.content.list.shakeAnimation(slot: 0))
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertNil(c.notice)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(hides, 0)
    }

    func testAFailureFromTheTabListGoesBackToItOnEscape() throws {
        let fix = self.fix
        let c = controller { _ in .notice(.failure("Nope", fix: fix)) }
        c.type("sa")
        c.handle(.tab)
        XCTAssertEqual(c.actionDepth, 1)
        c.handle(.returnKey)                                   // "Act", the default, first
        XCTAssertEqual(c.actionDepth, 2)
        XCTAssertEqual(c.shownActions.map(\.id.rawValue), ["fix"])
        c.handle(.escape)
        XCTAssertEqual(c.actionDepth, 1)
        XCTAssertNil(c.notice)
        XCTAssertNil(headerNotice(c))
        XCTAssertGreaterThan(c.shownActions.count, 1, "the item's own list again")
    }

    func testTypingAfterANoticeEndsItAndShowsResults() throws {
        let fix = self.fix
        let c = controller { _ in .notice(.failure("Nope", fix: fix)) }
        c.type("sa")
        c.handle(.tab)
        c.handle(.returnKey)
        XCTAssertNotNil(c.notice)
        c.type("sl")
        XCTAssertNil(c.notice)
        XCTAssertEqual(c.mode, .results, "the results, from whatever list the notice was over")
        XCTAssertEqual(c.itemQuery, "sl")
        XCTAssertEqual(c.selectedItem?.title, "Slack")
        XCTAssertNil(headerNotice(c))
        XCTAssertFalse(c.content.isHeaderNoticeShown)
        XCTAssertEqual(host.effects, [])
    }

    // MARK: Success

    func testASuccessWithUndoOffersItForSixSecondsOnCommandZ() throws {
        let undo = self.undo()
        let c = controller { _ in .notice(.success("Moved to Invoices", undo: undo)) }
        c.type("sa")
        let item = try XCTUnwrap(c.selectedItem)
        c.handle(.returnKey)

        XCTAssertEqual(hides, 0)
        XCTAssertEqual(ranker.events.map(\.item.id), [item.id], "the work was done: a pick")
        XCTAssertEqual(c.shownActions.map(\.title), ["Undo Move"])
        XCTAssertEqual(c.content.list.shownRows.first?.hint, "\u{2318}Z")
        XCTAssertTrue(RowModel.isScopeHint(RowLayout.undoHintText), "drawn whatever the theme says")
        XCTAssertEqual(headerNotice(c), HeaderNotice(message: "Moved to Invoices", isFailure: false))
        XCTAssertTrue(c.content.isHeaderNoticeShown)
        XCTAssertEqual(expiries.map(\.delay), [6])
        XCTAssertTrue(c.offersUndo)

        clock.advance(5.9)
        XCTAssertTrue(c.undoNotice())
        XCTAssertEqual(host.effects, [.copy("undone")])
        XCTAssertEqual(ranker.events.count, 1, "the undo is not learned")
        XCTAssertNil(c.notice)
        XCTAssertFalse(c.offersUndo)
        XCTAssertFalse(c.undoNotice(), "once")
        XCTAssertEqual(host.effects.count, 1)
        XCTAssertEqual(c.mode, .results)
        XCTAssertTrue(expiries[0].cancelled, "the expiry is called off with the notice")
    }

    func testReturnOnTheUndoRowRunsIt() throws {
        let undo = self.undo()
        let c = controller { _ in .notice(.success("Moved to Invoices", undo: undo)) }
        c.type("sa")
        c.handle(.returnKey)
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("undone")])
        XCTAssertNil(c.notice)
    }

    func testTheUndoGoesAfterSixSeconds() throws {
        let undo = self.undo()
        let c = controller { _ in .notice(.success("Moved to Invoices", undo: undo)) }
        c.type("sa")
        c.handle(.returnKey)
        clock.advance(6)
        XCTAssertFalse(c.offersUndo, "the clock decides, also before the timer fires")
        XCTAssertFalse(c.undoNotice())
        expiries[0].work()
        XCTAssertEqual(c.mode, .results, "the undo row went")
        XCTAssertNil(c.notice)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(host.effects, [])
    }

    func testHidingTakesTheUndoAway() throws {
        let undo = self.undo()
        let c = controller { _ in .notice(.success("Moved to Invoices", undo: undo)) }
        c.type("sa")
        c.handle(.returnKey)
        c.reset()
        XCTAssertNil(c.notice)
        XCTAssertFalse(c.offersUndo)
        XCTAssertFalse(c.undoNotice())
        XCTAssertTrue(expiries[0].cancelled)
        XCTAssertEqual(host.effects, [])
    }

    func testASuccessWithoutUndoShowsItsMessageOverTheResults() throws {
        let c = controller { _ in .notice(.success("Copied")) }
        c.type("sa")
        let item = try XCTUnwrap(c.selectedItem)
        c.handle(.returnKey)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.selectedItem, item)
        XCTAssertEqual(headerNotice(c), HeaderNotice(message: "Copied", isFailure: false))
        XCTAssertFalse(c.offersUndo)
        XCTAssertTrue(expiries.isEmpty)
        // Only on the item's own row: arrowing away shows the other row as usual.
        c.handle(.down)
        XCTAssertNil(headerNotice(c))
        c.handle(.up)
        XCTAssertNotNil(headerNotice(c))
        c.type("sl")
        XCTAssertNil(c.notice)
        XCTAssertNil(headerNotice(c))
    }

    func testASuccessMayOfferAFollowUpRowInsteadOfAnUndo() throws {
        let copy = Action(id: "copyResult", title: "Copy Result") { ctx in ctx.host.copyToPasteboard("42"); return .dismiss }
        let c = controller { _ in .notice(.success("The shortcut wrote 42", fix: copy)) }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(c.shownActions.map(\.title), ["Copy Result"])
        let row = try XCTUnwrap(c.content.list.shownModels.first)
        XCTAssertTrue(row.browsable)
        XCTAssertEqual(row.hint, "", "no Command-Z: it is not an undo")
        XCTAssertFalse(c.offersUndo)
        XCTAssertTrue(expiries.isEmpty, "a follow-up does not time out")
        XCTAssertEqual(headerNotice(c), HeaderNotice(message: "The shortcut wrote 42", isFailure: false))
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("42")])
        XCTAssertEqual(hides, 1)
    }

    /// A notice is about the action that returned it: the next action's outcome takes it down.
    func testTheNextActionTakesAStaleNoticeDown() throws {
        let c = controller { _ in .notice(.success("Copied")) }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertNotNil(c.notice)
        c.handle(.tab)
        c.type("copy path")
        c.handle(.returnKey)                                   // Copy Path: .keepOpen
        XCTAssertEqual(c.mode, .results)
        XCTAssertNil(c.notice)
        XCTAssertNil(headerNotice(c), "the header no longer says Copied")
    }

    /// With an Instant Send subject the header shows the subject; the notice line goes under it.
    func testTheNoticeLineGoesUnderTheSubject() throws {
        let undo = self.undo()
        let registry = ActionRegistry()
        let sender = Sender { _ in .notice(.success("Moved to Invoices", undo: undo)) }
        registry.registerSubjectTargets(sender)
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2,
                                   pipeline: QueryPipeline(providers: [SampleProvider()], ranker: ranker), actions: registry,
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host, clock: clock)
        c.scheduleUndoExpiry = { _, _ in {} }
        let subject = Item(id: ItemID(provider: "test", key: "report"), kind: .file, title: "Report.pdf",
                           payload: .file(URL(fileURLWithPath: "/fixture/Report.pdf")))
        c.present(subject: LauncherSubject(item: subject, title: "Report.pdf"))
        c.type("sa")
        c.handle(.returnKey)
        guard case .item(let h) = c.content.header else { return XCTFail("the item header") }
        XCTAssertEqual(h.name, "Report.pdf")
        XCTAssertTrue(h.sends)
        XCTAssertEqual(h.notice, HeaderNotice(message: "Moved to Invoices", isFailure: false))
    }

    // MARK: Rendering

    /// The two notice headers, drawn off screen for review (build/snapshots).
    func testNoticeHeadersRender() throws {
        let fix = self.fix
        for (name, outcome) in [("notice-failure-fix", ActionOutcome.notice(.failure("Monocle can\u{2019}t read Finder\u{2019}s selection", fix: fix))),
                                ("notice-success-undo", .notice(.success("Moved to Invoices", undo: undo())))] {
            for theme in ["System Light", "System Dark"] {
                let c = controller { _ in outcome }
                let t = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(theme))
                c.apply(theme: t, scale: 2)
                c.type("sa")
                c.handle(.returnKey)
                c.content.displayNow()
                XCTAssertTrue(c.content.isHeaderNoticeShown)
                let image = try XCTUnwrap(c.content.renderImage())
                try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let file = "\(name)-\(theme.lowercased().replacingOccurrences(of: " ", with: "-")).png"
                try data.write(to: snapshotDirectory.appendingPathComponent(file))
            }
        }
    }

    // MARK: Command-Z

    func testCommandZIsTheNoticesUndoOnlyWhileOneIsOffered() {
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "z"), .edit(Selector(("undo:"))))
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "z", offersUndo: true), .noticeUndo)
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .capsLock], characters: "Z", offersUndo: true), .noticeUndo)
        XCTAssertEqual(PanelChord.chord(modifiers: [.command, .shift], characters: "z", offersUndo: true),
                       .edit(Selector(("redo:"))), "Shift-Command-Z stays redo")
        XCTAssertEqual(PanelChord.chord(modifiers: .command, characters: "c", offersUndo: true), .edit(#selector(NSText.copy(_:))))
    }
}

/// Sends any subject to any row with the given outcome.
@MainActor
private final class Sender: SubjectTargetProvider {
    let outcome: @MainActor (ActionContext) -> ActionOutcome
    init(_ outcome: @escaping @MainActor (ActionContext) -> ActionOutcome) { self.outcome = outcome }
    func sendAction(subject: Item, to context: ActionContext) -> Action? {
        Action(id: "send", title: "Send", perform: outcome)
    }
}
