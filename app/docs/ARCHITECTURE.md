# Monocle architecture

This is the foundation of the real app: one focus model (a pre-created,
non-activating `NSPanel`), one list implementation (custom-drawn layer rows),
and the seams that the feature modules plug into. The interfaces in sections
2 to 8 are **frozen**: feature modules are written against them in parallel and
must not need to change them. If one turns out to be wrong, raise it with the
owner of MonocleCore instead of editing around it.

Requirements are in `../SPEC.md` (sections 3, 4, 5, 8, 9, 12, 13). How to fill
in a stub module is in `MODULE_GUIDE.md`. Every code example in this document
is compiled and run by `Tests/MonocleCoreTests/ArchitectureSnippetsTests.swift`.

## 1. Targets

| Target | What it is | Depends on |
|---|---|---|
| `MonocleCore` | Model, engine, pipeline, actions, ranker hook, settings, storage, timing, the pure navigation model. No AppKit. | nothing |
| `MonocleUI` | Themes, the list, the content view, the panel, hotkey, icon cache, status menu. | Core |
| `MonocleApps` | The applications provider (synchronous path) and its Open / Show in Finder actions. | Core |
| `MonocleFiles`, `MonocleLearning`, `MonocleActions`, `MonocleCalc`, `MonocleWebSearch`, `MonocleAI`, `MonocleCurrency`, `MonocleClipboard`, `MonocleSystemCommands`, `MonocleSettingsPanes`, `MonocleRunningApps`, `MonocleEmoji` | **Stubs.** Each has an entry point that registers nothing yet. | Core, and the module's kit from `../kits` (table in `MODULE_GUIDE.md`) |
| `MonocleSettingsUI` | **Stub.** Settings and index management window. | Core, UI |
| `MonocleTestSupport` | Doubles and fixtures for tests: `FixedClock`, `TemporaryStorage`, `RecordingProviderHost`, `FixtureProvider`. Linked by test targets only. | Core |
| `Monocle` | Executable: the composition root only (`main.swift`, `AppDelegate.swift`, `Modules.swift`). | everything except TestSupport |

Every library target has a test target of the same name plus `Tests`; every
test target depends on `MonocleTestSupport`. All targets are declared in
`Package.swift` already.

## 2. Items and providers (`Item.swift`, `Provider.swift`)

An `Item` is one result row: `id`, `kind`, `title`, `subtitle`, `icon`, `payload`.

- `ItemID(provider:key:)` must be **stable across reindexing and relaunches**
  (provider id plus the path, say). The learning store persists it. Never use an
  engine slot or an array index.
- `ItemKind` is an open set (`.app`, `.file`, `.folder`, `.calculation`,
  `.webSearch`, `.clipboard`, `.action`, `.text`, or your own `ItemKind("x")`).
  Actions are registered per kind. A kind you mint ranks at 10 among equal
  scores unless you call `registrar.setKindRank(_:for:)` (built-in ranks: app 0,
  calculation 1, text 2, action 3, clipboard 5, webSearch 6, folder 20, file 21).
- `ItemIcon` is a reference (`.fileIcon(path:)`, `.symbol(name)`, `.none`). The
  UI resolves it off the keystroke path; providers never load images.
- `ItemPayload` is `.none`, `.file(URL)`, `.url(URL)` or `.text(String)`.

A `Provider` runs on the main actor:

```swift
@MainActor
final class NotesProvider: Provider {
    let id: ProviderID = "notes"
    private var engine = MatchEngine(config: .files)
    private var items: [Item?] = []          // indexed by engine slot
    private var slotByKey: [String: Int] = [:]
    private var hits: [Hit] = []
    private weak var host: (any ProviderHost)?

    func start(host: any ProviderHost) {
        self.host = host
        // Load in the background, then install on the main actor:
        install(names: ["Budget 2026", "Meeting notes", "Reading list"], modified: [.distantPast, .distantPast, Date()])
    }

    private func install(names: [String], modified: [Date]) {
        engine.build(names: names, priorities: modified.map(TieBreak.days))
        items = names.map { Item(id: ItemID(provider: id, key: $0), kind: "note", title: $0, icon: .symbol("note.text")) }
        slotByKey = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        host?.indexDidChange(id)             // once per applied batch; never moves the selected row
    }

    // Same-frame path: inside the keystroke. No I/O, no blocking.
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits {
            guard let item = items[h.id] else { continue }
            results.append(Candidate(item: item, score: h.score,
                                     tieBreak: TieBreak.value(provider: engine.priority(of: h.id) ?? 0)))
        }
    }

    func item(for id: ItemID) -> Item? { slotByKey[id.key].flatMap { items[$0] } }

    // A learned pick the top 50 cut off comes back with its real text score.
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, let slot = slotByKey[id.key], let item = items[slot],
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: item, score: score, tieBreak: TieBreak.value(provider: engine.priority(of: slot) ?? 0))
    }
}
```

**The two paths.**

- `query(_:into:)` is the same-frame path, called inside the keystroke. **An
  in-memory index answers here, the file index included**: 56,000 names take
  about a millisecond per keystroke (SPEC 12), so build the `MatchEngine` in the
  background and install it on the main actor.
