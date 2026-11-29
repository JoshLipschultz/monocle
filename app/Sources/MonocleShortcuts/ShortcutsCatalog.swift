import Foundation

/// One shortcut of the user's Shortcuts library, as `shortcuts list --show-identifiers` names it.
public struct ShortcutEntry: Equatable, Hashable, Sendable {
    public var name: String
    /// The shortcut's UUID. What `shortcuts run` is given, so a renamed shortcut still runs and
    /// two shortcuts with one name are told apart; also the stable part of the row's id.
    public var identifier: String

    public init(name: String, identifier: String) {
        self.name = name
        self.identifier = identifier
    }
}

/// Reads the output of `shortcuts list --show-identifiers`: one "Name (UUID)" per line.
public enum ShortcutsListParser {
    /// The shortcuts in the order listed. Only the LAST parenthesised group of a line is the
    /// identifier, and only when it is a UUID, so a name with its own parentheses ("Resize (Web)")
    /// keeps them. Lines that are not "Name (UUID)" are skipped.
    public static func parse(_ output: String) -> [ShortcutEntry] {
        var out: [ShortcutEntry] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasSuffix(")"), let open = line.lastIndex(of: "(") else { continue }
            let id = line[line.index(after: open)..<line.index(before: line.endIndex)]
            guard UUID(uuidString: String(id)) != nil else { continue }
            let name = line[..<open].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            out.append(ShortcutEntry(name: name, identifier: String(id)))
        }
        return out
    }
}

/// Lists the library. The real one runs the `shortcuts` command-line tool; tests pass a fake.
/// Called off the main thread.
public protocol ShortcutsListing: Sendable {
    /// Throws when the tool is missing or fails; the module then shows no rows.
    func list() throws -> [ShortcutEntry]
}

/// One run of a shortcut, as the module hands it to the runner. The input files already exist
/// (the module made them); the output file does not, the shortcut writes it if it has output.
public struct ShortcutRunRequest: Equatable, Sendable {
    public var identifier: String
    /// Passed to the shortcut as its input, in order (`--input-path` once per file).
    public var inputPaths: [URL]
    /// Where a result goes (`--output-path`), or nil when nobody will read it.
    public var outputPath: URL?
    /// The result is asked for as plain text (`--output-type public.plain-text`). Only for "Run and
    /// Copy Result", where the user asked for text by name: a shortcut whose result is an image or
    /// a file may fail to turn it into text, and a plain Run must not fail over a result it
    /// usually drops. Without it the result is written in its own type, kept only when it is text.
    public var outputAsText: Bool

    public init(identifier: String, inputPaths: [URL] = [], outputPath: URL? = nil, outputAsText: Bool = false) {
        self.identifier = identifier
        self.inputPaths = inputPaths
        self.outputPath = outputPath
        self.outputAsText = outputAsText
    }
}

/// How a run ended.
public enum ShortcutRunResult: Equatable, Sendable {
    case success
    /// Why it failed, in a few words for the notice row ("Timed out after 60 seconds").
    case failure(String)
}

/// Runs shortcuts. The real one starts the `shortcuts` tool in a background process; tests pass
/// a fake that records the request, so no shortcut ever runs in a test.
public protocol ShortcutsRunning: Sendable {
    func run(_ request: ShortcutRunRequest) async -> ShortcutRunResult
}
