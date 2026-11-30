import Foundation

/// A global hotkey as Carbon wants it: a virtual key code and a modifier mask.
/// Pure values; registering it is MonocleUI's job.
///
/// The two fields cannot be set from outside: `validated` and decoding are the
/// only ways to get a chord, so a chord that exists is always a valid one.
public struct HotkeyChord: Codable, Equatable, Sendable, CustomStringConvertible {
    public private(set) var keyCode: UInt32
    public private(set) var modifiers: UInt32

    // Carbon modifier masks (cmdKey, shiftKey, optionKey, controlKey).
    public static let command: UInt32 = 256
    public static let shift: UInt32 = 512
    public static let option: UInt32 = 2048
    public static let control: UInt32 = 4096
    public static let spaceKeyCode: UInt32 = 49

    public static let optionSpace = HotkeyChord(uncheckedKeyCode: spaceKeyCode, modifiers: option)
    /// Tried when the saved chord cannot be registered.
    public static let optionCommandSpace = HotkeyChord(uncheckedKeyCode: spaceKeyCode, modifiers: option | command)
    /// Control-Option-Command-V (the V key's virtual key code is 9): the Clipboard History
    /// shortcut's default. LaunchBar documents no default for its "Show Clipboard History"
    /// shortcut (only ⌘\ for "Select from History", which pastes on release), so Monocle uses a
    /// chord apps rarely take: three modifiers and V for paste.
    public static let controlOptionCommandV = HotkeyChord(uncheckedKeyCode: 9, modifiers: control | option | command)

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

/// A shortcut that may be switched off: a chord, or the string "none" in the file.
enum OptionalChord: Codable, Equatable, Sendable {
    case off
    case chord(HotkeyChord)

