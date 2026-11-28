/// Every route the kit knows about, buildable or not.
public enum HandoffRoute: String, Sendable, CaseIterable, Hashable {
    case claudeNewChatWithText
    case claudeNewBlankChat
    case claudeSendItems
    case claudeCodeSession
    case claudeLaunch
    case geminiNewChat
    case geminiNewTemporaryChat
    case geminiTextViaClipboard
    case geminiLaunch
    case geminiPromptByURL
    case geminiAttachFile
    case geminiConversation
    case geminiTarget
}

/// How much is known about a route. Nothing here has been live-tested.
public enum HandoffRouteStatus: String, Sendable, Hashable {
    /// Found by static inspection of the installed app. Not exercised live.
    case confirmedByStaticInspection
    /// No app-specific URL: the host launches the app by bundle identifier,
    /// which is ordinary system behaviour.
    case systemLaunch
    /// Not established. Hide it from the user.
    case unconfirmed
}

/// One row of the capability table.
public struct HandoffCapability: Sendable, Equatable {
    public let route: HandoffRoute
    public let app: HandoffApp
    /// The intent this route serves, or nil for navigation-only routes that
    /// no intent maps to.
    public let intent: HandoffIntentKind?
    public let status: HandoffRouteStatus
    /// Whether `HandoffBuilder` can produce a plan for it at all.
    public let isBuildable: Bool
    /// URL shape, for documentation and debugging. Not a template to fill in.
    public let pattern: String
    /// What is and is not known.
    public let note: String

    /// True when the route is established, either by static inspection of
    /// the app or because it is ordinary system behaviour. It says nothing
    /// about whether the kit can build it: use `isOfferable` to decide what
    /// to show.
    public var isConfirmed: Bool { status != .unconfirmed }

    /// True when the host may show this route to the user: it is confirmed
    /// and `HandoffBuilder` can produce a plan for it. Filter the table on
    /// this, not on `isConfirmed`.
    public var isOfferable: Bool { isConfirmed && isBuildable }
}

/// The capability table: which routes are confirmed, and which the host
/// should hide.
public enum HandoffCapabilities {
    /// Every route, in a stable order.
    public static let all: [HandoffCapability] = [
        HandoffCapability(
            route: .claudeNewChatWithText, app: .claude, intent: .newChatWithText,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "claude://claude.ai/new?q=<percent-encoded text>",
            note: "Opens a new chat with the prompt prefilled, not submitted. Claude's service caps prompts around 14,000 characters."),
        HandoffCapability(
            route: .claudeNewBlankChat, app: .claude, intent: .newBlankChat,
            status: .unconfirmed, isBuildable: true,
            pattern: "claude://claude.ai/new",
            note: "The same route without q. Plausible but not established; built only when unconfirmed routes are allowed."),
        HandoffCapability(
            route: .claudeSendItems, app: .claude, intent: .sendItems,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "claude://cowork/new?file=<path>&folder=<path>",
            note: "file and folder are repeatable. Whether the app wants \"/\" literal or as %2F is not known; the kit sends %2F."),
        HandoffCapability(
            route: .claudeCodeSession, app: .claude, intent: .newCodeSession,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "claude://code/new?folder=<path>",
            note: "Opens a new Code session on a folder."),
        HandoffCapability(
            route: .claudeLaunch, app: .claude, intent: .openApp,
            status: .systemLaunch, isBuildable: true,
            pattern: "launch com.anthropic.claudefordesktop",
            note: "No bare claude:// URL is established, so the host launches by bundle identifier."),
        HandoffCapability(
            route: .geminiNewChat, app: .gemini, intent: .newBlankChat,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "googlegemini://newchat",
            note: "Opens a new chat. The app also registers the comgooglegemini scheme; the kit emits only googlegemini."),
        HandoffCapability(
            route: .geminiNewTemporaryChat, app: .gemini, intent: .newTemporaryChat,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "googlegemini://newtempchat",
            note: "Opens a new temporary chat."),
        HandoffCapability(
            route: .geminiTextViaClipboard, app: .gemini, intent: .newChatWithText,
            status: .confirmedByStaticInspection, isBuildable: true,
            pattern: "googlegemini://newchat + text on the clipboard",
            note: "Two steps: the URL is confirmed, the text travels by clipboard and the user pastes it. Replaces the clipboard."),
        HandoffCapability(
            route: .geminiLaunch, app: .gemini, intent: .openApp,
            status: .systemLaunch, isBuildable: true,
            pattern: "launch com.google.GeminiMacOS",
            note: "The host launches by bundle identifier."),
        HandoffCapability(
            route: .geminiPromptByURL, app: .gemini, intent: .newChatWithText,
            status: .unconfirmed, isBuildable: false,
            pattern: "unknown",
            note: "The app contains a prompt-route parser but no working form was found. Never built."),
        HandoffCapability(
            route: .geminiAttachFile, app: .gemini, intent: .sendItems,
            status: .unconfirmed, isBuildable: false,
            pattern: "googlegemini://attachfile (parameters unknown)",
            note: "The route exists but its parameters are unknown. Never built."),
        HandoffCapability(
            route: .geminiConversation, app: .gemini, intent: nil,
            status: .confirmedByStaticInspection, isBuildable: false,
            pattern: "googlegemini://conversation/<id>",
            note: "Navigation to an existing conversation. No intent maps to it."),
        HandoffCapability(
            route: .geminiTarget, app: .gemini, intent: nil,
            status: .confirmedByStaticInspection, isBuildable: false,
            pattern: "googlegemini://?target=<name>",
            note: "Navigation by target name; the valid names are unknown. No intent maps to it."),
    ]

    /// The row for a route. Linear scan of 13 rows, no allocation.
    public static func capability(for route: HandoffRoute) -> HandoffCapability {
        for row in all where row.route == route { return row }
        preconditionFailure("capability table is missing \(route)")
    }

    /// The route the builder would use for an intent, or nil when the app has
    /// no such feature. Prefers a buildable route over an unbuildable one.
    public static func route(for intent: HandoffIntentKind, app: HandoffApp) -> HandoffRoute? {
        var fallback: HandoffRoute?
        for row in all where row.app == app && row.intent == intent {
            if row.isBuildable { return row.route }
            if fallback == nil { fallback = row.route }
        }
        return fallback
    }
}
