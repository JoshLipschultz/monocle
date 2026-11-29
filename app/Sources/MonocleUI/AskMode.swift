import AppKit
import MonocleCore

// Ask mode's glue (SPEC 15, SPEC 21): how the launcher enters and leaves it, what each key does in
// it, and where its panel goes. The launcher calls in through a handful of lines marked
// "ASK HOOK" in LauncherController, LauncherContentView and PanelController; everything else is
// here, in AskPanelView.swift (the drawing) and in MonocleCore/AskSession.swift (the state).
//
// Entering:
// - Tab on an "Ask Claude" / "Ask Gemini" row: that assistant, with the typed text.
// - ⌘Return from the results: the default assistant, with the typed text.
// - Typing "ask", "claude" or "gemini" (as the user spells them) and a space: the text after it.
// - "Ask Claude about this" in a file's or folder's Tab list: Claude, with the item as a chip.
// An Instant Send subject of files or folders rides along as chips (all of them, also "3 items").
// With files held, Tab and ⌘Return on the assistant's own row (its app, or an Ask row) enter ask
// mode for it with an empty prompt; Tab on any other row still lists the subject's actions.
// Selected text keeps ask mode out altogether: wave 4's send hook hands "claude <question>" over
// with the selection quoted under it, and the selection never reaches a prompt or the recents.
//
// In ask mode: Return hands the prompt over (`AskHandoff.submit`), ⌥Return switches assistant,
// Escape returns to search with the text kept, Backspace in the empty prompt removes the last chip
// (then leaves), ⇧Tab goes back to the search ask mode was entered from, keeping the prompt and
// chips for the next entry, and ↑↓ / Return / Tab pick a recent prompt (all of them while the
// field is empty, those containing the typed text otherwise).

@MainActor
public final class AskMode: NSObject, NSTextViewDelegate {
    /// The recent rows' symbol.
    public static let recentSymbol = "clock.arrow.circlepath"
    /// The trailing text of the default assistant's Ask row: ⌘Return enters ask mode with it.
    public static let commandReturnHint = "\u{2318}\u{21A9}"

    private unowned let launcher: LauncherController
    /// The hand-off, published by MonocleAI. Without it ask mode never starts.
    public var handoff: (any AskHandoff)? {
        didSet {
            handoff?.onAskAbout = { [weak self] assistant, attachment in
                self?.enterAbout(assistant, attachment) ?? false
            }
            prewarmIcons()
            // The recent prompts are read from disk here, when the hand-off is wired, not on the
            // keystroke that enters ask mode ("claude ").
            _ = handoff?.recents.prompts
        }
    }

    /// The session on screen, or nil outside ask mode.
    public private(set) var session: AskSession?
    public var isActive: Bool { session != nil }
    /// The panel, while ask mode is on (and kept for the next time).
    public private(set) var panel: AskPanelView?
    /// Prompt and chips kept by ⇧Tab for the next entry.
    public private(set) var parked: AskSession?
    /// The search that was in the field when ask mode was entered by Tab, ⌘Return or "Ask Claude
    /// about this": ⇧Tab puts it back, so another result of the same search can be picked.
    private var entryQuery = ""
    /// Whether the prompt started empty (Tab or ⌘Return on Claude's own row with files held, "Ask
    /// Claude about this"): Escape on a still-blank prompt then puts back the search, not nothing.
    private var enteredBlank = false
    /// The search ⇧Tab put back: entering again with that same text brings the parked prompt back.
    private var restoredQuery: String?
    /// The prompt's own undo stack (`undoManager(for:)`), emptied whenever the prompt is replaced
    /// and when ask mode ends: ⌘Z never reaches an earlier session's text (hiding forgets everything).
    let promptUndo = UndoManager()
    /// A keyword that does not enter ask mode while it stays the field's first word: the text
    /// Escape or Backspace put back ("claude code") must stay text.
    private var suppressedWord: String?
    private var matcher: (overrides: [KeywordOverride], keywords: [ProviderKeyword], value: AskKeywordMatcher)?

