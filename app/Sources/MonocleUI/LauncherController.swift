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
        reset()
    }

    public var mode: LauncherState.Mode { state.mode }
    /// The active search scope (SPEC 16), or nil.
    public var scope: SearchScope? { state.scope }
    public var selectedItem: Item? {
        results.indices.contains(state.results.selected) ? results[state.results.selected].item : nil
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
        if text.isEmpty {
            shownActions = allActions
        } else {
            _ = actionEngine.query(text, into: &actionHits)
            shownActions = actionHits.map { allActions[$0.id] }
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
                                    subtitle: LauncherController.secondaryText(for: item), hint: hint,
                                    icon: icons.image(for: item.icon), iconIsTemplate: icons.isTemplate(item.icon),
                                    iconIsTile: item.icon.isTile, browsable: LauncherController.isBrowsable(item)))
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
                out.append(RowModel(key: "action:" + action.id.rawValue,
                                    title: action.needsConfirmation ? LauncherController.withEllipsis(action.title) : action.title,
                                    subtitle: "", hint: hint,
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
        // A row that explains a missing permission says what happens next ("Then hold the shortcut again").
        if explainerKinds.contains(item.kind) { return item.subtitle }
        return ""
    }

    /// Rows that explain something and whose second line is the next step (Instant Send's
    /// permission explainer). Named here by kind: MonocleUI does not link the modules.
    static let explainerKinds: Set<ItemKind> = [ItemKind("instantSend.permission")]

    /// The header's name for an explainer row on the empty field, in place of "Monocle".
    static let explainerHeaderTitle = "Instant Send"

    /// The name of the folder the item is in ("Garden Shed"), not its path.
    static func parentFolderName(of item: Item) -> String {
        if let url = item.payload.fileURL {
            let parent = url.deletingLastPathComponent()
            return parent.path == "/" ? "/" : parent.lastPathComponent
        }
        return (item.subtitle as NSString).lastPathComponent
    }

    /// A row that can be browsed into ends in a chevron: a folder.
    static func isBrowsable(_ item: Item) -> Bool { item.kind == .folder }

    /// Two visible rows with the same title tell themselves apart by their folders (SPEC 19: "shown
    /// only when two results share a name"): a row that has no secondary text and is on disk gets
    /// its parent folder name. At most 9 rows, so the pairwise check costs nothing.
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

    static func nameSharedTitles(_ rows: inout [RowModel], items: [Candidate], range: Range<Int>) {
        guard rows.count > 1 else { return }
        for i in rows.indices where rows[i].subtitle.isEmpty {
            guard rows.indices.contains(where: { $0 != i && rows[$0].title == rows[i].title }) else { continue }
            let item = items[range.lowerBound + i].item
            if item.payload.fileURL != nil { rows[i].subtitle = parentFolderName(of: item) }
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
        guard results.isEmpty, showsNoResults else {
            heldRows = nil
            return
        }
        // The synchronous answer is known within the frame, and it is empty. If no stream is
        // running that is the whole answer: the previous rows go. If one is, the answer is not
        // known yet, and the previous rows stay as a picture until it is.
        if pipeline.isAwaitingStreams, !lastResultRows.isEmpty {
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
            return
        }
        cancelSettle = scheduleSettle(settleDelay) { [weak self] in self?.settle() }
    }

    /// The text has stood long enough: held rows go, and if nothing was found the line says so.
    private func settle() {
        cancelSettle = nil
        guard !settled else { return }
        settled = true
        heldRows = nil
        if state.mode == .results, results.isEmpty { redraw() }
    }

    /// Every stream of the current query has ended: the result set is complete.
    private func streamsFinished() {
        guard state.mode == .results, results.isEmpty else { return }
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
            content.setRows(models, selectedSlot: viewport.isEmpty ? nil : viewport.slot(for: viewport.selected),
                            indicator: viewport.indicator)
        }
        content.setHeader(headerState())
        if state.mode == .results { pipeline.selectedIndex = state.results.selected }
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
            return .item(headerItem(for: subject.item, name: subject.title, typed: typed, sends: true, notice: headerNotice))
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
            guard hasText else {
                // The permission explainer (after a hold that could not read): its own icon and
                // "Instant Send", not the idle "Monocle" over a row that is about something else.
                if let item = selectedItem, LauncherController.explainerKinds.contains(item.kind) {
                    return .item(headerItem(for: item, name: LauncherController.explainerHeaderTitle, typed: ""))
                }
                return .item(HeaderItem(icon: nil, name: LauncherController.idleTitle, isPlaceholder: true))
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
        guard state.mode == .results else {
            // The action list is showing: the results are brought up to date when it closes.
            for id in changed where !pendingIndexChanges.contains(id) { pendingIndexChanges.append(id) }
            return
        }
        applyIndexChanges(changed)
        redraw()
    }

    private func applyIndexChanges(_ providers: [ProviderID]) {
        asksFirst.removeAll(keepingCapacity: true)
        for id in providers {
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
        // Option-Return (the field editor's newline-ignoring Return): copy into a held folder row.
        if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
           NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) == .option,
           sendSelection(modifiers: .option) { return true }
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
        guard browsableText != nil, results.indices.contains(state.results.selected) else { return false }
        let item = results[state.results.selected].item
        guard item.kind == .folder, let url = item.payload.fileURL, url.isFileURL else { return false }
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
        guard state.mode == .results, !ask.isActive, results.indices.contains(state.results.selected),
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
        // Escape closes the preview first, as in Finder; the launcher stays.
        if key == .escape, actionHost.isQuickLookShown, !ask.isActive {
            actionHost.closeQuickLook()
            return
        }
        if ask.intercept(key) { return }  // ASK HOOK: keys in ask mode; Tab on an Ask row enters it
        // Instant Send (SPEC 20): Tab lists the subject's own actions at once, whatever row is
        // selected; Escape drops the subject (after leaving a scope) before it would hide the panel.
        if subject != nil, state.mode == .results {
            if key == .tab { openSubjectActions(); return }
            if key == .escape, state.scope == nil { clearSubject(); return }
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

    // MARK: Instant Send (SPEC 20)

    /// Shows the launcher in the Instant Send state for `subject`: the header shows it with a
    /// "Send" badge, the field is empty and typing searches for where to send it. Whatever the
    /// launcher showed before is dropped. The caller puts the panel on screen.
    public func present(subject: LauncherSubject) {
        reset()
        self.subject = subject
        // Rows that take selected text as their query rank first for an abbreviation (SPEC 20).
        // Worked out once here, so a keystroke pays only a few comparisons per row.
        pipeline.subjectQueryTargets = actions.queryTargets(for: subject.item)
        redraw()
    }

    /// Drops the subject and returns to the ordinary, empty launcher (Escape does this).
    public func clearSubject() {
        guard subject != nil else { return }
        reset()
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
        let list = actions.actions(for: context(for: subject.item, listing: true))
        guard !list.isEmpty else { return }
        actionItem = subject.item
        actionRow = 0
        levels = []
        push(ActionLevel(title: LauncherController.actionsTitle(for: subject.item), actions: list))
    }

    // MARK: Actions

    private func context(for item: Item, listing: Bool = false, updates: NoticeUpdate? = nil) -> ActionContext {
        ActionContext(item: item, query: effectiveQuery, host: actionHost, listing: listing, modifiers: returnModifiers,
                      updateNotice: updates)
    }

    /// The keys held with the Return being handled (`sendSelection(modifiers:)`); empty otherwise.
    private var returnModifiers: ActionModifiers = []

    /// ⌘Return, ⌥Return or ⌘⌥Return with files held and a folder row selected: moves, copies or
    /// makes an alias there at once (SPEC 24, `FileFiling.operation(for:)`), the keys being the
    /// deliberate choice the confirmation would otherwise ask for. False (nothing done) anywhere
    /// else, so the key keeps its usual meaning (⌘Return: ask mode).
    @discardableResult
    public func sendSelection(modifiers: ActionModifiers) -> Bool {
        // Never in ask mode: the row under the prompt is not what ⌘Return is aimed at there.
        guard subject != nil, !ask.isActive, state.mode == .results, state.scope == nil, FileFiling.operation(for: modifiers) != nil,
              results.indices.contains(state.results.selected), results[state.results.selected].item.kind == .folder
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
            enterScope(scope, text: text, typedWord: nil)
            textChanged(text)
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
        if let n = noticeState, n.depth == levels.count { runNoticeAction(action); return }
        run(action, on: item, position: actionRow)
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
    private func run(_ action: Action, on item: Item, position: Int, learns: Bool = true) {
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
        }))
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
                                    date: clock.now())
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

    // MARK: Show, hide and reset

    /// The panel was just put on screen. Providers that depend on the state of the machine
    /// (running apps, mounted disks) take it as the cue to look again, in the background.
    public func launcherDidShow() {
        pipeline.launcherDidShow()
        // Not over a subject just picked up: that show is about the subject; the failure waits.
        if subject == nil, let missed = missedFailure {
            missedFailure = nil
            noticeSerial += 1
            show(missed.notice, title: missed.title, on: missed.item, position: missed.position, serial: noticeSerial)
        }
    }

    private func requestHide() {
        if let onRequestHide { onRequestHide() } else { reset() }
    }

    /// Back to the empty state, done at hide time so the next show has nothing to compute.
    public func reset() {
        ask.reset()  // ASK HOOK: hiding ends ask mode and forgets its prompt and chips
        clearNotice()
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pushRows()
        CATransaction.commit()
    }
}
