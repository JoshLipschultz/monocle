# Monocle architecture

This is the foundation of the real app: one focus model (a pre-created,
non-activating `NSPanel`), one list implementation (custom-drawn layer rows),
and the seams that the feature modules plug into. The interfaces in sections
2 to 8 are **frozen**: feature modules are written against them in parallel and
must not need to change them. If one turns out to be wrong, raise it with the
owner of MonocleCore instead of editing around it.

When the first nine modules were put together a few additions were made where
their authors were blocked. They are additive: nothing written against the
earlier interfaces changed meaning. Two of them are new requirements all the
same: a type that conforms to `ActionHost` must add the two new calls, and a
`switch` over `ItemIcon` must handle the new case. They are described in place
and listed in section 14, with what is in this build and how the modules rank
against each other.

Requirements are in `../SPEC.md` (sections 3, 4, 5, 8, 9, 12, 13). How to fill
in a stub module is in `MODULE_GUIDE.md`. Every code example in this document
is compiled and run by `Tests/MonocleCoreTests/ArchitectureSnippetsTests.swift`.

## 1. Targets

| Target | What it is | Depends on |
|---|---|---|
| `MonocleCore` | Model, engine, pipeline, actions, ranker hook, settings, storage, timing, the pure navigation model. No AppKit. | nothing |
| `MonocleUI` | Themes, the list, the content view, the panel, hotkey, icon cache, status menu. | Core |
| `MonocleApps` | The applications provider (synchronous path) and its Open / Show in Finder actions. | Core |
| `MonocleActions`, `MonocleCalc`, `MonocleCurrency`, `MonocleAI`, `MonocleSystemCommands`, `MonocleSettingsPanes`, `MonocleRunningApps`, `MonocleEmoji` | Implemented feature modules, each an adapter over its kit (section 14 says what each registers). | Core, and the module's kit from `../kits` (table in `MODULE_GUIDE.md`) |
| `MonocleFiles`, `MonocleLearning`, `MonocleWebSearch`, `MonocleClipboard` | **Stubs.** Each has an entry point that registers nothing yet. | Core, and the module's kit |
| `MonocleSettingsUI` | The settings window: General, Index (once there is a file index), Features (the modules' pages) and About. | Core, UI |
| `MonocleTestSupport` | Doubles and fixtures for tests: `FixedClock`, `TemporaryStorage`, `RecordingProviderHost`, `FixtureProvider`. Linked by test targets only. | Core |
| `Monocle` | Executable: the composition root only (`main.swift`, `AppDelegate.swift`, `Modules.swift`). | everything except TestSupport |

Every library target has a test target of the same name plus `Tests`; every
test target depends on `MonocleTestSupport`. All targets are declared in
`Package.swift` already. One more test target, `MonocleIntegrationTests`,
links every module, MonocleUI and the kits' pure-logic products: it registers
all modules together over fakes (section 11).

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
- `ItemIcon` is a reference (`.fileIcon(path:)`, `.symbol(name)`,
  `.glyph(string)`, `.none`). The UI resolves it off the keystroke path;
  providers never load images. A glyph is a character drawn in the icon's
  place: an emoji in its own colours, a plain character ("⌘") in the row's text
  colour.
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
quit, `reindex()` from the status menu, and `launcherDidShow()` each time the
panel has been put on screen (default: nothing). That last one is for a
provider whose answers depend on the machine at this moment (which apps run,
whether a disk is mounted): it runs on the main actor right after the panel is
ordered front, outside the timed show interval and before the first keystroke,
so it must return at once, do its looking in the background and report a
difference with `indexDidChange`. `ProviderHost` gives:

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
`Sources/Monocle/Modules.swift`), and then the actions marked `isDestructive`,
in that same order, after everything else: a module registered later (the
assistants' hand-off, Forget) can therefore never put a harmless row under
Move to Trash. The agreed priorities are **0 for anything registered for
specific kinds and -100 for `registerForAllKinds`**; pass no other number. If
two providers offer the same action id for an item, the earlier one wins.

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
`quitApplication(at:)`, `hideApplication(at:)`, `forceQuitApplication(at:)`,
`showInfo`, and `ranker`. The app's host uses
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

**Confirmation.** `needsConfirmation: true` makes the launcher ask first. The
alert shows `confirmationMessage` (default: the action's title and a question
mark), under it `confirmationDetail`, the sentence about what will be lost or
changed (default: the item's title), and a button named `confirmationButton`
(default: the action's title) next to Cancel. If no confirmer is installed (a
host that forgot) the action is refused, not run.

**Destructive actions.** `isDestructive: true` marks an action that removes,
ends or loses something (Move to Trash, Quit, Force Quit, Restart). It does one
thing: the Tab list shows such actions last (see the order below). It does not
by itself make the launcher ask, and it does not change how the confirmation
looks: the alert has the default style and an ordinary default button, as the
system's own Restart, Shut Down, Log Out and Empty Trash dialogs have.
**Interface gap, reported and not patched around:** a red (destructive) button
belongs only where something is lost for good (Force Quit, Empty Trash), and
`isDestructive` cannot tell those from Restart or Quit. A second flag on
`Action` (say `losesData`) would let the alert use the critical style and a
destructive button for exactly those; until then no button is marked.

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
| `add(settingsPane:)` | a page of the settings window, as data: `SettingsField`s of kind `.toggle`, `.text`, `.number`, `.choice`, `.table`, `.button`, `.info`, each with `get`/`set` closures over `JSONValue`. MonocleSettingsUI renders it: the modules' pages are listed in the sidebar of one tab, Commands, in registration order (a toolbar tab each would not fit) |
| `settingsPaneDidChange(_:)` | what your page shows changed by itself (an update finished, a command failed): if the page is on screen it is read again. `observeSettingsPanes` / `removeSettingsPaneObserver` are the settings window's side of it |
| `add(menuCommand:)` | a status-menu command; `isChecked` makes it an on/off switch with a tick |
| `setSettingsPresenter(_:)` | the settings window (MonocleSettingsUI) |
| `onReindex(_:)` | runs after every provider's `reindex()` |
| `provide(_:_:)` / `service(_:)` | services between modules |
| `makePipeline()` | for the app (and the integration tests): the `QueryPipeline` over the registered providers, the ranker and the kind ranks |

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
  Index…, shown once a presenter and an `IndexStatusSource` exist),
  `showAbout()` (status menu > About Monocle) and `showWelcome()` (the first
  launch); the last two default to `showSettings()`;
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
  of Interest). Status menu > Show Timing Summary (it takes the place of
  Rescan Now while Option is held), or `Monocle --timing-report`, prints
  percentiles against the SPEC 3 targets.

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
- A row whose subtitle is empty has its title centred in the row, not sitting
  above a gap (`RowLayout.soloTitleBaseline`).
