# Monocle architecture

This is the foundation of the real app: one focus model (a pre-created,
non-activating `NSPanel`), one list implementation (custom-drawn layer rows),
and the seams that the feature modules plug into. The interfaces in sections
2 to 6 are **frozen**: feature modules are written against them in parallel and
must not need to change them. If one turns out to be wrong, raise it with the
owner of MonocleCore instead of editing around it.

Requirements are in `../SPEC.md` (sections 3, 4, 5, 8, 9, 12, 13). How to fill
in a stub module is in `MODULE_GUIDE.md`.

## 1. Targets

| Target | What it is | Depends on |
|---|---|---|
| `MonocleCore` | Model, engine, pipeline, actions, ranker hook, settings, storage, timing, the pure navigation model. No AppKit. | nothing |
| `MonocleUI` | Themes, the list, the content view, the panel, hotkey, icon cache, status menu. | Core |
| `MonocleApps` | The applications provider (synchronous path) and its Open / Show in Finder actions. | Core |
| `MonocleFiles`, `MonocleLearning`, `MonocleActions`, `MonocleCalc`, `MonocleWebSearch`, `MonocleAI`, `MonocleCurrency`, `MonocleClipboard` | **Stubs.** Each has an entry point that registers nothing yet. | Core |
| `MonocleSettingsUI` | **Stub.** Settings and index management window. | Core, UI |
| `Monocle` | Executable: the composition root only (`main.swift`, `AppDelegate.swift`, `Modules.swift`). | everything |

Every library target has a test target of the same name plus `Tests`. All
targets are declared in `Package.swift` already.

## 2. Items and providers (`Item.swift`, `Provider.swift`)

An `Item` is one result row: `id`, `kind`, `title`, `subtitle`, `icon`, `payload`.

- `ItemID(provider:key:)` must be **stable across reindexing and relaunches**
  (provider id plus the path, say). The learning store persists it. Never use an
  engine slot or an array index.
- `ItemKind` is an open set (`.app`, `.file`, `.folder`, `.calculation`,
  `.webSearch`, `.clipboard`, `.action`, `.text`, or your own `ItemKind("x")`).
  Actions are registered per kind.
- `ItemIcon` is a reference (`.fileIcon(path:)`, `.symbol(name)`, `.none`). The
  UI resolves it off the keystroke path; providers never load images.

A `Provider` has two paths, both called on the main actor:

```swift
@MainActor
final class NotesProvider: Provider {
    let id: ProviderID = "notes"
    private var engine = MatchEngine(config: .files)
    private var items: [Item?] = []          // indexed by engine slot
    private var hits: [Hit] = []

    func start(host: any ProviderHost) { /* load the index in the background, then install it */ }

    // Same-frame path: inside the keystroke. No I/O, no blocking, well under a millisecond.
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits { if let item = items[h.id] { results.append(Candidate(item: item, score: h.score)) } }
    }

    // Streamed path: anything slow. Batches are merged below what the user already sees.
    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? { nil }

    // Lets the ranker bring back a learned item that the top 50 cut off.
    func item(for id: ItemID) -> Item? { /* look up by id.key */ nil }
}
```

Lifecycle: `start(host:)` once at launch (return quickly), `stop()` at quit,
`reindex()` from the status menu. `ProviderHost` gives the storage root, the
current settings, the clock, `providerDidChange(_:)` (the panel re-runs the
visible query) and `prewarmIcons(_:)`.

**Keywords.** A provider claims prefixes through `keywords`
(`ProviderKeyword(prefix: "=", requiresSpace: false)` or
`ProviderKeyword(prefix: "w", requiresSpace: true)`). `QueryRouter` strips the
keyword and hands that provider `Query.text` without it; an exclusive keyword
silences the other providers, a non-exclusive one does not. A provider that
wants to react to plain text ("2+2" with no prefix) simply looks at `query.raw`.
Keywords are read at registration and again whenever the provider calls
`host.providerDidChange(_:)`, so a user-edited keyword table takes effect at once.

