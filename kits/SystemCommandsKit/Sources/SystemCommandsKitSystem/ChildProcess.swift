import Foundation

/// What a finished child process left behind.
struct ChildProcessResult: Sendable, Equatable {
    var status: Int32
    /// Captured standard error (at most 64 kB), empty unless capture was requested.
    var standardError: String
}

/// Launches a child process without ever blocking the calling thread, with a hard timeout.
///
/// This is the only generic, side-effect-neutral part of the system target, and the only
/// part its tests exercise (against `/usr/bin/true`, `/usr/bin/false` and friends).
enum ChildProcess {
    static let standardErrorLimit = 64 * 1024

    /// Runs `executable` and suspends until it exits or `timeout` passes.
    ///
    /// - On timeout the child is sent SIGTERM (then SIGKILL two seconds later if it is
    ///   still there) and ``LiveSystemError/timedOut(executable:seconds:)`` is thrown at
    ///   once, without waiting for the child to die.
    /// - A non-zero exit is NOT an error here; the caller decides.
    /// - Task cancellation is deliberately ignored: the user asked for the command, and
    ///   the panel closing right after Return must not kill it half way.
    static func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        captureStandardError: Bool = false
    ) async throws -> ChildProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice

        var captureURL: URL?
        if captureStandardError {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("SystemCommandsKit-stderr-\(UUID().uuidString)")
            if FileManager.default.createFile(atPath: url.path, contents: nil),
                let handle = try? FileHandle(forWritingTo: url)
            {
                process.standardError = handle
                captureURL = url
            }
        }
        if captureURL == nil { process.standardError = FileHandle.nullDevice }
        let capture = captureURL
        defer {
            if let capture { try? FileManager.default.removeItem(at: capture) }
        }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            process.terminationHandler = { finished in
                once.resume(with: .success(finished.terminationStatus))
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                once.resume(with: .failure(LiveSystemError.launchFailed(
                    executable: executable, message: error.localizedDescription)))
                return
            }
            let pid = process.processIdentifier
            let queue = DispatchQueue.global(qos: .utility)
            queue.asyncAfter(deadline: .now() + timeout) {
                // Only signal a child that has not been reaped yet (otherwise the pid
                // could already belong to someone else).
                guard once.resume(with: .failure(LiveSystemError.timedOut(
                    executable: executable, seconds: timeout)))
                else { return }
                process.terminate()
                queue.asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }

        var standardError = ""
        if let capture, let handle = try? FileHandle(forReadingFrom: capture) {
            let data = (try? handle.read(upToCount: standardErrorLimit)) ?? Data()
            try? handle.close()
            standardError = String(decoding: data, as: UTF8.self)
        }
        return ChildProcessResult(status: status, standardError: standardError)
    }
}

/// Resumes a continuation exactly once, whichever of "finished" and "timed out" comes
/// first; the loser is told so and does nothing.
final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    /// Returns true if this call was the one that resumed the continuation.
    @discardableResult
    func resume(with result: Result<Value, any Error>) -> Bool {
        lock.lock()
        let taken = continuation
        continuation = nil
        lock.unlock()
        guard let taken else { return false }
        taken.resume(with: result)
        return true
    }
}

/// Turns what `/usr/bin/osascript` printed on failure into a ``LiveSystemError``.
///
/// osascript writes lines such as
/// `36:44: execution error: Not authorized to send Apple events to System Events. (-1743)`
/// and exits non-zero. The trailing parenthesised integer is the AppleScript error number.
enum OSAScriptFailure {
    static func error(status: Int32, standardError: String) -> LiveSystemError {
        let text = standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        // Last non-empty line carries the error.
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        var number = 0
        var message = line
        if line.hasSuffix(")"), let open = line.lastIndex(of: "(") {
            let inside = line[line.index(after: open)..<line.index(before: line.endIndex)]
            if let parsed = Int(inside) {
                number = parsed
                message = String(line[..<open]).trimmingCharacters(in: .whitespaces)
            }
        }
        for marker in ["execution error: ", "syntax error: "] {
            if let range = message.range(of: marker) {
                message = String(message[range.upperBound...])
                break
            }
        }
        if message.isEmpty { message = "osascript exited with status \(status)" }
        return .appleScript(number: number, message: message)
    }
}
