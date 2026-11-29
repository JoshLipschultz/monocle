import Foundation
import MonocleCore
import ActionsKit

/// The Tab list for apps, files and folders (SPEC 4): ActionsKit's catalogue, availability,
/// order and confirmation text, turned into MonocleCore actions that act through `ActionHost`.
///
/// - **What is listed and in which order** is the kit's answer for the item as it is on disk
///   now (`ItemContext.probe`, once per list): the default first, then registration order,
///   destructive actions (Quit, Force Quit, Move to Trash) last. They carry Core's
///   `isDestructive`, so the launcher keeps them last among every module's actions too.
/// - **Confirmation.** Move to Trash and Force Quit ask first, with the kit's question, its
///   second line (what will be lost) and its button name. Force Quit asks in the system's own
///   words (`forceQuitQuestion`), the same as MonocleRunningApps asks of a running-app row.
/// - **Wording.** Three things are the app's, not the kit's: Copy Path has a symbol of its own,
///   "link" (the kit's is the system's Paste glyph, and Copy's sits next to it), an
///   application's information window is called Get Info as in Finder (the kit says Show Info
///   for apps), and every copy action closes the launcher, as copying does everywhere else in
///   the app (the panel closing is the acknowledgement).
/// - **Ids.** The kit's ids are kept, except `open` and `reveal`, which become Core's
///   `ActionID.open` and `.showInFinder`: the ids MonocleApps uses, so for an app the registry
///   keeps MonocleApps' two rows and drops these.
/// - **Default.** Open is marked default for files and folders (this module owns those kinds),
///   never for apps or projects. A project (a folder holding a git repository, MonocleProjects)
///   gets a folder's list, so a repository keeps Open With, Get Info, Move to Trash and the rest
///   it had as a folder row; its Return is MonocleProjects' (Claude Code, an editor or Finder).
/// - **Running the action** looks at the disk again, so an item that went away or an app that
///   quit in the meantime gives a one-line notice, not a silent nothing.
@MainActor
public final class ContextualActions: ActionProvider {
    /// The kit actions this adapter can run. Anything else in the catalogue (now or after a
    /// kit update) is not listed, so a row can never be shown and then do nothing.
    /// `claudeCodeSession` is left to MonocleAI.
    static let supported: Set<ActionsKit.ActionID> = [
        StandardActions.openID, StandardActions.revealID, StandardActions.openWithID, StandardActions.quickLookID,
        StandardActions.copyPathID, StandardActions.copyFileID, StandardActions.copyNameID, StandardActions.getInfoID,
        StandardActions.trashID, StandardActions.browseIntoID, StandardActions.openInTerminalID,
        StandardActions.quitID, StandardActions.forceQuitID, StandardActions.hideID,
        StandardActions.copyBundleIdentifierID,
    ]

    private let catalogue: ActionsKit.ActionRegistry
    private let terminalApplication: @MainActor () -> URL?
    private let home: String
    private let filing: FileFiling?

    /// - Parameters:
    ///   - terminalApplication: the application Open in Terminal hands the folder to, asked each
    ///     time a folder's list is built; nil hides the action.
    ///   - home: the home folder, for "~" in subtitles and in the Browse Into text.
    ///   - filing: Move to…, Copy to… and Make Alias in… (SPEC 24), listed after Show in Finder on
    ///     files and folders that are there; nil leaves them out.
    public init(catalogue: ActionsKit.ActionRegistry = .standard(),
                terminalApplication: @escaping @MainActor () -> URL? = { nil },
                home: String = NSHomeDirectory(), filing: FileFiling? = nil) {
        self.catalogue = catalogue
        self.terminalApplication = terminalApplication
        self.home = home
        self.filing = filing
    }

    // MARK: Listing