**Ordering across providers.** The final order is `pin` descending, then
`score` descending, then the kind's rank (apps first, files and folders last),
then `tieBreak` descending, then the shorter title, then the id. `tieBreak` is
for signals that must never outvote the text score or the kind order: a file's
modified date when it has no usage history, recency from the ranker. Scores are on the engine's scale (about
16 to 50 per matched query character with the shipped configs). A provider
without an engine uses `ScoreScale.prefixMatch(queryLength:)` /
`ScoreScale.weakMatch(queryLength:)`, and the `PinLevel` tiers place special
rows: `.answer` (a sure inline answer, above ordinary matches), `.fallback`
("search the web for ...", below them), `.learned` (the ranker's override).

## 3. The engine (`Engine/`)

`MatchEngine` is the benchmark's verified scorer (`bench/BENCH.md`, ported from
`bench/swift/.../CoreSafe.swift`): a flat contiguous arena of lowercased names,
a 64-bit character-presence prefilter per entry, a best-alignment scorer with
trimmed rows, and a bounded heap keeping the best 50. It sits behind the
`NameIndex` protocol: `build(names:)`, `add`, `remove`, `rename` (ids are
stable slots; a removed slot is skipped by the prefilter and reused by `add`),
and `query(_:into:)` filling a caller-owned buffer.

Scoring constants come from a `ScoringConfig`:

- `.bench` reproduces the benchmark exactly (used to prove the port);
- `.apps` and `.files` are the launcher tunings: heavier name-start, word-start
  and capital bonuses; space and every ASCII punctuation mark (so `-`, `_`, `.`)
  are word breaks; a digit after a non-digit and a letter after a digit count as
  word starts; and the bonus under the **first** query character is doubled.
  That last rule is what makes "sa" rank Safari, then Slack-like names, above
  WhatsApp (the benchmark constants rank WhatsApp above Slack; a test pins both).

Matching is ASCII case-insensitive subsequence matching on the name. Other
bytes match exactly. Names are clamped to 255 bytes, queries to 64. An empty
query matches nothing: what an empty field shows is the provider's decision
(apps show nothing, so Return on an empty field never launches anything).

## 4. The pipeline and the merge rule (`QueryPipeline.swift`)

`QueryPipeline.setQuery(_:)` is the keystroke path: route the text, call every
routed provider's synchronous `query`, add the ranker's learned items, let the
ranker adjust scores, sort, cut to 50. Streams start afterwards.

`MergePolicy` folds late batches in **without reordering what the user sees**:
rows at or above the selection do not move, rows already shown never change
order relative to each other, and new rows enter only below the selection, by
rank. Duplicate ids and batches for an older query are dropped.

## 5. Actions (`Actions.swift`)

Return runs the first action for the item; Tab lists them all, and the list is
filtered by the same matcher. Actions are keyed by `ItemKind` in the
`ActionRegistry`; higher `priority` comes first; a later provider offering an
id that an earlier one already offered is ignored (so a module can replace
`open` for a kind by registering at a higher priority).

```swift
@MainActor
final class FileActions: ActionProvider {
    func actions(for item: Item, query: String) -> [Action] {
        guard let url = item.payload.fileURL else { return [] }
        return [
            Action(id: .open, title: "Open", icon: .symbol("arrow.up.forward.app")) { ctx in
                ctx.host.open(url)               // never NSWorkspace directly
                return .dismiss
            },
            Action(id: "copyPath", title: "Copy Path", icon: .symbol("doc.on.doc")) { ctx in
                ctx.host.copyToPasteboard(url.path)
                return .keepOpen
            },
            Action(id: "trash", title: "Move to Trash", needsConfirmation: true) { ctx in /* ... */ .dismiss },
        ]
    }
}
// in the module's register(in:):
registrar.add(actions: FileActions(), for: [.file, .folder], priority: 10)
```

Every side effect goes through `ActionContext.host`. `ActionHost` has a verb
for everything SPEC 4 lists: `open`, `open(_:withApplicationAt:)` (Open With,
Open in Terminal), `openURL`, `reveal`, `copyToPasteboard`, `copyFile`,
`quickLook`, `moveToTrash`, `isApplicationRunning(at:)`, `quitApplication(at:)`,
`showInfo`. The app's host uses NSWorkspace, FileManager and the pasteboard;
tests pass `RecordingActionHost` (in MonocleCore) and compare its `effects`.
Outcomes: `.dismiss`, `.keepOpen`, `.setQuery(text)`.