- `queryStream(_:)` is only for sources that are slow by nature (network, a
  subprocess). Know its limits before using it: a streamed row lands **below the
  selected row** however good it is (SPEC 8.2), so with the selection on row 0
  it can never become what Return runs; and every keystroke starts again from
  the synchronous rows alone, so a provider that answers only by stream empties
  the list and refills it on each key. Do not use it as the main path of an
  index. (If a streamed cold tier is ever wanted, MonocleCore changes first:
  keep the previous rows until the first batch arrives. Not in v1.)

**Lifecycle.** `start(host:)` once at launch (return quickly), `stop()` at
quit, `reindex()` from the status menu. `ProviderHost` gives:

- `storage`, `clock`, and `settings` (a snapshot; to hear about changes keep the
  `ModuleRegistrar` and use `registrar.settings.observe`);
- `indexDidChange(_:)`: the index changed. Only that provider is asked again,
  and its rows are folded in **without moving the selected row or anything
  above it**; a row whose item is gone is removed. It is cheap, so a file index
  driven by FSEvents can call it for every applied batch;
- `keywordsDidChange(_:)`: the provider's `keywords` are read again;
- `prewarmIcons(_:)`.

**Keywords.** A provider claims prefixes through `keywords`
(`ProviderKeyword(prefix: "=", requiresSpace: false)` or
`ProviderKeyword(prefix: "w", requiresSpace: true)`). `QueryRouter` strips the
keyword and hands that provider `Query.text` without it; an exclusive keyword
silences the other providers, a non-exclusive one does not. A provider that
wants to react to plain text ("2+2" with no prefix) looks at `query.raw`.
`Query.text` always arrives with leading and trailing whitespace removed
("chess " finds Chess); `Query.raw` is the field as typed. If two providers
claim the same exclusive keyword the one registered first keeps it and the
clash is logged once.

**Ordering across providers.** The final order is `pin` descending, then
`score` descending, then the kind's rank, then `tieBreak` descending, then the
shorter title, then the id. Scores are on the engine's scale (about 16 to 50
per matched query character with the shipped configs). A provider without an
engine uses `ScoreScale.prefixMatch(queryLength:)` /
`ScoreScale.weakMatch(queryLength:)`, and the `PinLevel` tiers place special
rows: `.answer` (a sure inline answer, above ordinary matches), `.fallback`
("search the web for ...", below them), `.learned` (the ranker's override).

**The `tieBreak` scale** (`TieBreak`) is shared so values from different
writers compare: a provider writes 0...65535 (`TieBreak.value(provider:)`; for
a date `TieBreak.days(date)`, whole days since 1970), the same number it gives
the engine as the slot's priority. The ranker adds usage in whole multiples of
`TieBreak.usageStep` (65536) and leaves the low 16 bits alone. So any usage
outranks any date, and the date still orders items with equal usage.

**Learned items.** `candidate(for:query:)` returns the row for one id with its
real text score, or nil when the item is gone or does not match. The default
runs `query` and looks the id up, which is right for a provider that does not
cut its results; a provider over a `MatchEngine` overrides it as above so an
item beyond its top 50 comes back too.

**Browse Into** has one agreed form, `BrowseQuery`: MonocleActions returns
`.setQuery(BrowseQuery.text(forFolder: path))` ("~/Documents/Plans/");
MonocleFiles declares `BrowseQuery.keywords` (exclusive "~/" and "/") and reads
the folder and the filter back with `BrowseQuery.parse(query)`.

## 3. The engine (`Engine/`)

`MatchEngine` is the benchmark's verified scorer (`bench/BENCH.md`, ported from
`bench/swift/.../CoreSafe.swift`): a flat contiguous arena of lowercased names,
a 64-bit character-presence prefilter per entry, a best-alignment scorer with
trimmed rows, and a bounded heap keeping the best 50. It sits behind the
`NameIndex` protocol:

- `build(names:priorities:)`, `add(_:priority:)`, `remove`, `rename`,
  `setPriority(_:to:)` (ids are stable slots; a removed slot is skipped by the
  prefilter and reused by `add`; at most 4,194,304 slots);
- `query(_:into:)` filling a caller-owned buffer with at most 50 hits;
- `score(_:slot:)`: the score the full scan would give one slot, or nil.

**Order of the hits:** score descending, then the slot's **priority**
descending, then the shorter name, then the lower slot. The priority (a
`UInt16`, 0 by default) is the provider's secondary key, a file's modified date
in days: it never outvotes the text score, but among equal scores it decides
who survives the cut to 50. That is what makes "modified date orders files with
no history" (SPEC 13) work for one- and two-letter queries, where thousands of
names tie.

Scoring constants come from a `ScoringConfig`:

- `.bench` reproduces the benchmark exactly (used to prove the port);
- `.apps` and `.files` are the launcher tunings: heavier name-start, word-start
  and capital bonuses; space and every ASCII punctuation mark (so `-`, `_`, `.`)
  are word breaks; a digit after a non-digit and a letter after a digit count as
  word starts; and the bonus under the **first** query character is doubled.
  That last rule is what makes "sa" rank Safari, then Slack-like names, above
  WhatsApp (the benchmark constants rank WhatsApp above Slack; a test pins both).

