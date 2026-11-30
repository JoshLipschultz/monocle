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
    /// What Instant Send picked up (SPEC 20), or nil: the header shows it with a "Send" badge,
    /// Tab lists its actions, typing searches for where to send it, and Escape drops it before
    /// it hides the panel. Never kept after the panel closes (`reset`).
    public private(set) var subject: LauncherSubject?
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
        /// Opened by Right arrow on a row (`Action.browse`): Left arrow goes back out of it.
        var browsed = false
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
    /// The action each slot of `actionEngine` names: its title first, then its search words.
    private var actionSlotOwner: [Int] = []
    /// The text typed to find items (kept while the action list has the field).
    public private(set) var itemQuery = ""
    public private(set) var textChangeCount = 0
    /// Ask mode (SPEC 15, 21). ASK HOOK: all of its logic is in AskMode.swift and AskPanelView.swift.
    public private(set) lazy var ask = AskMode(launcher: self)

    // MARK: Search scope (SPEC 16)

    /// The keyword as typed when the scope was entered by typing it ("ebay"); nil when Tab
    /// entered it. Backspace in the empty field puts it back (without its space).
    private var scopeTypedWord: String?
    /// After Backspace took a typed token away, the same keyword does not enter again while it
    /// is still the field's first word: "so" ⌫ space types "so " as text, so a phrase that
    /// starts with a scope keyword can still be typed. Any other first word ("wa" after "w")
    /// ends it, and text an action puts in the field is never held back.
    private var suppressedScopeWord: String?

    /// The text the item was found with, as providers and the ranker saw it: inside a scope,
    /// the keyword, a space and the query ("ebay lego"), so actions and learning see the same
    /// text as when "ebay lego" is typed without a token.
    public var effectiveQuery: String { state.scope.map { $0.raw(for: itemQuery) } ?? itemQuery }

    // MARK: Text that finds nothing (yet)

    /// How long text that finds nothing must stand before the list says "No Results".
    /// While somebody types towards something ("42" on the way to "42*2", "100 usd in" on the
    /// way to a conversion) most keystrokes find nothing; saying so on each of them made the
    /// line flash in and out under the typing. It is the settled state that is announced.
    /// 0 draws the line at once.
    public static let standardSettleDelay: TimeInterval = 0.35
    public var settleDelay: TimeInterval
    /// Runs `work` on the main actor after a delay and returns a way to call it off. The app's
    /// is a main-queue timer; a test passes its own and fires it by hand.
    public var scheduleSettle: (TimeInterval, @escaping @MainActor () -> Void) -> (@MainActor () -> Void) = LauncherController.mainQueueTimer
    private var cancelSettle: (@MainActor () -> Void)?

    /// A main-queue timer that can be called off: the default of the controller's schedulers.
    nonisolated public static func mainQueueTimer(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    // MARK: Notices (SPEC 24)

    /// An action's notice while it shows (`ActionOutcome.notice`), with what its fix or undo runs on.
    private struct NoticeState {
        var notice: ActionNotice
        /// The item the action ran on, and its result row: the fix and the undo run there.
        var item: Item
        var position: Int
        /// How many action lists are stacked while its own row shows; 0 for a success without
        /// an undo, which has no row and shows over the results.
        var depth: Int
        /// When the undo stops being offered (`clock`).
        var undoDeadline: Date?
        /// Which run of an action showed it (`noticeSerial`): a later report from that action's
        /// background work (`ActionContext.updateNotice`) replaces only its own notice.
        var serial = 0
    }
    private var noticeState: NoticeState?
    /// Counts the actions run, so each one's later reports find its own notice.
    private var noticeSerial = 0
    /// A failure reported by background work after its notice had gone (typed over, the panel
    /// hidden): shown the next time the panel shows, so a failed copy is never only in the log.
    private var missedFailure: (notice: ActionNotice, title: String, item: Item, position: Int)?
    /// The notice showing now, or nil.
    public var notice: ActionNotice? { noticeState?.notice }
    /// Takes the undo row away when its time is up. A test passes its own and fires it by hand.
    public var scheduleUndoExpiry: (TimeInterval, @escaping @MainActor () -> Void) -> (@MainActor () -> Void) = LauncherController.mainQueueTimer
    private var cancelUndoExpiry: (@MainActor () -> Void)?
    // MARK: Recent items (SPEC 24, "empty-state-recents")

    /// Settings > General > Show recent items when nothing is typed. Off until the app sets the
    /// user's choice, so a launcher made without settings shows today's empty field.
    public var showsRecentItems = false {
        didSet {
            guard showsRecentItems != oldValue else { return }
            if !showsRecentItems { recents = [] }
            if itemQuery.isEmpty, state.mode == .results, !keepsInput { resetToEmpty() }
        }
    }
    public static let recentLimit = 6
    /// The rows of the recent items, made at hide time so a show draws them with no work.
    private var recents: [Candidate] = []
    /// The results are the recent items (the empty field, nothing selected until a key picks one).
    public private(set) var showsRecents = false
    /// The header's line over the recent items.
    public static let recentsTitle = "Recent"

    /// The recent items as rows, from the ranker's use and the providers' current rows.
    private func makeRecents() -> [Candidate] {
        guard showsRecentItems else { return [] }
        return pipeline.recentItems(limit: LauncherController.recentLimit).map { Candidate(item: $0, score: 0) }
    }

    /// The recent items are made again where they are, or would be, showing: the empty field in
    /// the results, listing them with no row picked or listing nothing. For when what they are made from changes outside a
    /// query: a provider's index (a file's row exists only once the index has it), the store of
    /// what was used loading. Never on a keystroke.
    private func remakeRecentsIfIdle() {
        guard showsRecentItems, itemQuery.isEmpty, state.mode == .results, state.scope == nil, subject == nil,
              !ask.isActive, showsRecents ? !state.results.hasSelection : results.isEmpty else { return }
        recents = makeRecents()
        if showsRecents {
            results = []                        // the old recent items, not anything the field found
            state.results.reset(count: 0)
        }
        showRecentsIfDue()
    }

    /// What the recent items are made from may have changed outside the launcher: the app calls
    /// it once the modules' stores have loaded at launch, after the first recent items were made
    /// from nothing.
    public func refreshRecentItems() {
        remakeRecentsIfIdle()
        redraw()
    }

    /// The empty field in the results with nothing found and nothing held: the recent items show
    /// instead, with no row selected. Otherwise whatever the query found stays.
    private func showRecentsIfDue() {
        showsRecents = false
        guard showsRecentItems, !recents.isEmpty, results.isEmpty, subject == nil, state.mode == .results,
              state.scope == nil, itemQuery.isEmpty, !ask.isActive else { return }
        results = recents
        state.results.resetUnselected(count: results.count)
        showsRecents = true
    }

    // MARK: Kept input and recall (SPEC 24, "retain-last-input")

    /// How long what was typed is kept after the panel hides (Settings > General > Keep what you
    /// typed). `.never` until the app sets the user's choice, so a launcher made without settings
    /// hides to the empty state as it always did.
    public var keepInput: KeepInputSetting = .never {
        didSet {
            // Changed while input is kept (Settings is open, the panel hidden): the new choice
            // applies to what is kept now, counted from the hide.
            guard keepsInput, keepInput != oldValue, let keptSince else { return }
            if keepInput == .never { resetToEmpty() } else { armKeptInputExpiry(hiddenAt: keptSince) }
        }
    }
    /// Ends kept input once its time is up while the panel is hidden. The app's runs on the wall
    /// clock, so the time asleep counts; a test passes its own and fires it by hand.
    public var scheduleKeptInputExpiry: (TimeInterval, @escaping @MainActor () -> Void) -> (@MainActor () -> Void) = LauncherController.wallClockTimer
    /// The panel is hidden with the last input still in place, until `keptUntil` (nil: for ever).
    private var keepsInput = false
    private var keptUntil: Date?
    /// When the panel hid with the input kept, so a change of `keepInput` counts from there.
    private var keptSince: Date?
    private var cancelKeptInputExpiry: (@MainActor () -> Void)?
    /// The panel came back with the kept input, all of it selected so typing replaces it; until
    /// the next text change.
    public private(set) var showsKeptInput = false

    /// The texts Return or a pick came from, newest first, at most `historyLimit`. In memory
    /// only: never written anywhere.
    public private(set) var history: [String] = []
    public static let historyLimit = 10
    /// Which entry of `history` Up arrow put in the field; nil once anything else changes the text.
    private var historyIndex: Int?

    /// The results as they were when Tab on an engine or fallback row entered its scope: Tab
    /// again, before anything is typed there, goes back to them (SPEC 23, Tab toggles).
    private struct ScopeReturn {
        var text: String
        var scope: SearchScope?
        var viewport: ListViewport
        var selectedID: ItemID?
    }
    private var tabScopeReturn: ScopeReturn?

    /// A main-queue timer on the wall clock (time asleep counts) that can be called off.
    nonisolated public static func wallClockTimer(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    /// Which list `pushRows` last drew: the mode and the depth of nested action lists.
    private var shownList: (LauncherState.Mode, Int) = (.results, 0)
    /// The text in the field has stood for `settleDelay` without finding anything.
    private var settled = false
    /// The rows that were on screen before a keystroke whose result set is not known yet (a
    /// provider is still streaming and nothing has answered synchronously). They stay drawn,
    /// without a selection, until the first rows arrive, the streams end or the delay passes:
    /// a provider that answers only by stream no longer empties the list on every key. They
    /// are a picture only: the list model is empty, so Return, a click and Command-digit do
    /// nothing on them (they belong to the previous text).
    private var heldRows: [RowModel]?
    /// What was last drawn as real result rows.
    private var lastResultRows: [RowModel] = []
    /// The rows of the previous text are still on screen while the new answer is awaited.
    public var isHoldingPreviousRows: Bool { heldRows != nil && state.mode == .results && results.isEmpty }
    /// The "No Results" line is on screen (`showsNoResults` says only that it is due).
    public var isNoResultsLineShown: Bool { state.active.isEmpty && noResultsLineIsDue }

    public init(theme: Theme, visibleRows: Int, scale: CGFloat, pipeline: QueryPipeline, actions: ActionRegistry,
                icons: IconCache, actionHost: any ActionHost, recorder: LatencyRecorder? = nil,
                clock: any MonocleClock = SystemClock(), settleDelay: TimeInterval = LauncherController.standardSettleDelay) {
        self.settleDelay = settleDelay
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
        content.list.onHover = { [weak self] slot in self?.hover(slot: slot) }
        content.idleIcon = LauncherController.appIcon(pixels: Int((CGFloat(theme.header.iconSize) * scale).rounded()))
        icons.setPixelSize(Int((CGFloat(theme.row.iconSize) * scale).rounded()))
        icons.setHeaderPixelSize(Int((CGFloat(theme.header.iconSize) * scale).rounded()))
        icons.onUpdate = { [weak self] in self?.iconsChanged() }
        pipeline.onAsyncUpdate = { [weak self] rows in self?.lateResults(rows) }
        pipeline.onStreamsFinished = { [weak self] in self?.streamsFinished() }
        // The empty query's state is in place before the first show, so the first show looks like every later one.
        resetToEmpty()
    }

    public var mode: LauncherState.Mode { state.mode }
    /// The active search scope (SPEC 16), or nil.
    public var scope: SearchScope? { state.scope }
    /// The selected result, or nil (none, or the recent items before a row is picked).
    public var selectedItem: Item? {
        state.results.hasSelection && results.indices.contains(state.results.selected) ? results[state.results.selected].item : nil
    }

    // MARK: Theme and settings

    public func apply(theme: Theme, scale: CGFloat) {
        apply(theme: theme, scale: scale, material: content.material)
    }

    /// A theme and the System themes' panel material (SPEC 18) together.
    public func apply(theme: Theme, scale: CGFloat, material: PanelMaterial) {
        icons.setPixelSize(Int((CGFloat(theme.row.iconSize) * scale).rounded()))
        icons.setHeaderPixelSize(Int((CGFloat(theme.header.iconSize) * scale).rounded()))
        if content.scale != scale || content.idleIcon == nil || CGFloat(content.style.theme.header.iconSize) != CGFloat(theme.header.iconSize) {
            content.idleIcon = LauncherController.appIcon(pixels: Int((CGFloat(theme.header.iconSize) * scale).rounded())) ?? content.idleIcon
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.apply(theme: theme, scale: scale, material: material)
        pushRows()
        CATransaction.commit()
    }

    /// Glass or vibrancy for the System themes (the Settings value `panelMaterial`).
    public var panelMaterial: PanelMaterial {
        get { content.material }
        set {
            guard newValue != content.material else { return }
            apply(theme: content.style.theme, scale: content.scale, material: newValue)
        }
    }

    /// Monocle's own icon for the idle header ("Monocle"): the app bundle's icon file, or nil
    /// outside the app (tests set `content.idleIcon` themselves). Drawn once per scale.
    static func appIcon(pixels px: Int) -> CGImage? {
        guard px > 0, let url = Bundle.main.url(forResource: "Monocle", withExtension: "icns"),
              let image = NSImage(contentsOf: url) else { return nil }
        return LauncherController.bitmap(of: image, pixels: px)
    }

    /// An image drawn into a square bitmap of `px` pixels.
    public static func bitmap(of image: NSImage, pixels px: Int) -> CGImage? {
        guard px > 0, let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        image.draw(in: CGRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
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
    /// `mayEnterScope: false` when the text is what is left after leaving a scope: a query
    /// that starts with another engine's keyword ("yt cats" typed inside eBay) stays text.
    private func textChanged(_ typed: String, timed: Bool = true, mayEnterScope: Bool = true) {
        if ask.interceptText(typed, mayEnter: mayEnterScope) { return }  // ASK HOOK: "claude " enters ask mode
        if noticeState != nil { endNoticeForTyping(typed) }
        historyIndex = nil
        tabScopeReturn = nil
        showsKeptInput = false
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
            if state.scope == nil, mayEnterScope, let entered = typedScopeEntry(text) {
                // The keyword and its space became the token; the field keeps what follows.
                enterScope(entered.scope, text: entered.rest, typedWord: String(text.prefix { $0 != " " }))
                text = entered.rest
            }
            itemQuery = text
            let engine = Signposts.signposter.beginInterval("Engine")
            results = pipeline.setQuery(text, scope: state.scope)
            Signposts.signposter.endInterval("Engine", engine)
            engineSeconds = CACurrentMediaTime() - t0
            state.results.reset(count: results.count)
            showRecentsIfDue()          // Backspace to the empty field: the recent items again
            content.list.concealIndicator()  // a new list, at its top: no thumb (SPEC 13)
            resultsChangedByTyping()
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
        followSelectionInQuickLook()   // after the frame is out, outside the timed interval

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

    /// Whether this text, typed with no scope active, enters one (`QueryPipeline.scopeEntered`).
    /// Nothing is looked up for text without a space.
    private func typedScopeEntry(_ text: String) -> (scope: SearchScope, rest: String)? {
        if let word = suppressedScopeWord {
            // The first word, not a prefix of the text: "wa 2+2" after "w" was backspaced is Wolfram Alpha's.
            let first = text.prefix { $0 != " " }
            if first.compare(word, options: .caseInsensitive) == .orderedSame { return nil }
            suppressedScopeWord = nil
        }
        return pipeline.scopeEntered(byTyping: text)
    }

    /// Puts the scope's token in the field and `text` after it. The caller runs the query.
    private func enterScope(_ scope: SearchScope, text: String, typedWord: String?) {
        presentedScope = nil
        state.enterScope(scope)
        scopeTypedWord = typedWord
        suppressedScopeWord = nil
        content.setScope(scope.token)
        content.placeholderText = scope.token.placeholder
        content.text = text
    }

    /// Takes the token away (the reducer has cleared the scope). Escape keeps the query as plain
    /// text; Backspace in the empty field puts back the keyword as typed, without its space, so
    /// one Backspace undoes the space that made the token.
    private func leaveScope(byBackspace: Bool) {
        presentedScope = nil
        content.setScope(nil)
        content.placeholderText = LauncherController.searchPlaceholder
        var text = itemQuery
        if byBackspace {
            text = scopeTypedWord ?? ""
            suppressedScopeWord = scopeTypedWord
        }
        scopeTypedWord = nil
        content.text = text
        textChanged(text, mayEnterScope: false)
    }

    /// Puts back text that was the user's own (ask mode's prompt on Escape, Backspace or ⇧Tab):
    /// it stays text. An engine keyword at its start ("ebay lego prices …") does not enter that
    /// engine's scope, now or while it stays the first word, as after leaving a scope by Backspace.
    func restoreText(_ text: String) {
        let first = text.prefix { $0 != " " }
        suppressedScopeWord = first.isEmpty ? nil : String(first)
        content.text = text
        textChanged(text, mayEnterScope: false)
    }

    /// Tab on a row that names a search scope other than the one active: the scope, with the
    /// row's text in the field (an engine row: empty; a fallback row: what was typed).
    private func scopeToEnter(from item: Item) -> SearchScope? {
        guard let entry = item.scopeEntry, let scope = pipeline.scope(for: entry), scope != state.scope else { return nil }
        return scope
    }

    private func filterActions(_ text: String) {
        if text.isEmpty || allActions.contains(where: \.takesText) {
            // An action that takes the text (an abbreviation being typed) is never filtered away.
            shownActions = allActions
        } else {
            _ = actionEngine.query(text, into: &actionHits)
            // Best match first; an action found by its title and a search word is listed once.
            shownActions.removeAll(keepingCapacity: true)
            var listed = Set<Int>()
            for hit in actionHits where listed.insert(actionSlotOwner[hit.id]).inserted {
                shownActions.append(allActions[actionSlotOwner[hit.id]])
            }
        }
        state.actions.reset(count: shownActions.count)
        content.list.concealIndicator()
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
                // A row that Tab takes into a search scope says so where its Command-digit would be;
                // the active scope's own submit row says Return (both drawn whatever the theme
                // says, SPEC 16). Not with a subject: Tab then lists the subject's actions.
                var hint = hint
                if subject == nil, let entry = item.scopeEntry, let scope = pipeline.scope(for: entry) {
                    hint = scope == state.scope ? RowLayout.returnHintText : RowLayout.scopeHintText
                }
                out.append(RowModel(key: item.id.description, title: shownTitle(of: item),
                                    subtitle: pipeline.rowDetail(for: item) ?? LauncherController.secondaryText(for: item), hint: hint,
                                    icon: icons.image(for: item.icon), iconIsTemplate: icons.isTemplate(item.icon),
                                    iconIsTile: item.icon.isTile, browsable: LauncherController.isBrowsable(item),
                                    isDimmed: showsRecents))
            case .actions:
                let action = shownActions[index]
                // A notice is not something to pick: no Command-digit beside it. Its fix is the one
                // row and ends in "›"; its undo says Command-Z where the digit would be.
                let isNotice = action.id == LauncherController.noticeID
                var hint = isNotice ? "" : hint
                var browsable = action.opensList
                if let n = noticeState, n.depth == levels.count {
                    let isUndo = n.notice.undo?.id == action.id
                    hint = isUndo ? RowLayout.undoHintText : ""
                    if !isUndo, n.notice.fix?.id == action.id { browsable = true }
                }
                // A row's detail (a text transform's result) is worked out here, for visible rows only.
                out.append(RowModel(key: "action:" + action.id.rawValue,
                                    title: action.needsConfirmation ? LauncherController.withEllipsis(action.title) : action.title,
                                    subtitle: action.detail?.text ?? "", hint: hint,
                                    icon: icons.image(for: action.icon), iconIsTemplate: icons.isTemplate(action.icon),
                                    iconIsTile: action.icon.isTile, browsable: browsable, isNotice: isNotice))
            }
        }
        if state.mode == .results { LauncherController.nameSharedTitles(&out, items: results, range: viewport.visibleRange) }
        if state.mode == .actions {
            LauncherController.distinguishSharedTitles(&out, actions: shownActions, range: viewport.visibleRange)
        }
        if state.mode == .results { ask.decorate(&out, items: results, range: viewport.visibleRange) }  // ASK HOOK: ⌘↩ and ›
        return out
    }

    // MARK: Row text (SPEC 19)

    /// The dimmed, trailing text a row carries, where it says something the title does not
    /// (SPEC 19): a file's parent folder name, an answer's expression, an engine's "Search …".
    /// Everything else (applications above all) is the title alone.
    static func secondaryText(for item: Item) -> String {
        if item.kind == .file { return parentFolderName(of: item) }
        if item.kind == .calculation { return item.subtitle }
        // An engine's own row ("eBay", "Search eBay"); a fallback row's title already says it all.
        if let entry = item.scopeEntry, entry.text.isEmpty { return item.subtitle }
        // A row that explains a missing permission says what happens next ("Then hold the shortcut
        // again"); a reason for finding nothing, what fixes it ("Turn on in Settings…").
        if explainerKinds.contains(item.kind) || item.kind == .noMatchReason { return item.subtitle }
        return ""
    }

    /// Rows that explain something and whose second line is the next step (Instant Send's
    /// permission explainer), or says honestly what Return does (a prompt template: "your prompt
    /// is on the clipboard", SPEC 21). Named here by kind: MonocleUI does not link the modules.
    static let explainerKinds: Set<ItemKind> = [ItemKind("instantSend.permission"), ItemKind("ai.template")]

    /// The header's name for an explainer row on the empty field, in place of "Monocle".
    public static let explainerHeaderTitle = "Instant Send"

    /// The name of the folder the item is in ("Garden Shed"), not its path.
    static func parentFolderName(of item: Item) -> String {
        if let url = item.payload.fileURL {
            let parent = url.deletingLastPathComponent()
            return parent.path == "/" ? "/" : parent.lastPathComponent
        }
        return (item.subtitle as NSString).lastPathComponent
    }

    /// A row that can be browsed into ends in a chevron: a folder, or a project (a folder too).
    static func isBrowsable(_ item: Item) -> Bool { item.kind == .folder || item.kind == .project }

    /// Action rows that share a title on screen (two destination folders named 'Invoices') show
    /// their `Action.distinguisher` dimmed, as result rows show the parent folder; a title that
    /// is alone shows none.
    static func distinguishSharedTitles(_ rows: inout [RowModel], actions: [Action], range: Range<Int>) {
        guard rows.count > 1 else { return }
        for i in rows.indices where rows[i].subtitle.isEmpty {
            guard let other = actions[range.lowerBound + i].distinguisher,
                  rows.indices.contains(where: { $0 != i && rows[$0].title == rows[i].title }) else { continue }
            rows[i].subtitle = other
        }
    }

    /// Two visible rows with the same title tell themselves apart by their folders (SPEC 19: "shown
    /// only when two results share a name"): a row that has no secondary text and is on disk gets
    /// its parent folder name. A folder or project row whose secondary text is something else (a
    /// project's branch) gets the folder in front of it ("work · main"): two "api" repositories on
    /// "main" would otherwise draw alike. A file's secondary text is already its folder, so it is
    /// left alone. At most 9 rows, so the pairwise check costs nothing.
    static func nameSharedTitles(_ rows: inout [RowModel], items: [Candidate], range: Range<Int>) {
        guard rows.count > 1 else { return }
        for i in rows.indices {
            guard rows.indices.contains(where: { $0 != i && rows[$0].title == rows[i].title }) else { continue }
            let item = items[range.lowerBound + i].item
            guard item.payload.fileURL != nil, rows[i].subtitle.isEmpty || isBrowsable(item) else { continue }
            let folder = parentFolderName(of: item)
            rows[i].subtitle = rows[i].subtitle.isEmpty ? folder : folder + " \u{00B7} " + rows[i].subtitle
        }
    }

    /// The kinds whose default action can ask first: system commands (Restart, Empty Trash),
    /// Quit All Other Apps, Clear Clipboard History. Only their rows are asked, so a keystroke
    /// builds at most one small, in-memory action list per such row on screen, and never one
    /// that looks at the disk (an application's or a file's). An integration test holds every
    /// other kind's default to never asking.
    public static let kindsWhoseDefaultMayAsk: Set<ItemKind> = ["systemCommand", "runningAppsCommand", "clipboardCommand"]
    /// Whether Return on a row asks first, for the text the rows were found with.
    private var asksFirst: [ItemID: Bool] = [:]
    private var asksFirstQuery = ""

    /// The row's title as drawn: with an ellipsis when Return asks a question before acting
    /// (Restart…, Empty Trash…), as the Apple menu and Finder write such commands. Only the
    /// drawing changes: the item's and the action's titles, and so the alert's button, stay
    /// "Restart". At most one action list per visible row and text, from memory (`asksFirst`).
    private func shownTitle(of item: Item) -> String {
        if let ask = AskMode.shownTitle(of: item) { return ask }  // ASK HOOK: "Ask Claude", the typed text is in the header
        guard LauncherController.kindsWhoseDefaultMayAsk.contains(item.kind) else { return item.title }
        if asksFirstQuery != itemQuery {
            asksFirst.removeAll(keepingCapacity: true)
            asksFirstQuery = itemQuery
        }
        let asks: Bool
        if let known = asksFirst[item.id] {
            asks = known
        } else {
            asks = actions.defaultAction(for: context(for: item))?.needsConfirmation ?? false
            asksFirst[item.id] = asks
        }
        return asks ? LauncherController.withEllipsis(item.title) : item.title
    }

    static func withEllipsis(_ title: String) -> String {
        title.hasSuffix("…") || title.hasSuffix("...") ? title : title + "…"
    }

    /// A keystroke gave a new result set (or the lack of one). Decides what an empty list shows
    /// until things settle: nothing, or, while a provider is still streaming, the previous rows.
    private func resultsChangedByTyping() {
        cancelSettle?()
        cancelSettle = nil
        settled = false
        let empty = results.isEmpty && showsNoResults
        guard empty || mayOfferNoMatchRows else {
            heldRows = nil
            return
        }
        // The synchronous answer is known within the frame, and it is empty. If no stream is
        // running that is the whole answer: the previous rows go. If one is, the answer is not
        // known yet, and the previous rows stay as a picture until it is.
        if empty, pipeline.isAwaitingStreams, !lastResultRows.isEmpty {
            heldRows = lastResultRows.map { row in
                var held = row
                held.hint = ""                  // Command-digit does nothing on a held row
                return held
            }
        } else {
            heldRows = nil
        }
        guard settleDelay > 0 else {
            settled = true
            heldRows = nil
            addNoMatchRowsIfDue()
            return
        }
        cancelSettle = scheduleSettle(settleDelay) { [weak self] in self?.settle() }
    }

    /// The text has stood long enough: held rows go, and if nothing was found the line says so
    /// (and the rows that help, or say why, are added).
    private func settle() {
        cancelSettle = nil
        guard !settled else { return }
        settled = true
        heldRows = nil
        let added = addNoMatchRowsIfDue()
        if state.mode == .results, added || results.isEmpty { redraw() }
    }

    /// Text in the results that found nothing real (none, or only the fallback searches), outside
    /// a scope and with nothing held: once it has stood, the no-match rows may be added (SPEC 24).
    /// The pipeline's test looks at the first row only, so a keystroke with results pays nothing.
    private var mayOfferNoMatchRows: Bool {
        state.mode == .results && subject == nil && state.scope == nil && !pipeline.showsNoMatchRows
            && pipeline.findsNothingReal && itemQuery.contains { !$0.isWhitespace }
    }

    /// Adds the pipeline's no-match rows when they are due and no provider is still streaming
    /// (the streams' end asks again). True when rows were added.
    @discardableResult
    private func addNoMatchRowsIfDue() -> Bool {
        guard mayOfferNoMatchRows, !pipeline.isAwaitingStreams else { return false }
        let before = results.count
        results = pipeline.addNoMatchRows()
        guard results.count != before else { return false }
        state.results.setCount(results.count)
        return true
    }

    /// Every stream of the current query has ended: the result set is complete.
    private func streamsFinished() {
        guard state.mode == .results else { return }
        if settled, addNoMatchRowsIfDue() {
            heldRows = nil
            redraw()
            return
        }
        guard results.isEmpty else { return }
        // Nothing came: the held rows go now; the line follows when the text has settled.
        if heldRows != nil || settled {
            heldRows = nil
            redraw()
        }
    }

    /// The line is drawn: nothing was found, the text has stood for a moment, and no provider
    /// is still streaming. (In an action list there is nothing to wait for: at once.)
    private var noResultsLineIsDue: Bool {
        guard showsNoResults else { return false }
        if state.mode == .actions { return true }
        return settled && !pipeline.isAwaitingStreams
    }

    /// Hands the visible rows to the list and the header its state. Cost depends on the visible
    /// row count only.
    private func pushRows() {
        if ask.isActive { ask.refresh(); return }  // ASK HOOK: the ask panel covers the body
        // Another list took the body (into or out of an action list, a further list): it shows
        // at rest, without the thumb the previous one was showing.
        if (state.mode, levels.count) != shownList {
            shownList = (state.mode, levels.count)
            content.list.concealIndicator()
        }
        let viewport = state.active
        if viewport.isEmpty, state.mode == .results, !noResultsLineIsDue, let heldRows {
            // The answer to the new text is not known yet: the previous rows stay as a picture.
            content.setRows(heldRows, selectedSlot: nil, indicator: nil)
        } else {
            // Text that finds nothing says so in the header (SPEC 19), with no rows: nothing to
            // select, so Return, a click and Command-1 do nothing.
            let models = viewport.isEmpty ? [] : rowModels()
            if state.mode == .results, !models.isEmpty { lastResultRows = models }
            content.setRows(models, selectedSlot: viewport.isEmpty || !viewport.hasSelection ? nil : viewport.slot(for: viewport.selected),
                            indicator: viewport.indicator)
        }
        content.setHeader(headerState())
        if state.mode == .results, !showsRecents { pipeline.selectedIndex = state.results.selected }
    }

    // MARK: Header (SPEC 19)

    /// Kinds whose rows are about the text itself: with one of them on top the header is the field.
    static let textModeKinds: Set<ItemKind> = Set<ItemKind>([.calculation, .clipboard, ItemKind("ai.prompt")])
        .subtracting(AskMode.itemHeaderKinds)  // ASK HOOK: Ask rows keep the item header (ask mockup 1)

    /// Whether the header shows the visible field (the text modes: a search scope, maths, ask, the
    /// clipboard filter, browsing a folder) or LaunchBar's item header. Decided from the query, never
    /// from the selection, so arrowing through the rows cannot flip it.
    ///
    /// - Parameters:
    ///   - scoped: a search scope is active (its token is in the field).
    ///   - exclusiveKeyword: the text starts with an exclusive keyword ("=", "~/", "/", ":").
    ///   - topKind: the kind of the first result, or nil when there is none.
    ///   - topSearchesTheText: the first result searches the web for the typed text (a fallback
    ///     row, "Search Google for “how tall is…”"): nothing else answered, the text is the point.
    ///   - composing: an input method is composing (marked text must be seen).
    ///   - wasField: the header showed the field before this text: text that finds nothing for a
    ///     moment ("12*7+" on the way to "12*7+3") keeps it.
    ///   - hasText: something is typed.
    public static func showsField(scoped: Bool, exclusiveKeyword: Bool, topKind: ItemKind?, topSearchesTheText: Bool = false,
                                  composing: Bool, wasField: Bool, hasText: Bool) -> Bool {
        if scoped || composing { return true }
        guard hasText else { return false }
        if exclusiveKeyword || topSearchesTheText { return true }
        if let topKind { return textModeKinds.contains(topKind) }
        return wasField
    }

    /// The text the header last showed the field for, or nil when it shows an item.
    private var fieldText: String?

    /// The header for the state now.
    private func headerState() -> LauncherHeader {
        let typed = content.text
        let hasText = typed.contains { !$0.isWhitespace }
        if let subject {
            if state.scope != nil || content.hasMarkedText { return .field }
            // Held text with an answer (design/WAVE6.md "instant-calculate"), while the answer's row
            // is what Return runs (results, nothing typed): "= 1,039.2" is the name, the text it came
            // from is dimmed under it (until a notice needs that line), and there is no Send badge,
            // since Return copies. Once a destination is typed, or in the Tab list (whose Copy is
            // the held text's), the header is the held text again.
            let answer = hasText || state.mode != .results ? nil : subject.answer
            let name = answer.map { "= " + $0 } ?? subject.title
            let notice = headerNotice ?? answer.map { _ in HeaderNotice(message: subject.title, isFailure: false) }
            return .item(headerItem(for: subject.item, name: name, typed: typed, sends: answer == nil, notice: notice))
        }
        switch state.mode {
        case .actions:
            // An input method's marked text must be seen, as in the results.
            if content.hasMarkedText { return .field }
            if noResultsLineIsDue { return LauncherController.noResultsHeader(typed: typed, icons: icons) }
            guard let item = actionItem else { return .item(HeaderItem(icon: nil, name: "", typed: typed)) }
            let notice = headerNotice
            // A row that names the whole sentence it carries out ('Report.pdf → Move to →
            // Invoices') heads the list while it is selected.
            let sentence = notice == nil && shownActions.indices.contains(state.actions.selected)
                ? shownActions[state.actions.selected].sentence : nil
            return .item(headerItem(for: item, name: sentence ?? shownTitle(of: item), typed: typed, notice: notice))
        case .results:
            // A success over the results names the item it was about, whatever text mode the
            // query would show (a calculation's field).
            if let notice = headerNotice, let item = selectedItem {
                return .item(headerItem(for: item, name: shownTitle(of: item), typed: typed, notice: notice))
            }
            // Nothing real was found and only the no-match rows are listed (Ask Claude, a reason):
            // the header says so, whichever of them is selected (SPEC 24).
            if hasText, results.first?.pin == PinLevel.noMatch {
                fieldText = nil
                return LauncherController.noResultsHeader(typed: typed, icons: icons)
            }
            // Text that continues (or backs up over) what the field showed keeps the field while it finds nothing.
            let continuesField = fieldText.map { typed.hasPrefix($0) || $0.hasPrefix(typed) } ?? false
            if LauncherController.showsField(scoped: state.scope != nil, exclusiveKeyword: pipeline.query.keyword != nil,
                                             topKind: results.first?.item.kind,
                                             topSearchesTheText: !(results.first?.item.scopeEntry?.text.isEmpty ?? true),
                                             composing: content.hasMarkedText,
                                             wasField: continuesField, hasText: hasText) {
                fieldText = typed
                return .field
            }
            fieldText = nil
            if showsRecents {
                // The recent items: "Monocle" over one line until a row is picked, then the row. The
                // line is the announcement when there is one (a build waiting, then What's New: the
                // app picks which), else "Recent": one line under the idle title, never two.
                if let item = selectedItem { return .item(headerItem(for: item, name: shownTitle(of: item), typed: "")) }
                if announcement != nil { announcementWasDrawn = true }
                return .item(HeaderItem(icon: nil, name: LauncherController.idleTitle, isPlaceholder: true,
                                        notice: HeaderNotice(message: announcement ?? LauncherController.recentsTitle,
                                                             isFailure: false)))
            }
            guard hasText else {
                // The permission explainer (after a hold that could not read): its own icon and
                // "Instant Send", not the idle "Monocle" over a row that is about something else.
                if let item = selectedItem, LauncherController.explainerKinds.contains(item.kind) {
                    return .item(headerItem(for: item, name: LauncherController.explainerHeaderTitle, typed: ""))
                }
                if announcement != nil { announcementWasDrawn = true }
                return .item(HeaderItem(icon: nil, name: LauncherController.idleTitle, isPlaceholder: true,
                                        notice: announcement.map { HeaderNotice(message: $0, isFailure: false) }))
            }
            if let item = selectedItem { return .item(headerItem(for: item, name: shownTitle(of: item), typed: typed)) }
            if noResultsLineIsDue { return LauncherController.noResultsHeader(typed: typed, icons: icons) }
            // The answer is not known yet: the held rows' header stays, or nothing but the typing.
            if heldRows != nil, case .item = content.header { return content.header }
            return .item(HeaderItem(icon: nil, name: "", typed: typed))
        }
    }

    private func headerItem(for item: Item, name: String, typed: String, sends: Bool = false,
                            notice: HeaderNotice? = nil) -> HeaderItem {
        HeaderItem(icon: icons.headerImage(for: item.icon), iconIsTemplate: icons.isTemplate(item.icon), iconIsTile: item.icon.isTile,
                   name: name, typed: typed, sends: sends, notice: notice)
    }

    /// The header's notice line, while the notice's own row (or, for a success without one, its
    /// item's row) is what shows. A failure without a fix has none: its message is the row, and
    /// the header does not say it twice.
    private var headerNotice: HeaderNotice? {
        guard let n = noticeState, levels.count == n.depth else { return nil }
        let notice = n.notice
        if notice.style == .failure, notice.fix == nil { return nil }
        if n.depth == 0, subject == nil, selectedItem?.id != n.item.id { return nil }
        return HeaderNotice(message: notice.message, isFailure: notice.style == .failure)
    }

    private static func noResultsHeader(typed: String, icons: IconCache) -> LauncherHeader {
        let icon = LauncherController.noResultsIcon
        return .item(HeaderItem(icon: icons.headerImage(for: icon), iconIsTemplate: icons.isTemplate(icon), name: noResultsTitle,
                                isPlaceholder: true, typed: typed))
    }

    /// The header's name before anything is typed.
    public static let idleTitle = "Monocle"

    public static let noResultsTitle = "No Results"
    static let noResultsSymbol = "magnifyingglass"
    /// The line's icon, for the app to render ahead of the first text that finds nothing.
    public static let noResultsIcon = ItemIcon.symbol(noResultsSymbol)

    /// Something was typed (to find an item, or to filter an action list) and nothing matches.
    /// A keyword with nothing after it yet ("=") is not a search that failed. This is the
    /// state; the line itself is drawn once the text has stood for `settleDelay` and no
    /// provider is still streaming (`isNoResultsLineShown`).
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
        // After the frame is out, so the preview's update is not counted against the keystroke.
        followSelectionInQuickLook()
    }

    private func iconsChanged() {
        guard !state.active.isEmpty || isNoResultsLineShown || subject != nil || state.mode == .actions
              || ask.isActive else { return }  // ASK HOOK: the assistant's icon can land while ask mode is on
        redraw()
    }

    /// Streamed results arrived: rows at or above the selection have not moved (the pipeline guarantees it).
    private func lateResults(_ rows: [Candidate]) {
        results = rows
        state.results.setCount(rows.count)
        if !rows.isEmpty {
            // The answer is here: whatever was held from the previous text is replaced by it.
            heldRows = nil
            cancelSettle?()
            cancelSettle = nil
        }
        if state.mode == .results { redraw() }
    }

    /// A provider's index changed (`ProviderHost.indexDidChange`); nil means
    /// "some provider". The selected row and the rows above it stay where they
    /// are (the pipeline's rule for late rows), so Return still acts on the row
    /// the user chose and the list does not jump back to the top.
    public func indexChanged(_ provider: ProviderID? = nil) {
        let changed = provider.map { [$0] } ?? pipeline.providers.map(\.id)
        // The show's own look found a copy made just before the Clipboard History shortcut:
        // the scope is asked again and its first row (the newest copy) is selected.
        if presentedAwaitsShowLook, let presented = presentedScope, state.scope == presented,
           state.mode == .results, itemQuery.isEmpty, changed.contains(presented.provider) {
            requery(keeping: nil)
            return
        }
        guard state.mode == .results else {
            // The action list is showing: the results are brought up to date when it closes.
            for id in changed where !pendingIndexChanges.contains(id) { pendingIndexChanges.append(id) }
            return
        }
        applyIndexChanges(changed)
        redraw()
    }

    private func applyIndexChanges(_ providers: [ProviderID]) {
        // A recent file's row may exist only now: the recent items showing, or kept for the
        // show that finds the kept input's time up, are made again.
        defer { if keepsInput { recents = makeRecents() } else { remakeRecentsIfIdle() } }
        asksFirst.removeAll(keepingCapacity: true)
        for id in providers {
            if showsRecents {
                // The recent items are not the pipeline's rows: they stay unless the empty field
                // now finds something of its own (Instant Send's explainer row), which wins.
                let found = pipeline.refresh(changed: id)
                guard !found.isEmpty else { continue }
                showsRecents = false
                results = found
                state.results.reset(count: results.count)
                continue
            }
            pipeline.selectedIndex = state.results.selected
            let hadRows = !results.isEmpty
            results = pipeline.refresh(changed: id)
            state.results.setCount(results.count)
            if !results.isEmpty {
                heldRows = nil                          // real rows again: nothing is held any more
            } else if hadRows, showsNoResults, !settled, cancelSettle == nil {
                // The last row went with an index change (its file was deleted, file search was
                // switched off): the text now finds nothing, and says so once it has stood.
                if settleDelay > 0 {
                    cancelSettle = scheduleSettle(settleDelay) { [weak self] in self?.settle() }
                } else {
                    settled = true
                }
            }
            if pipeline.selectedIndex != state.results.selected { state.results.select(pipeline.selectedIndex) }
        }
    }

    /// Runs the item query again without it counting as a keystroke, and puts
    /// the selection back on `id` if that item is still among the results.
    private func requery(keeping id: ItemID?) {
        asksFirst.removeAll(keepingCapacity: true)
        results = pipeline.setQuery(itemQuery, scope: state.scope)
        state.results.reset(count: results.count)
        // A forget or a pick may have changed what was used last.
        if itemQuery.isEmpty { recents = makeRecents() }
        showRecentsIfDue()
        content.list.concealIndicator()
        resultsChangedByTyping()
        if let id, let i = results.firstIndex(where: { $0.item.id == id }) { state.results.select(i) }
        redraw()
    }

    // MARK: Keys

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // Backspace with nothing to delete takes a search scope's token away (SPEC 16).
        if commandSelector == #selector(NSResponder.deleteBackward(_:)), state.scope != nil, state.mode == .results,
           textView.string.isEmpty, !textView.hasMarkedText() {
            handle(.deleteBackwardInEmptyField)
            return true
        }
        // Right and Left arrows browse (LaunchBar's way): Right on a folder row goes into it, Left in a
        // folder listing goes up a level. Only with the caret at the end of the text and nothing
        // selected in it, so the arrows still move the caret while editing.
        if commandSelector == #selector(NSResponder.moveRight(_:)) || commandSelector == #selector(NSResponder.moveLeft(_:)),
           !textView.hasMarkedText(), textView.selectedRange().length == 0,
           textView.selectedRange().location == (textView.string as NSString).length {
            let into = commandSelector == #selector(NSResponder.moveRight(_:))
            if state.mode == .actions, into ? browseIntoAction() : browseOutOfAction() { return true }
            if into ? browseIntoSelection() : browseUp() { return true }
        }
        // Option-Return (the field editor's newline-ignoring Return): copy into a held folder row,
        // else Return with Option handed to the action (`optionReturn`).
        if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
           NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) == .option {
            if !sendSelection(modifiers: .option) { optionReturn() }
            return true
        }
        guard let key = LauncherController.key(for: commandSelector) else { return false }
        handle(key)
        return true
    }

    /// Right arrow on an action row that browses (`Action.browse`: a destination's subfolders):
    /// its list, one level deeper. False when the row does not, or has nothing inside.
    @discardableResult
    public func browseIntoAction() -> Bool {
        guard state.mode == .actions, !ask.isActive, let item = actionItem, noticeState.map({ $0.depth != levels.count }) ?? true,
              shownActions.indices.contains(state.actions.selected), let browse = shownActions[state.actions.selected].browse,
              case .showActions(let title, let list) = browse(context(for: item)), !list.isEmpty else { return false }
        push(ActionLevel(title: title, actions: list, browsed: true))
        return true
    }

    /// Left arrow in a list Right arrow opened: back to the list it was opened from.
    @discardableResult
    public func browseOutOfAction() -> Bool {
        guard state.mode == .actions, !ask.isActive, levels.count > 1, levels.last?.browsed == true else { return false }
        closeActions()
        return true
    }

    /// The text the field shows now, in the results.
    private var browsableText: String? {
        guard state.mode == .results, state.scope == nil, !ask.isActive else { return nil }
        return content.text
    }

    /// Right arrow: the selected folder's contents, as Browse Into lists them ("~/Desktop/").
    /// False when the selection is not a folder, so the key moves the caret as usual.
    @discardableResult
    public func browseIntoSelection() -> Bool {
        guard browsableText != nil, state.results.hasSelection, results.indices.contains(state.results.selected) else { return false }
        let item = results[state.results.selected].item
        guard LauncherController.isBrowsable(item), let url = item.payload.fileURL, url.isFileURL else { return false }
        replaceText(BrowseQuery.text(forFolder: url.path))
        return true
    }

    /// Left arrow in a folder listing ("~/Desktop/Plans/", typed filter or not): the folder above,
    /// with the one just left selected. False outside a listing, or at "/".
    @discardableResult
    public func browseUp() -> Bool {
        guard let text = browsableText, let up = LauncherController.browseUp(from: text) else { return false }
        replaceText(up.text)
        if let i = results.firstIndex(where: { $0.item.title == up.left }) {
            state.results.select(i)
            redraw()
        }
        return true
    }

    /// One level up from a browse text: "~/Desktop/Plans/" and "~/Desktop/Plans/bud" give
    /// ("~/Desktop/", "Plans"); "~/" gives ("/Users/", the home folder's name); "/" gives nil.
    nonisolated static func browseUp(from text: String, home: String = NSHomeDirectory()) -> (text: String, left: String)? {
        guard text.hasPrefix("/") || text.hasPrefix("~/"), let slash = text.lastIndex(of: "/") else { return nil }
        var folder = String(text[..<slash])                  // "~/Desktop/Plans", "" for "/"
        if folder == "~" || folder.hasPrefix("~/") { folder = home + folder.dropFirst(1) }
        guard !folder.isEmpty, let cut = folder.lastIndex(of: "/") else { return nil }
        let left = String(folder[folder.index(after: cut)...])
        let parent = cut == folder.startIndex ? "/" : String(folder[..<cut])
        return (BrowseQuery.text(forFolder: parent, home: home), left)
    }

    /// Puts `text` in the field and runs it, as an action's `.setQuery` does (not a keystroke).
    private func replaceText(_ text: String) {
        content.text = text
        textChanged(text, timed: false)
        content.field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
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

    /// The file of the selected result row, when it is a file or folder on disk.
    public var selectedFileURL: URL? {
        guard state.mode == .results, !ask.isActive, state.results.hasSelection, results.indices.contains(state.results.selected),
              let url = results[state.results.selected].item.payload.fileURL, url.isFileURL else { return nil }
        return url
    }

    /// Quick Look on the selected row, on and off (Space, Command-Y). The launcher stays open with
    /// the keyboard, and the preview follows the selection (`followSelectionInQuickLook`). Returns
    /// false, doing nothing, when there is no preview to close and the selection is not a file.
    @discardableResult
    public func quickLookSelection() -> Bool {
        if actionHost.isQuickLookShown {
            actionHost.closeQuickLook()
            return true
        }
        guard let url = selectedFileURL else { return false }
        actionHost.quickLook(url)
        return true
    }

    /// The preview shows the selected row while it is up, and closes when the row is not a file.
    private func followSelectionInQuickLook() {
        guard actionHost.isQuickLookShown else { return }
        if let url = selectedFileURL { actionHost.quickLook(url) } else { actionHost.closeQuickLook() }
    }

    /// Space is a key for the selected item, not for the text (SPEC 23): it toggles Quick Look
    /// on a file or folder. It types a space only where a space means something: after a
    /// keyword ("claude", "ebay", "quit"), in text that already has one or is a calculation
    /// ("100 usd in eur"), inside a search scope, ask mode and the action list. False: let the
    /// field type it.
    public func spacePressed() -> Bool {
        if actionHost.isQuickLookShown { actionHost.closeQuickLook(); return true }
        guard state.mode == .results, state.scope == nil, !ask.isActive,
              !LauncherController.spaceIsText(content.text, isKeyword: pipeline.isSpacedKeyword) else { return false }
        return quickLookSelection()
    }

    /// Whether Space after `text` must type a space: the text is a keyword that takes one, already
    /// has a space, or starts like a calculation or an amount.
    nonisolated static func spaceIsText(_ text: String, isKeyword: (String) -> Bool) -> Bool {
        guard let first = text.first else { return false }
        if text.contains(" ") { return true }
        if first.isNumber || "=+-*/(.$€£¥".contains(first) { return true }
        return isKeyword(text)
    }

    public func handle(_ key: LauncherKey) {
        presentedAwaitsShowLook = false
        // Escape closes the preview first, as in Finder; the launcher stays.
        if key == .escape, actionHost.isQuickLookShown, !ask.isActive {
            actionHost.closeQuickLook()
            return
        }
        // Tab toggles (SPEC 23): straight back out of a scope Tab entered, while nothing is typed there.
        if key == .tab, state.mode == .results, !ask.isActive, let back = tabScopeReturn {
            leaveTabScope(back)
            return
        }
        if ask.intercept(key) { return }  // ASK HOOK: keys in ask mode; Tab on an Ask row enters it
        if key == .up || key == .down, recallHistory(key) { return }
        // Instant Send (SPEC 20): Tab lists the subject's own actions at once, whatever row is
        // selected; Escape drops the subject (after leaving a scope) before it would hide the panel.
        if subject != nil, state.mode == .results {
            if key == .tab { openSubjectActions(); return }
            if key == .escape, state.scope == nil { clearSubject(); return }
        }
        if key == .escape, state.mode == .results, let presented = presentedScope, state.scope == presented {
            requestHide()
            return
        }
        let topBefore = state.active.top
        switch state.handle(key) {
        case .none: break
        case .redraw:
            redraw(recordAs: "select")
            // A key that carried the window to other rows is a scroll: the thumb shows (SPEC 13).
            if state.active.top != topBefore { content.list.revealIndicator() }
        case .runDefault(let row): runDefault(row: row)
        case .openActions(let row): openActions(row: row)
        case .runAction(let index): runAction(index: index)
        case .closeActions: closeActions()
        case .backToResults:
            leaveActions()
            redraw()
        case .hide: requestHide()
        case .leaveScope(let byBackspace): leaveScope(byBackspace: byBackspace)
        }
    }

    /// A click on a visible row: select it and run it, like Return.
    public func click(slot: Int) {
        guard let index = state.active.index(forSlot: slot) else { return }
        state.active.selectVisible(index)
        handle(.returnKey)
    }

    /// The wheel or trackpad: the thumb shows while the gesture goes on, also at either end.
    public func scroll(byRows rows: Int) {
        if state.active.scroll(byRows: rows) { redraw() }
        content.list.revealIndicator()
    }

    /// The pointer moved onto a visible row: it becomes the selection (R9).
    public func hover(slot: Int) {
        guard let index = state.active.index(forSlot: slot), index != state.active.selected else { return }
        state.active.selectVisible(index)
        redraw()
    }

    // MARK: Recall and Tab back (SPEC 24, 23)

    /// Up arrow in the empty field with nothing selected puts the last text Return or a pick came
    /// from in the field, all of it selected; Up again walks back through `history`, Down
    /// forward. Down on the newest leaves the walk and moves into its rows. False: the key is
    /// the list's.
    private func recallHistory(_ key: LauncherKey) -> Bool {
        guard state.mode == .results, subject == nil, !ask.isActive else { return false }
        if let i = historyIndex {
            if key == .up {
                if i + 1 < history.count { recall(i + 1) }
                return true
            }
            guard i > 0 else {
                historyIndex = nil
                return false
            }
            recall(i - 1)
            return true
        }
        guard key == .up, state.scope == nil, content.text.isEmpty, !history.isEmpty,
              results.isEmpty || !state.results.hasSelection else { return false }
        recall(0)
        return true
    }

    private func recall(_ index: Int) {
        let text = history[index]
        content.text = text
        textChanged(text, timed: false)
        historyIndex = index       // after the text change, which ends a walk
        content.selectAllText()
    }

    /// Remembers the text a Return or a pick came from, newest first (`history`).
    private func remember(_ text: String) {
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        history.removeAll { $0 == text }
        history.insert(text, at: 0)
        if history.count > LauncherController.historyLimit { history.removeLast() }
    }

    /// Leaves a scope Tab entered, back to the results as they were: the same text, the same row
    /// selected and the same scroll position.
    private func leaveTabScope(_ back: ScopeReturn) {
        presentedScope = nil
        tabScopeReturn = nil
        state.leaveScope()
        scopeTypedWord = nil
        content.setScope(nil)
        content.placeholderText = LauncherController.searchPlaceholder
        if let scope = back.scope {
            enterScope(scope, text: back.text, typedWord: nil)
        } else {
            content.text = back.text
        }
        textChanged(back.text, timed: false, mayEnterScope: false)
        if results.count == back.viewport.count, results.indices.contains(back.viewport.selected),
           results[back.viewport.selected].item.id == back.selectedID {
            state.results = back.viewport
        } else if let id = back.selectedID, let i = results.firstIndex(where: { $0.item.id == id }) {
            state.results.select(i)
        }
        redraw()
    }

    // MARK: A scope opened by a shortcut (the Clipboard History shortcut)

    /// The scope `present(scope:)` opened, while it is still the active one: Escape there hides
    /// the panel (one key, as LaunchBar's list closes), and hiding from it keeps nothing, so the
    /// launcher's own shortcut opens on the empty field next time.
    public private(set) var presentedScope: SearchScope?

    /// From `present(scope:)` until the show's own look at the machine (`launcherDidShow`) is
    /// done: a change in the scope's provider then is a copy made just before the press, taken in
    /// after the first frame, and it becomes the selected first row. Later changes follow the
    /// ordinary rule (the selected row and those above it stay put).
    private var presentedAwaitsShowLook = false

    /// Whether the launcher shows `scope` as `present(scope:)` opened it (whatever was typed in it since).
    public func isPresenting(_ scope: SearchScope) -> Bool { presentedScope == scope && state.scope == scope }

    /// Opens `scope` with the field empty, as if its keyword and a space had been typed: the
    /// provider's rows for the empty text, the first selected. Whatever the launcher showed
    /// before (kept input, an Instant Send subject, a notice, ask mode, an action list) is
    /// dropped. The caller puts the panel on screen; done before the first frame.
    public func present(scope: SearchScope) {
        // Over a show whose idle header was up for a moment at most: its line was not seen.
        announcementWasDrawn = false
        let pristine = !keepsInput && subject == nil && state.scope == nil && state.mode == .results && itemQuery.isEmpty
            && noticeState == nil && !ask.isActive && levels.isEmpty
        if !pristine { resetToEmpty(remakingRecents: false) }
        enterScope(scope, text: "", typedWord: nil)
        presentedScope = scope
        presentedAwaitsShowLook = true
        textChanged("", timed: false, mayEnterScope: false)
    }

    // MARK: Instant Send (SPEC 20)

    /// Shows the launcher in the Instant Send state for `subject`: the header shows it with a
    /// "Send" badge, the field is empty and typing searches for where to send it. Whatever the
    /// launcher showed before is dropped. The caller puts the panel on screen.
    public func present(subject: LauncherSubject) {
        // The hold took over a show whose idle header was up for a moment at most: its line has
        // not been seen, and comes again next time.
        announcementWasDrawn = false
        resetToEmpty()
        self.subject = subject
        if showsRecents {
            // Not with a subject held (this wave): the empty field shows what the query finds.
            showsRecents = false
            results = pipeline.results
            state.results.reset(count: results.count)
        }
        // Rows that take selected text as their query rank first for an abbreviation (SPEC 20).
        // Worked out once here, so a keystroke pays only a few comparisons per row.
        pipeline.subjectQueryTargets = actions.queryTargets(for: subject.item)
        // Held text with an answer (design/WAVE6.md "instant-calculate"): the empty field is asked
        // again, so the answer's row, which exists only for this subject, comes first. Once per
        // hold. A row the user already arrowed to while the read finished stays selected;
        // otherwise the first row (the answer) is. Every other subject redraws as before.
        if subject.answer != nil {
            requery(keeping: state.results.selected > 0 ? selectedItem?.id : nil)
        } else {
            redraw()
        }
    }

    /// Drops the subject and returns to the ordinary, empty launcher (Escape does this).
    public func clearSubject() {
        guard subject != nil else { return }
        resetToEmpty()
        redraw()
    }

    static let cannotSendID = ActionID(rawValue: "monocle.cannotSend")

    /// Return on a row the subject cannot be sent to: a notice, nothing run.
    static func cannotSend(_ subject: LauncherSubject, to item: Item) -> Action {
        Action(id: cannotSendID, title: "Cannot Send", countsAsPick: false) { _ in
            .failed("\u{201C}\(subject.title)\u{201D} can\u{2019}t be sent to \u{201C}\(item.title)\u{201D}")
        }
    }

    /// Tab with a subject: its actions, right away (Open, Open With…, Quick Look, …).
    private func openSubjectActions() {
        guard let subject else { return }
        // Nothing of a hold is kept: its item is not given an abbreviation.
        let list = actions.actions(for: context(for: subject.item, listing: true)).filter { $0.id != .assignAbbreviation }
        guard !list.isEmpty else { return }
        actionItem = subject.item
        actionRow = 0
        levels = []
        push(ActionLevel(title: LauncherController.actionsTitle(for: subject.item), actions: list))
    }

    // MARK: Actions

    private func context(for item: Item, listing: Bool = false, updates: NoticeUpdate? = nil, input: String = "") -> ActionContext {
        ActionContext(item: item, query: effectiveQuery, host: actionHost, listing: listing, modifiers: returnModifiers,
                      updateNotice: updates, input: input)
    }

    /// The keys held with the Return being handled (`sendSelection(modifiers:)`, `optionReturn()`);
    /// empty otherwise.
    private var returnModifiers: ActionModifiers = []

    /// ⌥Return where `sendSelection` does not take it: Return, with Option in the action's
    /// `ActionContext.modifiers` (a prompt template goes to the other assistant; every other
    /// action ignores it). Not for a folder or project row or an action that opens a list (a held subject's
    /// folder targets read Option as "copy at once"): only `sendSelection` files at once, and only
    /// where it allows (never in a scope or ask mode), so there ⌥Return is a plain Return.
    public func optionReturn() {
        let filesAtOnce: Bool
        switch state.mode {
        case .results:
            let row = state.results.selected
            filesAtOnce = results.indices.contains(row) && LauncherController.isBrowsable(results[row].item)
        case .actions:
            filesAtOnce = shownActions.indices.contains(state.actions.selected) && shownActions[state.actions.selected].opensList
        }
        if !filesAtOnce { returnModifiers = .option }
        defer { returnModifiers = [] }
        handle(.returnKey)
    }

    /// ⌘Return, ⌥Return or ⌘⌥Return with files held and a folder (or project) row selected: moves, copies or
    /// makes an alias there at once (SPEC 24, `FileFiling.operation(for:)`), the keys being the
    /// deliberate choice the confirmation would otherwise ask for. False (nothing done) anywhere
    /// else, so the key keeps its usual meaning (⌘Return: ask mode).
    @discardableResult
    public func sendSelection(modifiers: ActionModifiers) -> Bool {
        // Never in ask mode: the row under the prompt is not what ⌘Return is aimed at there.
        guard subject != nil, !ask.isActive, state.mode == .results, state.scope == nil, FileFiling.operation(for: modifiers) != nil,
              results.indices.contains(state.results.selected), LauncherController.isBrowsable(results[state.results.selected].item)
        else { return false }
        returnModifiers = modifiers
        defer { returnModifiers = [] }
        runDefault(row: state.results.selected)
        return true
    }

    private func runDefault(row: Int) {
        guard results.indices.contains(row) else { return }
        let item = results[row].item
        if let subject {
            // Instant Send (SPEC 20): Return, Command-digit and a click SEND the subject to the
            // row (`SubjectTargetProvider`). A row it cannot go to runs nothing and says so: with
            // the Send badge showing, Return opening a file or running Restart would surprise.
            let send = actions.sendAction(subject: subject.item, to: context(for: item))
                ?? LauncherController.cannotSend(subject, to: item)
            actionRow = row
            run(send, on: item, position: row)
            return
        }
        guard let action = actions.defaultAction(for: context(for: item)) else { return }
        actionRow = row
        run(action, on: item, position: row)
    }

    private func openActions(row: Int) {
        guard results.indices.contains(row) else { return }
        let item = results[row].item
        if let scope = scopeToEnter(from: item) {
            // Tab on an engine row or a fallback row enters its scope instead of listing actions.
            let text = item.scopeEntry?.text ?? ""
            let back = ScopeReturn(text: itemQuery, scope: state.scope, viewport: state.results, selectedID: item.id)
            enterScope(scope, text: text, typedWord: nil)
            textChanged(text)
            tabScopeReturn = back    // after the text change, which ends any earlier one
            return
        }
        let list = actions.actions(for: context(for: item, listing: true))
        guard !list.isEmpty else { return }
        actionItem = item
        actionRow = row
        levels = []
        push(ActionLevel(title: LauncherController.actionsTitle(for: item), actions: list))
    }

    /// Kinds whose title is a sentence about the text typed, not a name: their list is headed
    /// "Actions" alone ("Actions for Search Wikipedia for “cats”" read badly).
    private static let unnamedKinds: Set<ItemKind> = [.webSearch, .clipboard, .calculation, .text, ItemKind("ai.prompt")]

    static func actionsTitle(for item: Item) -> String {
        unnamedKinds.contains(item.kind) ? "Actions" : "Actions for \(item.title)"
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
        // The titles, then each action's search words ("delete" finds Move to Trash), once per list.
        var names: [String] = []
        actionSlotOwner.removeAll(keepingCapacity: true)
        for (i, action) in level.actions.enumerated() {
            for name in [action.title] + action.searchWords {
                names.append(name)
                actionSlotOwner.append(i)
            }
        }
        actionEngine.build(names: names)
        state.enterActions(count: level.actions.count)
        if index > 0 { state.actions.select(index) }
        // An input list (its one action takes the text) may start with a value, selected.
        let input = level.actions.count == 1 && level.actions[0].takesText ? level.actions[0].initialInput : ""
        content.text = input
        if !input.isEmpty { content.selectAllText() }
        content.placeholderText = level.title
        redraw()
    }

    private func runAction(index: Int) {
        guard shownActions.indices.contains(index), let item = actionItem else { return }
        let action = shownActions[index]
        if action.id == LauncherController.noticeID { closeActions(); return }
        if let n = noticeState, n.depth == levels.count { runNoticeAction(action); return }
        run(action, on: item, position: actionRow, input: action.takesText ? content.text : "")
    }

    /// One level back (Escape, Shift-Tab): from a list an action opened to the
    /// list before it, and from the item's own list to the results exactly as
    /// they were (same text, same selection, same scroll position).
    private func closeActions() {
        guard state.mode == .actions else { return }
        if levels.count > 1 {
            levels.removeLast()
            // The notice goes with its row.
            if let n = noticeState, n.depth > levels.count { clearNotice() }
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
        if let n = noticeState, n.depth > 0 { clearNotice() }
        actionItem = nil
        levels = []
        shownActions = []
        content.text = itemQuery
        content.placeholderText = state.scope?.token.placeholder ?? LauncherController.searchPlaceholder
        if !pendingIndexChanges.isEmpty {
            let changed = pendingIndexChanges
            pendingIndexChanges = []
            applyIndexChanges(changed)
        }
    }

    /// Whether the row stood first only by the Instant Send text rule (`PinLevel.subjectQuery`,
    /// SPEC 20). Its pick is not learned: the rule already puts it there while text is held, and
    /// two sends of text to Wikipedia must not teach a bare "w" to mean Wikipedia instead of the
    /// WhatsApp the user opens with it.
    private func raisedBySubjectRule(_ item: Item, at position: Int) -> Bool {
        results.indices.contains(position) && results[position].item.id == item.id
            && results[position].pin == PinLevel.subjectQuery
    }

    /// `learns: false` for a notice's fix or undo: they answer the notice, not the query.
    private func run(_ action: Action, on item: Item, position: Int, learns: Bool = true, input: String = "") {
        if action.needsConfirmation {
            guard let confirm else {
                Log.line("action \(action.id.rawValue) needs confirmation and no confirmer is installed: not run")
                return
            }
            guard confirm(action, item) else { return }
        }
        noticeSerial += 1
        let serial = noticeSerial
        let title = action.title
        let outcome = action.perform(context(for: item, updates: { [weak self] notice in
            self?.laterNotice(notice, serial: serial, title: title, item: item, position: position)
        }, input: input))
        // Whatever notice showed was about an earlier action: a new outcome takes it down.
        if outcome.notice == nil { clearNotice() }
        switch outcome {
        case .showActions, .failed:
            break  // nothing was done to the item yet
        case .notice(let notice) where notice.style == .failure:
            break
        case .dismiss, .keepOpen, .setQuery, .notice:
            // The pick is reported with the ITEM query, also when the action came from the Tab list.
            // Never for the Instant Send subject itself: its id is one hold's and nothing was
            // typed to find it, so there is nothing to learn (and nothing of it may be stored).
            if learns, action.countsAsPick, item.id != subject?.item.id, !raisedBySubjectRule(item, at: position) {
                pipeline.recordPick(item: item, position: position, actionID: action.id, queryText: effectiveQuery,
                                    date: clock.now(), fromRecents: showsRecents)
            }
            // Up arrow brings it back (never with a subject: its text is the hold's).
            if learns, subject == nil { remember(effectiveQuery) }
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
            // The action sets the whole field: any scope goes, and the text may enter one again
            // (also the one Backspace just left: Return on the eBay row after "ebay ⌫" enters eBay).
            suppressedScopeWord = nil
            if state.scope != nil {
                state.leaveScope()
                scopeTypedWord = nil
                content.setScope(nil)
                content.placeholderText = LauncherController.searchPlaceholder
            }
            content.text = text
            textChanged(text, timed: false)
        case .showActions(let title, let list):
            guard !list.isEmpty else { return }
            if state.mode == .results { actionItem = item; actionRow = position; levels = [] }
            push(ActionLevel(title: title, actions: list))
        case .failed, .notice:
            if let notice = outcome.notice { show(notice, title: title, on: item, position: position, serial: serial) }
        }
    }

    /// A later report from an action's background work (`ActionContext.updateNotice`). While
    /// that action's notice is what shows, the report takes its place: a progress line in the
    /// header ('Copying 3 of 7 · 42%'), then the end, a success with its Undo or a failure. Once
    /// it has gone (typed over, another list opened, the panel hidden), a failure waits for the
    /// next show (`missedFailure`) and a success is not shown late: an Undo appearing out of
    /// nowhere over something else would surprise.
    private func laterNotice(_ notice: ActionNotice, serial: Int, title: String, item: Item, position: Int) {
        // A notice over the results is about its row: once another row is selected, Return there
        // must not meet an Undo pushed in under it.
        guard let n = noticeState, n.serial == serial, levels.count == n.depth,
              n.depth > 0 || selectedItem?.id == n.item.id else {
            if notice.style == .failure { missedFailure = (notice, title, item, position) }
            return
        }
        if n.depth == 0, notice.style == n.notice.style, notice.undo == nil, notice.fix == nil {
            // A new progress line: only the header's message changes.
            noticeState?.notice = notice
            redraw()
            return
        }
        show(notice, title: title, on: item, position: position, serial: serial)
    }

    /// Shows an action's notice (SPEC 24). A failure goes on top of whatever list showed, so
    /// Escape returns to it: its fix as the one row, or without one the message itself, and the
    /// row shakes. A success is the end of the work: the results come back up to date, under
    /// the message and, with an undo, an undo row on offer for `ActionNotice.undoWindow`.
    private func show(_ notice: ActionNotice, title: String, on item: Item, position: Int, serial: Int) {
        clearNotice()
        let symbol = ItemIcon.symbol(notice.symbol ?? notice.defaultSymbol)
        switch notice.style {
        case .failure:
            if state.mode == .results { actionItem = item; actionRow = position; levels = [] }
            let row = notice.fix ?? Action(id: LauncherController.noticeID, title: notice.message,
                                           subtitle: "Return or Escape goes back", icon: symbol,
                                           countsAsPick: false) { _ in .keepOpen }
            noticeState = NoticeState(notice: notice, item: item, position: position, depth: levels.count + 1, serial: serial)
            push(ActionLevel(title: title, actions: [row]))
            content.list.shake(slot: 0)
        case .success:
            leaveActions()
            requery(keeping: item.id)
            // The undo, or else a follow-up ("Copy Result"), is the one row; without either the
            // message shows over the results.
            guard var row = notice.undo ?? notice.fix else {
                noticeState = NoticeState(notice: notice, item: item, position: position, depth: 0, serial: serial)
                redraw()
                return
            }
            if case .none = row.icon { row.icon = symbol }
            var deadline: Date?
            if notice.undo != nil {
                let window = ActionNotice.undoWindow
                deadline = clock.now().addingTimeInterval(window)
                cancelUndoExpiry = scheduleUndoExpiry(window) { [weak self] in self?.undoExpired() }
            }
            noticeState = NoticeState(notice: notice, item: item, position: position, depth: 1, undoDeadline: deadline,
                                      serial: serial)
            actionItem = item
            actionRow = position
            levels = []
            push(ActionLevel(title: title, actions: [row]))
        }
    }

    /// What a notice that no row's action gave is about (`present(notice:)`).
    static let noticeItemKind = ItemKind("monocle.notice")

    /// Shows a notice that no action of a row produced: something the launcher was asked to do
    /// for the user could not be done (an Instant Send hold that macOS refused Finder's
    /// selection to, SPEC 24). Whatever showed before goes; the header names `title` with the
    /// notice's line under it, and a failure's fix is the one row, as after any action. Escape,
    /// Tab or typing go to the empty results.
    public func present(notice: ActionNotice, title: String = LauncherController.explainerHeaderTitle) {
        // As for a subject: the idle header this show drew for a moment at most has not been
        // seen, and its line comes again next time.
        announcementWasDrawn = false
        resetToEmpty()
        let symbol = ItemIcon.symbol(notice.symbol ?? notice.defaultSymbol)
        let item = Item(id: ItemID(provider: "monocle", key: "notice"), kind: LauncherController.noticeItemKind,
                        title: title, icon: symbol)
        noticeSerial += 1
        show(notice, title: title, on: item, position: 0, serial: noticeSerial)
    }

    /// A notice's Undo is on offer now: its row shows and its time is not up. While it is,
    /// Command-Z is the undo's (`PanelChord.noticeUndo`) and not the field's.
    public var offersUndo: Bool {
        guard let n = noticeState, n.notice.undo != nil, let deadline = n.undoDeadline else { return false }
        return clock.now() < deadline
    }

    /// Command-Z on a notice's Undo: runs it, once. False (nothing done) when none is on offer.
    @discardableResult
    public func undoNotice() -> Bool {
        guard offersUndo, let undo = noticeState?.notice.undo else { return false }
        runNoticeAction(undo)
        return true
    }

    /// Runs a notice's fix or undo on the item the notice was about, after taking the notice
    /// down (each runs once). Its own outcome is then handled as any action's.
    private func runNoticeAction(_ action: Action) {
        guard let n = noticeState else { return }
        clearNotice()
        if n.depth > 0, state.mode == .actions, levels.count == n.depth {
            if levels.count > 1 { levels.removeLast(); showTopLevel(selecting: levels[levels.count - 1].selected) }
            else { leaveActions() }
        }
        run(action, on: n.item, position: n.position, learns: false)
    }

    /// The undo's time is up: its row goes, and the results show again.
    private func undoExpired() {
        cancelUndoExpiry = nil
        guard let n = noticeState, n.notice.undo != nil else { return }
        if n.depth > 0, state.mode == .actions, levels.count == n.depth {
            closeActions()
        } else {
            clearNotice()
            redraw()
        }
    }

    /// The text changed while a notice showed: the notice ends. If its row was showing, the
    /// results come back and the new text searches them, whatever list the notice was over.
    private func endNoticeForTyping(_ typed: String) {
        guard let n = noticeState else { return }
        let rowShows = n.depth > 0 && state.mode == .actions
        clearNotice()
        if rowShows {
            leaveActions()
            content.text = typed
        }
    }

    private func clearNotice() {
        noticeState = nil
        cancelUndoExpiry?()
        cancelUndoExpiry = nil
    }

    // MARK: Announcement (SPEC 24, E)

    /// A line under the idle "Monocle" for the rest of this show ("New: …" after an update, or
    /// that a newer build is ready), dimmed as a success notice is. Set by the app as the panel
    /// shows; `reset` takes it away.
    public private(set) var announcement: String?
    /// The idle header drew `announcement` during this show (and no hold took the panel over
    /// after, `present(subject:)`). A flag only: the render path does no more than set it.
    private var announcementWasDrawn = false
    /// On hide (`reset`), with the announcement the idle header showed this time, so the app can
    /// count a What's New line as seen only once it really was.
    public var onAnnouncementShown: ((String) -> Void)?

    public func announce(_ line: String?) {
        guard line != announcement else { return }
        announcement = line
        announcementWasDrawn = false
        redraw()
    }

    // MARK: Show, hide and reset

    /// The panel was just put on screen. Providers that depend on the state of the machine
    /// (running apps, mounted disks) take it as the cue to look again, in the background.
    public func launcherDidShow() {
        pipeline.launcherDidShow()
        presentedAwaitsShowLook = false
        // Not over a subject just picked up: that show is about the subject; the failure waits.
        if subject == nil, let missed = missedFailure {
            missedFailure = nil
            noticeSerial += 1
            show(missed.notice, title: missed.title, on: missed.item, position: missed.position, serial: noticeSerial)
        }
    }

    /// The panel is about to be put on screen (`PanelController.show`, before the first frame).
    /// Kept input whose time is up goes now; otherwise it is what shows, all of its text selected
    /// so the next key replaces it and Return runs the selected row again. Nothing is searched:
    /// the rows, selection and scroll position are the ones the panel hid with.
    public func willShow() {
        guard keepsInput else { return }
        if let keptUntil, clock.now() >= keptUntil {
            // The timer is late (the Mac slept): the recent items were made at the hide.
            resetToEmpty(remakingRecents: false)
            return
        }
        endKeptInput()
        showsKeptInput = true
        content.selectAllText()
    }

    private func endKeptInput() {
        keepsInput = false
        keptUntil = nil
        keptSince = nil
        cancelKeptInputExpiry?()
        cancelKeptInputExpiry = nil
    }

    /// Whether hiding now keeps what was typed for the next show: a setting other than Never,
    /// text in the results, and none of ask mode, an action list or an Instant Send subject.
    private var keepsInputOnHide: Bool {
        keepInput != .never && !ask.isActive && state.mode == .results && subject == nil && presentedScope == nil
            && (state.scope != nil || itemQuery.contains { !$0.isWhitespace })
    }

    /// Hiding with the input kept: the text, scope, rows, selection and scroll stay as they are
    /// (the pipeline keeps the same query, so index changes still apply); the passing state goes.
    private func keepInputForNextShow() {
        ask.reset()
        clearNotice()
        if cancelSettle != nil {
            cancelSettle?()
            settle()                        // what was due to be said, is said
        }
        heldRows = nil
        actionHost.closeQuickLook()
        content.list.forgetPointer()
        content.list.concealIndicator()
        historyIndex = nil
        tabScopeReturn = nil
        showsKeptInput = false
        keepsInput = true
        let now = clock.now()
        keptSince = now
        armKeptInputExpiry(hiddenAt: now)
        // Made now, at the hide, for a show that finds the kept input's time up.
        recents = makeRecents()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        CATransaction.commit()
    }

    /// Ends the kept input `keepInput.window` after `hiddenAt`, or never (Always).
    private func armKeptInputExpiry(hiddenAt: Date) {
        cancelKeptInputExpiry?()
        cancelKeptInputExpiry = nil
        guard let window = keepInput.window else {
            keptUntil = nil
            return
        }
        let until = hiddenAt.addingTimeInterval(window)
        keptUntil = until
        let remaining = until.timeIntervalSince(clock.now())
        guard remaining > 0 else {
            resetToEmpty()
            return
        }
        cancelKeptInputExpiry = scheduleKeptInputExpiry(remaining) { [weak self] in
            guard let self, self.keepsInput else { return }
            self.resetToEmpty()
        }
    }

    private func requestHide() {
        if let onRequestHide { onRequestHide() } else { reset() }
    }

    /// The panel hid: what was typed is kept for the next show when `keepInput` says so
    /// (`keepsInputOnHide`), otherwise back to the empty state. Done at hide time either way, so
    /// the next show has nothing to compute.
    public func reset() {
        // An announcement the idle header drew this show has been seen, also when the input is
        // kept for the next show (which opens on that input, not on the idle header).
        if announcementWasDrawn, let announcement { onAnnouncementShown?(announcement) }
        announcementWasDrawn = false
        if keepsInputOnHide { keepInputForNextShow() } else { resetToEmpty() }
    }

    /// Back to the empty state: hiding without kept input, a new subject, a notice from outside.
    /// `remakingRecents` false: the recent items made at the hide are shown as they are.
    private func resetToEmpty(remakingRecents: Bool = true) {
        presentedScope = nil
        presentedAwaitsShowLook = false
        endKeptInput()
        showsKeptInput = false
        historyIndex = nil
        tabScopeReturn = nil
        ask.reset()  // ASK HOOK: hiding ends ask mode and forgets its prompt and chips
        clearNotice()
        if announcementWasDrawn, let announcement { onAnnouncementShown?(announcement) }
        announcement = nil
        announcementWasDrawn = false
        cancelSettle?()
        cancelSettle = nil
        settled = false
        heldRows = nil
        lastResultRows = []
        state.resetAll()
        actionHost.closeQuickLook()
        subject = nil
        pipeline.subjectQueryTargets = nil
        fieldText = nil
        content.list.forgetPointer()
        content.list.concealIndicator()
        scopeTypedWord = nil
        suppressedScopeWord = nil
        content.setScope(nil)
        actionItem = nil
        levels = []
        pendingIndexChanges = []
        shownActions = []
        itemQuery = ""
        content.text = ""
        content.placeholderText = LauncherController.searchPlaceholder
        results = pipeline.setQuery("")
        state.results.reset(count: results.count)
        if remakingRecents { recents = makeRecents() }
        showRecentsIfDue()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        CATransaction.commit()
    }
}
