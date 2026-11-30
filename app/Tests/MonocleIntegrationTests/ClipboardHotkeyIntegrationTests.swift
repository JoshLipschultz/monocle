import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI
@testable import MonocleClipboard

/// The Clipboard History shortcut's launcher state, over the real clipboard module and a fake
/// pasteboard: the history's scope with the field empty, newest first, the first row selected.
/// No panel is put on screen and no hotkey is registered: the app's press handler calls
/// `PanelController.toggle(scope:)` alone, which presents the scope exactly as `present(scope:)`
/// does here before the first frame, and calls `launcherDidShow()` after it.
@MainActor
final class ClipboardHotkeyIntegrationTests: XCTestCase {
    private var harnesses: [AppHarness] = []

    override func tearDown() async throws {
        for h in harnesses { h.remove() }
        harnesses = []
    }

    private func harness(clipboardHistory: Bool = true) async -> AppHarness {
        let h = await AppHarness(only: ["Apps", "Clipboard", "Calc", "WebSearch"], fileSearch: false, clipboardHistory: clipboardHistory)
        harnesses.append(h)
        return h
    }

    private func launcher(_ h: AppHarness) -> LauncherController {
        LauncherController(theme: Theme.fallback, visibleRows: 9, scale: 2, pipeline: h.pipeline,
                           actions: h.registrar.actions, icons: IconCache(renderer: { _, _ in nil }),
                           actionHost: h.actionHost, clock: FixedClock(date: AppHarness.now), settleDelay: 0)
    }

    private func source(_ h: AppHarness) throws -> any ClipboardHistorySource {
        try XCTUnwrap(h.registrar.service(ClipboardHistorySource.self), "the clipboard module publishes its scope")
    }

    private var newestFirst: [String] { AppHarness.clipboardCopies.reversed() }

    func testTheShortcutOpensTheHistoryAsTheKeywordDoesWithTheFieldEmpty() async throws {
        let h = await harness()
        let history = try source(h)
        XCTAssertTrue(history.isEnabled)
        let c = launcher(h)
        c.present(scope: history.scope)

        XCTAssertEqual(c.scope, history.scope)
        XCTAssertEqual(c.scope?.provider, ClipboardProvider.providerID)
        XCTAssertEqual(c.content.text, "", "the field is empty, for filtering")
        XCTAssertEqual(c.content.scopeToken?.title, "Clipboard History")
        XCTAssertEqual(c.content.placeholderText, "Search Clipboard History")
        XCTAssertTrue(c.isPresenting(history.scope))
        XCTAssertEqual(c.results.map(\.item.title), newestFirst, "the history alone, newest first")
        XCTAssertTrue(c.results.allSatisfy { $0.item.kind == .clipboard })
        XCTAssertEqual(c.selectedItem?.title, newestFirst.first, "the newest copy is selected")
        XCTAssertFalse(c.showsRecents)

        // The same rows, in the same order, as typing the keyword.
        let typed = launcher(h)
        typed.type("clip ")
        XCTAssertEqual(typed.results.filter { $0.item.kind == .clipboard }.map(\.item.title), newestFirst)

        // Typing filters inside the scope; the token stays.
        c.type("dead")
        XCTAssertEqual(c.results.map(\.item.title), ["0xDEADBEEF"])
        XCTAssertEqual(c.scope, history.scope)
        XCTAssertTrue(c.isPresenting(history.scope), "pressed again now, it hides")
    }

