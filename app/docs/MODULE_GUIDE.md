# Filling in a stub module

Each feature module starts as a stub: one file with an entry point that
registers nothing, and one test. This is how to turn it into the real thing
without touching anyone else's code. (Still stubs: `MonocleFiles`,
`MonocleLearning`, `MonocleWebSearch`, `MonocleClipboard`. The others are
filled in; ARCHITECTURE section 14 says what each registers and how they rank
against each other, which is what a new module has to fit in with.) Read `ARCHITECTURE.md` first (sections 2
to 8 are the interfaces you write against; section 10 is the rules; section 12
lists what v1 deliberately leaves out). The doc comment at the top of your
`Sources/<YourTarget>/<Name>Module.swift` says what your module is expected to
register and which of those rules bite for it.

## What you may touch

- `Sources/<YourTarget>/` (add as many files as you like)
- `Tests/<YourTarget>Tests/`

Nothing else. In particular not `Package.swift` (your target and its test
target are already declared; see the table below for what each can import),
not `Sources/Monocle/` (the composition root already lists your module and
calls it), not `MonocleCore`, `MonocleUI`, `MonocleTestSupport`, `Themes/`, or
another module's folder. If you need something from Core that is not there,
ask its owner; do not copy it or work around it.

| Your code | Can import |
|---|---|
| `Sources/<YourTarget>/` | `MonocleCore`, your module's kit products from the table below (and `MonocleUI` for `MonocleSettingsUI` only) |
| `Tests/<YourTarget>Tests/` | your target, `MonocleCore`, `MonocleTestSupport`, the same kit products (and `MonocleUI` for `MonocleSettingsUITests` only) |

## Kits: the logic is already written

Most modules are an adapter around a finished, tested logic package in
`../kits/<Name>/`. The kit has the parsing, matching, catalogue or model; your
module turns its values into `Item`s and `Action`s and registers them. Read the
kit's `README.md` first (API, cost, and what its tests do and do not verify).
Kits are read-only from here: if one is wrong or missing something, report it
to its owner instead of editing or copying it.

| Module target | Entry point | Kit package | Products you can import |
|---|---|---|---|
| `MonocleCalc` | `CalcModule` | `CalcKit` | `CalcKit` |
| `MonocleCurrency` | `CurrencyModule` | `CurrencyKit` | `CurrencyKit` |
| `MonocleActions` | `ActionsModule` | `ActionsKit` | `ActionsKit`, `ActionsKitAppKit` (real) |
| `MonocleAI` | `AIModule` | `HandoffKit` | `HandoffKit` |
| `MonocleWebSearch` | `WebSearchModule` | `SearchKit` | `SearchKit` |
| `MonocleLearning` | `LearningModule` | `LearningKit` | `LearningKit` |
| `MonocleFiles` | `FilesModule` | `FileIndexKit` | `FileIndexKit` |
| `MonocleSystemCommands` | `SystemCommandsModule` | `SystemCommandsKit` | `SystemCommandsKit`, `SystemCommandsKitSystem` (real) |
| `MonocleSettingsPanes` | `SettingsPanesModule` | `SettingsPanesKit` | `SettingsPanesKit` |
| `MonocleRunningApps` | `RunningAppsModule` | `RunningAppsKit` | `RunningAppsKit`, `RunningAppsKitAppKit` (real) |
| `MonocleEmoji` | `EmojiModule` | `EmojiKit` | `EmojiKit` |
| `MonocleClipboard` | `ClipboardModule` | `ClipboardKit` | `ClipboardKit`, `ClipboardKitAppKit` (real) |
| `MonocleApps`, `MonocleSettingsUI` | | none | |

- A product marked **(real)** holds the implementations that touch the system
  (NSWorkspace, NSPasteboard, osascript, IOKit and so on). Construct them in
  your module's `register(in:)` and nowhere else. A test never constructs or
  calls them: tests inject the kit's protocols with fakes. Where the app
  already has a seam for the effect (`ActionContext.host`: open, copy, reveal,
  trash), go through the host, so `RecordingActionHost` sees it.
