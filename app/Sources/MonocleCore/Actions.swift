import Foundation

public struct ActionID: Hashable, Codable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let open: ActionID = "open"
    public static let showInFinder: ActionID = "showInFinder"
    public static let forget: ActionID = "forget"
    /// "Assign Abbreviation…" / "Abbreviation: ff" (SPEC 24).
    public static let assignAbbreviation: ActionID = "assignAbbreviation"
}

/// The side effects an action may cause, behind a protocol so tests record
/// them instead of opening, revealing, copying, trashing or quitting anything.
/// The app's implementation uses NSWorkspace, FileManager and the pasteboard.
/// Every action in every module acts through this and nothing else.
@MainActor
public protocol ActionHost: AnyObject {
    /// Open a file, folder or application bundle.
    func open(_ url: URL)
    /// Open a file or folder with a specific application (Open With..., Open in Terminal).
    func open(_ url: URL, withApplicationAt appURL: URL)
    /// Open a web or app URL (https:, claude:, ...).
    func openURL(_ url: URL)
    /// Select in Finder.
    func reveal(_ url: URL)
    /// Put text on the clipboard (Copy Path, a clipboard-history entry, a calculation result).
    func copyToPasteboard(_ string: String)
    /// Put the file itself on the clipboard, as Finder's Copy does.
    func copyFile(_ url: URL)
    /// Show the Quick Look preview of `url`, or show `url` in it if it is already up. The launcher
    /// stays open and keeps the keyboard (SPEC 23).
    func quickLook(_ url: URL)
    /// Whether the Quick Look preview is showing now.
    var isQuickLookShown: Bool { get }
    /// Closes the preview, if it is showing.
    func closeQuickLook()
    /// Move to the Trash. Returns false if it could not be moved. The launcher has
    /// already asked the user when the action says `needsConfirmation`.
    @discardableResult func moveToTrash(_ url: URL) -> Bool
    /// Whether the application bundle at this URL is running now (Quit shows only then).
    /// Safe to call while building the action list: `ActionProvider` gets the host too.
    func isApplicationRunning(at url: URL) -> Bool
    /// The applications that can open this file, the default one first (Open With...).
    func applications(toOpen url: URL) -> [URL]
    /// Ask the running application to quit, as its Quit menu item would.
    func quitApplication(at url: URL)
    /// Hide the running application's windows, as Command-H does in it.
    func hideApplication(at url: URL)
    /// End the running application at once, without letting it save. The launcher has
    /// already asked the user when the action says `needsConfirmation`.
    func forceQuitApplication(at url: URL)
    /// Finder's Get Info window.
    func showInfo(_ url: URL)
    /// The ranker in use, for actions such as Forget.
    var ranker: any Ranker { get }

