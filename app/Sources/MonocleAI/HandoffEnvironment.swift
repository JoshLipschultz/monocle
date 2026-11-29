import AppKit
import Foundation
import HandoffKit
import MonocleCore

/// The module's settings, stored in `Settings.modules["AI"]`. Decoding is tolerant: a missing or
/// malformed key takes its default.
struct AIOptions: Codable, Equatable, Sendable {
    /// "claude" or "gemini": whose row comes first when both are offered.
    var defaultAssistant = HandoffApp.claude.rawValue
    /// Offer "Ask Claude: ..." / "Ask Gemini: ..." under the results for typed text that reads
    /// like a question (three or more words, or ending in "?"). The keywords work either way.
    var askFallback = true
    /// Offer routes HandoffKit marks unconfirmed ("New Claude chat"). Off by default.
    var showUnconfirmedRoutes = false
    /// The prompt templates as edited in Settings > Assistants (design/WAVE6.md
    /// "prompt-templates"); nil until edited, meaning the built-ins (`PromptTemplate.defaults`).
    var prompts: [PromptTemplate]?
    /// The language a template's `{lang}` means; empty for the Mac's own language.
    var translateInto = ""

    init() {}

    /// The templates in use.
    var templates: [PromptTemplate] { prompts ?? PromptTemplate.defaults }
    /// What `{lang}` is filled with.
    var language: String { PromptTemplate.language(setting: translateInto) }

    private enum CodingKeys: String, CodingKey {
        case defaultAssistant, askFallback, showUnconfirmedRoutes, prompts, translateInto
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(String.self, forKey: .defaultAssistant), HandoffApp(rawValue: v) != nil {
            defaultAssistant = v
        }
        if let v = try? c.decode(Bool.self, forKey: .askFallback) { askFallback = v }
        if let v = try? c.decode(Bool.self, forKey: .showUnconfirmedRoutes) { showUnconfirmedRoutes = v }
        // A list that does not read as templates falls back to the built-ins, never to none.
        if let v = try? c.decode([PromptTemplate].self, forKey: .prompts) { prompts = v }
        if let v = try? c.decode(String.self, forKey: .translateInto) { translateInto = v }
    }

    var defaultApp: HandoffApp { HandoffApp(rawValue: defaultAssistant) ?? .claude }
}

/// An `AppLocator` that can also say where the app is, so a row can show the assistant's own icon.
protocol HandoffAppResolver: AppLocator {
    /// The bundle of the installed app with this identifier, or nil.
    func applicationURL(bundleIdentifier: String) -> URL?
}

extension HandoffAppResolver {
    func isInstalled(bundleIdentifier: String) -> Bool { applicationURL(bundleIdentifier: bundleIdentifier) != nil }
}

/// The real resolver: a read-only Launch Services lookup through NSWorkspace. It finds apps
/// wherever they are installed and launches nothing. Constructed in `AIModule.register(in:)` only;
/// tests use `FixedAppResolver`.
struct WorkspaceAppResolver: HandoffAppResolver {
    func applicationURL(bundleIdentifier: String) -> URL? {
        guard !bundleIdentifier.isEmpty else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }
}

/// A resolver with fixed answers, for tests.
struct FixedAppResolver: HandoffAppResolver {
    var applications: [String: URL]
    init(_ applications: [String: URL] = [:]) { self.applications = applications }
    func applicationURL(bundleIdentifier: String) -> URL? { applications[bundleIdentifier] }
}

/// What the module knows about the machine and the settings: which assistants are installed, where,
/// and the options. Read by the provider inside the keystroke (plain stored values only) and
/// refreshed off that path: at start, on Rescan Now, when the settings change, and at most once a
/// minute when an action list is opened.
@MainActor
final class HandoffEnvironment {
    private let resolver: any HandoffAppResolver
    private let clock: any MonocleClock
    private(set) var availability = HandoffAvailability.none
    private(set) var applicationPaths: [HandoffApp: String] = [:]
    private(set) var options = AIOptions()
    private var lastCheck: Date?
    /// Called when availability or the options changed.
    var onChange: (() -> Void)?

    /// Seconds between two availability checks made on behalf of an action list.
    static let recheckInterval: TimeInterval = 60

    init(resolver: any HandoffAppResolver, clock: any MonocleClock) {
        self.resolver = resolver
        self.clock = clock
    }

    /// Ask the resolver again. Two Launch Services lookups; never called from `query`.
    /// `onChange` runs when the answer differs, or in any case with `always` (Rescan Now).
    func refreshAvailability(always: Bool = false) {
        var paths: [HandoffApp: String] = [:]
        for app in HandoffApp.allCases {
            if let url = resolver.applicationURL(bundleIdentifier: app.bundleIdentifier) { paths[app] = url.path }
        }
        lastCheck = clock.now()
        guard paths != applicationPaths || always else { return }
        applicationPaths = paths
        availability = HandoffAvailability(claude: paths[.claude] != nil, gemini: paths[.gemini] != nil)
        onChange?()
    }

    /// For action lists (Tab on a file): pick up an assistant installed since launch without
    /// asking Launch Services on every Tab.
    func refreshAvailabilityIfStale() {
        if let last = lastCheck, abs(clock.now().timeIntervalSince(last)) < Self.recheckInterval { return }
        refreshAvailability()
    }

    func setOptions(_ new: AIOptions) {
        guard new != options else { return }
        options = new
        onChange?()
    }

    /// The assistant's own app icon when its bundle is known, else a symbol.
    func icon(for app: HandoffApp, fallback symbol: String) -> ItemIcon {
        applicationPaths[app].map { .fileIcon(path: $0) } ?? .symbol(symbol)
    }

    var builder: HandoffBuilder { HandoffBuilder(allowsUnconfirmedRoutes: options.showUnconfirmedRoutes) }
}

/// Carries out a hand-off through the `ActionHost` and nothing else.
@MainActor
enum HandoffPerformer {
    static func perform(_ intent: HandoffIntent, for app: HandoffApp, builder: HandoffBuilder,
                        applicationPath: String?, host: any ActionHost) -> ActionOutcome {
        let result: HandoffResult
        do {
            result = try builder.build(intent, for: app)
        } catch {
            return .failed(message(for: error, app: app))
        }
        switch result.plan {
        case .openURL(let url):
            host.openURL(url)
        case .openURLThenPaste(let url, let clipboardText):
            // Two steps, in this order: the text must be on the clipboard before the chat is in front.
            host.copyToPasteboard(clipboardText)
            host.openURL(url)
        case .launchApp:
            guard let path = applicationPath else { return .failed("\(app.displayName) is not installed") }
            host.open(URL(fileURLWithPath: path, isDirectory: true))
        }
        return .dismiss
    }

    static func message(for error: HandoffError, app: HandoffApp) -> String {
        switch error {
        case .emptyText: return "There is no text to send to \(app.displayName)"
        case .textDoesNotFit: return "The text is too long to hand to \(app.displayName)"
        case .noItems: return "There is nothing to send to \(app.displayName)"
        case .invalidPath: return "This item’s path can’t be handed to \(app.displayName)"
        case .unsupported, .unconfirmedRoute: return "\(app.displayName) has no confirmed way to do this"
        case .invalidURL: return "The link for \(app.displayName) could not be built"
        }
    }
}
