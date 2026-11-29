import Foundation
import MonocleCore
@testable import MonocleProjects
@testable import MonocleShortcuts

/// A Shortcuts library that lists nothing: the harness's rows and goldens stay as they were, and
/// a test installs the shortcuts it needs (`ShortcutsProvider.install`).
struct EmptyShortcutsLister: ShortcutsListing {
    func list() throws -> [ShortcutEntry] { [] }
}

/// Writes down each run instead of running anything.
final class RecordingShortcutsRunner: ShortcutsRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [ShortcutRunRequest] = []
    private var _inputs: [[String?]] = []
    var requests: [ShortcutRunRequest] { lock.withLock { _requests } }
    /// The text of each input file while its run was under way.
    var inputs: [[String?]] { lock.withLock { _inputs } }
    private var _result: ShortcutRunResult = .success
    /// How every run ends (a success unless a test says otherwise).
    var result: ShortcutRunResult {
        get { lock.withLock { _result } }
        set { lock.withLock { _result = newValue } }
    }

    func run(_ request: ShortcutRunRequest) async -> ShortcutRunResult {
        let texts = request.inputPaths.map { try? String(contentsOf: $0, encoding: .utf8) }
        lock.withLock {
            _requests.append(request)
            _inputs.append(texts)
        }
        return result
    }
}

extension FixtureRegistration {
    /// Projects from the file index only: no project folder is looked into, no app is installed
    /// but Claude (at the harness's made-up path).
    @MainActor
    static func projects(in registrar: ModuleRegistrar, home: FixtureHome) -> ProjectsProvider {
        let environment = ProjectsEnvironment(
            home: home.canonical,
            applicationURL: { $0 == ProjectApps.claude ? AppHarness.claudeApp : nil },
            terminalApplication: { URL(fileURLWithPath: "/Fixtures/Applications/Terminal.app", isDirectory: true) },
            scan: { _ in [] })
        return ProjectsModule.register(in: registrar, environment: environment)
    }

    @MainActor
    static func shortcuts(in registrar: ModuleRegistrar, runner: RecordingShortcutsRunner) -> ShortcutsProvider {
        let environment = ShortcutsEnvironment(lister: EmptyShortcutsLister(), runner: runner, clipboardText: { nil },
                                               temporaryDirectory: FileManager.default.temporaryDirectory,
                                               icon: .symbol("square.stack.3d.up"))
        return ShortcutsModule.register(in: registrar, environment: environment)
    }
}
