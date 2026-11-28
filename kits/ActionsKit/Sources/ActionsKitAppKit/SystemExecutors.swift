import AppKit
import ActionsKit

// Real executors. NOT exercised by any test: each one acts on the user's
// actual session (opens apps, writes the general pasteboard, uses the real
// Trash). They compile under Swift 6 strict concurrency and are otherwise
// unverified; see README "Not verified".
//
// Quick Look, the confirmation prompt and the Claude Code hand-off need UI
// or app-level policy, so the host implements `QuickLookPreviewing`,
// `Confirming` and `ClaudeCodeHandingOff` itself.

public enum SystemExecutorError: Error, Sendable, Equatable {
    case openFailed(URL)
    case applicationNotRunning
    /// Several running processes fit the target and none could be singled out.
    case ambiguousApplication
    case requestRefused
    case applicationNotFound(String)
    case scriptFailed(String)
}

/// NSWorkspace / NSRunningApplication backed `WorkspaceActing`.
public struct SystemWorkspace: WorkspaceActing {
    public init() {}

    @MainActor
    public func open(_ url: URL) async throws {
        guard NSWorkspace.shared.open(url) else { throw SystemExecutorError.openFailed(url) }
    }

    @MainActor
    public func reveal(_ url: URL) async throws {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    public func open(_ url: URL, withApplicationAt applicationURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: applicationURL,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    @MainActor
    public func quit(_ app: AppTarget) async throws {
        guard try Self.running(app).terminate() else { throw SystemExecutorError.requestRefused }
    }

    @MainActor
    public func hide(_ app: AppTarget) async throws {
        guard try Self.running(app).hide() else { throw SystemExecutorError.requestRefused }
    }

    @MainActor
    public func terminate(_ app: AppTarget) async throws {
        guard try Self.running(app).forceTerminate() else { throw SystemExecutorError.requestRefused }
    }

    /// There is no public API for the Finder's Get Info window; this sends
    /// the Finder an Apple event by running `/usr/bin/osascript` as a child
    /// process. Nothing here runs on the main actor: the call suspends until
    /// the child exits (which, the first time, is after the user answers the
    /// Automation consent prompt), so the launcher's panel keeps taking
    /// input. The path travels as a script argument, never spliced into the
    /// script source.
    ///
    /// NEVER RUN by this package's tests. Needs `NSAppleEventsUsageDescription`
    /// in the host; will not work from a sandboxed host.
    public func showInfo(_ url: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "tell application \"Finder\"",
            "-e", "activate",
            "-e", "open information window of (POSIX file (item 1 of argv) as alias)",
            "-e", "end tell",
            "-e", "end run",
            "--", url.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            throw SystemExecutorError.scriptFailed("osascript exited with status \(status)")
        }
    }

    /// Which process a target means is decided by `AppTarget.resolve(among:)`
    /// in the core target (tested there with fakes): a process id is trusted
    /// only if that process is still the same bundle, the bundle URL is
    /// matched before the identifier, and an ambiguous match is refused.
    @MainActor
    private static func running(_ app: AppTarget) throws -> NSRunningApplication {
        let all = NSWorkspace.shared.runningApplications
        let candidates = all.map {
            RunningAppCandidate(
                processIdentifier: $0.processIdentifier,
                bundleURL: $0.bundleURL?.resolvingSymlinksInPath(),
                bundleIdentifier: $0.bundleIdentifier
            )
        }
        var target = app
        target.bundleURL = app.bundleURL.resolvingSymlinksInPath()
        switch target.resolve(among: candidates) {
        case .match(let pid):
            guard let found = all.first(where: { $0.processIdentifier == pid }), !found.isTerminated else {
                throw SystemExecutorError.applicationNotRunning
            }
            return found
        case .ambiguous:
            throw SystemExecutorError.ambiguousApplication
        case .notRunning:
            throw SystemExecutorError.applicationNotRunning
        }
    }
}

/// The general pasteboard.
public struct SystemPasteboard: PasteboardWriting {
    public init() {}

    @MainActor
    public func setString(_ string: String) async throws {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.setString(string, forType: .string) else { throw SystemExecutorError.requestRefused }
    }

    @MainActor
    public func setFileURLs(_ urls: [URL]) async throws {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects(urls.map { $0 as NSURL }) else { throw SystemExecutorError.requestRefused }
    }
}

/// The real Trash, via FileManager.
public struct SystemFileOps: FileOperating {
    public init() {}

    public func trash(_ url: URL) async throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

/// Opens a folder with a terminal application (Terminal.app by default,
/// which opens a new window at that directory).
public struct SystemTerminal: TerminalOpening {
    public var bundleIdentifier: String

    public init(bundleIdentifier: String = "com.apple.Terminal") {
        self.bundleIdentifier = bundleIdentifier
    }

    @MainActor
    public func open(at directory: URL) async throws {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw SystemExecutorError.applicationNotFound(bundleIdentifier)
        }
        try await SystemWorkspace().open(directory, withApplicationAt: appURL)
    }
}

/// Launch Services' list of apps able to open an item.
public struct SystemOpenWithProvider: OpenWithProviding {
    public init() {}

    /// Only the two Launch Services lookups run on the main actor; names and
    /// bundle identifiers (one `Info.plist` read per app) are gathered on the
    /// caller's executor, off the main thread.
    public func applications(toOpen url: URL) async throws -> [ApplicationCandidate] {
        let (appURLs, defaultPath) = await MainActor.run { () -> ([URL], String?) in
            let workspace = NSWorkspace.shared
            return (
                workspace.urlsForApplications(toOpen: url),
                workspace.urlForApplication(toOpen: url)?.standardizedFileURL.path
            )
        }
        return appURLs.map { appURL in
            ApplicationCandidate(
                url: appURL,
                name: FileManager.default.displayName(atPath: appURL.path),
                bundleIdentifier: ItemContext.readBundleIdentifier(ofBundleAt: appURL),
                isDefault: appURL.standardizedFileURL.path == defaultPath
            )
        }
    }
}
