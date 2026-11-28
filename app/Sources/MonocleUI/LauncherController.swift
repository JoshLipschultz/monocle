import AppKit
import MonocleCore

/// The launcher's behaviour without its window: text in, rows out, keys,
/// actions, picks, timing. It owns the content view and nothing that needs a
/// screen, so tests drive it directly (`type`, `handle`, `click`) and render the
/// content view to a bitmap. `PanelController` puts it in the panel.
@MainActor
public final class LauncherController: NSObject, NSTextFieldDelegate {
    public static let searchPlaceholder = "Search"
    private static let hints = (1...9).map { "\u{2318}\($0)" }

    public let content: LauncherContentView
    public let pipeline: QueryPipeline
    public let actions: ActionRegistry
    public let icons: IconCache
    public var actionHost: any ActionHost
    public var recorder: LatencyRecorder?
    public var clock: any MonocleClock

    /// The panel hides itself (and then calls `reset`). Without a handler `reset` is called directly.
    public var onRequestHide: (() -> Void)?
    /// Asked before an action that needs confirmation runs. The panel controller
    /// installs an alert. While nothing is installed such an action is REFUSED:
    /// a host that forgets the confirmer must not trash things unasked.
    public var confirm: ((Action, Item) -> Bool)?
    /// Set by the panel around the dispatch of a REAL key-down: the event's own
    /// timestamp and when it reached the panel. Timing samples are recorded only while it is set.
    public var keyOrigin: (eventTime: Double, dispatch: Double)?

    public private(set) var state: LauncherState
    public private(set) var results: [Candidate] = []
    /// The item whose action list is open, and the result row it is on.
    public private(set) var actionItem: Item?
    private var actionRow = 0
    /// The action lists that are open, outermost first: the item's own list,
    /// then any list an action opened (`ActionOutcome.showActions`), or a notice.
    private struct ActionLevel {
        var title: String
        var actions: [Action]
        /// Where the selection was when a deeper level was opened.
        var selected = 0
    }
    private var levels: [ActionLevel] = []
    private var allActions: [Action] { levels.last?.actions ?? [] }
    /// How many action lists are stacked (0 in the results).
    public var actionDepth: Int { levels.count }
    /// Providers whose index changed while the action list was showing.
    private var pendingIndexChanges: [ProviderID] = []
    static let noticeID = ActionID(rawValue: "monocle.notice")
    /// The action list as filtered by the text typed in action mode.
    public private(set) var shownActions: [Action] = []
    private var actionEngine = MatchEngine(config: .apps)
    private var actionHits: [Hit] = []
    /// The text typed to find items (kept while the action list has the field).
    public private(set) var itemQuery = ""
    public private(set) var textChangeCount = 0

    public init(theme: Theme, visibleRows: Int, scale: CGFloat, pipeline: QueryPipeline, actions: ActionRegistry,
                icons: IconCache, actionHost: any ActionHost, recorder: LatencyRecorder? = nil,
                clock: any MonocleClock = SystemClock()) {
        self.pipeline = pipeline
        self.actions = actions
        self.icons = icons
        self.actionHost = actionHost
        self.recorder = recorder
        self.clock = clock
        state = LauncherState(visibleRows: visibleRows)
        content = LauncherContentView(theme: theme, visibleRows: visibleRows, scale: scale)
        super.init()
        content.field.delegate = self
        content.placeholderText = LauncherController.searchPlaceholder
        content.list.onClick = { [weak self] slot in self?.click(slot: slot) }
        content.list.onScroll = { [weak self] rows in self?.scroll(byRows: rows) }
        icons.setPixelSize(Int((CGFloat(theme.row.iconSize) * scale).rounded()))
        icons.onUpdate = { [weak self] in self?.iconsChanged() }
        pipeline.onAsyncUpdate = { [weak self] rows in self?.lateResults(rows) }
        // The empty query's state is in place before the first show, so the first show looks like every later one.
        reset()
    }

    public var mode: LauncherState.Mode { state.mode }
    public var selectedItem: Item? {
        results.indices.contains(state.results.selected) ? results[state.results.selected].item : nil
    }

    // MARK: Theme and settings

    public func apply(theme: Theme, scale: CGFloat) {
        icons.setPixelSize(Int((CGFloat(theme.row.iconSize) * scale).rounded()))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.apply(theme: theme, scale: scale)
        pushRows()
        CATransaction.commit()
    }

    public func setVisibleRows(_ n: Int) {
        state.setVisibleRows(n)
        content.setVisibleRows(n)
        pushRows()
    }

    // MARK: Text

    public func controlTextDidChange(_ obj: Notification) {
        textChanged(content.field.stringValue)
    }

