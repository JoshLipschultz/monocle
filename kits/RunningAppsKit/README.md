# RunningAppsKit

The launcher's view of running apps: switch to, hide, quit, force quit, "hide others" and
"quit all other apps". Pure logic in one Foundation-only target; the real system access
sits in a second, thin AppKit target.

| Target | Imports | Contents |
|---|---|---|
| `RunningAppsKit` | Foundation, os | values, the two protocols, the model, snapshot, actions |
| `RunningAppsKitAppKit` | AppKit | `WorkspaceRunningAppsSource` (read-only), `WorkspaceAppControl` (side effects) |

## What it does

- **Most-recently-used order** kept from activation events. Index 0 is the app used last
  (normally the active one), index 1 the one before it. At start the order is seeded as:
  active app, then the rest by launch date, newest first. A newly launched app sits just
  behind the most recent one until it is activated.
- **Filtering.** The default view is regular (Dock-visible) apps; `view(includeAccessory:
  true)` adds the accessory apps a user would recognise (menu-bar apps). The accessory
  policy alone is not enough for that: on the development Mac 68 processes report it and
  about a dozen are menu-bar apps. An accessory process is listed only if its bundle is a
  file URL ending in `.app`, is not nested inside another bundle or framework (`.app`,
  `.framework`, `.xpc`, `.appex`, `.bundle`, `.plugin`), is not under `/System` (other
  than `/System/Applications`) or `/usr`, and is not on
  `Configuration.unlistedAccessoryBundleIDs` (loginwindow, Dock, SystemUIServer, Control
  Center and similar by default). Everything else, and every background-only process, is
  tracked (running indicator, `snapshot.all`) but never listed and never a default target.
  The launcher itself is never listed and its own activations do not reorder.
- **A cheap snapshot** for per-keystroke matching: parallel `apps` and `titles` arrays,
  built when an event arrives, not when read.
- **Running indicator** for installed apps: `isRunning(bundleID:)` (case-insensitive, any
  activation policy) and `isRunning(bundlePath:)`.
- **Actions** through an injected `AppControl`, in two steps (`prepare`, then `execute`)
  so a UI can show exactly what will be touched before asking.

## API

```swift
import RunningAppsKit
import RunningAppsKitAppKit   // only in the app's adapter

let model = RunningAppsModel(
    source: WorkspaceRunningAppsSource(),
    control: WorkspaceAppControl(),
    configuration: .init(
        // launcherPID defaults to the current process
        launcherBundleID: Bundle.main.bundleIdentifier,
        userExcludedBundleIDs: ["com.apple.Music"]))

model.setChangeHandler { /* redraw; read model.snapshot */ }
model.resync()                               // when the panel opens, off the keystroke path (about 4 ms); any thread

// Per keystroke
let snap = model.snapshot                    // lock + retain, no allocation
let view = snap.view(includeAccessory: false)
// match against view.titles; view.apps[i] is the app for titles[i]
snap.isRunning(bundleID: "com.apple.Safari") // dot on an installed-app row
snap.app(bundleID: "com.apple.Safari")       // the instance a "Quit" action should hit (regular app first)

// Simple actions
model.execute(model.prepare(.switchTo, target: view.apps[1]))

// Actions that must ask first
let plan = model.prepare(.quitAllOthers)     // keeps snap.mostRecent, the app the user was last in
if plan.requiresConfirmation {
    // show plan.targets (will quit), plan.kept, plan.spared (Finder, exclusions)
}
let report = model.execute(plan, confirmed: userSaidYes)
// report.status: .executed / .declined / .rejected(reason)
// report.items: per app .done / .gone / .failed
```

Public surface:

- `RunningApp` (pid, bundleID, name, bundleURL, activationPolicy, isActive, isHidden,
  launchDate; `isSameProcess(as:)`), `RunningAppEvent`.
- `RunningAppsSource` (`runningApps()`, `observe(_:)`), `RunningAppsObservation`.
- `AppControl` (`activate`, `hide`, `unhide`, `terminate`, `forceTerminate`) returning
  `AppControlResult` (`.sent`, `.notRunning`, `.refused`).
- `RunningAppsModel`: `snapshot`, `resync()`, `stop()`, `setChangeHandler(_:)`,
  `setUserExcludedBundleIDs(_:)`, `configuration`, `prepare(_:target:)`,
  `execute(_:confirmed:)`, `perform(_:target:confirm:)`.
- `RunningAppsModel.Configuration`: `launcherPID` (defaults to the current process),
  `launcherBundleID`, `protectedBundleIDs` (Finder), `userExcludedBundleIDs`,
  `unlistedAccessoryBundleIDs` (defaults to `Configuration.systemAgentBundleIDs`; fixed
  once the model is created).