    // Filing (Move to…, Copy to…, Make Alias in…; `FileFiling`). Each files every item or none,
    // and an item marked `replacesExisting` sends the one in its way to the Trash first.
    /// The items and the folder as they are now, asked once before filing; nil: no filing here.
    func filingState(of sources: [URL], in folder: URL) -> FilingState?
    /// A move to another disk (a copy and a delete) runs off the main thread: it answers
    /// `.started` and reports to `progress`.
    func moveItems(_ items: [FilingItem], to folder: URL,
                   progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult
    /// A large copy may run off the main thread: it answers `.started` and reports to `progress`.
    func copyItems(_ items: [FilingItem], to folder: URL,
                   progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult
    /// Finder aliases (bookmark files) to each item.
    func makeAlias(_ items: [FilingItem], in folder: URL) -> FilingResult
    /// Puts a filing back (the notice's Undo); nil when it was put back.
    func undoFiling(_ record: FilingRecord) -> FilingFailure?

    /// Shows `text` in huge type across the screen until a key or a click (Large Type,
    /// design/WAVE6.md "text-actions"). Called by an action that then hides the launcher.
    func showLargeType(_ text: String)
    /// Reads `text` aloud with the system voice; showing the launcher again stops it.
    func speak(_ text: String)
    /// Asks where to save `text` as a plain-text file (a Save panel proposing `suggestedName`)
    /// and writes it there. Nothing is written unless the user picks a place.
    func saveText(_ text: String, suggestedName: String)
}

public extension ActionHost {
    var isQuickLookShown: Bool { false }
    func closeQuickLook() {}
    /// Hosts without filing (test doubles that predate it) say so; `FileFiling` shows a failure.
    func filingState(of sources: [URL], in folder: URL) -> FilingState? { nil }
    func moveItems(_ items: [FilingItem], to folder: URL,
                   progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult { .failed(.unsupported) }
    func copyItems(_ items: [FilingItem], to folder: URL,
                   progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult { .failed(.unsupported) }
    func makeAlias(_ items: [FilingItem], in folder: URL) -> FilingResult { .failed(.unsupported) }
    func undoFiling(_ record: FilingRecord) -> FilingFailure? { .unsupported }
    // Large Type, speech and Save as Text: a host that cannot show them (a test's) does nothing.
    func showLargeType(_ text: String) {}
    func speak(_ text: String) {}
    func saveText(_ text: String, suggestedName: String) {}
}

/// An `ActionHost` that only writes down what it was asked to do. For tests in
/// every module: run the action, then compare `effects` with what you expect.
@MainActor
public final class RecordingActionHost: ActionHost {
    public enum Effect: Equatable, Sendable {
        case open(URL)
        case openWith(URL, application: URL)
        case openURL(URL)
        case reveal(URL)
        case copy(String)
        case copyFile(URL)
        case quickLook(URL)
        case closeQuickLook
        case trash(URL)
        case quit(URL)
        case hide(URL)
        case forceQuit(URL)
        case showInfo(URL)
        case file(FilingOperation, [FilingItem], into: URL)
        case undoFiling(FilingRecord)
        case largeType(String)
        case speak(String)
        case saveText(String, suggestedName: String)
    }
    public var effects: [Effect] = []
    public var ranker: any Ranker
    /// What `isApplicationRunning(at:)` answers.
    public var runningApplications: Set<URL> = []
    /// What `applications(toOpen:)` answers, for any file.
    public var applicationsToOpen: [URL] = []
    /// What `moveToTrash` returns.
    public var trashSucceeds = true

    public init(ranker: any Ranker = PassthroughRanker()) { self.ranker = ranker }

    public func open(_ url: URL) { effects.append(.open(url)) }
    public func open(_ url: URL, withApplicationAt appURL: URL) { effects.append(.openWith(url, application: appURL)) }
    public func openURL(_ url: URL) { effects.append(.openURL(url)) }
    public func reveal(_ url: URL) { effects.append(.reveal(url)) }
    public func copyToPasteboard(_ string: String) { effects.append(.copy(string)) }
    public func copyFile(_ url: URL) { effects.append(.copyFile(url)) }
    public func quickLook(_ url: URL) { effects.append(.quickLook(url)); quickLookShowing = url }
    /// What the preview shows now, nil when it is closed.
    public var quickLookShowing: URL?
    public var isQuickLookShown: Bool { quickLookShowing != nil }
    public func closeQuickLook() {
        guard quickLookShowing != nil else { return }
        effects.append(.closeQuickLook)
        quickLookShowing = nil
    }
    @discardableResult public func moveToTrash(_ url: URL) -> Bool { effects.append(.trash(url)); return trashSucceeds }
    public func isApplicationRunning(at url: URL) -> Bool { runningApplications.contains(url) }
    public func applications(toOpen url: URL) -> [URL] { applicationsToOpen }
    public func quitApplication(at url: URL) { effects.append(.quit(url)) }
    public func hideApplication(at url: URL) { effects.append(.hide(url)) }
    public func forceQuitApplication(at url: URL) { effects.append(.forceQuit(url)) }
    public func showInfo(_ url: URL) { effects.append(.showInfo(url)) }

    // Filing is written down and reported done, with each item at `folder/name`; nothing moves.
    /// What `filingState(of:in:)` answers; nil: every item there, the folder writable and empty.
    public var filingStateAnswer: FilingState?
    /// What every filing call answers instead of success, when set.
    public var filingFailure: FilingFailure?

    public func filingState(of sources: [URL], in folder: URL) -> FilingState? { filingStateAnswer ?? FilingState() }
    public func moveItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        recordFiling(.move, items, folder)
    }
    public func copyItems(_ items: [FilingItem], to folder: URL,
                          progress: @escaping @MainActor @Sendable (FilingProgress) -> Void) -> FilingResult {
        recordFiling(.copy, items, folder)
    }
    public func makeAlias(_ items: [FilingItem], in folder: URL) -> FilingResult { recordFiling(.alias, items, folder) }
    public func undoFiling(_ record: FilingRecord) -> FilingFailure? {
        effects.append(.undoFiling(record))
        return filingFailure
    }

    private func recordFiling(_ operation: FilingOperation, _ items: [FilingItem], _ folder: URL) -> FilingResult {
        effects.append(.file(operation, items, into: folder))
        if let filingFailure { return .failed(filingFailure) }
        return .done(FilingRecord(operation: operation, folder: folder, items: items.map {
            FiledItem(source: $0.source, result: folder.appendingPathComponent($0.name))
        }))
    }

    public func showLargeType(_ text: String) { effects.append(.largeType(text)) }
    public func speak(_ text: String) { effects.append(.speak(text)) }
    public func saveText(_ text: String, suggestedName: String) { effects.append(.saveText(text, suggestedName: suggestedName)) }
}

/// What the launcher does after an action ran.
public enum ActionOutcome: Sendable, Equatable {
    /// Hide the panel (the usual case).
    case dismiss
    /// Stay open and go back to the results, on the row the action was run on.
    case keepOpen
    /// Stay open and put this text in the search field (Browse Into, keyword hand-off).
    case setQuery(String)
    /// Stay open and show a further list of actions for the same item (Open
    /// With... -> one action per application). `title` is the placeholder of
    /// the search field while the list shows. Escape or Shift-Tab goes back one
    /// level. The action that returns this is not reported as a pick; the one
    /// chosen from the list is.
    case showActions(title: String, actions: [Action])
    /// Stay open and say in one short line what went wrong (Move to Trash could
    /// not move the file). Sugar for a failure notice with no fix (`notice`): the
    /// message is the one row; Return or Escape goes back.
    case failed(String)
    /// Stay open and say how it went (`ActionNotice`): a failure with the row that fixes it,
    /// or a success with an Undo (SPEC 24, design/WAVE6.md "helpful-no-results").
    case notice(ActionNotice)

    /// The notice this outcome shows, with `.failed` read as the failure notice it stands for;
    /// nil for the outcomes that show none.
    public var notice: ActionNotice? {
        switch self {
        case .failed(let message): return .failure(message)
        case .notice(let notice): return notice
        case .dismiss, .keepOpen, .setQuery, .showActions: return nil
        }
    }

    /// Lists compare by title and action ids (closures cannot be compared).
    public static func == (a: ActionOutcome, b: ActionOutcome) -> Bool {
        switch (a, b) {
        case (.dismiss, .dismiss), (.keepOpen, .keepOpen): return true
        case (.setQuery(let x), .setQuery(let y)): return x == y
        case (.showActions(let t1, let l1), .showActions(let t2, let l2)): return t1 == t2 && l1.map(\.id) == l2.map(\.id)
        case (.failed(let x), .failed(let y)): return x == y
        case (.notice(let x), .notice(let y)): return x == y
        default: return false
        }
    }
}

/// What an action that kept the panel open has to say about how it went (`ActionOutcome.notice`).
/// Set once from the outcome and cleared on the next text change: it never draws per keystroke.
///
/// - A **failure** keeps the panel open: the header's second line carries `message` in the
///   system red, the list shakes once, and `fix`, when there is one, is the only row (Return
///   runs it). Without a fix the message itself is the row, as `.failed` always showed it.
/// - A **success** shows `message` dimmed in the header. With an `undo`, that is the only row,
///   titled by the undo action ("Undo Move", Command-Z drawn as its hint), and Command-Z or
///   Return runs it for `undoWindow` seconds or until the panel hides. A success without an
///   undo may offer a `fix` as its one row instead (a follow-up such as "Copy Result").
///
/// The fix and the undo run on the item the action ran on, and are never learned as picks:
/// they answer the notice, not the query.
public struct ActionNotice: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case success, failure }

    public var style: Style
    /// One sentence, sentence case, no full stop ("Moved to Invoices").
    public var message: String
    /// An SF Symbol for the message's row (a failure without a fix, an undo); nil for the
    /// standard one (`defaultSymbol`).
    public var symbol: String?
    /// The one row a failure offers ("Open Privacy & Security Settings"), or a success without
    /// an undo ("Copy Result").
    public var fix: Action?
    /// What puts a success back ("Undo Move"). Its title is the row's.
    public var undo: Action?

    /// How long an undo stays on offer.
    public static let undoWindow: TimeInterval = 6

    public init(style: Style, message: String, symbol: String? = nil, fix: Action? = nil, undo: Action? = nil) {
        self.style = style
        self.message = message
        self.symbol = symbol
        self.fix = fix
        self.undo = undo
    }

    public static func failure(_ message: String, symbol: String? = nil, fix: Action? = nil) -> ActionNotice {
        ActionNotice(style: .failure, message: message, symbol: symbol, fix: fix)
    }

    public static func success(_ message: String, symbol: String? = nil, fix: Action? = nil, undo: Action? = nil) -> ActionNotice {
        ActionNotice(style: .success, message: message, symbol: symbol, fix: fix, undo: undo)
    }

    /// The row's symbol when the notice names none: the warning triangle for a failure, the
    /// back-turning arrow of Undo for a success.
    public var defaultSymbol: String {
        style == .failure ? "exclamationmark.triangle" : "arrow.uturn.backward"
    }

    /// Fix and undo compare by action id (closures cannot be compared).
    public static func == (a: ActionNotice, b: ActionNotice) -> Bool {
        a.style == b.style && a.message == b.message && a.symbol == b.symbol
            && a.fix?.id == b.fix?.id && a.undo?.id == b.undo?.id
    }
}

/// The item, the text typed to find it, and the host. Handed to
/// `ActionProvider.actions(for:)` when the list is built and to
/// `Action.perform` when an action runs.
public struct ActionContext {
    public let item: Item
    /// The text typed to find the item.
    public let query: String
    public let host: any ActionHost
    /// The list is being built to be SHOWN (Tab), not to find what Return runs. Providers may then
    /// add rows that cost a lookup, such as the applications that open a file (listed inline).
    public let listing: Bool
    /// The modifier keys held with Return (Instant Send's ⌘Return moves into a folder at once;
    /// ⌥Return on a prompt template sends it to the other assistant). Empty for an ordinary
    /// Return, a click and the Tab list.
    public let modifiers: ActionModifiers
    /// For work that ends after `perform` returned (a large copy): replaces the notice this
    /// action's outcome showed, for a progress line ('Copying 3 of 7 · 42%') and then the end
    /// (a success with its Undo, or a failure). nil where no launcher shows notices (tests, the
    /// list being built).
    public let updateNotice: NoticeUpdate?
    /// What is typed in the action list's field, for an action that takes it (`Action.takesText`:
    /// an abbreviation being assigned). Empty for every other action.
    public let input: String
    public init(item: Item, query: String, host: any ActionHost, listing: Bool = false, modifiers: ActionModifiers = [],
                updateNotice: NoticeUpdate? = nil, input: String = "") {
        self.item = item
        self.query = query
        self.host = host
        self.listing = listing
        self.modifiers = modifiers
        self.updateNotice = updateNotice
        self.input = input
    }
}

/// How an action's work that goes on in the background reports to its notice (`ActionContext.updateNotice`).
public typealias NoticeUpdate = @MainActor (ActionNotice) -> Void

/// One entry of the action list. Return runs the item's DEFAULT action; Tab
/// lists them all with the default first (SPEC 4).
public struct Action: Identifiable, Sendable {
    public var id: ActionID
    public var title: String
    public var subtitle: String
    public var icon: ItemIcon
    /// What Return runs on the item. Set by the ONE module that owns the kind
    /// (MonocleApps for `.app`; MonocleActions for `.file` and `.folder`; a
    /// provider module for the kinds it issues). Modules that only add actions
    /// to someone else's kind never set it, whatever their priority.
    public var isDefault: Bool
    /// The launcher asks before running it (Move to Trash).
    public var needsConfirmation: Bool
    /// The question the confirmation asks. nil: "<title>?".
    public var confirmationMessage: String?
    /// The line under the question: what will be lost or changed ("You can put it back
    /// from the Trash in Finder."). nil: the item's title.
    public var confirmationDetail: String?
    /// The label of the button that goes ahead ("Move to Trash", "Restart"). nil: the action's title.
    public var confirmationButton: String?
    /// The action removes, ends or loses something (Move to Trash, Force Quit, Restart).
    /// The Tab list shows destructive actions last, whichever module added them. It does not
    /// by itself make the launcher ask (set `needsConfirmation` for that), and it does not
    /// change how the question looks (`losesData` does).
    public var isDestructive: Bool
    /// What the action destroys cannot be got back: unsaved changes (Force Quit), the contents
    /// of the Trash (Empty Trash), a history (Clear Clipboard History). The confirmation is
    /// then shown as a critical alert, the way the system marks its own irreversible questions.
    /// Not for what can be undone or is merely ended: Move to Trash (Put Back), Quit and
    /// Restart (apps ask about unsaved changes themselves) leave it false. Set it together
    /// with `needsConfirmation`; on its own it does nothing.
    public var losesData: Bool
    /// false for housekeeping actions that should not teach the ranker (Forget, Browse Into).
    public var countsAsPick: Bool
    /// Return shows a further list (Open With…, Search With…, a folder's Move or Copy) or goes
    /// into the item (Browse Into): the row ends in a chevron, as a menu item with a submenu does (SPEC 19).
    public var opensList: Bool
    /// Drawn dimmed beside the title only when another row of the list has the same title
    /// (a destination folder's parent: two 'Invoices' are told apart, one alone is not).
    public var distinguisher: String?
    /// The header's line while the row is selected: the whole sentence Return carries out
    /// ('Report.pdf → Move to → Invoices'). nil: the item's name, as for any row.
    public var sentence: String?
    /// Right arrow on the row: a list of its own, as a folder row browses into its contents
    /// (a destination's subfolders). nil: Right arrow moves the caret.
    public var browse: (@MainActor @Sendable (ActionContext) -> ActionOutcome)?
    /// A second line the action list draws for this row, worked out only once the row is on
    /// screen (a text transform's result). nil: the row is its title alone, as most are.
    public var detail: ActionDetail?
    /// More words the action list finds it by ("delete" for Move to Trash); the title is what
    /// is drawn. Typed text that matches the title or any of them lists the action.
    public var searchWords: [String]
    /// The action list's field is this action's input, not a filter (`ActionContext.input`):
    /// typing never hides it, and Return hands it what was typed. For a list made of it alone.
    public var takesText: Bool
    /// For an action that takes text: what the field starts with, all of it selected so typing
    /// replaces it and Return keeps it (Change… on an abbreviation starts with the current one).
    public var initialInput: String
    public var perform: @MainActor @Sendable (ActionContext) -> ActionOutcome

