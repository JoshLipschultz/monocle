import Foundation
import MonocleCore

/// What a shortcut is given as its input.
public enum ShortcutRunInput: Equatable, Sendable {
    case none
    /// Written to a private temporary file, which the shortcut gets as its input file.
    case text(String)
    /// Passed as they are, one `--input-path` each (Instant Send's held files).
    case files([URL])
}

/// One run from start to end, off the main thread: the temporary files it needs, the run, its
/// text result, and the files removed again whatever happened.
///
/// Privacy (design/WAVE6.md, shortcuts-items): the files go in a folder of their own under the
/// temporary directory, readable by this user only (0700, the text file 0600), and the folder is
/// removed when the run ends, also when it fails or times out.
enum ShortcutRunJob {
    /// The input file's name inside the run's folder.
    static let inputName = "input.txt"
    /// The output file's name. Without `--output-type` the tool may take the type from the
    /// extension, so a run that did not ask for text gets a name without one.
    static func outputName(asText: Bool) -> String { asText ? "output.txt" : "output" }
    /// More of a result than this is not read: the row shows one line, and a copy this long is
    /// not a result anyone meant to paste.
    static let maxOutputBytes = 1 << 20

    /// - Parameter outputAsText: the result is asked for as text (`ShortcutRunRequest.outputAsText`).
    static func perform(identifier: String, input: ShortcutRunInput, wantsOutput: Bool, outputAsText: Bool = false,
                        runner: any ShortcutsRunning, temporaryDirectory: URL) async -> (ShortcutRunResult, String?) {
        let needsFolder = wantsOutput || { if case .text = input { return true } else { return false } }()
        var folder: URL?
        if needsFolder {
            folder = makePrivateFolder(in: temporaryDirectory)
            guard folder != nil else { return (.failure("Its input could not be prepared"), nil) }
        }
        defer { if let folder { try? FileManager.default.removeItem(at: folder) } }

        var inputs: [URL] = []
        switch input {
        case .none: break
        case .files(let files): inputs = files
        case .text(let text):
            let file = folder!.appendingPathComponent(inputName)
            guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else {
                return (.failure("Its input could not be prepared"), nil)
            }
            inputs = [file]
        }
        let outputFile = wantsOutput ? folder!.appendingPathComponent(outputName(asText: outputAsText)) : nil
        let result = await runner.run(ShortcutRunRequest(identifier: identifier, inputPaths: inputs,
                                                                  outputPath: outputFile, outputAsText: outputAsText))
        guard result == .success, let outputFile else { return (result, nil) }
        return (result, readOutput(outputFile))
    }

    /// A new folder only this user can open, or nil.
    static func makePrivateFolder(in directory: URL) -> URL? {
        let folder = directory.appendingPathComponent("monocle-shortcut-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return folder
        } catch {
            return nil
        }
    }

    /// The result as text, nil when the shortcut wrote none, only whitespace, or something that is
    /// not UTF-8 text (an image or a file it returned in its own type): that is no text result.
    static func readOutput(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxOutputBytes), !data.isEmpty else { return nil }
        guard let text = decodeText(data, truncated: data.count == maxOutputBytes) else { return nil }
        return text.contains(where: { !$0.isWhitespace }) ? text : nil
    }

    /// Strict UTF-8. A read cut at `maxOutputBytes` may end inside a character: up to three bytes
    /// of it are dropped before the text is judged.
    static func decodeText(_ data: Data, truncated: Bool) -> String? {
        for cut in 0...(truncated ? min(3, data.count - 1) : 0) {
            if let text = String(data: data.dropLast(cut), encoding: .utf8) { return text }
        }
        return nil
    }
}

/// Starts runs and reports how they ended. Return hides the panel at once; the run goes on in
/// the background, and its end is told through `ShortcutNotices` (a failure on the next show)
/// or, when the user chose "Run and Copy Result", by copying the result through the action host.
@MainActor
final class ShortcutRuns {
    private let runner: any ShortcutsRunning
    private let temporaryDirectory: URL
    private let notices: ShortcutNotices
    /// The most recent run, so a test can wait for it to end.
    private(set) var lastRun: Task<Void, Never>?

    init(runner: any ShortcutsRunning, temporaryDirectory: URL, notices: ShortcutNotices) {
        self.runner = runner
        self.temporaryDirectory = temporaryDirectory
        self.notices = notices
    }

    /// - Parameter copyResult: the result goes on the clipboard when the run ends, whether the
    ///   panel is open or not (the user asked for it by name).
    /// - Parameter report: the launcher's notice for the action that started the run
    ///   (`ActionContext.updateNotice`). A failure goes there: the panel has hidden, so the
    ///   launcher shows it on the next show over whatever that show opens on (the recent items,
    ///   kept input), and Escape goes back to it (SPEC 24). Without one (no launcher) the failure
    ///   is a row on the empty field (`ShortcutNotices`).
    /// - Parameter fix: the failure's one row ("Open in Shortcuts").
    func start(_ shortcut: ShortcutEntry, input: ShortcutRunInput, copyResult: Bool, host: any ActionHost,
               report: NoticeUpdate? = nil, fix: Action? = nil) {
        let runner = self.runner, directory = temporaryDirectory
        let started = notices.showCount
        lastRun = Task { [notices] in
            let (result, output) = await Task.detached(priority: .userInitiated) {
                await ShortcutRunJob.perform(identifier: shortcut.identifier, input: input, wantsOutput: true,
                                             outputAsText: copyResult, runner: runner, temporaryDirectory: directory)
            }.value
            switch result {
            case .failure(let reason):
                if let report {
                    report(.failure(ShortcutRuns.failureMessage(shortcut, reason: reason), fix: fix))
                } else {
                    notices.postFailure(shortcut, reason: reason, runStartedAtShow: started)
                }
            case .success:
                guard let output else { return }
                if copyResult { host.copyToPasteboard(output) }
                else { notices.postResult(shortcut, output: output, runStartedAtShow: started) }
            }
        }
    }

    /// A failed run's notice line. The reason is one of the runner's few fixed phrases ("Timed
    /// out after 60 seconds"), never the tool's own output, which may name the user's files.
    static func failureMessage(_ shortcut: ShortcutEntry, reason: String) -> String {
        "\u{201C}\(shortcut.name)\u{201D} failed: \(reason)"
    }
}
