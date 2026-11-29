import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// The overlay-style scroll indicator, the fade on hiding, and the accent caret. No window is put
/// on screen: the fade runs against a stand-in, and the indicator's timer is fired by hand.
@MainActor
final class PanelPolishTests: XCTestCase {

    // MARK: Scroll indicator

    private func indicatorRig() -> (Rig, ManualSettleTimer) {
        let rig = Rig(theme: .fallback)
        let timer = ManualSettleTimer()
        rig.controller.content.list.scheduleIndicatorFade = { delay, work in timer.schedule(delay, work) }
        rig.controller.content.list.reduceMotion = { false }
        return (rig, timer)
    }

    func testTheIndicatorIsHiddenAtRest() {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("s")
        XCTAssertTrue(list.hasIndicator, "more results than rows")
        XCTAssertFalse(list.isIndicatorVisible, "a list at rest shows no thumb")
        c.handle(.down)
        c.handle(.down)
        XCTAssertFalse(list.isIndicatorVisible, "moving within the first page is not a scroll")
        XCTAssertEqual(timer.waiting, 0)
    }

    func testMovingOffTheFirstPageShowsTheIndicatorThenItFades() throws {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("s")
        for _ in 0..<9 { c.handle(.down) }
        XCTAssertTrue(list.isIndicatorVisible, "the window scrolled: the thumb shows")
        XCTAssertEqual(timer.delays.last, ResultListView.indicatorLinger)
        XCTAssertEqual(timer.waiting, 1, "each scroll restarts the one timer")
        c.handle(.down)
        XCTAssertEqual(timer.waiting, 1)
        timer.fire()
        XCTAssertFalse(list.isIndicatorVisible, "gone ~0.8 s after the last scroll")
        XCTAssertTrue(list.hasIndicator)
    }

    func testTheWheelShowsTheIndicatorEvenAtTheTop() {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("s")
        c.scroll(byRows: -1)
        XCTAssertTrue(list.isIndicatorVisible, "a scroll gesture at the top still shows where the list is")
        c.scroll(byRows: 2)
        XCTAssertTrue(list.isIndicatorVisible)
        timer.fire()
        XCTAssertFalse(list.isIndicatorVisible)
    }

    func testNewResultsAndHidingDoNotFlashTheIndicator() {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("s")
        c.handle(.end)
        XCTAssertTrue(list.isIndicatorVisible)
        c.type("sa")
        XCTAssertFalse(list.isIndicatorVisible, "a new list starts at rest, its thumb not carried over")
        XCTAssertEqual(timer.waiting, 0)

        c.handle(.end)
        c.handle(.tab)
        XCTAssertEqual(c.mode, .actions)
        XCTAssertFalse(list.isIndicatorVisible, "nor into an action list")
        c.handle(.escape)
        XCTAssertFalse(list.isIndicatorVisible, "nor back out of it")

        c.handle(.home)  // the selection came back to the last row: this scrolls to the top
        XCTAssertTrue(list.isIndicatorVisible)
        c.reset()
        XCTAssertFalse(list.isIndicatorVisible, "hiding takes the thumb away at once")
        XCTAssertEqual(timer.waiting, 0, "and calls its timer off")
    }

    func testAListThatFitsShowsNoIndicatorWhenScrolled() {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("slack")
        c.scroll(byRows: 1)
        XCTAssertFalse(list.isIndicatorVisible)
        XCTAssertEqual(timer.waiting, 0)
    }

    func testTheIndicatorGoesWhenItsListDoes() {
        let (rig, timer) = indicatorRig()
        let c = rig.controller, list = c.content.list
        c.type("s")
        c.handle(.end)
        XCTAssertTrue(list.isIndicatorVisible)
        c.type("zzzz")
        XCTAssertFalse(list.isIndicatorVisible)
        XCTAssertEqual(timer.waiting, 0)
        c.type("s")
        XCTAssertFalse(list.isIndicatorVisible, "it does not come back with the next list")
    }

    // MARK: Hide fade

    @MainActor
    private final class FakeWindow: FadingWindow {
        var alphaValue: CGFloat = 1
        var orderedOut = 0
        func orderOut(_ sender: Any?) { orderedOut += 1 }
    }

