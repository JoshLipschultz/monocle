import Foundation
import HandoffKit
import MonocleCore

// Where a subject can be sent (SPEC 20, "Typing searches for where to send it, among apps,
// folders and actions"). Two routes (ARCHITECTURE section 5, "Instant Send's send hook"):
//
// - `SubjectActions`, an `ActionProvider` for the subject itself: its action list (Tab) holds its
//   actions, then every app that can open it, the folder destinations and Claude. Typing in that
//   list filters it with the launcher's own matcher, and Return performs the row.
// - `SubjectTargets`, a `SubjectTargetProvider` for ordinary result rows while a subject is live:
//   Return (Command-digit, a click) on an app opens the subject with it, on Claude (the app or an
//   AI row) hands it to Claude, on a folder offers Move Here and Copy Here (each asks first), and
//   on an engine row searches the engine for selected text. The launcher asks it only while it
//   holds a subject; a row it declines shows a notice and runs nothing.

/// Building blocks shared by both routes.
@MainActor
enum SendTargets {
    static func appName(_ app: URL) -> String { app.deletingPathExtension().lastPathComponent }

    /// Apps that can open every file of the subject, in Launch Services' order for the first one.
    /// At most the first 20 files are asked (each is one Launch Services question).
    static func applications(for files: [SubjectFile], host: any ActionHost) -> [URL] {
        guard let first = files.first else { return [] }
        var apps = host.applications(toOpen: first.url)
        for f in files.dropFirst().prefix(19) where !apps.isEmpty {
            let other = Set(host.applications(toOpen: f.url).map(\.standardizedFileURL.path))
            apps.removeAll { !other.contains($0.standardizedFileURL.path) }
        }
        return apps
    }