- `RunningAppsSnapshot`: `generation`, `regular`, `withAccessory`, `all`,
  `view(includeAccessory:)`, `mostRecent` (the default target), `isRunning(bundleID:)`,
  `isRunning(bundlePath:)`, `app(bundleID:)`, `app(pid:)`.
- `RunningAppAction` (`switchTo`, `hide`, `unhide`, `quit`, `forceQuit`, `hideOthers`,
  `quitAllOthers`; flags `needsConfirmation`, `isBulk`, `isDestructive`),
  `PreparedAction`, `ActionReport`.

## Rules the model enforces

- **Confirmation.** `forceQuit` and `quitAllOthers` need it. `execute` without
  `confirmed: true` returns `.declined` and calls nothing. A plan with no targets never
  asks. `PreparedAction` can only be created by `prepare`.
- **Quit all others** touches regular apps only, and never: the kept app, the launcher
  (by pid or bundle id), protected apps (`com.apple.finder` by default) or the user's
  exclusion list. Bundle ids compare case-insensitively. A regular app with no bundle id
  cannot be excluded by id and **is** quit (it is listed in `targets` when asking).
- **Hide others** hides every regular app that is not already hidden, except the kept
  one. It hides Finder too, as the system command does, and ignores the exclusion list.
- **Single-app actions** accept any tracked app when it is named explicitly (accessory,
  unlisted and background ones too, and Finder), but never the launcher. The views never
  offer unlisted or background processes, so an adapter that only passes apps taken from
  a view cannot reach loginwindow or the Dock.
- **Target defaults.** A nil target means `snapshot.mostRecent` (one definition, computed
  once per change, used by both): the front app in MRU order when it is a regular app, or
  when it is a listed accessory app that was actually activated (by an event, or flagged
  active in a full list); otherwise the most recently used regular app. Never a
  background-only process, a system agent, a helper, or a menu-bar app that merely
  launched. With no regular app running and no activated accessory app, the action is
  rejected (`.noTarget`). A named target that is no longer running rejects the whole
  action; it never falls back to a wider one.
- **Identity is pid plus launch date when both sides know the launch date; otherwise pid
  plus bundle id.** Most real processes report no launch date (163 of 187 on the
  development Mac, Finder included), so for them a reused pid is only detected when the
  bundle id differs. A plan's targets are frozen at `prepare`. Just before each call
  `execute` re-checks the app is still the same process; one that has quit, or whose pid
  was reused, is reported `.gone` and not passed to the control. Apps launched after
  `prepare` are never added.
- **Events beat a list read at the same time.** `resync()` (and the seed in `init`) reads
  the full list with no lock held. For every pid an event was about while that read was
  in flight, the state the events built wins over the list: an app that quit is not
  re-added, one that launched is not dropped, a hide is not undone. If any of those
  events was about activation, the list's active flag is ignored altogether. Everything
  no event touched follows the list as before. This makes `resync()` safe to call from
  any thread while notifications arrive on the main thread.
- **Terminated stays terminated.** The last 32 processes reported terminated are
  remembered. A later activate / deactivate / hide / unhide event for one of them (same
  pid and identity, not currently tracked) is ignored. A launch event for that pid, or a
  full list that reports the pid (outside the case above), clears the record. Events for
  apps the model has never seen still insert them.
- **Instance for a bundle id.** `snapshot.app(bundleID:)` prefers a regular app over a
  listed accessory app over an unlisted one over a background-only process, then MRU
  order.
- **No optimistic updates.** After a quit the app stays listed until the source reports
  its termination (a polite quit can be cancelled by a save dialog).
- **Malformed input.** pids `<= 0` and duplicate pids are dropped; blank names fall back
  to the bundle file name, the bundle id, then "pid N"; events for unknown apps insert
  them; duplicate events and late events for a terminated process change nothing.
- **Locking.** One unfair lock guards the state. It is never held while calling the
  source, the control or the change handler, so all three may call back into the model;
  a replaced change handler is released outside the lock for the same reason.

## Cost

Measured by `testBenchmarkPerKeystrokePaths` (60 fake running apps) and the two real-system
benchmarks, Apple Silicon, release build via `swift test -c release -Xswiftc
-enable-testing`; debug numbers are 3-10x higher. Measured, not asserted; run-to-run
variation is around 10-20%.

| Path | When | Cost |
|---|---|---|
| `model.snapshot` | per keystroke | about 35 ns, no allocation |
| `isRunning(bundleID:)`, fake ids | per result row | about 60 ns, no allocation |
| `isRunning(bundleID:)`, the real snapshot's 182 ids (half hits, half misses) | per result row | about 340 ns, no allocation (longer ids, a larger table) |
| `isRunning(bundlePath:)` | per result row | about 37 ns, no allocation |
| one event (snapshot rebuild, including the listing rules) | app switch / launch / quit | about 53 µs, O(n) |
| `resync()` with a fake source | panel open | about 28 µs plus the source read |
| `resync()` with the real source (187 processes) | panel open | about 3.8 ms, nearly all of it `NSWorkspace` reading each process; safe from any thread, so it can run after the panel is on screen or on a background queue |
| `prepare(.quitAllOthers)` | on action | about 3.5 µs |

