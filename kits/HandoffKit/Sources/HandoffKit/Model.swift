import Foundation

/// A desktop AI app Monocle can hand work to.
public enum HandoffApp: String, Sendable, CaseIterable, Hashable {
    case claude
    case gemini

    /// Bundle identifier of the installed desktop app.
    public var bundleIdentifier: String {
        switch self {
        case .claude: return "com.anthropic.claudefordesktop"
        case .gemini: return "com.google.GeminiMacOS"
        }
    }

    /// Name shown to the user.
    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        }
    }
}

/// What the user wants to hand over. Paths are plain strings and must already
/// be absolute: tilde expansion is the host's job, and the kit never touches
/// the disk to check them.
public enum HandoffIntent: Sendable, Equatable {
    /// A new chat. `nil` means a blank chat; non-nil text must contain at
    /// least one visible character (not whitespace, not an invisible format
    /// character such as a zero-width space or BOM, not a control character)
    /// and is otherwise passed on verbatim, invisible characters included.
    case newChat(text: String?)
    /// Hand over files and/or folders (order preserved, files first).
    case sendItems(files: [String], folders: [String])
    /// A new coding session rooted at a folder.
    case newCodeSession(folder: String)
    /// Just bring the app up.
    case openApp
    /// A new temporary (not saved) chat.
    case newTemporaryChat

    /// The intent without its payload.
    public var kind: HandoffIntentKind {
        switch self {
        case .newChat(let text): return text == nil ? .newBlankChat : .newChatWithText
        case .sendItems: return .sendItems
        case .newCodeSession: return .newCodeSession
        case .openApp: return .openApp
        case .newTemporaryChat: return .newTemporaryChat
        }
    }
}

/// Payload-free intent kinds, used by actions and the capability table.
public enum HandoffIntentKind: String, Sendable, CaseIterable, Hashable {
    case newChatWithText
    case newBlankChat
    case sendItems
    case newCodeSession
    case openApp
    case newTemporaryChat
}

/// What the host must do to carry out a hand-off. The kit performs none of it.
public enum HandoffPlan: Sendable, Equatable {
    /// Open this URL. One step, nothing else needed.
    case openURL(URL)
    /// Launch (or activate) the app with this bundle identifier using the
    /// host's own workspace call. Used where no URL route is established.
    case launchApp(bundleIdentifier: String)
    /// Two steps: put `clipboardText` on the pasteboard (replacing what is
    /// there), open `url`, and tell the user to paste. The text is NOT
    /// carried by the URL.
    case openURLThenPaste(url: URL, clipboardText: String)

    /// The URL to open, if the plan has one.
    public var url: URL? {
        switch self {
        case .openURL(let url): return url
        case .openURLThenPaste(let url, _): return url
        case .launchApp: return nil
        }
    }

    /// Text the host must place on the clipboard, if any.
    public var clipboardText: String? {
        if case .openURLThenPaste(_, let text) = self { return text }
        return nil
    }
}

/// Reports that prompt text was shortened to fit a limit.
/// Lengths are UTF-16 code units (what a JavaScript `string.length` counts).
public struct HandoffTruncation: Sendable, Equatable {
    /// Length of the text the caller supplied.
    public let originalLength: Int
    /// Length of the text actually placed in the URL.
    public let keptLength: Int
    /// Which limit forced the cut.
    public let reason: Reason

    public init(originalLength: Int, keptLength: Int, reason: Reason) {
        self.originalLength = originalLength
        self.keptLength = keptLength
        self.reason = reason
    }

    public enum Reason: Sendable, Equatable {
        /// `HandoffLimits.maxTextLength` was reached.
        case textLength
        /// `HandoffLimits.maxURLLength` was reached.
        case urlLength
    }

    /// Code units dropped from the end.
    public var droppedLength: Int { originalLength - keptLength }
}

/// Limits applied to prompt text carried in a URL (Claude only; text bound
/// for the clipboard is never shortened).
public struct HandoffLimits: Sendable, Equatable {
    /// Maximum prompt length in UTF-16 code units, or nil for no limit.
    public var maxTextLength: Int?
    /// Maximum length of the whole URL string in bytes, or nil for no limit.
    public var maxURLLength: Int?

    public init(maxTextLength: Int? = 14_000, maxURLLength: Int? = nil) {
        self.maxTextLength = maxTextLength
        self.maxURLLength = maxURLLength
    }

    /// 14,000 code units of text (Claude's reported service cap), no URL cap.
    public static let `default` = HandoffLimits()
    /// No limits at all.
    public static let unlimited = HandoffLimits(maxTextLength: nil, maxURLLength: nil)
}

/// The outcome of building a hand-off.
public struct HandoffResult: Sendable, Equatable {
    public let app: HandoffApp
    /// The route used; look it up in `HandoffCapabilities` for its status.
    public let route: HandoffRoute
    /// What the host must do.
    public let plan: HandoffPlan
    /// Non-nil when prompt text was shortened.
    public let truncation: HandoffTruncation?

    /// Exact URL string, if the plan has a URL.
    public var urlString: String? { plan.url?.absoluteString }
}

/// Why a path was refused.
public enum HandoffPathProblem: Sendable, Equatable {
    case empty
    /// Does not start with "/".
    case relative
    /// Starts with "~": expand it in the host first.
    case tildeNotExpanded
    /// Contains a NUL character.
    case containsNUL
}

/// Why a hand-off could not be built.
public enum HandoffError: Error, Sendable, Equatable {
    /// The app has no such feature or no known route for it.
    case unsupported(app: HandoffApp, intent: HandoffIntentKind)
    /// A route exists but is unconfirmed, and unconfirmed routes were not
    /// allowed (or its parameters are unknown, so it can never be built).
    case unconfirmedRoute(HandoffRoute)
    /// Text was empty or held nothing visible (only whitespace, invisible
    /// format characters or control characters), or truncation would have
    /// left only such text. Use `.newChat(text: nil)` for a blank chat.
    case emptyText
    /// The limits are too small to fit even the first character.
    case textDoesNotFit
    /// `sendItems` was given no files and no folders.
    case noItems
    /// A path was refused; the offending path is included as given.
    case invalidPath(String, HandoffPathProblem)
    /// The assembled string was not accepted as a URL (should not happen).
    case invalidURL(String)
}
