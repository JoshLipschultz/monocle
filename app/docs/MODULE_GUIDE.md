# Filling in a stub module

Each feature module starts as a stub: one file with an entry point that
registers nothing, and one test. This is how to turn it into the real thing
without touching anyone else's code. Read `ARCHITECTURE.md` first (sections 2
to 7 are the interfaces you write against; section 10 is the rules).

## What you may touch

- `Sources/<YourTarget>/` (add as many files as you like)
- `Tests/<YourTarget>Tests/`

Nothing else. In particular not `Package.swift` (your target and its test
target are already declared, with `MonocleCore` as a dependency, and
`MonocleUI` too for `MonocleSettingsUI`), not `Sources/Monocle/` (the
composition root already lists your module and calls it), not `MonocleCore`,
`MonocleUI`, `Themes/`, or another module's folder. If you need something from
Core that is not there, ask its owner; do not copy it or work around it.

A target cannot use resources (no `resources:` in the manifest). Ship data as
Swift, or read it from `registrar.storage` at run time.

## Steps

1. Open `Sources/<YourTarget>/<Name>Module.swift`. Its doc comment says what
   the module is expected to register. Keep the enum's name, `moduleName`, and
   the signature of `register(in:)`: the composition root refers to them.
2. Write your types in new files next to it. Typical shapes:
   - a result source: a `@MainActor final class` conforming to `Provider`
     (ARCHITECTURE section 2), registered with `registrar.add(provider:)`;
   - actions: a class conforming to `ActionProvider` (section 5), registered
     with `registrar.add(actions:for:priority:)`, or
     `registrar.actions.registerForAllKinds(...)`;
   - the ranker: a class conforming to `Ranker` (section 6), registered with
     `registrar.setRanker(...)`;
   - a service for other modules: `registrar.provide(SomeProtocol.self, object)`;
   - the settings window: `registrar.setSettingsPresenter(...)`.
3. In `register(in:)`, construct them from what the registrar gives you
   (`storage`, `settings`, `clock`) and register them. Do not start work there:
   providers get `start(host:)` afterwards. Do not look up another module's
   service there either; keep the registrar and call `service(_:)` when you
   need it.
4. Set `isImplemented` to `true` and replace the stub test.
5. Keep your data under `registrar.storage.moduleDirectory("<Name>")`.

## Build and test only your target

Use your own scratch path so you never wait on, or break, someone else's build
in the same checkout:

```sh
cd app

# build your module and its tests (and only what they depend on)
swift build --target MonocleCalcTests --scratch-path .build-calc

# run just your tests
xcrun xctest .build-calc/out/Products/Debug/MonocleCalcTests.xctest
```

The second command runs the test bundle directly, so a neighbour's module that
does not compile right now cannot stop you. When the whole package builds, the
usual form works too:

```sh
swift test --scratch-path .build-calc --filter MonocleCalcTests
```

Before handing over, from a clean state of your own folder only:

```sh
swift build -c release --scratch-path .build-calc      # no warnings from your target
swift test --scratch-path .build-calc                  # everything green
```

`.build-*/` is ignored by `.gitignore`. Delete yours when you are done.

## Tests: what is allowed

- Temporary folders (`FileManager.default.temporaryDirectory`) and
  `StorageRoot(url: thatFolder)`. Never the real Application Support folder,
  never the user's Desktop, Documents, Downloads, Pictures or Movies.
- Recording doubles for side effects: `RecordingActionHost` from MonocleCore
  (run the action, compare `host.effects`), an injected fetch
  closure instead of the network, an injected pasteboard instead of
  `NSPasteboard.general`, a `FixedClock` instead of the system clock.
- Assert values. A test never opens a URL (including `claude://` and
  `googlegemini://`), never launches, quits, reveals or trashes anything real,
  never registers a hotkey, never creates a window or a status item, and never
  starts the app.
- If you need to see your rows, render them off screen: build a
  `LauncherController` with your provider (see
  `Tests/MonocleUITests/UITestSupport.swift`, `Rig`) and call
  `controller.content.renderImage()`. Write pictures to `build/snapshots/`.
- Do not print real file or app names. Fixtures only.

## Checklist before you say it is done

- [ ] Only your two folders changed.
- [ ] `register(in:)` registers; it does not block, read the disk at length, or
      start timers.
- [ ] The synchronous `query` does no I/O and allocates as little as it can.
- [ ] Item ids are stable across reindexing and relaunch.
- [ ] Everything persistent is under your `moduleDirectory`.
- [ ] Actions act only through `ActionContext.host`.
- [ ] Tests pass on their own (`xcrun xctest ...`) and with the full `swift test`.
- [ ] What you could not verify without a person at the keyboard is written down.