- `LauncherController`: all behaviour without a window (text, keys, actions and
  their nested lists, picks, index changes, timing). `PanelController`: the
  panel around it, the confirmation alert, and the chords a menu bar would
  carry (below); after each show it calls `launcher.launcherDidShow()`, which
  reaches every provider.
- **Text that finds nothing** (in the results, or typed into an action list)
  shows one line, "No Results", with the search symbol. It is drawn only: the
  list model stays empty, so it has no selection and no Command-1 hint, and
  Return, a click and Tab do nothing on it. An empty field shows no line, and
  neither does a keyword with nothing after it yet ("="). Known consequence:
  text on its way to something ("42" before "42*2", "1e-" before "1e-3*2")
  shows the line for the keystrokes at which nothing matches, and so would a
  provider that answers only through a stream, until its first rows arrive.
- **Chords without a menu bar** (`WindowChord`, in MonocleUI). Monocle has no
  main menu, so the chords one would carry are recognised as values and
  carried out by the windows themselves. In the panel: Command-comma opens
  Settings, Command-1 to 9 pick a row, Command-A/C/V/X/Z and Shift-Command-Z
  edit, Control-Command-Space opens Emoji & Symbols, Command-W closes the
  panel, and so does Command-Q (section 12). In the app's ordinary windows
  (`ChordWindow`: Settings and the timing summary): Command-W, Command-M,
  Command-Q (quits Monocle), the editing chords and Emoji & Symbols.
