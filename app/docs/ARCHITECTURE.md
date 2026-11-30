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

A second round put the last four modules in (files, web searches, clipboard
history, learning) and closed what the first had left open: matching that does
not care about accents, the "No Results" line no longer flashing under the
typing, a file-search switch the settings window can reach, an application
chooser and a confirming button for module settings pages, and a mark for
actions that lose data for good. Those additions are additive too, with one new
requirement: a `switch` over `SettingsField.Kind` must handle `.application` and
`.applicationList`. Section 14 lists them under "The second round".

Wave 3 (input and search, SPEC 16 to 18) added the search-engine mode, editable
keywords and the Index & Keywords window's hooks: search scopes declared on a
keyword (`ProviderKeyword.scope`) and entered from a row (`Item.scopeEntry`),
generated engine tiles (`ItemIcon.tile`), the user's keyword overrides
(`Settings.keywordOverrides`) and the `KeywordCatalog` that edits them,
`SettingsPresenter.showIndexAndKeywords(page:)`, and Command chords caught as
the key arrives (`PanelChord`). All additive, with two new requirements: a
`switch` over `ItemIcon` must handle `.tile`, and one over `LauncherKey` or
`LauncherEffect` must handle `.deleteBackwardInEmptyField` and `.leaveScope`.
**Section 15 is the reference for these hooks**; section 14 lists them under
"Wave 3".

Requirements are in `../SPEC.md` (sections 3, 4, 5, 8, 9, 12, 13). How to fill
in a stub module is in `MODULE_GUIDE.md`. Every code example in this document
is compiled and run by `Tests/MonocleCoreTests/ArchitectureSnippetsTests.swift`.

## 1. Targets

| Target | What it is | Depends on |
|---|---|---|
| `MonocleCore` | Model, engine, pipeline, actions, ranker hook, settings, storage, timing, the pure navigation model. No AppKit. | nothing |
| `MonocleUI` | Themes, the list, the content view, the panel, hotkey, icon cache, status menu. | Core |
| `MonocleApps` | The applications provider (synchronous path) and its Open / Show in Finder actions. | Core |
| `MonocleActions`, `MonocleCalc`, `MonocleCurrency`, `MonocleAI`, `MonocleSystemCommands`, `MonocleSettingsPanes`, `MonocleRunningApps`, `MonocleEmoji`, `MonocleFiles`, `MonocleLearning`, `MonocleWebSearch`, `MonocleClipboard` | The feature modules, each an adapter over its kit (section 14 says what each registers). None is a stub any more. | Core, and the module's kit from `../kits` (table in `MODULE_GUIDE.md`) |
| `MonocleSettingsUI` | The settings window (toolbar tabs General, Features, File Search, About; grouped SwiftUI forms); the Index & Keywords window (Folders, Search Engines, Keywords; section 15.3); and the three-step welcome. | Core, UI |
| `MonocleSelection` | Instant Send (SPEC 20): hold detection on the shortcut (`InstantSendController` over SelectionKit's `HoldDetector`), reading the selection after a hold, the permission explainer row, the subject's own action list, and the send hook (`SubjectTargets`, section 5). | Core, UI, SelectionKit, HandoffKit |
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
  `.glyph(string)`, `.tile(MonogramTile)`, `.none`). The UI resolves it off the keystroke path;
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
  background and install it on the main actor. MonocleFiles does exactly this.
- `queryStream(_:)` is only for sources that are slow by nature (network, a
  subprocess). Know its limits before using it: a streamed row lands **below the
  selected row** however good it is (SPEC 8.2), so with the selection on row 0
  it can never become what Return runs. Do not use it as the main path of an
  index. What it no longer does is empty the list on every key: when the
  synchronous rows of a keystroke are none and a stream is still running, the
  launcher keeps the previous text's rows on screen, as a picture nothing can
  be run on, until the first batch arrives, the streams end or a third of a
  second passes (`QueryPipeline.isAwaitingStreams`, `onStreamsFinished`;
  section 9). No shipped module streams.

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

The prefix a provider declares is its default. The user may rename or switch
off any keyword (`Settings.keywordOverrides`, changed through
`KeywordCatalog`; section 15). The router then matches the user's prefix but
hands the owner the keyword **as declared**: `Query.keyword` is the declared
`ProviderKeyword` and `Query.raw` is spelled with the declared prefix ("eb
lego" typed, "ebay lego" handed over), so a provider that compares
`keyword.prefix` or re-parses `raw` keeps working. A switched-off keyword is
ordinary text (`Query.keyword` nil). A provider that parses `raw` for its own
keywords **must check `query.keyword` first**: text it receives without one is
plain text even if it starts with what used to be a keyword. A keyword can also
open a **search scope** (`ProviderKeyword.scope`; section 15).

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

Matching is case-insensitive subsequence matching on the name. A name or a
query of ASCII alone is matched byte for byte, as in the benchmark. One with
other characters is matched through its **search key**
(`MatchEngine.searchKey`): canonically decomposed, the combining marks of the
Latin, Greek and Cyrillic scripts removed (and ø, ł, đ, ı taken as the plain
letter), composed again, then lowercased. So "e", "é" and "É" all find "École",
"resume" finds "Résumé", and a name the file system stored decomposed (e +
combining acute) matches one typed precomposed, and the other way round. The
accented capital at a name start still counts as the capital it is. Marks that
are part of the letter (kana, Hangul, Indic scripts) are left alone. The key is
made once per name when it is stored and once per query, never per candidate:
the scan loop is unchanged, and an ASCII name or query never reaches that code
(measured: section 11). `ScoringConfig.foldsAccents` turns the key off; only
`.bench` does, because the benchmark's definition compares bytes. Names are
clamped to 255 bytes of their key. A query whose key is over 64 bytes matches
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

**Filing** (Move to…, Copy to…, Make Alias in…; SPEC 24). `FileFiling` (MonocleCore, because
MonocleActions' Tab rows and MonocleSelection's folder targets both use it and feature modules do
not link one another) builds the rows, the destination list (`FolderIndex.folderItems()`, published
by MonocleFiles, recent destinations first from `Ranker.recentPicks(forQuery: "monocle.dest")`),
the Replace / Keep Both / Stop list and the notices. The disk work goes through the host's
`filingState(of:in:)`, `moveItems(_:to:progress:)`, `copyItems(_:to:progress:)`, `makeAlias` and `undoFiling`,
whose defaults answer "unsupported". `FilingCore` is the one FileManager implementation: the app's
host runs it with the real Trash, `TempDirActionHost` (MonocleTestSupport) with a trash folder of its
own in a temporary directory, so tests file real files without touching the user's. A move then
calls `FolderIndex.applyMove(from:to:)`, so the file is found at its new place on the next keystroke.
`ActionContext.modifiers` carries ⌘/⌥/⌘⌥ held with Return (`LauncherController.sendSelection(modifiers:)`).
Work that goes on after `perform` returned (a large copy, a move to another disk) reports through
`ActionContext.updateNotice`: the launcher replaces that action's own notice while it still shows
(matched by a per-run serial), and keeps a late failure for the next show. Three generic `Action`
hooks serve the destination list: `distinguisher` (drawn only when titles collide on screen),
`sentence` (the header while the row is selected) and `browse` (Right arrow opens its list; Left
arrow leaves it). A destination is learned in the completion path only, so a failure or Stop teaches nothing.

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
system's own Restart, Shut Down and Log Out dialogs have.

**Actions that lose data for good.** `losesData: true` (with
`needsConfirmation`) says that what the action destroys cannot be got back:
unsaved changes (Force Quit, from an application row and from a running-app
row), the contents of the Trash (Empty Trash), the clipboard history (Clear
Clipboard History). For exactly those the confirmation is a **critical alert**
(`PanelController.alertStyle(losesData:)`). Move to Trash (Put Back), Quit,
Restart, Shut Down, Log Out, Quit All Other Apps and Eject All Disks stay in
the ordinary style. No button is marked destructive in either: AppKit may guard
such a button against the keyboard, and the user has just pressed Return on the
action. An integration test lists every confirming action the launcher can
show and holds the critical ones to those three.

**Picks.** A pick is reported to the ranker for every action that ended in
`.dismiss`, `.keepOpen` or `.setQuery` and has `countsAsPick: true` (the
default). An action that only opened a list or failed is not a pick; the action
chosen from that list is.

**Instant Send's send hook (`SubjectTargetProvider`, SPEC 20).** While the
launcher holds a subject (what a hold of the shortcut picked up), Return,
Command-digit and a click on a result row do NOT run the row's default action.
`LauncherController.runDefault` asks
`ActionRegistry.sendAction(subject:to:)`, which asks the registered
`SubjectTargetProvider`s in registration order
(`registrar.add(subjectTargets:)`) for the action that sends the subject's
item to the row, and runs the first answer through the ordinary path
(confirmation, outcome, pick). A row nobody answers for runs nothing: the
launcher shows a notice ("“Report.pdf” can’t be sent to “Calculator”"), and
Escape goes back to the rows with the subject still there. The hook is kept
apart from the kinds' actions on purpose: it never changes what Return does
without a subject, the owners' Open and Tab lists stay as they are, and the
module that answers needs no place in the registration order. MonocleSelection
answers for apps (open the files with it), Claude (the app, or one of
MonocleAI's Claude rows: hand the files to a Cowork task or the text to a new
chat), folders (a list of Move to “Folder” and Copy to “Folder”, each asking
first; never the folder the items are already in) and, for selected text, an
engine's OWN row (its `scopeEntry.text` is empty: "wiki" ↩ searches Wikipedia
for the text). A row about the typed text (a scope's submit row, a fallback
"Search Google for “zzzq”", a recent search) searches what its title says and
never sends the subject: inside a scope the header is the field and the
subject is not on screen. "Ask Claude: <question>" with text held sends the
question, a blank line, then the selection quoted (the question first, so a
length cut takes the end of the selection); with files held it shows a notice,
since Cowork cannot be given a question, which points at Tab: ask mode
(section 16) takes the files as chips and puts the question on the clipboard.
Typing "claude " with files held enters ask mode at once; with text held ask
mode stays out and this hook answers. A send to a row counts as a pick of the ROW for the typed text (typing
"pre" and sending to Preview teaches "pre" → Preview, as opening Preview
would); the subject itself is never recorded as a pick (its id is one hold's,
and nothing of it may be stored), also not when an action of its own Tab list
runs.

The hook also shapes the ranking while text is held. When the launcher shows a
subject it asks `ActionRegistry.queryTargets(for:)` once for a check of which
rows take the subject as their query (MonocleSelection: an enabled engine's own
row, the Claude app and Claude rows other than "Ask Claude: …"; nil for files)
and hands it to `QueryPipeline.subjectQueryTargets`. After the ranker, the
pipeline raises those rows to `PinLevel.subjectQuery` (between an ordinary row
and an answer) for a text of up to three characters outside a scope or
exclusive keyword, so "w" offers Wikipedia before WhatsApp, while a learned
override (`PinLevel.learned`) still wins. The check is built once per subject,
so a keystroke pays a kind compare per row. Every row the check accepts must
get a send action, or the top row would say it cannot be sent to. The launcher
does not report a pick of a row standing at `PinLevel.subjectQuery`: the rule
put it there, and learning it would leak into the ranking with nothing held.

```swift
@MainActor
final class SendToApps: SubjectTargetProvider {
    func sendAction(subject: Item, to context: ActionContext) -> Action? {
        guard context.item.kind == .app, let app = context.item.payload.fileURL,
              let file = subject.payload.fileURL else { return nil }
        return Action(id: "send:app", title: "Open \(subject.title) with \(context.item.title)") { ctx in
            ctx.host.open(file, withApplicationAt: app)
            return .dismiss
        }
    }
}
// in register(in:):
registrar.add(subjectTargets: SendToApps())
```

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
- Without a registered ranker a pipeline uses `PassthroughRanker`; in the app
  MonocleLearning registers `LearnedRanker`.

The hook is exercised end to end with test doubles: `RankerHookTests` and
`InterfaceReviewTests` in MonocleCoreTests (boost after one pick, override
after two, forget, an item outside the top 50 with its real score, routing),
and `InterfaceReviewUITests` in MonocleUITests (the "ch" to Chrome example
typed and picked through the controller, then forgotten from the Tab list).
The real policy (SPEC 13: growing boost, override after the same pick twice
running, weaker boosts for neighbouring queries, 30-day half-life) is
MonocleLearning's, over LearningKit (section 14). It is exercised with the real
modules in `MonocleIntegrationTests`: the "ch" to Google Chrome example typed
and picked through the launcher's controller, then forgotten from the Tab list.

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
| `add(settingsPane:)` | a page of the settings window, as data: `SettingsField`s of kind `.toggle`, `.text`, `.number`, `.choice`, `.table`, `.button`, `.application`, `.applicationList`, `.hotkey`, `.info`, each with `get`/`set` closures over `JSONValue`. A button that deletes or resets something sets `confirmation` (a `SettingsConfirmation`: question, what is lost, button name, `losesData`): the window asks with an alert and calls `set` only on a yes. `.application` is one application chosen with an open panel (value: its path, "" for none); `.applicationList` a list with plus and minus (value: bundle identifiers); `.hotkey` the shortcut recorder with a clear button (value: a `HotkeyChord` as JSON, `.null` for none; `refuse` turns a chord down with a sentence, `isProblem` draws `help` red; every Monocle shortcut is paused while it records). MonocleSettingsUI renders it: the modules' pages are listed in the sidebar of one tab, Features, in an order of use (`CommandsModel.order`; a toolbar tab each would not fit) |
| `settingsPaneDidChange(_:)` | what your page shows changed by itself (an update finished, a command failed): if the page is on screen it is read again. `observeSettingsPanes` / `removeSettingsPaneObserver` are the settings window's side of it |
| `add(menuCommand:)` | a status-menu command; `isChecked` makes it an on/off switch with a tick |
| `setSettingsPresenter(_:)` | the settings window (MonocleSettingsUI) |
| `onReindex(_:)` | runs after every provider's `reindex()` |
| `provide(_:_:)` / `service(_:)` | services between modules |
| `makePipeline()` | for the app (and the integration tests): the `QueryPipeline` over the registered providers, the ranker and the kind ranks, following `Settings.keywordOverrides` (`followKeywordOverrides(of:)`) |
| `keywordCatalog` | every declared keyword with the user's changes, and the one place that changes them (section 15) |

