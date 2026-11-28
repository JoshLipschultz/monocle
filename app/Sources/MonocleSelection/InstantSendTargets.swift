import Foundation
import HandoffKit
import MonocleCore

// Where a subject can be sent (SPEC 20, "Typing searches for where to send it, among apps,
// folders and actions"). Two routes, both plain `ActionProvider`s (ARCHITECTURE section 5), so the
// launcher needs nothing new to ask them:
//
// - `SubjectActions`, for the subject itself: its action list (Tab) holds its actions, then
//   every app that can open it, the folder destinations and Claude. Typing in that list filters
//   it with the launcher's own matcher, and Return performs the row.
// - `SendToActions`, for ordinary result rows while a subject is live: Return on an app opens the
//   subject with it, Return on Claude hands it to Claude, Return on a folder moves or copies it
//   there after a confirmation. It offers the row's `.open` id marked default and is registered
//   ahead of the kinds' owners, so it replaces their Open (the registry's documented rule: the
//   earlier provider of an id wins and keeps its default role). With no live subject it offers
//   nothing and Return opens the row as always.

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
            subtitle = "Opens a new chat with the text filled in. Press Return in Claude to send it."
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

    /// Move Here… and Copy Here…, each asking first. Shown as a list of their own after a folder
    /// was chosen, so Return on a folder never moves anything by itself.
    static func moveOrCopy(_ files: [SubjectFile], into folder: URL, name: String,
                           transfer: any FileTransferring) -> [Action] {
        let folderName = folder.lastPathComponent
        let parents = Set(files.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let from = parents.count == 1 ? URL(fileURLWithPath: parents.first!).lastPathComponent : nil
        func make(copy: Bool) -> Action {
            let verb = copy ? "Copy" : "Move"
            let detail = copy ? "The original stays where it is." : (from.map { "It will no longer be in \u{201C}\($0)\u{201D}." } ?? "")
            return Action(id: ActionID(rawValue: copy ? "instantSend.copyHere" : "instantSend.moveHere"),
                          title: "\(verb) Here", subtitle: "\(verb) \(name) to \u{201C}\(folderName)\u{201D}",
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
                      icon: .fileIcon(path: folder.path), isDefault: isDefault, countsAsPick: countsAsPick) { _ in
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
            list.append(Action(id: .open, title: "Open", subtitle: "Opens each of the \(files.count) items",
                               icon: .symbol("arrow.up.forward.app"), isDefault: true, countsAsPick: false) { ctx in
                for f in files { ctx.host.open(f.url) }
                return .dismiss
            })
            list.append(Action(id: "instantSend.reveal", title: "Show in Finder", icon: .symbol("folder"), countsAsPick: false) { ctx in
                for f in files { ctx.host.reveal(f.url) }
                return .dismiss
            })
            list.append(Action(id: "instantSend.copyPaths", title: "Copy Paths", icon: .symbol("doc.on.doc"), countsAsPick: false) { ctx in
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

/// Return on an app or folder row while a subject is live sends the subject there (see the
/// top of this file). Registered first of all modules, for `.app` and `.folder`.
@MainActor
final class SendToActions: ActionProvider {
    private let session: InstantSendSession
    private let environment: InstantSendEnvironment

    init(session: InstantSendSession, environment: InstantSendEnvironment) {
        self.session = session
        self.environment = environment
    }

    func actions(for context: ActionContext) -> [Action] {
        let row = context.item
        // The subject's own row is not a destination (a folder subject into itself).
        guard row.id.provider != InstantSendIDs.provider, let contents = session.liveContents,
              let target = row.payload.fileURL, target.isFileURL else { return [] }
        let claude = environment.claudeApplication()
        switch (row.kind, contents) {
        case (.app, _) where SendTargets.isSameApp(target, claude):
            return SendTargets.sendToClaude(contents, id: .open, isDefault: true, countsAsPick: true, icon: row.icon).map { [$0] } ?? []
        case (.app, .files(let files)):
            var open = SendTargets.openWith(target, files: files, name: contents.quotedName, id: .open, isDefault: true,
                                            countsAsPick: true)
            open.title = "Open \(contents.quotedName) with \(SendTargets.appName(target))"
            return [open]
        case (.folder, .files(let files)):
            guard SendTargets.canReceive(target, files) else { return [] }
            var move = SendTargets.folderTarget(target, files: files, name: contents.quotedName, id: .open, isDefault: true,
                                                countsAsPick: true, transfer: environment.transfer)
            move.title = "Move or Copy \(contents.quotedName) Here"
            return [move]
        default:
            // Text has no destination among apps and folders: the row opens as always.
            return []
        }
    }
}
