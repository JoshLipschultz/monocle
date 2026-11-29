/// Keys the launcher understands, already separated from text input.
public enum LauncherKey: Equatable, Sendable {
    case up, down, pageUp, pageDown, home, end
    case returnKey
    case tab, backTab
    case escape
    /// Command-1 ... Command-9: the visible row in that position.
    case commandDigit(Int)
    /// Backspace with nothing in the field to delete (no text, no selection). Inside a search
    /// scope it removes the scope's token; anywhere else it does nothing.
    case deleteBackwardInEmptyField
}

/// What the controller must do after a key. The reducer has already updated selection and scrolling.
public enum LauncherEffect: Equatable, Sendable {
    case none
    /// Selection or scroll position changed: redraw the list.
    case redraw
    /// Run the default action on this result row (Return, Command-digit).
    case runDefault(row: Int)
    /// Open the action list for this result row (Tab).
    case openActions(row: Int)
    /// Run this entry of the action list.
    case runAction(index: Int)
    /// Leave the action list, back to the results (Shift-Tab, Escape).
    case closeActions
    /// Leave every action list at once, back to the results as they were (Tab, which toggles).
    case backToResults
    /// Hide the panel (Escape on the results).
    case hide
    /// Leave the search scope, back to ordinary text (Escape in a scope; `byBackspace`: Backspace
    /// in its empty field). The reducer has already cleared `scope`.
    case leaveScope(byBackspace: Bool)
}

/// The launcher's navigation state and key handling as a pure reducer, so Tab,
/// Shift-Tab, Escape-twice, paging and Command-digit on a scrolled list are
/// tested without a window. The controller owns the text and the items; this
/// owns where the selection is, which list is showing and which search scope is active.
///
/// A search scope (SPEC 16) is a state of the results, not a third list: the field holds only
/// the query, one provider answers, and Escape and Backspace leave the scope before anything
/// else happens. Escape goes back one level at a time: from an action list to the results,
/// from a scope to ordinary text, and only then hides the panel.
public struct LauncherState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case results, actions }

    public private(set) var mode = Mode.results
    /// The active search scope, or nil. Kept while an action list is open on a scoped row.
    public private(set) var scope: SearchScope?
    public var results: ListViewport
    public var actions: ListViewport

    public init(visibleRows: Int) {
        results = ListViewport(visibleRows: visibleRows)
        actions = ListViewport(visibleRows: visibleRows)
    }

    /// The list on screen.
    public var active: ListViewport {
        get { mode == .results ? results : actions }
        set { if mode == .results { results = newValue } else { actions = newValue } }
    }

    public mutating func setVisibleRows(_ n: Int) {
        results.setVisibleRows(n)
        actions.setVisibleRows(n)
    }

    /// The controller calls this once it has actions to show for the row Tab was pressed on.
    public mutating func enterActions(count: Int) {
        mode = .actions
        actions.reset(count: count)
    }

    /// Back to the results with their selection and scroll position as they were.
    public mutating func leaveActions() {
        mode = .results
        actions.reset(count: 0)
    }

    /// Enters a search scope. The controller puts the scope's query in the field and runs it.
    public mutating func enterScope(_ scope: SearchScope) {
        self.scope = scope
    }

    /// Leaves the search scope (the controller decides what the field then holds).
    public mutating func leaveScope() {
        scope = nil
    }

    /// Hidden or reset: results mode, no scope, nothing selected below the top.
    public mutating func resetAll() {
        mode = .results
        scope = nil
        results.reset(count: 0)
        actions.reset(count: 0)
    }

    public mutating func handle(_ key: LauncherKey) -> LauncherEffect {
        switch key {
        case .up: return active.move(by: -1) ? .redraw : .none
        case .down: return active.move(by: 1) ? .redraw : .none
        case .pageUp: return active.page(by: -1) ? .redraw : .none
        case .pageDown: return active.page(by: 1) ? .redraw : .none
        case .home: return active.moveToStart() ? .redraw : .none
        case .end: return active.moveToEnd() ? .redraw : .none
        case .returnKey:
            guard !active.isEmpty, active.hasSelection else { return .none }
            return mode == .results ? .runDefault(row: results.selected) : .runAction(index: actions.selected)
        case .commandDigit(let n):
            guard (1...9).contains(n), let index = active.index(forSlot: n - 1) else { return .none }
            active.selectVisible(index)
            return mode == .results ? .runDefault(row: index) : .runAction(index: index)
        case .tab:
            // Tab toggles: on a result it opens the actions, in the actions it goes back (SPEC 23).
            if mode == .actions { return .backToResults }
            guard mode == .results, !results.isEmpty, results.hasSelection else { return .none }
            return .openActions(row: results.selected)
        case .backTab:
            return mode == .actions ? .closeActions : .none
        case .escape:
            if mode == .actions { return .closeActions }
            if scope != nil {
                scope = nil
                return .leaveScope(byBackspace: false)
            }
            return .hide
        case .deleteBackwardInEmptyField:
            // Only in the results: in an action list the field filters the actions.
            guard mode == .results, scope != nil else { return .none }
            scope = nil
            return .leaveScope(byBackspace: true)
        }
    }
}
