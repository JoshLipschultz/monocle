import AppKit
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let shippedThemes = packageRoot.appendingPathComponent("Themes")
let snapshotDirectory = packageRoot.appendingPathComponent("build/snapshots")
let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
let fixtureHome = "/Users/fixture"

@MainActor
final class FakeHotkey: HotkeyStatusSource {
    var activeChord: HotkeyChord? = .optionSpace
    var pressCount = 0
    var statusLine = ""
    var lastFailure: String?
    var calls: [String] = []
    func suspend() { calls.append("suspend") }
    func resume() { calls.append("resume") }
}

@MainActor
final class FakeIndex: IndexStatusSource {
    var indexFolders: [IndexFolderStatus]
    var rescans = 0
    var onChange: (@MainActor () -> Void)?
    init(_ folders: [IndexFolderStatus]) { indexFolders = folders }
    func rescan() { rescans += 1 }
}

@MainActor
final class FakeLogin: LaunchAtLoginService {
    var state: LaunchAtLoginState
    var failure: String?
    var requests: [Bool] = []
    init(_ state: LaunchAtLoginState = .disabled) { self.state = state }
    func setEnabled(_ enabled: Bool) throws {
        requests.append(enabled)
        if let failure { throw LaunchAtLoginError(description: failure) }
        state = enabled ? .enabled : .disabled
    }
}

@MainActor
final class FakeChooser: FolderChooser {
    var answer: [URL] = []
    var asked = 0
    func chooseFolders(attachedTo window: NSWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        asked += 1
        completion(answer)
    }
}

/// A catalog that only knows names (no themes to draw).
@MainActor
final class NamesOnlyCatalog: ThemeCatalog {
    var themeNames = ["Claude Dark", "Claude Light", "Monocle"]
    var themeProblems: [String] = []
}

/// A view that paints the window background, standing in for the window a tab would be in.
final class Backdrop: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@MainActor
struct Rendered {
    let host: NSView
    let image: CGImage
}

/// Lays a tab out at its own size inside a backdrop and draws it into a bitmap at 2x.
/// No window is created and nothing is put on screen.
@MainActor
func render(_ controller: NSViewController, dark: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> Rendered {
    let view = controller.view
    let size = controller.preferredContentSize
    XCTAssertGreaterThan(size.width, 0, file: file, line: line)
    let host = Backdrop(frame: NSRect(origin: .zero, size: size))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.frame = host.bounds
    host.addSubview(view)
    host.layoutSubtreeIfNeeded()
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return Rendered(host: host, image: try XCTUnwrap(rep.cgImage))
}

func writeSnapshot(_ image: CGImage, _ name: String) throws {
    try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try data.write(to: snapshotDirectory.appendingPathComponent(name))
}

@MainActor
func allSubviews(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + allSubviews($0) } }

@MainActor
func isInsideScrollView(_ view: NSView) -> Bool {
    var v = view.superview
    while let s = v { if s is NSScrollView { return true }; v = s.superview }
    return false
}

/// Nothing is cut off: every label and button is at least as large as its text needs, and
/// every visible view lies inside the tab (views inside a scroll view may scroll out).
@MainActor
func assertNothingClipped(_ root: NSView, file: StaticString = #filePath, line: UInt = #line) {
    for v in allSubviews(root) where !v.isHiddenOrHasHiddenAncestor {
        if !isInsideScrollView(v), v.bounds.width > 0 {
            let r = v.convert(v.bounds, to: root)
            XCTAssertTrue(root.bounds.insetBy(dx: -0.5, dy: -0.5).contains(r),
                          "\(type(of: v)) \(describe(v)) at \(r) is outside \(root.bounds)", file: file, line: line)
        }
        if let label = v as? NSTextField, !label.isEditable, !label.stringValue.isEmpty {
            let wraps = label.cell?.wraps == true
            let truncates = [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(label.lineBreakMode)
            if wraps {
                let need = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000)).height ?? 0
                XCTAssertLessThanOrEqual(need, label.bounds.height + 1, "wrapped text cut off: \(label.stringValue)", file: file, line: line)
            } else if !truncates {
                XCTAssertLessThanOrEqual(label.intrinsicContentSize.width, label.bounds.width + 1,
                                         "label cut off: \(label.stringValue)", file: file, line: line)
            }
        }
        if let button = v as? NSButton, !button.title.isEmpty {
            if button.cell?.wraps == true {
                let need = button.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: button.bounds.width, height: 10_000)) ?? .zero
                XCTAssertLessThanOrEqual(need.height, button.bounds.height + 1, "wrapped title cut off: \(button.title)", file: file, line: line)
                XCTAssertLessThanOrEqual(need.width, button.bounds.width + 1, "wrapped title cut off: \(button.title)", file: file, line: line)
            } else {
                XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, button.bounds.width + 1,
                                         "button cut off: \(button.title)", file: file, line: line)
            }
        }
    }
}

@MainActor
func describe(_ v: NSView) -> String {
    if let t = v as? NSTextField { return "\"\(t.stringValue)\"" }
    if let b = v as? NSButton { return "\"\(b.title)\"" }
    return ""
}

/// The labels of the first column all end at the same x.
@MainActor
func assertLabelColumn(_ labels: [NSTextField], in root: NSView, file: StaticString = #filePath, line: UInt = #line) {
    let edges = labels.filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: root).maxX }
    guard let first = edges.first else { return XCTFail("no labels", file: file, line: line) }
    for e in edges { XCTAssertEqual(e, first, accuracy: 0.5, "label column is ragged: \(edges)", file: file, line: line) }
}

@MainActor
func makeStore(_ change: (inout Settings) -> Void = { _ in }) -> (StorageRoot, SettingsStore) {
    let storage = TemporaryStorage.make("monocle-settingsui")
    let store = SettingsStore(storage: storage)
    var s = store.settings
    change(&s)
    if s != store.settings { store.update { $0 = s } }
    return (storage, store)
}