    static let noneValue = "none"

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            guard s.lowercased() == OptionalChord.noneValue else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath,
                                                        debugDescription: "\"\(s)\" is not a shortcut or \"none\""))
            }
            self = .off
            return
        }
        self = .chord(try c.decode(HotkeyChord.self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .off: try c.encode(OptionalChord.noneValue)
        case .chord(let chord): try c.encode(chord)
        }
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
    /// Folders left out of the index with everything inside them (SPEC 22), written as the
    /// indexed folders are ("~/Documents/Old Projects"). Exclusion beats inclusion: an indexed
    /// folder that is listed here, or lies inside one listed here, is not read at all. A folder
    /// outside every indexed folder is kept (it may become relevant when a folder is added).
    /// Written to the file only once there is one.
    public var excludedFolders: [String] = []
    /// Keys of the "exclusions" object this build does not know. Written back as they were.
    public private(set) var unknownKeys: [String: JSONValue] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey, CaseIterable { case hiddenFiles, packageContents, folderNames, patterns, excludedFolders }
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let d = ExclusionRules()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenFiles = (try? c.decodeIfPresent(Bool.self, forKey: .hiddenFiles)) ?? d.hiddenFiles
        packageContents = (try? c.decodeIfPresent(Bool.self, forKey: .packageContents)) ?? d.packageContents
        folderNames = (try? c.decodeIfPresent([String].self, forKey: .folderNames)) ?? d.folderNames
        patterns = (try? c.decodeIfPresent([String].self, forKey: .patterns)) ?? d.patterns
        // One entry at a time: a number or a blank in a hand-edited list drops that entry only.
        if let list = try? c.decodeIfPresent([JSONValue].self, forKey: .excludedFolders) {
            var seen = Set<String>()
            for entry in list {
                guard let raw = entry.stringValue else { continue }
                let path = ExclusionRules.normalizedFolder(raw)
                if !path.isEmpty, seen.insert(path).inserted { excludedFolders.append(path) }
            }
        }
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        if let all = try? decoder.container(keyedBy: AnyKey.self) {
            for key in all.allKeys where !known.contains(key.stringValue) {
                if let v = try? all.decode(JSONValue.self, forKey: key) { unknownKeys[key.stringValue] = v }
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for (k, v) in unknownKeys { try c.encode(v, forKey: AnyKey(stringValue: k)) }
        try c.encode(hiddenFiles, forKey: AnyKey(stringValue: CodingKeys.hiddenFiles.rawValue))
        try c.encode(packageContents, forKey: AnyKey(stringValue: CodingKeys.packageContents.rawValue))
        try c.encode(folderNames, forKey: AnyKey(stringValue: CodingKeys.folderNames.rawValue))
        try c.encode(patterns, forKey: AnyKey(stringValue: CodingKeys.patterns.rawValue))
        if !excludedFolders.isEmpty {
            try c.encode(excludedFolders, forKey: AnyKey(stringValue: CodingKeys.excludedFolders.rawValue))
        }
    }

    /// A folder as it is stored: trimmed, without a trailing "/" (except the root of the disk).
    public static func normalizedFolder(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// `excludedFolders` with "~" expanded against `home`.
    public func expandedExcludedFolders(home: String = NSHomeDirectory()) -> [String] {
        excludedFolders.map { $0 == "~" ? home : $0.hasPrefix("~/") ? home + $0.dropFirst(1) : $0 }
    }
}

/// The user's change to one keyword a provider declares (SPEC 16, the Keywords table): a
/// prefix of their own in its place, or the keyword switched off. Stored in
/// `Settings.keywordOverrides`; applied by the router whenever the keywords are read again.
/// Change them through `KeywordCatalog`, which checks a new prefix first.
///
/// In settings.json: `{"provider": "calc", "keyword": "=", "prefix": "calc"}` to rename,
/// `{"provider": "calc", "keyword": "=", "disabled": true}` to switch off.
public struct KeywordOverride: Codable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// Typed in place of the declared prefix.
        case rename(String)
        /// The keyword is not recognised at all.
        case disable
    }
    public var provider: ProviderID
    /// The prefix as the provider declares it (its default), which identifies the keyword.
    public var keyword: String
    public var change: Change

    public init(provider: ProviderID, keyword: String, change: Change) {
        self.provider = provider
        self.keyword = keyword
        self.change = change
    }

    /// The change recorded for one declared keyword, or nil when it is as declared. Keywords
    /// are compared case-insensitively; the last matching entry wins.
    public static func change(for provider: ProviderID, prefix: String, in overrides: [KeywordOverride]) -> Change? {
        guard !overrides.isEmpty else { return nil }
        return overrides.last { $0.provider == provider && $0.keyword.caseInsensitiveCompare(prefix) == .orderedSame }?.change
    }

    private enum CodingKeys: String, CodingKey { case provider, keyword, prefix, disabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(ProviderID.self, forKey: .provider)
        keyword = try c.decode(String.self, forKey: .keyword)
        if (try? c.decodeIfPresent(Bool.self, forKey: .disabled)) == true {
            change = .disable
        } else if let p = try c.decodeIfPresent(String.self, forKey: .prefix) {
            // An empty rename (a hand edit, an older build) would switch the keyword off without
            // saying so while the Keywords table listed it as on; the entry is refused instead,
            // and `Settings` lists it in `problems`. The catalog never writes one.
            guard !p.allSatisfy(\.isWhitespace) else {
                throw DecodingError.dataCorruptedError(forKey: .prefix, in: c,
                                                       debugDescription: "an empty \"prefix\"; use \"disabled\": true to switch a keyword off")
            }
            change = .rename(p)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .prefix, in: c,
                                                   debugDescription: "a keyword override needs \"prefix\" or \"disabled\": true")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(keyword, forKey: .keyword)
        switch change {
        case .rename(let p): try c.encode(p, forKey: .prefix)
        case .disable: try c.encode(true, forKey: .disabled)
        }
    }
}

/// What the System themes' panel is made of (SPEC 18, "Material: both"): Liquid Glass or classic
/// vibrancy. Stored as "glass" or "vibrancy" under `panelMaterial`; MonocleUI turns it into views
/// (`PanelMaterial`). ("clearglass", briefly offered in build 2, reads as glass: the clear style
/// drew a grey card under dark text on a white desktop.)
public enum PanelMaterialSetting: String, Codable, CaseIterable, Sendable {
    case glass
    case vibrancy

