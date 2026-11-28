import Foundation

/// Turns a `HandoffIntent` into a `HandoffPlan`. Pure: it opens nothing,
/// touches no pasteboard and does no I/O.
///
/// Cost of `build`: linear in the payload. For text it is one pass to measure
/// and one to encode, plus one string and one `URL` allocation; about
/// 14,000 characters at most under the default limits. It is meant to run
/// when the user commits an action, not per keystroke.
public struct HandoffBuilder: Sendable {
    /// Limits for prompt text carried in a URL.
    public var limits: HandoffLimits
    /// When true, routes marked unconfirmed but buildable are produced
    /// instead of throwing `HandoffError.unconfirmedRoute`.
    public var allowsUnconfirmedRoutes: Bool

    public init(limits: HandoffLimits = .default, allowsUnconfirmedRoutes: Bool = false) {
        self.limits = limits
        self.allowsUnconfirmedRoutes = allowsUnconfirmedRoutes
    }

    /// Builds the plan for handing `intent` to `app`.
    public func build(_ intent: HandoffIntent, for app: HandoffApp) throws(HandoffError) -> HandoffResult {
        guard let route = HandoffCapabilities.route(for: intent.kind, app: app) else {
            throw .unsupported(app: app, intent: intent.kind)
        }
        let capability = HandoffCapabilities.capability(for: route)
        if !capability.isBuildable || (!capability.isConfirmed && !allowsUnconfirmedRoutes) {
            throw .unconfirmedRoute(route)
        }

        switch route {
        case .claudeNewChatWithText:
            let text = try Self.nonEmptyText(intent)
            let prefix = "claude://claude.ai/new?q="
            let (kept, truncation) = try Self.fit(text, limits: limits, fixedLength: prefix.utf8.count)
            // A long blank lead-in can leave nothing but whitespace after the cut.
            if truncation != nil && !Self.hasVisibleContent(kept) { throw .emptyText }
            let url = try Self.url(prefix + PercentEncoding.encode(kept))
            return HandoffResult(app: app, route: route, plan: .openURL(url), truncation: truncation)

        case .claudeNewBlankChat:
            return HandoffResult(app: app, route: route, plan: .openURL(try Self.url("claude://claude.ai/new")), truncation: nil)

        case .claudeSendItems:
            guard case .sendItems(let files, let folders) = intent else {
                throw .unsupported(app: app, intent: intent.kind)
            }
            if files.isEmpty && folders.isEmpty { throw .noItems }
            var string = "claude://cowork/new"
            var separator = "?"
            for path in files {
                try Self.validate(path)
                string += separator + "file=" + PercentEncoding.encode(path)
                separator = "&"
            }
            for path in folders {
                try Self.validate(path)
                string += separator + "folder=" + PercentEncoding.encode(path)
                separator = "&"
            }
            return HandoffResult(app: app, route: route, plan: .openURL(try Self.url(string)), truncation: nil)

        case .claudeCodeSession:
            guard case .newCodeSession(let folder) = intent else {
                throw .unsupported(app: app, intent: intent.kind)
            }
            try Self.validate(folder)
            let url = try Self.url("claude://code/new?folder=" + PercentEncoding.encode(folder))
            return HandoffResult(app: app, route: route, plan: .openURL(url), truncation: nil)

        case .claudeLaunch, .geminiLaunch:
            return HandoffResult(app: app, route: route, plan: .launchApp(bundleIdentifier: app.bundleIdentifier), truncation: nil)

        case .geminiNewChat:
            return HandoffResult(app: app, route: route, plan: .openURL(try Self.url("googlegemini://newchat")), truncation: nil)

        case .geminiNewTemporaryChat:
            return HandoffResult(app: app, route: route, plan: .openURL(try Self.url("googlegemini://newtempchat")), truncation: nil)

        case .geminiTextViaClipboard:
            let text = try Self.nonEmptyText(intent)
            let url = try Self.url("googlegemini://newchat")
            return HandoffResult(app: app, route: route, plan: .openURLThenPaste(url: url, clipboardText: text), truncation: nil)

        case .geminiPromptByURL, .geminiAttachFile, .geminiConversation, .geminiTarget:
            throw .unconfirmedRoute(route)
        }
    }

    // MARK: - Pieces (internal, tested directly)

    static func nonEmptyText(_ intent: HandoffIntent) throws(HandoffError) -> String {
        guard case .newChat(let text?) = intent, hasVisibleContent(text) else { throw .emptyText }
        return text
    }

    /// True when `text` holds at least one scalar a reader could see: not
    /// whitespace, not a default-ignorable code point (zero-width space, BOM,
    /// word joiner, variation selectors, ...) and not a control character
    /// (NUL included). Stops at the first such scalar, so it is O(1) for
    /// ordinary text; no allocation.
    static func hasVisibleContent(_ text: some StringProtocol) -> Bool {
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            if properties.isWhitespace || properties.isDefaultIgnorableCodePoint { continue }
            if properties.generalCategory == .control { continue }
            return true
        }
        return false
    }

    /// Checks a path without touching the disk.
    static func validate(_ path: String) throws(HandoffError) {
        if path.isEmpty { throw .invalidPath(path, .empty) }
        if path.utf8.contains(0) { throw .invalidPath(path, .containsNUL) }
        let first = path.utf8.first
        if first == UInt8(ascii: "~") { throw .invalidPath(path, .tildeNotExpanded) }
        if first != UInt8(ascii: "/") { throw .invalidPath(path, .relative) }
    }

    /// Shortens `text` to the limits, cutting only between grapheme clusters.
    /// `fixedLength` is the length of the URL around the encoded text.
    static func fit(_ text: String, limits: HandoffLimits, fixedLength: Int) throws(HandoffError) -> (Substring, HandoffTruncation?) {
        let whole = text[...]
        let maxText = limits.maxTextLength
        let maxURL = limits.maxURLLength
        if maxText == nil && maxURL == nil { return (whole, nil) }

        // Fast path: everything fits. utf8.count is O(1) for native strings
        // and bounds both the UTF-16 length and a third of the encoded length.
        let textBudget = maxText ?? Int.max
        var urlBudget = Int.max
        if let maxURL {
            // Checked before subtracting: a limit near Int.min must not trap.
            guard maxURL >= fixedLength else { throw .textDoesNotFit }
            urlBudget = maxURL - fixedLength
        }
        let utf8Count = text.utf8.count
        if utf8Count <= textBudget, utf8Count <= urlBudget / 3 {
            return (whole, nil)
        }
        var units = 0
        var encoded = 0
        var end = text.startIndex
        var reason: HandoffTruncation.Reason?
        var index = text.startIndex
        while index != text.endIndex {
            let next = text.index(after: index)
            let cluster = text[index..<next]
            let clusterUnits = cluster.utf16.count
            let clusterEncoded = PercentEncoding.encodedLength(cluster)
            if units + clusterUnits > textBudget { reason = .textLength; break }
            if encoded + clusterEncoded > urlBudget { reason = .urlLength; break }
            units += clusterUnits
            encoded += clusterEncoded
            end = next
            index = next
        }
        guard let reason else { return (whole, nil) }
        if units == 0 { throw .textDoesNotFit }
        let truncation = HandoffTruncation(originalLength: text.utf16.count, keptLength: units, reason: reason)
        return (text[text.startIndex..<end], truncation)
    }

    static func url(_ string: String) throws(HandoffError) -> URL {
        guard let url = URL(string: string) else { throw .invalidURL(string) }
        return url
    }
}