## 6. The ranker hook: learning (`Ranker.swift`)

Text scoring knows nothing about usage. The `Ranker` is where "typed this,
picked that" lives, and it is how the launcher learns: type "ch", Chess is
first, pick Google Chrome instead, and "ch" comes to mean Chrome.

```swift
@MainActor
final class LearnedRanker: Ranker {
    func recordPick(_ event: PickEvent) { /* query, item, position, topItemID, actionID, date */ }
    func rerank(query: Query, candidates: inout [Candidate]) {
        // boost: candidates[i].score += n      override: candidates[i].pin = PinLevel.learned
    }
    func learnedItemIDs(for query: Query) -> [ItemID] { /* remembered for this query, even if not a text match */ [] }
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
}
// in the module's register(in:):
registrar.setRanker(LearnedRanker(storage: registrar.storage, clock: registrar.clock))
```

- `recordPick` fires on every commit path: Return, Command-digit, a click, and
  an action run from the Tab list. `query` is always the text typed to find the
  item, never the text typed to filter the action list. Actions with
  `countsAsPick: false` (Forget) do not fire it.
- `rerank` runs inside the keystroke on the sync results and again on each late
  batch. Answer from memory; persist in the background.
- `learnedItemIDs` + `Provider.item(for:)` bring back a learned item the engine's
  top 50 cut off or that does not match the text at all.
- Until MonocleLearning registers a ranker the app uses `PassthroughRanker`.

The hook is exercised end to end in `MonocleCoreTests/RankerHookTests` with a
test double (boost after one pick, override after two, forget, injection of an
item outside the top 50). The real policy (SPEC 13: growing boost, override
after the same pick twice running, weaker boosts for neighbouring queries,
30-day half-life) is MonocleLearning's to implement; its stub file states it.

## 7. Modules (`Modules.swift`)

```swift
public enum CalcModule: MonocleModule {
    public static let moduleName = "Calc"
    public static func register(in registrar: ModuleRegistrar) {
        registrar.add(provider: CalcProvider(registrar: registrar))
    }
}
```

The composition root (`Sources/Monocle/Modules.swift`) already lists every
module, so wiring a filled-in stub is zero lines there. `ModuleRegistrar` hands
out `storage`, `settings` (a `SettingsStore`: read, `update`, `observe`),
`clock`, and takes providers, action providers, the ranker, the settings
presenter, status-menu commands, reindex hooks and services.

Services are how modules find each other without importing each other:
`registrar.provide(CurrencyRateSource.self, rates)` in one module,
`registrar.service(CurrencyRateSource.self)` in another, **looked up when
needed, not inside `register`**. Frozen service protocols: `CurrencyRateSource`,
`IndexStatusSource`, `SettingsPresenter`; the app provides `ThemeCatalog` and
`HotkeyStatusSource`.

## 8. Storage, settings, timing

- `StorageRoot`: every persistent file hangs off one injectable folder
  (default `~/Library/Application Support/Monocle`; `--storage-root DIR`
  overrides). `settings.json`, `Themes/`, `Logs/timing.jsonl`,
  `Modules/<Name>/` for module data.
- `Settings` (hotkey, theme name, indexed folders, exclusion rules, visible row
  count) is JSON with tolerant decoding: a missing or bad key takes its default
  and is listed in `problems` (shown in the status menu). A hotkey must be a
  key code 0 to 127 with at least one of Command, Option, Control;
  `HotkeyChord.validated` is the only way to make one and it never traps.
- Timing: `LatencyRecorder` keeps samples in memory and `TimingLog` appends
  them as JSON lines (rolling at 1 MB into `timing.1.jsonl`), written on a
  utility queue. Samples come only from **real** key presses: "show" (hotkey
  event to handler, handler to ordered front, handler to commit) and "key"
  (key-down event to dispatch, dispatch to text change, engine, rows, display,
  commit, total). The key interval starts at the key-down event's own
  timestamp. The same intervals are emitted as signposts (subsystem
  `app.monocle.personal`, Points of Interest). Status menu > Show Timing
  Summary, or `Monocle --timing-report`, prints percentiles against the SPEC 3
  targets.

## 9. UI