## Verified by tests (108 tests; fakes for both protocols except the read-only real-system group)

- Ordering under event sequences: seed order, activation, repeated activation, launch,
  terminate, hide/unhide, deactivate, unknown apps, pid reuse, stale events, a 3,000-step
  random sequence checking invariants (no duplicate pids, at most one active app and it is
  first, no terminated process returns without a launch, the default target is always a
  listed app), and concurrent events with concurrent reads.
- `resync`: survivors keep order, vanished apps drop, new apps insert, active app follows,
  policy changes picked up, no-op resync changes nothing.
- Events during a resync or during `init` (a fake source fires them between the read and
  the reconcile): quit, launch, activation, deactivation, launcher activation, terminate
  of an untracked app; apps no event touched still follow the list; stop during a resync;
  resyncs and events on eight threads at once converge and leave no window open.
- Tombstones: late events after terminate, launch clears, a different process on the same
  pid is not blocked, a resync clears, the list is bounded, malformed pids.
- Filtering (regular / accessory / background), the accessory listing rules on well-formed
  and malformed paths, the configurable deny list, launcher exclusion (including the
  default configuration using the current pid), running indicator by id and path, two
  instances of one bundle, instance ranking for `app(bundleID:)`.
- Default target: never a background process, system agent or never-activated accessory
  app; an activated accessory app; none when nothing qualifies; a reused pid does not
  inherit "was activated".
- Actions: each action calls exactly the expected control method with the live app value;
  confirmation declined calls nothing; rejections; Finder, launcher and exclusion-list
  handling; frozen target list; apps disappearing before and during a bulk action (the
  fake control emits a terminate event from inside a call); refused and not-running
  results.
- Replacing the change handler when the old closure's release runs a deinit that reads
  the model (would trap if released under the lock).
- Real system, read-only: `WorkspaceRunningAppsSource().runningApps()` returns a
  well-formed list and seeds a model; the accessory view of the real list contains no XPC
  service, bundle-less process, nested helper, `/System/Library` agent or loginwindow (13
  apps listed, 55 hidden on the development Mac; both lists are printed); observers
  register and cancel; the list can be read from a background queue; `WorkspaceAppControl` resolves a live regular app (lookup only,
  nothing sent), resolves nothing for impossible pids, its own pid, or a real pid with the
  wrong bundle id or launch date, and returns `.notRunning` without sending anything.

## NOT verified

- `WorkspaceAppControl` actually activating, hiding, unhiding, quitting or force quitting
  an app. It compiles and its guard paths are tested, but it has never been run against a
  live app.
- Delivery, order and threading of real `NSWorkspace` notifications (the test process has
  no run loop feeding them). In particular whether macOS 27 posts launch notifications for
  accessory and background-only apps (calling `resync()` when the panel opens covers the
  gap either way), whether it ever posts a non-terminate notification after a process's
  terminate notification, and whether it posts activation notifications for system agents
  such as loginwindow. The model is defended against the last two; neither was observed.
- The real source dropping already-terminated processes (from the list, and non-terminate
  notifications about them): written, not exercised, since no test may end a process.
- The resync race against the real system. It is reproduced and fixed with a fake source
  only; the real window (about 4 ms) was never hit in a test.
- The listing rules as a matter of taste. They were checked against one Mac's process
  list. They hide menu-bar helpers that live inside their parent app (for example
  "Mac Mouse Fix Helper", Karabiner's helpers) and list a few entries a user may not think
  of as apps ("Siri", "Updater"). Tune with `unlistedAccessoryBundleIDs`; there is no
  allow list for nested helpers.
- A relaunch that reuses the same pid with the same bundle id, reports no launch date, and
  whose launch notification is missed: its other events are ignored (it looks like the
  terminated process) until the next `resync()`.
- Whether a non-activating accessory app (the launcher) is allowed to bring another app
  forward with `NSRunningApplication.activate` on macOS 27, where activation is
  cooperative. If not, the adapter needs a different `activate` (for example opening the
  app's bundle URL through `NSWorkspace`).
- Apps that answer a polite quit with a save dialog or refuse it; the report says `.done`
  as soon as the request is delivered.
- Running-indicator matching by path for system apps whose running bundle path differs
  from the one found by scanning (use the bundle id).
- Timings inside the real app. The real-source read was timed once in the test process
  (`testBenchmarkRealSourceReadAndResync`), on one machine state.