    /// Sets the field as if typed and runs the query. For tests.
    public func type(_ text: String) {
        content.text = text
        textChanged(text)
    }

    /// `timed: false` for a change that is not a keystroke (an action replacing the query).
    private func textChanged(_ typed: String, timed: Bool = true) {
        let t0 = CACurrentMediaTime()
        textChangeCount += 1
        // The field is one line: pasted line breaks become spaces.
        var text = typed
        if text.contains(where: \.isNewline) {
            text = String(text.map { $0.isNewline ? " " : $0 })
            content.text = text
        }
        content.textDidChange()
        let signpost = Signposts.signposter.beginInterval("Keystroke")
        var engineSeconds = 0.0
        switch state.mode {
        case .results:
            itemQuery = text
            let engine = Signposts.signposter.beginInterval("Engine")
            results = pipeline.setQuery(text)
            Signposts.signposter.endInterval("Engine", engine)
            engineSeconds = CACurrentMediaTime() - t0
            state.results.reset(count: results.count)
        case .actions:
            filterActions(text)
            engineSeconds = CACurrentMediaTime() - t0
        }
        let t1 = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        let t2 = CACurrentMediaTime()
        content.displayNow()
        let t3 = CACurrentMediaTime()
        CATransaction.commit()
        CATransaction.flush()
        let t4 = CACurrentMediaTime()
        Signposts.signposter.endInterval("Keystroke", signpost)

        // Only real key presses are recorded: the interval starts at the key-down event's own timestamp.
        guard timed, let key = keyOrigin, let recorder else { return }
        recorder.record(kind: "key", ms: [
            "event_to_dispatch": (key.dispatch - key.eventTime) * 1000,
            "dispatch_to_text_change": (t0 - key.dispatch) * 1000,
            "engine": engineSeconds * 1000,
            "rows": (t2 - t1) * 1000,
            "display": (t3 - t2) * 1000,
            "commit": (t4 - t3) * 1000,
            "total": (t4 - key.eventTime) * 1000,
        ], queryLength: text.count, resultCount: state.active.count)
    }

    private func filterActions(_ text: String) {
        if text.isEmpty {
            shownActions = allActions
        } else {
            _ = actionEngine.query(text, into: &actionHits)
            shownActions = actionHits.map { allActions[$0.id] }
        }
        state.actions.reset(count: shownActions.count)
    }

    // MARK: Rows

    private func rowModels() -> [RowModel] {
        let viewport = state.active
        var out: [RowModel] = []
        out.reserveCapacity(viewport.shownRows)
        for index in viewport.visibleRange {
            let slot = index - viewport.top
            let hint = slot < LauncherController.hints.count ? LauncherController.hints[slot] : ""
            switch state.mode {
            case .results:
                let item = results[index].item
                out.append(RowModel(key: item.id.description, title: item.title, subtitle: item.subtitle, hint: hint,
                                    icon: icons.image(for: item.icon), iconIsTemplate: icons.isTemplate(item.icon)))
            case .actions:
                let action = shownActions[index]
                out.append(RowModel(key: "action:" + action.id.rawValue, title: action.title, subtitle: action.subtitle,
                                    hint: hint, icon: icons.image(for: action.icon), iconIsTemplate: icons.isTemplate(action.icon)))
            }
        }
        return out
    }

    /// Hands the visible rows to the list. Cost depends on the visible row count only.
    private func pushRows() {
        let viewport = state.active
        if viewport.isEmpty, showsNoResults {
            // Text that finds nothing says so, instead of looking like an empty field. The line is
            // drawn only: the list model stays empty, so it cannot be selected and Return, a
            // click and Command-1 do nothing on it.
            let icon = LauncherController.noResultsIcon
            content.setRows([RowModel(key: "monocle.noResults", title: LauncherController.noResultsTitle, subtitle: "", hint: "",
                                      icon: icons.image(for: icon), iconIsTemplate: icons.isTemplate(icon))],
                            selectedSlot: nil, indicator: nil)
        } else {
            content.setRows(rowModels(), selectedSlot: viewport.isEmpty ? nil : viewport.slot(for: viewport.selected),
                            indicator: viewport.indicator)
        }
        if state.mode == .results { pipeline.selectedIndex = state.results.selected }
    }

    public static let noResultsTitle = "No Results"
    static let noResultsSymbol = "magnifyingglass"
    /// The line's icon, for the app to render ahead of the first text that finds nothing.
    public static let noResultsIcon = ItemIcon.symbol(noResultsSymbol)

    /// Something was typed (to find an item, or to filter an action list) and nothing matches.
    /// A keyword with nothing after it yet ("=") is not a search that failed.
    public var showsNoResults: Bool {
        guard state.active.isEmpty else { return false }
        guard state.mode == .results else { return content.text.contains { !$0.isWhitespace } }
        if pipeline.query.keyword != nil, pipeline.query.text.isEmpty { return false }
        return itemQuery.contains { !$0.isWhitespace }
    }

