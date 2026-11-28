import Foundation
import Testing
@testable import SystemCommandsKitSystem

/// Only the generic plumbing of the system target is tested here. The children launched
/// are `/usr/bin/true`, `/usr/bin/false`, `/bin/sh -c` printing to its own stderr, and
/// `/usr/bin/tail -f /dev/null` (which does nothing until it is stopped). No AppleScript,
/// no osascript, no killall, no pmset, no IOKit, no volume or preference access.
/// RULE: never call `LiveMechanismExecutor.execute`, `LiveSystemControl` or
/// `LiveSystemStateQuery` from a test.
/// Serialized so the "no capture file left behind" check cannot see another test's file.
@Suite(.serialized) struct ChildProcessTests {
    @Test func zeroExitIsReported() async throws {
        let result = try await ChildProcess.run(executable: "/usr/bin/true", arguments: [], timeout: 10)
        #expect(result == ChildProcessResult(status: 0, standardError: ""))
    }

    @Test func nonZeroExitIsReportedNotThrown() async throws {
        let result = try await ChildProcess.run(executable: "/usr/bin/false", arguments: [], timeout: 10)
        #expect(result.status != 0)
    }

    @Test func missingExecutableThrowsLaunchFailed() async {
        let path = "/nonexistent-\(UUID().uuidString)/tool"
        do {
            _ = try await ChildProcess.run(executable: path, arguments: [], timeout: 10)
            Issue.record("expected an error")
        } catch let error as LiveSystemError {
            guard case .launchFailed(let executable, _) = error else {
                Issue.record("expected .launchFailed, got \(error)")
                return
            }
            #expect(executable == path)
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }

    @Test func standardErrorIsCapturedOnlyOnRequestAndTheTempFileIsRemoved() async throws {
        let script = "printf 'line one\\n12:34: execution error: Nope. (-1743)\\n' >&2; exit 1"
        let captured = try await ChildProcess.run(
            executable: "/bin/sh", arguments: ["-c", script], timeout: 10, captureStandardError: true)
        #expect(captured.status == 1)
        #expect(captured.standardError == "line one\n12:34: execution error: Nope. (-1743)\n")
        #expect(OSAScriptFailure.error(status: captured.status, standardError: captured.standardError)
            == .appleScript(number: -1743, message: "Nope."))

        let ignored = try await ChildProcess.run(executable: "/bin/sh", arguments: ["-c", script], timeout: 10)
        #expect(ignored == ChildProcessResult(status: 1, standardError: ""))

        let leftovers = try FileManager.default
            .contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("SystemCommandsKit-stderr-") }
        #expect(leftovers.isEmpty)
    }

    @Test func capturedStandardErrorIsCapped() async throws {
        // 200 kB of 'x' on stderr; only the first 64 kB is kept and the child is not blocked.
        let script = "head -c 200000 /dev/zero | tr '\\0' x >&2"
        let result = try await ChildProcess.run(
            executable: "/bin/sh", arguments: ["-c", script], timeout: 20, captureStandardError: true)
        #expect(result.status == 0)
        #expect(result.standardError.utf8.count == ChildProcess.standardErrorLimit)
    }

    @Test func aChildThatNeverFinishesTimesOutPromptlyAndIsStopped() async {
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await ChildProcess.run(
                executable: "/usr/bin/tail", arguments: ["-f", "/dev/null"], timeout: 0.2)
            Issue.record("expected a timeout")
        } catch let error as LiveSystemError {
            #expect(error == .timedOut(executable: "/usr/bin/tail", seconds: 0.2))
        } catch {
            Issue.record("unexpected error type \(error)")
        }
        let elapsed = clock.now - start
        #expect(elapsed >= .milliseconds(150))
        #expect(elapsed < .seconds(5), "the caller must not wait for the child to die")
    }

    @Test func timeoutAndExitRacingNeverResumeTwice() async {
        // Children that exit at about the moment the timeout fires: either outcome is
        // acceptable, a double resume would crash the test process.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    _ = try? await ChildProcess.run(executable: "/usr/bin/true", arguments: [], timeout: 0.004)
                }
            }
        }
    }

    @Test func launchHelperMapsNonZeroExitAndRespectsFireAndForget() async throws {
        try await LiveMechanismExecutor.launch("/usr/bin/true", [], waitsForExit: true, timeout: 10)
        try await LiveMechanismExecutor.launch("/usr/bin/true", [], waitsForExit: false, timeout: 10)
        await #expect(throws: LiveSystemError.self) {
            try await LiveMechanismExecutor.launch("/usr/bin/false", [], waitsForExit: true, timeout: 10)
        }
        await #expect(throws: LiveSystemError.self) {
            try await LiveMechanismExecutor.launch("/nonexistent/tool", [], waitsForExit: false, timeout: 10)
        }
    }

    @Test func aRunDoesNotBlockTheMainActor() async {
        // A child that never exits is waited on from the main actor with a 1 s timeout.
        // Other main-actor work must get through long before that; if the wait blocked
        // the main thread, the ticks could not finish until the timeout fired.
        let probe = await MainActorProbe.tickWhileWaiting()
        #expect(probe.ticks == 5)
        #expect(probe.ticksTook < .milliseconds(500), "main actor was held for \(probe.ticksTook)")
        #expect(probe.waitTook >= .milliseconds(900))
    }
}