    public init(id: ActionID, title: String, subtitle: String = "", icon: ItemIcon = .none,
                isDefault: Bool = false, needsConfirmation: Bool = false, confirmationMessage: String? = nil,
                confirmationDetail: String? = nil, confirmationButton: String? = nil, isDestructive: Bool = false,
                losesData: Bool = false, countsAsPick: Bool = true, opensList: Bool = false, detail: ActionDetail? = nil,
                searchWords: [String] = [], takesText: Bool = false, initialInput: String = "",
                perform: @escaping @MainActor @Sendable (ActionContext) -> ActionOutcome) {
        self.searchWords = searchWords
        self.takesText = takesText
        self.initialInput = initialInput
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.isDefault = isDefault
        self.needsConfirmation = needsConfirmation
        self.confirmationMessage = confirmationMessage
        self.confirmationDetail = confirmationDetail
        self.confirmationButton = confirmationButton
        self.isDestructive = isDestructive
        self.losesData = losesData
        self.countsAsPick = countsAsPick
        self.opensList = opensList
        self.detail = detail
        self.perform = perform
    }
}

/// Supplies actions for an item. Asked each time the list is opened (and on
/// Return, to find the default), so the answer can depend on the moment:
/// `context.host.isApplicationRunning(at:)` decides whether Quit is offered,
/// `context.host.applications(toOpen:)` fills Open With.... Build the list
/// from the host only: never NSWorkspace directly, so tests stay off the real machine.
@MainActor
public protocol ActionProvider: AnyObject {
    func actions(for context: ActionContext) -> [Action]
}

/// Instant Send's send hook (SPEC 20). While the launcher holds a subject (something picked up
/// from the app in front), Return, Command-digit and a click on a result row do not run the row's
/// own default action: the launcher asks the registry's subject targets for the action that sends
/// the subject TO that row (an app opens it, a folder receives it, Claude is handed it, an engine
/// searches for it) and runs that instead. A row nobody can send to says so and runs nothing.
///
/// `subject` is the launcher's subject item (its id belongs to the module that picked it up, which
/// keeps whatever the item cannot carry, such as the files of "3 items"); `context.item` is the
/// target row. The action runs through the ordinary path: confirmation, outcome, and a pick of
/// the TARGET row when it `countsAsPick` (typing "pre" and sending to Preview teaches "pre" →
/// Preview, as opening it would).
@MainActor
public protocol SubjectTargetProvider: AnyObject {
    /// The action that sends `subject` to `context.item`, or nil when this provider cannot send it there.
    func sendAction(subject: Item, to context: ActionContext) -> Action?