- `ListViewport` (Core): the scrolling window. Fixed visible rows (9 by
  default, from settings) over up to 50 results; the selection never wraps; the
  window scrolls to keep one row of context beyond the selection; the wheel
  moves the window and drags the selection along so Return never acts on a row
  that is off screen.
- `LauncherState` (Core): key handling as a pure reducer: results list or
  action list, Up/Down, Page Up/Down, Home/End, Return, Tab, Shift-Tab, Escape
  (leave the action list, then hide), Command-1 to 9 for the visible rows.
- `ResultListView`: one `CALayer` per **visible** row, drawn with Core Text,
  plus a slim position indicator that shows only when there are more results
  than rows. Only rows whose content or selection changed are redrawn, so the
  cost of a keystroke is bounded by the visible row count.
- Text: each line sits on the baseline an AppKit label of the same font would
  use (`ThemeStyle.labelMetrics`), with font smoothing left at the context
  default. A test compares the row's text with an `NSTextFieldCell` drawing in
  the same kind of context: same pixel rows, same ink within 1%.
- `LauncherContentView`: the search box (an `NSTextField` plus our own
  placeholder label sharing its frame and font) and the list. It has no window
  reference and renders itself into a bitmap for tests.
- `LauncherController`: all behaviour without a window (text, keys, actions,
  picks, timing). `PanelController`: the panel around it.
- `IconCache`: bitmaps keyed by icon (path) and pixel size, rendered on a
  background queue; the keystroke path only reads the cache.
- Themes are data (`Themes/*.json`, plus `<storage>/Themes/*.json`). Reading is
  tolerant: unknown keys ignored, missing keys defaulted, bad values replaced
  and reported; adding a token never breaks an older file.

## 10. Rules for module authors

1. Touch only `Sources/<YourTarget>/` and `Tests/<YourTarget>Tests/`.
2. The synchronous `query` runs inside the keystroke: no I/O, no locks that can
   block, no image loading, no network. Slow work goes to `queryStream` or the
   background.
3. Item ids are stable and yours: `ItemID(provider: yourID, key: durableKey)`.
4. Persist only under `registrar.storage` (your `moduleDirectory`). Never
   `UserDefaults.standard`, never a hard-coded path under the home folder.
5. Side effects of actions go through `ActionContext.host`.
6. Tests use temporary folders and an injected `StorageRoot`; they never read
   the user's Desktop, Documents, Downloads, Pictures or Movies, never touch the
   general pasteboard, never open a URL, never launch, quit or trash anything
   real, never show a window, and never print a real file or app name.
7. Never launch the app from a test or a script. The checks are `swift build`,
   `swift test`, and off-screen rendering.
8. Swift 6 language mode: providers, rankers and action providers are
   main-actor types; anything crossing to a background queue must be `Sendable`.

## 11. What is verified, and what is not

Verified by `swift test` (no window, no hotkey registration, no launch):

- The fast scorer equals the plain reference DP for every name under the bench,
  apps and files configs; top-50 boundary; 255-byte clamp; add, remove, rename,
  slot reuse and arena compaction.
- Ranking golden tests ("sa", prefix vs mid-word, initials, separators and
  digits, apps never losing to an identically named file).
- Merge stability, routing, the ranker hook end to end, action registry, module
  registrar.
- Scrolling window and key reducer; settings round trip and tolerant decoding;
  hotkey value validation; timing log, rotation and report.
- Apps provider on fake bundles in a temporary folder (scan rules, incremental
  rescan, FSEvents on that folder).
- Theme files: all six load with no problems; tolerant decoding; WCAG contrast
  for every non-system text pair at 4.5:1 and state pair at 3:1 (one stated
  exception: Claude Light's clay selection fill against ivory is 2.96:1; its
  text is 5.9:1); system-colour pairs are checked against a floor only because
  they follow this Mac's accent colour.
- Off-screen pictures per theme in `build/snapshots/`: empty with placeholder,
  results with a selected row, scrolled with the indicator, the action list, no
  match, icons pending, truncation. Pixel checks on backgrounds, the selected
  row, the indicator, and that the placeholder and typed text share a baseline
  and are not clipped.
- Layer-row text against an AppKit label cell: same baseline, same weight.

Not verified (needs a person at the keyboard, or was deliberately not run):