- The confirmation alert: the default style; the first button goes ahead and
  is the default (its key equivalent is set to Return outright), as in the
  system's own Restart and Empty Trash dialogs; Escape cancels. No button is
  marked destructive (section 5). Repeated key-downs are dropped while it is
  up, so a Return key still held from choosing the action cannot answer it.
- The status menu, top to bottom: Show Launcher with the active shortcut beside
  it (`KeyNames.menuKeyEquivalent`); one disabled line per problem, in plain
  words, only when there is one (`HotkeyCenter.problem`, bad settings values,
  theme files; status numbers stay in the log); Theme; Settings…; Manage Index…
  (when there is an index); Rescan Now (Show Timing Summary while Option is
  held); the modules' commands; About Monocle; Quit Monocle (Command-Q).
- `IconCache`: bitmaps keyed by icon (path) and pixel size, rendered on a
  background queue; the keystroke path only reads the cache. The misses of one
  pass over the visible rows go out as one request and come back as one redraw.
  Glyph icons are drawn with Core Text; `isTemplate(_:)` says whether an icon is
  a mask to fill with the text colour (every symbol; a glyph that came out as a
  one-colour shape) or a picture to draw as it is (a Finder icon, a colour emoji).
- Themes are data (`Themes/*.json`, plus `<storage>/Themes/*.json`). One name
  is not a file: "System" is System Light or System Dark, whichever appearance
  the Mac is in (`ThemeStore.find` resolves it through `systemIsDark`; the app
  observes `NSApp.effectiveAppearance` and applies the other one when it
  changes). Reading is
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
- Layer-row text against an AppKit label cell: same baseline, same weight. A
  title without a second line is centred in its row.
- Each implemented module on its own, over fakes (its own test target).
- **All modules together** (`MonocleIntegrationTests`, over fakes: made-up
  applications, a made-up running-app list, a recording system control, a
  scripted exchange-rate answer, fixed "installed assistants", a temporary
  storage root): the harness registers them in the order of `Modules.swift` (a
  test reads that file and fails when the two drift); the app's own
  `register(in:)` entry points register together without a clash and without
  writing anything (they are registered, never started); no keyword is claimed
  twice; typical queries give sensible first rows (an application name prefix,
  "2+2", "100 usd in eur" through the real currency service, "bluetooth",
  "lock", ":smile", "ask why is the sky blue?", "quit"); for every one of 215
  application names and every prefix of it up to six letters an application is
  on row 0; keyword-scoped providers say nothing without their keyword and an
  exclusive keyword silences everyone else; every row of a mixed list has a
  well-formed action list (one default, first; no id twice; destructive
  actions last; a question, and a button name, for each action that asks);
  every SF Symbol named by a row, an action or a settings page exists on this
  macOS; a settings page that changes by itself is read again while it shows;
  showing the launcher makes the running-app list and the system commands'
  availability be read again once they are older than a moment (a clock the
  test moves, a recording scheduler and state query); every provider finds
  its own rows again by id, the assistants' ask rows included; no title starts
  with an exclusive keyword; a command found only by another name is under an
  application that shows the typed word; the running-app commands do not
  answer to scattered letters; `switch ` keeps a running app on row 0 while the
  Switch Control page stays reachable; a pane found through a keyword names it;
  subtitles end alike; Force Quit, Show in Finder, Get Info and the copy
  actions are worded and behave alike across modules.
- Off-screen pictures with every module registered (`build/snapshots/mixed-*`
  and `settings-module-*`): lists mixing applications, commands, panes, answers,
  emoji and ask rows in a dark and a light theme, action lists (a running app,
  an emoji with its skin tones, a settings pane), and each module's settings
  page. They were looked at; what they showed and what was fixed is in
  section 14.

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

**One keystroke with every provider registered** (`KeystrokeBenchmarkTests`,
release build with testing enabled, 215 made-up application names, 34 key
presses typed one letter at a time, 400 runs each in alternation with a
pipeline holding the applications alone, medians, three runs on one busy
machine that agreed within 2 µs):

| | Applications alone | All seven providers | Added |
|---|---|---|---|
| Median key | 2.2 µs | 27 µs | 25 µs |
| Slowest key ("stu a") | 1.1 µs | 52 µs | 51 µs |
| One letter ("s", 50 rows) | 11 µs | 39 µs | 28 µs |

