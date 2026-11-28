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
        XCTAssertFalse(c.content.placeholderLabel.isHidden)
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
        c.type("")
        XCTAssertEqual(c.content.frame.height, emptyHeight)
        XCTAssertFalse(c.content.placeholderLabel.isHidden)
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
        XCTAssertEqual(c.content.list.shownRowCount, 1)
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
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        c.handle(.returnKey)
        XCTAssertEqual(rig.host.effects, [])
        c.handle(.escape)
        XCTAssertEqual(c.mode, .results)
        XCTAssertFalse(c.showsNoResults)
        c.handle(.escape)
        XCTAssertEqual(hides, 1)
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