Matching is ASCII case-insensitive subsequence matching on the name; **other
bytes match exactly** (no Unicode normalisation or case folding: a typed
precomposed "é" does not find a name stored decomposed, "é" does not find
"École"). Names are clamped to 255 bytes. A query over 64 bytes matches
nothing. The engine does not trim: whitespace is removed by the router before a
provider sees `Query.text`. An empty query matches nothing: what an empty field
shows is the provider's decision (apps show nothing, so Return on an empty
field never launches anything).

## 4. The pipeline and the merge rule (`QueryPipeline.swift`)

`QueryPipeline.setQuery(_:)` is the keystroke path: route the text, call every
routed provider's synchronous `query`, bring back the ranker's learned items
(each from its own provider, with its text score, and only if that provider is
routed for the text), let the ranker adjust, sort, cut to 50. Streams start
afterwards.

`MergePolicy` folds late batches in **without reordering what the user sees**:
rows at or above the selection do not move, rows already shown never change
order relative to each other, and new rows enter only below the selection, by
rank. Duplicate ids and batches for an older query are dropped.

`refresh(changed:)` is what `indexDidChange` leads to. It asks that one
provider again and applies the same rule: the selected row and the rows above
it keep their places (a row whose item is gone is removed, one that changed is
updated; streamed rows are left alone), everything below is put in ranking
order, and the selection stays on the same item (on the same position if that
item is gone). The next keystroke ranks everything afresh.

## 5. Actions (`Actions.swift`)

Return runs the item's **default** action; Tab lists all of them with the
default first, and the list is filtered by the same matcher. Actions are keyed
by `ItemKind` in the `ActionRegistry`.

**What Return runs is the action marked `isDefault: true`, and only the module
that owns a kind marks one:** MonocleApps for `.app` (Open), MonocleActions for
`.file` and `.folder` (Open), a provider module for the kinds it issues (Copy
Result for `.calculation`, and so on). A module that adds actions to someone
else's kind (Quit and Show Info for apps, "Ask Claude about this" for files)
never sets it. List order and priority have no say in it, so a module that
adds actions cannot take Return over by accident. Two edges: if no action for
an item is marked, the first of the list stands in; and a provider that
deliberately offers the SAME id as the default ahead of its owner replaces it
(the earlier one wins, as for any id) and inherits the default role.

**Order of the Tab list:** the default first, then providers by priority,
equal priorities in registration order (the order of
`Sources/Monocle/Modules.swift`). The agreed priorities are **0 for anything
registered for specific kinds and -100 for `registerForAllKinds`**; pass no
other number. If two providers offer the same action id for an item, the
earlier one wins.

```swift
@MainActor
final class FileActions: ActionProvider {
    func actions(for context: ActionContext) -> [Action] {
        guard let url = context.item.payload.fileURL else { return [] }
        let name = context.item.title
        var list = [
            Action(id: .open, title: "Open", icon: .symbol("arrow.up.forward.app"), isDefault: true) { ctx in
                ctx.host.open(url)               // never NSWorkspace directly
                return .dismiss
            },
            Action(id: "openWith", title: "Open With…", icon: .symbol("square.and.arrow.up")) { ctx in
                let apps = ctx.host.applications(toOpen: url)
                guard !apps.isEmpty else { return .failed("No application can open \(name)") }
                return .showActions(title: "Open \(name) with", actions: apps.map { app in
                    Action(id: ActionID(rawValue: "openWith:" + app.path), title: app.deletingPathExtension().lastPathComponent,
                           icon: .fileIcon(path: app.path)) { ctx in
                        ctx.host.open(url, withApplicationAt: app)
                        return .dismiss
                    }
                })
            },
            Action(id: "copyPath", title: "Copy Path", icon: .symbol("doc.on.doc")) { ctx in
                ctx.host.copyToPasteboard(url.path)
                return .keepOpen
            },
            Action(id: "trash", title: "Move to Trash", icon: .symbol("trash"), needsConfirmation: true,
                   confirmationMessage: "Move “\(name)” to the Trash?") { ctx in
                ctx.host.moveToTrash(url) ? .dismiss : .failed("“\(name)” could not be moved to the Trash")
            },
        ]
        if context.item.kind == .folder {
            list.append(Action(id: "browse", title: "Browse Into", icon: .symbol("folder"), countsAsPick: false) { _ in
                .setQuery(BrowseQuery.text(forFolder: url.path))
            })
        }
        return list
    }
}

/// Extras for a kind another module owns: listed after the owner's, never the default.
@MainActor
final class AppExtras: ActionProvider {
    func actions(for context: ActionContext) -> [Action] {
        guard let url = context.item.payload.fileURL else { return [] }
        var list = [Action(id: "showInfo", title: "Show Info", icon: .symbol("info.circle")) { ctx in
            ctx.host.showInfo(url)
            return .dismiss
        }]
        if context.host.isApplicationRunning(at: url) {      // the host is there when the list is built
            list.insert(Action(id: "quit", title: "Quit", icon: .symbol("xmark.circle")) { ctx in
                ctx.host.quitApplication(at: url)
                return .dismiss
            }, at: 0)
        }
        return list
    }
}
// in the module's register(in:):
registrar.add(actions: FileActions(), for: [.file, .folder])
registrar.add(actions: AppExtras(), for: [.app])
```

