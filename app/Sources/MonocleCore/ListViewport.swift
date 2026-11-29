/// The scrolling window over a result list: a fixed number of visible rows over
/// up to 50 results (SPEC 13). Pure values, no views.
///
/// Rules: the selection never wraps; when it moves, the window scrolls just
/// enough to keep one more row visible beyond it in the direction of travel
/// (one row of context) unless it is the first or last row; the mouse wheel
/// moves the window and drags the selection along so that the selected row is
/// always one of the visible ones (Return never acts on a row that is off screen).
public struct ListViewport: Equatable, Sendable {
    public private(set) var count = 0
    public private(set) var visibleRows: Int
    public private(set) var selected = 0
    /// Index of the first visible row.
    public private(set) var top = 0
    /// A row is selected. False for a list shown with nothing selected yet (the recent items on
    /// the empty field, SPEC 24): Return and Tab then do nothing, Down selects the first row, and
    /// `selected` is 0 only as the place the selection will start from.
    public private(set) var hasSelection = true

    public init(visibleRows: Int) { self.visibleRows = max(1, visibleRows) }

    /// Rows actually on screen.
    public var shownRows: Int { min(count, visibleRows) }
    public var visibleRange: Range<Int> { top..<(top + shownRows) }
    public var maxTop: Int { max(0, count - visibleRows) }
    /// True when there are more results than fit: the position indicator shows.
    public var needsIndicator: Bool { count > visibleRows }
    public var isEmpty: Bool { count == 0 }

    /// The indicator's thumb as fractions of the track: where it starts and how long it is.
    public var indicator: (start: Double, length: Double)? {
        guard needsIndicator else { return nil }
        return (Double(top) / Double(count), Double(visibleRows) / Double(count))
    }

    /// The result index shown in a visible slot (0 = top row on screen), or nil for an empty slot.
    public func index(forSlot slot: Int) -> Int? {
        guard slot >= 0, slot < shownRows else { return nil }
        return top + slot
    }

    /// The slot a result index is shown in, or nil when it is scrolled out.
    public func slot(for index: Int) -> Int? { visibleRange.contains(index) ? index - top : nil }

    /// A new result list: selection and window go back to the top.
    public mutating func reset(count: Int) {
        self.count = max(0, count)
        selected = 0
        top = 0
        hasSelection = true
    }

    /// A new list at its top with nothing selected (`hasSelection` false) until a key, a click
    /// or the pointer picks a row.
    public mutating func resetUnselected(count: Int) {
        reset(count: count)
        hasSelection = false
    }

    /// The list grew or shrank under the user (late results): keep the selection and window where they are if possible.
    public mutating func setCount(_ n: Int) {
        count = max(0, n)
        selected = min(selected, max(0, count - 1))
        top = min(top, maxTop)
        if selected < top { top = selected }
        if selected >= top + visibleRows { top = selected - visibleRows + 1 }
    }

    public mutating func setVisibleRows(_ n: Int) {
        visibleRows = max(1, n)
        top = min(top, maxTop)
        reveal()
    }

    /// Scrolls the least amount that shows the selection with one row of context.
    private mutating func reveal() {
        guard count > 0 else { top = 0; return }
        let context = visibleRows >= 3 ? 1 : 0
        let above = selected == 0 ? 0 : context
        let below = selected == count - 1 ? 0 : context
        if selected - above < top { top = selected - above }
        if selected + below > top + visibleRows - 1 { top = selected + below - visibleRows + 1 }
        top = min(max(0, top), maxTop)
    }

    /// Moves the selection to `index` (clamped). Returns true if selection or window changed.
    @discardableResult
    public mutating func select(_ index: Int) -> Bool {
        guard count > 0 else { return false }
        let before = (selected, top, hasSelection)
        selected = min(max(0, index), count - 1)
        hasSelection = true
        reveal()
        return before != (selected, top, hasSelection)
    }

    /// Selects a row that is on screen without scrolling (a click, Command-digit). Falls back to `select` otherwise.
    @discardableResult
    public mutating func selectVisible(_ index: Int) -> Bool {
        guard visibleRange.contains(index) else { return select(index) }
        let changed = selected != index || !hasSelection
        selected = index
        hasSelection = true
        return changed
    }

    /// Up/Down. No wrap: Down on the last row does nothing.
    @discardableResult
    /// Without a selection, Down selects the first row and Up does nothing.
    public mutating func move(by delta: Int) -> Bool {
        guard hasSelection else { return delta > 0 ? select(0) : false }
        return select(selected + delta)
    }

    /// Page Up/Down: one window less one row, so a row carries over.
    @discardableResult
    public mutating func page(by pages: Int) -> Bool {
        guard hasSelection else { return pages > 0 ? select(0) : false }
        return select(selected + pages * max(1, visibleRows - 1))
    }

    @discardableResult public mutating func moveToStart() -> Bool { select(0) }
    @discardableResult public mutating func moveToEnd() -> Bool { select(count - 1) }

    /// Mouse wheel or trackpad: moves the window by whole rows and keeps the selection inside it.
    @discardableResult
    public mutating func scroll(byRows rows: Int) -> Bool {
        guard count > 0 else { return false }
        let before = (selected, top)
        top = min(max(0, top + rows), maxTop)
        if selected < top { selected = top }
        if selected > top + visibleRows - 1 { selected = top + visibleRows - 1 }
        return before != (selected, top)
    }
}