@MainActor
enum MainActorProbe {
    static func tickWhileWaiting() async -> (ticks: Int, ticksTook: Duration, waitTook: Duration) {
        let clock = ContinuousClock()
        let start = clock.now
        // Inherits the main actor: the call to ChildProcess.run is made from it.
        let waiting = Task { @MainActor in
            _ = try? await ChildProcess.run(
                executable: "/usr/bin/tail", arguments: ["-f", "/dev/null"], timeout: 1)
            return clock.now - start
        }
        var ticks = 0
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(20))
            MainActor.assertIsolated()
            ticks += 1
        }
        let ticksTook = clock.now - start
        return (ticks, ticksTook, await waiting.value)
    }
}

@Suite struct ResumeOnceTests {
    @Test func firstResumeWinsAndLaterOnesAreRefused() async throws {
        let value: Int = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            #expect(once.resume(with: .success(1)))
            #expect(!once.resume(with: .success(2)))
            #expect(!once.resume(with: .failure(CancellationError())))
        }
        #expect(value == 1)
    }

    @Test func concurrentResumersProduceExactlyOneWinner() async throws {
        for _ in 0..<50 {
            let winners = Counter()
            let _: Int = try await withCheckedThrowingContinuation { continuation in
                let once = ResumeOnce(continuation)
                DispatchQueue.concurrentPerform(iterations: 8) { index in
                    if once.resume(with: .success(index)) { winners.increment() }
                }
            }
            #expect(winners.value == 1)
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite struct OSAScriptFailureTests {
    @Test(arguments: [
        ("36:44: execution error: Not authorized to send Apple events to System Events. (-1743)\n",
         -1743, "Not authorized to send Apple events to System Events."),
        ("0:7: execution error: System Events got an error: osascript is not allowed to send keystrokes. (1002)",
         1002, "System Events got an error: osascript is not allowed to send keystrokes."),
        ("warning: something\n23:28: syntax error: Expected end of line but found identifier. (-2741)\n",
         -2741, "Expected end of line but found identifier."),
        ("execution error: Finder got an error: The operation can’t be completed (in use). (-47)",
         -47, "Finder got an error: The operation can’t be completed (in use)."),
        ("something went wrong", 0, "something went wrong"),
        ("ends with (words)", 0, "ends with (words)"),
        ("()", 0, "()"),
        (")", 0, ")"),
        ("(", 0, "("),
        ("", 0, "osascript exited with status 1"),
        ("   \n\n", 0, "osascript exited with status 1"),
    ])
    func parses(standardError: String, number: Int, message: String) {
        #expect(OSAScriptFailure.error(status: 1, standardError: standardError)
            == .appleScript(number: number, message: message))
    }

    @Test func automationDenialIsRecognised() {
        let denied = OSAScriptFailure.error(
            status: 1, standardError: "1:2: execution error: Not authorized to send Apple events to Finder. (-1743)")
        #expect(denied.isAutomationDenied)
        #expect(!OSAScriptFailure.error(status: 1, standardError: "x (-47)").isAutomationDenied)
        #expect(!LiveSystemError.timedOut(executable: "/usr/bin/osascript", seconds: 1).isAutomationDenied)
    }

    @Test func hostileInputDoesNotCrash() {
        let huge = String(repeating: "(", count: 50_000) + String(repeating: ")", count: 50_000)
        _ = OSAScriptFailure.error(status: 1, standardError: huge)
        _ = OSAScriptFailure.error(status: 1, standardError: "\u{0}\u{FFFD}(-9223372036854775808)")
        _ = OSAScriptFailure.error(status: 1, standardError: "(99999999999999999999999999)")
    }
}
