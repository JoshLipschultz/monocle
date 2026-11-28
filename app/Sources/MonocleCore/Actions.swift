import Foundation

public struct ActionID: Hashable, Codable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let open: ActionID = "open"
    public static let showInFinder: ActionID = "showInFinder"
    public static let forget: ActionID = "forget"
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
    /// Show the Quick Look preview.
    func quickLook(_ url: URL)
    /// Move to the Trash. Returns false if it could not be moved. The launcher has
    /// already asked the user when the action says `needsConfirmation`.
    @discardableResult func moveToTrash(_ url: URL) -> Bool
    /// Whether the application bundle at this URL is running now (Quit shows only then).
    func isApplicationRunning(at url: URL) -> Bool
    /// Ask the running application to quit, as its Quit menu item would.
    func quitApplication(at url: URL)
    /// Finder's Get Info window.
    func showInfo(_ url: URL)
    /// The ranker in use, for actions such as Forget.
    var ranker: any Ranker { get }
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
        case trash(URL)
        case quit(URL)
        case showInfo(URL)
    }
    public var effects: [Effect] = []
    public var ranker: any Ranker
    /// What `isApplicationRunning(at:)` answers.
    public var runningApplications: Set<URL> = []
    /// What `moveToTrash` returns.
    public var trashSucceeds = true

    public init(ranker: any Ranker = PassthroughRanker()) { self.ranker = ranker }

    public func open(_ url: URL) { effects.append(.open(url)) }
    public func open(_ url: URL, withApplicationAt appURL: URL) { effects.append(.openWith(url, application: appURL)) }
    public func openURL(_ url: URL) { effects.append(.openURL(url)) }
    public func reveal(_ url: URL) { effects.append(.reveal(url)) }
    public func copyToPasteboard(_ string: String) { effects.append(.copy(string)) }
    public func copyFile(_ url: URL) { effects.append(.copyFile(url)) }
    public func quickLook(_ url: URL) { effects.append(.quickLook(url)) }
    @discardableResult public func moveToTrash(_ url: URL) -> Bool { effects.append(.trash(url)); return trashSucceeds }
    public func isApplicationRunning(at url: URL) -> Bool { runningApplications.contains(url) }
    public func quitApplication(at url: URL) { effects.append(.quit(url)) }
    public func showInfo(_ url: URL) { effects.append(.showInfo(url)) }
}

/// What the launcher does after an action ran.
public enum ActionOutcome: Sendable, Equatable {
    /// Hide the panel (the usual case).
    case dismiss
    /// Stay open and go back to the results.
    case keepOpen
    /// Stay open and put this text in the search field (Browse Into, keyword hand-off).
    case setQuery(String)
}

public struct ActionContext {
    public let item: Item
    /// The text typed to find the item.
    public let query: String
    public let host: any ActionHost
    public init(item: Item, query: String, host: any ActionHost) {
        self.item = item
        self.query = query
        self.host = host
    }
}

/// One entry of the action list. Return runs the first action for the item's
/// kind; Tab lists them all (SPEC 4).
public struct Action: Identifiable, Sendable {
    public var id: ActionID
    public var title: String
    public var subtitle: String
    public var icon: ItemIcon
    /// The launcher asks before running it (Move to Trash).
    public var needsConfirmation: Bool
    /// false for housekeeping actions that should not teach the ranker (Forget).
    public var countsAsPick: Bool
    public var perform: @MainActor @Sendable (ActionContext) -> ActionOutcome

    public init(id: ActionID, title: String, subtitle: String = "", icon: ItemIcon = .none,
                needsConfirmation: Bool = false, countsAsPick: Bool = true,
                perform: @escaping @MainActor @Sendable (ActionContext) -> ActionOutcome) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.needsConfirmation = needsConfirmation
        self.countsAsPick = countsAsPick
        self.perform = perform
    }
}

/// Supplies actions for an item. Asked each time the list is opened, so the
/// answer can depend on the moment (Quit only while the app runs).
@MainActor
public protocol ActionProvider: AnyObject {
    func actions(for item: Item, query: String) -> [Action]
}

/// Actions keyed by item kind. Providers with a higher priority come first;
/// equal priorities keep registration order. If two providers offer the same
/// action id for an item, the earlier one wins.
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

    public func actions(for item: Item, query: String) -> [Action] {
        var out: [Action] = []
        var seen = Set<ActionID>()
        for e in entries where e.kinds?.contains(item.kind) ?? true {
            for a in e.provider.actions(for: item, query: query) where seen.insert(a.id).inserted {
                out.append(a)
            }
        }
        return out
    }

    /// What Return runs.
    public func defaultAction(for item: Item, query: String) -> Action? {
        actions(for: item, query: query).first
    }
}

/// An action provider from a closure, for small modules and tests.
@MainActor
public final class ClosureActionProvider: ActionProvider {
    private let make: @MainActor (Item, String) -> [Action]
    public init(_ make: @escaping @MainActor (Item, String) -> [Action]) { self.make = make }
    public func actions(for item: Item, query: String) -> [Action] { make(item, query) }
}
