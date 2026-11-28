import Foundation
import XCTest
import MonocleCore
import MonocleTestSupport
import SelectionKit
@testable import MonocleSelection
@testable import MonocleUI

/// Instant Send in the harness: its two modules over fakes. Nothing moves a file, asks for a
/// permission or lists a folder; Claude "is installed" at the harness's made-up path.
@MainActor
enum InstantSendFixture {
    final class Transfer: FileTransferring {
        var moves: [(files: [URL], folder: URL, copy: Bool)] = []
        func problem(moving files: [SubjectFile], into folder: URL) -> String? { nil }
        func transfer(_ files: [SubjectFile], into folder: URL, copy: Bool) { moves.append((files.map(\.url), folder, copy)) }
    }
    final class Folders: FolderDestinationSource {
        func folders() -> [URL] { [URL(fileURLWithPath: "/Fixtures/Projects", isDirectory: true)] }
    }
    final class Permissions: PermissionChecking {
        func status(of permission: SelectionPermission) async -> PermissionStatus { .unknown }
        func request(_ permission: SelectionPermission) async -> PermissionStatus { .unknown }
    }

    static func register(in registrar: ModuleRegistrar) -> InstantSend? {
        let environment = InstantSendEnvironment(transfer: Transfer(), folders: Folders(),
                                                 claudeApplication: { AppHarness.claudeApp }, engines: { [] },
                                                 permissions: Permissions())
        InstantSendModule.register(in: registrar, environment: environment)
        return registrar.service(InstantSend.self)
    }

    /// Makes `files` the live subject, as a hold would.
    static func pickUp(_ files: [URL], in send: InstantSend) -> LauncherSubject {
        let item = SelectedItem.files(files)
        let made = InstantSendSubjects.make(item: item, displayTitle: item.displayTitle(), symbolName: item.symbolName,
                                            files: InstantSendSubjects.classify(item, isDirectory: { $0.hasDirectoryPath }),
                                            hold: 1)!
        send.session.begin(made.subject, made.contents)
        send.session.liveSubject = { made.subject }
        return made.subject
    }
}

/// Instant Send among every real module: its Return on a result row replaces the owners' Open
/// only while a subject is live, and a subject's list starts with the owners' own actions.
@MainActor
final class InstantSendIntegrationTests: XCTestCase {
    private var h: AppHarness!
    override func setUp() async throws { h = await AppHarness() }
    override func tearDown() async throws { h.remove(); h = nil }

    private let report = URL(fileURLWithPath: "/Fixtures/Home/Documents/Report.pdf")

    func testReturnOnAnAppOpensTheSubjectWithItOnlyWhileItIsLive() throws {
        let send = try XCTUnwrap(h.instantSend)
        let rows = h.pipeline.setQuery("safari")
        let app = try XCTUnwrap(rows.first { $0.item.kind == .app }?.item)
        let ownersOpen = h.registrar.actions.defaultAction(for: app, query: "safari", host: h.actionHost)
        XCTAssertEqual(ownersOpen?.title, "Open")

        _ = InstantSendFixture.pickUp([report], in: send)
        let send1 = try XCTUnwrap(h.registrar.actions.defaultAction(for: app, query: "safari", host: h.actionHost))
        XCTAssertEqual(send1.title, "Open \u{201C}Report.pdf\u{201D} with \(app.title)")
        _ = send1.perform(ActionContext(item: app, query: "safari", host: h.actionHost))
        XCTAssertEqual(h.actionHost.effects, [.openWith(report, application: try XCTUnwrap(app.payload.fileURL))])

        send.session.clear()
        XCTAssertEqual(h.registrar.actions.defaultAction(for: app, query: "safari", host: h.actionHost)?.title, "Open")
    }

    func testASingleFileSubjectListsTheOwnersActionsFirst() throws {
        let send = try XCTUnwrap(h.instantSend)
        let subject = InstantSendFixture.pickUp([report], in: send)
        h.actionHost.applicationsToOpen = [URL(fileURLWithPath: "/Fixtures/Applications/Preview.app")]
        let titles = h.registrar.actions.actions(for: subject.item, query: "", host: h.actionHost).map(\.title)
        let open = try XCTUnwrap(titles.firstIndex(of: "Open"))
        let preview = try XCTUnwrap(titles.firstIndex(of: "Preview"), "\(titles)")
        let projects = try XCTUnwrap(titles.firstIndex(of: "Projects"), "\(titles)")
        XCTAssertEqual(open, 0)
        XCTAssertTrue(titles.contains("Send to Claude"), "MonocleAI's hand-off is there for a single file: \(titles)")
        XCTAssertLessThan(try XCTUnwrap(titles.firstIndex(of: "Send to Claude")), preview)
        XCTAssertLessThan(preview, projects)
    }
}