    static func isSameApp(_ a: URL, _ b: URL?) -> Bool {
        guard let b else { return false }
        return a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// Open every file with `app`.
    static func openWith(_ app: URL, files: [SubjectFile], name: String, id: ActionID, isDefault: Bool,
                         countsAsPick: Bool) -> Action {
        Action(id: id, title: appName(app), subtitle: "Open \(name) with \(appName(app))", icon: .fileIcon(path: app.path),
               isDefault: isDefault, countsAsPick: countsAsPick) { ctx in
            for f in files { ctx.host.open(f.url, withApplicationAt: app) }
            return .dismiss
        }
    }

    /// Hand the subject to Claude: files and folders to a new Cowork task, text to a new chat
    /// (prefilled, not sent). Through HandoffKit's routes and the action host only.
    static func sendToClaude(_ contents: SubjectContents, id: ActionID, isDefault: Bool, countsAsPick: Bool,
                             icon: ItemIcon) -> Action? {
        let intent: HandoffIntent
        let title: String
        let subtitle: String
        switch contents {
        case .files(let files):
            intent = .sendItems(files: files.filter { !$0.isDirectory }.map(\.url.path),
                                folders: files.filter(\.isDirectory).map(\.url.path))
            title = "Send to Claude"
            subtitle = "Hands \(contents.quotedName) to a new Cowork task in Claude"
        case .text(let text):
            intent = .newChat(text: text)
            title = "Ask Claude"
            subtitle = "Opens Claude with the text filled in"
        }
        return Action(id: id, title: title, subtitle: subtitle, icon: icon, isDefault: isDefault,
                      countsAsPick: countsAsPick) { ctx in
            do throws(HandoffError) {
                let result = try HandoffBuilder().build(intent, for: .claude)
                switch result.plan {
                case .openURL(let url): ctx.host.openURL(url)
                case .openURLThenPaste(let url, let text):
                    ctx.host.copyToPasteboard(text)
                    ctx.host.openURL(url)
                case .launchApp:
                    return .failed("Claude cannot be handed this")
                }
                return .dismiss
            } catch {
                return .failed(failureMessage(error))
            }
        }
    }

    static func failureMessage(_ error: HandoffError) -> String {
        switch error {
        case .textDoesNotFit: return "The text is too long to hand to Claude"
        case .invalidPath: return "One of the items cannot be handed to Claude"
        default: return "Claude cannot be handed this"
        }
    }

    /// Move to “Folder”… and Copy to “Folder”…, each asking first. Shown as a list of their own
    /// after a folder was chosen, so Return on a folder never moves anything by itself. The titles
    /// name the folder: once its row is gone, nothing else on screen says where the items go.
    static func moveOrCopy(_ files: [SubjectFile], into folder: URL, name: String,
                           transfer: any FileTransferring) -> [Action] {
        let folderName = folder.lastPathComponent
        let parents = Set(files.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let from = parents.count == 1 ? URL(fileURLWithPath: parents.first!).lastPathComponent : nil
        func make(copy: Bool) -> Action {
            let verb = copy ? "Copy" : "Move"
            let detail = copy ? "The original stays where it is." : (from.map { "It will no longer be in \u{201C}\($0)\u{201D}." } ?? "")
            return Action(id: ActionID(rawValue: copy ? "instantSend.copyHere" : "instantSend.moveHere"),
                          title: "\(verb) to \u{201C}\(folderName)\u{201D}", subtitle: "\(verb) \(name) to \u{201C}\(folderName)\u{201D}",
                          icon: .symbol(copy ? "plus.square.on.square" : "folder"),
                          needsConfirmation: true, confirmationMessage: "\(verb) \(name) to \u{201C}\(folderName)\u{201D}?",
                          confirmationDetail: detail, confirmationButton: verb) { _ in
                if let problem = transfer.problem(moving: files, into: folder) { return .failed(problem) }
                transfer.transfer(files, into: folder, copy: copy)
                return .dismiss
            }
        }
        return [make(copy: false), make(copy: true)]
    }

    /// Whether `folder` can receive the files at all: not one of them, not inside one of them.
    static func canReceive(_ folder: URL, _ files: [SubjectFile]) -> Bool {
        let target = folder.standardizedFileURL.path
        for f in files where f.isDirectory {
            let p = f.url.standardizedFileURL.path
            if target == p || target.hasPrefix(p.hasSuffix("/") ? p : p + "/") { return false }
        }
        return true
    }

    /// Whether every file is already directly in `folder` (nothing to move).
    static func allAlreadyIn(_ folder: URL, _ files: [SubjectFile]) -> Bool {
        let target = folder.standardizedFileURL.path
        return files.allSatisfy { $0.url.deletingLastPathComponent().standardizedFileURL.path == target }
    }

    static func folderTarget(_ folder: URL, files: [SubjectFile], name: String, id: ActionID, isDefault: Bool,
                             countsAsPick: Bool, transfer: any FileTransferring) -> Action {
        let list = moveOrCopy(files, into: folder, name: name, transfer: transfer)
        return Action(id: id, title: folder.lastPathComponent, subtitle: "Move or copy \(name) here",
                      icon: .fileIcon(path: folder.path), isDefault: isDefault, countsAsPick: countsAsPick,
                      opensList: true) { _ in
            .showActions(title: "\(name) to \u{201C}\(folder.lastPathComponent)\u{201D}", actions: list)
        }
    }

    /// A search on an engine for the selected text, from its URL template.
    static func searchURL(template: String, text: String) -> URL? {
        guard template.contains("{searchTerms}") else { return nil }
        return URL(string: template.replacingOccurrences(of: "{searchTerms}", with: PercentEncoding.encode(text)))
    }
}

/// The subject's own action list (Tab, and typing while the subject is shown). Registered for
/// the kinds a subject can have; it answers only for the live subject. For one file or folder the
/// list starts with MonocleActions' and MonocleAI's own (Open, Open With…, Quick Look, Show in
/// Finder, Copy Path, Send to Claude, Move to Trash…); this adds the apps, the folders and, for
/// several items and for text, the actions nobody else offers.
@MainActor
final class SubjectActions: ActionProvider {
    private let session: InstantSendSession
    private let environment: InstantSendEnvironment

    init(session: InstantSendSession, environment: InstantSendEnvironment) {
        self.session = session
        self.environment = environment
    }

    /// Above this many items, Open and Show in Finder ask first.
    static let openWithoutAskingLimit = 10

    func actions(for context: ActionContext) -> [Action] {
        guard let contents = session.contents(for: context.item) else { return [] }
        switch contents {
        case .files(let files): return fileActions(files, contents: contents, kind: context.item.kind, host: context.host)
        case .text(let text): return textActions(text, contents: contents)
        }
    }

    private func fileActions(_ files: [SubjectFile], contents: SubjectContents, kind: ItemKind, host: any ActionHost) -> [Action] {
        let name = contents.quotedName
        var list: [Action] = []
        let claude = environment.claudeApplication()
        if kind == InstantSendIDs.itemsKind {
            // Several items: nobody else has actions for them.
            // Opening or revealing many items at once asks first, as Finder does.
            let many = files.count > SubjectActions.openWithoutAskingLimit
            list.append(Action(id: .open, title: "Open", subtitle: "Opens each of the \(files.count) items",
                               icon: .symbol("arrow.up.forward.app"), isDefault: true, needsConfirmation: many,
                               confirmationMessage: "Are you sure you want to open \(files.count) items?",
                               confirmationDetail: "Each item opens in its own app or window.",
                               countsAsPick: false) { ctx in
                for f in files { ctx.host.open(f.url) }
                return .dismiss
            })
            list.append(Action(id: "instantSend.reveal", title: "Show in Finder", icon: .symbol("folder"), needsConfirmation: many,
                               confirmationMessage: "Are you sure you want to show \(files.count) items in Finder?",
                               confirmationDetail: "Finder may open a window for each folder they are in.",
                               confirmationButton: "Show", countsAsPick: false) { ctx in
                for f in files { ctx.host.reveal(f.url) }
                return .dismiss
            })
            list.append(Action(id: "instantSend.copyPaths", title: "Copy Paths", icon: .symbol("link"), countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(files.map(\.url.path).joined(separator: "\n"))
                return .dismiss
            })
            if let claude, let send = SendTargets.sendToClaude(contents, id: "handoff.claude.send", isDefault: false,
                                                                countsAsPick: false, icon: .fileIcon(path: claude.path)) {
                list.append(send)
            }
            list.append(Action(id: "instantSend.trash", title: "Move to Trash", icon: .symbol("trash"), needsConfirmation: true,
                               confirmationMessage: "Move \(name) to the Trash?",
                               confirmationDetail: files.prefix(5).map(\.name).joined(separator: ", ")
                                   + (files.count > 5 ? ", \u{2026}" : ""),
                               isDestructive: true, countsAsPick: false) { ctx in
                let failed = files.filter { !ctx.host.moveToTrash($0.url) }
                if failed.isEmpty { return .dismiss }
                return .failed(failed.count == 1 ? "\u{201C}\(failed[0].name)\u{201D} could not be moved to the Trash"
                                                 : "\(failed.count) items could not be moved to the Trash")
            })
        }
        // Every app that can open the subject (typing "pre" finds Preview).
        for app in SendTargets.applications(for: files, host: host) where !SendTargets.isSameApp(app, claude) {
            list.append(SendTargets.openWith(app, files: files, name: name,
                                             id: ActionID(rawValue: "instantSend.openWith:" + app.path),
                                             isDefault: false, countsAsPick: false))
        }
        // Folders to move or copy it to.
        let folders = session.folderDestinations { environment.folders.folders() }
        for folder in folders where SendTargets.canReceive(folder, files) && !SendTargets.allAlreadyIn(folder, files) {
            list.append(SendTargets.folderTarget(folder, files: files, name: name,
                                                 id: ActionID(rawValue: "instantSend.folder:" + folder.path),
                                                 isDefault: false, countsAsPick: false, transfer: environment.transfer))
        }
        return list
    }

    private func textActions(_ text: String, contents: SubjectContents) -> [Action] {
        var list = [Action(id: "instantSend.copyText", title: "Copy", subtitle: "Copies the text, replacing the clipboard",
                           icon: .symbol("doc.on.doc"), isDefault: true, countsAsPick: false) { ctx in
            ctx.host.copyToPasteboard(text)
            return .dismiss
        }]
        if let claude = environment.claudeApplication(),
           let ask = SendTargets.sendToClaude(contents, id: "handoff.claude.ask", isDefault: false, countsAsPick: false,
                                              icon: .fileIcon(path: claude.path)) {
            list.append(ask)
        }
        // "w" finds Wikipedia: search the enabled engines for the text.
        let words = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        for engine in environment.engines() where engine.isEnabled {
            guard let url = SendTargets.searchURL(template: engine.urlTemplate, text: text) else { continue }
            list.append(Action(id: ActionID(rawValue: "instantSend.search:" + engine.id), title: engine.name,
                               subtitle: "Search \(engine.name) for \u{201C}\(words)\u{201D}", icon: .tile(engine.tile),
                               countsAsPick: false) { ctx in
                ctx.host.openURL(url)
                return .dismiss
            })
        }
        return list
    }
}

/// Where Return, Command-digit and a click send the live subject (`SubjectTargetProvider`, the
/// launcher's send hook; see the top of this file). Separate from every kind's own actions, so it
/// needs no place in the registration order and never changes what Return does without a subject.
@MainActor
final class SubjectTargets: SubjectTargetProvider {
    private let session: InstantSendSession
    private let environment: InstantSendEnvironment

    init(session: InstantSendSession, environment: InstantSendEnvironment) {
        self.session = session
        self.environment = environment
    }

    /// The AI module's rows that hand something to Claude ("New Claude Chat", "Ask Claude: …").
    static let aiProvider: ProviderID = "ai"
    static func isClaudeRow(_ row: Item) -> Bool {
        guard row.id.provider == aiProvider else { return false }
        return HandoffCatalog.allActions.contains { $0.id == row.id.key && $0.app == .claude }
    }

    /// The AI module's "Ask Claude: <question>" rows; the question is the row's `.text` payload.
    static let askKind = ItemKind("ai.prompt")

    /// What a new chat is given for a question about selected text: the question, a blank line,
    /// then the selection quoted line by line.
    static func question(_ question: String, about text: String) -> String {
        let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        return question.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + quoted
    }

    /// One line on a single-line row, so short: the files are named in the header already. Tab on
    /// the row enters ask mode with the files as chips, where the question goes on the clipboard
    /// (SPEC 21); "claude" alone still sends the files without one.
    static func questionWithFilesNotice(_ name: String) -> String {
        "Return can\u{2019}t send a question with files. Tab asks Claude with them attached."
    }

    /// An action that runs nothing and says why (shown as the launcher's one-line notice).
    static func notice(_ message: String, title: String) -> Action {
        Action(id: "instantSend.cannotSend", title: title, countsAsPick: false) { _ in .failed(message) }
    }

    /// With text held, the rows `sendAction` sends it to as a query: an engine's own row for an
    /// enabled engine (its `scopeEntry.text` is empty), Claude's app and MonocleAI's Claude rows
    /// other than "Ask Claude: <question>" (that row stands for what was typed, not for the
    /// destination). Not a row about the typed text, nor Gemini: neither takes the subject. The
    /// Claude app and the engines are looked up once, here.
    func queryTargets(for subject: Item) -> (@MainActor (Item) -> Bool)? {
        guard case .text? = session.contents(for: subject) else { return nil }
        let claude = environment.claudeApplication()?.standardizedFileURL
        let keywords = Set(environment.engines().filter { $0.isEnabled && $0.urlTemplate.contains("{searchTerms}") }
            .map { $0.keyword.lowercased() })
        return { row in SubjectTargets.takesText(row, claude: claude, engineKeywords: keywords) }
    }

    /// See `queryTargets(for:)`; `claude` is standardized, `engineKeywords` are lowercased.
    static func takesText(_ row: Item, claude: URL?, engineKeywords: Set<String>) -> Bool {
        switch row.kind {
        case .webSearch:
            guard let entry = row.scopeEntry, entry.text.isEmpty else { return false }
            return engineKeywords.contains(entry.keyword.lowercased())
        case .app:
            // On the keystroke: the bundle's name first, so only a Claude.app is standardized.
            guard let claude, let app = row.payload.fileURL, app.lastPathComponent == claude.lastPathComponent else { return false }
            return app.standardizedFileURL.path == claude.path
        case askKind:
            return false
        default:
            return isClaudeRow(row)
        }
    }

    func sendAction(subject: Item, to context: ActionContext) -> Action? {
        let row = context.item
        // The subject's own row is not a destination (a folder subject into itself).
        guard row.id.provider != InstantSendIDs.provider, let contents = session.contents(for: subject) else { return nil }
        let name = contents.quotedName
        let claude = environment.claudeApplication()
        if SubjectTargets.isClaudeRow(row) {
            // "claude explain this" with text held: the row reads "Ask Claude: explain this", so the
            // question goes first and the selection under it (a length cut then takes the end of
            // the selection, never the question). Files cannot carry a question to Cowork: the row
            // says so rather than drop what was typed.
            if row.kind == SubjectTargets.askKind, let question = row.payload.text,
               question.contains(where: { !$0.isWhitespace }) {
                guard case .text(let text) = contents else {
                    return SubjectTargets.notice(SubjectTargets.questionWithFilesNotice(name), title: row.title)
                }
                return SendTargets.sendToClaude(.text(SubjectTargets.question(question, about: text)),
                                                id: "instantSend.sendTo:claude", isDefault: true, countsAsPick: true,
                                                icon: row.icon)
            }
            return SendTargets.sendToClaude(contents, id: "instantSend.sendTo:claude", isDefault: true, countsAsPick: true,
                                            icon: row.icon)
        }
        switch (row.kind, contents) {
        case (.webSearch, _) where row.scopeEntry.map({ !$0.text.isEmpty }) ?? true:
            // A submit row, a fallback row ("Search Google for “cats”") or a recent search: the
            // typed text is the point, and the title names it. Return opens the row's own search,
            // never one for the subject (inside a scope the header is the field and the subject is
            // not even on screen). Not remembered in the engine's history: only its own action does that.
            guard let url = row.payload.url else { return nil }
            // Not learned: a search run while a subject is held is not a choice of this row for the text.
            return Action(id: "instantSend.searchTyped", title: row.title, icon: row.icon, isDefault: true,
                          countsAsPick: false) { ctx in
                ctx.host.openURL(url)
                return .dismiss
            }
        case (.webSearch, .text(let text)):
            // An engine's own row ("Wikipedia", reached by "wiki" ↩) with selected text: search
            // that engine for the text. Only this row: its text is empty, so nothing else is meant.
            guard let entry = row.scopeEntry,
                  let engine = environment.engines().first(where: {
                      $0.isEnabled && $0.keyword.caseInsensitiveCompare(entry.keyword) == .orderedSame }),
                  let url = SendTargets.searchURL(template: engine.urlTemplate, text: text) else { return nil }
            return Action(id: ActionID(rawValue: "instantSend.sendTo:search:" + engine.id),
                          title: "Search \(engine.name) for \(name)", icon: row.icon, isDefault: true, countsAsPick: true) { ctx in
                ctx.host.openURL(url)
                return .dismiss
            }
        case (.app, _) where SendTargets.isSameApp(row.payload.fileURL ?? URL(fileURLWithPath: "/"), claude):
            return SendTargets.sendToClaude(contents, id: "instantSend.sendTo:claude", isDefault: true, countsAsPick: true,
                                            icon: row.icon)
        case (.app, .files(let files)):
            guard let app = row.payload.fileURL, app.isFileURL else { return nil }
            var open = SendTargets.openWith(app, files: files, name: name, id: "instantSend.sendTo:app", isDefault: true,
                                            countsAsPick: true)
            open.title = "Open \(name) with \(SendTargets.appName(app))"
            return open
        case (.folder, .files(let files)), (.project, .files(let files)):
            // A project is a folder too: its plain folder row is left out of search in its favour.
            // Not into one of the items, nor into the folder they are all in already (the
            // transfer would refuse after the user confirmed: the row says it cannot go there).
            guard let folder = row.payload.fileURL, folder.isFileURL, SendTargets.canReceive(folder, files),
                  !SendTargets.allAlreadyIn(folder, files) else { return nil }
            var move = SendTargets.folderTarget(folder, files: files, name: name, id: "instantSend.sendTo:folder", isDefault: true,
                                                countsAsPick: true, transfer: environment.transfer)
            move.title = "Move or Copy \(name) Here"
            return move
        case (.shortcut, _):
            // A shortcut takes the files, or the text, as its input (MonocleShortcuts, through Core).
            let input: SubjectInput
            switch contents {
            case .files(let files): input = .files(files.map(\.url))
            case .text(let text): input = .text(text)
            }
            return environment.inputTarget()?.sendAction(input, to: row)
        default:
            // Text has no destination among apps and folders; nothing goes to a file, an answer or a command.
            return nil
        }
    }
}