    /// Vibrancy: the frosted, high-contrast look the owner preferred to Liquid Glass on screen
    /// (2026-11-29, SPEC 18 as amended). Glass stays a choice in Settings > General.
    public static let standard = PanelMaterialSetting.vibrancy
}

/// How long the launcher keeps what was typed after it hides (Settings > General > Keep what
/// you typed; SPEC 24, "retain-last-input"). Stored as its raw value under `keepInput`.
public enum KeepInputSetting: String, Codable, CaseIterable, Sendable {
    case never
    case thirtySeconds
    case twoMinutes
    case always

    public static let standard = KeepInputSetting.thirtySeconds

    /// Seconds after the hide during which a show brings the text back; nil for ever (Always),
    /// 0 for Never (nothing is kept to time out, so callers check `.never` first).
    public var window: TimeInterval? {
        switch self {
        case .never: return 0
        case .thirtySeconds: return 30
        case .twoMinutes: return 120
        case .always: return nil
        }
    }
}

/// What Instant Send remembers between holds (`Settings.instantSend`).
public struct InstantSendRecord: Codable, Equatable, Sendable {
    /// When macOS last refused Monocle Finder's selection (Automation denied, -1743); nil once
    /// a read succeeded again. A hold that then times out still says why (SPEC 24).
    public var lastFinderDenial: Date?
    public init(lastFinderDenial: Date? = nil) { self.lastFinderDenial = lastFinderDenial }
    var isEmpty: Bool { lastFinderDenial == nil }
}

/// User settings, stored as JSON at `<storage>/settings.json`. Decoding is
/// tolerant: a missing or malformed key takes its default and is reported in
/// `problems`, so an old or hand-edited file never stops the app.
///
/// Modules keep their own settings in `modules`, one JSON value per module
/// name (the "modules" object of the file). Top-level keys this build does not
/// know are kept and written back unchanged.
public struct Settings: Codable, Equatable, Sendable {
    public static let visibleRowRange = 3...20
    public static let defaultIndexedFolders = ["~/Desktop", "~/Documents", "~/Downloads"]

    public var hotkey = HotkeyChord.optionSpace
    public static let defaultClipboardHotkey = HotkeyChord.controlOptionCommandV
    /// The second global shortcut, which opens the launcher in the clipboard history (Settings >
    /// Features > Clipboard History > Keyboard shortcut; registered only while the history is
    /// on). nil: none, the user cleared it. Written to the file only once set, so a file that
    /// never mentions it reads as `defaultClipboardHotkey`; "none" in the file is cleared.
    public var clipboardHotkey: HotkeyChord? {
        get {
            switch storedClipboardHotkey {
            case nil: return Settings.defaultClipboardHotkey
            case .off?: return nil
            case .chord(let c)?: return c
            }
        }
        set { storedClipboardHotkey = newValue.map(OptionalChord.chord) ?? OptionalChord.off }
    }
    /// "System" follows the Mac's appearance and accent colour (SPEC 18); `ThemeStore` resolves it.
    public var themeName = "System"
    /// Folders the file index crawls; "~" is the home folder.
    public var indexedFolders = Settings.defaultIndexedFolders
    public var exclusions = ExclusionRules()
    /// Rows the panel shows at once; the list scrolls through up to 50 results.
    public var visibleRowCount = 9 { didSet { visibleRowCount = Settings.clampRows(visibleRowCount) } }
    /// Module settings by module name ("Clipboard", "WebSearch", ...). Use
    /// `moduleSettings(_:as:)` and `setModuleSettings(_:_:)` for typed access.
    /// Changes go through `SettingsStore.update` like any other setting and
    /// reach observers the same way.
    public var modules: [String: JSONValue] = [:]
    /// The user's renamed and switched-off keywords, in the order they were made. Change them
    /// through `KeywordCatalog`; the query pipeline reads them again whenever they change.
    public var keywordOverrides: [KeywordOverride] = []

    // The three wave-4 options (SPEC 18-20). Each is written to the file only once it has been
    // set, so a file that never mentions one reads as its default and is not rewritten with it.