(Measured again after the second review: three release runs agreed within 2 µs.
Before it the three rows were 24, 47 and 35 µs with every provider; the
difference is the settings panes explaining their rows.)

So the other providers are not free on a plain application query: together
they add about 25 µs per key, which is 2.5% of the 1 ms engine budget and 0.7%
of the 4 ms keystroke budget of SPEC 3. Asked one by one for the same texts,
the System Settings panes take 11 to 34 µs (the kit's search over 51 panes
and 94 sections, eight rows more than are shown, and the check that each row
explains itself); system commands 0.4 to 2.0 µs; running apps 0.3 to 0.7 µs;
the assistants 0.2 to 0.4 µs; the calculator and emoji under 0.2 µs (they
return at their first check); the rest of the difference is the pipeline
removing duplicates and sorting rows from more than one provider. A debug
build is about 80 times slower in the settings-pane search (0.5 to 4 ms per
key), which is why `swift test` asserts only that nothing hangs; the release
run asserts 250 µs for the slowest key and 125 µs added.

Not verified (needs a person at the keyboard, or was deliberately not run):

- Anything in `PanelController`, `HotkeyCenter.register` / `suspend` /
  `resume`, `StatusMenuController.install`, `SystemActionHost`,
  `TextWindowController`, and the executable's `main.swift` and `AppDelegate`:
  they compile, and their value logic is tested, but the app was never launched.
- That Option-Space reaches this app (registration succeeding does not show
  delivery; the first press is written to the log). That a failed
  hotkey change really falls back to the previous chord and writes it back.
- The status menu as drawn: that the shortcut appears beside Show Launcher for
  every chord (it is a real key equivalent, so pressing it while the menu is
  open also runs the item), and that holding Option swaps Rescan Now for Show
  Timing Summary (two items with empty key equivalents and different modifier
  masks).
- Command-W, Command-Q and Control-Command-Space in the panel, and whether the
  Emoji & Symbols palette attaches to the non-activating panel and types into
  the search field, or takes key status and so hides the panel. The same
  chords in the timing window (`ChordWindow`).
- That "System" follows a change of the Mac's appearance while Monocle runs
  (key-value observation of `NSApp.effectiveAppearance`).
- The first launch: that the Settings window opens on General once, with the
  line about the shortcut, and not again.
- That the non-activating panel takes the keyboard on every show, hides on
  losing key status, and that the field editor draws typed text on the same
  baseline as the cell does (the off-screen pictures draw the cell).
- The confirmation alert: that Monocle hands activation back to the previous
  application afterwards and that the panel is key again after Cancel; that
  Return presses the first button and Escape the second; that repeated
  key-downs are really dropped while it is up. **Actions that confirm now
  ship** (Force Quit, Quit All Other Apps, Restart, Shut Down, Log Out, Empty
  Trash, Eject All Disks, Relaunch Finder, Relaunch Dock, Show or Hide Hidden
  Files; Move to Trash once file rows exist): this is the first thing to check
  on screen.
- Every real mechanism behind the modules: the system commands (osascript,
  IOKit sleep, the private lock call, unmount), switching to, hiding and
  quitting running apps, Hide and Force Quit through `SystemActionHost`, the
  `x-apple.systempreferences:` links, the `claude://` and `googlegemini://`
  links, the exchange-rate request (endpoint and response shape included), the
  login item, the folder chooser. All of them are constructed only in the
  modules' public `register(in:)` and have never run.
- That `launcherDidShow` arrives after each show, and that the settings window
  redraws a page on `settingsPaneDidChange` in a live window.
- Glyph icons in the live panel (they are drawn off-screen in the pictures, by
  the same code).
- Command-comma in the panel, and the status menu's About Monocle item.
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
- **Action rows have no key hints and no extra search words.** The Tab list is
  filtered on titles only, so "delete" does not find Move to Trash, and the
  kits' shortcut hints (Command-Y for Quick Look and so on) are neither shown
  nor honoured.
- **Nothing can be said after the panel has hidden.** `Action.perform` is
  synchronous and `.dismiss` hides the launcher, so a command that fails
  afterwards (Automation denied, a disk that would not eject) shows only on the
  module's settings page and in the log.