Services are how modules find each other without importing each other:
`registrar.provide(CurrencyRateSource.self, rates)` in one module,
`registrar.service(CurrencyRateSource.self)` in another, **looked up when
needed, not inside `register`**. Frozen service protocols:

- `CurrencyRateSource` (MonocleCurrency provides, MonocleCalc reads);
- `MathsDetecting` (MonocleCalc provides, MonocleWebSearch asks):
  `readsAsMaths(_:)` is true for text the calculator takes for maths, with or
  without an answer yet ("1e3", "5 km", "sqrt(16", "100 usd in", "50% off"), so
  no web search is offered under a sum on the keys before its answer; false
  for ordinary text and while the calculator is switched off;
- `PickRetention` (MonocleWebSearch provides, MonocleLearning asks once per
  pick): `retention(of:)` says what the learning store may keep of a pick:
  the text and the item, the use only (a search on an engine whose Remember
  searches is off), or nothing (a recent search, whose id is its query).
  Clear Search History and switching Remember searches off also forget the
  learned `keyword:<engine>` picks through `Ranker.forget(itemID:query: nil)`;
- `IndexStatusSource` (MonocleFiles provides): `indexFolders`, `rescan()`, an
  `onChange` callback so the index window need not poll, and the **file search
  switch**: `isEnabled` and `setEnabled(_:)` (defaults: true, and nothing).
  While it is off the index reads none of the folders and `indexFolders` is
  empty; `setEnabled(true)` is the moment the folders are first read, so the
  moment macOS may ask for access to them. `IndexFolderStatus.path` is the
  folder exactly as written in `Settings.indexedFolders`; `problem` is a few
  plain words when a folder cannot be indexed ("Folder not found", "Listed
  twice", "Scan incomplete"), shown in the folder's row;
- `SettingsPresenter` (MonocleSettingsUI): `showSettings()` (status menu and
  Command-comma in the panel), `showIndexAndKeywords(page:)` (status menu >
  Index & Keywords…, and Option-Command-I in the panel: the Index & Keywords
  window on an `IndexKeywordsPage`, `.folders`, `.searchEngines` or
  `.keywords`, or on the page it showed last when `page` is nil; the app calls
  it with nil; it must bring the window forward and activate the app),
  `showIndexManagement()` (kept for older presenters; the default of
  `showIndexAndKeywords` calls it), `showAbout()` (status menu > About
  Monocle) and `showWelcome()` (the first launch: the shortcut, then file
  search and its folders); the last two default to `showSettings()`;
- provided by the app: `ThemeCatalog`, and `HotkeyStatusSource` (`activeChord`,
  `pressCount`, `statusLine`, `lastFailure`, and `suspend()` / `resume()` for a
  recorder control, which pause and restore both of Monocle's shortcuts;
  `clipboardHotkeyChord` and `clipboardHotkeyProblem` for the Clipboard History
  one; there is no recorder control in MonocleUI);
- provided by MonocleClipboard: `ClipboardHistorySource` (`isEnabled`, the
  `scope` the Clipboard History shortcut opens and `hotkeyStatusDidChange()`).

## 8. Storage, settings, timing

- `StorageRoot`: every persistent file hangs off one injectable folder
  (default `~/Library/Application Support/Monocle`; `--storage-root DIR`
  overrides). `settings.json`, `Themes/`, `Logs/timing.jsonl`,
  `Modules/<Name>/` for module data.
- `Settings` (hotkey, theme name, indexed folders, exclusion rules, visible row
  count, **`modules`**, **`keywordOverrides`**, and wave 4's **`panelMaterial`**,
  **`showRowShortcuts`**, **`instantSendText`**, and **`clipboardHotkey`**: absent = ⌃⌥⌘V, "none" = cleared) is JSON with tolerant decoding: a missing or bad key
  takes its default and is listed in `problems` (shown in the status menu).
  - The three wave-4 options are typed properties with defaults (`.glass`,
    false, false) that are written to the file only once set, so a file that
    never mentions one is not rewritten with it. `panelMaterial`
    (`PanelMaterialSetting`, "glass" or "vibrancy", any case) is the System
    themes' material; `showRowShortcuts` draws the Command-digit hints on the
    rows over any theme; `instantSendText` lets Instant Send read selected text
    through Accessibility. The app applies the first two live
    (`PanelController.panelMaterial`, `PanelController.showsRowShortcuts`, which
    keeps the theme untouched so a theme or appearance change keeps the hints);
    Instant Send reads the third at each hold.
  - **Module settings** live in `modules`, one JSON value per module name:
    `settings.moduleSettings("Clipboard", as: MyOptions.self)` to read,
    `store.update { $0.setModuleSettings("Clipboard", options) }` to write.
    They are saved, observed and round-tripped like any other setting.
  - Top-level keys this build does not know are kept and written back.
  - `themeName` defaults to "System" (SPEC 18), which follows the Mac's
    appearance and accent colour.
  - `keywordOverrides` is a list of `KeywordOverride` (provider, the declared
    prefix, and `.rename(prefix)` or `.disable`), written only when not empty:
    `{"provider": "calc", "keyword": "=", "prefix": "#"}` or
    `{"provider": "calc", "keyword": "=", "disabled": true}`. A bad entry is
    dropped on its own with a problem line; the last entry for a keyword wins.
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
  (back one level: action list, then search scope, then hide), Backspace in an
  empty field (`.deleteBackwardInEmptyField`: leaves a search scope, nothing
  else), Command-1 to 9 for the visible rows. It also holds the active search
  scope (`scope`, section 15). The key set is closed (see section 12).
- `ResultListView`: one `CALayer` per **visible** row, drawn with Core Text,
  plus a slim position indicator for when there are more results than rows.
  Like an overlay scroller it is drawn only while the list scrolls
  (`revealIndicator`, called by the controller on the wheel and when a key moves
  the window) and fades 0.8 s later; a list at rest shows none. The indicator sits in the window's padding to the right of the
  rows, not on them. Only rows whose content or selection changed are redrawn,
  so the cost of a keystroke is bounded by the visible row count.
- Text: each line sits on the baseline an AppKit label of the same font would
  use (`ThemeStyle.labelMetrics`), with font smoothing left at the context
  default. A test compares the row's text with an `NSTextFieldCell` drawing in
  the same kind of context: same pixel rows, same ink within 1%.
- `LauncherContentView`: the search box (an `NSTextField` plus our own
  placeholder label sharing its frame and font) and the list. It has no window
  reference and renders itself into a bitmap for tests.
- Rows are one line (SPEC 19, section 9.1): the title's capitals are centred in
  the row; secondary text trails, right-aligned.
- `LauncherController`: all behaviour without a window (text, keys, actions and
  their nested lists, picks, index changes, timing). `PanelController`: the
  panel around it, the confirmation alert, and the chords a menu bar would
  carry (below); after each show it calls `launcher.launcherDidShow()`, which
  reaches every provider.
- **Rows that ask first are drawn with an ellipsis** ("Restart…", "Empty
  Trash…", "Move to Trash…"), as the Apple menu and Finder write such commands.
  Only the drawing changes: the item's and the action's titles, and so the
  alert's button, keep their words. In the Tab list it is the action's
  `needsConfirmation`; in the results the launcher asks the default action of
  the rows whose kind can ask (`LauncherController.kindsWhoseDefaultMayAsk`:
  system commands, Quit All Other Apps, Clear Clipboard History), at most once
  per row and text, so no application's or file's action list is built on a
  keystroke. An integration test holds every other kind's default to never
  asking. A notice (an action that failed) has no Command-digit beside it, and
  the Tab list of a row whose title is a sentence about the typed text (a web
  search, an Ask row, a clipboard item, an answer) is headed "Actions" alone.
- **Text that finds nothing** (in the results, or typed into an action list)
  says "No Results" in the header, with the search symbol and no rows (SPEC 19;
  before wave 4 it was a line in the list). The list model stays empty, so it
  has no selection and no Command-1 hint, and
  Return, a click and Tab do nothing on it. An empty field shows no line, and
  neither does a keyword with nothing after it yet ("="). In the results the
  line is the **settled** state: it is drawn once the text has stood for
  `LauncherController.standardSettleDelay` (0.35 s) without finding anything,
  so text on its way to something ("90" before "90*2", "100 usd in" before a
  conversion) shows an empty list for the keystrokes at which nothing matches,
  not a line that flashes in and out. `showsNoResults` is the state;
  `isNoResultsLineShown` says the line is on screen. The timer is injectable
  (`scheduleSettle`); `settleDelay: 0` draws at once. The same wait starts
  when the last row goes without a keystroke (its file was deleted, file
  search was switched off). (With web searches on, most text ends with "Search
  Google for …" anyway: what still finds nothing is numbers and maths without
  an answer, and text after an exclusive keyword.)
- **Rows held for a stream.** When a keystroke's synchronous rows are none and a
  provider is still streaming, the rows of the previous text stay drawn, without
  a selection or Command hints, until the first batch arrives, the streams end,
  or the settle delay passes (`isHoldingPreviousRows`). The model is the new
  text's and empty, so Return, a click, Command-digit and Tab do nothing on
  them. When the synchronous answer is empty and nothing streams, the answer is
  known and the old rows go at once.
- **Chords without a menu bar** (`WindowChord`, `PanelChord`, in MonocleUI).
  Monocle has no main menu, so the chords one would carry are recognised as
  values and carried out by the windows themselves. In the panel, through one
  pure table (`PanelChord.chord(modifiers:characters:)`): Command-comma opens
  Settings, Option-Command-I opens the Index & Keywords window (both hide the
  panel first), Command-1 to 9 pick a row, Command-A/C/V/X/Z and
  Shift-Command-Z edit, Control-Command-Space opens Emoji & Symbols,
  Command-W closes the panel, and so does Command-Q (section 12). The panel
  looks every key-down that carries Command up in that table in
  `LauncherPanel.sendEvent`, **before** the window dispatches it: the panel is
  non-activating, and with another app active the key-equivalent pass that
  reaches `performKeyEquivalent` is not reliably made (Command-comma did
  nothing). An event handled there goes no further (the keystroke timing still
  brackets it); one that is not goes on as before, and `performKeyEquivalent`
  asks the same table as a fallback. An editing chord goes to the panel's own
  first responder (the field editor) first, then nil-targeted. Settings and
  Index & Keywords write a line to the log when they fire. In the app's ordinary windows
  (`ChordWindow`: Settings and the timing summary): Command-W, Command-M,
  Command-Q (quits Monocle), the editing chords and Emoji & Symbols.
- The confirmation alert: the default style, or the critical style for an
  action that says `losesData` (section 5); the first button goes ahead and
  is the default (its key equivalent is set to Return outright), as in the
  system's own Restart and Empty Trash dialogs; Escape cancels. No button is
  marked destructive. Repeated key-downs are dropped while it is
  up, so a Return key still held from choosing the action cannot answer it.
- The status menu, top to bottom: Show Launcher with the active shortcut beside
  it (`KeyNames.menuKeyEquivalent`); one disabled line per problem, in plain
  words, only when there is one (`HotkeyCenter.problem`, bad settings values,
  theme files; status numbers stay in the log); Theme; Settings… (Command-comma);
  Index & Keywords… (Option-Command-I, `StatusMenuController.indexAndKeywordsKey`;
  shown whenever a settings presenter is registered); Rescan Apps and Files (Show Timing Summary
  while Option is held); the modules' commands; About Monocle; Quit Monocle (Command-Q).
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
  changes). It is the default for a fresh install (SPEC 18):
  `Settings.themeName` is "System" and `ThemeStore.defaultTheme` (used for a
  name that is not installed) is System, then Claude Dark. `Theme.fallback`,
  the theme built in code for when no file can be read and the source of
  defaults for missing keys, is still Claude Dark's values. Reading is
  tolerant: unknown keys ignored, missing keys defaulted, bad values replaced
  and reported; adding a token never breaks an older file.

### 9.1 The SPEC 19 header and rows (wave 4)

The approved look is `design/launchbar-mockups/out`; its README holds the metrics,
which the six themes now carry (`Theme.header`, `Theme.List.separatorColor` and
`showsShortcuts`, 680 wide, 8 inset, 56 header, 44 rows, 32 pt icons).

- **Header** (`LauncherHeader`, `HeaderItem`, set by `LauncherController.pushRows`
  on every change). `.item`: the selected row's 40 pt icon and name, the typed
  text right-aligned in small capitals (`ThemeStyle.smallCaps`); "Monocle" with
  the app icon when nothing is typed (`content.idleIcon`, from the bundle's
  `Monocle.icns`); "No Results" with the magnifier. `.field`: the visible field,
  its box, the magnifier or a scope's token, in the same 56 pt band so the list
  never moves. The field is the first responder in both: in the item header it
  is at alpha 0, never hidden (a hidden view gives up first responder), so
  editing, paste, input methods and dictation keep working; marked text switches
  to the field so a composition can be seen.
- **Which header** is a pure function, `LauncherController.showsField`, of the
  query and not of the selection, so arrowing never flips it: a scope, an
  exclusive keyword ("=", "~/", "/", ":"), a first row that is about the text
  (an answer, a clipboard entry, an Ask row, or the web search of the typed text
  when nothing else answered), or composing. Text that continues what the field
  showed and finds nothing for a moment ("12*7+") keeps the field.
- **Cost.** The header is four layers (icon, name, typed text, send badge), each
  redrawn only when what it shows changed: a keystroke that keeps the selected
  item redraws the typed text alone; an arrow redraws the icon and the name. The
  40 pt icons are a second size in `IconCache` (`headerImage(for:)`), never
  rendered on the key path; until one lands the row-size bitmap is shown. A
  picture icon is the layer's contents, so an arrow swaps it without drawing.
  Measured with `KeystrokeUICostTests` (release with testing, 40 keys and 16
  arrows by 200 rounds, three runs, off screen, the owner's Monocle running), from
  the text change to the committed layers. Before wave 4 (System Light, popover
  vibrancy): key median 27.6 to 28.6 µs, p99 491 to 500; arrow median 84 to 85,
  p99 384 to 390. After, System Light with vibrancy: key 51.5 to 52.0, p99 260 to
  264; arrow 59.1 to 59.7, p99 166 to 169 (Claude Dark: key 48, arrow 54). The
  header adds about 20 µs to the median key; the single-line rows took more off
  the arrows and the tails. With Liquid Glass in the view tree every commit costs
  about 90 µs more off screen (key 146 to 149, arrow 138 to 141); whether that
  holds on screen is not measured. The pipeline benchmark is unchanged (median
  key with every provider 36.9 before, 37.7 after; the 61,542-entry index 0.458
  and 0.473 ms median).
- **Rows** (`RowLayer`): icon, title, and trailing secondary text only where SPEC
  19 allows it (`LauncherController.secondaryText`: a file's parent folder name,
  an answer's expression, an engine row's "Search …"; two visible rows with one
  title are told apart by their folders). Folders end in a chevron
  (`RowModel.browsable`). 0.5 pt separators from x = 56 to W − 20, none beside the
  selection or after the last row. Hints ("⌘1", "Tab ⇥", "↩") are still in the
  model and drawn only when a theme sets `list.showsShortcuts`. Symbols are drawn
  in the secondary colour (white on the selection). The pointer moving over a row
  selects it (`ResultListView.onHover`; a real move only).
- **Instant Send** (SPEC 20). `LauncherSubject` (item and shown name) is the
  contract with the Instant Send module: `present(subject:)` resets the launcher
  and shows the subject in the header with an accent "Send" badge; typing finds
  targets as usual (the header keeps the subject); Tab lists the subject's own
  actions whatever is selected; Escape leaves a scope, then drops the subject,
  then hides; `reset()` (every hide) drops it. Return, Command-digit and a click
  on a row send the subject there through the send hook
  (`SubjectTargetProvider`, section 5); a row it cannot go to shows a notice and
  runs nothing. The shortcut delivers press and release (`HotkeyCenter.Event`):
  a press toggles the panel first, with its own timing stamps, exactly as a tap
  always has; only then is the frontmost app noted and the press handed to the
  hold detector. Past 0.3 s with the key down the selection of that app is read
  off the main thread (Finder files by Apple Events; other apps' text through
  Accessibility only with `instantSendText` on) and `present(subject:)` shows it.
  Hiding the panel cancels a read under way and drops the subject.
- **The Clipboard History shortcut** (`Settings.clipboardHotkey`, default
  ⌃⌥⌘V, "none" when cleared). The same `HotkeyCenter` holds it under a second
  hot key id (`registerClipboard`, `syncClipboard`), so one Carbon handler
  serves both and neither can take the other's delivery; Carbon is reached
  through `HotkeyBackend` (a fake in tests). Its presses go to
  `onClipboardPress` only, never `onEvent`, `onPress` or `pressCount`, so the
  hold detector never sees them; it has no fallback chord, is refused when it is
  the launcher's chord, and is registered only while the history is on (the app
  calls `syncClipboard` on every settings change). A press runs
  `PanelController.toggle(scope:)` and nothing else: hidden, the panel shows with
  `LauncherController.present(scope:)` done before the first frame (the
  history's scope with the field empty, its first row selected, from the rows
  already stored); up in another view, it switches in place; up in that scope,
  it hides. Nothing is read from the pasteboard before the frame: after it (and
  after an in-place switch) `launcherDidShow` lets the clipboard provider poll,
  and a copy found by that one look is asked for again and selected as the first
  row (`presentedAwaitsShowLook`); later copies follow the ordinary rule that the
  selected row and those above it stay put. Escape there hides in
  one key, and hiding from it keeps nothing. The scope is made by the module,
  not declared on the `clip` keyword, so typing "clip " is unchanged.
- **Material** (SPEC 18). The System themes say `"material": "glass"`;
  `PanelMaterial` (Settings key `panelMaterial`, "glass" or "vibrancy") picks
  `NSGlassEffectView` (the panel's body is its `contentView`, no tint colour) or
  an `NSVisualEffectView` (`.popover`) under the body. Brand themes stay opaque.
  `PanelController.panelMaterial` applies it, from `Settings.panelMaterial` at launch and on every change. The off-screen renders paint a flat
  stand-in for either (`ThemeStyle.renderBackdrop`).

**Wave 4 review, round 2 (integrator).**
- The header draws every picture through its layer's drawer, as the rows do;
  a bitmap set as layer contents came out upside down (the idle icon). A test
  pins orientation with a red-over-blue picture in the header and a row
  (`lb-orientation-header-and-row.png`); on screen it is a human check.
- `continuousRoundedPath` with a radius of half the short side or more is a
  capsule with circular ends (scope token, Send badge).
- "Tab ⇥" and "↩" (scope hints, SPEC 16) are drawn whatever
  `showsShortcuts` says; only the ⌘-digit hints follow it. With a subject
  held no row says "Tab ⇥" (Tab lists the subject's actions then).
- `Action.opensList` puts a chevron on action rows that open a further list
  (Open With…, Browse Into, Search With…, a folder's Move or Copy).
- A notice (`RowModel.isNotice`) is never drawn as the selection; its warning
  glyph is system orange, or the theme's accent where the selection is not the
  system's.
- Instant Send's permission explainer draws its next step as trailing text
  and the header reads "Instant Send" with its icon.
- Settings: one width (680) for every tab; About is a window of its own
  (`showAbout`), no longer a tab.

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
- The search key: "e", "é", "É", precomposed and decomposed, all find "École"
  however it is stored; Greek case; "ø" as "o"; kana and Hangul left alone; the
  fast scorer against the reference and against an exhaustive oracle on names
  with accents; `bench` still byte for byte (the published checksums hold).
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
  storage root, a made-up home folder in the temporary directory crawled by
  the real file index, a pasteboard that exists only in the test, the
  web-search table in memory, the learning store's save run by hand): the
  harness registers them in the order of `Modules.swift` (a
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
  actions are worded and behave alike across modules. With the last four
  modules: a file name finds the file, the newest first, with its folder as
  "~/…"; accented names typed plain or accented; an application before a file
  of the same name; "w cats" (the search first, no pin), "example.com", "clip"
  and "clip " (newest first, Return copies through the host); the Chess and
  Google Chrome example typed, picked and forgotten through the launcher's
  controller with the real ranker; learning for files and web searches and not
  for answers or clipboard rows; Browse Into from a folder's Tab list to the
  folder's contents; clipboard items and keyword searches silent without their
  keyword, the folder keywords exclusive; **with both switches off nothing of
  the user's is read, listed or written** (no index, no pasteboard object, no
  keyword), and switching on at run time brings rows and keywords without a
  relaunch; the File Search tab and the first-run step driving the real file search
  through `IndexStatusSource` alone; only Force Quit, Empty Trash and Clear
  Clipboard History ask with the critical alert.
- Off-screen pictures with every module registered (`build/snapshots/mixed-*`
  and `settings-module-*`): lists mixing applications, commands, panes, answers,
  emoji and ask rows in a dark and a light theme, files next to applications,
  web searches, the clipboard history, a learned pick, action lists (a running
  app, an emoji with its skin tones, a settings pane, a folder, a web search, a
  clipboard item, Forget Learned Pick), and each module's settings page (the
  ones that scroll also whole, `-whole`). They were looked at; what they
  showed and what was fixed is in section 14.
- The launcher's waiting: "No Results" drawn only after the text has stood
  (a hand-fired timer), called off by the next key; a stream-only provider's
  previous rows held, unrunnable, until its answer, its end or the delay.
- The settings window's new controls, over fakes: a button with a
  confirmation asks and runs only on a yes (and is refused with nobody to
  ask); the application picker and list; table columns sized by content.
- Wave 3 (`ScopeAndKeywordTests` in MonocleCoreTests, `ScopeModeTests` and
  `PanelChordTests` in MonocleUITests, the section 15 example in
  `ArchitectureSnippetsTests`): the panel's chord table (Command-comma,
  Option-Command-I with Caps Lock, the digits, close, palette, edits, and what
  is not a chord) and the status menu's matching key equivalent; renamed and
  switched-off keywords reaching their provider as declared, an override into
  another exclusive keyword reported as a conflict, the pipeline following
  the settings; overrides round-tripped and decoded tolerantly; the keyword
  catalog's list, its plain-words refusals (empty, spaces, too long, reserved,
  the same prefix, one that hides or starts another), its writes, switching
  off and on, restoring, and a keyword its provider keeps; scope entry by
  typing (one-letter keywords after one more character, renamed, switched off,
  Tab-only scopes), a scoped query going to its provider alone as if typed,
  kept across `refresh` and `reloadKeywords`; the reducer's Escape order and
  Backspace; and through the controller over a made-up engine provider: the
  token, placeholder and text on entry, paste, Backspace putting the keyword
  back (and the same keyword then typed as text), Escape order with an action
  list open, Tab on an engine row and on a fallback row, the "Tab ⇥" hint,
  Return's pick learned under "ebay lego", an action's `.setQuery` leaving the
  scope, a renamed keyword, the token's layout and radius rule, the tiles;
  `Item` growing by one reference only (136 bytes); the accent at 3:1 for the
  lightest and darkest shipped engine colours in every theme; and, with every
  real module (`KeywordOverrideIntegrationTests`), `=`, `clip` and `quit`
  renamed and switched off through the catalog, each provider answering under
  its new word as under its own, and `~/` refused.
- Wave 3 integrated (`WaveThreeIntegrationTests`, every real module over
  fakes): "ebay lego" typed into the launcher controller enters the eBay scope
  and Return opens SearchKit's own URL for it (recorded, not opened) and
  remembers the search, which the empty scope then lists; "eba" offers eBay
  with "Tab ⇥" and Tab enters it; Tab on "Search Google for “cats”" enters
  Google's scope carrying "cats"; Backspace in the empty field removes the
  token; Escape closes the action list, then leaves the scope, then hides;
  ":" renamed to ";;" and put back through the catalog; the Search Engines
  page's model over the real table (19 engines, a rename on the Keywords page
  seen on the page and routed at once, an edit in the sheet, adding and
  removing an engine, switching one off and on, the fallback refusal, the
  suggestions refusal, Search With… leaving out a switched-off engine); and
  Command-comma, Option-Command-I (with Caps Lock) and Command-1 as synthetic
  key-downs through `LauncherPanel.sendEvent` of a panel that is made as the
  app makes it and never ordered front. `StatusGlyphPictureTests` loads
  `Resources/MonocleTemplate.pdf` as the status item does and checks
  `Resources/Monocle.icns` holds the ten sizes.
