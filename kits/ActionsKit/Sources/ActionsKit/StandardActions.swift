import Foundation

/// The built-in catalogue for apps, files and folders.
///
/// Key hints avoid everything the launcher itself must keep (⌘Q, ⌘W, ⌘,,
/// Escape, Tab) and the text-editing keys of the search field (⌘A ⌘C ⌘V ⌘X
/// ⌘Z, ⌘⌫, and the arrows alone or with ⌘, ⌥ and ⇧, which move or extend the
/// caret). Where the Finder has a convention that is free it is used (⌘Y
/// Quick Look, ⌘I Get Info, ⌥⌘C Copy Path). Browse Into is ⌘] ("forward"),
/// not the Finder's ⌘↓, because ⌘↓ moves the caret in a text field.
public enum StandardActions {

    // MARK: Ids

    public static let openID: ActionID = "open"
    public static let revealID: ActionID = "reveal"
    public static let openWithID: ActionID = "openWith"
    public static let quickLookID: ActionID = "quickLook"
    public static let copyPathID: ActionID = "copyPath"
    public static let copyFileID: ActionID = "copyFile"
    public static let copyNameID: ActionID = "copyName"
    public static let trashID: ActionID = "trash"
    public static let getInfoID: ActionID = "getInfo"
    public static let browseIntoID: ActionID = "browseInto"
    public static let openInTerminalID: ActionID = "openInTerminal"
    public static let claudeCodeID: ActionID = "claudeCodeSession"
    public static let quitID: ActionID = "quit"
    public static let forceQuitID: ActionID = "forceQuit"
    public static let hideID: ActionID = "hide"
    public static let copyBundleIdentifierID: ActionID = "copyBundleIdentifier"

    /// The words the launcher's action list also finds an action by, beyond its title ("delete"
    /// lists Move to Trash, "reveal" Show in Finder). A small set on purpose: `keywords` is wider
    /// and made for a host matcher of its own; these are what one letter more should not drown.
    public static let searchWords: [ActionID: [String]] = [
        trashID: ["delete", "remove", "bin"],
        revealID: ["reveal", "finder", "show", "locate"],
        copyPathID: ["path"],
        getInfoID: ["info", "inspector"],
        quickLookID: ["preview", "peek"],
        openInTerminalID: ["shell"],
        claudeCodeID: ["cc", "claude"],
    ]

    // MARK: Installation

    /// Register the three built-in catalogues and their default rules
    /// (Return opens, for every kind).
    public static func install(into registry: inout ActionRegistry) {
        registry.register(fileActions, for: .file)
        registry.setDefaultRule([openID], for: .file)
        registry.register(folderActions, for: .folder)
        registry.setDefaultRule([openID], for: .folder)
        registry.register(appActions, for: .app)
        registry.setDefaultRule([openID], for: .app)
    }

    // MARK: Catalogues (registration order = default list order)

    public static let fileActions: [Action] = [
        open, reveal, openWith, quickLook, copyPath, copyFile, copyName, getInfo, trash,
    ]

    public static let folderActions: [Action] = [
        open, browseInto, reveal, openWith, quickLook, openInTerminal, claudeCode,
        copyPath, copyFile, copyName, getInfo, trash,
    ]

    public static let appActions: [Action] = [
        open, reveal, hide, showInfo, copyBundleIdentifier, copyPath, quit, forceQuit,
    ]

    // MARK: Shared: app, file, folder