    public func actions(for context: ActionContext) -> [MonocleCore.Action] {
        guard let url = context.item.payload.fileURL, url.isFileURL, let kind = Self.kitKind(context.item.kind) else { return [] }
        let state = probe(url, kind: kind, host: context.host)
        let terminal = kind == .folder ? terminalApplication() : nil
        // Quick Look and Open With are always there: the host does them. Claude Code is not ours.
        var capabilities: ActionCapabilities = [.quickLook, .openWith]
        if terminal != nil { capabilities.insert(.terminal) }

        let ownsKind = kind != .app && context.item.kind != .project
        let defaultID = ownsKind ? catalogue.defaultAction(for: state, capabilities: capabilities)?.id : nil
        var list: [MonocleCore.Action] = []
        for action in catalogue.actions(for: state, capabilities: capabilities, usage: nil) where Self.supported.contains(action.id) {
            list.append(adapt(action, state: state, isDefault: action.id == defaultID, terminal: terminal, host: context.host))
        }
        // The item has gone: the kit has no default then, and the registry would let the first
        // row (Copy Path) stand in for Return. Keep Open as the default; it says what is wrong.
        if ownsKind, defaultID == nil, let open = catalogue.action(StandardActions.openID, for: kind) {
            list.insert(adapt(open, state: state, isDefault: true, terminal: terminal, host: context.host), at: 0)
        }
        // Filing, right after Show in Finder (the place the item is in, then where it can go).
        // The rows only open the destination list: nothing is asked of the index until then.
        // A project is a repository folder (MonocleProjects): it is moved, copied and aliased
        // as one, though its default and Open rows are the projects module's.
        if ownsKind || context.item.kind == .project, state.exists, let filing {
            let at = list.firstIndex { $0.id == .showInFinder }.map { $0 + 1 } ?? list.count
            list.insert(contentsOf: filing.rowActions(for: context.item), at: at)
        }
        // Tab on a file lists the other applications that open it right in the list ("Open with
        // Pixelmator"), as LaunchBar does, instead of behind Open With…. Only when the list is
        // shown: the lookup costs Launch Services a few milliseconds that Return need not pay.
        if context.listing, kind == .file, state.exists {
            let apps = Array(openWithChoices(url, host: context.host).dropFirst())    // the first is Open's own
            if !apps.isEmpty {
                list.removeAll { $0.id == Self.coreID(StandardActions.openWithID) }
                list += apps.map { app in
                    var a = app
                    a.title = "Open with " + app.title
                    a.subtitle = ""
                    return a
                }
            }
        }
        return list
    }

    private func adapt(_ action: ActionsKit.Action, state: ItemContext, isDefault: Bool, terminal: URL?,
                       host: any ActionHost) -> MonocleCore.Action {
        let confirmation = action.confirmationRequest(for: state)
        let kind = state.kind, url = state.url
        let isForceQuit = action.id == StandardActions.forceQuitID
        return MonocleCore.Action(
            id: Self.coreID(action.id),
            title: Self.title(for: action),
            subtitle: action.subtitle ?? subtitle(for: action.id, state: state, terminal: terminal, host: host),
            icon: .symbol(Self.symbolName(for: action)),
            isDefault: isDefault,
            needsConfirmation: confirmation != nil,
            confirmationMessage: isForceQuit ? Self.forceQuitQuestion(name: state.displayName) : confirmation?.title,
            confirmationDetail: isForceQuit ? Self.forceQuitDetail : confirmation?.message,
            confirmationButton: confirmation?.confirmTitle,
            isDestructive: action.isDestructive,
            // Force Quit is the one act here that cannot be taken back (Move to Trash has Put Back).
            losesData: isForceQuit,
            // Browsing is navigation, not a choice of this folder over the others.
            countsAsPick: action.id != StandardActions.browseIntoID,
            opensList: action.id == StandardActions.openWithID || action.id == StandardActions.browseIntoID,
            searchWords: StandardActions.searchWords[action.id] ?? []
        ) { [self] context in
            run(action, kind: kind, url: url, context: context)
        }
    }

