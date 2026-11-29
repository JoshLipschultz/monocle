import AppKit

/// What the hide fade acts on: the launcher panel, or a stand-in in the tests (which never put a
/// window on screen).
@MainActor
protocol FadingWindow: AnyObject {
    var alphaValue: CGFloat { get set }
    func orderOut(_ sender: Any?)
}

extension NSWindow: FadingWindow {}

/// The panel's fade on hiding (SPEC 14; design/AUDIT.md P7): about 0.12 s to transparent, then ordered out, the
/// way a menu or Spotlight goes. Showing again is never held up by it: `finishNow` ends a fade in
/// progress at once, so the next show is as instant as the first. With Reduce Motion the panel
/// is simply ordered out.
@MainActor
final class PanelHideFade {
    static let duration: TimeInterval = 0.12

    /// Animates the window's alpha to 0 over the duration, then calls the completion. The app's
    /// uses `NSAnimationContext`; a test passes its own and calls the completion by hand.
    typealias Animator = @MainActor (FadingWindow, TimeInterval, @escaping @MainActor () -> Void) -> Void

    static let systemAnimator: Animator = { window, duration, done in
        guard let window = window as? NSWindow else { return done() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { done() } })
    }

    var animator: Animator
    /// System Settings > Accessibility > Display > Reduce motion: then no fade.
    var reduceMotion: () -> Bool

    /// A fade has started and not yet ended: the panel is on screen but already on its way out.
    private(set) var isFading = false
    /// Counts fades, so the completion of one that `finishNow` ended does nothing later on.
    private var generation = 0
    /// What runs once the panel is gone (the launcher's reset, `onDidHide`).
    private var teardown: (@MainActor () -> Void)?

    init(animator: @escaping Animator = PanelHideFade.systemAnimator,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.animator = animator
        self.reduceMotion = reduceMotion
    }

    /// Fades `window` out, then orders it out, puts its alpha back and runs `teardown`. A second
    /// call while fading does nothing.
    func begin(_ window: FadingWindow, teardown: @escaping @MainActor () -> Void) {
        guard !isFading else { return }
        guard !reduceMotion() else {
            window.orderOut(nil)
            teardown()
            return
        }
        isFading = true
        generation += 1
        let fade = generation
        self.teardown = teardown
        animator(window, Self.duration) { [weak self, weak window] in
            guard let self, let window, self.isFading, fade == self.generation else { return }
            self.end(window, orderOut: true)
        }
    }

    /// The panel is to show again mid-fade: the fade stops, the alpha is back to 1 and the
    /// teardown runs now, so the show starts from the same fresh state as any other. The window
    /// stays ordered in (the show brings it front anyway). Does nothing when no fade is running.
    func finishNow(_ window: FadingWindow) {
        guard isFading else { return }
        generation += 1
        if let window = window as? NSWindow {
            // A zero-length animation replaces the running one, which would otherwise go on
            // lowering the alpha under the shown panel.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                window.animator().alphaValue = 1
            }
        }
        end(window, orderOut: false)
    }

    private func end(_ window: FadingWindow, orderOut: Bool) {
        isFading = false
        if orderOut { window.orderOut(nil) }
        window.alphaValue = 1
        let work = teardown
        teardown = nil
        work?()
    }
}
