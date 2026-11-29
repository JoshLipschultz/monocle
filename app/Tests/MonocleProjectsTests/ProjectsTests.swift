import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleProjects

/// A scratch folder of made-up repositories, removed afterwards. Spelled canonically
/// (symbolic links resolved), as the file index and the scanner spell paths.
final class ProjectTree {
    let root: String

    init() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-projects-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = ProjectScanner.canonical(base.path)
    }

    func remove() { try? FileManager.default.removeItem(atPath: root) }
    func p(_ rel: String) -> String { root + "/" + rel }

    func write(_ rel: String, _ text: String = "x") {
        let url = URL(fileURLWithPath: p(rel))
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
    }

    /// A repository on `branch` (or detached at `hash`), with `origin` if given.
    func repo(_ rel: String, branch: String = "main", hash: String? = nil, origin: String? = nil) {
        write(rel + "/.git/HEAD", hash.map { $0 + "\n" } ?? "ref: refs/heads/\(branch)\n")
        if let origin { write(rel + "/.git/config", "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = \(origin)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n") }
    }

    func touch(_ rel: String, _ date: Date) {
        try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: p(rel))
    }
}

@MainActor
final class FakeRepositorySource: RepositoryFolderSource {
    var repositoryFolders: [String] = []
    var onRepositoriesChange: (@MainActor () -> Void)?
    var hidesRepositoryFolderRows = false
    var repositoryRow: (@MainActor (String) -> Item?)?
}

@MainActor
final class ProjectsTests: XCTestCase {
    var tree: ProjectTree!
    var storage: StorageRoot!
    var settings: SettingsStore!
    var registrar: ModuleRegistrar!
    var host: RecordingProviderHost!
    let actionHost = RecordingActionHost()
    let index = FakeRepositorySource()
    var installed: [String: URL] = [:]
    var provider: ProjectsProvider!

    static let claude = URL(fileURLWithPath: "/Fixtures/Applications/Claude.app", isDirectory: true)
    static let xcode = URL(fileURLWithPath: "/Fixtures/Applications/Xcode.app", isDirectory: true)
    static let zed = URL(fileURLWithPath: "/Fixtures/Applications/Zed.app", isDirectory: true)
    static let terminal = URL(fileURLWithPath: "/Fixtures/Applications/Terminal.app", isDirectory: true)

    override func setUp() async throws {
        tree = ProjectTree()
        storage = TemporaryStorage.make("monocle-projects")
        settings = SettingsStore(storage: storage)
        installed = [ProjectApps.claude: Self.claude, ProjectApps.xcode: Self.xcode]
    }

    override func tearDown() async throws {
        registrar?.stopAll()
        TemporaryStorage.remove(storage)
        tree.remove()
    }

