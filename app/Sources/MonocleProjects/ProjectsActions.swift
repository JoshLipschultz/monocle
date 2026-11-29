import Foundation
import HandoffKit
import MonocleCore

/// Return and Tab on a project row.
///
/// Return opens the project in the app of "Open projects in" (Claude Code when Claude is
/// installed, otherwise Finder); inside the "cc" scope it always starts a Claude Code session.
/// Tab lists: Start Claude Code Session, Open in Xcode (only with a workspace, project or
/// Package.swift at the top), Open in VS Code / Zed (only when installed), Open in Terminal, Show
/// in Finder, Copy Path, Copy Branch Name, Open Remote in Browser (only with an "origin" that has a
/// web page), Browse Into. What costs a look at the disk (the Xcode files, the remote) is looked up
/// only when the list is shown, or when Return needs it.
///
/// A project is also a folder: MonocleActions, MonocleAI and MonocleFiles add a folder's actions
/// to its list (Open With, Get Info, Move to Trash, Exclude from Index…). This provider is
/// registered ahead of them (`priority`), and the rows both would list carry the shared ids
/// (`ActionID.open`, `.showInFinder`, "copyPath", "openInTerminal", "browseInto", and HandoffKit's
/// Claude Code id), so the registry keeps this provider's row once and its default stays Return's.
@MainActor
final class ProjectActions: ActionProvider {
    /// Ahead of the folder actions every module adds at priority 0.
    static let priority = 10
    /// The ids this provider shares with a folder's list, so each row is listed once.
    static let copyPathID: ActionID = "copyPath"
    static let terminalID: ActionID = "openInTerminal"
    static let browseIntoID: ActionID = "browseInto"
    /// HandoffKit's "Open in Claude Code" on a folder (MonocleAI's), which this row replaces.
    static let claudeCodeID = ActionID(rawValue: HandoffCatalog.allActions.first {
        $0.app == .claude && $0.intent == .newCodeSession
    }?.id ?? "handoff.claude.code")

    private let provider: ProjectsProvider
    private let settings: SettingsStore
    private let environment: ProjectsEnvironment

    init(provider: ProjectsProvider, settings: SettingsStore, environment: ProjectsEnvironment) {
        self.provider = provider
        self.settings = settings
        self.environment = environment
    }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.kind == .project, item.id.provider == ProjectsProvider.providerID,
              let folder = item.payload.fileURL, folder.isFileURL else { return [] }
        let app = environment.applicationURL
        let claude = app(ProjectApps.claude)
        let inClaudeScope = QueryRouter.strip(ProjectsProvider.keyword, from: context.query) != nil
        var opener = inClaudeScope ? .claudeCode : ProjectsOptions.read(settings.settings).opener(claudeInstalled: claude != nil)
        // An app chosen and since removed (Claude too): Return opens the folder rather than
        // whatever row is first. Inside the "cc" scope Claude Code was asked for by name, so its
        // failure ("Claude is not installed") is the answer.
        if !inClaudeScope, let bundle = opener.bundleIdentifier, app(bundle) == nil { opener = .finder }
        let path = folder.path
        let name = item.title
        var list: [Action] = []

        if claude != nil || opener == .claudeCode {
            list.append(Action(id: ProjectActions.claudeCodeID, title: "Start Claude Code Session",
                               subtitle: "Opens a new Code session on \u{201C}\(name)\u{201D} in Claude",
                               icon: claude.map { .fileIcon(path: $0.path) } ?? .symbol("sparkles"),
                               isDefault: opener == .claudeCode) { ctx in
                ProjectActions.startClaudeCode(in: path, installed: claude != nil, host: ctx.host)
            })
        }
        if context.listing || opener == .xcode, let xcode = app(ProjectApps.xcode) {
            // A folder with no Xcode document can still be the default (the user chose Xcode).
            if let document = GitMetadata.xcodeDocument(inRepository: path) ?? (opener == .xcode ? folder : nil) {
                list.append(openWith(xcode, document, id: "project.xcode", title: "Open in Xcode", isDefault: opener == .xcode))
            }
        }
        for (editor, bundle, title) in [(ProjectOpener.vsCode, ProjectApps.vsCode, "Open in VS Code"),
                                        (.zed, ProjectApps.zed, "Open in Zed")] {
            guard let url = app(bundle) else { continue }
            list.append(openWith(url, folder, id: ActionID(rawValue: "project.\(editor.rawValue)"), title: title,
                                 isDefault: opener == editor))
        }
        if let terminal = environment.terminalApplication() {
            list.append(openWith(terminal, folder, id: ProjectActions.terminalID, title: "Open in Terminal", isDefault: false,
                                 icon: .symbol("terminal")))
        }
        if opener == .finder {
            list.append(Action(id: .open, title: "Open in Finder", icon: .symbol("folder"), isDefault: true) { ctx in
                ctx.host.open(folder)
                return .dismiss
            })
        }
        list.append(Action(id: .showInFinder, title: "Show in Finder", icon: .symbol("magnifyingglass")) { ctx in
            ctx.host.reveal(folder)
            return .dismiss
        })
        list.append(Action(id: ProjectActions.copyPathID, title: "Copy Path", subtitle: path, icon: .symbol("link"),
                           countsAsPick: false) { ctx in
            ctx.host.copyToPasteboard(path)
            return .dismiss
        })
        if context.listing, let branch = provider.branches.head(ofRepository: path)?.branchName {
            list.append(Action(id: "project.copyBranch", title: "Copy Branch Name", subtitle: branch,
                               icon: .symbol("arrow.triangle.branch"), countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(branch)
                return .dismiss
            })
        }
        if context.listing, let remote = GitMetadata.remoteBrowserURL(ofRepository: path) {
            list.append(Action(id: "project.openRemote", title: "Open Remote in Browser",
                               subtitle: remote.host ?? remote.absoluteString, icon: .symbol("safari")) { ctx in
                ctx.host.openURL(remote)
                return .dismiss
            })
        }
        let home = environment.home
        list.append(Action(id: ProjectActions.browseIntoID, title: "Browse Into", icon: .symbol("chevron.right.circle"),
                           countsAsPick: false, opensList: true) { _ in
            .setQuery(BrowseQuery.text(forFolder: path, home: home))
        })
        return list
    }

    private func openWith(_ app: URL, _ target: URL, id: ActionID, title: String, isDefault: Bool,
                          icon: ItemIcon? = nil) -> Action {
        Action(id: id, title: title, icon: icon ?? .fileIcon(path: app.path), isDefault: isDefault) { ctx in
            ctx.host.open(target, withApplicationAt: app)
            return .dismiss
        }
    }

    /// Claude Code through HandoffKit's confirmed route (`claude://code/new?folder=`), the same as
    /// "Open in Claude Code" on a folder, opened through the action host.
    static func startClaudeCode(in path: String, installed: Bool, host: any ActionHost) -> ActionOutcome {
        guard installed else { return .failed("Claude is not installed") }
        do throws(HandoffError) {
            let result = try HandoffBuilder().build(.newCodeSession(folder: path), for: .claude)
            guard case .openURL(let url) = result.plan else { return .failed("Claude Code can\u{2019}t open this folder") }
            host.openURL(url)
            return .dismiss
        } catch {
            return .failed("Claude Code can\u{2019}t open this folder")
        }
    }
}
