import Foundation

// Ask mode (SPEC 15, SPEC 21, design/ask-mockups): the launcher turns into a prompt field for
// Claude or Gemini. This file is the pure part: which assistant, the prompt, the attachments,
// the recent prompts on show, the hint line and what Return hands over. Nothing here opens,
// reads or draws anything. The launcher's glue is MonocleUI/AskMode.swift; the hand-off itself
// is MonocleAI/AskHandoffService.swift, published as `AskHandoff`.

/// The two assistants ask mode can hand a prompt to.
public enum AskAssistant: String, CaseIterable, Codable, Sendable {
    case claude, gemini

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        }
    }

    /// The desktop app's bundle identifier (HandoffKit's `HandoffApp.bundleIdentifier`).
    public var bundleIdentifier: String {
        switch self {
        case .claude: return "com.anthropic.claudefordesktop"
        case .gemini: return "com.google.GeminiMacOS"
        }
    }

    /// The accent of the caret, the selection, the field's border and its glow (DESIGN, ask
    /// mockups): Claude's clay and Gemini's blue-violet. The UI takes it toward black or white
    /// until it stands 3:1 against the field, as a search scope's accent does.
    public var accentHex: String {
        switch self {
        case .claude: return "#D97757"
        case .gemini: return "#6F6AF8"
        }
    }

    /// The one ⌥Return switches to.
    public var other: AskAssistant { self == .claude ? .gemini : .claude }

    /// The provider that issues the ask rows and declares the keywords (MonocleAI's `AIProvider`).
    public static let providerID: ProviderID = "ai"

    /// The assistant a declared keyword of `providerID` names: "claude" and "gemini" their own,
    /// "ask" none (the default assistant). nil for any other keyword.
    public static func forKeyword(_ declaredPrefix: String) -> AskAssistant?? {
        switch declaredPrefix.lowercased() {
        case "claude": return .some(.claude)
        case "gemini": return .some(.gemini)
        case "ask": return .some(nil)
        default: return nil
        }
    }

    /// The assistant of an "Ask Claude" / "Ask Gemini" row: an item of kind `ai.prompt` from
    /// `providerID` whose key is HandoffKit's action id ("handoff.claude.ask").
    public static func of(askRow item: Item) -> AskAssistant? {
        guard item.kind == .askPrompt, item.id.provider == providerID else { return nil }
        return allCases.first { item.id.key == "handoff.\($0.rawValue).ask" }
    }
}

extension ItemKind {
    /// MonocleAI's "Ask Claude" / "Ask Gemini" rows (its `ItemKind.aiPrompt`).
    public static let askPrompt: ItemKind = "ai.prompt"
}

/// A file or folder riding along with the prompt, shown as a chip under the field.
public struct AskAttachment: Equatable, Hashable, Sendable {
    public let url: URL
    public let isFolder: Bool

    public init(url: URL, isFolder: Bool) {
        self.url = url
        self.isFolder = isFolder
    }

    /// A file or folder row (or an Instant Send subject that is one). Nothing is read from disk:
    /// the item's kind says whether it is a folder.
    public init?(item: Item) {
        guard item.kind == .file || item.kind == .folder, let url = item.payload.fileURL, url.isFileURL else { return nil }
        self.init(url: url, isFolder: item.kind == .folder)
    }

    /// The chip's text.
    public var name: String { url.lastPathComponent }
}

/// What Return hands over: built from the session, carried out by `AskHandoff.submit`.
public struct AskRequest: Equatable, Sendable {
    public var assistant: AskAssistant
    /// The prompt as typed, without leading and trailing white space. May be empty when there are attachments.
    public var prompt: String
    public var attachments: [AskAttachment]

    public init(assistant: AskAssistant, prompt: String, attachments: [AskAttachment] = []) {
        self.assistant = assistant
        self.prompt = prompt
        self.attachments = attachments
    }

    /// Absolute paths of the attached files, in chip order.
    public var filePaths: [String] { attachments.filter { !$0.isFolder }.map(\.url.path) }
    /// Absolute paths of the attached folders, in chip order.
    public var folderPaths: [String] { attachments.filter(\.isFolder).map(\.url.path) }
}