    /// Which rows take `subject` as their query (an engine's own row searches selected text, Claude
    /// is handed it), so the pipeline ranks them first for a short abbreviation (SPEC 20,
    /// `PinLevel.subjectQuery`). Asked once when the subject is shown, not per keystroke: build
    /// what the test needs here and keep the returned check to a few comparisons per row. Every
    /// row it accepts must get a send action from `sendAction`, or the top row would answer
    /// "can't be sent". nil (the default) for a subject that is not a query, such as files.
    func queryTargets(for subject: Item) -> (@MainActor (Item) -> Bool)?
}

extension SubjectTargetProvider {
    public func queryTargets(for subject: Item) -> (@MainActor (Item) -> Bool)? { nil }
}

/// Actions keyed by item kind.
///
/// **What Return runs** does not depend on list order or priority: it is the
/// first action marked `isDefault`. Only if no action for the item is marked
/// does the first action of the list stand in.
///
/// **Order of the Tab list:** the default action first, then providers by
/// priority (higher first), equal priorities in registration order, each
/// provider's actions in the order it returned them; then the actions marked
/// `isDestructive` (Move to Trash, Force Quit), in that same order, after
/// everything else, so a module registered later cannot put a harmless row
/// under a destructive one. The agreed priorities: 0 for everything registered
/// for specific kinds (the default), -100 for actions registered for all kinds
/// (Forget, Ask Claude about this). A module has no reason to pass another number.
///
/// If two providers offer the same action id for an item, the earlier one in
/// that order wins and the other is dropped; if the dropped one was the
/// default, the one that replaces it is the default (the id keeps its role).
@MainActor
public final class ActionRegistry {
    private struct Entry {
        var provider: any ActionProvider
        var kinds: Set<ItemKind>?  // nil = every kind
        var priority: Int
        var order: Int
    }
    private var entries: [Entry] = []