    /// Glass or vibrancy for the System themes' panel (Settings > General > Panel material).
    public var panelMaterial: PanelMaterialSetting {
        get { storedPanelMaterial ?? .standard }
        set { storedPanelMaterial = newValue }
    }
    /// Draw "⌘1" … "⌘9" (and "Tab ⇥", "↩") at the right of the rows (SPEC 19: off; the chords work either way).
    public var showRowShortcuts: Bool {
        get { storedShowRowShortcuts ?? false }
        set { storedShowRowShortcuts = newValue }
    }
    /// Instant Send may read the selected text of other apps through Accessibility (SPEC 20: off).
    public var instantSendText: Bool {
        get { storedInstantSendText ?? false }
        set { storedInstantSendText = newValue }
    }
    /// Settings > General > Keep what you typed (SPEC 24: for 30 seconds).
    public var keepInput: KeepInputSetting {
        get { storedKeepInput ?? .standard }
        set { storedKeepInput = newValue }
    }
    /// Settings > General > Show recent items when nothing is typed (SPEC 24: on).
    public var showRecentItems: Bool {
        get { storedShowRecentItems ?? true }
        set { storedShowRecentItems = newValue }
    }
    /// Instant Send's memory between holds. Written only while it holds something.
    public var instantSend = InstantSendRecord()
    private var storedPanelMaterial: PanelMaterialSetting?
    private var storedShowRowShortcuts: Bool?
    private var storedInstantSendText: Bool?
    private var storedKeepInput: KeepInputSetting?
    private var storedShowRecentItems: Bool?
    private var storedClipboardHotkey: OptionalChord?
    /// Which What's New section was last shown or passed over (SPEC 24, E): `WhatsNew.fingerprint`
    /// of the bundled file's newest section. A bundle whose section differs shows its line once;
    /// rebuilds that leave WHATSNEW.md alone do not. nil until first set; written only once set.
    public var lastSeenWhatsNew: String?

    /// Why saved values were ignored, if any were. Not stored.
    public var problems: [String] = []
    /// Top-level keys of the file that this build does not know. Written back as they were.
    public private(set) var unknownKeys: [String: JSONValue] = [:]

    public init() {}

    static func clampRows(_ n: Int) -> Int { min(max(n, visibleRowRange.lowerBound), visibleRowRange.upperBound) }

    /// A module's settings decoded as its own type, or nil when it has none (or they do not fit).
    public func moduleSettings<T: Decodable>(_ module: String, as type: T.Type) -> T? {
        modules[module]?.decoded(as: type)
    }