/// The hand-off behind ask mode, published by MonocleAI (`registrar.provide(AskHandoff.self, …)`)
/// and given to the launcher by the app. Everything it answers is a stored value: no disk and no
/// Launch Services inside a keystroke.
@MainActor
public protocol AskHandoff: AnyObject {
    /// The assistant "ask " and ⌘Return choose (Settings > Assistants).
    var defaultAssistant: AskAssistant { get }
    /// Whether the assistant's app is installed.
    func isAvailable(_ assistant: AskAssistant) -> Bool
    /// The installed app's bundle (a read-only Launch Services lookup made at start and on Rescan,
    /// never on the keystroke path), for its icon; nil when it is not installed.
    func applicationURL(for assistant: AskAssistant) -> URL?
    /// Hands the request to the assistant's app through `host` (nothing else is touched) and says
    /// what the launcher does next: `.dismiss` once it is handed over, `.failed(message)` when it
    /// cannot be.
    func submit(_ request: AskRequest, host: any ActionHost) -> ActionOutcome
    /// The prompts handed over before, newest first. Kept on this Mac only.
    var recents: AskRecentsStore { get }
    /// Set by the launcher: a Tab action ("Ask Claude about this") calls it to enter ask mode with
    /// an attachment. Returns false when no launcher is listening.
    var onAskAbout: (@MainActor (AskAssistant, AskAttachment) -> Bool)? { get set }
}

/// The prompts handed over, newest first, in one JSON file under the storage root
/// (`Modules/AI/recent-prompts.json`). Bounded, de-duplicated, clearable; read from disk once,
/// when first asked. Never logged and never sent anywhere: it exists to be offered back in ask
/// mode while the field is empty.
@MainActor
public final class AskRecentsStore {
    /// At most this many prompts are kept.
    public static let maxCount = 50
    /// A longer prompt is kept only up to this many characters (the file stays small).
    public static let maxLength = 4_000

    public let file: URL
    private var loaded: [String]?

    public init(file: URL) { self.file = file }

    /// The store's file under a storage root.
    public static func file(in storage: StorageRoot) -> URL {
        storage.moduleDirectory("AI").appendingPathComponent("recent-prompts.json")
    }

    private struct Stored: Codable {
        var version = 1
        var prompts: [String]
    }

    /// Newest first.
    public var prompts: [String] {
        if let loaded { return loaded }
        var read: [String] = []
        if let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            read = Array(stored.prompts.filter { !$0.isEmpty }.prefix(Self.maxCount))
        }
        loaded = read
        return read
    }

    /// Puts a prompt that was handed over at the top. The same text again moves up instead of
    /// being listed twice. Blank text is not kept.
    public func record(_ prompt: String) {
        let text = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxLength))
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        var list = prompts
        list.removeAll { $0 == text }
        list.insert(text, at: 0)
        if list.count > Self.maxCount { list.removeLast(list.count - Self.maxCount) }
        loaded = list
        save(list)
    }

    /// Forgets every prompt and deletes the file.
    public func clear() {
        loaded = []
        try? FileManager.default.removeItem(at: file)
    }

    private func save(_ list: [String]) {
        guard let data = try? JSONEncoder().encode(Stored(prompts: list)) else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            // The prompts are the user's own words: readable by this account only. Set after every
            // write, since the atomic write replaces the file.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            Log.line("ask: recent prompts could not be saved")
        }
    }
}

/// Ask mode's state as a value: the launcher's glue feeds it keys and text, and draws what it says.
public struct AskSession: Equatable, Sendable {
    /// How ask mode was entered, which decides what Escape and Backspace put back in the search field.
    public enum Entry: Equatable, Sendable {
        /// Typing a keyword and a space ("claude "); the word as typed.
        case keyword(String)
        /// Tab on an Ask row, ⌘Return, or an attachment.
        case other
    }

    /// What Backspace in the empty prompt did.
    public enum Backspace: Equatable, Sendable {
        /// The last chip went.
        case removedChip
        /// Nothing left to delete: back to search.
        case leave
    }

    public private(set) var assistant: AskAssistant
    /// The prompt as typed (the field's text).
    public var prompt: String {
        didSet {
            guard prompt != oldValue else { return }
            notice = nil
            refreshRecents()
        }
    }
    public private(set) var attachments: [AskAttachment]
    public let entry: Entry
    /// The assistants whose apps are installed.
    public var available: Set<AskAssistant> { didSet { notice = nil } }
    /// A line that replaces the hint until the next edit ("Gemini is not installed").
    public private(set) var notice: String?