**The host.** `ActionProvider.actions(for:)` and `Action.perform` both get an
`ActionContext` (`item`, `query`, `host`), so the list itself can depend on the
host: Quit only while the app runs, Open With from the applications the host
lists. Every side effect and every question about the machine goes through
`ActionHost`: `open`, `open(_:withApplicationAt:)` (Open With, Open in
Terminal), `openURL`, `reveal`, `copyToPasteboard`, `copyFile`, `quickLook`,
`moveToTrash`, `isApplicationRunning(at:)`, `applications(toOpen:)`,
`quitApplication(at:)`, `showInfo`, and `ranker`. The app's host uses
NSWorkspace, FileManager and the pasteboard; tests pass `RecordingActionHost`
(in MonocleCore), set `runningApplications` / `applicationsToOpen` /
`trashSucceeds`, and compare its `effects`.

**Outcomes.**

| Outcome | The launcher then |
|---|---|
| `.dismiss` | hides |
| `.keepOpen` | goes back to the results, on the row the action was run on (the query is run again, since Forget may change the order) |
| `.setQuery(text)` | puts the text in the search field and runs it |
| `.showActions(title:actions:)` | shows a further list for the same item; Escape or Shift-Tab goes back one level |
| `.failed(message)` | shows the message as a single row; Return or Escape goes back |