    /// Stores a module's settings. Call inside `SettingsStore.update { ... }`.
    public mutating func setModuleSettings<T: Encodable>(_ module: String, _ value: T) {
        if let v = JSONValue(encoding: value) { modules[module] = v }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case hotkey, themeName, indexedFolders, exclusions, visibleRowCount, modules, keywordOverrides
        case panelMaterial, showRowShortcuts, instantSendText
        case keepInput, showRecentItems, instantSend
        case lastSeenWhatsNew
        case clipboardHotkey
    }
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        // Unknown keys first, so a known key always wins a clash.
        for (k, v) in unknownKeys { try c.encode(v, forKey: AnyKey(stringValue: k)) }
        try c.encode(hotkey, forKey: AnyKey(stringValue: CodingKeys.hotkey.rawValue))
        try c.encode(themeName, forKey: AnyKey(stringValue: CodingKeys.themeName.rawValue))
        try c.encode(indexedFolders, forKey: AnyKey(stringValue: CodingKeys.indexedFolders.rawValue))
        try c.encode(exclusions, forKey: AnyKey(stringValue: CodingKeys.exclusions.rawValue))
        try c.encode(visibleRowCount, forKey: AnyKey(stringValue: CodingKeys.visibleRowCount.rawValue))
        if !modules.isEmpty { try c.encode(modules, forKey: AnyKey(stringValue: CodingKeys.modules.rawValue)) }
        if !keywordOverrides.isEmpty {
            try c.encode(keywordOverrides, forKey: AnyKey(stringValue: CodingKeys.keywordOverrides.rawValue))
        }
        if let v = storedPanelMaterial { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.panelMaterial.rawValue)) }
        if let v = storedShowRowShortcuts { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.showRowShortcuts.rawValue)) }
        if let v = storedInstantSendText { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.instantSendText.rawValue)) }
        if let v = storedKeepInput { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.keepInput.rawValue)) }
        if let v = storedShowRecentItems { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.showRecentItems.rawValue)) }
        if !instantSend.isEmpty { try c.encode(instantSend, forKey: AnyKey(stringValue: CodingKeys.instantSend.rawValue)) }
        if let v = lastSeenWhatsNew { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.lastSeenWhatsNew.rawValue)) }
        if let v = storedClipboardHotkey { try c.encode(v, forKey: AnyKey(stringValue: CodingKeys.clipboardHotkey.rawValue)) }
    }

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
        if let v = read(.modules, [String: JSONValue].self, into: &problems) { modules = v }
        if let list = read(.keywordOverrides, [JSONValue].self, into: &problems) {
            // One bad entry is dropped on its own; the others still apply.
            for (i, entry) in list.enumerated() {
                if let o = entry.decoded(as: KeywordOverride.self) {
                    keywordOverrides.append(o)
                } else {
                    problems.append("keywordOverrides[\(i)]: not a keyword override (provider, keyword, and prefix or disabled); ignored")
                }
            }
        }
        if let raw = read(.panelMaterial, String.self, into: &problems) {
            storedPanelMaterial = raw.lowercased() == "clearglass" ? .glass : PanelMaterialSetting(rawValue: raw.lowercased())
            if storedPanelMaterial == nil { problems.append("panelMaterial: \"\(raw)\" is not \"glass\" or \"vibrancy\"; using vibrancy") }
        }
        storedShowRowShortcuts = read(.showRowShortcuts, Bool.self, into: &problems)
        storedInstantSendText = read(.instantSendText, Bool.self, into: &problems)
        if let raw = read(.keepInput, String.self, into: &problems) {
            storedKeepInput = KeepInputSetting(rawValue: raw)
            if storedKeepInput == nil { problems.append("keepInput: \"\(raw)\" is not never, thirtySeconds, twoMinutes or always; using thirtySeconds") }
        }
        storedShowRecentItems = read(.showRecentItems, Bool.self, into: &problems)
        if let v = read(.instantSend, InstantSendRecord.self, into: &problems) { instantSend = v }
        lastSeenWhatsNew = read(.lastSeenWhatsNew, String.self, into: &problems)
        storedClipboardHotkey = read(.clipboardHotkey, OptionalChord.self, into: &problems)
        self.problems = problems
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let all = try decoder.container(keyedBy: AnyKey.self)
        for key in all.allKeys where !known.contains(key.stringValue) {
            if let v = try? all.decode(JSONValue.self, forKey: key) { unknownKeys[key.stringValue] = v }
        }
    }

    /// Equality of what the settings SAY (problems are not part of it).
    public static func == (a: Settings, b: Settings) -> Bool {
        a.hotkey == b.hotkey && a.themeName == b.themeName && a.indexedFolders == b.indexedFolders
            && a.exclusions == b.exclusions && a.visibleRowCount == b.visibleRowCount && a.modules == b.modules
            && a.keywordOverrides == b.keywordOverrides && a.unknownKeys == b.unknownKeys
            && a.storedPanelMaterial == b.storedPanelMaterial && a.storedShowRowShortcuts == b.storedShowRowShortcuts
            && a.storedInstantSendText == b.storedInstantSendText && a.storedKeepInput == b.storedKeepInput
            && a.storedShowRecentItems == b.storedShowRecentItems && a.instantSend == b.instantSend
            && a.lastSeenWhatsNew == b.lastSeenWhatsNew && a.storedClipboardHotkey == b.storedClipboardHotkey
    }

    /// `indexedFolders` with "~" expanded against `home`.
    public func expandedIndexedFolders(home: String = NSHomeDirectory()) -> [String] {
        indexedFolders.map { $0 == "~" ? home : $0.hasPrefix("~/") ? home + $0.dropFirst(1) : $0 }
    }
}

