# Wave 6 plan (from the ideation workflow, 28 Nov)

## Rationale

This wave aims to make Monocle a daily driver along three lines.

1. **Act on things without leaving the keyboard.** File rows get Move to…, Copy to… and Make Alias in…, with undo. Held text gets Instant Calculate, transforms and prompt templates. Repos get developer project rows, and the Shortcuts library becomes rows.
2. **Make the panel feel like it remembers you.** The empty field shows recent picks, the last input is kept for a while, and hand-assigned abbreviations always win.
3. **Never feel broken.** Failures and No Results get honest reasons with fix rows. The signing identity stops being lost on each rebuild, so permission grants survive. The first key typed after the hotkey is never lost or turned into 'ß'.

The features reinforce each other:
- The new feedback line (Stream C) is what Move/Copy's Undo row and every failure use.
- Prompt templates, transforms and the calculator share one list for held text.
- Recents and abbreviations both build on LearningKit.

The wave is 12 features: 7 S, 5 M, 0 L. The L items (collect-and-act, scripts) wait until Move/Copy and multi-item targets have landed.

**Your Tab request.** `LauncherState` already sends Tab in any action list back to the results. Two paths were not covered: Tab on an engine or fallback row enters a search scope with no Tab back out, and ask mode keeps Tab for itself. Both are written as acceptance criteria under retain-last-input in Stream C, the stream that owns `LauncherController`.

**Streams are split by the hub file each one owns.**
- C owns `LauncherController`, `LauncherState` and the new `ActionOutcome.notice` seam.
- B owns `InstantSendTargets` and MonocleAI.
- A owns `ActionHost`, the file-filing actions and the index update.
- D owns `Package.swift`, the composition root (`Sources/Monocle/Modules.swift`) and FileIndexKit.
- E owns `make_app.sh`, the update path and the hotkey and first-key path.

**Your decision needed: Replace Selection.** It writes text into another app, so it is close to auto-paste, which §13 holds for your say-so. In this wave Return copies everywhere, and ⌥Return to replace is under "later".

**Testing.** All acceptance criteria run headless, against fakes or temporary folders. Agents never act on real files, install the update, create the certificate or show windows. You run the one-off certificate script and the first Install Update yourself.

## Streams

### Stream A: File filing (Move/Copy/Alias with undo)
Features: move-copy-to-folder

A owns the ActionHost filing methods and SystemActionHost's filing implementation in StatusMenu.swift. Every new ActionHost method is added in a protocol extension with a default implementation, so RecordingActionHost, WritingActionHost and PickyHost keep compiling.

A builds on C's ActionOutcome.notice seam. That seam lands first, in the same file, as a tiny change agreed at the start of the wave. A merges after C.

In InstantSendTargets.swift, A only replaces moveOrCopy and folderTarget (around lines 97–145) with calls to FileFiling, and merges after B.

In IndexBridge.swift, A adds applyMove while D adds the project-flag read: separate functions.

In ActionsKit StandardActions.swift, C adds searchWords values: small and additive.

### Stream B: Held text: Instant Calculate, transforms, prompt templates
Features: instant-calculate, text-actions, prompt-templates

B owns InstantSendTargets.swift's text paths. New code goes in InstantSendTextTargets.swift, and textActions delegates to it. B merges first on that file, then A (the folder region), then D (one sendAction case for shortcuts).

B owns MonocleAI and MonocleSettingsUI/ModuleFields.swift for this wave. The Prompts table lives in the Assistants Features pane, not Index & Keywords, so it avoids C's KeywordsPage.

B adds the TextKit dependency to app/Package.swift, a single line. D owns that file and merges B's line.

The ActionHost additions (showLargeType, speak) are default-extension methods, merged after C's seam. LargeTypeWindow is a new file.

### Stream C: Panel state: notices, No Results, recents, kept input, abbreviations, Tab completeness
Features: helpful-no-results, empty-state-recents, retain-last-input, hand-assigned-abbreviations

C owns MonocleUI/LauncherController.swift, MonocleCore/LauncherState.swift, ResultListView.swift, LauncherContentView.swift, KeywordCatalog.swift, LearnedRanker.swift, KeywordsPage.swift, GeneralPane.swift and MonocleCore/Settings.swift.

On day one, C publishes the ActionOutcome.notice / ActionNotice seam in MonocleCore/Actions.swift. A and B depend on it.

E may add one lastSeenBuild field to Settings.swift, and possibly a one-line normalizer hook in the field key path: both append-only.

Inside C, do the work in this order: notice seam → helpful-no-results → retain-last-input (includes the Tab-toggle fixes) → empty-state-recents (precedence: retained input wins) → abbreviations.

### Stream D: New sources: developer projects and Shortcuts
Features: dev-projects, shortcuts-items

D owns app/Package.swift, Sources/Monocle/Modules.swift (new MonocleProjects and MonocleShortcuts modules, registered before ActionsModule) and FileIndexKit (Crawler, Rules, EntryTable, Snapshot).

No other stream touches the engine or the crawler in this wave. kind-date-filters is deferred for exactly this reason.

D adds one sendAction case to InstantSendTargets.swift last, after B and A.

FilesProvider's duplicate-row suppression for projects is a small hook. C only reads status from FilesProvider, in a different function.

### Stream E: App infrastructure: signing, updates, first-key safety
Features: stable-signing-updates, first-keystroke-safety

E owns make_app.sh, the new scripts, AppDelegate, HotkeyCenter, PanelController and the menu part of StatusMenu.swift. A and B edit only SystemActionHost in that same file, in a separate class region.

E adds the new files UpdateInstaller.swift, WhatsNewWindow.swift and FirstKeyNormalizer.swift.

E's edits to C's files are append-only: one Settings field, and at most one line in LauncherController's field key path.

Agents never run make_signing_identity.sh, never sign for real (tests use --no-sign or a fake `security` on PATH), and never replace /Applications or relaunch.


## Features

### [C] Helpful No Results and inline error states (`helpful-no-results`)

**Story.** When nothing matches or an action fails, I see in one line why, and a row that fixes it, instead of a silent failure or an error that only reaches the log.

