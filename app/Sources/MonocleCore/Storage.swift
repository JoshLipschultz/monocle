import Foundation

/// Where Monocle keeps its files. Everything that persists goes through one of
/// these, so tests (and a second profile) can point it at a temporary folder.
/// The default is ~/Library/Application Support/Monocle; nothing in the
/// package reads or writes that folder except through `StorageRoot.default`,
/// which only the app's composition root calls.
public struct StorageRoot: Sendable, Equatable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var `default`: StorageRoot {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return StorageRoot(url: base.appendingPathComponent("Monocle", isDirectory: true))
    }

    public var settingsFile: URL { url.appendingPathComponent("settings.json") }
    /// User theme files (*.json), loaded in addition to the shipped ones.
    public var themesDirectory: URL { url.appendingPathComponent("Themes", isDirectory: true) }
    public var logsDirectory: URL { url.appendingPathComponent("Logs", isDirectory: true) }
    public var timingLog: URL { logsDirectory.appendingPathComponent("timing.jsonl") }

    /// A private folder for a module ("Learning", "Files", "Clipboard"). Not created until asked for.
    public func moduleDirectory(_ name: String) -> URL {
        url.appendingPathComponent("Modules", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    @discardableResult
    public func ensure(_ directory: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            Log.line("storage: cannot create \(directory.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    /// Writes atomically, creating the parent folder.
    public func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}

/// Time, injectable so usage decay (30-day half-life) can be tested.
public protocol MonocleClock: Sendable {
    func now() -> Date
}

public struct SystemClock: MonocleClock {
    public init() {}
    public func now() -> Date { Date() }
}

public enum Log {
    /// One line on stderr. Never put file or item names from the user's folders in it.
    public static func line(_ s: String) {
        FileHandle.standardError.write(Data("[monocle] \(s)\n".utf8))
    }
}