    private func redraw(recordAs kind: String? = nil) {
        let t0 = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        content.displayNow()
        CATransaction.commit()
        CATransaction.flush()
        if let kind, let key = keyOrigin, let recorder {
            recorder.record(kind: kind, ms: ["event_to_dispatch": (key.dispatch - key.eventTime) * 1000,
                                             "update": (CACurrentMediaTime() - t0) * 1000,
                                             "total": (CACurrentMediaTime() - key.eventTime) * 1000])
        }
    }

    private func iconsChanged() {
        guard !state.active.isEmpty || showsNoResults else { return }
        redraw()
    }

    /// Streamed results arrived: rows at or above the selection have not moved (the pipeline guarantees it).
    private func lateResults(_ rows: [Candidate]) {
        results = rows
        state.results.setCount(rows.count)
        if state.mode == .results { redraw() }
    }

    /// A provider's index changed (`ProviderHost.indexDidChange`); nil means
    /// "some provider". The selected row and the rows above it stay where they
    /// are (the pipeline's rule for late rows), so Return still acts on the row
    /// the user chose and the list does not jump back to the top.
    public func indexChanged(_ provider: ProviderID? = nil) {
        let changed = provider.map { [$0] } ?? pipeline.providers.map(\.id)
        guard state.mode == .results else {
            // The action list is showing: the results are brought up to date when it closes.
            for id in changed where !pendingIndexChanges.contains(id) { pendingIndexChanges.append(id) }
            return
        }
        applyIndexChanges(changed)
        redraw()
    }

    private func applyIndexChanges(_ providers: [ProviderID]) {
        for id in providers {
            pipeline.selectedIndex = state.results.selected
            results = pipeline.refresh(changed: id)
            state.results.setCount(results.count)
            if pipeline.selectedIndex != state.results.selected { state.results.select(pipeline.selectedIndex) }
        }
    }

    /// Runs the item query again without it counting as a keystroke, and puts
    /// the selection back on `id` if that item is still among the results.
    private func requery(keeping id: ItemID?) {
        results = pipeline.setQuery(itemQuery)
        state.results.reset(count: results.count)
        if let id, let i = results.firstIndex(where: { $0.item.id == id }) { state.results.select(i) }
        redraw()
    }