- Off-screen pictures of the search-engine mode in every theme
  (`build/snapshots/<theme>-scope-1-empty.png` with the placeholder,
  `-scope-2-query.png`, `-scope-3-tab-hint.png` with ordinary rows and a
  fallback row, `-scope-4-engine-row.png`, `-scope-5-light-tile.png` (IMDb)
  and `-scope-5-dark-tile.png` (MDN) in two themes each, and
  `system-dark-glass-scope.png` with the accent on the panel's edge). They were looked at (section 15).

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

**The search key, before and after** (the engine alone, release build, the
first 56,636 names of the synthetic bench corpus, `files` config, the old and
the new engine compiled side by side into one process and run in alternation,
400 runs per query, three runs): over the 54,911 names that are ASCII the sum
of the fifteen queries' medians moved by +0.4% to +0.7% (13.1 ms to 13.2 ms),
and the slowest query ("re") by 0.0% to +0.8%. Two queries that match little
("img", "readme", 0.3 to 0.4 ms) were 3% to 7% slower in every run, 10 to 20
µs; the scan loop's source is unchanged, so this is taken to be code layout,
not verified. With the 1,725 accented names included the totals moved by 0.0%
to +0.8% and a few more names match ("e": 46,590 against 46,519). Building the
index took 10.1 ms against 7.7 ms (the 1,725 keys). The file module's own
benchmark on its generated ASCII tree was level (keystroke median 0.33 to 0.36
ms before and after).

**One keystroke with every provider registered** (`KeystrokeBenchmarkTests`,
release build with testing enabled, 215 made-up application names, 34 key
presses typed one letter at a time, 400 runs each in alternation with a
pipeline holding the applications alone, medians, three runs that agreed
within 1 µs). All ten providers and the learning ranker, file search on over a
dozen files, the clipboard history on:

| | Applications alone | All ten providers | Added |
|---|---|---|---|
| Median key | 2.2 µs | 35 µs | 33 µs |
| Slowest key ("s", 50 rows) | 11 µs | 70 µs | 59 µs |
| "stu a" | 1.2 µs | 59 µs | 58 µs |

(With the first seven providers and the four stubs the same run gave 31 µs, 57
µs and 56 µs: the four new modules and the ranker add about 4 µs at the median
and 13 µs on "s", most of it file rows being made.)

**The same with a file index of real size** (`FULL BENCH`: the generated tree
of 61,542 entries, 88 key presses typed a letter at a time towards
applications, files, a sum, a web search, a command, the clipboard and an
accented name, 200 runs each, three runs):

| Whole pipeline per keystroke | |
|---|---|
| Median | 0.43 ms |
| p99 | 1.64 to 1.66 ms |
| Worst of 17,600 | 1.8 to 2.3 ms |
| Slowest key ("re", and "ré" which is the same query) | median 1.63 ms, p99 1.78 ms |
| "s" / "safari" / "report" / "budget 20" | 0.90 / 0.11 / 0.82 / 0.28 ms |
| "2+2*3" / "w cats" / "clip me" / "résumé" | 0.10 / 0.05 / 0.07 / 0.18 ms |

On the slowest key the file provider alone takes 1.33 to 1.38 ms and every
other provider together about 0.03 ms. That is inside SPEC 3's keystroke
budget (4 ms at the median, 8 ms at p99, drawing included) and over its
provisional 1 ms for the engine on one- and two-letter queries, as the engine
measurements above already said; the generated names come from thirty words,
so "r" and "re" match nearly everything. A release build asserts 2 ms at the
median and 4 ms at p99.

So the other providers are not free on a plain application query: together
they add about 33 µs per key, which is 3% of the 1 ms engine budget and 0.8%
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

- Round 3 (`IntegratorRound3Tests`, `ReviewCorrectnessRound3Tests`): a phrase
  that starts with a word keyword still finds files and the web search; a
  command learned under two letters does not take row 0 of one; the Learning
  page names a learned search by its own text; browsing a folder ignores the
  case it is typed in; fallback searches and Ask rows are not learned, nor is a
  bare keyword; Forget only where something lifts the row; the ellipsis on rows
  that ask and the kinds that may; no Ask rows under a conversion; "90210" is
  searched; "g chrome" lists Google Chrome first; the menu-bar glyph
  (`build/snapshots/status-glyph.png`).

Not verified (needs a person at the keyboard, or was deliberately not run):

- **Quick Look** (round 3): the action now shows the system's Quick Look panel
  in Monocle's process (QuickLookUI loaded on first use, not linked, since it
  brings the Contacts frameworks with it) after the launcher has hidden; a
  controller put after NSApp in the responder chain gives it the file; when it
  closes Monocle hides so the previous app gets the keyboard back. None of this
  has run: that the panel appears, takes the keyboard, closes with Space or
  Escape and hands activation back is the first thing to check.
