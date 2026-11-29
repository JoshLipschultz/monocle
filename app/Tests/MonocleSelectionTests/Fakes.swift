import AppKit
import Foundation
import os
import MonocleCore
@testable import MonocleSelection
import SelectionKit
@testable import MonocleUI

// Fakes only. Nothing here sends an Apple Event, asks Accessibility, reads another app's
// selection, touches the pasteboard, opens a URL or moves a file: SelectionKitSystem's readers,
// `SystemPermissions` and `WorkspaceFrontmostAppReader` are never constructed in this target,
// and every made-up path lives under /Fixtures (which does not exist).

/// A clock the test moves by hand (mirrors SelectionKit's own test fake).
final class FakeClock: HoldClock, Sendable {
    private let value: OSAllocatedUnfairLock<TimeInterval>
    init(_ start: TimeInterval = 100) { value = OSAllocatedUnfairLock(initialState: start) }
    var now: TimeInterval { value.withLock { $0 } }
    func set(_ t: TimeInterval) { value.withLock { $0 = t } }
}

/// A scheduler driven by `advance(to:)`, which also moves the clock.
@MainActor final class FakeScheduler: HoldScheduler {
    final class Item: HoldScheduledTask {
        let fireAt: TimeInterval
        let action: @MainActor @Sendable () -> Void
        var cancelled = false
        init(fireAt: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
            self.fireAt = fireAt
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    let clock: FakeClock
    private(set) var items: [Item] = []
    init(clock: FakeClock) { self.clock = clock }

    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> any HoldScheduledTask {
        let item = Item(fireAt: clock.now + seconds, action: action)
        items.append(item)
        return item
    }

    var pendingCount: Int { items.filter { !$0.cancelled }.count }

    func advance(to t: TimeInterval) {
        while let (index, item) = items.enumerated().filter({ $0.element.fireAt <= t && !$0.element.cancelled })
            .min(by: { $0.element.fireAt < $1.element.fireAt }) {
            items.remove(at: index)
            clock.set(max(clock.now, item.fireAt))
            item.action()
        }
        clock.set(max(clock.now, t))
    }
}

/// Returns a fixed result and counts the calls.
actor FakeSource: SelectionSource {
    private let result: SelectionReadResult
    private(set) var callCount = 0
    init(_ result: SelectionReadResult) { self.result = result }
    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        callCount += 1
        return result
    }
}

/// Never returns until `release()`, and ignores cancellation, like a blocked Apple Event.
final class HangingSource: SelectionSource, Sendable {
    private let state = OSAllocatedUnfairLock<(waiters: [CheckedContinuation<Void, Never>], released: Bool, calls: Int)>(
        initialState: ([], false, 0))
    let result: SelectionReadResult
    init(result: SelectionReadResult) { self.result = result }

    func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                s.calls += 1
                if s.released { return true }
                s.waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
        return result
    }

    var calls: Int { state.withLock { $0.calls } }

    func release() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.released = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// One ordered log of what the panel and the frontmost-app reader were asked, so a test can say
/// what happened first.
@MainActor final class CallLog {
    var entries: [String] = []
}

/// The frontmost app, as given; each read is logged.
final class FakeFrontmost: FrontmostAppProviding, @unchecked Sendable {
    let app: SourceApp?
    let log: CallLog
    init(_ app: SourceApp?, log: CallLog) {
        self.app = app
        self.log = log
    }
    @MainActor func frontmostApp() -> SourceApp? {
        log.entries.append("frontmost")
        return app
    }
}

/// The panel: a flag for visibility and a log of every call. `onHide` plays the part of
/// `PanelController.onDidHide`.
@MainActor final class FakePanel: InstantSendPanel {
    let log: CallLog
    var isVisible = false
    var presented: [LauncherSubject] = []
    var onHide: (() -> Void)?
    /// When set, the subject also goes to this launcher (the stub keeps it).
    var launcher: LauncherController?

    init(log: CallLog) { self.log = log }