    func testACopyMadeJustBeforeTheShortcutIsTheSelectedRow() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        // As in the app, a history change reaches the launcher (`indexChanged`).
        let pipeline = h.pipeline
        h.providerHost.onIndexChange = { [weak c] id in pipeline.reloadKeywords(); c?.indexChanged(id) }
        // Copied after the poller's last tick.
        h.clipboardFakes.pasteboard.put(text: "copied a moment ago")
        c.present(scope: history.scope)
        // The first frame shows the rows already stored: nothing was read from the pasteboard.
        XCTAssertEqual(c.results.map(\.item.title), newestFirst, "no capture before the first frame")
        XCTAssertEqual(c.selectedItem?.title, newestFirst.first)
        // The show's own look (`launcherDidShow`, after the frame) takes the copy in, at the top and selected.
        c.launcherDidShow()
        XCTAssertEqual(c.results.first?.item.title, "copied a moment ago")
        XCTAssertEqual(c.selectedItem?.title, "copied a moment ago")
        XCTAssertEqual(c.results.count, AppHarness.clipboardCopies.count + 1)
        XCTAssertEqual(c.scope, history.scope)
        XCTAssertEqual(c.content.text, "")
        // A second look finds nothing new: nothing moves.
        c.launcherDidShow()
        XCTAssertEqual(c.selectedItem?.title, "copied a moment ago")
        // A copy made while the view is up joins it; the scope (never declared on the keyword)
        // survives the keyword reload, the rows stay the history's, and the selection stays put.
        c.handle(.down)
        let selected = c.selectedItem?.title
        h.clipboardFakes.copy("copied while it was open")
        XCTAssertEqual(c.scope, history.scope)
        XCTAssertTrue(c.results.allSatisfy { $0.item.kind == .clipboard }, "\(c.results.map(\.item.title))")
        XCTAssertTrue(c.results.contains { $0.item.title == "copied while it was open" })
        XCTAssertEqual(c.selectedItem?.title, selected)
    }

    func testACopyMadeWhileTheViewIsUpDoesNotTakeTheSelectionFromTheTop() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        let pipeline = h.pipeline
        h.providerHost.onIndexChange = { [weak c] id in pipeline.reloadKeywords(); c?.indexChanged(id) }
        c.present(scope: history.scope)
        c.launcherDidShow()                     // the show's look: nothing new
        let selected = c.selectedItem?.title
        XCTAssertEqual(selected, newestFirst.first)
        // Later, with the view up and the selection untouched: what Return acts on stays the same.
        h.clipboardFakes.copy("copied while it was open")
        XCTAssertEqual(c.selectedItem?.title, selected, "the selected row and those above it stay put")
        XCTAssertTrue(c.results.contains { $0.item.title == "copied while it was open" })
    }

    func testTheSwitchInPlaceAlsoTakesInACopyMadeJustBefore() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        let pipeline = h.pipeline
        h.providerHost.onIndexChange = { [weak c] id in pipeline.reloadKeywords(); c?.indexChanged(id) }
        c.type("2+2")
        c.launcherDidShow()                     // the earlier show's look
        h.clipboardFakes.pasteboard.put(text: "copied before the switch")
        // `PanelController.toggle(scope:)`'s .switchTo: present, then the look after the frame.
        c.present(scope: history.scope)
        c.launcherDidShow()
        XCTAssertEqual(c.selectedItem?.title, "copied before the switch")
        XCTAssertEqual(c.content.text, "")
    }

    func testAfterHidingFromTheClipboardViewTheLaunchersShortcutOpensOnTheEmptyField() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        c.keepInput = .always
        c.present(scope: history.scope)
        c.launcherDidShow()
        c.type("dead")
        // ⌥Space over the clipboard view: the launcher's toggle hides (PanelController.hide → reset).
        c.reset()
        // The next ⌥Space: `show(scope: nil)` runs `willShow()`.
        c.willShow()
        XCTAssertNil(c.scope)
        XCTAssertNil(c.presentedScope)
        XCTAssertFalse(c.showsKeptInput)
        XCTAssertEqual(c.content.text, "")
        XCTAssertFalse(c.isPresenting(history.scope))
    }

    func testTheClipboardFieldRefusesTheLaunchersWorkingChordAndSaysHowToRestoreTheDefault() async throws {
        let h = await harness()
        let fake = StatusOnlyHotkey()
        fake.activeChord = .optionCommandSpace     // the launcher fell back at launch; settings still say ⌥Space
        let field = ClipboardSettings.hotkeyField(settings: h.settings, hotkey: fake, enabled: true)
        XCTAssertEqual(field.refuse?(.optionSpace), ClipboardSettings.sameAsLauncherMessage, "the saved chord")
        XCTAssertEqual(field.refuse?(.optionCommandSpace), ClipboardSettings.sameAsLauncherMessage, "the working one")
        XCTAssertNil(field.refuse?(.controlOptionCommandV))
        XCTAssertEqual(field.help, ClipboardSettings.hotkeyHelp)

        field.set(.null)
        let cleared = ClipboardSettings.hotkeyField(settings: h.settings, hotkey: fake, enabled: true)
        XCTAssertEqual(cleared.help, ClipboardSettings.hotkeyClearedHelp)
        XCTAssertTrue(cleared.help.contains("⌃⌥⌘V"), "says how to get the default back")
        cleared.set(try XCTUnwrap(JSONValue(encoding: HotkeyChord.controlOptionCommandV)))
        XCTAssertEqual(h.settings.settings.clipboardHotkey, .controlOptionCommandV)
    }

    func testItTakesOverKeptInputAndAHeldSubjectAndIsNotKeptOnHide() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        c.keepInput = .always

        // Kept input from the last show is replaced.
        c.type("calc")
        c.reset()
        c.willShow()
        XCTAssertTrue(c.showsKeptInput)
        c.present(scope: history.scope)
        XCTAssertEqual(c.content.text, "")
        XCTAssertEqual(c.results.map(\.item.title), newestFirst)

        // Hiding from the clipboard view keeps nothing: the launcher's own shortcut opens on the
        // empty field next time, as it does today.
        c.reset()
        XCTAssertNil(c.scope)
        XCTAssertNil(c.presentedScope)
        XCTAssertEqual(c.content.text, "")
        c.willShow()
        XCTAssertFalse(c.showsKeptInput)
        XCTAssertNil(c.scope)

        // The keyword typed by hand is still kept, as before.
        c.type("clip ")
        c.reset()
        c.willShow()
        XCTAssertTrue(c.showsKeptInput)
        XCTAssertEqual(c.content.text, "clip ")
    }

    func testEscapeHidesFromTheClipboardView() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        var hides = 0
        c.onRequestHide = { hides += 1; c.reset() }
        c.present(scope: history.scope)
        c.type("dead")
        c.handle(.escape)
        XCTAssertEqual(hides, 1, "one Escape closes the list, filtered or not")
        XCTAssertNil(c.scope)

        // Typing the keyword is unchanged: plain text, not a scope.
        c.type("clip ")
        XCTAssertNil(c.scope, "typing the keyword does not enter a scope")
    }

    func testSwitchingFromAnotherViewInPlace() async throws {
        let h = await harness()
        let history = try source(h)
        let c = launcher(h)
        c.type("2+2")
        XCTAssertFalse(c.isPresenting(history.scope))   // the press would switch, not hide
        c.present(scope: history.scope)
        XCTAssertEqual(c.content.text, "")
        XCTAssertEqual(c.results.map(\.item.title), newestFirst)
        // Backspace in the empty field leaves for the ordinary launcher.
        c.handle(.deleteBackwardInEmptyField)
        XCTAssertNil(c.scope)
        XCTAssertFalse(c.isPresenting(history.scope))
    }

    func testOffTheHistoryReportsOffAndTheScopeShowsNothing() async throws {
        let h = await harness(clipboardHistory: false)
        let history = try source(h)
        XCTAssertFalse(history.isEnabled, "the app does not register the shortcut")
        let c = launcher(h)
        c.present(scope: history.scope)
        XCTAssertEqual(c.results.count, 0)
    }

    func testTheSettingsFieldRefusesTheLaunchersChordAndWritesThroughTheSettings() async throws {
        let h = await harness()
        let pane = try XCTUnwrap(h.registrar.settingsPanes.first { $0.id == "Clipboard" })
        let field = try XCTUnwrap(pane.fields().first { $0.id == "hotkey" })
        XCTAssertEqual(field.kind, .hotkey)
        XCTAssertEqual(field.label, "Keyboard shortcut")
        XCTAssertEqual(field.get().decoded(as: HotkeyChord.self), .controlOptionCommandV, "the default")
        XCTAssertEqual(field.refuse?(h.settings.settings.hotkey), ClipboardSettings.sameAsLauncherMessage)
        XCTAssertNil(field.refuse?(.optionCommandSpace))
        field.set(.null)
        XCTAssertNil(h.settings.settings.clipboardHotkey, "the clear button leaves none")
        field.set(try XCTUnwrap(JSONValue(encoding: HotkeyChord.optionCommandSpace)))
        XCTAssertEqual(h.settings.settings.clipboardHotkey, .optionCommandSpace)
        field.set(.string("garbage"))
        XCTAssertEqual(h.settings.settings.clipboardHotkey, .optionCommandSpace, "a value that is not a chord changes nothing")
    }
}

/// The launcher's shortcut as the settings page reads it, and nothing else.
@MainActor
private final class StatusOnlyHotkey: HotkeyStatusSource {
    var activeChord: HotkeyChord? = .optionSpace
    var pressCount = 0
    var statusLine = ""
    var lastFailure: String?
    var clipboardHotkeyChord: HotkeyChord?
    var clipboardHotkeyProblem: String?
    func suspend() {}
    func resume() {}
}
