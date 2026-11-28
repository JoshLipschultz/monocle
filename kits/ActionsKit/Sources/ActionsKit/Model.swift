import Foundation

// MARK: - Identifiers

/// The kind of item an action list is built for. Open-ended: other modules
/// declare their own (`ItemKind("clipboard")`) and register actions for it.
public struct ItemKind: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let app: ItemKind = "app"
    public static let file: ItemKind = "file"
    public static let folder: ItemKind = "folder"
}

/// Stable identifier of an action. Unique within one item kind; the same id
/// may be reused across kinds (`open` exists for app, file and folder).
/// Persist it (usage counts, learned picks); never persist titles.
public struct ActionID: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

// MARK: - Item context

/// Everything an action may know about the selected item. A plain value the
/// host fills in once when Tab is pressed; availability predicates only read
/// it, so evaluating them does no I/O.
public struct ItemContext: Sendable, Equatable {
    public var kind: ItemKind
    public var url: URL
    /// App kinds: the app currently has a running process.
    public var isRunning: Bool
    /// The item is a package (`.app`, `.photoslibrary`): a directory the
    /// Finder presents as one file. Folders that are packages are not browsed.
    public var isPackage: Bool
    /// The item was on disk when the context was built.
    public var exists: Bool
    /// The item may be modified or removed (used to gate Move to Trash).
    /// `ItemContext.probe` fills it from `FileManager.isDeletableFile` and
    /// the lock (immutable) flag of the item itself.
    public var isWritable: Bool
    /// App kinds: bundle identifier, when known. Added beyond the brief's six
    /// fields because Copy Bundle Identifier and Quit/Hide need a target.
    public var bundleIdentifier: String?
    /// App kinds: process id of the running instance, when known.
    public var processIdentifier: Int32?

    public init(
        kind: ItemKind,
        url: URL,
        isRunning: Bool = false,
        isPackage: Bool = false,
        exists: Bool = true,
        isWritable: Bool = true,
        bundleIdentifier: String? = nil,
        processIdentifier: Int32? = nil
    ) {
        self.kind = kind
        self.url = url
        self.isRunning = isRunning
        self.isPackage = isPackage
        self.exists = exists
        self.isWritable = isWritable
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
    }

    /// Name shown to the user: the last path component, without `.app` for apps.
    public var displayName: String {
        if kind == .app, url.pathExtension.lowercased() == "app" {
            return url.deletingPathExtension().lastPathComponent
        }
        return url.lastPathComponent
    }

    /// The app this context points at, for quit/hide/terminate.
    public var appTarget: AppTarget {
        AppTarget(bundleURL: url, bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier)
    }
}

/// Identifies a (possibly running) application for the workspace executor.
public struct AppTarget: Sendable, Equatable {
    public var bundleURL: URL
    public var bundleIdentifier: String?
    public var processIdentifier: Int32?
    public init(bundleURL: URL, bundleIdentifier: String? = nil, processIdentifier: Int32? = nil) {
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
    }
}

// MARK: - Key hints

/// A key equivalent *hint* shown at the right of an action row. The kit does
/// not handle key events; the host decides whether to honour the hint.
public struct KeyHint: Sendable, Hashable {
    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    /// A lowercase character (`"c"`, `","`) or one of the named keys below.
    public var key: String
    public var modifiers: Modifiers

    public init(_ key: String, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public static let returnKey = "return"
    public static let deleteKey = "delete"
    public static let escapeKey = "escape"
    public static let tabKey = "tab"
    public static let spaceKey = "space"
    public static let downKey = "down"
    public static let upKey = "up"
    public static let leftKey = "left"
    public static let rightKey = "right"

    /// Menu-style rendering, e.g. `⌥⌘C`, `⌘↩`.
    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch key {
        case Self.returnKey: s += "↩"
        case Self.deleteKey: s += "⌫"
        case Self.escapeKey: s += "⎋"
        case Self.tabKey: s += "⇥"
        case Self.spaceKey: s += "Space"
        case Self.downKey: s += "↓"
        case Self.upKey: s += "↑"
        case Self.leftKey: s += "←"
        case Self.rightKey: s += "→"
        default: s += key.uppercased()
        }
        return s
    }
}

// MARK: - Flags and capabilities

public struct ActionFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Loses data or state that is awkward to get back, or ends something
    /// (Quit). Sorted in the fixed tail of the list, where usage never moves
    /// it. Says nothing about asking first: that is `needsConfirmation`.
    public static let destructive = ActionFlags(rawValue: 1 << 0)
    /// `ActionRunner` asks the injected `Confirming` before executing.
    /// Set automatically on any action created with a `confirmation` builder.
    public static let needsConfirmation = ActionFlags(rawValue: 1 << 1)
    /// After running, the selected item is gone or the host's selection moves
    /// (trashed file, browsing into a folder): the host must refresh results.
    public static let changesSelection = ActionFlags(rawValue: 1 << 2)
    /// The panel should stay up after the action (Quick Look, Browse Into,
    /// the Open With chooser).
    public static let keepsPanelOpen = ActionFlags(rawValue: 1 << 3)
}

/// Optional services an action needs. An action is listed only when the
/// host's environment provides all of them.
///
/// Open to other modules: bits 0–15 are reserved for this kit, an extension
/// declares its own with `ActionCapabilities.custom(_:)` (bits 16–63) and the
/// host announces it through `ActionEnvironment.additionalCapabilities`.
public struct ActionCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let quickLook = ActionCapabilities(rawValue: 1 << 0)
    public static let terminal = ActionCapabilities(rawValue: 1 << 1)
    public static let openWith = ActionCapabilities(rawValue: 1 << 2)
    public static let claudeCode = ActionCapabilities(rawValue: 1 << 3)
    /// The four services this kit defines.
    public static let builtIn: ActionCapabilities = [.quickLook, .terminal, .openWith, .claudeCode]
    /// Every capability, extension bits included: "assume the environment
    /// provides everything". The default for listing when no environment is
    /// at hand; pass `environment.capabilities` for the real answer.
    public static let all = ActionCapabilities(rawValue: .max)
    /// A capability owned by another module. `index` is 0...47 (clamped);
    /// modules agree on indices among themselves.
    public static func custom(_ index: Int) -> ActionCapabilities {
        ActionCapabilities(rawValue: 1 << UInt64(16 + min(max(index, 0), 47)))
    }
}