    /// Every recent prompt, newest first, and those on show: all of them while the prompt is
    /// empty, those containing the typed text otherwise (README: "Typing filters the recent prompts").
    public private(set) var allRecents: [String]
    public private(set) var shownRecents: [String] = []
    /// The highlighted recent row, or nil. Return and Tab act on it when there is one (the text
    /// goes into the field); otherwise Return hands the prompt over. Row 0 is highlighted on its
    /// own only while the prompt is empty and there is no chip; otherwise ↓ highlights a row.
    public private(set) var selectedRecent: Int?
    /// At most this many recent rows.
    public var maxRecentRows: Int { didSet { refreshRecents() } }

    public init(assistant: AskAssistant, prompt: String = "", attachments: [AskAttachment] = [], entry: Entry = .other,
                available: Set<AskAssistant> = Set(AskAssistant.allCases), recents: [String] = [], maxRecentRows: Int = 6) {
        self.assistant = assistant
        self.prompt = prompt
        self.attachments = []
        self.entry = entry
        self.available = available
        self.allRecents = recents
        self.maxRecentRows = max(0, maxRecentRows)
        for a in attachments { attach(a) }
        refreshRecents()
    }

    // MARK: Editing

    /// ⌥Return: the other assistant; the prompt, the chips and the caret stay.
    public mutating func switchAssistant() {
        assistant = assistant.other
        notice = nil
    }

    /// Adds a chip, unless the same file is already attached.
    public mutating func attach(_ attachment: AskAttachment) {
        guard !attachments.contains(where: { $0.url.standardizedFileURL == attachment.url.standardizedFileURL }) else { return }
        attachments.append(attachment)
        notice = nil
        refreshRecents()
    }

    /// The chip's × was clicked.
    public mutating func removeAttachment(at index: Int) {
        guard attachments.indices.contains(index) else { return }
        attachments.remove(at: index)
        notice = nil
        refreshRecents()
    }

    /// Backspace with nothing before the caret in an empty prompt: the last chip goes, or, with
    /// none left, ask mode ends.
    public mutating func deleteBackwardInEmptyPrompt() -> Backspace {
        guard !attachments.isEmpty else { return .leave }
        attachments.removeLast()
        notice = nil
        refreshRecents()
        return .removedChip
    }

    public mutating func setNotice(_ line: String?) { notice = line }

    public mutating func setRecents(_ prompts: [String]) {
        allRecents = prompts
        refreshRecents()
    }

    // MARK: Recent prompts

    /// The recent prompts on show (README: "while the field is empty, recent prompts appear as
    /// ordinary rows"; "typing filters the recent prompts"): every one while the prompt is blank,
    /// otherwise those containing the typed text, ignoring case and accents, except the one that
    /// is exactly the prompt. The highlight starts on row 0 only while Return would pick it.
    private mutating func refreshRecents() {
        let query = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown: [String]
        if AskSession.isBlank(query) {
            shown = Array(allRecents.prefix(maxRecentRows))
        } else {
            shown = Array(allRecents.lazy.filter {
                $0 != query && $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.prefix(maxRecentRows))
        }
        shownRecents = shown
        selectedRecent = !shown.isEmpty && highlightsFirstRecent ? 0 : nil
    }

    /// An empty prompt without chips: Return has nothing else to do, so it picks the first recent row.
    private var highlightsFirstRecent: Bool { AskSession.isBlank(prompt) && attachments.isEmpty }

    /// ↑ / ↓ among the recent rows. The highlight never wraps. With text typed or a chip attached,
    /// ↓ from nothing highlights the first row and ↑ from the first row clears it again (Return
    /// then hands the prompt over). Returns whether it moved.
    @discardableResult
    public mutating func moveRecentSelection(by delta: Int) -> Bool {
        guard !shownRecents.isEmpty else { return false }
        guard let current = selectedRecent else {
            guard delta > 0 else { return false }
            selectedRecent = min(delta - 1, shownRecents.count - 1)
            return true
        }
        if current + delta < 0, !highlightsFirstRecent {
            selectedRecent = nil
            return true
        }
        let next = min(max(0, current + delta), shownRecents.count - 1)
        guard next != current else { return false }
        selectedRecent = next
        return true
    }

    public mutating func selectRecent(_ index: Int) {
        guard shownRecents.indices.contains(index) else { return }
        selectedRecent = index
    }

    /// Return or Tab on a recent row: its text goes into the field, to edit (nothing is sent).
    @discardableResult
    public mutating func acceptSelectedRecent() -> Bool {
        guard let i = selectedRecent, shownRecents.indices.contains(i) else { return false }
        prompt = shownRecents[i]
        return true
    }

    // MARK: Return

    /// What Return hands over, or nil when there is nothing to send (no visible text, no chip).
    public var request: AskRequest? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !AskSession.isBlank(text) || !attachments.isEmpty else { return nil }
        return AskRequest(assistant: assistant, prompt: text, attachments: attachments)
    }