    /// What the row does or acts on, in a few words: the application that will open it, the
    /// thing that will be copied, the place that will be shown. Never the item's own name again
    /// (the list's header already says it), except for Copy Name, where the name is what is copied.
    private func subtitle(for id: ActionsKit.ActionID, state: ItemContext, terminal: URL?, host: any ActionHost) -> String {
        switch id {
        case StandardActions.openID:
            if state.kind == .folder { return "Opens in Finder" }
            return host.applications(toOpen: state.url).first.map { "Opens in \(Self.applicationName($0))" } ?? ""
        case StandardActions.openWithID: return "Choose an app"
        case StandardActions.quickLookID: return "Shows a preview"
        case StandardActions.copyFileID: return "Copies the \(state.kind == .folder ? "folder" : "file"), ready to paste in Finder"
        case StandardActions.copyNameID: return state.displayName
        case StandardActions.getInfoID: return "Opens Finder’s Info window"
        case StandardActions.revealID: return abbreviated(state.url.deletingLastPathComponent().path)
        case StandardActions.copyPathID: return state.url.path
        case StandardActions.copyBundleIdentifierID: return state.bundleIdentifier ?? ""
        case StandardActions.browseIntoID: return BrowseQuery.text(forFolder: state.url.path, home: home)
        case StandardActions.openInTerminalID: return terminal.map(Self.applicationName) ?? ""
        // What happens to a running app, in the words MonocleRunningApps uses for the same acts.
        case StandardActions.hideID: return "Hides \(state.displayName)’s windows"
        case StandardActions.quitID: return "\(state.displayName) may ask to save changes"
        case StandardActions.forceQuitID: return "Unsaved changes are lost"
        default: return ""
        }
    }

    /// The row's title: the kit's, except that the information window is Get Info for every
    /// kind, as Finder calls it (the kit titles it Show Info for applications).
    static func title(for action: ActionsKit.Action) -> String {
        action.id == StandardActions.getInfoID ? "Get Info" : action.title
    }

    /// The row's symbol: the kit's, except Copy Path, whose kit symbol ("doc.on.clipboard") is
    /// the glyph the system uses for Paste; "link" keeps it apart from Copy ("doc.on.doc"), the
    /// row next to it; and
    /// Open With…, whose kit symbol ("square.and.arrow.up.on.square") reads as Share.
    static func symbolName(for action: ActionsKit.Action) -> String {
        switch action.id {
        case StandardActions.copyPathID: return "link"
        case StandardActions.openWithID: return "app.badge.checkmark"
        default: return action.symbolName
        }
    }

    /// The Force Quit question, in the system's own words (the Force Quit window). The same two
    /// strings as MonocleRunningApps uses; an integration test holds them together.
    static func forceQuitQuestion(name: String) -> String { "Do you want to force “\(name)” to quit?" }
    static let forceQuitDetail = "You will lose any unsaved changes."

    // MARK: Running

    private func run(_ action: ActionsKit.Action, kind: ActionsKit.ItemKind, url: URL, context: ActionContext) -> MonocleCore.ActionOutcome {
        let host = context.host
        let state = probe(url, kind: kind, host: host)
        let name = state.displayName
        guard action.isAvailable(for: state) else { return .failed(Self.unavailableNotice(action.id, state: state)) }

        switch action.id {
        case StandardActions.openID:
            host.open(url)
            return .dismiss
        case StandardActions.revealID:
            host.reveal(url)
            return .dismiss
        case StandardActions.openWithID:
            return openWith(url, name: name, host: host)
        case StandardActions.quickLookID:
            // The preview opens beside the launcher, which stays open with the keyboard (SPEC 23).
            host.quickLook(url)
            return .keepOpen
        case StandardActions.copyPathID:
            host.copyToPasteboard(url.path)
            return .dismiss
        case StandardActions.copyFileID:
            host.copyFile(url)
            return .dismiss
        case StandardActions.copyNameID:
            host.copyToPasteboard(name)
            return .dismiss
        case StandardActions.copyBundleIdentifierID:
            guard let identifier = state.bundleIdentifier, !identifier.isEmpty else {
                return .failed(Self.unavailableNotice(action.id, state: state))
            }
            host.copyToPasteboard(identifier)
            return .dismiss
        case StandardActions.getInfoID:
            host.showInfo(url)
            return .dismiss
        case StandardActions.trashID:
            return host.moveToTrash(url) ? .dismiss : .failed("“\(name)” could not be moved to the Trash")
        case StandardActions.browseIntoID:
            return .setQuery(BrowseQuery.text(forFolder: url.path, home: home))
        case StandardActions.openInTerminalID:
            guard let terminal = terminalApplication() else { return .failed("No terminal application is set") }
            host.open(url, withApplicationAt: terminal)
            return .dismiss
        case StandardActions.quitID:
            host.quitApplication(at: url)
            return .dismiss
        case StandardActions.hideID:
            host.hideApplication(at: url)
            return .dismiss
        case StandardActions.forceQuitID:
            host.forceQuitApplication(at: url)
            return .dismiss
        default:
            return .failed("\(action.title) is not available")
        }
    }