    /// An animator that records each fade and leaves its completion for the test to call.
    @MainActor
    private final class ManualAnimator {
        var durations: [TimeInterval] = []
        var completions: [@MainActor () -> Void] = []
        func animate(_ window: FadingWindow, _ duration: TimeInterval, _ done: @escaping @MainActor () -> Void) {
            durations.append(duration)
            window.alphaValue = 0.5  // under way
            completions.append(done)
        }
    }

    private func fade(reduceMotion: Bool = false) -> (PanelHideFade, ManualAnimator) {
        let animator = ManualAnimator()
        let fade = PanelHideFade(animator: { animator.animate($0, $1, $2) }, reduceMotion: { reduceMotion })
        return (fade, animator)
    }

    func testHidingFadesOutThenOrdersOutAndTearsDown() {
        let (fade, animator) = fade()
        let window = FakeWindow()
        var teardowns = 0
        fade.begin(window) { teardowns += 1 }
        XCTAssertTrue(fade.isFading)
        XCTAssertEqual(animator.durations, [0.12])
        XCTAssertEqual(window.orderedOut, 0, "still on screen while it fades")
        XCTAssertEqual(teardowns, 0, "the launcher is not reset under the fading panel")

        animator.completions[0]()
        XCTAssertFalse(fade.isFading)
        XCTAssertEqual(window.orderedOut, 1)
        XCTAssertEqual(window.alphaValue, 1, "opaque again for the next show")
        XCTAssertEqual(teardowns, 1)
    }

    func testShowingMidFadeEndsItAtOnceAndTheOldCompletionDoesNothing() {
        let (fade, animator) = fade()
        let window = FakeWindow()
        var teardowns = 0
        fade.begin(window) { teardowns += 1 }
        fade.finishNow(window)
        XCTAssertFalse(fade.isFading)
        XCTAssertEqual(window.alphaValue, 1, "the show is not held up and not drawn half transparent")
        XCTAssertEqual(window.orderedOut, 0, "the panel stays for the show")
        XCTAssertEqual(teardowns, 1, "the reset still runs, before the show")

        animator.completions[0]()
        XCTAssertEqual(window.orderedOut, 0, "the stale fade does not hide the panel that is showing")
        XCTAssertEqual(window.alphaValue, 1)
        XCTAssertEqual(teardowns, 1)

        fade.finishNow(window)
        XCTAssertEqual(teardowns, 1, "nothing to finish without a fade")
    }

    /// Hide, show mid-fade, hide again: the first fade's late completion must not cut the second short.
    func testALateCompletionDoesNotEndTheNextFade() {
        let (fade, animator) = fade()
        let window = FakeWindow()
        var teardowns = 0
        fade.begin(window) { teardowns += 1 }
        fade.finishNow(window)
        fade.begin(window) { teardowns += 1 }
        animator.completions[0]()
        XCTAssertTrue(fade.isFading, "the second fade is still under way")
        XCTAssertEqual(window.orderedOut, 0)
        XCTAssertEqual(teardowns, 1)
        animator.completions[1]()
        XCTAssertEqual(window.orderedOut, 1)
        XCTAssertEqual(teardowns, 2)
    }

    func testASecondHideWhileFadingDoesNothing() {
        let (fade, animator) = fade()
        let window = FakeWindow()
        var teardowns = 0
        fade.begin(window) { teardowns += 1 }
        fade.begin(window) { teardowns += 10 }
        XCTAssertEqual(animator.durations.count, 1)
        animator.completions[0]()
        XCTAssertEqual(teardowns, 1)
        XCTAssertEqual(window.orderedOut, 1)
    }

    func testReduceMotionHidesAtOnce() {
        let (fade, animator) = fade(reduceMotion: true)
        let window = FakeWindow()
        var teardowns = 0
        fade.begin(window) { teardowns += 1 }
        XCTAssertTrue(animator.durations.isEmpty, "no fade with Reduce Motion")
        XCTAssertFalse(fade.isFading)
        XCTAssertEqual(window.orderedOut, 1)
        XCTAssertEqual(teardowns, 1)
    }