- **Command-Q in the launcher panel closes the panel; it does not quit
  Monocle.** SPEC 14 says Command-Q quits, and it does from the Settings window
  and from the status menu (Quit Monocle, Command-Q). The panel is different:
  it floats over another application whose menu bar is showing, so the chord
  is as likely meant for that application, and a launcher that quit on a slip
  of the hand would be gone until the next login. It is never passed on to the
  application behind.
- **No application chooser in module settings.** `SettingsField.Kind` has text,
  number, choice, table, button and info. "Keep running" (Running Apps) is
  therefore a one-column table of bundle identifiers typed by hand, and
  "Terminal app" (Files & Folders) a path. What is needed in Core: a kind such
  as `.application` (a Choose… button over an open panel on /Applications,
  showing icon and name) and a list-of-applications variant with plus and minus
  under the list, as on the Index tab. Reported, not patched around.
- **The first launch is one window, not a tour.** With no settings file yet the
  Settings window opens on General (the shortcut recorder, the theme) with one
  line saying which shortcut opens the launcher. Folders are not offered:
  there is no file search to set them for.
- **Nothing about files is shown until files ship.** No Index tab, no Manage
  Index… and no Files & Folders page while no module publishes an
  `IndexStatusSource`; About says "apps, commands and quick answers".
- **Scoring is not tuned further here.** Known and left for learning to
  outweigh: initials are penalised by the length of the first word ("am":
  Audio MIDI Setup before Activity Monitor), and one-letter queries order all
  name-start matches by name length.

## 13. The 24 prototype review findings

| # | Finding | Status here |
|---|---|---|
| 1 | Layer text thinner and lower than AppKit labels | Fixed and tested: label baseline metrics, default smoothing, pixel comparison with a label cell |
| 2 | System themes were fixed hex over a material | Fixed: `system:` colour tokens, one material for both, light tint, `glass` available. Not seen on screen |
| 3 | Hotkey registration says nothing about delivery; no single-instance guard | Addressed: the first press is logged, a failed registration is a line in the status menu, instance guard with its own port name. Delivery itself unverified |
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

## 14. What is in this build, and how the modules fit together

**Registration order** (`Sources/Monocle/Modules.swift`): Apps, RunningApps,
Files, Calc, Currency, WebSearch, Clipboard, Emoji, SystemCommands,
SettingsPanes, Actions, AI, Learning, SettingsUI. Files, WebSearch, Clipboard
and Learning are stubs: there are **no file or folder rows, no web searches,
no clipboard history and no learning** yet. The actions for files and folders
(MonocleActions, MonocleAI) are registered and tested and wait for those rows.

| Provider id | Rows (kind) | Keywords | Without a keyword |
|---|---|---|---|
| `apps` | applications (`app`) | none | matches names |
| `runningApps` | running apps (`runningApp`), Quit All Other Apps and Hide Others (`runningAppsCommand`) | `running `, `quit ` (exclusive), `switch ` (not exclusive: its rows are pinned above what the others answer) | only the two commands, and only to the start of their names, from two letters on ("hi", "quit a"); never scattered letters or a later word |
| `calc` | one answer (`calculation`, pinned above matches) | `=` (exclusive) | only for text that is maths and computes something |
| `emoji` | emoji and symbol characters (`emoji`) | `:`, `emoji ` (exclusive) | nothing |
| `system` | system commands (`systemCommand`), under the app's names (`SystemCommandCatalogue.monocle`) | none | whole phrase, prefix or word prefix of a title or another name |
| `settingsPanes` | System Settings panes and sections (`settingsPane`) | none | titles and keywords, at most 8 rows; a row found through a keyword names it in its subtitle, scattered letters of a keyword find nothing |
| `ai` | Ask Claude / Ask Gemini (`ai.prompt`, pinned below matches), new-chat commands (`ai.command`) | `ask `, `claude `, `gemini ` (not exclusive) | ask rows for three or more words or a question mark; commands by name |

