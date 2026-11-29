import Foundation
import MonocleCore

// The only file that starts a process. Constructed in `ShortcutsModule.register(in:)` alone;
// every test uses fakes of `ShortcutsListing` and `ShortcutsRunning`.

/// The `shortcuts` command-line tool that ships with macOS.
struct ShortcutsCLI: ShortcutsListing, ShortcutsRunning {
    static let defaultPath = "/usr/bin/shortcuts"
    /// A run that takes longer is ended, so a stuck shortcut cannot keep a process around.
    static let runTimeout: TimeInterval = 60
    /// Listing a large library takes well under a second; this only guards against a hang.
    static let listTimeout: TimeInterval = 20

    var executable = ShortcutsCLI.defaultPath

    enum Failure: Error { case missing, failed(Int32), timedOut }

    func list() throws -> [ShortcutEntry] {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw Failure.missing }
        let (status, output) = try Self.runSync(executable, ["list", "--show-identifiers"], timeout: Self.listTimeout)
        guard status == 0 else { throw Failure.failed(status) }
        return ShortcutsListParser.parse(output)
    }

    func run(_ request: ShortcutRunRequest) async -> ShortcutRunResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return .failure("The shortcuts tool is missing") }
        var arguments = ["run", request.identifier]
        for input in request.inputPaths { arguments += ["--input-path", input.path] }
        if let output = request.outputPath {
            arguments += ["--output-path", output.path]
            if request.outputAsText { arguments += ["--output-type", "public.plain-text"] }
        }
        let executable = self.executable, finalArguments = arguments
        return await withCheckedContinuation { (done: CheckedContinuation<ShortcutRunResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let (status, _) = try Self.runSync(executable, finalArguments, timeout: Self.runTimeout)
                    done.resume(returning: status == 0 ? .success : .failure("It ended with an error"))
                } catch Failure.timedOut {
                    done.resume(returning: .failure("Timed out after \(Int(Self.runTimeout)) seconds"))
                } catch {
                    done.resume(returning: .failure("It could not be started"))
                }
            }
        }
    }

    /// Runs the tool to the end on the calling (background) thread and returns its exit status and
    /// standard output. Standard error is discarded: it may name the user's files.
    private static func runSync(_ path: String, _ arguments: [String], timeout: TimeInterval) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timedOut = TimedOutFlag()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
        }
        // Read before waiting: a full pipe would otherwise block the tool forever.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if timedOut.isSet { throw Failure.timedOut }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Set from the timeout's queue, read on the runner's.
private final class TimedOutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