    func testTheShortcutDuringTheFadeShowsThePanelAgain() {
        XCTAssertTrue(PanelController.toggleHides(onScreen: true, fading: false))
        XCTAssertFalse(PanelController.toggleHides(onScreen: true, fading: true), "back straight away, not ignored")
        XCTAssertFalse(PanelController.toggleHides(onScreen: false, fading: false))
    }

    func testAHiddenPanelControllerDoesNotFade() {
        let rig = Rig(theme: .fallback)
        let panel = PanelController(launcher: rig.controller, theme: .fallback, recorder: nil)
        let animator = ManualAnimator()
        panel.hideFade.animator = { animator.animate($0, $1, $2) }
        var hidden = 0
        panel.onDidHide = { hidden += 1 }
        panel.hide()
        XCTAssertTrue(animator.durations.isEmpty, "nothing on screen, nothing to fade")
        XCTAssertEqual(hidden, 0)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.panel.isClosing)
    }

    // MARK: Caret

    private func store() -> ThemeStore { ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil) }

    /// The field editor's caret is the accent: the user's accent colour in the System themes, a
    /// brand theme's own accent otherwise.
    func testTheCaretIsTheAccent() throws {
        for name in ["System Light", "System Dark", "Claude Code"] {
            let theme = try XCTUnwrap(store().find(name))
            let rig = Rig(theme: theme)
            let panel = PanelController(launcher: rig.controller, theme: theme, recorder: nil)
            let content = rig.controller.content
            XCTAssertTrue(panel.panel.makeFirstResponder(content.field))
            content.styleFieldEditor()
            let editor = try XCTUnwrap(content.field.currentEditor() as? NSTextView)
            XCTAssertEqual(editor.insertionPointColor, content.caretColor, name)
            let expected = ThemeColor.isSystem(theme.row.selectedBackground)
                ? ThemeColor.accentToken : theme.row.selectedBackground
            XCTAssertEqual(theme.search.caret, expected, "\(name): the caret is the theme's accent")
            XCTAssertEqual(content.caretColor, ThemeColor.resolve(expected, appearance: theme.nsAppearance)?.nsColor, name)
        }
    }

    func testAThemeWithoutACaretTakesItsAccent() throws {
        func parse(_ selected: String) throws -> Theme {
            let json = ##"{ "name": "Plain", "appearance": "light", "search": { "text": "#000000FF" }, "row": { "selectedBackground": "\##(selected)" } }"##
            return try XCTUnwrap(Theme.parse(Data(json.utf8), fileName: "plain.json").theme)
        }
        XCTAssertEqual(try parse("system:selectedContentBackgroundColor").search.caret, ThemeColor.accentToken,
                       "a selection that follows the system's: the system accent")
        XCTAssertEqual(try parse("#3366CCFF").search.caret, "#3366CCFF", "otherwise the theme's own accent, not Claude's clay")
        XCTAssertEqual(try parse("#3366CC1A").search.caret, "#3366CCFF",
                       "a faint selection tint gives an opaque caret, not an invisible one")
        let given = ##"{ "search": { "caret": "#112233FF" }, "row": { "selectedBackground": "#3366CCFF" } }"##
        XCTAssertEqual(Theme.parse(Data(given.utf8), fileName: "given.json").theme?.search.caret, "#112233FF",
                       "a caret the file names is kept")
    }
}

/// The hide fade runs in a window that cannot take the keyboard, so keys typed while it fades
/// reach the app behind.
@MainActor
final class FadeGhostTests: XCTestCase {
    func testTheFadeWindowNeverTakesTheKeyboard() {
        let ghost = FadeGhostPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        XCTAssertFalse(ghost.canBecomeKey)
        XCTAssertFalse(ghost.canBecomeMain)
    }

    func testBeforeAnyHideTheFadeTargetsThePanel() {
        let rig = Rig(theme: .fallback)
        let panel = PanelController(launcher: rig.controller, theme: .fallback, recorder: nil)
        XCTAssertTrue(panel.fadingWindow === panel.panel)
    }
}
