import Foundation
import HandoffKit
import MonocleCore

/// "Send to Claude" on files, folders and projects, "Open in Claude Code" on folders (a project's
/// own "Start Claude Code Session" shares its id and stands for it). Added to kinds that
/// MonocleActions or MonocleProjects own, so nothing here is ever the default: Return keeps
/// opening the item.
/// Shown only while Claude is installed.
@MainActor
final class FileHandoffActions: ActionProvider {
    private let environment: HandoffEnvironment

    init(environment: HandoffEnvironment) { self.environment = environment }

    func actions(for context: ActionContext) -> [MonocleCore.Action] {
        guard let url = context.item.payload.fileURL, url.isFileURL else { return [] }
        environment.refreshAvailabilityIfStale()
        // A project is a folder that holds a repository.
        let isFolder = context.item.kind == .folder || context.item.kind == .project
        let path = url.path
        let environment = self.environment
        return HandoffCatalog.actions(for: isFolder ? .folder : .files, availability: environment.availability,
                                      includeUnconfirmed: environment.options.showUnconfirmedRoutes)
            .compactMap { action -> MonocleCore.Action? in
                let intent: HandoffIntent
                switch action.intent {
                case .sendItems: intent = isFolder ? .sendItems(files: [], folders: [path]) : .sendItems(files: [path], folders: [])
                case .newCodeSession: intent = .newCodeSession(folder: path)
                default: return nil
                }
                let app = action.app
                return MonocleCore.Action(id: ActionID(rawValue: action.id), title: action.title,
                                          subtitle: AIText.subtitle(action.subtitle),
                                          icon: .symbol(AIProvider.symbol(for: action.intent))) { ctx in
                    HandoffPerformer.perform(intent, for: app, builder: environment.builder,
                                             applicationPath: environment.applicationPaths[app], host: ctx.host)
                }
            }
    }
}

/// The default (and only) action of the module's own rows: Return on "Ask Claude: ..." hands the
/// text over; Return on "New Gemini chat" opens one.
@MainActor
final class AIRowActions: ActionProvider {
    private let environment: HandoffEnvironment
    private let provider: AIProvider

    init(environment: HandoffEnvironment, provider: AIProvider) {
        self.environment = environment
        self.provider = provider
    }

    func actions(for context: ActionContext) -> [MonocleCore.Action] {
        let item = context.item
        guard item.id.provider == AIProvider.providerID,
              let action = HandoffCatalog.allActions.first(where: { $0.id == item.id.key }) else { return [] }
        let environment = self.environment
        let app = action.app
        let intent: HandoffIntent
        let title: String
        switch (item.kind, action.intent) {
        case (.aiPrompt, .newChatWithText):
            guard let text = item.payload.text else { return [] }
            intent = .newChat(text: text)
            title = "Ask \(app.displayName)"
        case (.aiCommand, .newBlankChat):
            intent = .newChat(text: nil)
            title = AIText.title(for: action)
        case (.aiCommand, .newTemporaryChat):
            intent = .newTemporaryChat
            title = AIText.title(for: action)
        default:
            return []
        }
        var list = [MonocleCore.Action(id: ActionID(rawValue: action.id), title: title, subtitle: item.subtitle,
                                       icon: item.icon, isDefault: true) { ctx in
            guard environment.availability.isAvailable(app) else { return .failed("\(app.displayName) is not installed") }
            return HandoffPerformer.perform(intent, for: app, builder: environment.builder,
                                            applicationPath: environment.applicationPaths[app], host: ctx.host)
        }]
        if case .newChat(let text?) = intent {
            list.append(MonocleCore.Action(id: "handoff.copyPrompt", title: "Copy Prompt",
                                           subtitle: "Copies the text without opening anything",
                                           icon: .symbol("doc.on.doc"), countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(text)
                return .dismiss
            })
        }
        return list
    }
}
