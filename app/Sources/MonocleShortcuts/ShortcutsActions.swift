import Foundation
import MonocleCore

/// The link that opens a shortcut in the Shortcuts app for editing.
enum ShortcutsLinks {
    static func edit(_ shortcut: ShortcutEntry) -> URL? {
        var c = URLComponents()
        c.scheme = "shortcuts"
        c.host = "open-shortcut"
        c.queryItems = [URLQueryItem(name: "name", value: shortcut.name)]
        return c.url
    }
}

/// Return and Tab on a shortcut row, and on the notice rows of a run that ended.
///
/// Return runs the shortcut and the panel hides at once; the run continues in the background.
/// Tab adds: Run and Copy Result, Run with Clipboard as Input, Edit in Shortcuts, Copy Name.
@MainActor
final class ShortcutsActions: ActionProvider {
    private let provider: ShortcutsProvider
    private let runs: ShortcutRuns
    /// The clipboard's text, read when "Run with Clipboard as Input" is chosen and never before.
    private let clipboardText: @MainActor () -> String?

    init(provider: ShortcutsProvider, runs: ShortcutRuns, clipboardText: @escaping @MainActor () -> String?) {
        self.provider = provider
        self.runs = runs
        self.clipboardText = clipboardText
    }

    func actions(for context: ActionContext) -> [Action] {
        switch context.item.kind {
        case .shortcut:
            guard let shortcut = provider.entry(for: context.item) else { return [] }
            return shortcutActions(shortcut)
        case .shortcutFailure:
            guard let shortcut = provider.shortcut(forNotice: context.item) else { return [] }
            return [ShortcutsActions.openInShortcuts(shortcut, notices: provider.notices, isDefault: true)]
        case .shortcutResult:
            guard let output = context.item.payload.text else { return [] }
            let notices = provider.notices
            let identifier = provider.shortcut(forNotice: context.item)?.identifier
            return [Action(id: "shortcuts.copyResult", title: "Copy Result", icon: .symbol("doc.on.doc"),
                           isDefault: true, countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(output)
                if let identifier { notices.dismiss(identifier: identifier) }
                return .dismiss
            }]
        default:
            return []
        }
    }

    private func shortcutActions(_ shortcut: ShortcutEntry) -> [Action] {
        let runs = self.runs, clipboardText = self.clipboardText
        let fix = ShortcutsActions.openInShortcuts(shortcut, notices: provider.notices, isDefault: true)
        return [
            Action(id: "shortcuts.run", title: "Run", subtitle: "Runs \u{201C}\(shortcut.name)\u{201D}",
                   icon: .symbol("play"), isDefault: true) { ctx in
                runs.start(shortcut, input: .none, copyResult: false, host: ctx.host, report: ctx.updateNotice, fix: fix)
                return .dismiss
            },
            Action(id: "shortcuts.runAndCopy", title: "Run and Copy Result",
                   subtitle: "Copies what the shortcut returns", icon: .symbol("doc.on.clipboard")) { ctx in
                runs.start(shortcut, input: .none, copyResult: true, host: ctx.host, report: ctx.updateNotice, fix: fix)
                return .dismiss
            },
            Action(id: "shortcuts.runWithClipboard", title: "Run with Clipboard as Input",
                   subtitle: "Gives the shortcut the text on the clipboard", icon: .symbol("list.clipboard")) { ctx in
                guard let text = clipboardText(), !text.isEmpty else { return .failed("The clipboard holds no text") }
                runs.start(shortcut, input: .text(text), copyResult: false, host: ctx.host, report: ctx.updateNotice, fix: fix)
                return .dismiss
            },
            ShortcutsActions.openInShortcuts(shortcut, notices: provider.notices, isDefault: false),
            Action(id: "shortcuts.copyName", title: "Copy Name", icon: .symbol("doc.on.doc"), countsAsPick: false) { ctx in
                ctx.host.copyToPasteboard(shortcut.name)
                return .dismiss
            },
        ]
    }

    /// Open in Shortcuts (a failure's fix, `isDefault`) or Edit in Shortcuts (in the Tab list).
    static func openInShortcuts(_ shortcut: ShortcutEntry, notices: ShortcutNotices, isDefault: Bool) -> Action {
        Action(id: "shortcuts.edit", title: isDefault ? "Open in Shortcuts" : "Edit in Shortcuts",
                      icon: .symbol("square.and.pencil"), isDefault: isDefault, countsAsPick: !isDefault) { ctx in
            guard let url = ShortcutsLinks.edit(shortcut) else { return .failed("This shortcut can\u{2019}t be opened") }
            ctx.host.openURL(url)
            if isDefault { notices.dismiss(identifier: shortcut.identifier) }
            return .dismiss
        }
    }
}

/// A shortcut row as an Instant Send target (SPEC 20): Return with files held passes them as the
/// shortcut's input, with text held a private temporary file holding exactly the text. Reached by
/// MonocleSelection through the Core service `SubjectInputTarget`, only after a deliberate Return.
@MainActor
final class ShortcutsSendTarget: SubjectInputTarget {
    private let provider: ShortcutsProvider
    let runs: ShortcutRuns

    init(provider: ShortcutsProvider, runs: ShortcutRuns) {
        self.provider = provider
        self.runs = runs
    }

    func sendAction(_ input: SubjectInput, to row: Item) -> Action? {
        guard row.kind == .shortcut, let shortcut = provider.entry(for: row) else { return nil }
        let runInput: ShortcutRunInput
        let what: String
        switch input {
        case .files(let files):
            guard !files.isEmpty else { return nil }
            runInput = .files(files)
            what = files.count == 1 ? "\u{201C}\(files[0].lastPathComponent)\u{201D}" : "\(files.count) items"
        case .text(let text):
            runInput = .text(text)
            what = "the text"
        }
        let runs = self.runs
        let fix = ShortcutsActions.openInShortcuts(shortcut, notices: provider.notices, isDefault: true)
        return Action(id: "shortcuts.sendTo", title: "Run \u{201C}\(shortcut.name)\u{201D} with \(what)",
                      icon: row.icon, isDefault: true) { ctx in
            runs.start(shortcut, input: runInput, copyResult: false, host: ctx.host, report: ctx.updateNotice, fix: fix)
            return .dismiss
        }
    }
}