**Kind ranks** (who is first among equal scores; lower is earlier): `app` 0,
`runningApp` 0, `calculation` 1, `text` 2, `action` 3, `runningAppsCommand` 3,
`systemCommand` 4, `ai.command` 4, `settingsPane` 5, `clipboard` 5,
`webSearch` 6, `ai.prompt` 7, `emoji` 10 (the default), `folder` 20, `file` 21.
Scores come first, so the ranks only decide ties, and the providers without an
engine place their rows on the engine's scale so that ties happen where they
should:

- A title prefix scores `ScoreScale.prefixMatch`, exactly what the engine gives
  an application whose name starts with the text. On that tie the application
  is first, then a command, then a settings pane: "lock" lists an app called
  Lockbox, then Lock Screen the command, then Lock Screen the pane.
- A match where a later word of a title starts ("light" in "Adobe Lightroom")
  scores `ScoreScale.wordStartMatch`, again the engine's own number (a test
  holds the two together).
- A system command found **only** through another name ("power" for Shut Down,
  "light" for Turn Dark Mode On or Off) does not show what was typed. It scores
  one point under `wordStartMatch`, so every row whose title shows the typed
  text where a word starts is above it, whatever its kind: Microsoft
  PowerPoint for "power", Adobe Lightroom for "li". If the command's own title
  matches at least as well ("lock", "display"), the title's score is used.
- Everything weaker (keywords, later words, sections) scores below a prefix.

**No row is shadowed by an exclusive keyword.** `running `, `quit ` and
`emoji ` are the exclusive word keywords; a test sweeps every pane, section,
command title and other name for one that starts with such a keyword and its
space. ("Switch Control" did, which is why `switch ` is not exclusive.) An
installed application called "Quit …", "Running …" or "Emoji …" would still be
found only up to the space; its first word alone finds it.

