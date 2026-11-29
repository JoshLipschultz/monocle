import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles
@testable import MonocleProjects
@testable import MonocleShortcuts
import MonocleSelection

/// Stream D of wave 6 among every module (design/WAVE6.md): developer projects from the file
/// index, the "cc" scope, and shortcuts as Instant Send targets.
@MainActor
final class Wave6SourcesTests: XCTestCase {
    private func harnessWithRepository() async -> AppHarness {
        let h = await AppHarness(makeTree: { home in
            home.file("Projects/monocle/.git/HEAD")
            home.file("Projects/monocle/Package.swift")
            home.folder("Projects/monograms")
            return ["~/Projects"]
        })
        // The index's change reaches the projects provider once its batch has been applied.
        await h.settleFiles()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        return h
    }

    func testARepositoryIsAProjectRowAndNotAlsoAFolderRow() async throws {
        let h = await harnessWithRepository()
        defer { h.remove() }
        let rows = h.rows("monoc")
        let path = h.home.canonical + "/Projects/monocle"
        XCTAssertEqual(rows.filter { $0.item.id.key == path }.map(\.item.kind), [.project], "one row for the folder: the project")
        let project = try XCTUnwrap(rows.first { $0.item.kind == .project }?.item)
        XCTAssertEqual(h.projects?.item(for: project.id), project, "found again by its id")
        XCTAssertTrue(h.rows("monog").contains { $0.item.kind == .folder && $0.item.title == "monograms" },
                      "a folder without .git is still a folder row")
        XCTAssertEqual(h.pipeline.rowDetail(for: try XCTUnwrap(rows.first { $0.item.kind == .project }?.item)), "",
                       "a HEAD that names no branch draws no branch")
    }

    /// A repository was a folder row: as a project it keeps every action the folder had (the
    /// folder's list from MonocleActions, AI's hand-offs, Exclude from Index…), each listed once,
    /// and Return stays the project's own.
    func testAProjectKeepsTheFolderActionsOnceAndItsOwnDefault() async throws {
        let h = await harnessWithRepository()
        defer { h.remove() }
        let project = try XCTUnwrap(h.rows("monoc").first { $0.item.kind == .project }?.item)
        let list = h.registrar.actions.actions(for: ActionContext(item: project, query: "monoc", host: h.actionHost,
                                                                  listing: true))
        let titles = list.map(\.title)
        for title in ["Exclude from Index\u{2026}", "Move to Trash", "Open With\u{2026}", "Get Info", "Send to Claude",
                      "Start Claude Code Session", "Show in Finder", "Copy Path", "Open in Terminal", "Browse Into"] {
            XCTAssertTrue(titles.contains(title), "\(title) missing from \(titles)")
        }
        XCTAssertEqual(titles.count, Set(titles).count, "no row twice: \(titles)")
        XCTAssertEqual(Set(list.map(\.id)).count, list.count)
        XCTAssertFalse(titles.contains("Open in Claude Code"), "the project's own Claude Code row stands for AI's")
        XCTAssertEqual(list.filter(\.isDefault).map(\.id), [ProjectActions.claudeCodeID], "one default, the project's")
        XCTAssertEqual(list.first?.id, ProjectActions.claudeCodeID)
        XCTAssertEqual(list.last?.title, "Move to Trash", "destructive last, as on a folder")
        let plain = try XCTUnwrap(h.registrar.actions.defaultAction(for: project, query: "monoc", host: h.actionHost))
        XCTAssertEqual(plain.id, ProjectActions.claudeCodeID, "Return outside the scope: Open projects in (Claude Code)")
    }

