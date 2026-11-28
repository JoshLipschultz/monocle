import Foundation

/// A global hotkey as Carbon wants it: a virtual key code and a modifier mask.
/// Pure values; registering it is MonocleUI's job.
public struct HotkeyChord: Codable, Equatable, Sendable, CustomStringConvertible {
    public var keyCode: UInt32
    public var modifiers: UInt32

    // Carbon modifier masks (cmdKey, shiftKey, optionKey, controlKey).
    public static let command: UInt32 = 256
    public static let shift: UInt32 = 512
    public static let option: UInt32 = 2048
    public static let control: UInt32 = 4096
    public static let spaceKeyCode: UInt32 = 49

    public static let optionSpace = HotkeyChord(uncheckedKeyCode: spaceKeyCode, modifiers: option)
    /// Tried when the saved chord cannot be registered.
    public static let optionCommandSpace = HotkeyChord(uncheckedKeyCode: spaceKeyCode, modifiers: option | command)

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case keyCodeOutOfRange(Int)
        case unknownModifierBits(Int)
        case noPrimaryModifier(Int)

        public var description: String {
            switch self {
            case .keyCodeOutOfRange(let c): return "key code \(c) is not a virtual key code (0-127)"
            case .unknownModifierBits(let m):
                return "modifiers \(m) has bits other than Command 256, Shift 512, Option 2048, Control 4096"
            case .noPrimaryModifier(let m):
                return "modifiers \(m) has no Command, Option or Control; a bare or Shift-only key would be taken from every app"
            }
        }
    }

    private init(uncheckedKeyCode: UInt32, modifiers: UInt32) {
        self.keyCode = uncheckedKeyCode
        self.modifiers = modifiers
    }

    /// The only way to make a chord from outside values. Never traps: negative
    /// or oversized numbers are refused, as is a chord without Command, Option or Control.
    public static func validated(keyCode: Int, modifiers: Int) -> Result<HotkeyChord, ValidationError> {
        guard (0...127).contains(keyCode) else { return .failure(.keyCodeOutOfRange(keyCode)) }
        let known = Int(command | shift | option | control)
        guard modifiers >= 0, modifiers & ~known == 0 else { return .failure(.unknownModifierBits(modifiers)) }
        guard modifiers & Int(command | option | control) != 0 else { return .failure(.noPrimaryModifier(modifiers)) }
        return .success(HotkeyChord(uncheckedKeyCode: UInt32(keyCode), modifiers: UInt32(modifiers)))
    }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let code = try c.decode(Int.self, forKey: .keyCode)
        let mods = try c.decode(Int.self, forKey: .modifiers)
        switch HotkeyChord.validated(keyCode: code, modifiers: mods) {
        case .success(let chord): self = chord
        case .failure(let e):
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: e.description))
        }
    }

    public var description: String {
        var parts: [String] = []
        if modifiers & HotkeyChord.control != 0 { parts.append("Control") }
        if modifiers & HotkeyChord.option != 0 { parts.append("Option") }
        if modifiers & HotkeyChord.shift != 0 { parts.append("Shift") }
        if modifiers & HotkeyChord.command != 0 { parts.append("Command") }
        parts.append(keyCode == HotkeyChord.spaceKeyCode ? "Space" : "key \(keyCode)")
        return parts.joined(separator: "-")
    }
}

/// What the file crawl leaves out (SPEC 4).
public struct ExclusionRules: Codable, Equatable, Sendable {
    public var hiddenFiles = true
    /// Do not descend into bundles (.app, .photoslibrary, ...).
    public var packageContents = true
    /// Folder names that are never descended into.
    public var folderNames = ["node_modules", ".git", ".build", "build", "DerivedData", "Pods", "target", "__pycache__", ".venv"]
    /// Extra glob patterns on the path, user-editable.
    public var patterns: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case hiddenFiles, packageContents, folderNames, patterns }
    public init(from decoder: Decoder) throws {
        let d = ExclusionRules()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenFiles = (try? c.decodeIfPresent(Bool.self, forKey: .hiddenFiles)) ?? d.hiddenFiles
        packageContents = (try? c.decodeIfPresent(Bool.self, forKey: .packageContents)) ?? d.packageContents
        folderNames = (try? c.decodeIfPresent([String].self, forKey: .folderNames)) ?? d.folderNames
        patterns = (try? c.decodeIfPresent([String].self, forKey: .patterns)) ?? d.patterns
    }
}

/// User settings, stored as JSON at `<storage>/settings.json`. Decoding is
/// tolerant: a missing or malformed key takes its default and is reported in
/// `problems`, so an old or hand-edited file never stops the app.
public struct Settings: Codable, Equatable, Sendable {
    public static let visibleRowRange = 3...20
    public static let defaultIndexedFolders = ["~/Desktop", "~/Documents", "~/Downloads"]