    // MARK: Keys

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let key = LauncherController.key(for: commandSelector) else { return false }
        handle(key)
        return true
    }

    /// Key-binding selectors the launcher takes over from the field editor. Tab
    /// and Shift-Tab are among them: left to the field they would select the
    /// whole query and the next character would replace it.
    public static func key(for selector: Selector) -> LauncherKey? {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): return .up
        case #selector(NSResponder.moveDown(_:)): return .down
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): return .pageUp
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): return .pageDown
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)), #selector(NSResponder.moveToBeginningOfDocument(_:)): return .home
        case #selector(NSResponder.scrollToEndOfDocument(_:)), #selector(NSResponder.moveToEndOfDocument(_:)): return .end
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): return .returnKey
        case #selector(NSResponder.insertTab(_:)): return .tab
        case #selector(NSResponder.insertBacktab(_:)): return .backTab
        case #selector(NSResponder.cancelOperation(_:)): return .escape
        default: return nil
        }
    }

    /// Command-1 ... Command-9 from a key event's flags and characters. Only the
    /// four chord modifiers count, so Caps Lock and the numeric keypad do not get in the way.
    public static func commandDigit(modifiers: NSEvent.ModifierFlags, characters: String?) -> Int? {
        guard modifiers.intersection([.command, .option, .control, .shift]) == .command,
              let chars = characters, chars.count == 1, let digit = Int(chars), (1...9).contains(digit) else { return nil }
        return digit
    }

    public func handle(_ key: LauncherKey) {
        switch state.handle(key) {
        case .none: break
        case .redraw: redraw(recordAs: "select")
        case .runDefault(let row): runDefault(row: row)
        case .openActions(let row): openActions(row: row)
        case .runAction(let index): runAction(index: index)
        case .closeActions: closeActions()
        case .hide: requestHide()
        }
    }

    /// A click on a visible row: select it and run it, like Return.
    public func click(slot: Int) {
        guard let index = state.active.index(forSlot: slot) else { return }
        state.active.selectVisible(index)
        handle(.returnKey)
    }

    public func scroll(byRows rows: Int) {
        if state.active.scroll(byRows: rows) { redraw() }
    }

    // MARK: Actions

    private func context(for item: Item) -> ActionContext {
        ActionContext(item: item, query: itemQuery, host: actionHost)
    }

    private func runDefault(row: Int) {
        guard results.indices.contains(row) else { return }
        let item = results[row].item
        guard let action = actions.defaultAction(for: context(for: item)) else { return }
        actionRow = row
        run(action, on: item, position: row)
    }

    private func openActions(row: Int) {
        guard results.indices.contains(row) else { return }
        let item = results[row].item
        let list = actions.actions(for: context(for: item))
        guard !list.isEmpty else { return }
        actionItem = item
        actionRow = row
        levels = []
        push(ActionLevel(title: "Actions for \(item.title)", actions: list))
    }

    /// Shows one more action list on top of what is showing.
    private func push(_ level: ActionLevel) {
        if !levels.isEmpty { levels[levels.count - 1].selected = state.actions.selected }
        levels.append(level)
        showTopLevel(selecting: 0)
    }

    private func showTopLevel(selecting index: Int) {
        guard let level = levels.last else { return }
        shownActions = level.actions
        actionEngine.build(names: level.actions.map(\.title))
        state.enterActions(count: level.actions.count)
        if index > 0 { state.actions.select(index) }
        content.text = ""
        content.placeholderText = level.title
        redraw()
    }

    private func runAction(index: Int) {
        guard shownActions.indices.contains(index), let item = actionItem else { return }
        let action = shownActions[index]
        if action.id == LauncherController.noticeID { closeActions(); return }
        run(action, on: item, position: actionRow)
    }

    /// One level back (Escape, Shift-Tab): from a list an action opened to the
    /// list before it, and from the item's own list to the results exactly as
    /// they were (same text, same selection, same scroll position).
    private func closeActions() {
        guard state.mode == .actions else { return }
        if levels.count > 1 {
            levels.removeLast()
            showTopLevel(selecting: levels[levels.count - 1].selected)
        } else {
            leaveActions()
            redraw()
        }
    }

    /// Back to the results without drawing. Index changes that arrived meanwhile are applied.
    private func leaveActions() {
        guard state.mode == .actions else { return }
        state.leaveActions()
        actionItem = nil
        levels = []
        shownActions = []
        content.text = itemQuery
        content.placeholderText = LauncherController.searchPlaceholder
        if !pendingIndexChanges.isEmpty {
            let changed = pendingIndexChanges
            pendingIndexChanges = []
            applyIndexChanges(changed)
        }
    }

    private func run(_ action: Action, on item: Item, position: Int) {
        if action.needsConfirmation {
            guard let confirm else {
                Log.line("action \(action.id.rawValue) needs confirmation and no confirmer is installed: not run")
                return
            }
            guard confirm(action, item) else { return }
        }
        let outcome = action.perform(context(for: item))
        switch outcome {
        case .showActions, .failed:
            break  // nothing was done to the item yet
        case .dismiss, .keepOpen, .setQuery:
            // The pick is reported with the ITEM query, also when the action came from the Tab list.
            if action.countsAsPick {
                pipeline.recordPick(item: item, position: position, actionID: action.id, queryText: itemQuery, date: clock.now())
            }
        }
        switch outcome {
        case .dismiss:
            requestHide()
        case .keepOpen:
            leaveActions()
            // What was learned or forgotten may change the order; the selection stays on the item.
            requery(keeping: item.id)
        case .setQuery(let text):
            leaveActions()
            content.text = text
            textChanged(text, timed: false)
        case .showActions(let title, let list):
            guard !list.isEmpty else { return }
            if state.mode == .results { actionItem = item; actionRow = position; levels = [] }
            push(ActionLevel(title: title, actions: list))
        case .failed(let message):
            if state.mode == .results { actionItem = item; actionRow = position; levels = [] }
            let notice = Action(id: LauncherController.noticeID, title: message, subtitle: "Return or Escape goes back",
                                icon: .symbol("exclamationmark.triangle"), countsAsPick: false) { _ in .keepOpen }
            push(ActionLevel(title: action.title, actions: [notice]))
        }
    }

    // MARK: Show, hide and reset

    /// The panel was just put on screen. Providers that depend on the state of the machine
    /// (running apps, mounted disks) take it as the cue to look again, in the background.
    public func launcherDidShow() {
        pipeline.launcherDidShow()
    }

    private func requestHide() {
        if let onRequestHide { onRequestHide() } else { reset() }
    }

    /// Back to the empty state, done at hide time so the next show has nothing to compute.
    public func reset() {
        state.resetAll()
        actionItem = nil
        levels = []
        pendingIndexChanges = []
        shownActions = []
        itemQuery = ""
        content.text = ""
        content.placeholderText = LauncherController.searchPlaceholder
        results = pipeline.setQuery("")
        state.results.reset(count: results.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        CATransaction.commit()
    }
}