- The application icon (`Resources/Monocle.icns`, concept A from
  `design/icon/`, SPEC 18) in Finder, the About tab, alerts and System
  Settings, and the bead-chain glyph (`Resources/MonocleTemplate.pdf`, loaded
  as a template image by `StatusMenuController.glyph`) in a real menu bar
  (light, dark, highlighted).

- Anything in `PanelController`, `HotkeyCenter.register` / `suspend` /
  `resume`, `StatusMenuController.install`, `SystemActionHost`,
  `TextWindowController`, and the executable's `main.swift` and `AppDelegate`:
  they compile, and their value logic is tested, but the app was never launched.
- That Option-Space reaches this app (registration succeeding does not show
  delivery; the first press is written to the log). The same for the Clipboard
  History chord under its second hot key id, and the recorder in Settings >
  Features > Clipboard History as drawn. That a failed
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
- The first launch: that the window opens once on the two steps, that Continue,
  Back and Done work in a live window, that Done closes it, and that macOS asks
  about Desktop, Documents and Downloads at that moment and not before (the
  order is tested over fakes: nothing is read until `setEnabled(true)`).
- The real permission prompts and the denied path (EPERM) of the file index;
  FSEvents over long runs, sleep and other volumes; the real pasteboard, its
  half-second timer and whether macOS shows a privacy notice for it; the
  application open panel and `NSWorkspace` lookups behind the two new settings
  controls; the settings window's confirmation sheet; the critical style of
  the launcher's alert.
- That key presses interleave with the file index's 0.5 ms slices in a live
  run loop, and what a keystroke costs on the real home folder.
- How the settle delay (0.35 s) and the learning weights feel in use.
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
- Command-comma in the panel, and the status menu's About Monocle item. Wave 3
  catches Command chords in `LauncherPanel.sendEvent` before the window
  dispatches them, which is the likely fix for Command-comma doing nothing,
  but neither it nor Option-Command-I has been pressed in a live panel, and
  nothing shows yet that `sendEvent` receives Command key-downs while another
  app is active (if it does not, neither path is reached): check
  both with another app active, and that Command-V, Command-Z and
  Command-digit still work there. The log says when Settings or Index &
  Keywords was asked for from the panel.