**Wording.** One name for one thing, in every module: Rescan Now; Shortcut;
Escape; "Rates from <day>"; Get Info (also for applications); Copy <the thing>
with the Copy symbol, closing the launcher; Show in Finder with the enclosing
folder, home as "~"; Force Quit asking in the system's words. Subtitles are
third-person fragments without a full stop (`MODULE_GUIDE.md`, "Wording"). The
kits' strings that differ are replaced in the adapters, never in the kits:
`SystemCommandCatalogue.monocle` (titles; the kit's own stay as other names),
`SystemCommandText` (subtitles, two symbols), `ContextualActions` (Get Info,
the Copy Path symbol, the Force Quit question), `AIText` (Title Case, full
stops). An integration test checks the rules across modules.

**Commands that ask first** besides the kit's five (Restart, Shut Down, Log
Out, Empty Trash, Eject All Disks): Relaunch Finder, Show or Hide Hidden Files
(both quit Finder; the system's own Relaunch asks too) and Relaunch Dock
("dock" is also what one types for the Dock's settings). What runs at once is
what a second Return undoes or what harms nothing: Lock Screen, Sleep, Sleep
Displays, Start Screen Saver, Turn Dark Mode On or Off, Mute, Unmute, Show
Desktop, Hide Others.

**Actions per kind.** `app`: MonocleApps (Open, the default; Show in Finder),
then MonocleActions (Hide, Get Info, Copy Bundle Identifier, Copy Path, Quit,
Force Quit; the three about a running app only while it runs). `file`,
`folder`: MonocleActions (Open the default) and MonocleAI (Send to Claude,
Open in Claude Code). Each provider module owns the default of the kinds it
issues. No action id is offered twice for one item, and the destructive ones
are last.

**Additions to the frozen interfaces** made while putting the modules together
(new parameters and protocol members have defaults, except the two `ActionHost`
calls, which every conforming type must add, and the new `ItemIcon` case,
which every exhaustive `switch` over it must handle):

| Addition | Why |
|---|---|
| `ActionHost.hideApplication(at:)`, `forceQuitApplication(at:)`, with `RecordingActionHost` effects `.hide`, `.forceQuit` | Hide and Force Quit for an application row had no way through the host and were left switched off |
| `Action.confirmationDetail`, `confirmationButton`, `isDestructive`; destructive actions last in `ActionRegistry` | three modules could pass only one line of text to the alert, and a module registered later could list rows under Move to Trash |
| `Provider.launcherDidShow()`, `QueryPipeline.launcherDidShow()`, called by the panel after each show | two modules refreshed machine state from the keystroke path for want of a cue |
| `ItemIcon.glyph(String)`, `IconCache.isTemplate(_:)` | an emoji could not be a row's icon |
| `ModuleRegistrar.settingsPaneDidChange(_:)` and its observer calls | a page showing "Updating…" stayed that way until it was shown again |
| `ModuleRegistrar.makePipeline()` | one place where the app and the integration tests build the pipeline |
| `RowLayout.soloTitleBaseline` | a row without a subtitle had its title above an empty line |
| `ScoreScale.wordStartMatch(queryLength:config:)` | a provider without an engine needs the engine's number for "starts a later word" to stay under it (second review) |
| `SettingsPresenter.showAbout()`, `showWelcome()`, both defaulting to `showSettings()` | the status menu's About Monocle and the first launch (second review) |
| `WindowChord`, `ChordWindow`, `KeyNames` in MonocleUI (moved from MonocleSettingsUI, now public) | the panel, the timing window and the status menu need the same chords and key names as the settings window |
| `ThemeStore.automaticName`, `systemIsDark`, `isAutomatic(_:)`; `find` resolves "System" | a theme that follows the Mac's appearance |
| `StatusMenuModel.launcherShortcut` in place of `hotkeyLine`; `StatusMenuController.onAbout` | the status menu shows commands and problems, not a delivery counter |

**What the pictures showed, and what was changed because of them.** Action
rows without a subtitle had the title sitting high in the row (now centred,
and the running-app actions say what they do). The emoji led the title next to
a generic smiley icon (now the emoji is the icon). A longer name for the
System Settings page of Monocle's settings was cut off in the sidebar (it is
"Settings Panes" now, which fits). On the module pages labels that wrapped
onto a second line were shortened ("Terminal app", "Currencies", "Offer Ask
Claude and Ask Gemini"), and the Terminal field's placeholder, a path that was
cut off at the field's edge, became the word Terminal. The lists themselves
(mixed kinds in a dark and a light theme, the nested skin-tone list, `switch`
with a settings page under the running apps, the No Results line in every
theme, the commands under the app's own names) and the module pages draw
without clipping. Restart and Shut Down use
the login window's pair of symbols (`restart.circle`, `power.circle`); the
triangle still points left, as the system's does.

**The second review** (correctness and polish, against the integrated app)
changed, besides the wording: alias-only command matches rank under any title
that shows the typed word; the running-app commands answer only to the start of
their names; `switch ` stopped being exclusive; a half-typed exponent ("1e+")
shows no answer; copy actions close the launcher; the confirmation alert lost
its destructive button; the status menu lost its delivery counter and gained
the shortcut, About and Command-Q; Command-W and Command-Q work in the panel
and the timing window; text that finds nothing says "No Results"; "System"
follows the Mac's appearance; the first launch opens Settings once. Left for
the owner: "1e" and "2e" still read as a number times e (as "2pi" does), and
"50% off" answers 0.5 (both CalcKit's reading); the kits still hold the old
strings (`StandardCommands`, `StandardActions`, HandoffKit's `Actions`), which
the adapters replace; SPEC 4 still says "Show Info" for applications.

**Decisions taken here that the owner may want to revisit.** Under the `quit`
keyword Return quits the selected app (elsewhere it switches to it), and each
row there says so ("Return quits Safari"). Typing
"quit" alone puts Quit All Other Apps first; it asks before doing anything.
Lock Screen uses the private login-framework call (no Accessibility
permission; `SystemCommandsModule.lockStrategy`). The Currency switch stops
the daily request only; Update Now still asks once. "New Claude chat" is
hidden until switched on in settings.json (`modules.AI.showUnconfirmedRoutes`;
the switch is no longer on the Assistants page), because that link is
unconfirmed. The settings tab holding the modules' pages is called Features
(`CommandsPaneViewController.tabTitle`). Relaunch Finder, Relaunch Dock and
Show or Hide Hidden Files ask first although the kit runs them at once
(`SystemCommandCatalogue.rewordings`). The dark-mode command is titled Turn
Dark Mode On or Off, not the reviewer's Switch Appearance, so that "dark" is
still in the title. Command-Q in the panel closes it (section 12).