    /// With Finder as the opener, the project's Open is the folder's Open, listed once.
    func testWithFinderChosenTheProjectsOpenIsTheFoldersOpen() async throws {
        let h = await harnessWithRepository()
        defer { h.remove() }
        h.settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(openIn: .finder)) }
        let project = try XCTUnwrap(h.rows("monoc").first { $0.item.kind == .project }?.item)
        let list = h.registrar.actions.actions(for: ActionContext(item: project, query: "monoc", host: h.actionHost,
                                                                  listing: true))
        XCTAssertEqual(list.first?.id, .open)
        XCTAssertEqual(list.first?.title, "Open in Finder")
        XCTAssertEqual(list.filter(\.isDefault).count, 1)
        XCTAssertEqual(list.filter { $0.id == .open }.count, 1)
    }

    func testCCEntersTheClaudeCodeScopeAndReturnStartsASession() async throws {
        let h = await harnessWithRepository()
        defer { h.remove() }
        let entered = try XCTUnwrap(h.pipeline.scopeEntered(byTyping: "cc mon"))
        XCTAssertEqual(entered.scope.token.title, "Claude Code")
        XCTAssertEqual(entered.rest, "mon")
        let rows = h.pipeline.setQuery(entered.rest, scope: entered.scope)
        XCTAssertEqual(Set(rows.map(\.item.kind)), [.project], "only projects answer in the scope")
        let project = try XCTUnwrap(rows.first?.item)
        let query = entered.scope.raw(for: entered.rest)
        let action = try XCTUnwrap(h.registrar.actions.defaultAction(for: project, query: query, host: h.actionHost))
        XCTAssertEqual(action.id, ProjectActions.claudeCodeID)
        XCTAssertEqual(action.perform(ActionContext(item: project, query: query, host: h.actionHost)), .dismiss)
        guard case .openURL(let url)? = h.actionHost.effects.last else { return XCTFail("\(h.actionHost.effects)") }
        XCTAssertEqual(url.scheme, "claude")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       h.home.canonical + "/Projects/monocle", "the claudeCode route's effect, recorded, not run")
    }

    func testHeldFilesCanStillBeMovedIntoAProject() async throws {
        let h = await harnessWithRepository()
        defer { h.remove() }
        let send = try XCTUnwrap(h.instantSend)
        let subject = InstantSendFixture.pickUp([URL(fileURLWithPath: "/Fixtures/Pictures/a.png")], in: send)
        let project = try XCTUnwrap(h.rows("monoc").first { $0.item.kind == .project }?.item)
        let action = try XCTUnwrap(h.registrar.actions.sendAction(subject: subject.item,
                                                                  to: ActionContext(item: project, query: "monoc", host: h.actionHost)))
        XCTAssertTrue(action.opensList, "Move or Copy, as on the folder row the project stands for")
    }

    func testHeldFilesSentToAShortcutRowBecomeItsInput() async throws {
        let h = await AppHarness()
        defer { h.remove() }
        let shortcuts = try XCTUnwrap(h.shortcuts)
        shortcuts.install([ShortcutEntry(name: "Resize Images", identifier: "6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23")])
        let send = try XCTUnwrap(h.instantSend)
        let files = [URL(fileURLWithPath: "/Fixtures/Pictures/a.png"), URL(fileURLWithPath: "/Fixtures/Pictures/b.png")]
        let subject = InstantSendFixture.pickUp(files, in: send)
        let row = try XCTUnwrap(h.rows("resize").first { $0.item.kind == .shortcut }?.item)
        let context = ActionContext(item: row, query: "resize", host: h.actionHost)
        let action = try XCTUnwrap(h.registrar.actions.sendAction(subject: subject.item, to: context))
        XCTAssertEqual(action.title, "Run \u{201C}Resize Images\u{201D} with 2 items")
        XCTAssertEqual(action.perform(context), .dismiss)
        let target = try XCTUnwrap(h.registrar.service(SubjectInputTarget.self) as? ShortcutsSendTarget)
        await target.runs.lastRun?.value
        XCTAssertEqual(h.shortcutsRunner.requests.map(\.inputPaths), [files])
        XCTAssertEqual(h.shortcutsRunner.requests.map(\.identifier), ["6F9C1A2B-3D4E-4F50-8A61-7B8C9D0E1F23"])
        XCTAssertFalse(h.pipeline.subjectQueryTargets.map { $0(row) } ?? false, "never raised by the text rule")
    }
}