    init(launcher: LauncherController) {
        self.launcher = launcher
        super.init()
    }

    // MARK: Hooks the launcher calls

    /// The field's text changed (LauncherController.textChanged). True when ask mode took it:
    /// the text starts with an ask keyword and a space.
    public func interceptText(_ typed: String, mayEnter: Bool) -> Bool {
        if isActive { return true }
        guard mayEnter, launcher.mode == .results, launcher.scope == nil, !subjectKeepsAskOut, let handoff else { return false }
        if let word = suppressedWord {
            let first = typed.prefix { $0 != " " }
            if first.compare(word, options: .caseInsensitive) == .orderedSame { return false }
            suppressedWord = nil
        }
        // Nothing to look up in text without a space (most keystrokes).
        guard typed.contains(" "), let match = keywordMatcher().match(typed) else { return false }
        // An input method is composing in the search field: its text is not final yet.
        if launcher.content.hasMarkedText { return false }
        guard let assistant = chooseAssistant(match.assistant, handoff: handoff) else { return false }
        return enter(assistant, prompt: match.rest, entry: .keyword(match.typedWord))
    }

    /// A key reached the launcher (LauncherController.handle). True when ask mode took it.
    public func intercept(_ key: LauncherKey) -> Bool {
        if isActive {
            handleAskKey(key)
            return true
        }
        guard key == .tab, launcher.mode == .results, let handoff, let item = launcher.selectedItem else { return false }
        if launcher.subject != nil {
            // Instant Send: Tab lists the subject's actions (SPEC 20), except on the row of an
            // assistant that takes the files ("claude" Tab): ask mode, the files as chips.
            guard let target = subjectTarget(item) else { return false }
            return enter(target.assistant, prompt: target.prompt, entry: .other)
        }
        guard let assistant = AskAssistant.of(askRow: item), handoff.isAvailable(assistant) else { return false }
        return enter(assistant, prompt: item.payload.text ?? launcher.itemQuery, entry: .other)
    }

    /// The files and folders an Instant Send subject brings in as chips; empty without one, and for text.
    private var subjectAttachments: [AskAttachment] { launcher.subject?.attachments ?? [] }

    /// Selected text is held: ask mode stays out (keyword, Tab, ⌘Return, the row decorations).
    /// Wave 4's send hook sends "claude <question>" with the selection quoted under the question;
    /// ask mode would drop the selection, or put it where the recent prompts would keep it.
    private var subjectKeepsAskOut: Bool { launcher.subject != nil && subjectAttachments.isEmpty }

    /// The assistant a result row stands for: an Ask row's, or the assistant's own app (its
    /// bundle as Launch Services reported it at start; a stored value, nothing is looked up).
    func assistant(of item: Item) -> AskAssistant? {
        if let a = AskAssistant.of(askRow: item) { return a }
        guard item.kind == .app, let url = item.payload.fileURL, let handoff else { return nil }
        let path = url.standardizedFileURL.path
        return AskAssistant.allCases.first { handoff.applicationURL(for: $0)?.standardizedFileURL.path == path }
    }

    /// With files held: the row of an installed assistant that takes them, and the prompt to
    /// start with (an Ask row's question; empty on the app's row, whose name was typed to find
    /// it). nil for every other row and without files.
    private func subjectTarget(_ item: Item) -> (assistant: AskAssistant, prompt: String)? {
        guard !subjectAttachments.isEmpty, let handoff, let assistant = assistant(of: item),
              assistant.takesFiles, handoff.isAvailable(assistant) else { return nil }
        return (assistant, AskAssistant.of(askRow: item) != nil ? (item.payload.text ?? "") : "")
    }