    public var hotkey = HotkeyChord.optionSpace
    public var themeName = "Claude Dark"
    /// Folders the file index crawls; "~" is the home folder.
    public var indexedFolders = Settings.defaultIndexedFolders
    public var exclusions = ExclusionRules()
    /// Rows the panel shows at once; the list scrolls through up to 50 results.
    public var visibleRowCount = 9 { didSet { visibleRowCount = Settings.clampRows(visibleRowCount) } }

    /// Why saved values were ignored, if any were. Not stored.
    public var problems: [String] = []

    public init() {}

    static func clampRows(_ n: Int) -> Int { min(max(n, visibleRowRange.lowerBound), visibleRowRange.upperBound) }

    private enum CodingKeys: String, CodingKey { case hotkey, themeName, indexedFolders, exclusions, visibleRowCount }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ type: T.Type, into problems: inout [String]) -> T? {
            guard c.contains(key) else { return nil }
            do { return try c.decode(type, forKey: key) } catch {
                var why = "\(error)"
                if case DecodingError.dataCorrupted(let ctx) = error { why = ctx.debugDescription }
                if case DecodingError.typeMismatch(_, let ctx) = error { why = ctx.debugDescription }
                problems.append("\(key.rawValue): \(why); using the default")
                return nil
            }
        }
        var problems: [String] = []
        if let v = read(.hotkey, HotkeyChord.self, into: &problems) { hotkey = v }
        if let v = read(.themeName, String.self, into: &problems) { themeName = v }
        if let v = read(.indexedFolders, [String].self, into: &problems) { indexedFolders = v }
        if let v = read(.exclusions, ExclusionRules.self, into: &problems) { exclusions = v }
        if let v = read(.visibleRowCount, Int.self, into: &problems) {
            let clamped = Settings.clampRows(v)
            if clamped != v { problems.append("visibleRowCount: \(v) is outside \(Settings.visibleRowRange); using \(clamped)") }
            visibleRowCount = clamped
        }
        self.problems = problems
    }

    public static func == (a: Settings, b: Settings) -> Bool {
        a.hotkey == b.hotkey && a.themeName == b.themeName && a.indexedFolders == b.indexedFolders
            && a.exclusions == b.exclusions && a.visibleRowCount == b.visibleRowCount
    }

    /// `indexedFolders` with "~" expanded against `home`.
    public func expandedIndexedFolders(home: String = NSHomeDirectory()) -> [String] {
        indexedFolders.map { $0 == "~" ? home : $0.hasPrefix("~/") ? home + $0.dropFirst(1) : $0 }
    }
}

/// Loads, saves and announces settings. One per app, on the main actor.
@MainActor
public final class SettingsStore {
    @MainActor
    public final class Observation {
        fileprivate let id: Int
        fileprivate weak var store: SettingsStore?
        fileprivate init(id: Int, store: SettingsStore) { self.id = id; self.store = store }
        public func cancel() { store?.observers.removeAll { $0.id == id } }
    }

    public let storage: StorageRoot
    public private(set) var settings: Settings
    /// Set when the last save failed.
    public private(set) var lastSaveError: String?
    fileprivate var observers: [(id: Int, handler: @MainActor (_ old: Settings, _ new: Settings) -> Void)] = []
    private var nextObserver = 0

    /// Reads `<storage>/settings.json`; a missing or unreadable file gives defaults.
    public init(storage: StorageRoot) {
        self.storage = storage
        self.settings = SettingsStore.read(storage.settingsFile)
    }

    static func read(_ file: URL) -> Settings {
        guard let data = try? Data(contentsOf: file) else { return Settings() }
        do { return try JSONDecoder().decode(Settings.self, from: data) } catch {
            var s = Settings()
            s.problems = ["settings.json is not valid JSON for settings; using defaults"]
            return s
        }
    }

    public func reload() {
        let old = settings
        settings = SettingsStore.read(storage.settingsFile)
        if old != settings { notify(old) }
    }

    /// Changes settings, saves them and tells observers. Returns false if the save failed
    /// (the in-memory settings still change).
    @discardableResult
    public func update(_ change: (inout Settings) -> Void) -> Bool {
        let old = settings
        var new = settings
        change(&new)
        new.problems = []
        settings = new
        let saved = save()
        if old != new { notify(old) }
        return saved
    }

    @discardableResult
    public func save() -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try storage.write(try encoder.encode(settings), to: storage.settingsFile)
            lastSaveError = nil
            return true
        } catch {
            lastSaveError = error.localizedDescription
            Log.line("settings: could not save: \(error.localizedDescription)")
            return false
        }
    }

    /// `handler(old, new)` runs on the main actor after every change. Keep the token; `cancel()` stops it.
    @discardableResult
    public func observe(_ handler: @escaping @MainActor (_ old: Settings, _ new: Settings) -> Void) -> Observation {
        nextObserver += 1
        observers.append((nextObserver, handler))
        return Observation(id: nextObserver, store: self)
    }

    private func notify(_ old: Settings) {
        for o in observers { o.handler(old, settings) }
    }
}
