/// Keys the launcher understands, already separated from text input.
public enum LauncherKey: Equatable, Sendable {
    case up, down, pageUp, pageDown, home, end
    case returnKey
    case tab, backTab
    case escape
    /// Command-1 ... Command-9: the visible row in that position.
    case commandDigit(Int)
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
    /// Hide the panel (Escape on the results).
    case hide
}

/// The launcher's navigation state and key handling as a pure reducer, so Tab,
/// Shift-Tab, Escape-twice, paging and Command-digit on a scrolled list are
/// tested without a window. The controller owns the text and the items; this
/// owns where the selection is and which list is showing.
public struct LauncherState: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case results, actions }

    public private(set) var mode = Mode.results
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

    /// Hidden or reset: results mode, nothing selected below the top.
    public mutating func resetAll() {
        mode = .results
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
            guard !active.isEmpty else { return .none }
            return mode == .results ? .runDefault(row: results.selected) : .runAction(index: actions.selected)
        case .commandDigit(let n):
            guard (1...9).contains(n), let index = active.index(forSlot: n - 1) else { return .none }
            active.selectVisible(index)
            return mode == .results ? .runDefault(row: index) : .runAction(index: index)
        case .tab:
            guard mode == .results, !results.isEmpty else { return .none }
            return .openActions(row: results.selected)
        case .backTab:
            return mode == .actions ? .closeActions : .none
        case .escape:
            return mode == .actions ? .closeActions : .hide
        }
    }
}