    /// ⌘Return in the panel (PanelController). In ask mode it hands the prompt over; in the results
    /// it enters ask mode with the default assistant and the typed text.
    public func commandReturn() -> Bool {
        if isActive {
            // An input method is composing: the key is its to take (the composition is not in the prompt yet).
            if panel?.textView.hasMarkedText() == true { return false }
            submit()
            return true
        }
        guard launcher.mode == .results, launcher.scope == nil, !subjectKeepsAskOut, let handoff else { return false }
        // With files held and the assistant's own row selected ("claude" ⌘Return): that assistant,
        // and not the typed name as the prompt.
        if let item = launcher.selectedItem, let target = subjectTarget(item) {
            return enter(target.assistant, prompt: target.prompt, entry: .other)
        }
        guard let assistant = chooseAssistant(nil, handoff: handoff) else { return false }
        return enter(assistant, prompt: launcher.itemQuery, entry: .other)
    }

    /// Whether a key-down is ⌘Return (Command alone, Return or Enter).
    public nonisolated static func isCommandReturn(modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        modifiers.intersection([.command, .option, .control, .shift]) == .command
            && (characters == "\r" || characters == "\u{3}")
    }

    /// The Ask rows say how to enter ask mode (ask mockup 1): a chevron on both, "⌘↩" on the default
    /// assistant's. Called with the visible rows (LauncherController.rowModels).
    /// With files held, the chevron marks the rows where Tab enters ask mode (the assistant's app
    /// and Ask rows); with selected text held, nothing is drawn (Tab lists the subject's actions).
    public func decorate(_ rows: inout [RowModel], items: [Candidate], range: Range<Int>) {
        guard let handoff, !subjectKeepsAskOut else { return }
        let holdsFiles = launcher.subject != nil
        lazy var preferred = chooseAssistant(nil, handoff: handoff)   // only for an Ask row on screen
        for i in rows.indices where range.lowerBound + i < items.count {
            let item = items[range.lowerBound + i].item
            if holdsFiles {
                guard let target = subjectTarget(item) else { continue }
                rows[i].browsable = true
                if AskAssistant.of(askRow: item) != nil, target.assistant == preferred { rows[i].subtitle = AskMode.commandReturnHint }
                continue
            }
            guard let assistant = AskAssistant.of(askRow: item) else { continue }
            rows[i].browsable = true
            if assistant == preferred { rows[i].subtitle = AskMode.commandReturnHint }
        }
    }

    /// The launcher drew (an icon arrived, the index changed, the theme changed): ask mode draws instead.
    public func refresh() {
        guard isActive else { return }
        if let panel { restyle(panel) }
        redraw()
    }

    /// Kinds whose rows keep LaunchBar's item header although they are about the text (ask
    /// mockup 1): ask mode has its own field. The launcher's `textModeKinds` leaves them out.
    public static let itemHeaderKinds: Set<ItemKind> = [.askPrompt]

    /// The name an Ask row shows, in its row and in the header: "Ask Claude" (ask mockup 1; the
    /// typed text is already in the header). MonocleAI's title is "Ask Claude: <text>". nil for
    /// any other row.
    public static func shownTitle(of item: Item) -> String? {
        AskAssistant.of(askRow: item).map { "Ask \($0.displayName)" }
    }

    /// Hidden or reset: everything goes, the parked prompt too.
    public func reset() {
        parked = nil
        restoredQuery = nil
        suppressedWord = nil
        guard isActive else { return }
        teardown()
    }

    // MARK: Entering and leaving

    private func chooseAssistant(_ wanted: AskAssistant?, handoff: any AskHandoff) -> AskAssistant? {
        if let wanted { return handoff.isAvailable(wanted) ? wanted : nil }
        let preferred = handoff.defaultAssistant
        if handoff.isAvailable(preferred) { return preferred }
        return handoff.isAvailable(preferred.other) ? preferred.other : nil
    }

    private func keywordMatcher() -> AskKeywordMatcher {
        let provider = launcher.pipeline.providers.first { $0.id == AskAssistant.providerID }
        let keywords = provider?.keywords ?? []
        let overrides = launcher.pipeline.keywordOverrides
        if let m = matcher, m.overrides == overrides, m.keywords == keywords { return m.value }
        let value = AskKeywordMatcher(keywords: keywords, overrides: overrides)
        matcher = (overrides, keywords, value)
        return value
    }