**Design.** **The seam (owned by C, built first, the same day).** In `MonocleCore/Actions.swift`, add `ActionOutcome.notice(ActionNotice)`.
- `ActionNotice` has: `style` (`.success` or `.failure`), `message` (one sentence, sentence case, no full stop), an optional `symbol`, an optional `fix: Action` and an optional `undo: Action`.
- `.failed(String)` stays as sugar for a failure notice with no fix.
- New `ActionHost` methods get default implementations in a protocol extension, so `RecordingActionHost`, `SystemActionHost` and the test hosts keep compiling. Stream A adds the file methods.

**What the panel does with a notice.** `LauncherController.run` handles it.
- **Failure:**
  - The panel stays open and the item's row stays selected.
  - A 2-cycle horizontal shake of about 6 pt over 0.25 s plays on the row layer. It is skipped with Reduce Motion.
  - The header subtitle shows the message in the system red.
  - If there is a fix, it appears as the only row under the header ('Open Privacy & Security Settings', with a › style). Return runs it, and Escape or any typing clears the notice.
- **Success:**
  - The header shows the message dimmed ('Moved to Invoices').
  - If there is an undo, a row 'Undo · ⌘Z' shows. ⌘Z or Return on that row runs it, for 6 s or until the panel hides.
- Notices never draw on keystrokes. They are set once from the outcome and cleared on the next text change.

**No Results.**
- When the merged results are empty for non-empty text outside a scope, the pipeline's existing fallback rows (§16) are followed by:
  - 'Ask Claude "…"', when Claude is installed. It uses the ask-mode entry, so Tab enters ask mode.
  - At most one honest reason row, computed from cached state at the moment results come back empty, never per keystroke:
    - 'Files aren't searched · Turn on in Settings…', when the Files module is off.
    - '<Folder> isn't readable · Open Privacy Settings…', when a chosen folder last failed with EPERM. FilesProvider already knows this from its crawl.
    - 'Still indexing · 12,400 files so far', while a crawl runs. It has no action.
- The header shows 'No Results' as today, with the typed text in small capitals.

**Remembered denials.**
- When Finder automation was denied (errAEEventNotPermitted, -1743), the Instant Send hold opens the launcher with a failure notice: 'Monocle can't read Finder's selection' with the fix row 'Allow in Privacy & Security…'. It does not silently show an empty launcher.
- The denial flag lives in memory and in `Settings.instantSend.lastFinderDenial`. It is cleared when a read succeeds.

**Latency.**
- The reason rows read flags that are already cached (O(1)).
- The No Results path adds no allocation when there are results.

**Acceptance.**
- An action returning .notice(failure with fix) leaves the panel visible (onRequestHide not called), the header subtitle carries the message, the single row is the fix, and Return runs the fix (UITests with RecordingActionHost).
- A success notice with undo shows an 'Undo · ⌘Z' row; ⌘Z within 6 s (fake clock) runs undo; after 6 s or on reset() it is gone.
- Typing any character after a notice clears it and shows normal results.
- With FilesModule disabled, an unmatched query yields fallback rows + 'Ask Claude' + exactly one 'Files aren't searched' row; with files enabled and indexed, no reason row appears.
- A provider-reported unreadable folder produces the '<Folder> isn't readable' row whose action calls host.openURL with the Privacy_AllFiles/FilesAndFolders settings URL (recorded, not executed).
- A fake SelectionKit returning a -1743 denial makes the hold present a failure notice instead of an empty launcher.
- Existing .failed(String) call sites compile unchanged and render as a failure notice; all current UITests pass.
- Keystroke benchmark in MonocleUITests shows no regression (>2%) for queries with results.

**Files.** MonocleCore/Actions.swift (ActionOutcome.notice, ActionNotice, ActionHost default-extension), MonocleUI/LauncherController.swift (run outcome, notice state, ⌘Z), MonocleUI/LauncherContentView.swift (header subtitle style, shake), MonocleCore/QueryPipeline.swift (empty-result fallback reason hook), MonocleFiles/FilesProvider.swift (expose readability/indexing status read-only), MonocleSelection/InstantSendController.swift (denial notice, small)

### [C] Recent items when the field is empty (`empty-state-recents`)

**Story.** When I open Monocle and have not typed yet, my last few picks are there to arrow to, Quick Look or act on, without the panel feeling busy.

**Design.** **Setting.** General > 'Show recent items when nothing is typed'. On by default.

**What shows.**
- Up to 6 rows, below an empty header with the 'Monocle' placeholder: the most recent distinct picked items (apps, files, folders, settings panes, engine searches by engine only).
- Never clipboard entries, ask prompts or held Instant Send subjects.
- The rows are dimmed (secondary label colour, icons at 0.85 opacity), and a small section header reads 'Recent'.
- Items whose file no longer exists are dropped.

**Keys.**
- There is no selection at first, so Return does nothing (it is not a pick).
- ↓ selects the first row. After that, Return, Tab (actions), Space (Quick Look) and → (browse a folder) work as on any row.
- ↑ with no selection is retain-last-input's recall.
- Typing replaces the list instantly.
- With an Instant Send subject held, the list does not show this wave.

**Computation.**
- At hide time, in `reset()`, LearnedRanker returns `recentItems(limit: 6)` from the usage records it already keeps (last-used date per item). Rows are rebuilt from cached `Item`s, so the next show draws a precomputed list with no work.
- A pick made from the recents list is recorded with an empty query and a 'recents' origin flag, so it does not teach a bare query.

**Learning integration.** 'Forget' in Tab on a recent row removes it from usage too (it already exists for picks).

**Acceptance.**
- After picks of Safari, then ~/dev/monocle (folder), then SPEC.md, reset() then show yields recents [SPEC.md, monocle, Safari] in that order with no selection (fake clock + fake learning store).
- Return with no selection performs no action and records no pick; ↓ then Return opens SPEC.md through RecordingActionHost.
- Typing 'a' replaces the recents with normal results within the same redraw; Backspace to empty restores the recents.
- A recent file deleted from the temp index is not listed.
- With the setting off, the empty state is exactly today's (placeholder only, zero rows).
- A pick from the recents does not create a learned pick for query "" (LearnedRanker.hasMemory(of:query:"") is false).
- Clipboard and ai.prompt kinds never appear in recents.
- reset() time stays under 1 ms in the UITests benchmark with 500 usage records.