    /// Step two of Open With…: one row per application the host lists, the default handler
    /// first, de-duplicated and ordered by the kit.
    private func openWith(_ url: URL, name: String, host: any ActionHost) -> MonocleCore.ActionOutcome {
        let choices = openWithChoices(url, host: host)
        guard !choices.isEmpty else { return .failed("No application can open “\(name)”") }
        return .showActions(title: "Open “\(name)” with", actions: choices)
    }

    /// The applications that open `url`, the default first, as rows that open it with each.
    private func openWithChoices(_ url: URL, host: any ActionHost) -> [MonocleCore.Action] {
        let applications = host.applications(toOpen: url)
        guard !applications.isEmpty else { return [] }
        var urlByChoice: [ActionsKit.ActionID: URL] = [:]
        let candidates = applications.enumerated().map { index, app in
            // The key the kit builds its choice ids from.
            let id = ActionsKit.ActionID("openWith:" + app.standardizedFileURL.path)
            if urlByChoice[id] == nil { urlByChoice[id] = app }
            return ApplicationCandidate(url: app, name: Self.applicationName(app), isDefault: index == 0)
        }
        let choices: [MonocleCore.Action] = StandardActions.openWithChoices(candidates).compactMap { choice in
            guard let app = urlByChoice[choice.id] else { return nil }
            return MonocleCore.Action(id: MonocleCore.ActionID(rawValue: choice.id.rawValue), title: choice.title,
                                      subtitle: choice.subtitle ?? "", icon: .fileIcon(path: app.path)) { context in
                context.host.open(url, withApplicationAt: app)
                return .dismiss
            }
        }
        return choices
    }

    // MARK: Helpers

    /// The item as it is now. Running state comes from the host; everything else from the disk.
    private func probe(_ url: URL, kind: ActionsKit.ItemKind, host: any ActionHost) -> ItemContext {
        ItemContext.probe(url: url, kind: kind, isRunning: kind == .app && host.isApplicationRunning(at: url))
    }

    private func abbreviated(_ path: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func applicationName(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    static func kitKind(_ kind: MonocleCore.ItemKind) -> ActionsKit.ItemKind? {
        switch kind {
        case .app: return .app
        case .file: return .file
        case .folder, .project: return .folder
        default: return nil
        }
    }

    /// The kit's id as a Core id. `open` and `reveal` take Core's well-known ids, which are the
    /// ones MonocleApps registers for apps; the registry then keeps one row per id.
    static func coreID(_ id: ActionsKit.ActionID) -> MonocleCore.ActionID {
        switch id {
        case StandardActions.openID: return .open
        case StandardActions.revealID: return .showInFinder
        default: return MonocleCore.ActionID(rawValue: id.rawValue)
        }
    }

    /// Why an action that was listed cannot run any more.
    static func unavailableNotice(_ id: ActionsKit.ActionID, state: ItemContext) -> String {
        let name = state.displayName
        switch id {
        case StandardActions.quitID, StandardActions.hideID, StandardActions.forceQuitID:
            return "\(name) is not running"
        case StandardActions.copyBundleIdentifierID:
            return "\(name) has no bundle identifier"
        default:
            if !state.exists { return "“\(name)” is no longer there" }
            if id == StandardActions.trashID { return "“\(name)” is locked or cannot be removed" }
            if id == StandardActions.browseIntoID { return "“\(name)” cannot be browsed" }
            return "“\(name)” is not available"
        }
    }
}
