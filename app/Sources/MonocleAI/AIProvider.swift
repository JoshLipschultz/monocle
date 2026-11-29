import Foundation
import HandoffKit
import MonocleCore

extension ItemKind {
    /// "Ask Claude: <text>" / "Ask Gemini: <text>". The typed text is the item's `.text` payload.
    static let aiPrompt: ItemKind = "ai.prompt"
    /// "New Gemini Chat" and the like: a plain command row.
    static let aiCommand: ItemKind = "ai.command"
}

/// Rows of the hand-off module.
///
/// - **Ask rows** for typed text: with a keyword ("ask why is the sky blue", "claude ...",
///   "gemini ..."), or without one when the text reads like a question (three or more words, or
///   ending in "?"). Both sit in the fallback tier, below every real result; keyword rows come
///   before other fallbacks, plain ones after web searches.
/// - **Command rows** matched by name: "New Gemini Chat", "New Temporary Gemini Chat", and
///   "New Claude Chat" when unconfirmed routes are switched on.
///
/// Only installed assistants and routes HandoffKit calls offerable are shown. `query` reads stored
/// values only: no disk, no Launch Services.
@MainActor
final class AIProvider: Provider {
    static let providerID: ProviderID = "ai"
    let id = AIProvider.providerID

    static let askKeyword = ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false,
                                            title: "Ask Claude or Gemini")
    static let claudeKeyword = ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false,
                                               title: "Ask Claude")
    static let geminiKeyword = ProviderKeyword(prefix: "gemini", requiresSpace: true, exclusive: false,
                                               title: "Ask Gemini")
    /// Not exclusive: "claude code" must still find an app or a folder of that name.
    let keywords = [AIProvider.askKeyword, AIProvider.claudeKeyword, AIProvider.geminiKeyword]

    /// The longest prompt shown in a row title; the whole text is handed over.
    static let titlePromptLimit = 120

    private let environment: HandoffEnvironment
    private weak var host: (any ProviderHost)?
    private var engine = MatchEngine(config: .apps)
    private var commands: [Item] = []
    private var commandActions: [String: HandoffAction] = [:]
    private var hits: [Hit] = []
    /// The ask rows of the latest query that had any, by id, for `item(for:)` (at most two).
    private var lastAskItems: [ItemID: Item] = [:]

    /// The prompt templates' rows while Instant Send holds something (PromptTemplates.swift).
    var templates: PromptTemplateRows?

    /// Whether the calculator reads a text as maths (`MathsDetecting`, looked up when a text is
    /// typed): such text gets an answer, or will, and no Ask rows under it.
    private let readsAsMaths: @MainActor (String) -> Bool

    init(environment: HandoffEnvironment, readsAsMaths: @escaping @MainActor (String) -> Bool = { _ in false }) {
        self.environment = environment
        self.readsAsMaths = readsAsMaths
        rebuildCommands()
    }

    var status: ProviderStatus { ProviderStatus(itemCount: commands.count) }

    func start(host: any ProviderHost) {
        // The host is set afterwards: nothing is showing yet, so there is no change to announce.
        environment.refreshAvailability()
        rebuildCommands()
        self.host = host
    }

    func reindex() {
        environment.refreshAvailability(always: true)
    }

    /// Availability or the options changed: rebuild the command rows and say so.
    func environmentDidChange() {
        rebuildCommands()
        templates?.rebuild()
        host?.indexDidChange(id)
    }

    // MARK: Commands

    private func rebuildCommands() {
        let actions = HandoffCatalog.actions(for: .none, availability: environment.availability,
                                             includeUnconfirmed: environment.options.showUnconfirmedRoutes)
            // "Open Claude" / "Open Gemini" are the applications themselves: the apps provider has them.
            .filter { $0.intent != .openApp }
        commands = actions.map { action in
            Item(id: ItemID(provider: id, key: action.id), kind: .aiCommand, title: AIText.title(for: action),
                 subtitle: AIText.subtitle(for: action),
                 icon: environment.icon(for: action.app, fallback: Self.symbol(for: action.intent)))
        }
        commandActions = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0) })
        engine.build(names: commands.map(\.title), priorities: [])
    }

    /// The kit action behind a command row, if it is still on offer.
    func commandAction(for item: Item) -> HandoffAction? {
        item.id.provider == id ? commandActions[item.id.key] : nil
    }

    static func symbol(for intent: HandoffIntentKind) -> String {
        switch intent {
        case .newChatWithText: return "text.bubble"
        case .newBlankChat: return "plus.bubble"
        case .newTemporaryChat: return "clock.badge.questionmark"
        case .sendItems: return "paperplane"
        case .newCodeSession: return "terminal"
        case .openApp: return "arrow.up.forward.app"
        }
    }

    // MARK: Query

    func query(_ query: Query, into results: inout [Candidate]) {
        // Command rows match the field as typed, keyword or not ("gemini t" finds the temporary chat).
        let typed = query.keyword == nil ? query.text : QueryRouter.trimmedText(query.raw)
        if !typed.isEmpty, !commands.isEmpty {
            _ = engine.query(typed, into: &hits)
            for h in hits where commands.indices.contains(h.id) {
                results.append(Candidate(item: commands[h.id], score: h.score))
            }
        }
        appendAskRows(query, into: &results)
        templates?.append(query, into: &results)
    }

    private func appendAskRows(_ query: Query, into results: inout [Candidate]) {
        let text = query.text
        guard Self.hasVisibleContent(text) else { return }
        let apps: [HandoffApp]
        let score: Int32
        if let keyword = query.keyword {
            switch keyword.prefix.lowercased() {
            case Self.claudeKeyword.prefix: apps = [.claude]
            case Self.geminiKeyword.prefix: apps = [.gemini]
            default: apps = HandoffApp.allCases
            }
            // Asked for by name: ahead of the other fallbacks (web searches), still below real results.
            score = ScoreScale.prefixMatch(queryLength: keyword.prefix.count)
        } else {
            // Unasked, and never under a sum or a conversion ("100 usd in eur"): the web
            // search's fallback asks the calculator the same question.
            guard environment.options.askFallback, Self.readsLikeAQuestion(text), !readsAsMaths(text) else { return }
            apps = HandoffApp.allCases
            score = 0
        }
        let preferred = environment.options.defaultApp
        for action in HandoffCatalog.actions(for: .text, availability: environment.availability,
                                             includeUnconfirmed: environment.options.showUnconfirmedRoutes)
        where apps.contains(action.app) {
            let item = askItem(action, text: text)
            lastAskItems[item.id] = item
            results.append(Candidate(item: item, score: score, pin: PinLevel.fallback,
                                     tieBreak: action.app == preferred ? 1 : 0))
        }
    }

    private func askItem(_ action: HandoffAction, text: String) -> Item {
        Item(id: ItemID(provider: id, key: action.id), kind: .aiPrompt,
             title: "Ask \(action.app.displayName): \(Self.titlePrompt(text))",
             subtitle: Self.askSubtitle(action, text: text),
             icon: environment.icon(for: action.app, fallback: Self.symbol(for: action.intent)),
             payload: .text(text))
    }

    /// The row's one-clause line (`AIText`), or, when Claude's prompt limit will cut the text, a line that says so.
    static func askSubtitle(_ action: HandoffAction, text: String, limits: HandoffLimits = .default) -> String {
        if action.app == .claude, let limit = limits.maxTextLength, text.utf16.count > limit {
            let shown = limit.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
            return "Opens Claude with the first \(shown) characters filled in"
        }
        return AIText.subtitle(for: action)
    }

    /// One line for the row: line breaks become spaces, and a long prompt ends in an ellipsis.
    static func titlePrompt(_ text: String) -> String {
        var out = ""
        var count = 0
        var lastWasSpace = false
        for ch in text {
            if count == titlePromptLimit { return out + "…" }
            let isSpace = ch.isWhitespace || ch.isNewline
            if isSpace && lastWasSpace { continue }
            out.append(isSpace ? " " : ch)
            lastWasSpace = isSpace
            count += 1
        }
        return out
    }

    /// At least one letter or digit: "?" or "..." alone is not a prompt.
    static func hasVisibleContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// Three or more words, or ending in a question mark. Text that looks like a path or an
    /// expression is left to the providers that own it.
    static func readsLikeAQuestion(_ text: String) -> Bool {
        guard hasVisibleContent(text), let first = text.first, first != "/", first != "~", first != "=" else {
            return false
        }
        if text.last == "?" || text.last == "？" { return true }
        var words = 0
        var inWord = false
        for ch in text {
            if ch.isWhitespace {
                inWord = false
            } else if !inWord {
                inWord = true
                words += 1
                if words == 3 { return true }
            }
        }
        return false
    }

    /// Text that found nothing (SPEC 24): Claude's Ask row, whatever the text reads like, when
    /// Claude is installed and Ask rows are on. Tab on it enters ask mode, as on any Ask row.
    func noMatchRows(for query: Query, into results: inout [Candidate]) {
        guard environment.options.askFallback, query.keyword == nil, Self.hasVisibleContent(query.text) else { return }
        for action in HandoffCatalog.actions(for: .text, availability: environment.availability,
                                             includeUnconfirmed: environment.options.showUnconfirmedRoutes)
        where action.app == .claude {
            let item = askItem(action, text: query.text)
            lastAskItems[item.id] = item
            results.append(Candidate(item: item, score: 0))
            return
        }
    }

    /// An Ask row is never a recent item (its title is the prompt); a command row is.
    func recentItem(for id: ItemID) -> Item? { commands.first { $0.id == id } }

    func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        // An ask row carries the typed text, so only the one last issued can be given back.
        return commands.first { $0.id == id } ?? lastAskItems[id] ?? templates?.item(for: id)
    }
}

extension QueryRouter {
    /// `raw` without leading and trailing whitespace.
    static func trimmedText(_ raw: String) -> String { raw.trimmingCharacters(in: .whitespacesAndNewlines) }
}