- Anything in `PanelController`, `HotkeyCenter.register`, `StatusMenuController.install`,
  `SystemActionHost`, `TextWindowController`, and the executable's `main.swift`
  and `AppDelegate`: they compile, and their value logic is tested, but the app
  was never launched.
- That Option-Space reaches this app (registration succeeding does not show
  delivery; the status menu says whether a press ever arrived).
- That the non-activating panel takes the keyboard on every show, hides on
  losing key status, and that the field editor draws typed text on the same
  baseline as the cell does (the off-screen pictures draw the cell).
- Real latency: no real key press has been timed in this build. The recorder
  and report exist to answer that the first time the app is used.
- Materials: the System themes' blur, and Liquid Glass (`"material": "glass"`),
  have not been seen. Snapshots replace the blur with a nominal grey.
- Icon rendering through NSWorkspace, FSEvents on the real application folders,
  behaviour on a second display with another scale, the window shadow.
- Signing: `scripts/make_app.sh --no-sign` was run; the signing branch was not.

## 12. The 24 prototype review findings

| # | Finding | Status here |
|---|---|---|
| 1 | Layer text thinner and lower than AppKit labels | Fixed and tested: label baseline metrics, default smoothing, pixel comparison with a label cell |
| 2 | System themes were fixed hex over a material | Fixed: `system:` colour tokens, one material for both, light tint, `glass` available. Not seen on screen |
| 3 | Hotkey registration says nothing about delivery; no single-instance guard | Addressed: press count in the status menu, instance guard with its own port name. Delivery itself unverified |
| 4 | Focus (b): activation never checked | Moot: only the non-activating panel exists |
| 5 | Focus (b): no hand-back after dismiss | Moot |
| 6 | Timings held only at scripted pace | Addressed by design: only real key presses are recorded. No numbers yet |
| 7 | Keystroke interval started at the text change | Fixed: starts at the key-down event's timestamp; sub-intervals recorded; tested with an injected origin |
| 8 | Snapshots and contrast table disagreed about the backdrop | Fixed: both use `Theme.nominalBackdrop`; the snapshot test checks the pixels against it |
| 9 | Claude Code selected row 1.39:1 | Fixed and tested (clay fill, dark text; text-on-selection, caret and fill pairs are in the report) |
| 10 | Claude Light selection was rust | Fixed: exact clay `#D97757` with `#141413` text. Fill vs window is 2.96:1, stated in the test |
| 11 | Malformed theme values silent; strict decoding | Fixed and tested: tolerant parse, per-value report, no placeholder colour |
| 12 | Subtitle tail truncation, circular corners, radii, Command glyph | Fixed: middle truncation (pictured), continuous corners on layers, inner radii not above the window's, system font for the hint |
| 13 | Empty, no-match, placeholder-icon states never rendered | Fixed: all are snapshots |
| 14 | Command shortcuts broke with Caps Lock or the keypad | Fixed and tested (`commandDigit`, `editAction`) |
| 15 | Hotkey object not safely re-registrable | Fixed by construction (handler installed once, every ref released, id checked, teardown). Not exercised: tests do not register |
| 16 | Saved hotkey values not validated | Fixed and tested (`HotkeyChord.validated`, settings decoding) |
| 17 | Self-tests registered the live hotkey and overlapped | Moot: there is no self-test mode; tests never register or show anything |
| 18 | Tab selected the query; hidden helper as default target; click timing; shadow; scale change | Fixed: Tab and Shift-Tab are taken from the field (tested); empty query shows nothing and hidden helpers are excluded (tested); click acts on mouse-up; shadow invalidated on resize and theme re-applied on a scale change (both unverified on screen) |
| 19 | First show differed from later shows | Fixed: the controller resets to the empty state at init and at every hide (tested) |
| 20 | Show timings from back-to-back cycles | Moot for tests; real shows are recorded as they happen |
| 21 | "First frame" was not an observation of visibility | Addressed: the end point is named `handler_to_commit` and the report says what it cannot see |
| 22 | Sample counts off by one | Moot: no scripted cycles; the report prints n and flags under 200 |
| 23 | Focus (b) activation refused once | Moot |
| 24 | SwiftUI redraw inferred | Moot: no SwiftUI list |