    private func enterAbout(_ assistant: AskAssistant, _ attachment: AskAttachment) -> Bool {
        guard let handoff, handoff.isAvailable(assistant) else { return false }
        if var s = session {
            // Already asking: the file joins the chips.
            s.attach(attachment)
            session = s
            redraw()
            return true
        }
        return enter(assistant, prompt: "", entry: .other, attachments: [attachment])
    }

    /// Ask mode on, for `assistant`, with `prompt` in the field. A parked session (⇧Tab) comes back
    /// with its chips, and its prompt when nothing new was typed.
    @discardableResult
    func enter(_ assistant: AskAssistant, prompt: String, entry: AskSession.Entry, attachments: [AskAttachment] = []) -> Bool {
        guard let handoff else { return false }
        var chips = parked?.attachments ?? []
        var text = prompt
        // An Instant Send subject's files and folders ride along (every one of "3 items"). Selected
        // text never gets here (`subjectKeepsAskOut`): SPEC 20 keeps a selection only while the panel
        // is open, and a prompt is remembered once it is handed over.
        chips += subjectAttachments
        // A prompt parked by ⇧Tab comes back when nothing new was typed: no text, or the very search
        // ⇧Tab put back. New words are a new prompt (the parked chips still come along).
        if let kept = parked?.prompt, !AskSession.isBlank(kept),
           AskSession.isBlank(text) || AskSession.trimmed(text) == restoredQuery.map(AskSession.trimmed) { text = kept }
        restoredQuery = nil
        entryQuery = entry == .other ? launcher.itemQuery : ""
        enteredBlank = AskSession.isBlank(text)
        chips += attachments
        let available = Set(AskAssistant.allCases.filter { handoff.isAvailable($0) })
        var limits: [AskAssistant: Int] = [:]
        for a in AskAssistant.allCases { limits[a] = handoff.prefillLimit(for: a) }
        let s = AskSession(assistant: assistant, prompt: text, attachments: chips, entry: entry, available: available,
                           recents: handoff.recents.prompts, maxRecentRows: launcher.content.list.visibleRows,
                           prefillLimits: limits)
        parked = nil
        session = s
        prewarmIcons()      // the apps' paths are known only once the providers started
        let panel = install()
        panel.setPrompt(text)
        promptUndo.removeAllActions()
        redraw()
        if let window = launcher.content.window { window.makeFirstResponder(panel.textView) }
        return true
    }

    /// Puts the panel over the launcher's body, styled like it.
    private func install() -> AskPanelView {
        let content = launcher.content
        let p: AskPanelView
        if let existing = panel {
            p = existing
            restyle(p)
        } else {
            p = AskPanelView(style: content.style, layout: content.layout, scale: content.scale)
            p.textView.delegate = self
            p.onRemoveChip = { [weak self] i in self?.removeChip(at: i) }
            p.onClickRecent = { [weak self] i in self?.pickRecent(i) }
            p.onHoverRecent = { [weak self] i in self?.hoverRecent(i) }
            panel = p
        }
        if p.superview !== content { content.addSubview(p, positioned: .above, relativeTo: nil) }
        p.frame = content.bounds
        p.isHidden = false
        content.field.superview?.isHidden = true     // the launcher's body: header, field and rows
        return p
    }

    /// The launcher's look, when it changed (a theme switched while asking, or since the last time).
    private func restyle(_ p: AskPanelView) {
        let content = launcher.content
        if p.style.theme != content.style.theme || p.scale != content.scale || p.style.material != content.style.material {
            p.apply(style: content.style, layout: content.layout, scale: content.scale)
        }
    }

    /// Ask mode off. The launcher's own body comes back at its own height; the caller puts text in the field.
    private func teardown() {
        session = nil
        enteredBlank = false
        let content = launcher.content
        if let panel {
            if let window = content.window, window.firstResponder === panel.textView { window.makeFirstResponder(nil) }
            panel.removeFromSuperview()
            // Kept for the next time, holding nothing of this one: no prompt, chips or recent rows.
            panel.clear()
        }
        promptUndo.removeAllActions()
        content.field.superview?.isHidden = false
        setHeight(content.preferredHeight(rows: content.list.shownRowCount))
        if let window = content.window {
            window.makeFirstResponder(content.field)
            content.styleFieldEditor()
        }
    }

