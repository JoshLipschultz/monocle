import Foundation
@testable import ActionsKit

/// Every call any fake receives, in order, with its exact arguments.
enum Call: Equatable, Sendable {
    case open(URL)
    case reveal(URL)
    case openWith(URL, app: URL)
    case quit(AppTarget)
    case hide(AppTarget)
    case terminate(AppTarget)
    case showInfo(URL)
    case setString(String)
    case setFileURLs([URL])
    case trash(URL)
    case preview(URL)
    case terminal(URL)
    case candidates(URL)
    case claude(URL)
    case confirm(ConfirmationRequest)
}

struct FakeError: Error, Equatable {}

/// One recorder shared by all fakes. Nothing here touches the system.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _failing = false

    var calls: [Call] { lock.withLock { _calls } }
    /// Calls other than the confirmation prompt.
    var effects: [Call] {
        calls.filter { if case .confirm = $0 { return false } else { return true } }
    }
    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    func record(_ call: Call) throws {
        let fail = lock.withLock { () -> Bool in
            _calls.append(call)
            return _failing
        }
        if fail { throw FakeError() }
    }

    func recordConfirm(_ request: ConfirmationRequest) {
        lock.withLock { _calls.append(.confirm(request)) }
    }
}

struct FakeWorkspace: WorkspaceActing {
    let r: Recorder
    func open(_ url: URL) async throws { try r.record(.open(url)) }
    func reveal(_ url: URL) async throws { try r.record(.reveal(url)) }
    func open(_ url: URL, withApplicationAt applicationURL: URL) async throws {
        try r.record(.openWith(url, app: applicationURL))
    }
    func quit(_ app: AppTarget) async throws { try r.record(.quit(app)) }
    func hide(_ app: AppTarget) async throws { try r.record(.hide(app)) }
    func terminate(_ app: AppTarget) async throws { try r.record(.terminate(app)) }
    func showInfo(_ url: URL) async throws { try r.record(.showInfo(url)) }
}

struct FakePasteboard: PasteboardWriting {
    let r: Recorder
    func setString(_ string: String) async throws { try r.record(.setString(string)) }
    func setFileURLs(_ urls: [URL]) async throws { try r.record(.setFileURLs(urls)) }
}

struct FakeFileOps: FileOperating {
    let r: Recorder
    func trash(_ url: URL) async throws { try r.record(.trash(url)) }
}

struct FakeQuickLook: QuickLookPreviewing {
    let r: Recorder
    func preview(_ url: URL) async throws { try r.record(.preview(url)) }
}

struct FakeTerminal: TerminalOpening {
    let r: Recorder
    func open(at directory: URL) async throws { try r.record(.terminal(directory)) }
}

struct FakeOpenWith: OpenWithProviding {
    let r: Recorder
    var result: [ApplicationCandidate] = []
    func applications(toOpen url: URL) async throws -> [ApplicationCandidate] {
        try r.record(.candidates(url))
        return result
    }
}

struct FakeClaude: ClaudeCodeHandingOff {
    let r: Recorder
    func startSession(in directory: URL) async throws { try r.record(.claude(directory)) }
}

struct FakeConfirm: Confirming {
    let r: Recorder
    let answer: Bool
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        r.recordConfirm(request)
        return answer
    }
}

struct FakeUsage: UsageScoring {
    var scores: [String: Double] = [:]
    func score(for action: ActionID, kind: ItemKind) -> Double {
        scores["\(kind.rawValue)/\(action.rawValue)"] ?? scores[action.rawValue] ?? 0
    }
}

/// A full fake environment. `confirm` is the answer the fake prompt gives.
func makeEnvironment(
    _ r: Recorder,
    confirm: Bool = true,
    optional: ActionCapabilities = .all,
    candidates: [ApplicationCandidate] = []
) -> ActionEnvironment {
    ActionEnvironment(
        workspace: FakeWorkspace(r: r),
        pasteboard: FakePasteboard(r: r),
        fileOps: FakeFileOps(r: r),
        confirm: FakeConfirm(r: r, answer: confirm),
        quickLook: optional.contains(.quickLook) ? FakeQuickLook(r: r) : nil,
        terminal: optional.contains(.terminal) ? FakeTerminal(r: r) : nil,
        openWith: optional.contains(.openWith) ? FakeOpenWith(r: r, result: candidates) : nil,
        claudeCode: optional.contains(.claudeCode) ? FakeClaude(r: r) : nil,
        // Extension-owned bits in `optional` are announced as provided
        // (the default `.all` fake environment provides everything).
        additionalCapabilities: optional
    )
}

// Paths that do not exist; no fake ever touches the disk.
let fileURL = URL(fileURLWithPath: "/nonexistent-actionskit/Docs/Report Q3.pdf")
let folderURL = URL(fileURLWithPath: "/nonexistent-actionskit/Projects/monocle", isDirectory: true)
let appURL = URL(fileURLWithPath: "/nonexistent-actionskit/Applications/Example App.app", isDirectory: true)

func fileContext(exists: Bool = true, writable: Bool = true, package: Bool = false) -> ItemContext {
    ItemContext(kind: .file, url: fileURL, isPackage: package, exists: exists, isWritable: writable)
}

func folderContext(exists: Bool = true, writable: Bool = true, package: Bool = false) -> ItemContext {
    ItemContext(kind: .folder, url: folderURL, isPackage: package, exists: exists, isWritable: writable)
}

func appContext(running: Bool = false, exists: Bool = true, bundleID: String? = "com.example.app", pid: Int32? = nil) -> ItemContext {
    ItemContext(kind: .app, url: appURL, isRunning: running, isPackage: true, exists: exists,
                isWritable: false, bundleIdentifier: bundleID, processIdentifier: pid)
}

func ids(_ actions: [Action]) -> [String] { actions.map(\.id.rawValue) }