    /// What the search field holds after Escape (or Backspace in the empty field, `byBackspace`):
    /// the prompt as one line, after the keyword as typed when ask mode was entered by typing it.
    /// Backspace puts back the keyword alone, without its space.
    public func searchText(byBackspace: Bool = false) -> String {
        let line = AskSession.oneLine(prompt)
        switch entry {
        case .keyword(let word):
            if byBackspace { return word }
            return line.isEmpty ? word : word + " " + line
        case .other:
            return byBackspace ? "" : line
        }
    }

    // MARK: Words

    /// The field's placeholder: "Ask Claude".
    public var placeholder: String { "Ask \(assistant.displayName)" }

    /// The line under the field (and the chips): what Return will do, then the switch key. The
    /// wording of the approved mockups (design/ask-mockups), plus honest lines for the states
    /// they do not show.
    public var hint: String {
        if let notice { return notice }
        let other = assistant.other
        let switchClause = available.contains(other) ? "⌥Return switches to \(other.displayName)" : nil
        let action: String
        if !available.contains(assistant) {
            action = "\(assistant.displayName) is not installed"
        } else if AskSession.isBlank(prompt) && attachments.isEmpty {
            action = shownRecents.isEmpty ? "Type a prompt" : "Type a prompt, or pick a recent one"
        } else if selectedRecent != nil {
            action = "Return puts the recent prompt in the field to edit"
        } else if assistant == .gemini && !attachments.isEmpty {
            action = "Gemini can’t take files from Monocle yet"
        } else if assistant == .claude && !attachments.isEmpty {
            // No confirmed Claude route carries text and files together: Cowork gets the files and
            // the prompt goes on the clipboard (AskHandoffService). The line says so, as Gemini's does.
            let files = attachments.count == 1 ? "this file" : "these files"
            action = AskSession.isBlank(prompt) ? "Return opens Claude with \(files) attached"
                : "Return opens Claude with \(files) and copies the prompt"
        } else {
            action = AskSession.returnClause(assistant)
        }
        return [action, switchClause].compactMap { $0 }.joined(separator: " · ")
    }

    /// Return's clause in the mockups' words.
    public static func returnClause(_ assistant: AskAssistant) -> String {
        switch assistant {
        case .claude: return "Return opens Claude with this filled in"
        case .gemini: return "Return opens a new Gemini chat with this on the clipboard"
        }
    }

    /// The text without leading and trailing white space and line breaks.
    public static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// No letter, digit, symbol or punctuation: only white space (or nothing).
    public static func isBlank(_ text: String) -> Bool { !text.contains { !$0.isWhitespace } }

    /// Line breaks as spaces: the search field is one line.
    public static func oneLine(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 })
    }
}

/// Typing a keyword and a space enters ask mode ("claude why", "ask why", "gemini why"). The
/// keywords are MonocleAI's, as the user spells them (renamed or switched off on the Keywords
/// page): this resolves the text through a `QueryRouter` over that provider's keywords alone.
public struct AskKeywordMatcher: Sendable {
    private var router = QueryRouter()
    private var hasKeywords = false

    public init(keywords: [ProviderKeyword], overrides: [KeywordOverride]) {
        let own = keywords.filter { AskAssistant.forKeyword($0.prefix) != nil && $0.requiresSpace }
        hasKeywords = !own.isEmpty
        router.register(provider: AskAssistant.providerID, keywords: own, overrides: overrides)
    }

    /// The match for `raw`: the assistant the keyword names (nil: the default one), the keyword as
    /// typed and the text after its space (leading spaces dropped). nil when the text does not
    /// start with one of the keywords and a space. Cheap: nothing is done for text without a space.
    public func match(_ raw: String) -> (assistant: AskAssistant?, typedWord: String, rest: String)? {
        guard hasKeywords, let space = raw.firstIndex(of: " ") else { return nil }
        guard let route = router.resolve(raw).routes.first, let keyword = route.query.keyword,
              let assistant = AskAssistant.forKeyword(keyword.prefix) else { return nil }
        let rest = raw[raw.index(after: space)...].drop { $0 == " " }
        return (assistant, String(raw[..<space]), String(rest))
    }
}
