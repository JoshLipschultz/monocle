import Foundation
import HandoffKit
import MonocleCore

/// Ask mode's hand-off (SPEC 15, SPEC 21), published as `AskHandoff` for the launcher. It turns
/// an `AskRequest` into HandoffKit's plans and carries them out on the `ActionHost` only:
///
/// - **Claude, text:** `claude://claude.ai/new?q=…`, the prefilled chat. Claude does not send it.
/// - **Claude, files and folders:** HandoffKit's Cowork route, `claude://cowork/new?file=…&folder=…`.
///   No confirmed route carries text and files together, so the prompt, when there is one, is put
///   on the clipboard first (nothing is appended to the URL by hand).
/// - **Gemini, text:** the kit's two-step plan: the prompt on the clipboard, then
///   `googlegemini://newchat`. No way to pass Gemini a prompt by URL is confirmed.
/// - **Gemini, files:** refused with a sentence (`.sendItems` has no confirmed route for Gemini).
/// - **An assistant that is not installed:** refused with a sentence; nothing is opened.
///
/// The recent prompts live here, under the storage root, so the Assistants page can clear them.
@MainActor
final class AskHandoffService: AskHandoff {
    private let environment: HandoffEnvironment
    let recents: AskRecentsStore
    var onAskAbout: (@MainActor (AskAssistant, AskAttachment) -> Bool)?

    init(environment: HandoffEnvironment, recents: AskRecentsStore) {
        self.environment = environment
        self.recents = recents
    }

    static func app(_ assistant: AskAssistant) -> HandoffApp {
        switch assistant {
        case .claude: return .claude
        case .gemini: return .gemini
        }
    }

    var defaultAssistant: AskAssistant { AskAssistant(rawValue: environment.options.defaultApp.rawValue) ?? .claude }

    func isAvailable(_ assistant: AskAssistant) -> Bool { environment.availability.isAvailable(Self.app(assistant)) }

    /// Claude's prefill link carries the builder's `maxTextLength` (14,000 code units); Gemini's
    /// prompt goes on the clipboard, which is never cut.
    func prefillLimit(for assistant: AskAssistant) -> Int? {
        assistant == .claude ? environment.builder.limits.maxTextLength : nil
    }

    func applicationURL(for assistant: AskAssistant) -> URL? {
        environment.applicationPaths[Self.app(assistant)].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func submit(_ request: AskRequest, host: any ActionHost) -> ActionOutcome {
        let app = Self.app(request.assistant)
        guard environment.availability.isAvailable(app) else { return .failed("\(app.displayName) is not installed") }
        let builder = environment.builder
        if request.attachments.isEmpty {
            return HandoffPerformer.perform(.newChat(text: request.prompt), for: app, builder: builder,
                                            applicationPath: environment.applicationPaths[app], host: host)
        }
        guard app == .claude else { return .failed("\(app.displayName) can’t take files from Monocle yet") }
        // Built before anything is touched: a path the kit refuses leaves the clipboard alone.
        let result: HandoffResult
        do {
            result = try builder.build(.sendItems(files: request.filePaths, folders: request.folderPaths), for: app)
        } catch {
            return .failed(HandoffPerformer.message(for: error, app: app))
        }
        guard case .openURL(let url) = result.plan else { return .failed("\(app.displayName) has no confirmed way to do this") }
        if !request.prompt.isEmpty { host.copyToPasteboard(request.prompt) }
        host.openURL(url)
        return .dismiss
    }
}

/// "Ask Claude about this" in the Tab list of files, folders and projects: ask mode for Claude
/// with the item as a chip (SPEC 15). Shown while Claude is installed and a launcher is
/// listening. Never the default (MonocleActions and MonocleProjects own those kinds) and never a
/// pick: nothing was handed over yet.
@MainActor
final class AskAboutActions: ActionProvider {
    static let actionID = ActionID(rawValue: "ask.claude.about")
    private let environment: HandoffEnvironment
    private let service: AskHandoffService

    init(environment: HandoffEnvironment, service: AskHandoffService) {
        self.environment = environment
        self.service = service
    }

    func actions(for context: ActionContext) -> [MonocleCore.Action] {
        guard service.onAskAbout != nil, let attachment = AskAttachment(item: context.item) else { return [] }
        environment.refreshAvailabilityIfStale()
        guard service.isAvailable(.claude) else { return [] }
        let service = self.service
        return [MonocleCore.Action(id: Self.actionID, title: "Ask Claude about this",
                                   subtitle: "Write a prompt with this \(attachment.isFolder ? "folder" : "file") attached",
                                   icon: environment.icon(for: .claude, fallback: "text.bubble"), countsAsPick: false) { _ in
            guard let enter = service.onAskAbout, enter(.claude, attachment) else { return .failed("Ask mode is not available") }
            return .keepOpen
        }]
    }
}

extension AIModule {
    /// Ask mode's part of `register` (ASK HOOK in `register(in:resolver:)`): the hand-off service,
    /// published for the launcher; the Tab action on files and folders; the recent prompts' Clear button.
    @MainActor
    static func registerAsk(in registrar: ModuleRegistrar, environment: HandoffEnvironment) -> SettingsField {
        let service = AskHandoffService(environment: environment,
                                        recents: AskRecentsStore(file: AskRecentsStore.file(in: registrar.storage)))
        registrar.provide(AskHandoff.self, service as any AskHandoff)
        registrar.add(actions: AskAboutActions(environment: environment, service: service), for: [.file, .folder, .project])
        return SettingsField(
            id: "recentPrompts", label: "Recent prompts",
            help: "Ask mode offers the prompts you handed over before. They are kept on this Mac only.",
            kind: .button(title: "Clear Recent Prompts…"),
            confirmation: SettingsConfirmation(message: "Clear the recent prompts?",
                                               detail: "Ask mode will no longer offer them. You can’t undo this.",
                                               button: "Clear Prompts", losesData: true),
            get: { .null }, set: { _ in service.recents.clear() })
    }
}