    public static let open = Action(
        id: openID,
        title: "Open",
        symbolName: "arrow.up.forward.app",
        keyHint: KeyHint(KeyHint.returnKey),
        keywords: ["launch", "run", "start"],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            try await env.workspace.open(ctx.url)
            return .completed
        }
    )

    public static let reveal = Action(
        id: revealID,
        title: "Show in Finder",
        symbolName: "folder",
        keyHint: KeyHint(KeyHint.returnKey, .command),
        keywords: ["reveal", "show", "finder", "locate", "enclosing folder"],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            try await env.workspace.reveal(ctx.url)
            return .completed
        }
    )

    /// Copies the plain POSIX path (not a `file://` string). Listed even for
    /// an item that has since disappeared: the path is still a valid string.
    public static let copyPath = Action(
        id: copyPathID,
        title: "Copy Path",
        symbolName: "doc.on.clipboard",
        keyHint: KeyHint("c", [.option, .command]),
        keywords: ["path", "location", "pathname", "clipboard"],
        execute: { ctx, env in
            try await env.pasteboard.setString(ctx.url.path)
            return .completed
        }
    )

    // MARK: File and folder

    /// Step one of two: asks the provider and returns the candidates. The
    /// host lists them with `openWithChoices` and runs the chosen one.
    public static let openWith = Action(
        id: openWithID,
        title: "Open With…",
        symbolName: "square.and.arrow.up.on.square",
        keyHint: KeyHint("o", [.command]),
        flags: [.keepsPanelOpen],
        keywords: ["open with", "choose application", "other app"],
        requires: [.openWith],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            guard let provider = env.openWith else { throw ActionError.missingCapability(openWithID) }
            let candidates = try await provider.applications(toOpen: ctx.url)
            return .chooseApplication(candidates: candidates, target: ctx.url)
        }
    )

    public static let quickLook = Action(
        id: quickLookID,
        title: "Quick Look",
        symbolName: "eye",
        keyHint: KeyHint("y", [.command]),
        flags: [.keepsPanelOpen],
        keywords: ["preview", "peek", "look"],
        requires: [.quickLook],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            guard let ql = env.quickLook else { throw ActionError.missingCapability(quickLookID) }
            try await ql.preview(ctx.url)
            return .completed
        }
    )

    /// Puts the file itself on the pasteboard, so ⌘V in Finder copies it.
    public static let copyFile = Action(
        id: copyFileID,
        title: "Copy",
        symbolName: "doc.on.doc",
        keyHint: KeyHint("c", [.shift, .command]),
        keywords: ["copy file", "clipboard", "duplicate"],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            try await env.pasteboard.setFileURLs([ctx.url])
            return .completed
        }
    )

    public static let copyName = Action(
        id: copyNameID,
        title: "Copy Name",
        symbolName: "textformat",
        keyHint: KeyHint("c", [.control, .command]),
        keywords: ["name", "filename", "title", "clipboard"],
        execute: { ctx, env in
            try await env.pasteboard.setString(ctx.displayName)
            return .completed
        }
    )

    public static let trash = Action(
        id: trashID,
        title: "Move to Trash",
        symbolName: "trash",
        keyHint: KeyHint(KeyHint.deleteKey, [.control, .command]),
        flags: [.destructive, .needsConfirmation, .changesSelection],
        keywords: ["trash", "delete", "remove", "bin", "discard"],
        isAvailable: { $0.exists && $0.isWritable },
        confirmation: { ctx in
            ConfirmationRequest(
                actionID: trashID,
                title: "Move “\(ctx.displayName)” to the Trash?",
                message: "You can put it back from the Trash in Finder.",
                confirmTitle: "Move to Trash",
                isDestructive: true
            )
        },
        execute: { ctx, env in
            try await env.fileOps.trash(ctx.url)
            return .completed
        }
    )

    public static let getInfo = Action(
        id: getInfoID,
        title: "Get Info",
        symbolName: "info.circle",
        keyHint: KeyHint("i", [.command]),
        keywords: ["info", "information", "details", "properties", "inspect"],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            try await env.workspace.showInfo(ctx.url)
            return .completed
        }
    )

    // MARK: Folder only

    /// Calls no executor: the host navigates. Not offered for packages, whose
    /// contents the launcher deliberately does not show.
    public static let browseInto = Action(
        id: browseIntoID,
        title: "Browse Into",
        symbolName: "arrow.right.circle",
        keyHint: KeyHint("]", [.command]),
        flags: [.changesSelection, .keepsPanelOpen],
        keywords: ["browse", "enter", "contents", "navigate", "inside", "list"],
        isAvailable: { $0.exists && !$0.isPackage },
        execute: { ctx, _ in .browseInto(ctx.url) }
    )

    public static let openInTerminal = Action(
        id: openInTerminalID,
        title: "Open in Terminal",
        symbolName: "terminal",
        keyHint: KeyHint("t", [.control, .command]),
        keywords: ["terminal", "shell", "command line", "console", "cd"],
        requires: [.terminal],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            guard let terminal = env.terminal else { throw ActionError.missingCapability(openInTerminalID) }
            try await terminal.open(at: ctx.url)
            return .completed
        }
    )

    /// Listed only when the host injected a `ClaudeCodeHandingOff` hook.
    public static let claudeCode = Action(
        id: claudeCodeID,
        title: "New Claude Code Session Here",
        symbolName: "sparkles",
        keyHint: KeyHint("k", [.control, .command]),
        keywords: ["claude", "claude code", "ai", "agent", "session", "code"],
        requires: [.claudeCode],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            guard let hook = env.claudeCode else { throw ActionError.missingCapability(claudeCodeID) }
            try await hook.startSession(in: ctx.url)
            return .completed
        }
    )

    // MARK: App only

    /// "Destructive-lite": flagged destructive so it sits in the fixed tail of
    /// the list (just above Force Quit) where usage cannot float it under the
    /// user's finger, but it runs without confirmation, since the app itself
    /// gets to prompt for unsaved work and can be relaunched.
    public static let quit = Action(
        id: quitID,
        title: "Quit",
        symbolName: "xmark.circle",
        keyHint: KeyHint("q", [.option, .command]),
        flags: [.destructive],
        keywords: ["quit", "close", "exit", "stop"],
        isAvailable: { $0.isRunning },
        execute: { ctx, env in
            try await env.workspace.quit(ctx.appTarget)
            return .completed
        }
    )

    public static let forceQuit = Action(
        id: forceQuitID,
        title: "Force Quit",
        symbolName: "xmark.octagon",
        keyHint: KeyHint("q", [.control, .option, .command]),
        flags: [.destructive, .needsConfirmation],
        keywords: ["force quit", "kill", "terminate", "hung", "not responding"],
        isAvailable: { $0.isRunning },
        confirmation: { ctx in
            ConfirmationRequest(
                actionID: forceQuitID,
                title: "Force quit “\(ctx.displayName)”?",
                message: "Any unsaved changes will be lost.",
                confirmTitle: "Force Quit",
                isDestructive: true
            )
        },
        execute: { ctx, env in
            try await env.workspace.terminate(ctx.appTarget)
            return .completed
        }
    )

    public static let hide = Action(
        id: hideID,
        title: "Hide",
        symbolName: "eye.slash",
        keyHint: KeyHint("h", [.control, .command]),
        keywords: ["hide", "conceal", "minimise", "minimize"],
        isAvailable: { $0.isRunning },
        execute: { ctx, env in
            try await env.workspace.hide(ctx.appTarget)
            return .completed
        }
    )

    /// Same id and executor call as Get Info, titled as the spec has it for apps.
    public static let showInfo = Action(
        id: getInfoID,
        title: "Show Info",
        symbolName: "info.circle",
        keyHint: KeyHint("i", [.command]),
        keywords: ["info", "get info", "information", "details", "version"],
        isAvailable: { $0.exists },
        execute: { ctx, env in
            try await env.workspace.showInfo(ctx.url)
            return .completed
        }
    )

    public static let copyBundleIdentifier = Action(
        id: copyBundleIdentifierID,
        title: "Copy Bundle Identifier",
        symbolName: "number",
        keyHint: KeyHint("b", [.control, .command]),
        keywords: ["bundle id", "identifier", "bundle identifier", "clipboard"],
        isAvailable: { !($0.bundleIdentifier ?? "").isEmpty },
        execute: { ctx, env in
            guard let id = ctx.bundleIdentifier, !id.isEmpty else {
                throw ActionError.unavailable(copyBundleIdentifierID)
            }
            try await env.pasteboard.setString(id)
            return .completed
        }
    )

    // MARK: Open With, step two

    /// Turn the candidates from `.chooseApplication` into a second action
    /// list (searchable like any other; the system default comes first).
    /// Run the chosen one through `ActionRunner` with the *same* item context:
    /// it calls `workspace.open(item, withApplicationAt: app)`.
    ///
    /// One row per application: candidates are de-duplicated on the same
    /// standardized path the id is built from (`openWith:<path>`), so the
    /// same bundle given with and without a trailing slash is one choice and
    /// ids are unique. The first occurrence wins, defaults before the rest.
    public static func openWithChoices(_ candidates: [ApplicationCandidate]) -> [Action] {
        var seen = Set<String>()
        var ordered: [(key: String, candidate: ApplicationCandidate)] = []
        for wantDefault in [true, false] {
            for c in candidates where c.isDefault == wantDefault {
                let key = AppTarget.comparablePath(c.url)
                if seen.insert(key).inserted { ordered.append((key, c)) }
            }
        }
        return ordered.map { key, candidate in
            Action(
                id: ActionID("openWith:" + key),
                title: candidate.name,
                subtitle: candidate.isDefault ? "Default" : nil,
                symbolName: "app",
                keywords: candidate.bundleIdentifier.map { [$0.lowercased()] } ?? [],
                isAvailable: { $0.exists },
                execute: { ctx, env in
                    try await env.workspace.open(ctx.url, withApplicationAt: candidate.url)
                    return .completed
                }
            )
        }
    }
}
