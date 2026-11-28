// UNVERIFIED: no real mechanism in this file has ever been executed. The file compiles;
// the child-process plumbing and the osascript error parsing it relies on (ChildProcess.swift)
// are tested against harmless binaries and canned text; nothing else has had any check.
// See the README table before relying on any of it.

import Foundation
import IOKit
import IOKit.pwr_mgt
import SystemCommandsKit

/// A failure reported by a real mechanism.
public enum LiveSystemError: Error, Sendable, Equatable {
    /// The script failed. `-1743` means the user declined the Automation prompt; `-25211`
    /// / `1002` usually mean Accessibility has not been granted. `number` is 0 when
    /// osascript gave no error number.
    case appleScript(number: Int, message: String)
    /// The executable could not be started at all (missing, not executable).
    case launchFailed(executable: String, message: String)
    /// The executable ran and exited with a non-zero status.
    case processFailed(executable: String, status: Int32)
    /// The step did not finish in time and its process was told to stop. The underlying
    /// request may ALREADY have reached the system (an Apple event that was delivered is
    /// not recalled), so a timed-out restart or empty-trash can still take effect.
    case timedOut(executable: String, seconds: TimeInterval)
    case powerManagement(code: Int32)
    case privateSymbolMissing(String)
    /// These volumes could not be unmounted (usually: in use).
    case ejectFailed(volumes: [String])

    /// True when the error is the user having refused Automation access.
    public var isAutomationDenied: Bool {
        if case .appleScript(number: -1743, _) = self { return true }
        return false
    }
}

/// The real ``SystemMechanismExecutor``.
///
/// Threading: `execute` is nonisolated and never touches the main actor. AppleScript and
/// command-line steps run in a child process and suspend (not block) the caller; the IOKit,
/// CFPreferences and private-lock calls are short synchronous calls made on the caller's
/// executor. So `await`ing it from the main actor keeps the UI live even while System
/// Events is launching, a permission prompt is up, or Finder is showing its own dialog.
public struct LiveMechanismExecutor: SystemMechanismExecutor {
    /// How long an AppleScript step may take. Generous by default because the clock runs
    /// while the user reads a first-use permission prompt or Finder's own warning.
    public var scriptTimeout: TimeInterval
    /// How long `killall` / `pmset` may take.
    public var processTimeout: TimeInterval

    public init(scriptTimeout: TimeInterval = 120, processTimeout: TimeInterval = 15) {
        self.scriptTimeout = scriptTimeout
        self.processTimeout = processTimeout
    }

    public func execute(_ mechanism: SystemMechanism) async throws {
        switch mechanism {
        case .appleScript(let source):
            let osascript = "/usr/bin/osascript"
            let result = try await ChildProcess.run(
                executable: osascript, arguments: ["-e", source],
                timeout: scriptTimeout, captureStandardError: true)
            guard result.status == 0 else {
                throw OSAScriptFailure.error(status: result.status, standardError: result.standardError)
            }
        case .launchProcess(let executable, let arguments, let waitsForExit):
            try await Self.launch(executable, arguments, waitsForExit: waitsForExit, timeout: processTimeout)
        case .powerManagementSleep:
            try Self.sleepSystem()
        case .toggleFinderShowAllFilesPreference:
            Self.toggleFinderShowAllFiles()
        case .privateLockScreen:
            try Self.privateLock()
        case .unmountEjectableVolumes:
            try await Self.unmountEjectableVolumes()
        }
    }

    static func launch(
        _ executable: String, _ arguments: [String], waitsForExit: Bool, timeout: TimeInterval
    ) async throws {
        guard waitsForExit else {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                throw LiveSystemError.launchFailed(
                    executable: executable, message: error.localizedDescription)
            }
            return
        }
        let result = try await ChildProcess.run(
            executable: executable, arguments: arguments, timeout: timeout)
        guard result.status == 0 else {
            throw LiveSystemError.processFailed(executable: executable, status: result.status)
        }
    }

    private static func sleepSystem() throws {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard port != 0 else { throw LiveSystemError.powerManagement(code: -1) }
        defer { IOServiceClose(port) }
        let result = IOPMSleepSystem(port)
        guard result == kIOReturnSuccess else {
            throw LiveSystemError.powerManagement(code: result)
        }
    }

    private static func toggleFinderShowAllFiles() {
        let domain = "com.apple.finder" as CFString
        let key = "AppleShowAllFiles" as CFString
        let current = CFPreferencesGetAppBooleanValue(key, domain, nil)
        CFPreferencesSetAppValue(key, current ? kCFBooleanFalse : kCFBooleanTrue, domain)
        CFPreferencesAppSynchronize(domain)
    }

    private static func privateLock() throws {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        let name = "SACLockScreenImmediate"
        guard let handle = dlopen(path, RTLD_NOW), let symbol = dlsym(handle, name) else {
            throw LiveSystemError.privateSymbolMissing(name)
        }
        typealias LockFunction = @convention(c) () -> Int32
        _ = unsafeBitCast(symbol, to: LockFunction.self)()
    }

    /// The single source of truth for "what would Eject All Disks eject": mounted,
    /// non-hidden, non-root volumes whose `volumeIsEjectable` is true (external drives,
    /// disk images, optical media; not network shares). Used by both the eject step and
    /// ``LiveSystemStateQuery``. Returns nil if the volume list could not be read.
    static func ejectableVolumeURLs() -> [URL]? {
        let keys: Set<URLResourceKey> = [.volumeIsEjectableKey, .volumeIsRootFileSystemKey]
        guard let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes])
        else { return nil }
        return volumes.filter {
            guard let values = try? $0.resourceValues(forKeys: keys) else { return false }
            return values.volumeIsEjectable == true && values.volumeIsRootFileSystem != true
        }
    }

    private static func unmountEjectableVolumes() async throws {
        var failed: [String] = []
        for volume in ejectableVolumeURLs() ?? [] {
            // Ejecting a disk takes its other partitions with it; skip ones already gone.
            guard (try? volume.checkResourceIsReachable()) == true else { continue }
            do {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, any Error>) in
                    FileManager.default.unmountVolume(
                        at: volume, options: [.allPartitionsAndEjectDisk, .withoutUI]
                    ) { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    }
                }
            } catch {
                failed.append(volume.lastPathComponent)
            }
        }
        if !failed.isEmpty { throw LiveSystemError.ejectFailed(volumes: failed) }
    }
}

/// Entry point for the app: the real ``SystemControl``.
public enum LiveSystemControl {
    /// - Parameter lockStrategy: required; see ``MechanismSystemControl/init(executor:lockStrategy:)``.
    public static func make(
        lockStrategy: LockScreenStrategy,
        executor: LiveMechanismExecutor = LiveMechanismExecutor()
    ) -> MechanismSystemControl {
        MechanismSystemControl(executor: executor, lockStrategy: lockStrategy)
    }
}

/// The real ``SystemStateQuery``. Read-only: asks Foundation for mounted volumes and
/// their `volumeIsEjectable` flag, through the same function the eject step uses, so the
/// command is shown exactly when it would have something to eject. Can block briefly on a
/// slow network mount; it is `async` and nonisolated, so awaiting it does not block the
/// main actor. If the list cannot be read it answers true (show the command).
public struct LiveSystemStateQuery: SystemStateQuery {
    public init() {}

    public func isSatisfied(_ requirement: SystemRequirement) async -> Bool {
        switch requirement {
        case .ejectableVolumeMounted:
            guard let volumes = LiveMechanismExecutor.ejectableVolumeURLs() else { return true }
            return !volumes.isEmpty
        }
    }
}