    public init() {}

    public func register(_ provider: any ActionProvider, for kinds: [ItemKind], priority: Int = 0) {
        entries.append(Entry(provider: provider, kinds: Set(kinds), priority: priority, order: entries.count))
        sortEntries()
    }

    /// For actions that apply to anything (Forget, Copy Title).
    public func registerForAllKinds(_ provider: any ActionProvider, priority: Int = -100) {
        entries.append(Entry(provider: provider, kinds: nil, priority: priority, order: entries.count))
        sortEntries()
    }

    private func sortEntries() {
        entries.sort { ($0.priority, -$0.order) > ($1.priority, -$1.order) }
    }

    /// The Tab list: the default action first, then the rest in registry order.
    public func actions(for context: ActionContext) -> [Action] {
        var out: [Action] = []
        var indexByID: [ActionID: Int] = [:]
        let item = context.item
        for e in entries where e.kinds?.contains(item.kind) ?? true {
            for a in e.provider.actions(for: context) {
                if let i = indexByID[a.id] {
                    // A replacement of the default action is the default: Return keeps meaning that id.
                    if a.isDefault { out[i].isDefault = true }
                } else {
                    indexByID[a.id] = out.count
                    out.append(a)
                }
            }
        }
        if let i = out.firstIndex(where: \.isDefault), i > 0 {
            let d = out.remove(at: i)
            out.insert(d, at: 0)
        }
        // Destructive actions go last, keeping their order. The default stays first whatever it is.
        if out.dropFirst().contains(where: \.isDestructive) {
            let rest = out.dropFirst()
            out = [out[0]] + rest.filter { !$0.isDestructive } + rest.filter(\.isDestructive)
        }
        return out
    }