- `MonocleSettingsPanes` lists System Settings panes as results. Monocle's own
  settings window is `MonocleSettingsUI`.
- Kit module names all end in `Kit`, `KitAppKit` or `KitSystem`; app modules
  all start with `Monocle`. Keep it that way. Some kit types share a short
  name with a MonocleCore type: `Action`, `ActionID`, `ActionOutcome`,
  `ActionRegistry` and `ItemKind` in ActionsKit; `Candidate`, `ItemKind` and
  `SystemClock` in LearningKit; `ExclusionRules` in FileIndexKit. In a file
  that imports both, qualify them (`ActionsKit.Action`, `MonocleCore.Action`).

A target cannot use resources (no `resources:` in the manifest). Ship data as
Swift, or read it from `registrar.storage` at run time.

## Steps

1. Open `Sources/<YourTarget>/<Name>Module.swift`. Keep the enum's name,
   `moduleName`, and the signature of `register(in:)`: the composition root
   refers to them.
2. Write your types in new files next to it. Typical shapes (each has a
   compiled example in ARCHITECTURE and in
   `Tests/MonocleCoreTests/ArchitectureSnippetsTests.swift`):
   - a result source: a `@MainActor final class` conforming to `Provider`
     (section 2), registered with `registrar.add(provider:)`. Answer from the
     synchronous `query(_:into:)`; implement `candidate(for:query:)` if you
     cut your results with a `MatchEngine`;
   - actions: a class conforming to `ActionProvider` (section 5), registered
     with `registrar.add(actions:for:)` at the default priority, or
     `registrar.actions.registerForAllKinds(...)`. Mark an action `isDefault`
     only for a kind your module owns;
   - the ranker: a class conforming to `Ranker` (section 6), registered with
     `registrar.setRanker(...)`;
   - a service for other modules: `registrar.provide(SomeProtocol.self, object)`;
   - a page of the settings window: `registrar.add(settingsPane:)` (call
     `registrar.settingsPaneDidChange(id)` when what it shows changes by
     itself); an on/off switch in the status menu:
     `MenuCommand(title:isChecked:run:)`;
   - the settings window itself: `registrar.setSettingsPresenter(...)`.
3. In `register(in:)`, construct them from what the registrar gives you
   (`storage`, `settings`, `clock`) and register them. Do not start work there:
   providers get `start(host:)` afterwards, and a module without a provider
   uses `registrar.onStart { ... }` (load a store, schedule a refresh) and
   `registrar.onStop { ... }` (flush). Do not look up another module's service
   there either; keep the registrar and call `service(_:)` when you need it.
4. Set `isImplemented` to `true` and replace the stub test.
5. Keep your data under `registrar.storage.moduleDirectory("<Name>")`, and
   your user-visible settings in `Settings.modules["<Name>"]`
   (`moduleSettings(_:as:)` / `setModuleSettings(_:_:)` inside
   `registrar.settings.update`; `registrar.settings.observe` tells you when
   they, or the indexed folders, change).

## Wording

The launcher reads as one application only if every module says things the
same way. `Tests/MonocleIntegrationTests` checks these across modules.

- **Titles** of rows and actions are Title Case and start with a verb when the
  row does something: "Lock Screen", "Start Screen Saver", "New Gemini Chat",
  "Copy Path". Use the name macOS uses for the thing (Get Info, Relaunch,
  Login Items & Extensions, Shortcut); never "Toggle".
- **A subtitle** is a third-person fragment that says what Return does or what
  the row is, with no full stop: "Locks the screen; apps keep running",
  "Brings Slack to the front", "Puts the result in the search field". Two
  sentences keep their full stops. A row that needs no explanation has none (a
  row without a subtitle is centred).
