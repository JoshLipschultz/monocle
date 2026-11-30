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
    var clipboardHotkeyChord: HotkeyChord?
    var clipboardHotkeyProblem: String?
    var calls: [String] = []
    func suspend() { calls.append("suspend") }
    func resume() { calls.append("resume") }
}

/// An index that reads nothing: it only keeps what it was told and how often it was switched.
@MainActor
final class FakeIndex: IndexStatusSource, ExcludedFolderSource {
    var indexFolders: [IndexFolderStatus]
    var excludedFolders: [ExcludedFolderStatus] = []
    var rescans = 0
    var onChange: (@MainActor () -> Void)?
    var isEnabled: Bool
    /// Every `setEnabled` call, in order.
    var switched: [Bool] = []
    init(_ folders: [IndexFolderStatus], enabled: Bool = true) { indexFolders = folders; isEnabled = enabled }
    func rescan() { rescans += 1 }
    func setEnabled(_ enabled: Bool) {
        switched.append(enabled)
        isEnabled = enabled
        onChange?()
    }
}

/// Made-up applications: nothing is looked up on this Mac and no open panel is run.
@MainActor
final class FakeApplications: ApplicationCatalog {
    static let quill = ApplicationInfo(name: "Quill", bundleID: "fixture.quill", path: "/Fixtures/Applications/Quill.app", icon: tile(0.58))
    static let lantern = ApplicationInfo(name: "Lantern", bundleID: "fixture.lantern", path: "/Fixtures/Applications/Lantern.app", icon: tile(0.08))
    static let harbor = ApplicationInfo(name: "Harbor Mail", bundleID: "fixture.harbormail", path: "/Fixtures/Applications/Harbor Mail.app", icon: tile(0.33))
    var installed = [FakeApplications.quill, FakeApplications.lantern, FakeApplications.harbor]
    /// What the open panel "returns".
    var answer: [ApplicationInfo] = []
    var asked: [Bool] = []

    func application(bundleID: String) -> ApplicationInfo? { installed.first { $0.bundleID?.lowercased() == bundleID.lowercased() } }
    func application(path: String) -> ApplicationInfo? { installed.first { $0.path == path } }
    func chooseApplications(attachedTo window: NSWindow?, allowsMultiple: Bool, completion: @escaping @MainActor ([ApplicationInfo]) -> Void) {
        asked.append(allowsMultiple)
        completion(answer)
    }

    /// A coloured tile standing in for an application's icon.
    static func tile(_ hue: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor(hue: hue, saturation: 0.6, brightness: 0.85, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 7, yRadius: 7).fill()
            return true
        }
    }
}

/// Stands in for the alert: writes down what it was asked and answers what the test set.
@MainActor
final class FakeConfirmer: SettingsConfirmer {
    var answer = false
    var asked: [SettingsConfirmation] = []
    func confirm(_ confirmation: SettingsConfirmation, attachedTo window: NSWindow?, completion: @escaping @MainActor (Bool) -> Void) {
        asked.append(confirmation)
        completion(answer)
    }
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
    /// Where each "choose folders to exclude" panel would have opened.
    var excludeAskedIn: [URL?] = []
    func chooseFoldersToExclude(attachedTo window: NSWindow?, startingIn directory: URL?,
                                completion: @escaping @MainActor ([URL]) -> Void) {
        excludeAskedIn.append(directory)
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

/// The app's icon (concept A, SPEC 18) as the bundle carries it, for the About tab and the first-run window.
@MainActor
let appIcon: NSImage? = NSImage(contentsOf: packageRoot.appendingPathComponent("Resources/Monocle.icns"))

/// Lays a tab out at the size it asks for inside a backdrop and draws it into a bitmap at 2x.
/// SwiftUI settles its layout over a turn of the run loop, and a tab that sizes itself to its
/// content reports that size only then. No window is created and nothing is put on screen.
@MainActor
func render(_ controller: NSViewController, dark: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> Rendered {
    let view = controller.view
    let host = Backdrop(frame: NSRect(origin: .zero, size: CGSize(width: max(controller.preferredContentSize.width, 100), height: 400)))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.frame = host.bounds
    host.addSubview(view)
    for _ in 0..<2 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let size = controller.preferredContentSize
        if size.width > 0, size.height > 0, size != host.frame.size {
            host.frame.size = size
            view.frame = host.bounds
        }
    }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let size = host.frame.size
    XCTAssertGreaterThan(controller.preferredContentSize.height, 0, file: file, line: line)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    let image = try XCTUnwrap(rep.cgImage)
    view.removeFromSuperview()
    return Rendered(host: host, image: image)
}

func writeSnapshot(_ image: CGImage, _ name: String) throws {
    try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try data.write(to: snapshotDirectory.appendingPathComponent(name))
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