**Files.** MonocleLearning/LearnedRanker.swift (recentItems), kits/LearningKit (query over usage, if not exposed), MonocleCore/LauncherState.swift (no-selection state for recents), MonocleUI/LauncherController.swift (reset/show), MonocleUI/ResultListView.swift (dimmed style + section header), MonocleCore/Settings.swift + MonocleSettingsUI/GeneralPane.swift (toggle)

### [C] Retain the last input for a while (plus Tab-toggle completeness) (`retain-last-input`)

**Story.** If I reopen Monocle soon after closing it, what I typed is still there, selected, so Return repeats it and typing replaces it. ↑ in an empty field brings back my previous query. Tab always takes me back to where I was.

**Design.** **Setting.** General > 'Keep what you typed: Never / For 30 seconds / For 2 minutes / Always'. The default is 'For 30 seconds'.

**On hide.**
- `reset()` snapshots `{text, scope token, selected item id, top row, date}`.
- Never in ask mode, an action list, or with an Instant Send subject. Those reset as today.

**On show within the window.**
- The text is restored with all of it selected in the field, along with the scope token.
- Results are rebuilt from the cached last rows, so no requery is needed before the first frame, and the selection and scroll are restored by item id.
- Typing replaces the text, and Return runs the selected row again.

**Precedence over recents.** Restored input wins over recents. Recents show only when there is no retained input or the window has passed.

**↑ recall.**
- ↑ in an empty field with no selection puts the previous submitted query (the one a Return or pick came from) into the field, selected.
- Pressing ↑ again walks back through the last 10 queries, kept in memory only and never written to disk.
- ↓ walks forward.

**Tab completeness (your request, §23).**
1. When Tab on an engine or fallback row entered a scope, Tab again before anything is typed leaves the scope back to the results as they were (text, selection, scroll). Once text is typed in the scope, Tab opens actions on the selected row, as now.
2. Tab in every action list returns to the results. This includes nested lists, Open With sub-lists, the Instant Send subject's actions, and notice lists.

**Acceptance.**
- With 'For 30 seconds', type 'saf', select row 2, hide, advance fake clock 10 s, show: field text 'saf' fully selected, row 2 (same item id) selected, scroll top identical.
- Same at 31 s: empty field (and recents if enabled).
- 'Always' restores after a 1-day fake-clock advance; 'Never' never restores.
- Hiding from ask mode, from an action list, or with a subject held restores nothing.
- ↑ in an empty field after queries 'saf' then 'mon' (each followed by a pick) yields 'mon', then 'saf'; ↓ returns to 'mon'; the history is not in Storage (no file written).
- Tab on the Wikipedia engine row enters the scope; an immediate second Tab returns to the results with the same text, selection and top row.
- Tab in a 2-level nested action list (Open With…) returns straight to the results; Tab in the subject's action list returns to the subject's results; Tab on a failure notice returns to results.
- Show-to-first-frame benchmark with retained input is no slower than an empty show (+0.5 ms tolerance).

**Files.** MonocleCore/LauncherState.swift, MonocleUI/LauncherController.swift (reset snapshot, show restore, ↑ history, scope Tab-back), MonocleCore/Settings.swift, MonocleSettingsUI/GeneralPane.swift

### [C] Hand-assigned abbreviations and action search words (`hand-assigned-abbreviations`)

**Story.** I can pin 'ff' to a folder or 'tax' to a spreadsheet so that typing exactly that always puts it first, and find 'Move to Trash' by typing 'delete'.

**Design.** **Assigning one.**
- Tab on any item shows 'Assign Abbreviation…' (symbol: textformat.abc). It sits beside 'Forget' in LearningActions and is hidden for clipboard, calculation, text and ai.prompt kinds.
- The action list's field becomes the input, with the placeholder 'Abbreviation for <Title>'. Return saves it and the success notice reads 'Typing “ff” now opens Downloads'.
- An existing abbreviation shows instead as 'Abbreviation: ff' with a sub-list: Change… and Remove.

