import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// A provider whose rows arrive when the test says so.
@MainActor
final class LateProvider: Provider {
    let id: ProviderID = "late"
    var continuations: [String: AsyncStream<[Candidate]>.Continuation] = [:]
    func query(_ query: Query, into results: inout [Candidate]) {}
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? {
        let (stream, c) = AsyncStream<[Candidate]>.makeStream()
        continuations[query.raw] = c
        return stream
    }
}

/// The launcher driven the way keys drive it, with no window anywhere.
@MainActor
final class LauncherControllerTests: XCTestCase {
    func url(_ name: String) -> URL { URL(fileURLWithPath: "/fixture/\(name).app") }

    func testTypingShowsResultsAndEmptyQueryShowsNone() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        // SPEC 19: the header says "Monocle" before anything is typed; the field is there, unseen.
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
        XCTAssertFalse(c.content.isFieldShown)
        XCTAssertEqual(c.content.field.alphaValue, 0)
        XCTAssertEqual(c.content.placeholderText, "Search")
        let emptyHeight = c.content.frame.height

        c.type("sa")
        XCTAssertEqual(c.results.first?.item.title, "Safari")
        XCTAssertEqual(c.results[1].item.title, "Salt Shaker")
        XCTAssertLessThan(c.results.firstIndex { $0.item.title == "Slack" }!, c.results.firstIndex { $0.item.title == "WhatsApp" }!)
        XCTAssertTrue(c.content.placeholderLabel.isHidden)
        XCTAssertEqual(c.content.list.shownRowCount, 9)
        XCTAssertEqual(c.content.frame.height, c.content.preferredHeight(rows: 9))
        XCTAssertEqual(c.state.results.selected, 0)