    /// Registers the module with the project folders `folders` (inside the tree) and starts it.
    private func start(folders: [String] = [""], waitForTheFirstLook: Bool = true) async {
        let roots = folders.map { $0.isEmpty ? tree.root : tree.p($0) }
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(folders: roots)) }
        registrar = ModuleRegistrar(storage: storage, settings: settings, clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        let index = self.index
        registrar.provide(RepositoryFolderSource.self, index)
        let environment = ProjectsEnvironment(home: "/Users/someone", applicationURL: { [unowned self] in self.installed[$0] },
                                              terminalApplication: { Self.terminal }, scan: { ProjectScanner.scan(roots: $0) })
        provider = ProjectsModule.register(in: registrar, environment: environment)
        host = RecordingProviderHost(storage: storage)
        registrar.startAll(host: host)
        if waitForTheFirstLook { await provider.scanTask?.value }
    }

    private func rows(_ text: String, keyword: ProviderKeyword? = nil) -> [Item] {
        var out: [Candidate] = []
        provider.query(Query(raw: text, text: text, keyword: keyword), into: &out)
        return out.map(\.item)
    }

    private func actions(_ item: Item, query: String = "", listing: Bool = true) -> [Action] {
        registrar.actions.actions(for: ActionContext(item: item, query: query, host: actionHost, listing: listing))
    }

    // MARK: Rows

    func testRepositoriesInTheProjectFoldersAreProjectRows() async throws {
        tree.repo("monocle")
        tree.repo("work/api")
        tree.write("notes/readme.txt")
        tree.write("work/plain/x")
        await start()
        XCTAssertEqual(rows("mon").map(\.title), ["monocle"])
        let row = try XCTUnwrap(rows("mon").first)
        XCTAssertEqual(row.kind, .project)
        XCTAssertEqual(row.id, ItemID(provider: "projects", key: tree.p("monocle")))
        XCTAssertEqual(row.payload.fileURL?.path, tree.p("monocle"))
        XCTAssertEqual(rows("api").map(\.title), ["api"])
        XCTAssertEqual(rows("notes"), [], "a folder without .git is no project")
        XCTAssertEqual(rows("", keyword: ProjectsProvider.keyword).map(\.title), ["api", "monocle"], "the scope's empty field lists them all")
    }

    func testTheIndexsRepositoriesAreMergedAndItsFolderRowsHidden() async {
        tree.repo("monocle")
        index.repositoryFolders = [tree.p("monocle"), "/Indexed/Elsewhere/a"]
        await start()
        XCTAssertTrue(index.hidesRepositoryFolderRows, "file search leaves the same folders out")
        XCTAssertEqual(rows("a").map(\.id.key).filter { $0 == "/Indexed/Elsewhere/a" }.count, 1)
        XCTAssertEqual(provider.items.map(\.id.key), ["/Indexed/Elsewhere/a", tree.p("monocle")], "one row per path")
        // A repository found or gone in the index reaches the rows after the batch.
        index.repositoryFolders = ["/Indexed/Elsewhere/b"]
        index.onRepositoriesChange?()
        await Task.yield()
        let changed = expectation(description: "rebuilt")
        DispatchQueue.main.async { changed.fulfill() }
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(provider.items.map(\.title), ["b", "monocle"])
        XCTAssertTrue(host.indexChanges.contains("projects"))
        registrar.stopAll()
        XCTAssertFalse(index.hidesRepositoryFolderRows, "folder rows come back when projects stop")
        registrar = nil
    }

    func testChangedProjectFoldersAreLookedIntoEvenDuringALook() async {
        tree.repo("one/a")
        tree.repo("two/b")
        await start(folders: ["one"])
        XCTAssertEqual(provider.items.map(\.title), ["a"])
        provider.rescan(force: true)            // a look under way
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(folders: [self.tree.p("two")])) }
        while provider.scanTask != nil { await provider.scanTask?.value }
        XCTAssertEqual(provider.items.map(\.title), ["b"], "the new folders were looked into after the look in progress")
    }

    /// A settings change that leaves the project folders as they are, made during the first look,
    /// starts no second look.
    func testAnUnrelatedSettingsChangeDuringALookStartsNoOther() async {
        tree.repo("one/a")
        await start(folders: ["one"], waitForTheFirstLook: false)
        XCTAssertNotNil(provider.scanTask, "the first look under way")
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(openIn: .finder, folders: [self.tree.p("one")])) }
        while provider.scanTask != nil { await provider.scanTask?.value }
        XCTAssertEqual(provider.scanCount, 1, "only the first look")
        XCTAssertEqual(provider.items.map(\.title), ["a"])
    }

    func testScannerLooksTwoLevelsDownAndNotInsideRepositories() {
        tree.repo("a")
        tree.repo("a/vendored")                   // inside a repository: not a project of its own
        tree.repo("group/b")
        tree.repo("group/deeper/c")               // three levels down
        tree.write("w/.git", "gitdir: ../a/.git/worktrees/w\n")  // a worktree
        tree.repo(".hidden/d")
        tree.repo("node_modules/e")
        let found = Set(ProjectScanner.scan(roots: [tree.root, tree.p("missing")]))
        XCTAssertEqual(found, [tree.p("a"), tree.p("group/b"), tree.p("w")])
    }

    // MARK: Branch

    func testHeadParsing() {
        XCTAssertEqual(GitMetadata.parseHead("ref: refs/heads/feature/x\n"), .branch("feature/x"))
        XCTAssertEqual(GitMetadata.parseHead("ref: refs/heads/feature/x\n")?.display, "feature/x")
        let hash = "0123456789abcdef0123456789abcdef01234567"
        XCTAssertEqual(GitMetadata.parseHead(hash + "\n"), .detached(hash))
        XCTAssertEqual(GitMetadata.parseHead(hash)?.display, "0123456")
        XCTAssertNil(GitMetadata.parseHead(hash)?.branchName)
        XCTAssertNil(GitMetadata.parseHead("garbage"))
        let long = String(repeating: "very-long-branch-name/", count: 5) + "end"
        XCTAssertEqual(GitMetadata.parseHead("ref: refs/heads/\(long)\n"), .branch(long), "longer than 41 bytes is read whole")
    }

    func testBranchIsCachedUntilHeadChangesAndCheckedOncePerShow() {
        tree.repo("r", branch: "main")
        let reader = BranchReader()
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        tree.touch("r/.git/HEAD", then)
        XCTAssertEqual(reader.head(ofRepository: tree.p("r"))?.display, "main")
        XCTAssertEqual(reader.head(ofRepository: tree.p("r"))?.display, "main")
        XCTAssertEqual(reader.reads, 1)
        reader.launcherDidShow()
        XCTAssertEqual(reader.head(ofRepository: tree.p("r"))?.display, "main")
        XCTAssertEqual(reader.reads, 1, "same HEAD date: not read again")
        tree.write("r/.git/HEAD", "ref: refs/heads/feature/x\n")
        tree.touch("r/.git/HEAD", then + 60)
        XCTAssertEqual(reader.head(ofRepository: tree.p("r"))?.display, "main", "within one show, the cache stands")
        reader.launcherDidShow()
        XCTAssertEqual(reader.head(ofRepository: tree.p("r"))?.display, "feature/x")
        XCTAssertEqual(reader.reads, 2)
    }

    func testAWorktreesBranchAndRemoteAreReadThroughItsGitFile() {
        tree.repo("main", origin: "git@github.com:o/r.git")
        tree.write("main/.git/worktrees/wt/HEAD", "ref: refs/heads/wt-branch\n")
        tree.write("main/.git/worktrees/wt/commondir", "../..\n")
        tree.write("wt/.git", "gitdir: ../main/.git/worktrees/wt\n")
        XCTAssertEqual(BranchReader().head(ofRepository: tree.p("wt")), .branch("wt-branch"))
        XCTAssertEqual(GitMetadata.remoteBrowserURL(ofRepository: tree.p("wt")), URL(string: "https://github.com/o/r"))
    }

    func testBranchIsNeverReadForRowsThatAreNotDrawn() async throws {
        for i in 0..<60 { tree.repo("g\(i / 20)/proj\(i)") }
        await start()
        XCTAssertEqual(rows("proj").count, 50)
        XCTAssertEqual(provider.branches.reads, 0, "finding rows reads nothing")
        let pipeline = registrar.makePipeline()
        let first = try XCTUnwrap(rows("proj").first)
        XCTAssertEqual(pipeline.rowDetail(for: first), "", "drawn: the draw reads nothing, the check is queued")
        XCTAssertEqual(provider.branches.reads, 0)
        await provider.branches.refreshTask?.value
        XCTAssertEqual(provider.branches.reads, 1, "one row drawn, one read, off the main thread")
        XCTAssertEqual(pipeline.rowDetail(for: first), "main", "drawn again: its branch is the trailing text")
        XCTAssertTrue(host.indexChanges.contains("projects"), "the rows are drawn again with it")
    }

    /// The draw answers from memory; the rows of one draw are checked together in the
    /// background, once per show, and a redraw is asked for only when a branch changed.
    func testDrawingNeverWaitsForTheDiskAndRedrawsOnlyOnAChange() async {
        tree.repo("a", branch: "main")
        tree.repo("b", branch: "dev")
        let reader = BranchReader()
        var redraws = 0
        reader.onChange = { redraws += 1 }
        XCTAssertNil(reader.cachedHead(ofRepository: tree.p("a")))
        XCTAssertNil(reader.cachedHead(ofRepository: tree.p("b")))
        XCTAssertEqual(reader.reads, 0, "nothing read inside the draw")
        await reader.refreshTask?.value
        XCTAssertEqual(reader.reads, 2)
        XCTAssertEqual(redraws, 1, "one redraw for the draw's rows")
        XCTAssertEqual(reader.cachedHead(ofRepository: tree.p("a"))?.display, "main")
        XCTAssertEqual(reader.cachedHead(ofRepository: tree.p("b"))?.display, "dev")
        XCTAssertNil(reader.refreshTask, "checked this show: no new check")
        reader.launcherDidShow()
        XCTAssertEqual(reader.cachedHead(ofRepository: tree.p("a"))?.display, "main", "the kept answer, at once")
        await reader.refreshTask?.value
        XCTAssertEqual(reader.reads, 2, "same HEAD date: a stat, no read")
        XCTAssertEqual(redraws, 1, "nothing changed: no redraw")
        // The Tab list reads at once, even while a draw's check is still queued.
        tree.repo("c", branch: "release")
        XCTAssertNil(reader.cachedHead(ofRepository: tree.p("c")))
        XCTAssertEqual(reader.head(ofRepository: tree.p("c"))?.display, "release", "not the queued, unknown answer")
        await reader.refreshTask?.value
        // A repository dropped while its check ran is not brought back.
        reader.launcherDidShow()
        _ = reader.cachedHead(ofRepository: tree.p("b"))
        reader.keep(only: [tree.p("a")])
        await reader.refreshTask?.value
        XCTAssertNil(reader.cachedHead(ofRepository: tree.p("b")))
    }

    // MARK: Remote

    func testRemoteParsing() {
        let expected = URL(string: "https://github.com/o/r")
        XCTAssertEqual(GitMetadata.browserURL(forRemote: "git@github.com:o/r.git"), expected)
        XCTAssertEqual(GitMetadata.browserURL(forRemote: "https://github.com/o/r.git"), expected)
        XCTAssertEqual(GitMetadata.browserURL(forRemote: "ssh://git@github.com:22/o/r.git"), expected)
        XCTAssertEqual(GitMetadata.browserURL(forRemote: "https://user:secret@github.com/o/r"), expected, "credentials left out")
        XCTAssertEqual(GitMetadata.browserURL(forRemote: "git://gitlab.example.org/group/sub/r.git"),
                       URL(string: "https://gitlab.example.org/group/sub/r"))
        XCTAssertNil(GitMetadata.browserURL(forRemote: "/Users/someone/repos/r.git"))
        XCTAssertNil(GitMetadata.browserURL(forRemote: "file:///Users/someone/r.git"))
        let config = "[core]\n\tbare = false\n[remote \"upstream\"]\n\turl = git@x.org:u/v.git\n[remote \"origin\"]\n\turl = git@github.com:o/r.git\n"
        XCTAssertEqual(GitMetadata.originURL(inConfig: config), "git@github.com:o/r.git")
        XCTAssertNil(GitMetadata.originURL(inConfig: "[remote \"upstream\"]\n\turl = git@x.org:u/v.git\n"))
    }

    // MARK: Actions

    func testTheTabListInOrderWithEverythingThere() async throws {
        installed[ProjectApps.zed] = Self.zed
        tree.repo("app", branch: "feature/x", origin: "git@github.com:o/app.git")
        tree.write("app/Package.swift", "// swift-tools-version: 6.2")
        await start()
        let row = try XCTUnwrap(rows("app").first)
        XCTAssertEqual(actions(row).map(\.title), ["Start Claude Code Session", "Open in Xcode", "Open in Zed", "Open in Terminal",
                                                   "Show in Finder", "Copy Path", "Copy Branch Name", "Open Remote in Browser",
                                                   "Browse Into"])
        let list = actions(row)
        let context = ActionContext(item: row, query: "", host: actionHost, listing: true)
        _ = list.first { $0.title == "Open in Xcode" }?.perform(context)
        _ = list.first { $0.title == "Copy Branch Name" }?.perform(context)
        _ = list.first { $0.title == "Open Remote in Browser" }?.perform(context)
        _ = list.first { $0.title == "Open in Terminal" }?.perform(context)
        XCTAssertEqual(list.first { $0.title == "Browse Into" }?.perform(context), .setQuery(tree.p("app") + "/"))
        XCTAssertTrue(list.first { $0.title == "Browse Into" }?.opensList ?? false)
        XCTAssertEqual(actionHost.effects, [
            .openWith(URL(fileURLWithPath: tree.p("app/Package.swift")), application: Self.xcode),
            .copy("feature/x"),
            .openURL(URL(string: "https://github.com/o/app")!),
            .openWith(URL(fileURLWithPath: tree.p("app"), isDirectory: true), application: Self.terminal),
        ])
    }

    func testOpenInXcodeOnlyWithAnXcodeDocumentAndNoRemoteWithoutOrigin() async throws {
        tree.repo("plain")
        tree.repo("proj")
        tree.write("proj/Proj.xcodeproj/project.pbxproj")
        await start()
        let plain = try XCTUnwrap(rows("plain").first)
        XCTAssertFalse(actions(plain).contains { $0.title == "Open in Xcode" })
        XCTAssertFalse(actions(plain).contains { $0.title == "Open Remote in Browser" }, "no origin: hidden")
        let proj = try XCTUnwrap(rows("proj").first)
        XCTAssertTrue(actions(proj).contains { $0.title == "Open in Xcode" })
        XCTAssertEqual(GitMetadata.xcodeDocument(inRepository: tree.p("proj"))?.lastPathComponent, "Proj.xcodeproj")
    }

    func testReturnStartsClaudeCodeWhenClaudeIsInstalledOtherwiseOpensTheFolder() async throws {
        tree.repo("monocle")
        await start()
        let row = try XCTUnwrap(rows("mon").first)
        let action = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: row, query: "mon", host: actionHost)))
        XCTAssertEqual(action.id, ProjectActions.claudeCodeID)
        XCTAssertEqual(action.perform(ActionContext(item: row, query: "mon", host: actionHost)), .dismiss)
        guard case .openURL(let url)? = actionHost.effects.first else { return XCTFail("\(actionHost.effects)") }
        XCTAssertTrue(url.absoluteString.hasPrefix("claude://code/new?folder="), "HandoffKit's Claude Code route")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, tree.p("monocle"))

        installed[ProjectApps.claude] = nil
        let fallback = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: row, query: "mon", host: actionHost)))
        XCTAssertEqual(fallback.title, "Open in Finder")
    }

    func testTheClaudeCodeScopeAlwaysStartsASession() async throws {
        tree.repo("monocle")
        await start()
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(openIn: .finder, folders: [self.tree.root])) }
        let row = try XCTUnwrap(rows("mon", keyword: ProjectsProvider.keyword).first)
        let plain = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: row, query: "mon", host: actionHost)))
        XCTAssertEqual(plain.title, "Open in Finder", "the setting decides outside the scope")
        let scoped = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: row, query: "cc mon", host: actionHost)))
        XCTAssertEqual(scoped.id, ProjectActions.claudeCodeID)
        XCTAssertEqual(scoped.perform(ActionContext(item: row, query: "cc mon", host: actionHost)), .dismiss)
        guard case .openURL(let url)? = actionHost.effects.last else { return XCTFail("\(actionHost.effects)") }
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, tree.p("monocle"))
        XCTAssertEqual(url.scheme, "claude")
    }

    func testAChosenEditorThatIsNotInstalledFallsBackToFinder() async throws {
        tree.repo("monocle")
        await start()
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(openIn: .vsCode, folders: [self.tree.root])) }
        let row = try XCTUnwrap(rows("mon").first)
        XCTAssertEqual(registrar.actions.defaultAction(for: ActionContext(item: row, query: "", host: actionHost))?.title, "Open in Finder")
        installed[ProjectApps.vsCode] = URL(fileURLWithPath: "/Fixtures/Applications/Visual Studio Code.app")
        XCTAssertEqual(registrar.actions.defaultAction(for: ActionContext(item: row, query: "", host: actionHost))?.title, "Open in VS Code")
        // Claude Code chosen, then Claude removed: Finder too, except in the "cc" scope, where
        // Claude Code was asked for by name and its failure is the answer.
        settings.update { $0.setModuleSettings(ProjectsModule.moduleName, ProjectsOptions(openIn: .claudeCode, folders: [self.tree.root])) }
        installed[ProjectApps.claude] = nil
        XCTAssertEqual(registrar.actions.defaultAction(for: ActionContext(item: row, query: "", host: actionHost))?.title, "Open in Finder")
        let scoped = try XCTUnwrap(registrar.actions.defaultAction(for: ActionContext(item: row, query: "cc mon", host: actionHost)))
        XCTAssertEqual(scoped.id, ProjectActions.claudeCodeID)
        XCTAssertEqual(scoped.perform(ActionContext(item: row, query: "cc mon", host: actionHost)), .failed("Claude is not installed"))
    }

    func testTheSettingsPage() async throws {
        await start()
        let pane = try XCTUnwrap(registrar.settingsPanes.first { $0.id == "Projects" })
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.id), ["openIn", "folders", "count"])
        XCTAssertEqual(fields[0].get(), .string("Automatic"))
        guard case .choice(let choices) = fields[0].kind else { return XCTFail("\(fields[0].kind)") }
        XCTAssertEqual(choices, ["Automatic", "Claude Code", "Xcode", "Finder"], "only what is installed")
        fields[0].set(.string("Xcode"))
        XCTAssertEqual(ProjectsOptions.read(settings.settings).openIn, .xcode)
        XCTAssertEqual(pane.fields()[0].get(), .string("Xcode"))
        installed[ProjectApps.xcode] = nil
        guard case .choice(let kept) = pane.fields()[0].kind else { return XCTFail() }
        XCTAssertEqual(kept, ["Automatic", "Claude Code", "Xcode", "Finder"], "the chosen one stays listed once removed")
        pane.fields()[0].set(.string("Automatic"))
        XCTAssertNil(ProjectsOptions.read(settings.settings).openIn, "back to automatic")
        fields[1].set(.array([.array([.string("~/Work")])]))
        XCTAssertEqual(ProjectsOptions.read(settings.settings).folders, ["~/Work"])
        XCTAssertEqual(ProjectsOptions(folders: ["~/Work", " ", "/abs"]).expandedFolders(home: "/Users/someone"),
                       ["/Users/someone/Work", "/abs"])
    }

    // MARK: Benchmark

    /// design/WAVE6.md: 300 projects add under 0.1 ms to a keystroke. Asserted loosely in a
    /// debug build; the release figure is printed.
    func testKeystrokeCostWithThreeHundredProjects() async {
        await start(folders: [])
        index.repositoryFolders = (0..<300).map { "/Fixtures/dev/group\($0 / 30)/project-\($0)-\(["api", "web", "kit", "app"][$0 % 4])" }
        index.onRepositoriesChange?()
        let rebuilt = expectation(description: "rebuilt")
        DispatchQueue.main.async { rebuilt.fulfill() }
        await fulfillment(of: [rebuilt], timeout: 2)
        XCTAssertEqual(provider.items.count, 300)
        let keys = ["p", "pr", "pro", "proj", "a", "ap", "api", "w", "we", "web", "k", "ki", "kit", "1", "12"]
        var samples: [Double] = []
        var out: [Candidate] = []
        out.reserveCapacity(64)
        for round in 0..<220 {
            for key in keys {
                out.removeAll(keepingCapacity: true)
                let q = Query(raw: key)
                let t0 = DispatchTime.now().uptimeNanoseconds
                provider.query(q, into: &out)
                let micros = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000
                if round >= 20 { samples.append(micros) }
            }
        }
        samples.sort()
        let median = samples[samples.count / 2]
        #if DEBUG
        let ceiling = 1_000.0
        let build = "debug"
        #else
        let ceiling = 100.0
        let build = "release"
        #endif
        print("PROJECTS BENCH (\(build) build, 300 projects): median \(String(format: "%.1f", median)) µs per keystroke, p99 \(String(format: "%.1f", samples[samples.count * 99 / 100])) µs")
        XCTAssertLessThan(median, ceiling)
        XCTAssertEqual(provider.branches.reads, 0)
    }
}