// MARK: - Confirmation and outcomes

/// What the host shows before a confirmed action runs.
public struct ConfirmationRequest: Sendable, Equatable {
    public var actionID: ActionID
    public var title: String
    public var message: String
    /// Label of the button that proceeds ("Move to Trash").
    public var confirmTitle: String
    public var isDestructive: Bool
    public init(actionID: ActionID, title: String, message: String, confirmTitle: String, isDestructive: Bool) {
        self.actionID = actionID
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.isDestructive = isDestructive
    }
}

/// An application offered by Open With….
public struct ApplicationCandidate: Sendable, Equatable {
    public var url: URL
    public var name: String
    public var bundleIdentifier: String?
    /// The system default handler for the item.
    public var isDefault: Bool
    public init(url: URL, name: String, bundleIdentifier: String? = nil, isDefault: Bool = false) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.isDefault = isDefault
    }
}

/// What the host should do after `ActionRunner.run` returns.
public enum ActionOutcome: Sendable, Equatable {
    /// The executors were called; nothing more to do.
    case completed
    /// The user declined the confirmation. Nothing was executed.
    case cancelled
    /// The host should show the contents of this folder as the result list.
    case browseInto(URL)
    /// The host should show these apps as a second action list
    /// (`StandardActions.openWithChoices`) for `target`. May be empty.
    case chooseApplication(candidates: [ApplicationCandidate], target: URL)
}

public enum ActionError: Error, Sendable, Equatable {
    /// The availability predicate is false for this context (state changed
    /// between listing and running, or the host ran an unlisted action).
    case unavailable(ActionID)
    /// The environment lacks a service the action requires.
    case missingCapability(ActionID)
}

// MARK: - Action

/// One contextual action. An immutable value: closures plus display data.
public struct Action: Sendable, Identifiable {
    public let id: ActionID
    public let title: String
    public let subtitle: String?
    /// SF Symbol name for the row icon.
    public let symbolName: String
    public let keyHint: KeyHint?
    public let flags: ActionFlags
    /// Extra search terms ("reveal", "finder"), lowercase.
    public let keywords: [String]
    /// `[title] + keywords`, built once at init so the host matcher can scan
    /// it per keystroke without allocating.
    public let searchStrings: [String]
    /// Optional environment services this action needs.
    public let requires: ActionCapabilities

    private let availability: @Sendable (ItemContext) -> Bool
    private let confirmationBuilder: (@Sendable (ItemContext) -> ConfirmationRequest)?
    private let body: @Sendable (ItemContext, ActionEnvironment) async throws -> ActionOutcome

    /// - Parameters:
    ///   - isAvailable: pure, synchronous, no I/O; called for every action
    ///     each time the list is built.
    ///   - flags: `.needsConfirmation` makes `ActionRunner` ask first.
    ///   - confirmation: builds the prompt. Supplying one implies
    ///     `.needsConfirmation` (the flag is added to `flags`), so a prompt
    ///     can never be written and then silently skipped. With the flag and
    ///     no builder, a generic prompt is used.
    ///   - execute: does the work through the environment's protocols only.
    ///     It runs only through `ActionRunner.run`, which checks availability,
    ///     capabilities and confirmation first.
    public init(
        id: ActionID,
        title: String,
        subtitle: String? = nil,
        symbolName: String,
        keyHint: KeyHint? = nil,
        flags: ActionFlags = [],
        keywords: [String] = [],
        requires: ActionCapabilities = [],
        isAvailable: @escaping @Sendable (ItemContext) -> Bool = { _ in true },
        confirmation: (@Sendable (ItemContext) -> ConfirmationRequest)? = nil,
        execute: @escaping @Sendable (ItemContext, ActionEnvironment) async throws -> ActionOutcome
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.keyHint = keyHint
        self.flags = confirmation == nil ? flags : flags.union(.needsConfirmation)
        self.keywords = keywords
        self.searchStrings = [title] + keywords
        self.requires = requires
        self.availability = isAvailable
        self.confirmationBuilder = confirmation
        self.body = execute
    }

    public var isDestructive: Bool { flags.contains(.destructive) }
    public var needsConfirmation: Bool { flags.contains(.needsConfirmation) }

    /// Cheap and synchronous: a few boolean reads on the context.
    public func isAvailable(for context: ItemContext) -> Bool { availability(context) }

    /// The prompt `ActionRunner` will show, or nil when no confirmation is needed.
    public func confirmationRequest(for context: ItemContext) -> ConfirmationRequest? {
        guard needsConfirmation else { return nil }
        if let confirmationBuilder { return confirmationBuilder(context) }
        return ConfirmationRequest(
            actionID: id,
            title: "\(title) “\(context.displayName)”?",
            message: "",
            confirmTitle: title,
            isDestructive: isDestructive
        )
    }

    /// Runs the body with no availability, capability or confirmation check.
    /// Internal on purpose: `ActionRunner.run` is the only public way to
    /// execute an action, so the guard rails cannot be skipped by a caller.
    func executeUnchecked(_ context: ItemContext, in environment: ActionEnvironment) async throws -> ActionOutcome {
        try await body(context, environment)
    }
}