- The search scope on screen: the token beside the field editor's text (the
  pictures draw the cell), the caret in the engine's colour, Backspace in the
  empty field (it is the field editor's `deleteBackward:` with no text), and
  the accent on a glass panel's edge.
- Real latency: no real key press has been timed in this build. The recorder
  and report exist to answer that the first time the app is used.
- Materials: the System themes' blur, and Liquid Glass (`"material": "glass"`),
  have not been seen. Snapshots replace the blur with a nominal grey.
- Icon rendering through NSWorkspace, FSEvents on the real application folders,
  behaviour on a second display with another scale, the window shadow.
- Signing: `scripts/make_app.sh --no-sign` was run; the signing branch was not.
  Its identity choice is tested through `--print-identity` with a fake `security`,
  its build counter through `--next-build-number` in a temp file;
  `make_signing_identity.sh` only through `--dry-run` (wave 6, SPEC 24). The
  staging folder and the final rename (`build/.staging/Monocle.app` → `build/`)
  have not run. Copy a build into dist/ whole, so a running Monocle never offers a
  half-copied bundle: `ditto build/Monocle.app dist/.Monocle.app.new && rm -rf
  dist/Monocle.app && mv dist/.Monocle.app.new dist/Monocle.app`.
- Wave 6 infrastructure (SPEC 24, E): the rewritten ⌥-key reaching the field
  editor as a plain letter, a type-ahead replay on a real panel, and the
  relaunch helper (`DetachedRelauncher`: wait for the pid, `open -n`) have not
  run. Tests cover the decisions (`FirstKeyNormalizer`, `TypeAheadBuffer`), the
  panel's filter on synthetic events, the helper's arguments and environment,
  the update monitor over temp bundles (signature, executable, settle time), the
  idle header's update line, the menu item and the What's New line. Dead keys
  (⌥e) typed in the window go through the input manager and are untested.

## 12. Decisions on what v1 leaves out

Recorded so nobody designs around a gap that is deliberate:

- **Matching folds accents for the Latin, Greek and Cyrillic scripts only**
  (section 3). Letters that expand to two ("ß", "æ") are not expanded, and the
  providers that match without the engine (system commands, settings panes,
  emoji, the clipboard filter) compare as they did before.
- **No streamed cold tier.** The file index answers synchronously (section 2).
- **Clipboard history holds text and file entries only**, and gives a copied
  set of files back as their paths. `ActionHost` can put a string or one file
  on the clipboard and nothing else, so formatted text is kept as plain text
  and images are not kept. What is needed in Core: a call that writes a list
  of (type, data) representations, with a matching `RecordingActionHost`
  effect. Reported, not patched around.
- **The launcher's key set is closed.** Wave 3 added one key,
  `.deleteBackwardInEmptyField` (Backspace with nothing to delete, which takes
  a search scope's token away). Command-Return as the way into an ask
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
- **Module settings have no read-only list.** The Learning page lists each
  learned pick as a row with a Forget button (at most 20, then a count); a list
  kind with a per-row action would fit better. A table's rows have no identity
  either: the web-search table is matched to the store by position, with a
  draft per row inside the module.
- **The first launch is two steps, not a tour.** With no settings file yet the
  Settings window shows the shortcut and the theme, with one line saying which
  shortcut opens the launcher, then offers file search with the standard
  folders to tick. File search is off until Done is clicked there, so nothing
  of the user's is read and macOS asks for nothing before that; closing the
  window instead leaves it off (Settings > File Search turns it on later).
- **File search and the clipboard history are off until switched on.** Both
  read the user's own things, so a fresh installation has neither: the file
  index is made when the switch goes on (the first-run step, or the Index
  tab), the clipboard watcher when its switch does (its page, or the status
  menu). While off, neither module creates the object that could read.
- **Files are shown by file name**, extension included, not by Finder's display
  name (that needs the disk on the keystroke path or a second column in the
  index). The folder rules the File Search tab shows are Core's nine names; the file
  index also skips its kit's further defaults (`dist`, `venv`, `Carthage`, …),
  which the tab does not list.
- **Nothing learned is pruned when an item disappears.** A provider answering
  nil may only mean its index is still loading; a vanished item costs nothing
  and ages out by the kit's 365-day rule.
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
SettingsPanes, Actions, AI, Learning, SettingsUI. All fourteen are implemented.
Learning registers no provider: it is the ranker, the Forget action and a
settings page.

| Provider id | Rows (kind) | Keywords | Without a keyword |
|---|---|---|---|
| `apps` | applications (`app`) | none | matches names |
| `runningApps` | running apps (`runningApp`), Quit All Other Apps and Hide Others (`runningAppsCommand`) | `running `, `quit `, `switch ` (none exclusive: their rows are pinned above what the others answer, so "quit smoking" and a file called "Running Log" are still found) | only the two commands, and only to the start of their names, from two letters on ("hi", "quit a"); never scattered letters or a later word |
| `files` | files and folders (`file`, `folder`; packages are files), only while file search is switched on | `~/` and `/` (exclusive; Browse Into), declared only while it is on | matches names; the newest of equally good matches first |
| `calc` | one answer (`calculation`, pinned above matches) | `=` (exclusive) | only for text that is maths and computes something (a number with its exponent still to come, "1e", and a percentage of nothing yet, "50% off", have no answer) |
| `websearch` | web searches, typed addresses and the engines themselves (`webSearch`) | one word per search engine, as SearchKit ships them (`g `, `w `, `ebay `, `yt `, `maps `, `a `, `r `, … 19 in all; none exclusive; each opens the engine's scope, section 15.1; the table is the user's to edit, engines can be switched off) | the engine itself for the start of its name or keyword ("eba" offers eBay, Tab ⇥ enters its scope; one letter offers at most one, in the fallback tier); "Open example.com" for a typed address; in the fallback tier, under everything: "Search Google for …" (Tab enters Google's scope with the text) for any text that is neither a short number or sum nor what the calculator reads as maths (`MathsDetecting`); a number of four digits or more ("90210", "2026") is searched; none for a launcher word alone ("quit "), the question after `ask`/`claude`/`gemini`. With the keyword, or inside the scope: the submit row, then that engine's recent searches (kept on this Mac, `Modules/WebSearch/search-history.json`) and nothing else |
| `clipboard` | what was copied (`clipboard`, pinned above matches), Show and Clear Clipboard History (`clipboardCommand`), only while the history is switched on | `clip `, `clipboard ` (not exclusive) | only the two commands, to the start of their names or of a word in them, from two letters on, and only while there is a history |
| `emoji` | emoji and symbol characters (`emoji`) | `:` (exclusive), `emoji ` (not exclusive: at most 40 emoji, pinned above what the others answer) | nothing |
| `system` | system commands (`systemCommand`), under the app's names (`SystemCommandCatalogue.monocle`) | none | whole phrase, prefix or word prefix of a title or another name |
| `settingsPanes` | System Settings panes and sections (`settingsPane`) | none | titles and keywords, at most 8 rows; a row found through a keyword names it in its subtitle, scattered letters of a keyword find nothing |
| `ai` | Ask Claude / Ask Gemini (`ai.prompt`, pinned below matches), new-chat commands (`ai.command`) | `ask `, `claude `, `gemini ` (not exclusive) | ask rows for three or more words or a question mark, never for what the calculator reads as maths ("100 usd in eur"); commands by name |

**Kind ranks** (who is first among equal scores; lower is earlier): `app` 0,
`runningApp` 0, `calculation` 1, `text` 2, `action` 3, `runningAppsCommand` 3,
`clipboardCommand` 3, `systemCommand` 4, `ai.command` 4, `settingsPane` 5,
`clipboard` 5, `webSearch` 6, `ai.prompt` 7, `emoji` 10 (the default),
`folder` 20, `file` 21.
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
- A file scores with the `files` config, whose bonuses are at or below the
  `apps` ones: on an equally good match a file ties an application at best, and
  the application wins the tie. Fifty applications fill a one-letter list
  before any file.
- A web search asked for by keyword ("yt cats") scores as a prefix match of the
  whole text, so it sits among the real results; an application whose name
  starts with the same text ties and comes first. A one-letter keyword ("g",
  "a", "w", "r") scores 16 under that (`WebSearchProvider.oneLetterKeywordDeficit`):
  an application that matches the letter at its name start and the rest at a
  later word ("g chrome" for Google Chrome, "a photo" for Affinity Photo) is
  above the search; one that only contains the letters stays under it.
- The tiers: a learned pick (`PinLevel.learned`) above everything; the answers
  (`PinLevel.answer`: a calculation, the clipboard under its keyword, running
  apps under `switch`); ordinary matches; and the fallbacks
  (`PinLevel.fallback`), in which a question's web search (rank 6) comes before
  the assistants' ask rows (rank 7), and an `ask` keyword puts those first.

**What learning does.** Every pick is remembered under the typed text, except
rows of kind calculation, text, action and clipboard, and except the rows that
stand for whatever was typed (the fallback web searches, the assistants' Ask
rows) and picks made under a keyword with nothing after it ("quit ", "w "):
of those only the use is counted. One pick adds 12 to the row's score for that
text, two 18, tending to 24; half of that per character for the neighbouring
texts ("c" and "chr" for "ch"), nothing three characters away, and that
neighbour boost goes into the score of applications, files and folders only
(`LearnedRanker.neighbourBoostedKinds`): on a one-letter text every name-start
match ties, so a command learned under "sl" would otherwise take row 0 of "s"
and Return would sleep the Mac. The same pick twice running is pinned to row 0
for exactly that text. Usage over time (30-day half-life) goes into `tieBreak`
only. So after picking a file twice for "bud" it is first for "bud", ranks
higher for "bu" and a little higher for "b", where it can pass the
applications that start with B; "bl" and everything else are untouched. With
an exclusive keyword and two or fewer characters after it, only what was
learned for exactly that text applies. Forget Learned Pick is offered only on a
row the memory lifts.

**No row is shadowed by an exclusive keyword.** There is no exclusive word
keyword any more: `switch ` stopped being one because of "Switch Control", and
`running `, `quit ` and `emoji ` in round 3, because a file ("Running Log.xlsx")
or a phrase ("quit smoking") may start with them and found nothing at all, not
even a web search. Each pins the rows it asks for (`PinLevel.answer`) above what
the others answer for the text as typed. The sweep stays for any word keyword
made exclusive later. The exclusive keywords left are signs: `=`, `:`, `~/`, `/`.

**Wording.** One name for one thing, in every module: Rescan Now (on the File
Search tab; Rescan Apps and Files in the status menu, which reloads every provider); Shortcut;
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
`folder`: MonocleActions (Open the default; Show in Finder, Open With…, Quick
Look, Copy Path, Copy, Copy Name, Get Info, Move to Trash; for a folder also
Browse Into and Open in Terminal) and MonocleAI (Send to Claude, Open in Claude
Code). `webSearch`: MonocleWebSearch (Open in Browser the default, Copy Link,
Search With…, and Remove from Recent Searches on a recent search; on an
engine row Return types the keyword and a space). `clipboard`: MonocleClipboard (Copy Text, Copy File or Copy
Paths the default; Copy Path, Pin or Unpin, Delete from Clipboard History);
`clipboardCommand`: Show, and Clear, which asks. For every kind, last of the
harmless ones: Forget Learned Pick (MonocleLearning), only on a row the ranker
ranks higher for the typed text. Each provider module owns the default of the
kinds it issues. No action id is offered twice for one item, and the
destructive ones are last.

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

**The second round: additions to the interfaces** (all additive; a `switch`
over `SettingsField.Kind` must handle the two new cases):

| Addition | Why |
|---|---|
| `IndexStatusSource.isEnabled`, `setEnabled(_:)` (defaults: true, nothing); `IndexFolderStatus.problem` | MonocleFiles kept its master switch in its own settings and the settings window could not reach it: the first-run step wrote the folders and file search stayed off. One switch now, on the File Search tab and in the first-run step; MonocleFiles has no page of its own. A missing or duplicate folder can be said in its row |
| `Action.losesData`; `PanelController.alertStyle(losesData:)`; `confirmationText` returns it in place of `isDestructive` | the critical alert for exactly the actions that destroy something for good (section 5) |
| `SettingsField.confirmation` (`SettingsConfirmation`) | three modules had a button that deletes or resets and no way to ask first: Learning asked on the page itself, Web Searches did not ask, Clipboard left the button out |
| `SettingsField.Kind.application(placeholder:)`, `.applicationList` | "Keep running", "Never record from" and "Terminal app" were bundle identifiers and a path typed by hand (section 12 of the first round) |
| `MatchEngine.searchKey(_:)`, `ScoringConfig.foldsAccents`, `ReferenceScorer.matchBytes(_:config:)` | accents, case and normal form no longer matter when matching (section 3) |
| `MathsDetecting` (`readsAsMaths(_:)`), provided by MonocleCalc | MonocleWebSearch could only ask the provider called "calc" whether it shows an answer, so a sum that has none yet ("1e3", "5 km", "50% off", and "1e" once CalcKit stopped answering it) got "Search Google for …" under it for a keystroke |
| `QueryPipeline.pendingStreams`, `isAwaitingStreams`, `onStreamsFinished` | the launcher has to know that a query's answer is still coming to hold the previous rows for it |
| `LauncherController.settleDelay`, `scheduleSettle`, `standardSettleDelay`, `isNoResultsLineShown`, `isHoldingPreviousRows` | "No Results" as the settled state; rows held for a stream (section 9) |
| `RecordingProviderHost.onKeywordsChange` (MonocleTestSupport) | a test that owns a pipeline reloads its keywords as the app does (file search declares `~/` and `/` only once it is on) |
| In MonocleSettingsUI: `ApplicationCatalog`, `SettingsConfirmer`, `ModuleFieldServices`; `Form.wideRow`; content-sized table columns; a page is read again after a table edit | the machine-facing halves of the two new field kinds and of the confirming button, injectable so no test looks up an application or shows an alert; a three-column table gets the whole width of the page |
| In CalcKit (`../kits/CalcKit`): a number followed by a bare "e" at the end of the input is incomplete and left out; a percentage followed by "of" or "off" and nothing has no answer | "1e" and "2e" flashed 2.718… and 5.436… on the way to "1e3"; "50% off" answered 0.5 |

**What the pictures showed this time, and what was changed because of them.**
The web-search table had three equal columns in the narrow control column: a
URL showed ten characters and "Google Maps" was cut (the table now has the
page's whole width, its label above it, and columns as wide as their content).
An application that is not installed was listed with its identifier cut in the
middle to make room for "Not installed" (the identifier is shown whole, with an
outlined icon and a tooltip). The label of the Terminal chooser sat above the
line of the application's name (it is set against the picker's top edge now).
With the test's home folder spelled differently from the index's, Browse Into
and Show in Finder showed a long absolute path instead of "~/Projects" (the
harness now gives MonocleActions the same home folder as the file index; in the
app both are the user's home folder). The lists that mix files, applications,
web searches and the clipboard, the folder's action list, the learned pick on
row 0 and its Forget action, the Index tab switched off and with a folder that
is missing, and the first-run step draw without clipping.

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
the owner at the time, and closed since: "1e" and "2e" read as a number times e,
and "50% off" answered 0.5 (CalcKit now has no answer for either). Still as
they were: the kits hold the old strings (`StandardCommands`,
`StandardActions`, HandoffKit's `Actions`), which the adapters replace; SPEC 4
still says "Show Info" for applications.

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

From the second round: numbers and signs on their own ("42", "2+", "1,234.5"),
and any text the calculator reads as maths ("1e3", "5 km", "100 usd in",
"50% off"), get no web search, so a sum being typed does not flash one on the
keys before its answer; "g 42" still searches. Round 3: a bare number of four
digits or more ("90210", "2026", "#10442") is searched (a sum typed from it
shows the search for those keystrokes). (The detector knows whole
words only: "100 u" and "100 usd i", one letter into a unit, are not maths to
it and do show the search for that keystroke.) Text like "5 km" on its own
therefore ends in "No Results", not in a search (so do dates and numbers with
a hyphen, which the calculator reads as sums). A web keyword typed alone ("w")
adds its engine as one row in the fallback tier, above "Search Google for “w”".
"w cats" no longer lists "Search Google for “w cats”" under the Wikipedia row;
"switch s", "clip art" and "quit smoking" are searched as typed (a phrase that
starts with a launcher word). Copying from the plain clipboard list is not a pick, so learned
usage never lifts an old copy above newer ones; deleting one clipboard item
does not ask, clearing all of them does. The status menu's Clipboard History
switch can turn recording on without the settings page having been seen.
Restore Defaults… (web searches) and Forget Everything… (learning) ask first; turning
file search off deletes the index's snapshot and keeps the folder list. One
learned pick already lifts Google Chrome over Chess for "ch" (72 against 64)
before the second pick pins it. "No Results" waits 0.35 s.

**The third review** (correctness and polish, against the app with files, web
searches, clipboard history and learning in) changed: the word keywords are
not exclusive (above); learning (above); Browse Into ignores the case a folder
is typed in (`FileCatalog.entry(forPath:ignoringCase:)`, for typed paths only);
the fallback searches (the `websearch` row of the table); no Ask rows under
maths; a one-letter keyword search under an application that spells it; the
ellipsis rule (section 9); Quick Look through the system's panel (section 11);
the log holds an error's domain and code, never its description (which names
the file); file actions say what they do ("Opens in Preview", "Choose an app",
"Shows a preview") instead of repeating the name; Quick Look closes the
launcher. Settings: the Features sidebar is in an order of use (Calculator,
Currency, Web Searches, Clipboard History, Emoji, Assistants, Running Apps,
System Commands, System Settings, Open in Terminal, Learning;
`CommandsModel.order`), the Menu Bar page that repeated the Clipboard History
switch is gone, the Settings Panes page is called System Settings and the
Terminal page Open in Terminal ("Open folders in", showing the default app as
itself), the Index tab is File Search (status menu: File Search Settings…), the
privacy pane is "Files & Folders" as macOS spells it, the Clipboard History page
is the switch, a status line, the limits, the apps and Clear… last, apps that
are not installed are listed by name ("Bitwarden", "Not installed"), a folder's
problem is a badge in a word or two ("Not Found", "Incomplete"), the exclusion
field is "Names matching", Restore Defaults… and Forget Everything… end in an
ellipsis, the web-search page shows a status line only for a problem, the
currency row is "Status", the theme preview's rows say what real rows say, and
the commands' captions no longer end in "(asks first)". The bundle has an
application icon and a copyright line, and says why it asks for removable and
network volumes; the menu bar shows a drawn monocle, not the system's
magnifying glass.

Left as they were, for the owner: Command-Q in the panel closes it (section
12); (the default theme is now System, wave 3); "quit " and Return quits the
app in front without asking (the row says so), and deleting one clipboard item
does not ask; Turn Dark Mode On or Off and Show or Hide Hidden Files keep their
two-state titles (a title by state needs a state query the module does not
have); "3 m", "2 weeks" and dates still end in No Results; "switch s" and
"clip art" still offer a Google search of the whole phrase; "Never record from"
attributes a copy to the app in front when the poller sees it, up to about a
second later (its help says "while one of these apps is in front"); the
web-search table keeps its own add and remove buttons; SettingsPanesKit titles
the privacy pane "Files and Folders" (its owner's to change).

**Wave 3: additions to the interfaces** (input and search; all additive except
that a `switch` over `ItemIcon` must handle `.tile`, and one over `LauncherKey`
or `LauncherEffect` the new cases):

| Addition | Why |
|---|---|
| `ProviderKeyword.scope` (`ScopeToken`: title, `MonogramTile`, placeholder, `entersWhenTyped`), `SearchScope` | SPEC 16: a keyword that turns the field into a search of one engine |
| `Item.scopeEntry` (`ScopeEntry`: provider, declared keyword, text) | Tab on an engine row or a fallback row enters the scope |
| `ItemIcon.tile(MonogramTile)` (indirect); `TileDrawing` in MonocleUI | engine tiles drawn locally, in rows and in the token |
| `QueryRouter.register(provider:keywords:overrides:)`, `resolve(_:in:)`, `scope(provider:keyword:)`, `scope(for:)`, `scopeEntered(byTyping:)` | routing by the user's prefixes; routing inside a scope |
| `QueryPipeline.setQuery(_:scope:)`, `scope`, `typedText`, `keywordOverrides`, `followKeywordOverrides(of:)`, `scope(for:)`, `scope(provider:keyword:)`, `scopeEntered(byTyping:)` | the same, for the launcher |
| `Settings.keywordOverrides` (`KeywordOverride`); `Settings.themeName` default "System" | editable keywords (SPEC 16); SPEC 18 |
| `KeywordCatalog`, `KeywordEntry`, `KeywordProblem`, `KeywordEditingProvider`, `ModuleRegistrar.keywordCatalog`; `Theme.resolvedSearchBackground` | the Keywords table of the Index & Keywords window |
| `SettingsPresenter.showIndexAndKeywords(page:)`, `IndexKeywordsPage` | the Index & Keywords window (SPEC 18), Option-Command-I |
| `LauncherState.scope`, `enterScope`, `leaveScope`; `LauncherKey.deleteBackwardInEmptyField`; `LauncherEffect.leaveScope(byBackspace:)` | the scope as a state of the results |
| `LauncherController.scope`, `effectiveQuery`; `LauncherContentView.setScope(_:)`, `scopeToken`, `scopeTokenFrame`, `scopeCaret`; `ScopeTokenLayout`; `RowLayout.scopeHintText`, `scopeHint`, `scopeTextWidth` | the token, its accent, and the "Tab ⇥" hint |
| `PanelChord`, `PanelController.onShowIndexAndKeywords`; `StatusMenuController.indexAndKeywordsTitle`, `indexAndKeywordsKey` (replacing `fileSearchTitle`) | chords caught as keys arrive; Index & Keywords… in the menu |
| `SearchEngineSettingsSource` (`SearchEngineRow`, `SearchEngineDraft`, `SearchEngineProblem`, `SearchEngineTiles`), in MonocleCore; MonocleWebSearch provides it | the Search Engines page edits the web-search module's table without either module seeing the other (section 15.3) |
| `StatusMenuController.glyph(in:)`, `glyph(contentsOf:)`, `drawnGlyph()`, `glyphResource` | the menu-bar glyph is the design's file (`Resources/MonocleTemplate.pdf`, SPEC 18) when the bundle has it |

## 15. Search scopes, keyword overrides and the Index & Keywords hooks (wave 3)

This is what the web-search module and the Index & Keywords window build on.
Nothing here needs a change in MonocleCore or MonocleUI to be used.

### 15.1 Declaring a scope

A provider opens a scope by putting a `ScopeToken` on a keyword that requires a
space. Rows that Tab should take into the scope carry an `Item.scopeEntry`
naming the provider and the keyword **as declared**:

```swift
@MainActor
final class EnginesProvider: Provider {
    let id: ProviderID = "engines"
    let ebay = MonogramTile(colorHex: "#0064D2", monogram: "eB")

    var keywords: [ProviderKeyword] {
        [ProviderKeyword(prefix: "ebay", requiresSpace: true, exclusive: false, title: "Search eBay",
                         scope: ScopeToken(title: "eBay", tile: ebay))]          // placeholder "Search eBay"
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        if query.keyword?.prefix == "ebay" {
            // Typed "ebay lego", or "lego" inside the eBay scope: the same Query either way.
            guard !query.text.isEmpty else { return }
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "ebay:" + query.text), kind: .webSearch,
                                                title: "Search eBay for “\(query.text)”", icon: .tile(ebay)),
                                     score: ScoreScale.prefixMatch(queryLength: query.raw.count)))
            return
        }
        guard !query.text.isEmpty else { return }
        if "ebay".hasPrefix(query.text.lowercased()) {
            // The engine itself: Tab enters its scope, and the row shows "Tab ⇥".
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "engine:ebay"), kind: "engine", title: "eBay",
                                                subtitle: "Search eBay", icon: .tile(ebay),
                                                scopeEntry: ScopeEntry(provider: id, keyword: "ebay")),
                                     score: ScoreScale.prefixMatch(queryLength: query.text.count)))
        }
        // A fallback row: Tab enters the scope carrying the typed text.
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "fallback"), kind: .webSearch,
                                            title: "Search eBay for “\(query.text)”", icon: .tile(ebay),
                                            scopeEntry: ScopeEntry(provider: id, keyword: "ebay", text: query.text)),
                                 score: 0, pin: PinLevel.fallback))
    }
}
```

- **`ScopeToken`**: `title` (the name on the token), `tile` (`MonogramTile`:
  `colorHex` "#RRGGBB" or "#RGB", `monogram` of one to three characters,
  `darkText` for a light colour; pass SearchKit's `presentation` and its text
  style), `placeholder` (default "Search <title>"), `entersWhenTyped`
  (default true; false makes a scope only Tab enters).
- **Typing enters a scope** when the field starts with a scope keyword as the
  user spells it (renamed or not) and a space; for a **one-letter keyword**
  only once one more character that is not a space follows ("w c" enters, "w "
  does not). The keyword and its space become the token and the field keeps
  the rest (leading spaces dropped). Entering is only from ordinary text in
  the results, never from inside an action list or another scope. Note that
  inside a scope only its provider answers, so "g chrome" would no longer find
  Google Chrome if Google's one-letter keyword entered when typed: declare
  `entersWhenTyped: false` on keywords that application names or common words
  start with if that matters more (decision for the web-search module and the
  owner; SPEC 16 says both "`w cats` enters" and "an app whose name starts
  with the typed text still ranks first"). MonocleWebSearch enters on typing
  for every engine today, behind one switch
  (`WebSearchModel.scopesEnterWhenTyped`), so "g chrome" is a Google search
  in the live launcher: an open question for the owner.
- **Inside a scope** the pipeline asks the scope's provider alone
  (`setQuery(text, scope:)`), with exactly the `Query` that typing the
  keyword, a space and the text would give it: `keyword` is the declared
  `ProviderKeyword`, `raw` is "<prefix> <text>" (declared prefix), `text` the
  query trimmed. The ranker sees that query too (`pipeline.query.keyword` is
  set, as for an exclusive keyword), and picks and `ActionContext.query` carry
  "ebay lego" (`LauncherController.effectiveQuery`), so learning is the same
  with or without a token. An empty scoped field is a query with empty text
  (show recent searches there); "No Results" is never drawn for it.
- **Tab** on a row whose `scopeEntry` names a declared scope other than the
  active one enters it with `scopeEntry.text` in the field; such a row shows
  "Tab ⇥" (`RowLayout.scopeHintText`) in place of its Command-digit (which
  still works). A `scopeEntry` naming nothing declared (a switched-off
  keyword) is ignored: Tab opens the actions. Inside its own scope a row's Tab
  opens its actions (Search With…, Copy Link).
- **Leaving**: Escape closes an action list first, then leaves the scope
  keeping the query as plain text, then hides. Backspace in the empty field
  removes the token; if the scope was entered by typing, the keyword comes
  back as typed without its space ("ebay"), and while the field still starts
  with it the keyword does not enter again (so "so long" can be typed after
  "so" ⌫). Leaving never enters another scope: "yt cats" typed inside eBay
  stays text after Escape (the next keystroke may enter). An action's
  `.setQuery` leaves the scope (the new text may enter one). Hiding the panel
  leaves it.
- **Drawing** (DESIGN 4): the token is 28 pt tall, 8 pt inside the field
  box's leading edge and centred in its height: 4 pt, the 20 pt tile (radius
  5), 6 pt, the name in 13 pt Medium in the theme's primary text colour, 4
  pt, "›" in its secondary colour, 10 pt; filled with the engine colour at
  16 % (light theme) or 28 % (dark). The query text starts 8 pt after it and
  the placeholder reads `ScopeToken.placeholder`. The field box gets a 1.5 pt
  inside border in the accent at 60 % (a glass theme, which has no box, gets
  it on the panel's edge) and the caret takes the accent. **The accent** is the
  engine's colour where it stands 3:1 against the search box, as the caret
  must; otherwise the same colour taken toward black (light theme) or white
  (dark) in tenths until it does (`ScopeTokenLayout.accent`): IMDb's yellow
  on a light field, MDN's near-black and eBay's blue on a dark one. The
  accent also tints the token; the tile keeps the engine's own colour. The
  token's radius is concentric with the field box where the geometry allows
  (box radius less the 8 pt gap), never squarer than the tile inside it (5 +
  4 = 9) and never more than a capsule (`ScopeTokenLayout.radius`): 9 for
  every shipped theme. DESIGN 2.5 says capsule; a capsule round a square tile
  and inside a 4 to 8 pt field box looked like a pill dropped in, so 9 was
  chosen by eye from rendered comparisons. In a row a tile fills the app-icon
  body (824/1024 of the icon box) with the app-icon corner ratio, so it sits
  level with application icons. The token and the border appear and go
  without animation (the keystroke path never animates; DESIGN 7's 180 ms is
  for the motion pass).
- **Cost**: typing checks for a scope only in text with a space, by one
  dictionary lookup of the first word. Measured with
  `KeystrokeBenchmarkTests` (release build with testing, three runs each,
  before and after, on a machine running the owner's Monocle): median key
  with every provider 33.7 to 35.3 µs before, 34.7 to 35.4 after; applications
  alone 2.1 to 2.2 µs before, 2.3 to 2.4 after; the 61,542-entry file index
  0.429 to 0.444 ms median before, 0.436 to 0.443 after. `Item` is 136 bytes
  (one reference more): `ScopeEntry` is a small immutable class and the tile
  case is indirect. With the web-search module's scopes, discovery rows and
  recent searches integrated (three runs, same machine, the owner's Monocle
  running): median key with every provider 35.5 to 35.8 µs, applications
  alone 2.3; the slowest key with every provider 71.1 to 72.2 µs ("s"); the
  file index 0.430 to 0.436 ms median, p99 1.66 to 1.67 ms, worst 2.2 to 4.6
  ms (one outlier). The web-search provider alone costs 1.8 to 2.5 µs per
  query.

### 15.2 Keyword overrides and the catalog

- `registrar.keywordCatalog.entries` lists every keyword every provider
  declares now, by provider in registration order: `provider`, `title` (the
  keyword's), `defaultPrefix`, `currentPrefix` (nil while switched off),
  `exclusive`, `requiresSpace`, `opensScope`, `isManagedByProvider`,
  `declared`, `isChanged`. Keywords declared only in some states (file
  search's `~/` and `/` while it is on) are listed only then; they are
  reserved all the time (`KeywordCatalog.standardReserved`), and as entries
  they are `isEditable == false`: renaming or switching them off is refused
  ("“~/” is used for browsing folders and can’t be changed."), because Browse
  Into writes "~/…" into the field itself.
- `validate(_:for:)` returns a `KeywordProblem` whose `message` is the
  sentence to show inline: "Type a keyword.", "A keyword can’t contain
  spaces.", "A keyword can be at most 24 characters long.", "“~/” is reserved
  for browsing folders.", "“clip” is already used by Clipboard History.",
  "“c” would hide “clip”, used by Clipboard History.", "“:x” starts with “:”,
  used by Emoji and symbols." Spaces around a prefix are dropped first. Two
  keywords clash when some text would start with both: equal prefixes (case
  ignored), or one that needs no space starting the other. Only keywords that
  are on count.
- `setPrefix(_:for:)`, `setEnabled(_:for:)`, `restoreDefault(for:)` and
  `restoreAllDefaults()` validate and then write `Settings.keywordOverrides`
  (the default prefix, in any case, removes the override). `restoreAllDefaults()`
  leaves a keyword on its change when something that stays as it is holds its
  default now, and returns those with the clash, for the row to say. The pipeline from
  `makePipeline` follows the settings, so the next keystroke routes by the new
  keyword and no relaunch or `keywordsDidChange` is needed.
- A keyword its provider stores itself (an engine's, in SearchKit's table)
  goes through `KeywordEditingProvider`: the provider says which keywords it
  `managesKeyword`, their `defaultPrefix(of:)`, and stores a change in
  `setKeyword(_:to:)` (nil switches it off; return a sentence to refuse),
  then declares the new prefix and calls `host.keywordsDidChange`. The catalog
  validates first and writes nothing to settings for such a keyword.
  MonocleWebSearch adopts it: an engine keyword renamed on the Keywords page
  is written into SearchKit's table, so the Search Engines page shows the same
  keyword. Engines are checked against the features' keywords as they are
  now: a feature word the user renamed or switched off is free for an engine
  (`WebSearchModel.reserved`), and Restore Defaults on the Search Engines page
  gives a shipped engine whose keyword is taken another (`RestoredKeyword`). Its on/off box on the Keywords page is dimmed (an engine is
  switched on and off with the engine, on the Search Engines page), and
  `setEnabled` through the catalog is refused with a sentence that says so. An override of an
  engine keyword left in settings by an earlier build is still honoured by the
  router; a switched-off keyword reaches the provider as plain text, which it
  never parses as a search (it checks `query.keyword`).

### 15.3 The Index & Keywords window

Status menu > Index & Keywords… (Option-Command-I) and Option-Command-I in the
panel call `SettingsPresenter.showIndexAndKeywords(page: nil)`; the panel hides
first. The window (MonocleSettingsUI, `IndexKeywordsWindow.swift`) is a
standard resizable window with three toolbar tabs, `IndexKeywordsPage`; each
page is a grouped SwiftUI `Form` hosted in AppKit, and every change applies at
once. It remembers its frame and last page in
`Modules/SettingsUI/index-keywords-window.json`; `page: nil` opens the page
shown last, and `showIndexManagement()` opens Folders.

- **Folders** (`FoldersPage.swift`, over `IndexStatusSource`): the file-search
  switch, the folder list with counts, last scan and badges, +/−, Rescan Now,
  suggestions, the Files & Folders explanation, the exclusions and rules. The
  File Search tab of Settings is now the switch, a summary and "Manage
  Folders…"; both follow the index through one `IndexChangeRelay`.
  An **Excluded Folders** section (SPEC 22) lists `Settings.exclusions.excludedFolders`
  with what each hides, read from `ExcludedFolderSource` (MonocleCore,
  `ExcludedFolders.swift`), which MonocleFiles' provider also conforms to; the page
  finds it by casting the `IndexStatusSource`. + opens
  `FolderChooser.chooseFoldersToExclude(startingIn:)` in the first indexed folder.
  What a folder hides is counted in the provider's catalogue at the moment the
  exclusion takes effect (just before the reconciling rescan removes it) and kept
  next to the snapshot (`Modules/Files/excluded-folder-counts.json`); nothing
  inside an excluded folder is read, not at launch and not on Rescan Now. Only the
  top entries are found on the main thread; the folder links are frozen there
  (`FileCatalog.Tree`, copy-on-write) and walked on a utility queue once changes
  pause for `FilesEnvironment.exclusionCountDelay` (250 ms). Meanwhile the status
  says `isCounting` and the page shows "Counting…"; the result comes through
  `onChange`. A count still waiting at quit is finished in `stop()`. The plan
  (`FolderExclusions.swift`) resolves each folder once per settings change
  (canonical spelling first, so case and Unicode form match the disk's bytes;
  paths under /Volumes are left as written) and the Tab action reuses it. Code
  branches on `IndexFolderStatus.isExcluded` and
  `ExcludedFolderStatus.isInsideExcludedFolder`, never on their wording.
- **Search Engines** (`SearchEnginesPage.swift`) reads a
  `SearchEngineSettingsSource` (MonocleCore) that MonocleWebSearch publishes in
  `register` (`WebSearchEngineSource`, over SearchKit's store and history;
  nothing is read until the page asks). The table of tile, name, keyword and
  on/off; the Add/Edit sheet with live problems in SearchKit's and the
  keyword catalog's words, the preview URL for "lego bricks" and the tile;
  Remember searches per engine; the fallback search (one engine, or none);
  Clear Search History… and Restore Defaults…, which ask. Once the source is
  published, Settings > Features no longer shows the old Web Searches pane.
  - **On/off** is the module's own state (SearchKit's table has none), kept
    in settings as `modules.WebSearch.disabledEngines`: an engine that is off
    stays in the table with its edits but has no keyword (and no entry on the
    Keywords page), no discovery row, no fallback row and is not offered by
    Search With… (`WebSearchModel.active` is the table without it). The
    fallback engine cannot be switched off; choose another fallback first.
  - **Suggestions** stay off: Monocle fetches none yet, so the switch is
    dimmed and refuses with a sentence (SPEC 16: off by default, per engine).
- **Keywords** (`KeywordsPage.swift`, over `registrar.keywordCatalog`):
  Features and Search engines sections, edited in place with the catalog's
  sentences as you type; on/off, Restore Default per row, Restore All
  Defaults…; `~/` and `/` read-only. Engine keywords are written into the
  engine table (15.2), so both pages always agree.

## 16. Ask mode (wave 5, SPEC 15 and 21)

The approved look is `design/ask-mockups/out` (owner's change, SPEC 21: the installed apps' real
icons, not the C/G tiles). Everything is in new files; the launcher reaches it through lines
marked `ASK HOOK`.

- **State** (`MonocleCore/AskSession.swift`, pure): `AskAssistant` (Claude, Gemini: bundle ids,
  accents #D97757 / #6F6AF8), `AskAttachment` (a file or folder row; the kind says folder, nothing
  is read), `AskSession` (assistant, prompt, chips, the recent rows on show, the hint line, what
  Return hands over as an `AskRequest`, what Escape and Backspace give back), `AskKeywordMatcher`
  (MonocleAI's keywords as the user spells them, through a `QueryRouter` over that provider with the
  settings' overrides), `AskRecentsStore` (`Modules/AI/recent-prompts.json`: 50 at most, newest
  first, de-duplicated, cleared from Settings > Assistants, never logged or sent; the file is
  0600 from the moment it exists: each save writes a new file created 0600 beside it and swaps it
  in, and `Modules/AI` is made 0700 when the store is what creates it (not checked: whether
  the module storage already exists by then, with default permissions); read once, when the hand-off is wired, not on the
  keystroke that enters ask mode). `AskSession.isBlank` is HandoffKit's visibility rule (white
  space, default-ignorable and control scalars are nothing), so a prompt of zero-width spaces is
  empty, not "filled in".
- **Hand-off** (`MonocleAI/AskHandoffService.swift`, published as `AskHandoff`): Claude text is
  `claude://claude.ai/new?q=…`; Claude files go by the Cowork route `claude://cowork/new?file=…`
  with the prompt put on the clipboard first (no route carries both); Gemini text is the kit's
  two-step plan (clipboard, then `googlegemini://newchat`); Gemini files and a missing app are
  refused with a sentence, shown in place of the hint. With Claude, chips and a prompt, the hint
  says so in the owner's words (SPEC 21, correction at merge): "Return opens Claude with the files ·
  your prompt is on the clipboard", never mockup 4's "with this filled in"; with chips and no
  prompt nothing is copied and the line does not mention the clipboard ("Return opens Claude with
  this file attached", "this folder", "these files", "these folders", or "these items" when
  mixed). A Claude prompt longer than the prefill link carries (`AskHandoff.prefillLimit`, the
  kit's 14,000 UTF-16 units, measured trimmed, only without chips) gets "Return opens Claude with
  the first 14,000 characters filled in", MonocleAI's Ask row's own words. Gemini with chips:
  "Gemini can’t take files from Monocle yet · remove them to send the text" (the second clause only
  with a prompt). "Ask Claude about this" on files and folders enters ask mode through
  `AskHandoff.onAskAbout`.
- **Glue** (`MonocleUI/AskMode.swift`, `LauncherController.ask`): entering by Tab on an Ask row,
  ⌘Return (`PanelChord.commandReturn`), a keyword and a space, or the Tab action. With Instant Send
  (wave 5 merge): a subject of files and folders rides along as chips, every one of "3 items"
  (`LauncherSubject.files`, filled by `InstantSendSubjects.make`); with files held, Tab and ⌘Return
  on the row of an assistant that takes files (Claude's app, or a Claude Ask row; `AskAssistant.takesFiles`)
  enter ask mode for it with an empty prompt (an Ask row's question), and those rows carry the
  chevron; Tab on any other row still lists the subject's actions (SPEC 20). Selected text keeps ask
  mode out altogether (keyword, Tab, ⌘Return, the row decorations): section 5's send hook hands
  "claude <question>" over with the selection quoted, and the selection never reaches a prompt or
  the recent prompts. Escape backs out one level at a time: ask mode, then the subject, then the panel. In the field: Return submits, ⇧Return a new line, ⌥Return switches (once per press,
  not on auto-repeat, and only to an installed assistant), Escape
  returns to search with the text (after a typed keyword the keyword comes back and is held back
  while it is the first word, so "claude code" can still be searched; the text goes back as text
  through `LauncherController.restoreText`, so a prompt starting with an engine keyword, "ebay lego
  prices …" or "w cats …", does not enter that engine's scope, and the keyword is held back while
  it stays the first word, as after Backspace out of a scope; a prompt that started empty and is
  still blank gives back the search it was entered from, "claude" after Tab on Claude's row with
  files held), Backspace in the empty field
  removes the last chip and then leaves, ⇧Tab parks the prompt and chips for the next entry and
  puts back the search ask mode was entered from (not after a keyword), so another result can be
  picked; the parked prompt wins over that search text on the next entry. Recent prompts: all of
  them while the field is empty, those containing the typed text (ignoring case and accents)
  otherwise. Return and Tab act on a highlighted row; row 0 is highlighted on its own only while
  the prompt and chips are empty, otherwise ↓ highlights one and ↑ from row 0 goes back to the
  field (in a prompt of several lines the arrows move the caret). ⌘Return, and a keyword's space
  in the search field, wait while an input method is composing. Hiding forgets everything: the
  kept panel is cleared (`AskPanelView.clear`: prompt, session and chips, recent rows, the layers
  that drew their words), and the prompt's undo stack is its own (`AskMode.promptUndo`, through
  `undoManager(for:)`), emptied on entry, when a recent prompt replaces the text, and on hiding,
  so ⌘Z never replays an earlier session's edit.
- **Drawing** (`MonocleUI/AskPanelView.swift`): a view over the launcher's body (the body is
  hidden; the glass or vibrancy stays behind). An `NSTextView` at 17 pt, 22 pt lines, wrapping at
  604, growing the 56 pt field by 22 per line up to four and then scrolling; the accent, the
  approved mockups' own #D97757 / #6F6AF8 in every theme (review: taking it to 3:1 as a scope
  token's text is turned System Light's clay brick-brown; it is taken toward black or white only
  below 2:1, which no shipped theme reaches), on the 2 × 20 caret, the selection, the 1.5 pt border
  and the glow; the mark is the app's own icon from `IconCache` (`.fileIcon` of the bundle Launch
  Services reported at start), drawn so its body is 24 pt, or a neutral tile, its glyph and a
  faint fill in the assistant's accent, when no icon can be read; chips, the hint, then the recent rows in a `ResultListView`. A theme change while
  asking restyles the panel at once (`AskMode.refresh`). Ask rows keep the item header
  (`AskMode.itemHeaderKinds` is taken out of `textModeKinds`; this overrides "an Ask row" in 9.1's
  list of field-header rows), show "Ask Claude" / "Ask Gemini" (`AskMode.shownTitle`; MonocleAI's
  own title stays "Ask Claude: <text>"), carry a chevron, and the default assistant's shows "⌘↩".
- **Wave 5 merge (integrator).** ⌘Return is a case of wave 4's one chord table
  (`PanelChord.commandReturn`; a held key does nothing more, and when ask mode does not take it the
  key goes on to the field as Return). Wave 4's Instant Send integration tests now wire
  `ask.handoff` as `AppDelegate` does, and `AskInstantSendIntegrationTests` checks the interplay
  with subjects made as a hold makes them. With a file held, "claude summarise this" now enters ask
  mode (the question goes on the clipboard, the file to Cowork) where wave 4 showed a notice; Return
  on an unasked "Ask Claude" row with files still shows it, and it now says Tab asks with the files.
- **Cost (wave 5 merge).** Measured against wave 4's tree exported read-only, built the same way
  (release with testing), three alternating runs, off screen, the owner's Monocle running:
  pipeline median key with every provider 37.1 / 38.6 / 37.2 µs (wave 4) and 36.3 / 36.3 / 36.4
  (merged); the 61,542-entry index 0.469 / 0.456 / 0.467 ms and 0.462 / 0.458 / 0.468 ms median.
  `KeystrokeUICostTests`, System Light with vibrancy: key 53.3 / 51.4 / 53.2 µs and 52.0 / 51.0 /
  49.3, arrow 71.7 / 70.0 / 71.3 and 70.6 / 69.9 / 67.8. With ask mode wired as the app has it (a
  new variant: the hand-off set after the icons are warm, MonocleAI's keywords declared), three
  more runs against the same build without it: key 52.0 / 53.9 / 51.3 µs against 50.6 / 51.0 /
  50.6, arrow 69.7 / 71.5 / 69.5 against 69.3 / 69.5 / 69.6. The pipeline is level; the hooks add
  about 1 to 3 µs to the median key, inside the 4 ms budget by three orders.
- **Merge notes.** Hook lines (`ASK HOOK`): `AppDelegate` (wires `launcher.ask.handoff`),
  `AIModule.register` (the Clear Recent Prompts field), `LauncherController` (`ask` property,
  `textChanged`, `rowModels` decorate, `shownTitle`, `textModeKinds`, `pushRows`, `iconsChanged`,
  `handle`, `reset`), `LauncherContentView.renderImage`, `PanelController.handleKeyEquivalent` (the `.commandReturn` case).
  Semantic changes to re-apply by hand if those lines are rewritten: (1) `textModeKinds` no longer
  makes an Ask row show the field header (`LaunchBarBehaviourTests` asserts false for "ai.prompt");
  (2) the launcher shows Ask rows as "Ask Claude" through `shownTitle`; (3) `AIModuleTests`'
  Assistants page has a fourth field, "recentPrompts".
- **Review fixes (wave 5 merge, integrator).** `Wave5ReviewTests` holds the reviewer's tests
  and the integrator's: Escape keeps an engine keyword as text; the 14,000-character hint; the
  kept panel and the undo stack forget the last session; a held ⌥Return switches once. Rejected
  with reasons: dimming the field when the assistant is not installed (ask mode cannot be on an
  assistant that is not installed: entering and ⌥Return both need it). Renders: the assistants'
  fixture bundles now draw stand-in app icons (`askFixtureIcon`: a clay or blue-violet squircle on
  a real icon's 824/1024 canvas), so the merge renders show the real-icon path; `ask-merge-*` adds
  9 (recent prompts under wave 4's rows), 10 (the switch pair) and 11 (the neutral tile).
  New launcher entry point for ask mode: `LauncherController.restoreText` (text put back as text,
  with the scope keyword held back); `AskHandoff` gained `prefillLimit(for:)`. One release run
  after the fixes (with testing, off screen): pipeline median key with every provider 36.0 µs, the
  61,542-entry index 0.447 ms median, `KeystrokeUICostTests` System Light with vibrancy key 55.2 /
  arrow 73.0 µs and with ask wired 52.9 / 71.7 µs. A single run without a same-session baseline:
  the UI key and arrow sit a little above the ranges above; nothing the fixes changed runs on a
  plain keystroke (the composing check sits behind the space test).
- **Not verified**: a real hold producing chips (the merge's tests make subjects as a hold
  does, over fakes); Cowork accepting `file=…&folder=…` for several items; ⌘Return with selected
  text held reaching the field as Return (only the chord handler declining it is tested); ⌘Return
while an input method composes in the prompt reaching the input method (only the decline is
tested, with `setMarkedText` off screen); the
  Assistants page's Clear Recent Prompts button drawn in wave 4's grouped form. Also
  anything on screen (focus moving to the text view and back, the live caret and
  its width, ⌘Return reaching `handleKeyEquivalent`, the panel resizing while typing, clicks on a
  chip's ×), any route being accepted by the apps, and the morph and cross-fade animations (not
  built: the panel snaps). Live checklist for the first run: ⌘Return in the non-activating panel
  with another app frontmost (enters, and submits in ask mode); ⌘A/C/V/Z in the prompt; the first
  character typed keeps 17 pt and the accent caret; a chip's × click; ↑↓ over filtered recents;
  ⇧Tab back to the same results; a theme switch while in ask mode; the glass and vibrancy behind
  the panel with the body hidden; Cowork accepting `file=` and the clipboard holding the prompt.

## 17. Held text (wave 6, Stream B: design/WAVE6.md)

What Instant Send offers once selected text is held, and the seams it added. Nothing here runs
on a plain keystroke beyond an empty-text check (the answer row) and one stored-value read (the
template rows, only once something is typed).

- **Seams in MonocleCore (`HeldText.swift`).** `HeldSubject` / `HeldSubjectSource` (what Instant
  Send holds, published by its session); `CalcService` / `CalcAnswer` (MonocleCalc's calculator
  for held text, cached rates only); `PromptTemplateSource` (MonocleAI's templates as Tab-list
  rows); `ActionDetail` (an action row's second line, worked out when the row is drawn and kept).
  `Action.detail`, `ActionHost.showLargeType/speak/saveText` (defaults do nothing; the
  recording host records them), `SettingsField.multilineColumns` / `.choiceColumns` (pop-up
  cells), `LauncherSubject.answer`.
- **Instant Calculate.** `InstantSendSession.begin` asks `CalcService` once for text and returns
  the subject with its answer. `LauncherController.present(subject:)` now re-queries the empty
  field when the subject has an answer, so `HeldAnswerProvider` ("instantSend.answer") puts the
  `.calculation` row first; while the field is empty the header shows "= answer" with the held
  text as its dimmed second line and no Send badge. Once something is typed the header is the
  held text again, since Return then sends it; so is it in the Tab list. Return on the row goes through the send hook:
  Copy Result.
- **Transforms (kits/TextKit).** Pure `TextTransform`s; `InstantSendTextTargets` builds the held
  text's Tab list (Copy · answer copies · templates · Ask Claude · transforms · Large Type · Speak
  · Save as Text File… · engines), for held text up to 10,000 UTF-16 units. A transform whose
  row depends on its result (case changes, decodes, JSON) is worked out when the list is built;
  the others have an exact `mayApply` (Sort Lines: an in-order check, not a sort) and are worked
  out when the row is drawn (`LauncherController.rowModels` reads `action.detail`), cached per
  subject in the session. No listed row changes nothing.
- **Large Type** (`MonocleUI/LargeTypeWindow.swift`): `LargeTypeLayout` is the pure sizing;
  `LargeTypePanel` is a non-activating panel that takes the keyboard and closes on any key, a
  click, or losing key (the launcher showing again). Text with more than four line breaks gets a
  line each (a list stays large); only a paragraph too long for that is drawn at the minimum. Speak stops the same way, and the player (and the text in
  its utterance) is let go whether it finished or was stopped.
- **Prompt templates** (`MonocleAI/PromptTemplates.swift`): `PromptTemplateRows` makes the rows
  (through `AIProvider.query`), is a `SubjectTargetProvider` (Return, and the SPEC 20 rule for
  short text) and the `PromptTemplateSource`. Filling is HandoffKit's `PromptTemplate.fill`; the
  hand-off is `AskHandoff.submit`. Stored in `Settings.modules["AI"].prompts` (nil: the six
  built-ins) and `.translateInto`.
- **⌥Return switches a template's assistant** (wired at the merge, §20): the send action reads
  `ActionContext.modifiers` and hands the prompt to the other assistant
  (`PromptTemplateRows.otherAssistant`: installed, and never files to Gemini; otherwise a failure
  notice and nothing handed over).
- **Not built:** Tab on a template row → Edit in Ask Mode (Tab with a subject always lists the
  subject's actions, and ask mode keeps held text out, wave 5); group headers in the action list
  ("Ask Claude", "Transform"; the list has no header rows).
- **Not verified on screen:** Large Type keeping the keyboard after the launcher hides, Speak's
  stop on the launcher showing, the Save panel from a non-activating app, the multi-line table
  cell's Option-Return.

## 18. Developer projects and Shortcuts (wave 6, Stream D)

- **Seams (`MonocleCore/SourceSeams.swift`).** `RepositoryFolderSource` (published by MonocleFiles):
  the indexed folders that hold a `.git`, a change callback fired after an applied batch, and
  `hidesRepositoryFolderRows`, which MonocleProjects sets so file search leaves those folder rows
  out (search and learned-pick lookups only; Browse Into still lists them). `SubjectInputTarget`
  (published by MonocleShortcuts): the send action for a row that takes Instant Send's held files
  or text as input; `SubjectTargets` reaches it through `InstantSendEnvironment.inputTarget` in
  its one `(.shortcut, _)` case.
- **Row details.** `ModuleRegistrar.add(rowDetail:for:)` gives a kind a trailing text made when a
  row is drawn; the pipeline carries them (`QueryPipeline.rowDetail(for:)`) and
  `LauncherController.rowModels` asks it before its own `secondaryText`. Projects draw the branch
  there from memory (`BranchReader.cachedHead`): a row drawn first this show queues its HEAD
  check, the draw's rows are checked together on a utility task, and `indexDidChange("projects")`
  redraws when a branch changed, so no keystroke touches the disk. `nameSharedTitles` puts the
  folder before such a detail when two browsable rows share a name ("work · main"). The shortcut
  failure row draws why it failed, the result row "Copy Result". (Since the merge review a run
  started from the launcher reports its failure through `updateNotice` instead, §20; the failure
  row is left for a run with no launcher.) ProjectActions' priority puts its rows first, so on a
  project A's filing rows come after Open rather than right after Show in Finder.
- **A project is a folder too.** ProjectActions registers at priority 10 for `.project`;
  MonocleActions (`ContextualActions`, which maps `.project` to the kit's folder but never marks
  its Open default), MonocleAI (FileHandoffActions, AskAboutActions; `AskAttachment` takes a
  project as a folder) and MonocleFiles (ExcludeFolderActions) also register for `.project`. The
  rows both would list share ids (`.open`, `.showInFinder`, `copyPath`, `openInTerminal`,
  `browseInto`, HandoffKit's `handoff.claude.code`), so the registry keeps the project's row once.
- **FileIndexKit.** A `flags` column (bit `EntryFlags.repository`) set from the directory listing
  (`DirectoryListing.holdsGitMarker`, `CrawlResult.flags`/`topIsRepository`, the FTS path too),
  persisted in snapshot version 2; an event whose last component is `.git` with a create, remove
  or rename flag marks its folder dirty. The bridge sends `FileOp.setRepository` with every
  folder change; `FileCatalog.repositories` and `repositoriesVersion` (bumped by flag changes and
  folder renames) drive `onRepositoriesChange`.
- **Keys.** Both `cc` (Claude Code, projects) and `sc` (Shortcuts) are non-exclusive word keywords
  with scopes that enter when typed, like the engines. `LauncherController.isBrowsable` takes
  `.project` as well as `.folder` (chevron, →).
- **Shortcut output.** Every run passes `--output-path`; only Run and Copy Result adds
  `--output-type public.plain-text` (`ShortcutRunRequest.outputAsText`), so an image result cannot
  fail a plain run. `ShortcutRunJob.readOutput` keeps a result only when it is UTF-8.
- **Not verified**: the `shortcuts` tool's real output format and repeated `--input-path` (read
  from its help text only), a real run's text output, what the tool writes for a non-text result
  without `--output-type`, Claude's Code session opening on a folder
  from `claude://code/new?folder=`, and anything on screen (the branch drawn dimmed, the chevron).

## 19. Panel state: No Results, kept input, recent items, abbreviations (wave 6, Stream C)

- **No Results.** `Provider.noMatchRows(for:into:)` (default: none) is asked only once text has
  stood (the settle delay) and found nothing above the fallbacks; its rows come in at
  `PinLevel.noMatch` under them (Claude's Ask row; MonocleFiles' one reason, kind
  `.noMatchReason`, whose Return `NoMatchReasonActions` handles). With only such rows the header
  is `noResultsHeader`. Not in a scope, under an exclusive keyword, with a subject or for maths.
- **Notices from outside an action.** `LauncherController.present(notice:title:)` empties the
  launcher and shows a notice that no row's action gave (Instant Send's Finder denial, through
  `PanelInstantSendAdapter`; `FinderDenialMemory` keeps it in `Settings.instantSend`). It assumes
  the panel is about to show or showing: a module posting from the background would need a
  MonocleCore service that waits for the next show (§20).
- **Kept input.** `LauncherController.keepInput` (`Settings.keepInput`) decides at hide time
  (`reset()`: `keepInputForNextShow()` or `resetToEmpty()`); `willShow()`, called by
  `PanelController.show` before the app's own `willShow`, shows it selected or empties the field
  once its window is up. ↑/↓ on the empty field walk the last 10 texts a pick came from (memory
  only); `tabScopeReturn` makes Tab toggle back out of a scope Tab entered.
- **Recent items.** `Ranker.recentItemIDs(limit:)` (LearnedRanker: from the use the store keeps)
  and `Provider.recentItem(for:)` (default `item(for:)`) are asked at hide time only;
  `showRecentsIfDue` lists them unselected (`resetUnselected`) and dimmed, so Return, Tab, Space
  and → do nothing until a key picks a row. A pick from them is `PickEvent.fromRecents` (use
  only); Remove from Recents is `LearningStore.forgetUsage`. Remade on an index change or the
  store loading, while the field is idle (`remakeRecentsIfIdle`).
- **Abbreviations and search words.** `AbbreviationStore` (`<storage>/abbreviations.json`) pins its
  item at `PinLevel.abbreviation` for exactly its text; `KeywordCatalog.validateAbbreviation` /
  `assignAbbreviation` check it against every keyword (both ways), reserved prefixes, other
  abbreviations and sums. `Action.takesText` / `initialInput` and `ActionContext.input` make the
  action list's field an action's input; `Action.searchWords` are matched as well as the title.
- **Cost.** `Wave6KeystrokeCostTests` types the same keys with and without 200 abbreviations,
  the maths gate, recent items and kept input: within 2% (plus a 4 µs floor).

## 20. Wave 6 as merged

The streams were merged in one change; where two added the same kind of hook it became one:
`ActionContext(item:query:host:listing:modifiers:updateNotice:input:)`, `Action`'s
`distinguisher`/`sentence`/`browse` (A), `detail` (B) and `searchWords`/`takesText`/`initialInput`
(C), `InstantSendEnvironment(filing:…:inputTarget:calculate:templateActions:)` (A, D, B), and the
host's filing calls (A) beside Large Type, Speak and Save as Text (B) in `SystemActionHost`.
Seams wired at the merge, each with a test:

- **⌥Return** (`LauncherController.optionReturn`, `Wave6MergeTests`): where `sendSelection` does not
  take it, Return runs with `returnModifiers = .option`, so the action sees it in
  `ActionContext.modifiers` (B's template switch, `PromptTemplateTests`). A folder row, or an
  action that opens a list (a held subject's folder target, which reads Option as "copy at
  once"), gets a plain Return: only `sendSelection` files at once, and only where it allows.
  `sendSelection` and this rule take a project row as a folder (`isBrowsable`), since the send
  hook sends held files to a project as to a folder.
- **Projects learn from their folder** (`LearnedRanker.storedID`, `ProjectLearningAliasTests`): a
  "projects:<path>" row with no memory of its own uses what was learned for "files:<path>" in
  `rerank`, `hasMemory` and `forget` (with a query); the lookup runs only on a miss and compares
  one provider string. `.project` joins `neighbourBoostedKinds`. A project's own first pick is
  recorded under its own id (recent items then show the project), after which the folder's
  history no longer applies.
- **The idle header's one line** (`Wave6MergeTests`): over the recent items it is the
  announcement (relaunch hint, else What's New, as the app picks) or else "Recent", and drawing
  it there counts as seen; `reset()` reports a drawn announcement also when the input is kept.
- **No row twice** (`Wave6MergeIntegrationTests`): the Tab lists of a file, a folder, a project,
  held text and held files have unique ids and titles with every module registered; "cc" and
  "sc" (D's scope keywords) are refused as abbreviations.
- **A's late failure over C's empty field** (`Wave6MergeTests`): a failure that arrives while the
  panel is hidden (`missedFailure`) shows on the next show over the recent items or the kept
  input, and Escape goes back to them.
- **Shortcuts' failures as launcher notices** (review fix, `Wave6MergeIntegrationTests`): a run
  started from the launcher is given the action's `ActionContext.updateNotice`, and a failure
  goes there ('“Resize Images” failed: Timed out after 60 seconds', fix Open in Shortcuts). The
  panel hid when Return started the run, so it is A's `missedFailure`: shown on the next show
  over whatever that show opens on, kept input included, and Escape goes back to it. No new
  service was needed: the action that starts the run already holds the launcher's report. A
  failure that arrives while the panel is up waits for the next show, as A's do. Without a
  launcher (`updateNotice` nil) and for text results, `ShortcutNotices` rows on the empty field
  remain (§18).
- **A repository in the recent items** (review fix): `FilesProvider.recentItem(for:)` answers a
  folder that search hides as a repository with its project row (`RepositoryFolderSource.repositoryRow`,
  set by MonocleProjects), so "files:<path>" and "projects:<path>" use list one row, at the newer
  use (`QueryPipeline.recentItems` keeps the first of equal ids), and with projects off the folder
  row again. `LearnedRanker.isRecent` and `forgetUse` (`usageIDs`) count the folder's use for the
  project, so Remove from Recents is offered on it and forgets both uses; forgetting an item
  everywhere (`forget(itemID:query: nil)`) still forgets the id it is given only. A `.project` row whose folder is gone is
  left out like a folder.
- **Filing on projects** (review fix): `ContextualActions` adds A's Move to…/Copy to…/Make Alias
  in… to a project row (a repository folder), and `FileFiling.rowActions` takes `.project` as a
  folder (it is never its own destination; `FileFiling.pathSpellings` now also matches the index's
  "/private/var" spelling, which Foundation's `resolvingSymlinksInPath` drops, so under /private a
  folder was offered itself, its parent and its contents). `FilesProvider.applyMove` fires
  `onRepositoriesChange` when the move changed the repository flags, so a project moved by
  Monocle is at its new path before the file-system report comes.
- **Recent order cached** (review fix): `LearnedRanker` sorts the used items once per change of
  the store (`resync`), so the recent items remade on an index change (which can land on a show:
  Shortcuts' notices, project branches) pay no sort; at most about 24 lookups and a stat per
  recent file or folder remain.
- **Return with the hotkey's Option** (review fix, `FirstKeySafetyTests`): within E's window a
  Return or Enter with the hotkey's Option still down loses the Option like a letter does, since
  Option-Return now copies into a held folder or switches a template's assistant.
