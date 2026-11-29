import AppKit

/// Large Type (design/WAVE6.md "text-actions"): held text in huge white type on a dark rounded
/// rectangle, centred on the screen, until a key, a click or the launcher showing again. The
/// sizing is a pure function (`LargeTypeLayout`), tested without a window; the window is made only
/// when the action runs.

/// How big the text is drawn.
public enum LargeTypeLayout {
    /// The text fills at most this much of the screen's width, and of its height.
    public static let widthFraction: CGFloat = 0.8
    public static let heightFraction: CGFloat = 0.8
    /// Up to this many lines the type only grows; past them it shrinks to fit.
    public static let maxLines = 4
    public static let minSize: CGFloat = 18
    /// A word alone is not drawn taller than this share of the screen's height.
    public static let maxSizeFraction: CGFloat = 0.4
    /// Text past this many characters is not laid out (a page of text is not "large type").
    public static let characterLimit = 2_000
    /// The rectangle's margin around the text.
    public static let padding: CGFloat = 36

    /// SF Pro Rounded Semibold at `size`.
    public static func font(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: size) ?? base
    }

    /// What is laid out: the text up to `characterLimit`, and an ellipsis where it was cut.
    /// `dropFirst` rather than `count`, so a long text is not walked on every measure.
    static func shown(_ text: String) -> String {
        text.dropFirst(characterLimit).isEmpty ? text : text.prefix(characterLimit) + "\u{2026}"
    }

    static func attributed(_ text: String, size: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: shown(text),
                                  attributes: [.font: font(size: size), .paragraphStyle: style, .foregroundColor: NSColor.white])
    }

    /// The text's size when laid out `width` wide.
    static func measure(_ text: String, size: CGFloat, width: CGFloat) -> CGSize {
        let r = attributed(text, size: size).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    /// The largest point size at which `text` fits 80% of the screen's width and height in at
    /// most four lines, or as many as it has line breaks for (a list of six items gets six lines
    /// of large type), capped for a single short word. Text that needs more lines than that even
    /// at the smallest size (a paragraph) is drawn at that size: the size only ever falls as
    /// text grows.
    public static func fontSize(for text: String, screen: CGSize) -> CGFloat {
        let width = screen.width * widthFraction
        let height = screen.height * heightFraction
        let cap = max(minSize, screen.height * maxSizeFraction)
        let lines = CGFloat(max(maxLines, shown(text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count))
        func fits(_ size: CGFloat) -> Bool {
            let m = measure(text, size: size, width: width)
            return m.width <= width && m.height <= height && m.height <= font(size: size).boundingRectForFont.height * lines + 1
        }
        if fits(cap) { return cap }
        var low = minSize, high = cap
        guard fits(low) else { return minSize }
        while high - low > 0.5 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return floor(low)
    }

    /// The window's frame on a screen whose visible frame is `screen`: the text's box plus the
    /// margin, centred.
    public static func frame(for text: String, in screen: CGRect) -> (frame: CGRect, size: CGFloat) {
        let size = fontSize(for: text, screen: screen.size)
        let m = measure(text, size: size, width: screen.width * widthFraction)
        let w = min(screen.width, m.width + padding * 2), h = min(screen.height, m.height + padding * 2)
        return (CGRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h).integral, size)
    }
}

/// The borderless panel. It takes the keyboard without activating Monocle (as the launcher
/// does), so any key goes to it and closes it; so does a click, and losing the keyboard (the
/// launcher showing again).
final class LargeTypePanel: NSPanel {
    var onDismiss: () -> Void = {}

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { onDismiss() }
    override func mouseDown(with event: NSEvent) { onDismiss() }
    override func resignKey() {
        super.resignKey()
        onDismiss()
    }
    /// Escape arrives as a command, not always as a key-down.
    override func cancelOperation(_ sender: Any?) { onDismiss() }
}

/// Draws the rounded rectangle and the text.
final class LargeTypeView: NSView {
    private let text: NSAttributedString
    init(frame: CGRect, text: NSAttributedString) {
        self.text = text
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 28, yRadius: 28).fill()
        let inner = bounds.insetBy(dx: LargeTypeLayout.padding, dy: LargeTypeLayout.padding)
        text.draw(with: inner, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

/// Shows and closes the one Large Type window.
@MainActor
public final class LargeTypeController {
    private var panel: LargeTypePanel?

    public init() {}

    /// Puts `text` on `screen` (the launcher's) and gives it the keyboard.
    public func show(_ text: String, on screen: NSScreen?) {
        close()
        guard let screen = screen ?? NSScreen.main else { return }
        let layout = LargeTypeLayout.frame(for: text, in: screen.visibleFrame)
        let panel = LargeTypePanel(frame: layout.frame)
        panel.contentView = LargeTypeView(frame: CGRect(origin: .zero, size: layout.frame.size),
                                          text: LargeTypeLayout.attributed(text, size: layout.size))
        panel.onDismiss = { [weak self] in self?.close() }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    public func close() {
        guard let panel else { return }
        self.panel = nil
        panel.onDismiss = {}
        panel.orderOut(nil)
    }
}