**Rules.**
- 1–12 characters, no spaces, case-insensitive, Unicode-folded the same way as the matcher.
- A clash with a feature keyword, engine keyword or another abbreviation shows a failure notice naming the owner ('“w” is Wikipedia's keyword'). Clashes are checked through KeywordCatalog.

**Effect.**
- When the folded query equals an abbreviation exactly, that item is pinned first: a new PinLevel above learned picks and below inline answers.
- It does not apply to prefixes. 'ff' pins and 'f' does not.
- An exact keyword that enters a scope still wins only if it was assigned first. The clash check prevents ambiguity.
- Lookup is one dictionary read per keystroke, in the LearnedRanker's rerank.

**Storage.** The `abbreviations` file in Monocle's storage: item id, title snapshot and kind. It is local only.

**Index & Keywords > Keywords.** A new 'Abbreviations' section lists the item icon, title and abbreviation, which is editable inline with the same clash check, plus a minus button.

**Action search words.** Actions gain optional `searchWords: [String]`. `actionEngine.build` matches the title or any search word, and the title is always what draws. The first set:
- trash: delete, remove, bin
- reveal: finder, show, locate
- copyPath: path
- getInfo: info, inspector
- quickLook: preview, peek
- openInTerminal: shell
- claudeCode: cc, claude

**Acceptance.**
- Assigning 'ff' to a temp folder item, then querying 'ff', yields it first even when another item has a learned exact pick for 'ff' (fake store).
- Query 'f' is unaffected by the 'ff' abbreviation.
- Assigning 'w' when Wikipedia owns 'w' returns a failure notice naming Wikipedia and stores nothing.
- Abbreviations persist across a LearnedRanker reload from the same temp Storage and are removed by Remove.
- 'Forget Everything' does not remove abbreviations (they are hand-made); 'Reset Learning' text in Settings says so.
- In a file's action list, typing 'delete' filters to 'Move to Trash'; typing 'reveal' to 'Show in Finder'; the drawn title is unchanged.
- KeywordsPage model test: an inline edit to a clashing value is rejected with the clash message.
- Per-keystroke rerank benchmark: <1 µs added with 200 abbreviations.

**Files.** MonocleLearning/LearnedRanker.swift, MonocleLearning/LearningActions.swift, MonocleLearning/LearningSettings.swift, kits/LearningKit (abbreviation table + persistence), MonocleCore/KeywordCatalog.swift (clash check incl. abbreviations), MonocleCore/Actions.swift (searchWords, C already owns this file), kits/ActionsKit/Sources/ActionsKit/Model.swift + StandardActions.swift (searchWords values only; coordinate with A), MonocleUI/LauncherController.swift (actionEngine.build with words), MonocleSettingsUI/KeywordsPage.swift

### [A] Move to… / Copy to… / Make Alias in… with folder search and undo (`move-copy-to-folder`)

**Story.** From any file row I can file it into a folder by typing a few letters of the folder's name, see the whole sentence before I commit, and undo it if I picked wrong.

**Design.** **Tab list on file and folder rows.** After 'Show in Finder', three rows with a ›:
- 'Move to…' (folder.badge.arrow)
- 'Copy to…' (doc.on.doc)
- 'Make Alias in…' (arrowshape.turn.up.right)

**The destination list.**
- Choosing one shows `.showActions` titled as a sentence: 'Move “Report.pdf” to…'.
- The rows are indexed folders. With the field empty, recent destinations come first: up to 8, from LearningKit picks recorded with the query key 'monocle.dest'. Typing filters all indexed folders with the same matcher, and the parent folder name is drawn dimmed when names clash.
- The source's own parent and the item itself (or its descendants, for a folder) are excluded.
- → on a destination browses into it, to pick a subfolder.
- Return performs the operation. The header sentence updates with the selection: 'Report.pdf → Move to → Invoices'.

**Instant Send folder target.** The existing `moveOrCopy` in InstantSendTargets is replaced by `FileFiling.actions(files:into:)`.
- Return on a folder offers the list 'Move Here', 'Copy Here', 'Make Alias Here' as today. The existing confirmation step remains.
- ⌘Return moves at once, ⌥Return copies, and ⌘⌥Return makes an alias. These are key modifiers on the send action, passed through `ActionContext.modifiers` (a new field with a default of []).

**Name clashes.** When the destination holds the same name, a sub-list appears:
- 'Replace “Report.pdf”' (moves the existing one to the Trash first, so it is undoable)
- 'Keep Both' (Finder's naming: 'Report 2.pdf')
- 'Stop'

**Execution.**
- Everything goes through new `ActionHost` methods: `moveItems(_:to:)`, `copyItems(_:to:progress:)`, `makeAlias(_:in:)` and `undoFiling(_:)`. They have default implementations that return `.unsupported`, so the test hosts compile. SystemActionHost implements them with FileManager and `URL.bookmarkData(options: .suitableForBookmarkFile)` for aliases.
- A copy over 50 MB runs off the main thread. The header shows 'Copying 3 of 7 · 42%' through a notice update, and the panel may hide meanwhile.
- The result is a success notice: 'Moved to Invoices', with undo. Undo moves the item back, or trashes the copy or alias.
- Errors become failure notices, for example 'Invoices is read-only' with the fix 'Show in Finder', or 'Not enough space'.

**Index.** It updates on FSEvents as today, plus an immediate `IndexBridge.applyMove(from:to:)` so the moved file is findable at its new place on the next keystroke.

**Learning.** Each destination chosen is recorded as a pick of that folder for 'monocle.dest'. Nothing about the file is stored.

**Acceptance.**
- In a temp directory, Move to… on a.txt with destination folder B moves it (real FileManager on temp dirs via a TempDirActionHost in tests; agents never touch real user files); undo restores it to the original path.
- Copy to… leaves the original, creates the copy, and undo removes only the copy.
- Make Alias in… creates a Finder alias file that resolves (URL(resolvingAliasFileAt:)) to the source.
- Destination list excludes the source's own parent and, for a folder source, the folder and its descendants.
- With prior picks of folders X then Y for 'monocle.dest', the empty destination list starts [Y, X].
- A clash offers Replace / Keep Both / Stop; Keep Both yields 'a 2.txt'; Replace leaves the old file recoverable (recorded trash call) and undo restores both.
- Instant Send with files held: ⌘Return on a folder row moves without the confirmation list; ⌥Return copies; ⌘⌥Return makes an alias (InstantSendTargetsTests with modifiers).
- A read-only destination yields a failure notice whose fix reveals the folder (recorded).
- After a move, a query for the file name returns it at the new path without waiting for FSEvents (IndexBridge test).
- Existing InstantSendTargets move/copy tests pass after the swap to FileFiling.

**Files.** New MonocleActions/FileFiling.swift, MonocleActions/ContextualActions.swift, kits/ActionsKit/Sources/ActionsKit/StandardActions.swift + Model.swift, kits/ActionsKit/Sources/ActionsKitAppKit/SystemExecutors.swift, MonocleCore/Actions.swift (ActionHost filing methods + ActionContext.modifiers; additive, after C's seam), MonocleUI/StatusMenu.swift (SystemActionHost implementations only), MonocleFiles/IndexBridge.swift, MonocleSelection/InstantSendTargets.swift (moveOrCopy/folderTarget region only, lines ~97–145), MonocleLearning (record dest picks via existing API)

### [B] Instant Calculate on held text (`instant-calculate`)

**Story.** I select '1,299 * 0.8' or '45 usd' or '5 km in mi' anywhere, hold the hotkey, and the answer is already in the header. Return copies it.

**Design.** **On present(subject:) with text.**
- InstantSendTargets asks CalcModule's existing evaluator (exposed as a service, `CalcService.evaluate(_:) -> CalcAnswer?`) and CurrencyModule (for amounts) once.
- The input is trimmed and limited to 200 characters. Thousands separators follow the locale. A lone number is not an answer.

**With an answer.**
- The header shows '= 1,039.20', large in the answer style, with the held text dimmed above it.
- The first row is the calculation row (kind `.calculation`, already the inline-answer winner per §20), selected.
- Return copies the formatted result and hides, with a success notice suppressed because the panel hides.
- Tab offers 'Copy Result', 'Copy Without Formatting' (1039.2) and 'Copy Expression and Result' ('1,299 × 0.8 = 1,039.20').
- Currency uses cached rates only. If the rates are older than 24 h, the row's subtitle says 'Rates from 26 Nov'. With no cache, there is no currency answer and no network request starts from the hold.

**Without an answer.** Behaviour is unchanged.

**No replace this wave.** The hint under the row says 'Return copies'. Replace Selection is deferred for your decision.

**Latency.** One parse at present time (<0.2 ms). Nothing is computed per keystroke beyond today's providers.

**Acceptance.**
- Held '1,299 * 0.8' (en_US) yields first row title '1,039.2' or locale-formatted '1,039.20' per CalcKit's formatter and the header answer string; Return copies exactly that string (RecordingActionHost.copied).
- Held '5 km in mi' yields '3.11 mi' (CalcKit units).
- Held '45 usd' with a cached rate table (fake) and default currency EUR yields an EUR answer; with no cache, no answer row and zero network calls on the fake fetcher.
- Held 'hello world' and held '42' produce no answer row; behaviour equals today's tests.
- Tab list on an answer offers the three copy rows with the correct strings.
- Typing 'w' with an answer held still ranks the calculation row first only while it remains the inline answer, consistent with §20 tests (existing tests pass).

**Files.** MonocleSelection/InstantSendTargets.swift (new InstantSendTextTargets.swift for the text paths, called from textActions), MonocleCalc/CalcModule.swift + CalcProvider.swift (expose CalcService), MonocleCurrency/CurrencyModule.swift (cached-only lookup), MonocleSelection/InstantSendController.swift (header answer)

### [B] Text transforms and Large Type on held text (`text-actions`)

**Story.** With text held, Tab shows a short, useful set of transforms with their results visible, so I can copy the cleaned-up text in one keystroke, or show it in huge type.

**Design.** **TextKit.** A new pure kit at kits/TextKit with no AppKit. Each transform returns nil when it does not apply, and nil rows are hidden. The deliberately small set:
- UPPERCASE, lowercase, Title Case (Foundation's locale-aware capitalization)
- camelCase, snake_case, kebab-case (shown only for text of 2–8 words without newlines)
- Trim Whitespace (only if it changes the text)
- Sort Lines, Remove Duplicate Lines (only for 2+ lines)
- URL Encode / URL Decode (decode only if it changes the text and is valid)
- Base64 Encode / Base64 Decode (decode only when the result is valid UTF-8)
- Pretty-Print JSON / Minify JSON (only when JSONSerialization parses it)
- Count (subtitle: '24 words · 142 characters · 3 lines'; Return copies the summary)
- SHA-256

**Presentation.**
- The Tab list on held text reads: Copy (default) · [calculation copies, if any] · prompt templates (see prompt-templates) · a 'Transform' group header · the transforms · Large Type · Speak · Save as Text File… · then the engines as today.
- Each transform row's subtitle shows its result, truncated to one line with an ellipsis. It is computed lazily for visible rows only and cached per subject.
- Return copies the full result and hides.
- Typing in the action list filters titles, with search words such as 'upper', 'json' and 'b64'.

**Large Type.**
- A borderless, non-activating window centred on the panel's screen. The text is in SF Pro Rounded Semibold, sized to fit 80% of the width (up to 4 lines, then shrinks), white on a 70% black rounded rectangle.
- Escape, a click or any key dismisses it, and it closes when the launcher hides.
- Its own new file. LauncherController is not touched beyond the ActionHost call `showLargeType(_:)`, which gets a default implementation.

**Speak.** Uses AVSpeechSynthesizer with the system voice. Escape stops it.

**Save as Text File….** Uses NSSavePanel in ~/Desktop by default with the name from the first 5 words. The owner sees the save panel; the kit only builds the data.

**Typed rows and §20.** Transforms are not typed send targets. They live in the Tab list only, so 't' never competes with apps.

**Privacy.** Everything is local, and nothing is stored after hide.

**Acceptance.**
- TextKit unit tests: each transform's output on fixtures, including Unicode (Turkish dotted I under tr locale, emoji, combining marks); camelCase('hello big world') == 'helloBigWorld'.
- Inapplicable transforms return nil: Base64 Decode on 'hello' (not valid), JSON on 'abc', Sort Lines on one line, Trim on already-trimmed text.
- Sort Lines is stable and locale-aware (localizedStandardCompare); Remove Duplicates keeps first occurrences in order.
- InstantSendTargetsTests: Tab list with held '{"a":1}' contains Pretty-Print and Minify JSON; with held 'Hello World' contains case rows and no JSON rows.
- Return on 'UPPERCASE' copies 'HELLO WORLD' (RecordingActionHost) and dismisses.
- Subtitle computation is invoked only for rows passed to the list view (counter in test), not for all transforms.
- Large Type controller test (no window ordered front: test the layout function): font size chosen so 'Hello' fits 80% of a 1440-pt width; dismiss on escape key event.
- Typing 'b64' in the action list narrows to the Base64 rows.

**Files.** New kits/TextKit (Package.swift, Sources, Tests), app/Package.swift (one dependency line; D owns the file, B appends), new MonocleSelection/InstantSendTextTargets.swift, MonocleSelection/InstantSendTargets.swift (textActions delegates), new MonocleUI/LargeTypeWindow.swift, MonocleCore/Actions.swift (ActionHost.showLargeType/speak default extension; additive), MonocleUI/StatusMenu.swift (SystemActionHost implementations; additive)

### [B] Prompt templates as Instant Send targets (`prompt-templates`)

**Story.** I select an error message or a paragraph, hold the hotkey, type 'sum' or 'exp', and Return hands Claude a ready-made prompt with my text in it.

**Design.** **Built-in templates.** Each is editable and can be deleted or restored:
- 'Summarise' ('Summarise in 5 short bullets:\n\n{text}'): text and files
- 'Explain' ('Explain this simply:\n\n{text}'): text
- 'Explain This Error' ('Explain this error and how to fix it:\n\n{text}'): text
- 'Fix Grammar' ('Fix the grammar and spelling, keep my tone, reply with only the text:\n\n{text}'): text
- 'Translate to English' ('Translate into {lang}:\n\n{text}', where {lang} is the setting 'Translate into', defaulting to the system language): text
- 'Review This Code' ('Review this code for bugs:\n\n{text}'): text and files

**Placeholders.**
- {text} is the held text.
- {app} is the app the text came from, already known by SelectionKit.
- {lang} is the translation language.
- With files, the prompt drops {text} and its preceding newlines, and the files ride along by the existing route.

**Rows.**
- A small AIProvider source emits one row per template while a subject is held: 'Summarise with Claude' with Claude's real app icon.
- They count as 'rows that take the text' for §20's abbreviation rule, so 'sum' and 'ex' put them before apps.
- They are not learned when raised by that rule, like the existing Claude row.
- With no subject, the rows do not appear.

**Return hands over by the existing honest routes.**
- Claude with text: prefill.
- Claude with files: Cowork with the files, and the prompt goes on the clipboard. The hint says so (§21).
- Gemini: the clipboard, then a new chat. The hint says 'Prompt goes on the clipboard'.

**Other keys.**
- ⌥Return switches assistant for that row, as in ask mode.
- Tab on a template row offers 'Edit in Ask Mode', which enters ask mode with the filled prompt and chips.
- In the held-text Tab list, the templates appear after Copy and the calculation rows, under an 'Ask Claude' group header.

**Editing.**
- Settings > Features > Assistants gains a 'Prompts' table: Name, Template, Takes (Text / Files / Both), Assistant (Claude / Gemini) and a Restore Defaults button.
- It uses the existing `.table` SettingsField kind. If `.table` cannot edit multiline cells, add a multiline cell editor in ModuleFields.swift, which B owns this wave.
- It is not in Index & Keywords, which avoids a collision with the Abbreviations section.

**Privacy.** Templates are stored locally. Nothing is sent without Return.

**Acceptance.**
- Template filling is a pure function: fill('Explain:\n\n{text}', text:'x') == 'Explain:\n\nx'; with files, {text} and its preceding blank lines are removed; unknown placeholders are left literal.
- With held text, query 'sum' ranks 'Summarise with Claude' above an app named 'Summit' (fake apps) per the §20 abbreviation rule; the send is not recorded as a learned pick.
- Return with held text calls the HandoffKit prefill route with the filled prompt (fake HandoffEnvironment), no network.
- Return with held files opens the Cowork route with the files and copies the filled prompt to the clipboard; the row hint contains 'your prompt is on the clipboard'.
- ⌥Return on a template row uses Gemini's route (clipboard, then new chat).
- Tab → 'Edit in Ask Mode' enters ask mode with the filled prompt as its text.
- No template rows appear without a subject.
- Settings round-trip: editing a template's text in the pane model persists to Settings and changes the next fill; Restore Defaults brings back the six.

**Files.** MonocleAI/AIProvider.swift, MonocleAI/AIModule.swift (settings table, provider), MonocleAI/AIActions.swift, kits/HandoffKit (only if a fill helper belongs there), MonocleSelection/InstantSendTargets.swift (takesText for template rows; group order), MonocleSettingsUI/ModuleFields.swift (multiline cell if needed)

### [D] Developer projects for Claude Code, Xcode and editors (`dev-projects`)

**Story.** I type 'mon' and my monocle repo is a project row with its branch. One Return starts Claude Code there, and Tab opens it in Xcode or my editor.

**Design.** **Discovery.**
- FileIndexKit's crawler, which already skips '.git', records a flag on the parent folder entry when it sees a '.git' directory or file (a worktree or submodule). It is one bit in EntryTable's kinds or flags byte, persisted in the snapshot.
- No extra crawling and no reading inside .git during the crawl.

**Rows.**
- A new MonocleProjects module (kind 'project', kind rank just above folders) lists flagged folders. They match on name with the shared matcher and are kept as a small array rebuilt on index change.
- The row shows the repo name, with the branch drawn dimmed and trailing ('main'). The branch is read from .git/HEAD lazily for visible rows only: one 41-byte read, cached by HEAD mtime. A detached HEAD shows the short hash.
- The folder row for the same path is suppressed, so it is not listed twice.

**Keys.**
- Return opens the default 'Open in' app. The setting is 'Open projects in: Claude Code (Terminal) / Xcode / VS Code / Zed / Finder', and it defaults to Claude Code when the claude CLI is found by the existing handoff locator, otherwise Finder.
- The 'cc' keyword scopes to projects, with the scope token 'Claude Code'. In that scope Return always starts a Claude Code session in the folder, through the existing claudeCode action.
- Tab offers:
  - Start Claude Code Session
  - Open in Xcode (shown when a .xcodeproj, .xcworkspace or Package.swift is at the root, checked lazily on Tab)
  - Open in VS Code / Zed (only for installed apps)
  - Open in Terminal
  - Show in Finder
  - Copy Path
  - Copy Branch Name
  - Open Remote in Browser (parses .git/config 'origin' and converts git@github.com:a/b.git to https://github.com/a/b; hidden if there is none)
  - Browse Into ›
- → browses the folder as today.

**Out of scope.** Merging recent workspaces from Xcode or VS Code is deferred, because those stores are undocumented.

**Privacy.** Everything is local. Open Remote only opens a browser on Return.

**Acceptance.**
- FileIndexKit test: crawling a temp tree with a/.git/ and b/ (no git) flags a and not b; the flag survives snapshot save/load; a '.git' file (worktree) also flags.
- Removing a/.git via FSEvents path in the test harness clears the flag on rescan.
- Projects provider returns 'a' for query 'a' with kind 'project' and the plain folder row for a is not also present.
- Branch reader: HEAD 'ref: refs/heads/feature/x' → 'feature/x'; detached 40-hex → first 7; cached until HEAD mtime changes; never called for non-visible rows (counter).
- Remote parser: 'git@github.com:o/r.git' and 'https://github.com/o/r.git' → 'https://github.com/o/r'; no origin → action hidden.
- 'cc mon' enters the Claude Code scope and Return produces the claudeCode action's recorded effect for that folder (RecordingActionHost / fake HandoffEnvironment), not executed.
- Open in Xcode appears only when a fixture contains Package.swift or .xcodeproj.
- Keystroke benchmark with 300 projects: <0.1 ms added.

**Files.** kits/FileIndexKit/Sources/FileIndexKit/Crawler.swift, Rules.swift, EntryTable.swift, Snapshot.swift, IndexCore.swift (flag), MonocleFiles/IndexBridge.swift (read flag; A also edits IndexBridge for applyMove — different function), new app/Sources/MonocleProjects/*, app/Package.swift, app/Sources/Monocle/Modules.swift, MonocleFiles/FilesProvider.swift (suppress duplicate folder row via a kind-dedupe hook)

### [D] Shortcuts as items and Instant Send targets (`shortcuts-items`)

**Story.** My Shortcuts are rows I can run by name. With text or files held, I can send them to a shortcut as input.

**Design.** **Listing.**
- The new MonocleShortcuts module runs `/usr/bin/shortcuts list --show-identifiers` off the main thread at launch and on launcherDidShow, at most once every 60 s.
- It parses 'Name (UUID)' lines into an array.
- If the CLI is missing or fails, there are no rows and one log line.

**Rows.**
- The title is the shortcut name, with a generic Shortcuts app icon read from the Shortcuts.app bundle. The CLI exposes no glyph or colour, so the design deliberately uses one icon.
- Kind 'shortcut', ranked like apps' neighbours below apps.
- 'sc' keyword scope: 'Shortcuts'.

**Keys.**
- Return runs `shortcuts run <uuid>` in a background Process with a 60 s timeout. The panel hides at once.
- A failure posts a failure notice the next time the panel shows, kept for one show: '“Resize Images” failed · Open in Shortcuts'.
- Tab offers:
  - Run
  - Run with Clipboard as Input (passes `--input-path` with a temp file of the clipboard text, deleted afterwards)
  - Edit in Shortcuts (opens `shortcuts://open-shortcut?name=…`)
  - Copy Name

**Output.**
- If the run writes text output (`--output-path` to a temp file), the panel, if open, shows a success notice with the first line and a 'Copy Result' fix row.
- If the panel is hidden, the result is copied only when the user chose 'Run and Copy Result' from Tab.

**Instant Send.**
- With text or files held, a shortcut row is a send target. Return passes the held files as `--input-path` arguments, or the text via a temp file.
- Only after a deliberate Return, per §20, and never learned for the text-rule raise.
- One `sendAction` case for kind 'shortcut', added by D after B merges InstantSendTargets.

**Privacy.** Temp files go under NSTemporaryDirectory with 0600 permissions and are removed on completion.

**Acceptance.**
- Parser test: CLI output fixture with names containing parentheses and Unicode yields the right (name, UUID) pairs.
- Refresh throttle: two launcherDidShow calls 30 s apart (fake clock) run the lister once; 61 s apart, twice.
- Return produces a recorded run request with the UUID through a fake ShortcutsRunner (no real Process in tests).
- Instant Send with two held files: sending to a shortcut row passes both paths as input to the fake runner; with held text, a temp file containing exactly the text (0600) is passed and later deleted.
- A fake runner failure yields the failure notice on the next show and not on the one after.
- Missing CLI (fake lister throws) yields zero rows and no crash.
- No rows are listed until the first background listing completes; the keystroke path never waits on it.

**Files.** New app/Sources/MonocleShortcuts/* (module, provider, runner protocol + Process impl), app/Package.swift, app/Sources/Monocle/Modules.swift, MonocleSelection/InstantSendTargets.swift (one sendAction case, merged after B)

### [E] Stable signing identity and Install Update flow (`stable-signing-updates`)

**Story.** Rebuilding Monocle no longer loses its Accessibility, Finder-automation and folder permissions, and installing a new build is one menu item that shows what changed.

**Design.** **Signing.**
- A new script, `app/scripts/make_signing_identity.sh`, run once by the owner, not by agents. It creates a self-signed code-signing certificate 'Monocle Local Signing' in the login keychain with openssl and `security import`, marks it trusted for code signing with `security add-trusted-cert -p codeSign`, and prints its SHA-1.
- `make_app.sh` uses that identity automatically when it exists (found by name with `security find-identity -v -p codesigning`). Otherwise it falls back to ad hoc with a loud warning: 'Signing ad hoc: macOS will forget Monocle's permissions after this build. Run scripts/make_signing_identity.sh once.'
- MONOCLE_SIGN_IDENTITY still overrides.
- The designated requirement is then stable (identifier app.monocle.personal plus the certificate leaf), so TCC grants persist.

**Versioning.**
- `make_app.sh` stamps CFBundleVersion with a build number (an incrementing integer from a dist/BUILD_NUMBER file) and CFBundleShortVersionString as before.
- It also writes `dist/Monocle.app/Contents/Resources/WhatsNew.json` from an optional `app/WHATSNEW.md` top section: version, date and up to 6 bullet lines.

**Install Update….**
- The status menu item appears only when `dist/Monocle.app` (the path is the repo's dist, recorded in Info.plist at build time, `MonocleDistPath`) has a higher CFBundleVersion than the running app. It is checked when the menu opens, a stat plus a plist read, with no polling.
- Choosing it shows an NSAlert: 'Install Monocle 0.9 (build 214)?', the What's New bullets, and the buttons 'Install and Relaunch' and 'Cancel'.
- Install writes a tiny detached helper script to a temp file. The script waits for the current pid to exit, `ditto`s dist/Monocle.app over /Applications/Monocle.app, then `open`s it. Monocle then terminates.

**After the update.**
- On the first show after a version change, the header subtitle shows 'New: <first bullet> · ⌘I for more' once.
- ⌘I while it shows opens a small 'What's New in Monocle' window with the bullets. It is dismissed with ⌘W or Escape.
- The 'last seen build' is stored in Settings.

**Agents.** They never run the identity script, never replace /Applications and never relaunch. Tests cover version comparison, WhatsNew parsing, helper-script text generation and menu visibility logic only.

**Acceptance.**
- Version comparison: running build 213 vs dist build 214 shows the menu item; equal or lower hides it; missing dist hides it (temp-dir fixtures for Info.plist).
- WHATSNEW.md parser: top '## 0.9' section with 8 bullets yields the first 6; empty file yields an alert without bullets.
- Generated helper script text (pure function) quotes paths with spaces correctly, waits on the given pid, uses ditto then open, and is written with 0700 to a temp path (test inspects text, never runs it).
- make_app.sh logic: a bats-free shell test (or Swift test invoking the script with SIGN=0 / a fake `security` on PATH) shows it picks 'Monocle Local Signing' when listed and prints the ad-hoc warning when not. Run with --no-sign in CI-like tests so nothing is signed.
- First-show 'New:' line appears once after lastSeenBuild < current and not on the next show (fake Settings).
- ⌘I with the line visible requests the What's New window via a presenter protocol (fake), and does nothing otherwise.

**Files.** app/scripts/make_app.sh, new app/scripts/make_signing_identity.sh, new app/WHATSNEW.md, Monocle/AppDelegate.swift, MonocleUI/StatusMenu.swift (menu part only; A/B edit SystemActionHost in the same file), new MonocleUI/UpdateInstaller.swift + WhatsNewWindow.swift, MonocleCore/Settings.swift (lastSeenBuild; small, C owns the file, E appends)

### [E] Type-ahead and held-modifier safety (`first-keystroke-safety`)

**Story.** I press ⌥Space and start typing immediately. Every letter lands, even the ones typed before the panel was ready, and an 's' typed while ⌥ is still down is an 's', not an 'ß'.

**Design.** **Finding.** HotkeyCenter registers through Carbon RegisterEventHotKey and has no handling for a trailing modifier or early keys. Both cases are open.

**Trailing modifier.**
- From the hotkey's press until the first flagsChanged event in which the hotkey's modifiers are released, or 400 ms at most, key-down events in the panel whose modifier flags are exactly the hotkey's modifiers (⌥ for ⌥Space) are rewritten.
- The rewrite is `charactersIgnoringModifiers` with Shift preserved, re-dispatched as an unmodified key event to the field editor.
- Events with any other modifier set (⌘, ⌃) pass through untouched, so ⌥⌘I and ⌘, still work.
- The logic lives in a pure `FirstKeyNormalizer` struct, fed by a local event monitor on the panel only (NSEvent.addLocalMonitorForEvents, scoped to the panel window). No global monitor and no Accessibility needed.

**Type-ahead.**
- If keys arrive before the field is first responder (the panel is pre-created, so the gap is usually 0–1 frames), the local monitor buffers up to 16 key events and replays them in order once makeFirstResponder succeeds.
- If the panel is not key within 200 ms, the buffer is dropped (they went to another app, which is correct).

**Timing log.** It gains 'firstKeyRewritten' and 'typeAheadReplayed' counters, so we can see how often each fires.

**Hold for Instant Send.** Keys during an active hold are not treated as type-ahead, since the hold resolves first.

**Field editor.** Changes to the field editor are limited to one call site. If the field's keyDown path lives in LauncherController.swift (Stream C), the change there is a one-line call into the normalizer.

**Acceptance.**
- FirstKeyNormalizer unit tests: hotkey ⌥Space; key 's' with flags [.option] within 400 ms and before ⌥ release → rewritten to 's'; after a flagsChanged with ⌥ released → passes through as 'ß'; 'S' with [.option, .shift] → 'S'; [.option, .command] 'i' → untouched.
- After 400 ms with ⌥ still held, keys pass through unmodified (fake clock), so deliberate ⌥-characters remain possible.
- Type-ahead buffer: three keys delivered before 'became key' are replayed in order after it; delivered when key never happens within 200 ms, they are dropped; buffer caps at 16.
- No global event monitor is installed (test asserts the monitor factory is only called with the panel-scoped local variant).
- Timing log counters increment in the fake logger.
- Show-latency benchmark unchanged within 0.2 ms.

**Files.** MonocleUI/HotkeyCenter.swift, MonocleUI/PanelController.swift, new MonocleUI/FirstKeyNormalizer.swift, MonocleCore/Latency.swift (counters), MonocleUI/LauncherController.swift (one-line hook in field key path only, if needed)


## Later
- Replace Selection (⌥Return writes the result back into the app behind, through the Accessibility selected-text attribute): it is close to the auto-paste §13 holds for your say-so, so it needs your decision. It would complete Instant Calculate and the text transforms.
- collect-and-act (L): the strongest power move, but it needs Move/Copy, the notices and multi-item send targets from this wave first. It should lead the next wave, reusing ask-mode chips for the strip.
- kind-date-filters (M): high value and makes short queries cheaper, but it touches the hot scorer path and EntryTable, which D is changing this wave. Next wave, in its own stream, with a benchmark gate.
- folder-qualified-queries ('mon/spec', M): elegant and resolves an open DECIDE in §5, but it collides with D's FileIndexKit work and BrowseQuery's '/'. Pair it with kind-date-filters next wave.
- app-recent-documents: classic LaunchBar and high owner value, but whether the shared recents store or kMDItemLastUsedDate is reachable on macOS 27 is unknown. Start with a 1-day spike, with Spotlight's kMDItemLastUsedDate by content type as the fallback, before committing.
- proxy-current-context ('Current Web Page', the front Finder folder for cc): fits the AI and dev workflow, but it adds per-browser automation prompts. Do it with collect-and-act, since it feeds the same send targets.
- rename-new-folder: pairs naturally with Move to…, but making the custom header an editable field with base-name selection is UI risk in C's hub file. Next wave.
- Recent send targets in the empty Instant Send panel: deferred from empty-state-recents to keep that feature small and to avoid learning from text sends.
- snippets and clipboard-power: both are strongest with auto-paste and paste-in-sequence, which wait on the same owner decision as Replace Selection.
- time-zones-dates: a natural CalcKit extension once Instant Calculate has shown how much the calculator is used. Keep the parser scope tight.
- motion-polish: worth doing once this wave's new states (notices, recents, Large Type) exist, so every motion is designed together and checked against the latency budget.


## Skipped
- A separate Tab-toggle feature: LauncherState already sends Tab in any action list back to the results (SPEC §23). The two paths it misses (Tab back out of a scope entered by Tab; nested and notice lists) are acceptance criteria under retain-last-input instead.
- streamed-cloud-answers and on-device-answers: the first breaks the hand-off model and the privacy stance unless you ask for it; the on-device model is too weak to beat 'Continue in Claude'.
- script-actions (L): it adds security surface and maintenance; Shortcuts rows give most of the extensibility natively.
- window-layouts: macOS tiles windows natively now; it is a large Accessibility-heavy feature and a different product.
- app-intents: the SwiftPM plus make_app.sh pipeline cannot easily run App Intents metadata extraction, for little daily value.
- menu-commands: AX menu scraping is slow and fragile, and the Help menu search already does this.
- timers, music-control, color-values, calendar-reminders: off the files, apps and AI core, or covered better by the system; low owner value.
- browser-bookmarks-history: Safari needs Full Disk Access and history formats are brittle; revisit only if you ask for it.
- one-typo-tier: conflicts with §13's 'none for now' and adds latency exactly when there are few matches; subsequence matching already absorbs most typos.
- finder-tags and smart-folders: niche unless you tag files, and they depend on kind-date-filters.
- contacts: rarely used from a launcher today; it can come back as a send target after collect-and-act.
- backup-export, settings-keys-advanced, menu-bar-menu: housekeeping with low daily value; parts may fold into later polish (the Advanced pane can host Reset Learning).