- **Do not repeat on every row what is true of all of them** ("Press Return to
  copy"). Say it once: in the Tab list's first action, or on the settings page.
- **When Return does something unusual for the kind of row, the row says so**:
  under the `quit` keyword a running app's subtitle leads with "Return quits
  Safari".
- **A row must be explainable from what it shows.** If it was found through a
  hidden name, show the name ("System Settings › Displays · Blue Light") or
  rank it under every row whose title shows the typed text
  (`ScoreScale.wordStartMatch(queryLength:) - 1`). Do not answer to scattered
  letters of something the row does not show.
- **Copying** is "Copy <the thing>" with the symbol `doc.on.doc`, copies exactly
  what its subtitle shows, and returns `.dismiss`: the panel closing is the
  acknowledgement.
- **Show in Finder** has the enclosing folder as its subtitle, the home folder
  as "~".
- **One question for one act.** If another module asks about the same thing
  (Force Quit from an application row and from a running-app row), use the
  same message, detail and button; the system's own wording where it has one.
- **Settings pages.** A label is not repeated inside its value ("Rates: Nov 27,
  2026 (1 day old)", not "Rates: Rates from …"); a button's row has the
  button's title as its label, which leaves the label column empty; help lines
  end alike. Do not ship a switch for something that may not work. A page
  whose `fields()` is empty is left out of the window: return none while your
  settings do not apply.
- **Never an exclusive keyword that begins a title.** Before making a word
  keyword exclusive, check that no pane, command or other row starts with it
  and a space (`testNoTitleStartsWithAnExclusiveKeyword`); if one does, make
  the keyword non-exclusive and pin your rows (`PinLevel.answer`), as
  MonocleRunningApps does for `switch`.

## Build and test only your target

Use your own scratch path so you never wait on, or break, someone else's build
in the same checkout. Pick the label from the table and use it everywhere
below in place of `calc`:

| Module target | Test target | Scratch path |
|---|---|---|
| `MonocleCalc` | `MonocleCalcTests` | `.build-calc` |
| `MonocleCurrency` | `MonocleCurrencyTests` | `.build-currency` |
| `MonocleActions` | `MonocleActionsTests` | `.build-actions` |
| `MonocleAI` | `MonocleAITests` | `.build-ai` |
| `MonocleWebSearch` | `MonocleWebSearchTests` | `.build-websearch` |
| `MonocleLearning` | `MonocleLearningTests` | `.build-learning` |
| `MonocleFiles` | `MonocleFilesTests` | `.build-files` |
| `MonocleClipboard` | `MonocleClipboardTests` | `.build-clipboard` |
| `MonocleSystemCommands` | `MonocleSystemCommandsTests` | `.build-systemcommands` |
| `MonocleSettingsPanes` | `MonocleSettingsPanesTests` | `.build-settingspanes` |
| `MonocleRunningApps` | `MonocleRunningAppsTests` | `.build-runningapps` |
| `MonocleEmoji` | `MonocleEmojiTests` | `.build-emoji` |
| `MonocleApps` | `MonocleAppsTests` | `.build-apps` |
| `MonocleSettingsUI` | `MonocleSettingsUITests` | `.build-settingsui` |

```sh
cd app

# build your module alone (it, MonocleCore and its kits)
swift build --target MonocleCalc --scratch-path .build-calc

# build your module and its tests (and only what they depend on)
swift build --target MonocleCalcTests --scratch-path .build-calc

# run just your tests
swift test --scratch-path .build-calc --filter MonocleCalcTests
```

`swift test --filter` builds every test target first, so it fails while a
neighbour's module does not compile. In that case build your test target as
above and run its bundle directly:

```sh
xcrun xctest .build-calc/out/Products/Debug/MonocleCalcTests.xctest
```

Before handing over, from a clean state of your own folder only:

```sh
swift build -c release --scratch-path .build-calc      # no warnings from your target
swift test --scratch-path .build-calc                  # everything green
```

The kits have their own tests; run them in the kit's folder
(`cd ../kits/CalcKit && swift test`), not from here. `swift test` in `app/`
runs the app's test targets only.

`.build-*/` is ignored by `.gitignore`. Delete yours when you are done.

## Tests: what is allowed, and what is there to help

`MonocleTestSupport` (already a dependency of your test target; `import
MonocleTestSupport`) has:

- `TemporaryStorage.make()` / `.remove(_:)`: a `StorageRoot` in a fresh
  temporary folder. Never the real Application Support folder, never the
  user's Desktop, Documents, Downloads, Pictures or Movies.
- `FixedClock(date:)` instead of the system clock (usage decay, timestamps).
- `RecordingProviderHost(storage:)`: pass it to `provider.start(host:)`; it
  records `indexChanges`, `keywordChanges` and `prewarmed`, and `onIndexChange`
  lets a test wait for a background scan.
- `FixtureProvider(id:kind:names:)`: an engine-backed provider over made-up
  names, for putting neighbours next to yours in a `QueryPipeline`.

`MonocleCore` has `RecordingActionHost` for the side effects of actions: run
the action, compare `host.effects`; set `runningApplications`,
`applicationsToOpen` and `trashSucceeds` to steer what the host answers.
Inject a fetch closure instead of the network and a pasteboard double instead
of `NSPasteboard.general`.

Rules:

- Assert values. A test never opens a URL (including `claude://` and
  `googlegemini://`), never launches, quits, reveals or trashes anything real,
  never registers a hotkey, never creates a window or a status item, and never
  starts the app.
- Drive your provider through a real `QueryPipeline(providers:ranker:)` and
  your actions through a real `ActionRegistry` when the interplay matters
  (ordering against apps, keywords, what Return runs with other modules'
  actions registered). `Tests/MonocleCoreTests/InterfaceReviewTests.swift` has
  skeletons of most modules doing exactly that.
- There is nothing to render: a row is an `Item` (title, subtitle, icon
  reference), and the list draws every `Item` the same way. Your test target
  cannot import MonocleUI (only `MonocleSettingsUITests` and
  `MonocleIntegrationTests` can). Pictures of real rows, with every module
  registered, come from `Tests/MonocleIntegrationTests/MixedSnapshotTests.swift`
  (`build/snapshots/mixed-*.png`, and `settings-module-*.png` for the settings
  pages): add a query for your rows there.
- Do not print real file or app names. Fixtures only.

## Checklist before you say it is done

- [ ] Only your two folders changed.
- [ ] `register(in:)` registers; it does not block, read the disk, or start
      timers (those are in `start(host:)` or `registrar.onStart`).
- [ ] The synchronous `query` does no I/O and allocates as little as it can;
      nothing that should be on screen at once comes through `queryStream`.
- [ ] Item ids are stable across reindexing and relaunch.
- [ ] Everything persistent is under your `moduleDirectory` or in
      `Settings.modules["<Name>"]`.
- [ ] Actions act, and action lists ask, only through `ActionContext.host`.
- [ ] `isDefault` is set only on the default action of a kind you own.
- [ ] An action that removes, ends or loses something is marked
      `isDestructive`; one that asks first (`needsConfirmation`) says what
      will be lost (`confirmationDetail`) and names its button
      (`confirmationButton`).
- [ ] Titles, subtitles, copy actions and questions follow "Wording" above;
      nothing acts unasked on a row that was found by a name it does not show.
- [ ] State that depends on the moment (running apps, mounted disks) is
      refreshed from `launcherDidShow()`, in the background, never from a
      keystroke.
- [ ] Your module is in `Tests/MonocleIntegrationTests/Harness.swift` (over
      fakes), and `swift test --filter MonocleIntegrationTests` passes: no
      keyword clash, applications still first for a name prefix, your rows
      silent when they should be.
- [ ] Index changes are reported with one `host.indexDidChange(id)` per batch;
      keyword changes with `host.keywordsDidChange(id)`.
- [ ] Tests pass on their own (`xcrun xctest ...`) and with the full `swift test`.
- [ ] What you could not verify without a person at the keyboard is written down.