/// Loads, saves and announces settings. One per app, on the main actor.
///
/// The file can be edited by hand while the app runs: before every change the
/// store looks at the file again, and if it differs from what the store last
/// read or wrote, the file's values are taken first (observers are told), so a
/// hand edit is never overwritten by the next save. A file that is not valid
/// JSON is never overwritten either: the change stays in memory, `update`
/// returns false and `settings.problems` says why.
@MainActor
public final class SettingsStore {
    @MainActor
    public final class Observation {
        fileprivate let id: Int
        fileprivate weak var store: SettingsStore?
        fileprivate init(id: Int, store: SettingsStore) { self.id = id; self.store = store }
        public func cancel() { store?.observers.removeAll { $0.id == id } }
    }

    static let unparseableProblem = "settings.json is not valid JSON; using what is in memory and not saving until it is fixed"

    public let storage: StorageRoot
    public private(set) var settings: Settings
    /// Set when the last save failed.
    public private(set) var lastSaveError: String?
    fileprivate var observers: [(id: Int, handler: @MainActor (_ old: Settings, _ new: Settings) -> Void)] = []
    private var nextObserver = 0
    /// The bytes of settings.json as this store last read or wrote them (nil: no file).
    private var syncedData: Data?
    /// The file on disk is not valid JSON: it is left alone until it is.
    public private(set) var fileIsUnparseable = false

    /// Reads `<storage>/settings.json`; a missing or unreadable file gives defaults.
    public init(storage: StorageRoot) {
        self.storage = storage
        self.settings = Settings()
        let data = try? Data(contentsOf: storage.settingsFile)
        syncedData = data
        if let data {
            if let parsed = SettingsStore.parse(data) {
                settings = parsed
            } else {
                fileIsUnparseable = true
                settings.problems = [SettingsStore.unparseableProblem]
            }
        }
    }

    /// nil when the data is not a JSON object at all. Bad VALUES never fail: they take defaults and are listed in `problems`.
    static func parse(_ data: Data) -> Settings? { try? JSONDecoder().decode(Settings.self, from: data) }

    /// Reads the file again if it is not what this store last read or wrote
    /// (a hand edit, another tool). Returns true when the settings changed.
    /// A file that does not parse changes nothing but is remembered as such.
    @discardableResult
    public func reloadIfChangedOnDisk() -> Bool {
        let data = try? Data(contentsOf: storage.settingsFile)
        guard data != syncedData else { return false }
        syncedData = data
        guard let data else {
            // The file was deleted: keep what is in memory; the next save writes it again.
            fileIsUnparseable = false
            return false
        }
        guard let parsed = SettingsStore.parse(data) else {
            fileIsUnparseable = true
            if !settings.problems.contains(SettingsStore.unparseableProblem) { settings.problems.append(SettingsStore.unparseableProblem) }
            Log.line("settings: \(SettingsStore.unparseableProblem)")
            return false
        }
        fileIsUnparseable = false
        let old = settings
        settings = parsed
        if old != settings { notify(old); return true }
        return false
    }

    /// Reads the file again whatever the store thinks it holds.
    public func reload() {
        syncedData = Data([0])  // never equal to a real settings file
        reloadIfChangedOnDisk()
    }

    /// Changes settings, saves them and tells observers. Values edited in the
    /// file since the last read are taken first. Returns false if the save
    /// failed or was withheld (the in-memory settings still change).
    @discardableResult
    public func update(_ change: (inout Settings) -> Void) -> Bool {
        reloadIfChangedOnDisk()
        let old = settings
        var new = settings
        change(&new)
        new.problems = fileIsUnparseable ? [SettingsStore.unparseableProblem] : []
        settings = new
        let saved = save()
        if old != new { notify(old) }
        return saved
    }

    @discardableResult
    public func save() -> Bool {
        guard !fileIsUnparseable else {
            lastSaveError = SettingsStore.unparseableProblem
            return false
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try storage.write(data, to: storage.settingsFile)
            syncedData = data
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
