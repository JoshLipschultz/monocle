import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

private let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let snapshotDirectory = packageRoot.appendingPathComponent("build/snapshots")

/// Instant Send through the real `LauncherController`: the hold presents the subject, typing and
/// Return send it, the explainer row is a row like any other. Off-screen renders only.
@MainActor
final class InstantSendLauncherTests: XCTestCase {
    private var storage: StorageRoot!
    private var registrar: ModuleRegistrar!
    private var launcher: LauncherController!
    private var rig: HoldRig!
    private var icons: IconCache!
    private let host = RecordingActionHost()
    /// The files filed through the host, as (operation, sources, folder).
    private var filed: [(FilingOperation, [URL], URL)] {
        host.effects.compactMap { if case .file(let op, let items, let folder) = $0 { return (op, items.map(\.source), folder) }; return nil }
    }

    private func build(theme: Theme, finder: SelectionReadResult = .files([Fixture.report]),
                       frontmost: SourceApp = Fixture.finder) throws {
        storage = TemporaryStorage.make()
        registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        let environment = makeEnvironment(folders: FixedFolders([Fixture.desk, Fixture.projects, Fixture.invoices]))
        InstantSendModule.register(in: registrar, environment: environment)
        let send = try XCTUnwrap(registrar.service(InstantSend.self))
        registrar.add(provider: DestinationRows([DestinationRows.app(Fixture.viewer), DestinationRows.app(Fixture.reader),
                                                 DestinationRows.app(Fixture.claude), DestinationRows.folder(Fixture.projects),
                                                 DestinationRows.folder(Fixture.invoices)]))
        registrar.add(actions: OwnerActions(), for: [.app, .file, .folder])
        InstantSendTargetsModule.register(in: registrar)
        host.applicationsToOpen = [Fixture.viewer, Fixture.reader]

        icons = IconCache(renderer: { icon, px in syntheticIcon(icon, px) })
        launcher = LauncherController(theme: theme, visibleRows: 9, scale: 2, pipeline: registrar.makePipeline(),
                                      actions: registrar.actions, icons: icons, actionHost: host,
                                      clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)), settleDelay: 0)
        // The rig's controller shares the registrar's session and notices, as the app's does.
        rig = HoldRig(frontmost: frontmost, finder: FakeSource(finder), environment: environment, sharing: send)
        rig.panel.launcher = launcher
        send.session.liveSubject = { [unowned self] in self.launcher.subject }
    }

    override func tearDown() async throws {
        if let storage { TemporaryStorage.remove(storage) }
    }

    private func themes() -> [Theme] {
        ThemeStore(shippedDirectory: packageRoot.appendingPathComponent("Themes"), userDirectory: nil).themes
    }

    private func theme(_ name: String) throws -> Theme { try XCTUnwrap(themes().first { $0.name == name }) }

    private func warm(_ extra: [ItemIcon] = []) async {
        let all: [ItemIcon] = [.fileIcon(path: Fixture.viewer.path), .fileIcon(path: Fixture.reader.path),
                               .fileIcon(path: Fixture.claude.path), .fileIcon(path: Fixture.projects.path),
                               .fileIcon(path: Fixture.invoices.path), .fileIcon(path: Fixture.report.path),
                               .fileIcon(path: Fixture.desk.path),
                               .symbol("hand.raised"), .symbol("gearshape"), .symbol("arrow.up.forward.app"), .symbol("folder"),
                               .symbol("plus.square.on.square"), LauncherController.noResultsIcon] + extra
        icons.prewarm(all)
        for _ in 0..<400 where icons.cachedCount < all.count { try? await Task.sleep(nanoseconds: 5_000_000) }
        launcher.indexChanged()
    }

    private func snapshot(_ name: String) throws {
        let image = try XCTUnwrap(launcher.content.renderImage())
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: snapshotDirectory.appendingPathComponent(name))
    }

    func testAHoldPresentsTheSubjectAndReturnOnAnAppOpensItThere() async throws {
        try build(theme: try theme("System Light"))
        await rig.hold()
        let subject = try XCTUnwrap(launcher.subject)
        XCTAssertEqual(subject.title, "Report.pdf")

        await warm()
        launcher.type("sam")
        XCTAssertEqual(launcher.selectedItem?.title, "Sample Viewer")
        try snapshot("instant-send-target-system-light.png")
        launcher.handle(.returnKey)
        XCTAssertEqual(host.effects, [.openWith(Fixture.report, application: Fixture.viewer)])
    }

    /// Selected text has no destination among apps: Return says so, sends nothing, and Escape
    /// goes back to the rows with the subject still there.
    func testReturnOnARowTheSubjectCannotGoToSaysSo() async throws {
        try build(theme: try theme("System Dark"), frontmost: Fixture.editor)
        rig.readsText = true
        await rig.hold()
        await warm([.symbol("exclamationmark.triangle"), .symbol("text.quote")])
        XCTAssertEqual(launcher.subject?.item.kind, .text)
        launcher.type("sam")
        launcher.handle(.returnKey)
        XCTAssertTrue(host.effects.isEmpty)
        XCTAssertEqual(launcher.mode, .actions)
        XCTAssertEqual(launcher.shownActions.first?.title,
                       "\u{201C}\(launcher.subject?.title ?? "")\u{201D} can\u{2019}t be sent to \u{201C}Sample Viewer\u{201D}")
        try snapshot("instant-send-cannot-send-system-dark.png")
        launcher.handle(.escape)
        XCTAssertEqual(launcher.mode, .results)
        XCTAssertNotNil(launcher.subject)
    }

    func testTypingAFolderAndReturnAsksBeforeMoving() async throws {
        try build(theme: try theme("System Light"))
        await rig.hold()
        await warm()
        var asked: [String] = []
        launcher.confirm = { action, _ in
            asked.append(action.confirmationMessage ?? "")
            return true
        }
        launcher.type("proj")
        XCTAssertEqual(launcher.selectedItem?.title, "Projects")
        launcher.handle(.returnKey)
        XCTAssertEqual(launcher.mode, .actions, "choosing the folder offers Move, Copy and Make Alias")
        XCTAssertTrue(filed.isEmpty)
        try snapshot("instant-send-folder-choice-system-light.png")
        launcher.handle(.returnKey)
        XCTAssertEqual(asked, ["Move \u{201C}Report.pdf\u{201D} to \u{201C}Projects\u{201D}?"])
        XCTAssertEqual(filed.map(\.0), [.move])
        XCTAssertEqual(filed.first?.1, [Fixture.report])
        XCTAssertEqual(filed.first?.2, Fixture.projects)
        // The move says so and offers its Undo; Command-Z puts it back.
        XCTAssertEqual(launcher.notice?.message, "Moved to Projects")
        XCTAssertTrue(launcher.offersUndo)
        XCTAssertTrue(launcher.undoNotice())
        XCTAssertEqual(host.effects.last, .undoFiling(FilingRecord(operation: .move, folder: Fixture.projects, items: [
            FiledItem(source: Fixture.report, result: Fixture.projects.appendingPathComponent("Report.pdf"))])))
    }

    func testCommandReturnOnAFolderMovesAtOnceAndOptionCopies() async throws {
        try build(theme: try theme("System Light"))
        await rig.hold()
        await warm()
        var asked = 0
        launcher.confirm = { _, _ in asked += 1; return true }
        launcher.type("sam")
        XCTAssertFalse(launcher.sendSelection(modifiers: .command), "an app row keeps ⌘Return for ask mode")
        launcher.type("proj")
        XCTAssertFalse(launcher.sendSelection(modifiers: .shift), "no filing for other keys")
        XCTAssertTrue(launcher.sendSelection(modifiers: .command))
        XCTAssertEqual(asked, 0, "the held keys are the choice: no list, no question")
        XCTAssertEqual(filed.map(\.0), [.move])
        XCTAssertEqual(launcher.notice?.message, "Moved to Projects")
        launcher.type("proj")
        XCTAssertTrue(launcher.sendSelection(modifiers: .option))
        XCTAssertFalse(launcher.sendSelection(modifiers: .command), "the Undo row shows: no folder row is selected")
        launcher.type("proj")
        XCTAssertTrue(launcher.sendSelection(modifiers: [.command, .option]))
        XCTAssertEqual(filed.map(\.0), [.move, .copy, .alias])
    }

    func testWithoutASubjectModifiedReturnDoesNothing() async throws {
        try build(theme: try theme("System Light"))
        await warm()
        launcher.type("proj")
        XCTAssertFalse(launcher.sendSelection(modifiers: .command))
        XCTAssertTrue(filed.isEmpty)
    }

    func testTheSubjectsActionListInEveryTheme() async throws {
        for theme in themes() where ["System Light", "System Dark", "Claude Dark"].contains(theme.name) {
            try build(theme: theme)
            await rig.hold()
            await warm()
            // Tab lists the subject's own actions at once, whatever row is selected (SPEC 20).
            try snapshot("instant-send-subject-\(theme.name.lowercased().replacingOccurrences(of: " ", with: "-")).png")
            launcher.handle(.tab)
            XCTAssertEqual(launcher.mode, .actions)
            XCTAssertEqual(launcher.shownActions.map(\.title), ["Open", "Show in Finder", "Sample Viewer", "Page Reader",
                                                                "Projects", "Invoices"])
            let slug = theme.name.lowercased().replacingOccurrences(of: " ", with: "-")
            try snapshot("instant-send-actions-\(slug).png")
            launcher.type("pa")
            XCTAssertEqual(launcher.shownActions.first?.title, "Page Reader")
            try snapshot("instant-send-actions-typed-\(slug).png")
            launcher.handle(.returnKey)
            XCTAssertEqual(host.effects.last, .openWith(Fixture.report, application: Fixture.reader))
            TemporaryStorage.remove(storage)
            storage = nil
        }
    }

    func testTheExplainerRowInEveryTheme() async throws {
        for theme in themes() where ["System Light", "System Dark", "Claude Dark"].contains(theme.name) {
            try build(theme: theme, finder: .permissionNeeded(.notDetermined))
            await rig.hold()
            await warm()
            XCTAssertNil(launcher.subject)
            XCTAssertEqual(launcher.results.first?.item.kind, InstantSendIDs.noticeKind, "the row is there on the empty field")
            let slug = theme.name.lowercased().replacingOccurrences(of: " ", with: "-")
            try snapshot("instant-send-permission-ask-\(slug).png")
            // Typing moves on; closing the panel takes the row away for the next show.
            launcher.type("sam")
            XCTAssertNotEqual(launcher.results.first?.item.kind, InstantSendIDs.noticeKind)
            launcher.type("")
            XCTAssertEqual(launcher.results.first?.item.kind, InstantSendIDs.noticeKind)
            rig.panel.hide()
            XCTAssertTrue(launcher.results.isEmpty)
            TemporaryStorage.remove(storage)
            storage = nil
        }
    }

    /// Automation refused (-1743): the hold presents a failure notice with its fix (SPEC 24),
    /// not an empty launcher; Return opens Automation settings through the action host.
    func testARefusedFinderReadIsAFailureNoticeInEveryTheme() async throws {
        for theme in themes() where ["System Light", "System Dark", "Claude Dark"].contains(theme.name) {
            try build(theme: theme, finder: .permissionNeeded(.denied))
            await rig.hold()
            await warm()
            XCTAssertNil(launcher.subject)
            XCTAssertEqual(launcher.mode, .actions)
            XCTAssertEqual(launcher.shownActions.map(\.title), ["Allow in Privacy & Security\u{2026}"])
            XCTAssertEqual(launcher.notice?.message, "Monocle can\u{2019}t read Finder\u{2019}s selection")
            let slug = theme.name.lowercased().replacingOccurrences(of: " ", with: "-")
            try snapshot("instant-send-permission-denied-\(slug).png")
            launcher.handle(.returnKey)
            XCTAssertEqual(host.effects.last,
                           .openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!))
            TemporaryStorage.remove(storage)
            storage = nil
        }
    }
}