    /// Back to search with `text` in the field. A keyword at its start, an ask keyword or a search
    /// engine's ("ebay lego prices …"), is held back while it stays the first word, so the text
    /// stays text: Escape never moves the prompt into a website's scope (SPEC 21, SPEC 14).
    private func leave(to text: String) {
        teardown()
        suppressedWord = keywordMatcher().match(text).map { $0.typedWord } ?? Self.firstWordIfKeyword(text, matcher: keywordMatcher())
        launcher.restoreText(text)
    }

    /// "claude" alone (Backspace put back the keyword without its space): typing a space must not enter again.
    private static func firstWordIfKeyword(_ text: String, matcher: AskKeywordMatcher) -> String? {
        guard !text.contains(" "), !text.isEmpty else { return nil }
        return matcher.match(text + " ") != nil ? text : nil
    }

    private func setHeight(_ h: CGFloat) {
        let content = launcher.content
        let size = NSSize(width: content.style.theme.window.width, height: h)
        if let onChange = content.onPreferredHeightChange, content.window != nil { onChange(h) }
        if content.frame.size != size { content.setFrameSize(size) }
        panel?.frame = content.bounds
    }

    // MARK: Drawing

    private func redraw() {
        guard let session, let panel else { return }
        let icons = launcher.icons
        var mark: CGImage?
        if let url = handoff?.applicationURL(for: session.assistant) {
            mark = icons.headerImage(for: .fileIcon(path: url.path))
        }
        let recentIcon = session.shownRecents.isEmpty ? nil : icons.image(for: .symbol(AskMode.recentSymbol))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let h = panel.show(session, mark: mark, recentIcon: recentIcon)
        setHeight(h)
        panel.displayNow()
        CATransaction.commit()
    }

    private func prewarmIcons() {
        guard let handoff else { return }
        let icons = AskAssistant.allCases.compactMap { handoff.applicationURL(for: $0) }.map { ItemIcon.fileIcon(path: $0.path) }
        launcher.icons.prewarm(icons + [.symbol(AskMode.recentSymbol)])
        launcher.icons.prewarmHeader(icons)
    }

    // MARK: Keys in ask mode

    private func handleAskKey(_ key: LauncherKey) {
        guard var s = session else { return }
        switch key {
        case .returnKey:
            // A highlighted recent row goes into the field; otherwise the prompt is handed over.
            // (The session highlights a row on its own only while the prompt and chips are empty.)
            if s.selectedRecent != nil { acceptRecent() } else { submit() }
            return
        case .tab:
            if s.selectedRecent != nil { acceptRecent() }
            return
        case .backTab:
            parked = s
            restoredQuery = entryQuery
            leave(to: entryQuery)
            return
        case .escape:
            // A prompt that started and stayed blank gives back the search it was entered from
            // ("claude" Tab with files held): Escape keeps the text (SPEC 21).
            leave(to: enteredBlank && AskSession.isBlank(s.prompt) && s.entry == .other ? entryQuery : s.searchText())
            return
        case .up, .pageUp, .home:
            guard s.moveRecentSelection(by: key == .up ? -1 : -s.shownRecents.count) else { return }
        case .down, .pageDown, .end:
            guard s.moveRecentSelection(by: key == .down ? 1 : s.shownRecents.count) else { return }
        case .commandDigit(let n):
            guard s.shownRecents.indices.contains(n - 1) else { return }
            s.selectRecent(n - 1)
            session = s
            acceptRecent()
            return
        case .deleteBackwardInEmptyField:
            switch s.deleteBackwardInEmptyPrompt() {
            case .removedChip: break
            case .leave:
                leave(to: s.searchText(byBackspace: true))
                return
            }
        }
        session = s
        redraw()
    }

    /// ⌥Return: the other assistant; prompt, chips and caret stay.
    public func switchAssistant() {
        guard var s = session, s.switchAssistant() else { return }
        session = s
        redraw()
    }