    func toggle(handlerEntry: Double, eventAgeMs: Double?) {
        log.entries.append("toggle(\(handlerEntry), \(eventAgeMs.map { "\($0)" } ?? "nil"))")
        isVisible.toggle()
        if !isVisible { hide() }
    }
    func hide() {
        isVisible = false
        launcher?.reset()
        onHide?()
    }
    func present(subject: LauncherSubject) {
        log.entries.append("present(\(subject.title))")
        presented.append(subject)
        launcher?.present(subject: subject)
    }
    func clearSubject() {
        log.entries.append("clearSubject")
        launcher?.clearSubject()
    }
    func noticesChanged() {
        log.entries.append("noticesChanged")
        launcher?.indexChanged(InstantSendIDs.provider)
    }
    var notices: [ActionNotice] = []
    func present(notice: ActionNotice) {
        log.entries.append("presentNotice(\(notice.message))")
        notices.append(notice)
        launcher?.present(notice: notice)
    }
}

/// Records what was asked for; never prompts.
final class FakePermissions: PermissionChecking, Sendable {
    private let asked = OSAllocatedUnfairLock<[SelectionPermission]>(initialState: [])
    var requests: [SelectionPermission] { asked.withLock { $0 } }
    func status(of permission: SelectionPermission) async -> PermissionStatus { .unknown }
    func request(_ permission: SelectionPermission) async -> PermissionStatus {
        asked.withLock { $0.append(permission) }
        return .granted
    }
}

/// Records moves and copies; refuses with `problem` when set.
@MainActor final class RecordingTransfer: FileTransferring {
    struct Move: Equatable { var files: [URL]; var folder: URL; var copy: Bool }
    var moves: [Move] = []
    var problem: String?
    func problem(moving files: [SubjectFile], into folder: URL) -> String? { problem }
    func transfer(_ files: [SubjectFile], into folder: URL, copy: Bool) {
        moves.append(Move(files: files.map(\.url), folder: folder, copy: copy))
    }
}

@MainActor final class FixedFolders: FolderDestinationSource {
    var list: [URL]
    private(set) var asked = 0
    init(_ list: [URL]) { self.list = list }
    func folders() -> [URL] {
        asked += 1
        return list
    }
}

enum Fixture {
    static let finder = SourceApp(bundleID: "com.apple.finder", name: "Finder", pid: 400)
    static let editor = SourceApp(bundleID: "com.example.sample-editor", name: "Sample Editor", pid: 500)
    static let report = URL(fileURLWithPath: "/Fixtures/Desk/Report.pdf")
    static let notes = URL(fileURLWithPath: "/Fixtures/Desk/Notes.txt")
    static let photos = URL(fileURLWithPath: "/Fixtures/Desk/Photos", isDirectory: true)
    static let desk = URL(fileURLWithPath: "/Fixtures/Desk", isDirectory: true)
    static let projects = URL(fileURLWithPath: "/Fixtures/Projects", isDirectory: true)
    static let invoices = URL(fileURLWithPath: "/Fixtures/Projects/Invoices", isDirectory: true)
    static let viewer = URL(fileURLWithPath: "/Fixtures/Applications/Sample Viewer.app", isDirectory: true)
    static let reader = URL(fileURLWithPath: "/Fixtures/Applications/Page Reader.app", isDirectory: true)
    static let claude = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    static let engine = SearchEngineRow(id: "wikipedia", name: "Wikipedia", keyword: "w",
                                        urlTemplate: "https://en.wikipedia.org/w/index.php?search={searchTerms}",
                                        tile: MonogramTile(colorHex: "#636466", monogram: "W"))
}

@MainActor
func makeEnvironment(transfer: RecordingTransfer = RecordingTransfer(), folders: FixedFolders = FixedFolders([]),
                     claude: URL? = Fixture.claude, engines: [SearchEngineRow] = [Fixture.engine],
                     permissions: FakePermissions = FakePermissions()) -> InstantSendEnvironment {
    InstantSendEnvironment(transfer: transfer, folders: folders, claudeApplication: { claude }, engines: { engines },
                           permissions: permissions)
}

/// The pieces of one controller over fakes.
@MainActor
final class HoldRig {
    let log = CallLog()
    let clock = FakeClock(100)
    let scheduler: FakeScheduler
    let panel: FakePanel
    let send: InstantSend
    let controller: InstantSendController
    let finder: any SelectionSource
    let text: any SelectionSource
    var readsText = false

    init(frontmost app: SourceApp? = Fixture.finder, finder: any SelectionSource = FakeSource(.files([Fixture.report])),
         text: any SelectionSource = FakeSource(.text("hello there")), environment: InstantSendEnvironment? = nil,
         deadline: TimeInterval = 0.25, sharing: InstantSend? = nil, finderDenial: FinderDenialMemory = FinderDenialMemory()) {
        scheduler = FakeScheduler(clock: clock)
        panel = FakePanel(log: log)
        send = sharing ?? InstantSend(environment: environment ?? makeEnvironment())
        self.finder = finder
        self.text = text
        var configuration = SelectionConfiguration(launcherBundleID: "app.monocle.personal")
        configuration.deadline = deadline
        let coordinator = SelectionCoordinator(finderReader: finder, textReader: text, configuration: configuration, clock: clock)
        var reads: (() -> Bool)?
        controller = InstantSendController(coordinator: coordinator, frontmost: FakeFrontmost(app, log: log), panel: panel,
                                           session: send.session, notices: send.notices,
                                           readsText: { reads?() ?? false },
                                           isDirectory: { $0.hasDirectoryPath }, finderDenial: finderDenial,
                                           clock: clock, scheduler: scheduler)
        controller.log = { _ in }
        reads = { [unowned self] in self.readsText }
        panel.onHide = { [unowned self] in self.controller.panelDidHide() }
        send.session.liveSubject = { [unowned self] in self.panel.presented.last }
    }

    /// Press at `t` (the handler entry is a made-up 42.0 with a 3.5 ms age).
    func press(at t: TimeInterval, entry: Double = 42.0, age: Double? = 3.5) {
        clock.set(max(clock.now, t))
        controller.hotkeyPressed(handlerEntry: entry, eventAgeMs: age, eventTime: t)
    }

    func release(at t: TimeInterval) {
        clock.set(max(clock.now, t))
        controller.hotkeyReleased(eventTime: t)
    }

    /// Holds past the threshold and waits for the read to finish.
    func hold() async {
        press(at: 100)
        scheduler.advance(to: 100.31)
        await controller.readTask?.value
    }
}

/// A generated icon: a coloured rounded square whose hue depends on the path. Never a real icon.
func syntheticIcon(_ icon: ItemIcon, _ px: Int) -> CGImage? {
    switch icon {
    case .none: return nil
    case .glyph(let text): return IconCache.glyphImage(text, pixels: px)
    case .tile(let tile): return TileDrawing.rowImage(tile, pixels: px)
    case .symbol: return IconCache.systemRenderer(icon, px)
    case .fileIcon(let path):
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var h: UInt32 = 2166136261
        for b in path.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        let c = NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.5, brightness: 0.85, alpha: 1).usingColorSpace(.sRGB)!
        let p = CGFloat(px)
        ctx.setFillColor(CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1))
        ctx.addPath(CGPath(roundedRect: CGRect(x: p * 0.08, y: p * 0.08, width: p * 0.84, height: p * 0.84),
                           cornerWidth: p * 0.2, cornerHeight: p * 0.2, transform: nil))
        ctx.fillPath()
        return ctx.makeImage()
    }
}