        c.type("slack")
        XCTAssertEqual(c.content.list.shownRowCount, 1, "the panel shrinks to the rows there are")
        XCTAssertEqual(c.headerName, "Slack", "the header names the selected row")
        c.type("")
        XCTAssertEqual(c.content.frame.height, emptyHeight)
        XCTAssertEqual(c.headerName, LauncherController.idleTitle)
    }

    func testPastedLineBreaksBecomeSpaces() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.type("salt\nshaker\r\n")
        XCTAssertEqual(c.content.text, "salt shaker ")
        XCTAssertEqual(c.itemQuery, "salt shaker ")
        XCTAssertFalse(c.content.field.stringValue.contains("\n"))
    }

    /// Text that finds nothing shows one line saying so. It is drawn only: Return, a click and
    /// Command-1 do nothing on it, and it goes as soon as something matches or the field is empty.
    func testTextThatFindsNothingSaysSoAndCannotBeActedOn() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1; c.reset() }
        XCTAssertFalse(c.showsNoResults, "an empty field is just empty")
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        c.type("   ")
        XCTAssertFalse(c.showsNoResults, "spaces are not a search")
        c.type("zzzzqq")
        XCTAssertTrue(c.showsNoResults)
        // SPEC 19: said in the header, with no rows.
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertEqual(c.headerName, LauncherController.noResultsTitle)
        XCTAssertNil(c.selectedItem)
        c.handle(.returnKey)
        c.handle(.commandDigit(1))
        c.handle(.tab)
        c.click(slot: 0)
        XCTAssertEqual(rig.host.effects, [])
        XCTAssertEqual(rig.ranker.events.count, 0)
        XCTAssertEqual(hides, 0)
        XCTAssertEqual(c.mode, .results)
        c.type("sa")
        XCTAssertFalse(c.showsNoResults)
        XCTAssertGreaterThan(c.content.list.shownRowCount, 1)
        // The same in an action list filtered down to nothing.
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        c.type("zzzzqq")
        XCTAssertTrue(c.showsNoResults)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertEqual(c.headerName, LauncherController.noResultsTitle)
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [])
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertFalse(c.showsNoResults)
        c.handle(.escape)
        XCTAssertEqual(hides, 1)
    }

    // MARK: Text that finds nothing yet

    /// Typing towards something: the keystrokes at which nothing matches show an empty list, not
    /// a "No Results" line that flashes in and out. The line is drawn once the text has stood
    /// for the delay; the next key calls the timer off.
    func testNoResultsIsAnnouncedOnlyOnceTheTextHasStood() {
        let timer = ManualSettleTimer()
        let rig = Rig(theme: .fallback, settleDelay: 0.35, timer: timer)
        let c = rig.controller
        XCTAssertEqual(LauncherController.standardSettleDelay, 0.35)

        c.type("sa")
        let rows = c.content.list.shownRowCount
        XCTAssertGreaterThan(rows, 1)
        XCTAssertEqual(timer.waiting, 0, "something was found: nothing to wait for")

        // Nothing matches: the result set is known and empty, so the old rows go at once (they
        // would be a lie), and nothing is said yet.
        c.type("saqqq")
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertTrue(c.showsNoResults, "the state: a search that found nothing")
        XCTAssertFalse(c.isNoResultsLineShown, "but not announced yet")
        XCTAssertFalse(c.isHoldingPreviousRows)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertEqual(timer.delays, [0.35])
        // Still typing: each key starts the wait again, and the line never shows.
        c.type("saqqqz")
        XCTAssertEqual(timer.waiting, 1, "the earlier timer was called off")
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        // The text arrives at something: rows at once, and the timer is called off.
        c.type("sal")
        XCTAssertGreaterThan(c.content.list.shownRowCount, 0)
        XCTAssertEqual(timer.waiting, 0)
        timer.fire()
        XCTAssertFalse(c.isNoResultsLineShown)

        // The user stops on text that finds nothing: after the delay the line says so.
        c.type("zzzzqq")
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertNotEqual(c.headerName, LauncherController.noResultsTitle, "not said before the text has stood")
        timer.fire()
        XCTAssertTrue(c.isNoResultsLineShown)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertEqual(c.headerName, LauncherController.noResultsTitle)
        XCTAssertNil(c.selectedItem)
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [], "the line cannot be acted on")
        // It goes with the next key that finds something, and with an emptied field.
        c.type("sa")
        XCTAssertEqual(c.content.list.shownRowCount, rows)
        c.type("zzzzqq")
        timer.fire()
        c.type("")
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertFalse(c.isNoResultsLineShown)
        XCTAssertEqual(timer.waiting, 0)

        // Hiding calls a waiting timer off; a stale one firing later draws nothing.
        c.type("zzzzqq")
        c.reset()
        XCTAssertEqual(timer.waiting, 0)
        XCTAssertEqual(c.content.list.shownRowCount, 0)

        // An action list filtered down to nothing says so at once: there is nothing to wait for.
        c.type("sa")
        c.handle(.tab)
        c.type("zzzzqq")
        XCTAssertTrue(c.isNoResultsLineShown)
        XCTAssertEqual(c.headerName, LauncherController.noResultsTitle)
    }

    /// The last row can also go without a keystroke: its item was deleted, or its provider was
    /// switched off, while the text stands. The list then says "No Results" as it would have
    /// had the text never matched, after the same wait.
    func testNoResultsFollowsWhenAnIndexChangeTakesTheLastRow() {
        @MainActor final class Vanishing: Provider {
            let id: ProviderID = "vanishing"
            var names = ["Zebra Crossing"]
            func query(_ query: Query, into results: inout [Candidate]) {
                for name in names where name.lowercased().hasPrefix(query.text.lowercased()) && !query.text.isEmpty {
                    results.append(Candidate(item: Item(id: ItemID(provider: id, key: name), kind: .file, title: name, icon: .symbol("folder")),
                                             score: 50))
                }
            }
        }
        let vanishing = Vanishing()
        let timer = ManualSettleTimer()
        let rig = Rig(theme: .fallback, extraProviders: [vanishing], settleDelay: 0.35, timer: timer)
        let c = rig.controller
        c.type("zebra")
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        XCTAssertEqual(timer.waiting, 0)
        vanishing.names = []
        c.indexChanged("vanishing")
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertFalse(c.isNoResultsLineShown)
        XCTAssertEqual(timer.waiting, 1, "the wait starts when the last row goes")
        c.indexChanged("vanishing")
        XCTAssertEqual(timer.waiting, 1, "and is not started twice")
        timer.fire()
        XCTAssertTrue(c.isNoResultsLineShown)
        // The item comes back: the row replaces the line.
        vanishing.names = ["Zebra Crossing"]
        c.indexChanged("vanishing")
        XCTAssertFalse(c.isNoResultsLineShown)
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        XCTAssertEqual(c.selectedItem?.title, "Zebra Crossing")
        // With no delay configured the line is there at once.
        let immediate = Rig(theme: .fallback, extraProviders: [vanishing])
        immediate.controller.type("zebra")
        vanishing.names = []
        immediate.controller.indexChanged("vanishing")
        XCTAssertTrue(immediate.controller.isNoResultsLineShown)
    }

    /// A provider that answers only through a stream no longer empties the list on every key:
    /// the previous rows stay drawn until the new rows arrive. They are a picture of the old
    /// text, so nothing can be run on them.
    func testRowsOfTheLastTextStayUntilAStreamedAnswerArrives() async throws {
        let slow = StreamOnlyProvider()
        let timer = ManualSettleTimer()
        let icons = IconCache(renderer: { icon, px in syntheticIcon(icon, px) })
        let host = RecordingHost()
        let ranker = RecordingRanker()
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: QueryPipeline(providers: [slow], ranker: ranker),
                                   actions: sampleActions(), icons: icons, actionHost: host,
                                   clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0.35)
        c.scheduleSettle = { delay, work in timer.schedule(delay, work) }
        func turn() async { for _ in 0..<5 { await Task.yield() }; try? await Task.sleep(nanoseconds: 5_000_000) }

        // The first text: nothing to hold, nothing known yet, so an empty list (and no "No Results").
        c.type("c")
        XCTAssertTrue(c.pipeline.isAwaitingStreams)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertFalse(c.isNoResultsLineShown)
        slow.send(["cats", "cars"], for: "c")
        await turn()
        XCTAssertEqual(c.results.map(\.item.title), ["cars", "cats"])
        XCTAssertEqual(c.content.list.shownRowCount, 2)
        XCTAssertEqual(timer.waiting, 0, "the answer came: the timer is called off")

        // The next key: the stream has not answered yet. The two rows stay on screen...
        c.type("ca")
        XCTAssertTrue(c.results.isEmpty, "the model is the new text's: empty until its rows arrive")
        XCTAssertTrue(c.isHoldingPreviousRows)
        XCTAssertEqual(c.content.list.shownRowCount, 2)
        XCTAssertFalse(c.isNoResultsLineShown)
        // ...as a picture only: Return, a click, Command-1 and Tab do nothing on them.
        XCTAssertNil(c.selectedItem)
        c.handle(.returnKey)
        c.click(slot: 0)
        c.handle(.commandDigit(1))
        c.handle(.tab)
        XCTAssertEqual(host.effects, [])
        XCTAssertEqual(ranker.events.count, 0)
        XCTAssertEqual(c.mode, .results)
        // The new rows replace them, selected and runnable.
        slow.send(["cats"], for: "ca")
        await turn()
        XCTAssertFalse(c.isHoldingPreviousRows)
        XCTAssertEqual(c.results.map(\.item.title), ["cats"])
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        XCTAssertEqual(c.selectedItem?.title, "cats")

        // A text the slow source has nothing for: the old row is held until the stream ends, then
        // goes; "No Results" follows once the text has stood.
        c.type("caq")
        XCTAssertTrue(c.isHoldingPreviousRows)
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        slow.finish("caq")
        await turn()
        XCTAssertFalse(c.pipeline.isAwaitingStreams)
        XCTAssertFalse(c.isHoldingPreviousRows)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertFalse(c.isNoResultsLineShown, "the text has not stood yet")
        timer.fire()
        XCTAssertTrue(c.isNoResultsLineShown)

        // A source that takes longer than the delay: the held rows are let go when it passes
        // (they are not kept indefinitely), and nothing is announced while it may still answer.
        c.type("c")
        slow.send(["cats"], for: "c")
        await turn()
        c.type("ca")
        XCTAssertTrue(c.isHoldingPreviousRows)
        timer.fire()
        XCTAssertFalse(c.isHoldingPreviousRows)
        XCTAssertEqual(c.content.list.shownRowCount, 0)
        XCTAssertFalse(c.isNoResultsLineShown, "the source may still answer")
        slow.finish("ca")
        await turn()
        XCTAssertTrue(c.isNoResultsLineShown, "it ended with nothing, and the text has stood")
        // The stream of a text that was typed over is ignored when it ends.
        c.type("c")
        c.type("ca")
        slow.finish("c")
        await turn()
        XCTAssertTrue(c.pipeline.isAwaitingStreams)
    }

    /// The chords a menu bar would carry, in the panel: Command-W closes it, Command-Q closes it
    /// too (it does not quit Monocle), and Control-Command-Space is Emoji & Symbols.
    func testPanelChords() {
        func chord(_ modifiers: NSEvent.ModifierFlags, _ characters: String) -> WindowChord? {
            WindowChord.chord(modifiers: modifiers, characters: characters)
        }
        XCTAssertTrue(PanelController.closesPanel(chord(.command, "w")))
        XCTAssertTrue(PanelController.closesPanel(chord([.command, .capsLock], "W")))
        XCTAssertTrue(PanelController.closesPanel(chord(.command, "q")))
        XCTAssertFalse(PanelController.closesPanel(chord(.command, "m")))
        XCTAssertFalse(PanelController.closesPanel(chord(.command, "c")))
        XCTAssertFalse(PanelController.closesPanel(chord([.command, .option], "w")))
        XCTAssertFalse(PanelController.closesPanel(nil))
        XCTAssertEqual(chord([.command, .control], " "), .characterPalette)
        XCTAssertEqual(chord([.command, .control, .capsLock], " "), .characterPalette)
        XCTAssertNil(chord(.command, " "))
        XCTAssertNil(chord([.option], " "), "the launcher's own shortcut is not a window chord")
        XCTAssertNil(PanelController.editAction(modifiers: [.command, .control], characters: " "))
    }

    /// The shortcut next to Show Launcher, and what the menu says when it is not working.
    func testShortcutInTheMenuAndItsProblemLine() {
        let space = KeyNames.menuKeyEquivalent(.optionSpace, keyName: KeyNames.usANSI)
        XCTAssertEqual(space?.key, " ")
        XCTAssertEqual(space?.modifiers, [.option])
        let k = try! HotkeyChord.validated(keyCode: 40, modifiers: Int(HotkeyChord.control | HotkeyChord.command)).get()
        XCTAssertEqual(KeyNames.menuKeyEquivalent(k, keyName: KeyNames.usANSI)?.key, "k", "lower case: a capital would add Shift")
        XCTAssertEqual(KeyNames.menuKeyEquivalent(k, keyName: KeyNames.usANSI)?.modifiers, [.control, .command])
        let f5 = try! HotkeyChord.validated(keyCode: 96, modifiers: Int(HotkeyChord.command)).get()
        XCTAssertEqual(KeyNames.menuKeyEquivalent(f5, keyName: KeyNames.usANSI)?.key, "\u{F708}")
        let keypad = try! HotkeyChord.validated(keyCode: 82, modifiers: Int(HotkeyChord.command)).get()
        XCTAssertNil(KeyNames.menuKeyEquivalent(keypad, keyName: KeyNames.usANSI), "a key a menu cannot show gets no shortcut beside it")
        XCTAssertEqual(KeyNames.display(k, keyName: KeyNames.usANSI), "⌃⌘K", "the recorder's own name for the chord, not \"key 40\"")

        func problem(_ registration: HotkeyCenter.Registration?, handler: Int32 = 0, suspended: Bool = false) -> String? {
            HotkeyCenter.problem(registration: registration, handlerStatus: handler, suspended: suspended) {
                KeyNames.display($0, keyName: KeyNames.usANSI)
            }
        }
        XCTAssertNil(problem(.init(requested: .optionSpace, requestedStatus: 0, active: .optionSpace)),
                     "registered as asked: nothing to say, whether or not a press has arrived yet")
        XCTAssertEqual(problem(.init(requested: k, requestedStatus: -9878, fallback: .optionSpace, fallbackStatus: 0, active: .optionSpace)),
                       "⌃⌘K is not available. Using ⌥Space.")
        XCTAssertEqual(problem(nil), "No shortcut is active. Choose one in Settings.")
        XCTAssertEqual(problem(.init(requested: k, requestedStatus: -9878)), "No shortcut is active. Choose one in Settings.")
        XCTAssertEqual(problem(.init(requested: .optionSpace, requestedStatus: 0, active: .optionSpace, systemConflict: "entry")),
                       "⌥Space is also a system shortcut and may not reach Monocle")
        XCTAssertEqual(problem(nil, suspended: true), "The shortcut is paused while a new one is recorded")
        let broken = problem(.init(requested: .optionSpace, requestedStatus: 0, active: .optionSpace), handler: -50)
        XCTAssertEqual(broken, "The shortcut could not be set up. Use Show Launcher.")
        for line in [broken, problem(nil), problem(.init(requested: k, requestedStatus: -9878, fallback: .optionSpace, fallbackStatus: 0,
                                                         active: .optionSpace))] {
            XCTAssertFalse(line?.contains("OSStatus") ?? true, "status numbers are for the log")
            XCTAssertFalse(line?.contains("-9878") ?? true)
        }
    }

    func testReturnRunsTheDefaultActionAndReportsThePick() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1; c.reset() }
        c.type("sa")
        c.handle(.down)
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [.open(url("Salt Shaker"))], "asserted as a value: nothing was launched")
        XCTAssertEqual(hides, 1)
        XCTAssertEqual(rig.ranker.events.count, 1)
        let pick = rig.ranker.events[0]
        XCTAssertEqual(pick.query, "sa")
        XCTAssertEqual(pick.item.title, "Salt Shaker")
        XCTAssertEqual(pick.position, 1)
        XCTAssertEqual(pick.topItemID, ItemID(provider: "sample", key: "Safari"))
        XCTAssertEqual(pick.actionID, .open)
        XCTAssertEqual(pick.date, Date(timeIntervalSince1970: 1_800_000_000))
        // Hidden means reset: the next show starts empty.
        XCTAssertEqual(c.content.text, "")
        XCTAssertTrue(c.results.isEmpty)
        XCTAssertEqual(c.mode, .results)
    }

    func testCommandDigitAndClickPickVisibleRowsAlsoWhenScrolled() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.onRequestHide = {}
        c.type("s")
        let names = c.results.map(\.item.title)
        XCTAssertGreaterThan(names.count, 20)
        c.handle(.commandDigit(3))
        XCTAssertEqual(rig.host.effects.last, .open(url(names[2])))
        XCTAssertEqual(rig.ranker.events.last?.position, 2)

        c.scroll(byRows: 6)
        XCTAssertEqual(c.state.results.top, 6)
        c.handle(.commandDigit(1))
        XCTAssertEqual(rig.host.effects.last, .open(url(names[6])), "Command-1 is the first VISIBLE row")
        c.handle(.commandDigit(9))
        XCTAssertEqual(rig.host.effects.last, .open(url(names[14])))
        c.click(slot: 4)
        XCTAssertEqual(rig.host.effects.last, .open(url(names[10])))
        XCTAssertEqual(rig.ranker.events.last?.position, 10)
        let count = rig.host.effects.count
        c.click(slot: 40)
        XCTAssertEqual(rig.host.effects.count, count, "no row there")
    }

    func testTabOpensTheActionListWhichIsSearchableAndEscapeGoesBackThenHides() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1 }
        c.type("sa")
        c.handle(.down)
        c.handle(.down)
        let item = c.selectedItem!
        let resultsHeight = c.content.frame.height

        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertEqual(c.actionItem, item)
        XCTAssertEqual(c.shownActions.map(\.title), ["Open", "Show in Finder", "Copy Path"])
        XCTAssertEqual(c.content.text, "", "the field is free for filtering actions")
        XCTAssertEqual(c.content.placeholderText, "Actions for \(item.title)")
        XCTAssertEqual(c.content.list.shownRowCount, 3)
        XCTAssertLessThan(c.content.frame.height, resultsHeight)

        // The same matcher filters the actions.
        c.type("fin")
        XCTAssertEqual(c.shownActions.map(\.title), ["Show in Finder"])
        c.type("zzz")
        XCTAssertTrue(c.shownActions.isEmpty)
        c.handle(.returnKey)
        XCTAssertTrue(rig.host.effects.isEmpty)
        c.type("")
        XCTAssertEqual(c.shownActions.count, 3)

        // Shift-Tab: back to the results exactly as they were.
        c.handle(.backTab)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(c.selectedItem, item)
        XCTAssertEqual(c.content.frame.height, resultsHeight)
        XCTAssertEqual(c.content.placeholderText, "Search")

        // Tab, Down, Return runs the second action; the pick carries the ITEM query, not the filter text.
        c.handle(.tab)
        c.type("s")
        XCTAssertEqual(c.shownActions.first?.title, "Show in Finder")
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [.reveal(item.payload.fileURL!)])
        XCTAssertEqual(rig.ranker.events.last?.query, "sa")
        XCTAssertEqual(rig.ranker.events.last?.actionID, .showInFinder)
        XCTAssertEqual(rig.ranker.events.last?.position, 2)
        XCTAssertEqual(hides, 1)

        // Escape once leaves the action list, twice hides.
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(hides, 1)
        c.handle(.escape)
        XCTAssertEqual(hides, 2)
    }

    func testAnActionThatKeepsThePanelOpenReturnsToTheResults() {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        var hides = 0
        c.onRequestHide = { hides += 1 }
        c.type("sa")
        c.handle(.tab)
        c.handle(.commandDigit(3))  // Copy Path: keepOpen
        XCTAssertEqual(rig.host.effects, [.copy("/fixture/Safari.app")])
        XCTAssertEqual(hides, 0)
        XCTAssertEqual(c.mode, .results)
        XCTAssertEqual(c.content.text, "sa")
        XCTAssertEqual(c.results.first?.item.title, "Safari")
    }

    func testConfirmationAndSetQueryOutcomes() {
        let registry = ActionRegistry()
        registry.register(ClosureActionProvider { _, _ in
            [Action(id: "trash", title: "Move to Trash", needsConfirmation: true) { ctx in ctx.host.copyToPasteboard("trashed"); return .dismiss },
             Action(id: "browse", title: "Browse Into", countsAsPick: false) { _ in .setQuery("slack") }]
        }, for: [.app])
        let host = RecordingHost(), ranker = RecordingRanker()
        let pipeline = QueryPipeline(providers: [SampleProvider()], ranker: ranker)
        let c = LauncherController(theme: .fallback, visibleRows: 9, scale: 2, pipeline: pipeline, actions: registry,
                                   icons: IconCache(renderer: { i, p in syntheticIcon(i, p) }), actionHost: host)
        var asked: [String] = []
        var answer = false
        c.confirm = { action, item in asked.append("\(action.title) \(item.title)"); return answer }
        c.type("sa")
        c.handle(.returnKey)
        XCTAssertEqual(asked, ["Move to Trash Safari"])
        XCTAssertTrue(host.effects.isEmpty, "declined: nothing happens, nothing is learned")
        XCTAssertTrue(ranker.events.isEmpty)
        answer = true
        c.handle(.returnKey)
        XCTAssertEqual(host.effects, [.copy("trashed")])
        XCTAssertEqual(ranker.events.count, 1)

        c.type("sa")
        c.handle(.tab)
        c.handle(.down)
        c.handle(.returnKey)
        XCTAssertEqual(c.content.text, "slack")
        XCTAssertEqual(c.results.map(\.item.title), ["Slack"])
        XCTAssertEqual(ranker.events.count, 1, "an action that does not count as a pick teaches nothing")
    }

    func testLateResultsDoNotMoveTheSelectedRow() async {
        let late = LateProvider()
        let rig = Rig(theme: .fallback, extraProviders: [late])
        let c = rig.controller
        c.type("sa")
        c.handle(.down)
        let selected = c.selectedItem
        let before = c.results.map(\.item.id)
        let merged = expectation(description: "merged")
        let previous = c.pipeline.onAsyncUpdate
        c.pipeline.onAsyncUpdate = { rows in previous?(rows); merged.fulfill() }
        let lateItem = Item(id: ItemID(provider: "late", key: "x"), kind: .file, title: "sa-late.txt")
        late.continuations["sa"]!.yield([Candidate(item: lateItem, score: 9999)])
        await fulfillment(of: [merged], timeout: 5)
        XCTAssertEqual(c.selectedItem, selected)
        XCTAssertEqual(c.state.results.selected, 1)
        XCTAssertEqual(Array(c.results.map(\.item.id).prefix(2)), Array(before.prefix(2)))
        XCTAssertEqual(c.results[2].item, lateItem, "the late row lands just below the selection")
        c.pipeline.cancelStreams()
    }

    func testKeyBindingSelectorsAndModifierMasks() {
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.moveUp(_:))), .up)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.moveDown(_:))), .down)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.scrollPageDown(_:))), .pageDown)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.pageUp(_:))), .pageUp)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.scrollToBeginningOfDocument(_:))), .home)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.scrollToEndOfDocument(_:))), .end)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.insertNewline(_:))), .returnKey)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.insertTab(_:))), .tab, "Tab never reaches the field (it would select the whole query)")
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.insertBacktab(_:))), .backTab)
        XCTAssertEqual(LauncherController.key(for: #selector(NSResponder.cancelOperation(_:))), .escape)
        XCTAssertNil(LauncherController.key(for: #selector(NSResponder.moveLeft(_:))), "editing keys stay with the field")
        XCTAssertNil(LauncherController.key(for: #selector(NSResponder.deleteBackward(_:))))

        // Caps Lock and the numeric keypad must not stop Command-digit (a finding against the prototype).
        XCTAssertEqual(LauncherController.commandDigit(modifiers: [.command], characters: "3"), 3)
        XCTAssertEqual(LauncherController.commandDigit(modifiers: [.command, .capsLock], characters: "2"), 2)
        XCTAssertEqual(LauncherController.commandDigit(modifiers: [.command, .numericPad, .function], characters: "9"), 9)
        XCTAssertNil(LauncherController.commandDigit(modifiers: [.command], characters: "0"))
        XCTAssertNil(LauncherController.commandDigit(modifiers: [.command, .shift], characters: "3"))
        XCTAssertNil(LauncherController.commandDigit(modifiers: [.option], characters: "3"))
        XCTAssertNil(LauncherController.commandDigit(modifiers: [.command], characters: "a"))
        XCTAssertNil(LauncherController.commandDigit(modifiers: [.command], characters: nil))
        XCTAssertEqual(PanelController.editAction(modifiers: [.command, .capsLock], characters: "V"), #selector(NSText.paste(_:)))
        XCTAssertEqual(PanelController.editAction(modifiers: [.command], characters: "a"), #selector(NSText.selectAll(_:)))
        XCTAssertNil(PanelController.editAction(modifiers: [.command, .option], characters: "c"))
        XCTAssertNil(PanelController.editAction(modifiers: [.command], characters: "q"))
    }

    func testShortcutHintsBelongToVisibleSlotsAndVisibleRowsCanChange() {
        let rig = Rig(theme: .fallback, visibleRows: 12)
        let c = rig.controller
        c.type("s")
        XCTAssertEqual(c.content.list.shownRowCount, 12)
        XCTAssertEqual(c.state.results.visibleRows, 12)
        c.setVisibleRows(5)
        XCTAssertEqual(c.content.list.shownRowCount, 5)
        XCTAssertEqual(c.content.frame.height, c.content.preferredHeight(rows: 5))
        c.handle(.end)
        XCTAssertEqual(c.state.results.visibleRange.count, 5)
        XCTAssertEqual(c.state.results.selected, c.results.count - 1)
    }

    func testOnlyRealKeyPressesAreTimed() {
        let recorder = LatencyRecorder()
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.recorder = recorder
        c.type("sa")
        c.handle(.down)
        XCTAssertTrue(recorder.allSamples.isEmpty, "scripted input is never recorded")
        // What the panel does around a real key-down.
        let now = CACurrentMediaTime()
        c.keyOrigin = (now - 0.002, now - 0.001)
        c.type("saf")
        c.handle(.down)
        c.keyOrigin = nil
        let key = recorder.samples["key"] ?? []
        XCTAssertEqual(key.count, 1)
        XCTAssertEqual(key[0].queryLength, 3)
        XCTAssertEqual(Set(key[0].ms.keys), ["event_to_dispatch", "dispatch_to_text_change", "engine", "rows", "display", "commit", "total"])
        XCTAssertGreaterThanOrEqual(key[0].ms["total"]!, 2, "the interval starts at the key-down event, not at the text change")
        XCTAssertEqual(key[0].ms["event_to_dispatch"]!, 1, accuracy: 0.01)
        XCTAssertLessThan(key[0].ms["engine"]!, 50)
        XCTAssertEqual(recorder.samples["select"]?.count, 0 + (c.results.count > 1 ? 1 : 0))
    }
}