    private func acceptRecent() {
        guard var s = session, s.acceptSelectedRecent() else { return }
        session = s
        panel?.setPrompt(s.prompt)
        promptUndo.removeAllActions()     // the stack's ranges were of the replaced text
        redraw()
    }

    private func pickRecent(_ index: Int) {
        guard var s = session else { return }
        s.selectRecent(index)
        session = s
        acceptRecent()
    }

    private func hoverRecent(_ index: Int) {
        guard var s = session, s.selectedRecent != index else { return }
        s.selectRecent(index)
        session = s
        redraw()
    }

    private func removeChip(at index: Int) {
        guard var s = session else { return }
        s.removeAttachment(at: index)
        session = s
        redraw()
    }

    /// Return: hand the prompt over. On success the prompt joins the recent ones and the panel
    /// hides; otherwise the hint line says why.
    public func submit() {
        guard var s = session, let handoff else { return }
        guard let request = s.request else { return }
        let outcome = handoff.submit(request, host: launcher.actionHost)
        switch outcome {
        case .dismiss:
            if !AskSession.isBlank(request.prompt) { handoff.recents.record(request.prompt) }
            if let hide = launcher.onRequestHide { hide() } else { launcher.reset() }
        case .failed, .notice:
            // Ask mode's hint line is its one place for a notice; a fix or undo has no row here.
            s.setNotice(outcome.notice?.message)
            session = s
            redraw()
        case .keepOpen, .setQuery, .showActions:
            break
        }
    }

    // MARK: Text

    /// Sets the prompt as if typed. For tests.
    public func typePrompt(_ text: String) {
        guard let panel else { return }
        panel.setPrompt(text)
        promptUndo.removeAllActions()
        promptChanged()
    }

    public func textDidChange(_ notification: Notification) { promptChanged() }

    /// The prompt's own undo stack, not the panel's (which lives as long as the app).
    public func undoManager(for view: NSTextView) -> UndoManager? { promptUndo }

    private func promptChanged() {
        guard var s = session, let panel else { return }
        s.prompt = panel.textView.string
        session = s
        redraw()
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let event = NSApp.currentEvent
        let isRepeat = event?.type == .keyDown && event?.isARepeat == true
        return perform(commandSelector, modifiers: event?.modifierFlags ?? [], hasMarkedText: textView.hasMarkedText(),
                       isRepeat: isRepeat)
    }

    /// What a key-binding selector does in the prompt. The text view inserts text and moves the
    /// caret itself; these are the keys ask mode takes over. Internal for tests.
    @discardableResult
    func perform(_ selector: Selector, modifiers: NSEvent.ModifierFlags = [], hasMarkedText: Bool = false,
                 isRepeat: Bool = false) -> Bool {
        guard let session, let panel else { return false }
        switch selector {
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            // ⌥Return; a held one switches once, not on every auto-repeat.
            if !isRepeat { switchAssistant() }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            // ⇧Return (and ⌃Return below) starts a new line; Return hands the prompt over.
            if modifiers.contains(.shift) { return false }
            // A held Return (that picked a recent prompt, say) never hands anything over.
            if !isRepeat { handleAskKey(.returnKey) }
            return true
        case #selector(NSResponder.insertLineBreak(_:)):
            panel.textView.insertText("\n", replacementRange: panel.textView.selectedRange())
            return true
        case #selector(NSResponder.insertTab(_:)):
            handleAskKey(.tab)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            handleAskKey(.backTab)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            handleAskKey(.escape)
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            // In a prompt of several lines the arrows move the caret.
            guard !session.shownRecents.isEmpty, panel.lineCount <= 1, !session.prompt.contains(where: \.isNewline) else { return false }
            handleAskKey(selector == #selector(NSResponder.moveUp(_:)) ? .up : .down)
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            guard !hasMarkedText, panel.textView.string.isEmpty, panel.textView.selectedRange().length == 0 else { return false }
            handleAskKey(.deleteBackwardInEmptyField)
            return true
        default:
            return false
        }
    }
}