    public func actions(for item: Item, query: String, host: any ActionHost) -> [Action] {
        actions(for: ActionContext(item: item, query: query, host: host))
    }

    /// What Return runs: the action marked `isDefault`, else the first of the list.
    public func defaultAction(for context: ActionContext) -> Action? { actions(for: context).first }

    public func defaultAction(for item: Item, query: String, host: any ActionHost) -> Action? {
        defaultAction(for: ActionContext(item: item, query: query, host: host))
    }

    // MARK: Subject targets (SPEC 20)

    private var subjectTargets: [any SubjectTargetProvider] = []

    /// Adds a source of send actions (`SubjectTargetProvider`). Asked in registration order; the
    /// first that answers wins. Registration order among modules does not otherwise matter: the
    /// hook is separate from the kinds' own actions and never changes what Return does without a subject.
    public func registerSubjectTargets(_ provider: any SubjectTargetProvider) {
        subjectTargets.append(provider)
    }

    /// What Return on `context.item` does with `subject`: the first registered provider's send
    /// action, or nil when the row is not somewhere the subject can go.
    public func sendAction(subject: Item, to context: ActionContext) -> Action? {
        for p in subjectTargets {
            if let a = p.sendAction(subject: subject, to: context) { return a }
        }
        return nil
    }

    /// The rows that take `subject` as their query: those any registered provider accepts (each
    /// may know other rows: the app's engines, a test's), or nil when none has any.
    public func queryTargets(for subject: Item) -> (@MainActor (Item) -> Bool)? {
        let checks = subjectTargets.compactMap { $0.queryTargets(for: subject) }
        switch checks.count {
        case 0: return nil
        case 1: return checks[0]
        default: return { row in checks.contains { $0(row) } }
        }
    }
}

/// An action provider from a closure, for small modules and tests.
@MainActor
public final class ClosureActionProvider: ActionProvider {
    private let make: @MainActor (ActionContext) -> [Action]
    /// The closure gets the whole context (item, query, host).
    public init(context make: @escaping @MainActor (ActionContext) -> [Action]) { self.make = make }
    /// The closure gets the item and the text typed to find it.
    public init(_ make: @escaping @MainActor (Item, String) -> [Action]) { self.make = { make($0.item, $0.query) } }
    public func actions(for context: ActionContext) -> [Action] { make(context) }
}
