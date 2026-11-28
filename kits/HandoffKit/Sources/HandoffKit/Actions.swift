/// What the user has selected or typed when the action list is shown.
public enum HandoffSubject: Sendable, Hashable, CaseIterable {
    /// Typed text (a question for the assistant).
    case text
    /// One or more files, or a mix of files and folders.
    case files
    /// Exactly one folder.
    case folder
    /// Nothing: app-level commands.
    case none
}

/// A row for the launcher's action list.
public struct HandoffAction: Sendable, Equatable, Identifiable {
    /// Stable identifier, e.g. "handoff.claude.ask". Safe to persist.
    public let id: String
    public let app: HandoffApp
    /// Build the matching `HandoffIntent` from this kind and the subject.
    public let intent: HandoffIntentKind
    public let route: HandoffRoute
    public let title: String
    /// Says honestly what will happen, including any step left to the user.
    public let subtitle: String
}

/// User-facing actions for each kind of subject.
public enum HandoffCatalog {
    /// Actions for `subject`, limited to installed apps and, unless
    /// `includeUnconfirmed` is set, to confirmed routes.
    ///
    /// Cost: filters a static list of at most five rows; one small array
    /// allocation, no string work. Fine per keystroke, though the result only
    /// changes when the subject kind or availability does.
    public static func actions(
        for subject: HandoffSubject,
        availability: HandoffAvailability,
        includeUnconfirmed: Bool = false
    ) -> [HandoffAction] {
        let rows: [HandoffAction]
        switch subject {
        case .text: rows = textActions
        case .files: rows = fileActions
        case .folder: rows = folderActions
        case .none: rows = appActions
        }
        return rows.filter { action in
            availability.isAvailable(action.app)
                && (includeUnconfirmed || HandoffCapabilities.capability(for: action.route).isOfferable)
        }
    }

    static let askClaude = HandoffAction(
        id: "handoff.claude.ask", app: .claude, intent: .newChatWithText, route: .claudeNewChatWithText,
        title: "Ask Claude…",
        subtitle: "Opens a new chat with your text filled in. Press Return in Claude to send it.")
    static let askGemini = HandoffAction(
        id: "handoff.gemini.ask", app: .gemini, intent: .newChatWithText, route: .geminiTextViaClipboard,
        title: "Ask Gemini…",
        subtitle: "Copies your text, replacing the clipboard, and opens a new chat. Press ⌘V, then Return.")
    static let sendToClaude = HandoffAction(
        id: "handoff.claude.send", app: .claude, intent: .sendItems, route: .claudeSendItems,
        title: "Send to Claude",
        subtitle: "Hands the selection to a new Cowork task in Claude.")
    static let openInClaudeCode = HandoffAction(
        id: "handoff.claude.code", app: .claude, intent: .newCodeSession, route: .claudeCodeSession,
        title: "Open in Claude Code",
        subtitle: "Starts a new Code session on this folder in Claude.")
    static let newClaudeChat = HandoffAction(
        id: "handoff.claude.newchat", app: .claude, intent: .newBlankChat, route: .claudeNewBlankChat,
        title: "New Claude chat",
        subtitle: "Opens a new, empty chat in Claude.")
    static let openClaude = HandoffAction(
        id: "handoff.claude.open", app: .claude, intent: .openApp, route: .claudeLaunch,
        title: "Open Claude",
        subtitle: "Brings Claude to the front.")
    static let newGeminiChat = HandoffAction(
        id: "handoff.gemini.newchat", app: .gemini, intent: .newBlankChat, route: .geminiNewChat,
        title: "New Gemini chat",
        subtitle: "Opens a new, empty chat in Gemini.")
    static let newGeminiTemporaryChat = HandoffAction(
        id: "handoff.gemini.tempchat", app: .gemini, intent: .newTemporaryChat, route: .geminiNewTemporaryChat,
        title: "New temporary Gemini chat",
        subtitle: "Opens a temporary chat in Gemini.")
    static let openGemini = HandoffAction(
        id: "handoff.gemini.open", app: .gemini, intent: .openApp, route: .geminiLaunch,
        title: "Open Gemini",
        subtitle: "Brings Gemini to the front.")

    static let textActions = [askClaude, askGemini]
    static let fileActions = [sendToClaude]
    static let folderActions = [sendToClaude, openInClaudeCode]
    static let appActions = [newClaudeChat, openClaude, newGeminiChat, newGeminiTemporaryChat, openGemini]

    /// Every action the catalogue can return, for registration and tests.
    public static let allActions: [HandoffAction] =
        [askClaude, askGemini, sendToClaude, openInClaudeCode, newClaudeChat, openClaude,
         newGeminiChat, newGeminiTemporaryChat, openGemini]
}