**Confirmation.** `needsConfirmation: true` makes the launcher ask first, with
`confirmationMessage` (default: the action's title and a question mark) over
the item's title. If no confirmer is installed (a host that forgot) the action
is refused, not run.

**Picks.** A pick is reported to the ranker for every action that ended in
`.dismiss`, `.keepOpen` or `.setQuery` and has `countsAsPick: true` (the
default). An action that only opened a list or failed is not a pick; the action
chosen from that list is.

## 6. The ranker hook: learning (`Ranker.swift`)

Text scoring knows nothing about usage. The `Ranker` is where "typed this,
picked that" lives, and it is how the launcher learns: type "ch", Chess is
first, pick Google Chrome instead, and "ch" comes to mean Chrome.

```swift
@MainActor
final class LearnedRanker: Ranker {
    private var picks: [String: [ItemID: Int]] = [:]     // Query.key -> item -> times picked running
    private let storage: StorageRoot
    private let clock: any MonocleClock

    init(storage: StorageRoot, clock: any MonocleClock) {
        self.storage = storage
        self.clock = clock
    }

    func load() { /* read storage.moduleDirectory("Learning") */ }
    func flush() { /* write what is pending */ }

    func recordPick(_ event: PickEvent) {
        picks[Query.key(for: event.query), default: [:]][event.item.id, default: 0] += 1
    }

    func learnedItemIDs(for query: Query) -> [ItemID] {
        Array((picks[Query.key(for: query.raw)] ?? [:]).keys)
    }

    func rerank(query: Query, candidates: inout [Candidate]) {
        guard let learned = picks[Query.key(for: query.raw)] else { return }
        for i in candidates.indices {
            guard let n = learned[candidates[i].item.id] else { continue }
            candidates[i].score += Int32(8 * n)                       // a boost on the real text score
            if n >= 2 { candidates[i].pin = PinLevel.learned }         // an override: row 0
            candidates[i].tieBreak += TieBreak.usageStep               // usage outranks a file's date
        }
    }

    func forget(itemID: ItemID, query: String?) {
        if let query { picks[Query.key(for: query)]?[itemID] = nil } else { for k in picks.keys { picks[k]?[itemID] = nil } }
    }

    func hasMemory(of itemID: ItemID, query: String) -> Bool { picks[Query.key(for: query)]?[itemID] != nil }
}
// in the module's register(in:):
let ranker = LearnedRanker(storage: registrar.storage, clock: registrar.clock)
registrar.setRanker(ranker)
registrar.onStart { ranker.load() }                          // before the first keystroke
registrar.onStop { ranker.flush() }                          // at quit
```

- `recordPick` fires on every commit path: Return, Command-digit, a click, and
  an action chosen from the Tab list. `PickEvent.query` is the text typed to
  find the item, exactly as typed, never the text typed to filter the action
  list; `position` is the row it was on and `topItemID` what was on row 0.
- **Keys.** Remember under `Query.key(for:)` (trimmed, lowercased), so "Ch",
  "ch" and "ch " are one abbreviation.
- `rerank` runs inside the keystroke on the synchronous rows (at most 50 per
  routed provider, plus the learned items brought back). It is also called
  with **a subset** of the rows for the same query: each late batch on its own,
  one provider's rows after its index changed, even a single row. What it does
  to a candidate must therefore depend only on that candidate and the query,
  never on which other rows are in the array. Answer from memory; persist in
  the background.
- `learnedItemIDs` names items to consider although no provider returned them
  (cut off by a provider's top 50). The pipeline fetches each from its provider
  through `Provider.candidate(for:query:)`, **with its real text score**, so a
  boost adds to the right number. An id is dropped when its item is gone, when
  its provider is not routed for the text, or when it does not match the text.
  For "weaker boosts on neighbouring queries" return the neighbours' ids too
  and let the provider decide whether they match.
- `query.keyword` is set when an **exclusive** keyword is active ("w cats").
  Do not carry memory from keyword-less texts over to such a query.
- `tieBreak`: add whole multiples of `TieBreak.usageStep`.
- Until MonocleLearning registers a ranker the app uses `PassthroughRanker`.

The hook is exercised end to end with test doubles: `RankerHookTests` and
`InterfaceReviewTests` in MonocleCoreTests (boost after one pick, override
after two, forget, an item outside the top 50 with its real score, routing),
and `InterfaceReviewUITests` in MonocleUITests (the "ch" to Chrome example
typed and picked through the controller, then forgotten from the Tab list).
The real policy (SPEC 13: growing boost, override after the same pick twice
running, weaker boosts for neighbouring queries, 30-day half-life) is
MonocleLearning's to implement; its stub file states it. **Learning itself is
not in this build.**

## 7. Modules (`Modules.swift`)

```swift
enum NotesModule: MonocleModule {
    static let moduleName = "Notes"

    struct Options: Codable, Equatable {
        var enabled = true
        var folder = "~/Notes"
    }

    static func register(in registrar: ModuleRegistrar) {
        registrar.add(provider: NotesProvider())
        registrar.setKindRank(15, for: "note")                       // after apps, before folders and files
        registrar.add(actions: FileActions(), for: [.file, .folder])
        registrar.add(actions: AppExtras(), for: [.app])

        let ranker = LearnedRanker(storage: registrar.storage, clock: registrar.clock)
        registrar.setRanker(ranker)
        registrar.onStart { ranker.load() }                          // before the first keystroke
        registrar.onStop { ranker.flush() }                          // at quit

        func options() -> Options { registrar.settings.settings.moduleSettings(moduleName, as: Options.self) ?? Options() }
        func change(_ edit: (inout Options) -> Void) {
            var o = options()
            edit(&o)
            registrar.settings.update { $0.setModuleSettings(moduleName, o) }
        }
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Notes", symbol: "note.text") {
            [SettingsField(id: "enabled", label: "Show notes in results", kind: .toggle,
                           get: { .bool(options().enabled) }, set: { v in change { $0.enabled = v.boolValue ?? true } }),
             SettingsField(id: "folder", label: "Notes folder", kind: .text(placeholder: "~/Notes"),
                           get: { .string(options().folder) }, set: { v in change { $0.folder = v.stringValue ?? "" } })]
        })
        registrar.add(menuCommand: MenuCommand(title: "Notes", isChecked: { options().enabled }) { change { $0.enabled.toggle() } })
    }
}
```

(One module would not really register a provider, file actions and the ranker;
the example shows every call in one place.)

The composition root (`Sources/Monocle/Modules.swift`) already lists every
module, so wiring a filled-in stub is zero lines there. `ModuleRegistrar` hands
out `storage`, `settings` (a `SettingsStore`: read, `update`, `observe`) and
`clock`, and takes:

| Call | For |
|---|---|
| `add(provider:)` | a source of result rows; the app calls its `start(host:)` and `stop()` |
| `add(actions:for:)`, `actions.registerForAllKinds(_:)` | actions (section 5) |
| `setRanker(_:)` | the one ranker (section 6) |
| `onStart(_:)`, `onStop(_:)` | lifecycle for modules without a provider (the ranker's store, the currency cache): start handlers run once after all modules registered and before the providers start; stop handlers at quit after the providers stopped |
| `setKindRank(_:for:)` | where a kind you minted stands among equal scores |
| `add(settingsPane:)` | a page of the settings window, as data: `SettingsField`s of kind `.toggle`, `.text`, `.number`, `.choice`, `.table`, `.button`, `.info`, each with `get`/`set` closures over `JSONValue`. MonocleSettingsUI renders it |
| `add(menuCommand:)` | a status-menu command; `isChecked` makes it an on/off switch with a tick |
| `setSettingsPresenter(_:)` | the settings window (MonocleSettingsUI) |
| `onReindex(_:)` | runs after every provider's `reindex()` |
| `provide(_:_:)` / `service(_:)` | services between modules |

Services are how modules find each other without importing each other:
`registrar.provide(CurrencyRateSource.self, rates)` in one module,
`registrar.service(CurrencyRateSource.self)` in another, **looked up when
needed, not inside `register`**. Frozen service protocols:

- `CurrencyRateSource` (MonocleCurrency provides, MonocleCalc reads);
- `IndexStatusSource` (MonocleFiles provides): `indexFolders`, `rescan()`, and
  an `onChange` callback so the index window need not poll.
  `IndexFolderStatus.path` is the folder exactly as written in
  `Settings.indexedFolders`;
- `SettingsPresenter` (MonocleSettingsUI): `showSettings()` (status menu and
  Command-comma in the panel), `showIndexManagement()` (status menu > Manage
  Index…, shown once a presenter exists);
- provided by the app: `ThemeCatalog`, and `HotkeyStatusSource` (`activeChord`,
  `pressCount`, `statusLine`, `lastFailure`, and `suspend()` / `resume()` for a
  recorder control; there is no recorder control in MonocleUI).

## 8. Storage, settings, timing

- `StorageRoot`: every persistent file hangs off one injectable folder
  (default `~/Library/Application Support/Monocle`; `--storage-root DIR`
  overrides). `settings.json`, `Themes/`, `Logs/timing.jsonl`,
  `Modules/<Name>/` for module data.
- `Settings` (hotkey, theme name, indexed folders, exclusion rules, visible row
  count, **`modules`**) is JSON with tolerant decoding: a missing or bad key
  takes its default and is listed in `problems` (shown in the status menu).
  - **Module settings** live in `modules`, one JSON value per module name:
    `settings.moduleSettings("Clipboard", as: MyOptions.self)` to read,
    `store.update { $0.setModuleSettings("Clipboard", options) }` to write.
    They are saved, observed and round-tripped like any other setting.
  - Top-level keys this build does not know are kept and written back.
  - A hotkey must be a key code 0 to 127 with at least one of Command, Option,
    Control; `HotkeyChord.validated` and decoding are the only ways to make
    one, and its fields cannot be set afterwards.
  - The file can be edited by hand while the app runs: `SettingsStore` reads it
    again before every change and each time the status menu opens, so an edit
    is never overwritten. A file that is not valid JSON is never overwritten
    either: changes stay in memory and a problem line says so.
- Timing: `LatencyRecorder` keeps samples in memory and `TimingLog` appends
  them as JSON lines (rolling at 1 MB into `timing.1.jsonl`), encoded and
  written on a utility queue. Samples come only from **real** key presses:
  "show" (hotkey event to handler, handler to ordered front, handler to
  commit), "key" (key-down event to dispatch, dispatch to text change, engine,
  rows, display, commit, total) and "select" (arrow keys). The key interval
  starts at the key-down event's own timestamp. A query re-run by an action
  (`.keepOpen`, `.setQuery`) is not a keystroke and is not recorded. The same
  intervals are emitted as signposts (subsystem `app.monocle.personal`, Points
  of Interest). Status menu > Show Timing Summary, or
  `Monocle --timing-report`, prints percentiles against the SPEC 3 targets.

## 9. UI

- `ListViewport` (Core): the scrolling window. Fixed visible rows (9 by
  default, from settings) over up to 50 results; the selection never wraps; the
  window scrolls to keep one row of context beyond the selection; the wheel
  moves the window and drags the selection along so Return never acts on a row
  that is off screen.
- `LauncherState` (Core): key handling as a pure reducer: results list or
  action list, Up/Down, Page Up/Down, Home/End, Return, Tab, Shift-Tab, Escape
  (back one level, then hide), Command-1 to 9 for the visible rows. The key set
  is closed (see section 12).
- `ResultListView`: one `CALayer` per **visible** row, drawn with Core Text,
  plus a slim position indicator that shows only when there are more results
  than rows. The indicator sits in the window's padding to the right of the
  rows, not on them. Only rows whose content or selection changed are redrawn,
  so the cost of a keystroke is bounded by the visible row count.
- Text: each line sits on the baseline an AppKit label of the same font would
  use (`ThemeStyle.labelMetrics`), with font smoothing left at the context
  default. A test compares the row's text with an `NSTextFieldCell` drawing in
  the same kind of context: same pixel rows, same ink within 1%.
- `LauncherContentView`: the search box (an `NSTextField` plus our own
  placeholder label sharing its frame and font) and the list. It has no window
  reference and renders itself into a bitmap for tests.
- `LauncherController`: all behaviour without a window (text, keys, actions and
  their nested lists, picks, index changes, timing). `PanelController`: the
  panel around it, the confirmation alert, Command-comma.
- `IconCache`: bitmaps keyed by icon (path) and pixel size, rendered on a
  background queue; the keystroke path only reads the cache. The misses of one
  pass over the visible rows go out as one request and come back as one redraw.
- Themes are data (`Themes/*.json`, plus `<storage>/Themes/*.json`). Reading is
  tolerant: unknown keys ignored, missing keys defaulted, bad values replaced
  and reported; adding a token never breaks an older file.

## 10. Rules for module authors

1. Touch only `Sources/<YourTarget>/` and `Tests/<YourTarget>Tests/`.
2. The synchronous `query` runs inside the keystroke: no I/O, no locks that can
   block, no image loading, no network. An in-memory index answers there.
   `queryStream` is for slow sources only (section 2).
3. Item ids are stable and yours: `ItemID(provider: yourID, key: durableKey)`.
4. Persist only under `registrar.storage` (your `moduleDirectory`) or in
   `Settings.modules["<Name>"]`. Never `UserDefaults.standard`, never a
   hard-coded path under the home folder.
5. Side effects of actions, and questions about the machine while building an
   action list, go through `ActionContext.host`.
6. Only the owner of a kind marks an action `isDefault`. Register actions at
   the default priority.
7. `register(in:)` only registers. Loading and timers belong in a provider's
   `start(host:)` or in `registrar.onStart`; flushing in `stop()` or `onStop`.
8. Tests use temporary folders and an injected `StorageRoot`
   (`TemporaryStorage.make()`); they never read the user's Desktop, Documents,
   Downloads, Pictures or Movies, never touch the general pasteboard, never
   open a URL, never launch, quit or trash anything real, never show a window,
   and never print a real file or app name.
9. Never launch the app from a test or a script. The checks are `swift build`,
   `swift test`, and off-screen rendering.
10. Swift 6 language mode: providers, rankers and action providers are
    main-actor types; anything crossing to a background queue must be `Sendable`.

## 11. What is verified, and what is not

Verified by `swift test` (no window, no hotkey registration, no launch):

- The fast scorer equals the plain reference DP for every name under the bench,
  apps and files configs, and an exhaustive oracle on short names; the bench
  constants reproduce the published checksums of the 500,000-name synthetic
  corpus; top-50 boundary; per-slot priority order against the reference;
  single-slot score equals the full-scan score; 255-byte clamp; over-long
  queries; add, remove, rename, slot reuse and arena compaction.
- Ranking golden tests ("sa", prefix vs mid-word, initials, separators and
  digits, apps never losing to an identically named file).
- Merge stability, routing (whitespace, exclusive keywords, clashes), the
  ranker hook end to end (real score for brought-back items, routing), the
  selection-preserving refresh after an index change, action registry (default
  action independent of priority, host at list time, nested lists, failure),
  module registrar (lifecycle, settings panes, menu states, kind ranks), the
  Browse Into convention, the examples of this document.
- Scrolling window and key reducer; settings round trip, tolerant decoding,
  module settings and unknown keys surviving a save, hand edits, an unparseable
  file left alone; hotkey value validation; timing log, rotation and report.
- Apps provider on fake bundles in a temporary folder (scan rules, a symbolic
  link judged by its target, incremental rescan, FSEvents on that folder,
  `candidate(for:query:)`), and the real scan of the standard application
  folders finding Finder, Terminal, System Settings, Mail, Activity Monitor and
  Safari (names of Apple's own apps only).
- Controller behaviour through key handling: default action, Tab list, nested
  list and Escape one level at a time, failure notice, confirmation refused
  without a confirmer, `.keepOpen` returning to the same row and not recorded
  as a keystroke, an index change keeping the selection and the scroll
  position, icons of one keystroke landing in one redraw.
- Theme files: all six load with no problems; tolerant decoding; WCAG contrast
  for every non-system text pair at 4.5:1 and every state or position pair
  (caret, selected-row fill, position indicator) at 3:1, with **one** accepted
  exception: Claude Light's clay selection fill against ivory is 2.96:1 (its
  text is 5.9:1). Pairs that involve system colours follow this Mac's accent
  colour and are measured against a nominal backdrop, so the test asserts only
  a floor for them and **prints** the ones under their requirement. On the Mac
  this was built on those are: System Light caret on the search box 2.96:1, and
  System Dark selected-row fill on the window 2.63:1.
- Off-screen pictures per theme in `build/snapshots/`: empty with placeholder,
  results with a selected row, scrolled with the indicator, the action list, no
  match, icons pending, truncation. Pixel checks on backgrounds, the selected
  row, the indicator, and that the placeholder and typed text share a baseline
  and are not clipped.
- Layer-row text against an AppKit label cell: same baseline, same weight.

Measured, not asserted (release build with testing enabled, the first 56,636
names of the synthetic bench corpus, 200 runs per query, one run on a busy
machine): engine medians 0.3 to 1.7 ms per query and worst p99 1.8 ms. Against
one run before the per-slot priority was added, most queries are 0 to 5%
slower, with two outliers ("photo" +9%, "readme" +29%, 0.36 to 0.46 ms) that
one run cannot separate from noise; nothing got faster. 20 to 32 microseconds
per keystroke are spent in the pipeline outside the providers (37 to 90
before). The
reviewers found the port level with the benchmark for two letters and more and
1.15 to 1.5 times slower for one letter; that gap is still there. The real
corpus (lighter than the synthetic one) was not timed in this package, so SPEC
12's 1 ms / 2 ms figures are neither confirmed nor refuted for the port.

Not verified (needs a person at the keyboard, or was deliberately not run):

- Anything in `PanelController`, `HotkeyCenter.register` / `suspend` /
  `resume`, `StatusMenuController.install`, `SystemActionHost`,
  `TextWindowController`, and the executable's `main.swift` and `AppDelegate`:
  they compile, and their value logic is tested, but the app was never launched.
- That Option-Space reaches this app (registration succeeding does not show
  delivery; the status menu says whether a press ever arrived). That a failed
  hotkey change really falls back to the previous chord and writes it back.
- That the non-activating panel takes the keyboard on every show, hides on
  losing key status, and that the field editor draws typed text on the same
  baseline as the cell does (the off-screen pictures draw the cell).
- The confirmation alert: that Monocle hands activation back to the previous
  application afterwards and that the panel is key again after Cancel. No
  action that confirms ships yet; check on screen before Move to Trash does.
- Command-comma in the panel, and the status menu's Manage Index… item.
- Real latency: no real key press has been timed in this build. The recorder
  and report exist to answer that the first time the app is used.
- Materials: the System themes' blur, and Liquid Glass (`"material": "glass"`),
  have not been seen. Snapshots replace the blur with a nominal grey.
- Icon rendering through NSWorkspace, FSEvents on the real application folders,
  behaviour on a second display with another scale, the window shadow.
- Signing: `scripts/make_app.sh --no-sign` was run; the signing branch was not.

## 12. Decisions on what v1 leaves out

Recorded so nobody designs around a gap that is deliberate:

- **Learning is a stub.** The hook (section 6) is frozen and tested with
  doubles; the launcher does not learn until MonocleLearning is filled in.
- **Non-ASCII matching is byte-exact** (section 3): no Unicode normalisation,
  no case folding beyond A-Z. It will show with file names. The fix is inside
  the engine (normalise names and queries to one form at index and query time)
  and changes no interface.
- **No streamed cold tier.** The file index answers synchronously (section 2).
- **Clipboard history holds text and file entries only.** `ItemPayload` has no
  image or rich-text case and `ActionHost.copyToPasteboard` takes a string.
- **The launcher's key set is closed.** Command-Return as the way into an ask
  mode (SPEC 15) is not expressible; the AI module offers typed-text hand-off
  through a keyword and/or a fallback row, and file hand-off through an action.
- **One level of confirmation text.** An action supplies the question
  (`confirmationMessage`); the informative line is always the item's title.
- **Scoring is not tuned further here.** Known and left for learning to
  outweigh: initials are penalised by the length of the first word ("am":
  Audio MIDI Setup before Activity Monitor), and one-letter queries order all
  name-start matches by name length.

## 13. The 24 prototype review findings

| # | Finding | Status here |
|---|---|---|
| 1 | Layer text thinner and lower than AppKit labels | Fixed and tested: label baseline metrics, default smoothing, pixel comparison with a label cell |
| 2 | System themes were fixed hex over a material | Fixed: `system:` colour tokens, one material for both, light tint, `glass` available. Not seen on screen |
| 3 | Hotkey registration says nothing about delivery; no single-instance guard | Addressed: press count in the status menu, instance guard with its own port name. Delivery itself unverified |
| 4 | Focus (b): activation never checked | Moot: only the non-activating panel exists |
| 5 | Focus (b): no hand-back after dismiss | Moot for the panel. The confirmation alert does activate; it hands back afterwards (unverified) |
| 6 | Timings held only at scripted pace | Addressed by design: only real key presses are recorded. No numbers yet |
| 7 | Keystroke interval started at the text change | Fixed: starts at the key-down event's timestamp; sub-intervals recorded; tested with an injected origin |
| 8 | Snapshots and contrast table disagreed about the backdrop | Fixed: both use `Theme.nominalBackdrop`; the snapshot test checks the pixels against it |
| 9 | Claude Code selected row 1.39:1 | Fixed and tested (clay fill, dark text; text-on-selection, caret and fill pairs are in the report) |
| 10 | Claude Light selection was rust | Fixed: exact clay `#D97757` with `#141413` text. Fill vs window is 2.96:1, stated in the test |
| 11 | Malformed theme values silent; strict decoding | Fixed and tested: tolerant parse, per-value report, no placeholder colour |
| 12 | Subtitle tail truncation, circular corners, radii, Command glyph | Fixed: middle truncation (pictured), continuous corners on layers, inner radii not above the window's, system font for the hint |
| 13 | Empty, no-match, placeholder-icon states never rendered | Fixed: all are snapshots |
| 14 | Command shortcuts broke with Caps Lock or the keypad | Fixed and tested (`commandDigit`, `editAction`, `isSettingsChord`) |
| 15 | Hotkey object not safely re-registrable | Fixed by construction (handler installed once, every ref released, id checked, teardown; a failed change goes back to the previous chord). Not exercised: tests do not register |
| 16 | Saved hotkey values not validated | Fixed and tested (`HotkeyChord.validated`, settings decoding, no public setters) |
| 17 | Self-tests registered the live hotkey and overlapped | Moot: there is no self-test mode; tests never register or show anything |
| 18 | Tab selected the query; hidden helper as default target; click timing; shadow; scale change | Fixed: Tab and Shift-Tab are taken from the field (tested); empty query shows nothing and hidden helpers are excluded (tested); click acts on mouse-up; shadow invalidated on resize and theme re-applied on a scale change (both unverified on screen) |
| 19 | First show differed from later shows | Fixed: the controller resets to the empty state at init and at every hide (tested) |
| 20 | Show timings from back-to-back cycles | Moot for tests; real shows are recorded as they happen |
| 21 | "First frame" was not an observation of visibility | Addressed: the end point is named `handler_to_commit` and the report says what it cannot see |
| 22 | Sample counts off by one | Moot: no scripted cycles; the report prints n and flags under 200 |
| 23 | Focus (b) activation refused once | Moot |
| 24 | SwiftUI redraw inferred | Moot: no SwiftUI list |
