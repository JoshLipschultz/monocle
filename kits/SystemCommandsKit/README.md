# SystemCommandsKit

System commands the Monocle launcher can run by name: lock, sleep, restart, shut down,
log out, screen saver, sleep displays, empty trash, toggle dark mode, eject all disks,
mute, unmute, show desktop, toggle hidden files in Finder, restart Finder, restart Dock.

Two library targets:

| Target | Contents | Tested |
|---|---|---|
| `SystemCommandsKit` | Catalogue, search, settings store, runner with confirmation gate, and the per-action mechanism *plans* as pure data. Foundation only. | Yes (`SystemCommandsKitTests`), with fakes and temporary directories. That test target does not link the system target. |
| `SystemCommandsKitSystem` | The real executor (`/usr/bin/osascript`, IOKit, `Process`, CFPreferences, `FileManager.unmountVolume`) and the real ejectable-volume query. | **Real mechanisms: no. Compiled only, never executed.** `SystemCommandsKitSystemTests` covers only the generic plumbing: the child-process runner (against `/usr/bin/true`, `/usr/bin/false`, `/bin/sh` printing to stderr, `/usr/bin/tail -f /dev/null`) and the osascript error parser on canned text. |

## API

```swift
import SystemCommandsKit
import SystemCommandsKitSystem   // app only

// Once at launch.
let store = SystemCommandSettingsStore(directory: appSupportDirectory)
let loaded = store.load()                            // blocking file I/O, not per keystroke
var settings = loaded.settings                       // loaded.issue says why, if not clean
let runner = SystemCommandRunner(
    control: LiveSystemControl.make(lockStrategy: .privateLoginFramework),  // you must choose
    confirmer: myConfirmer,                          // SystemCommandConfirming
    stateQuery: LiveSystemStateQuery())

// When the panel shows (off the keystroke path).
let availability = await SystemAvailability.capture(from: LiveSystemStateQuery())
let visible = SystemCommandCatalogue.standard.filtered(settings: settings, availability: availability)

// Per keystroke.
let hits = visible.search("reb")                     // [Restart (via "reboot")]

// On Return. `settings` is a required argument.
switch try await runner.run(hits[0].command, settings: settings) {
case .executed, .declined, .cancelled, .disabled, .unavailable: break
}

// Settings window.
settings.setEnabled(false, for: .restartDock)
try store.save(settings)
```

- `SystemCommand`: `id`, `title`, `aliases`, `searchTerms` (title + aliases, stored once at
  init: reading it is one retain, no allocation), `symbolName`, `isDestructive`,
  `confirmation` (non-nil means `needsConfirmation`), `requirement`, `action`,
  `execute(using:)`.
- `SystemCommandCatalogue`: `.standard`, `commands`, `command(id:)`, `search(_:limit:)`,
  `filtered(settings:availability:)`.
- `SystemControl`: one method, `perform(_ action: SystemAction) async throws`.
  `SystemAction` carries arguments (`.setMuted(true)`), so a fake records `[SystemAction]`.
- `SystemCommandRunner.run(_:settings:)` gates in this order: enabled in settings; task not
  already cancelled; requirement holds (asked fresh); not cancelled; confirmed; not
  cancelled; then the control. Any gate failing means the control is not called, and a run
  that is cancelled before it starts asks the user nothing and queries nothing.
- `SystemStateQuery` / `SystemAvailability`: the availability hook. Only Eject All Disks has
  a requirement (`.ejectableVolumeMounted`).
- `SystemCommandSettingsStore`: JSON at `<directory>/system-commands.json`,
  `{"disabled": ["system.restart-dock"], "version": 1}`. Atomic write, deterministic output.
  See "Settings file behaviour" below.
- `SystemMechanismPlan.plan(for:lockStrategy:)`: steps, rollback steps, expected permission
  prompts and a note per action. `MechanismSystemControl` runs a plan through a
  `SystemMechanismExecutor`.

### Safety rules, and the one way round them

- Which actions must confirm is a property of the action: `SystemAction.requiresConfirmation`
  is true for restart, shut down, log out, empty trash and eject; `isDestructive` for the
  first four. `SystemCommand.init` enforces it: a command that is flagged destructive, or
  whose action requires confirmation, always gets a confirmation (a generic "Title?" one if
  none was supplied), and `isDestructive` is forced on when the action is destructive. So
  a custom command cannot map a harmless-looking row to `.restart` and run unasked.
- `run` has no default for `settings`. Pass `.allEnabled` only if you mean it.
- `SystemCommand.execute(using:)` (required by the brief) skips every gate. It is the only
  public way to reach a `SystemControl` without the runner; the adapter should not call it.

### Settings file behaviour

| On disk | `load()` returns |
|---|---|
| No file, or no directory yet (the open itself reports "no such file") | defaults, no issue |
| Cannot be opened or read for any other reason: no permission on the file or its folder, a path component that is a file, a symlink loop, a directory or FIFO at the path | defaults, `.unreadable` (the real settings may still be there: do not overwrite silently) |
| Larger than 1 MB, measured on the file actually opened (so a symlink's target counts) | defaults, `.tooLarge`, not parsed |
| Not JSON, no integer `version`, `version` below 1, or a version-1 body of the wrong shape | defaults, `.malformed` |
| `version` above 1, whatever the rest looks like (the version is read before the body) | defaults, `.unsupportedVersion(n)` |
| Version 1 with some non-string elements in `disabled` | the valid ids, `.ignoredEntries(count:)` |

Unknown ids are preserved. If the settings path is a symlink, `save` rewrites the file it
points to and keeps the link (also through a chain of links, and through a dangling link
whose target folder exists). A looping link, or one pointing into a folder that does not
exist, is replaced by a regular file. Every failure except `.ignoredEntries` still falls
back to "everything enabled"; the five confirming commands keep their confirmation
regardless.

### Catalogue

| id | Title | Aliases | Symbol | Destructive | Confirms |
|---|---|---|---|---|---|
| `system.lock` | Lock Screen | lock, lockscreen | `lock` | | |
| `system.sleep` | Sleep | sleep mac | `moon.zzz` | | |
| `system.sleep-displays` | Sleep Displays | display sleep, turn off displays, screen off | `display` | | |
| `system.screen-saver` | Screen Saver | start screen saver, screensaver | `sparkles.tv` | | |
| `system.restart` | Restart | reboot, restart mac | `restart` | yes | yes |
| `system.shut-down` | Shut Down | power off, shutdown, turn off mac | `power` | yes | yes |
| `system.log-out` | Log Out | logout, sign out | `rectangle.portrait.and.arrow.right` | yes | yes |
| `system.empty-trash` | Empty Trash | empty bin | `trash` | yes | yes |
| `system.eject-all` | Eject All Disks | eject, unmount all disks | `eject` | | yes |
| `system.toggle-appearance` | Toggle Dark Mode | appearance, dark mode, light mode, toggle appearance | `circle.lefthalf.filled` | | |
| `system.mute` | Mute | mute sound, silence | `speaker.slash` | | |
| `system.unmute` | Unmute | unmute sound | `speaker.wave.2` | | |
| `system.show-desktop` | Show Desktop | desktop, hide all windows | `menubar.dock.rectangle` | | |
| `system.toggle-hidden-files` | Toggle Hidden Files in Finder | hidden files, show hidden files, hide hidden files | `eye` | | |
| `system.restart-finder` | Restart Finder | relaunch finder, finder restart | `arrow.clockwise` | | |
| `system.restart-dock` | Restart Dock | relaunch dock, dock restart | `dock.rectangle` | | |

Restart Finder and Restart Dock do not confirm, following the brief's list. Restart Finder
interrupts in-progress Finder copies, so it is a candidate for confirmation if you want it.

### Search and cost

`search` is a simple exact / prefix / word-prefix matcher over title and aliases
(case-, diacritic-, width-insensitive; a hyphen counts as a space in both the query and
the phrase, so "shut-down" works; no mid-word or subsequence matching). Order: tier, then
commands matched by their title before commands matched only by an alias, then catalogue
order. So "scr" gives Screen Saver before Sleep Displays (alias "screen off"), and "un"
gives Unmute before Eject All Disks (alias "unmount all disks"). The app's own subsequence
matcher can run over `searchTerms` instead. Per call `search` allocates one folded query
array and one result array; phrases are folded once at init.

Measured on this machine (Apple Silicon, 16 commands, `swift test -c release`; the debug
figures are from plain `swift test`):

| Operation | Release | Debug |
|---|---|---|
| `search`, mixed ASCII queries, per query | about 0.5 µs | about 18 µs |
| `search`, miss | about 0.4 µs | about 19 µs |
| `search`, non-ASCII query (Foundation folding) | about 1.3 µs | about 19 µs |
| `filtered(settings:availability:)` (per panel show) | about 6 µs | about 40 µs |

`SystemAvailability.capture` calls the state query and is not for the keystroke path.

## Real mechanisms: all UNVERIFIED

None of these has been run, on this or any machine, by this kit's author: not the scripts,
not `osascript`, not `killall` or `pmset`, not the IOKit call, not the unmount, not the
volume query. The mechanism names come from general knowledge of macOS and were checked
only as far as "the Swift compiles". Treat every row as a hypothesis to try by hand, one at
a time, before trusting it.

"AppleScript" below means `/usr/bin/osascript -e <source>` run as a child process.

| Command | Mechanism | Expected first-use prompt | Status |
|---|---|---|---|
| Lock Screen | `.keyboardShortcut`: AppleScript, System Events `keystroke "q" using {control down, command down}` (the system Lock Screen shortcut). `.privateLoginFramework`: private `SACLockScreenImmediate` via `dlsym`. No public lock API is known. | Shortcut route: Automation (System Events) and Accessibility. Private route: none expected. | UNVERIFIED |
| Sleep | IOKit `IOPMFindPowerManagement` + `IOPMSleepSystem` | None expected | UNVERIFIED |
| Restart | AppleScript `tell application "System Events" to restart` | Automation (System Events) | UNVERIFIED |
| Shut Down | AppleScript `tell application "System Events" to shut down` | Automation (System Events) | UNVERIFIED |
| Log Out | AppleScript `tell application "System Events" to log out` (macOS may add its own dialog) | Automation (System Events) | UNVERIFIED |
| Screen Saver | AppleScript `tell application "System Events" to start current screen saver` | Automation (System Events) | UNVERIFIED |
| Sleep Displays | `/usr/bin/pmset displaysleepnow` | None expected | UNVERIFIED |
| Empty Trash | AppleScript `tell application "Finder" to empty trash` (Finder may show its own warning) | Automation (Finder) | UNVERIFIED |
| Toggle Dark Mode | AppleScript, System Events `tell appearance preferences to set dark mode to not dark mode` | Automation (System Events) | UNVERIFIED |
| Eject All Disks | `FileManager.unmountVolume(at:options: [.allPartitionsAndEjectDisk, .withoutUI])` for each mounted, non-root volume whose `volumeIsEjectable` is true. A busy volume gives `LiveSystemError.ejectFailed(volumes:)`, no dialog. | None expected | UNVERIFIED |
| Mute / Unmute | AppleScript `set volume output muted true/false` (Standard Additions; addresses no other app) | None expected | UNVERIFIED |
| Show Desktop | Launch `/System/Applications/Mission Control.app/Contents/MacOS/Mission Control 1` (undocumented argument; path not checked) | None expected | UNVERIFIED |
| Toggle Hidden Files | CFPreferences flip of `AppleShowAllFiles` in `com.apple.finder`, then `/usr/bin/killall Finder`; if `killall` fails the flip is undone | None expected; needs an unsandboxed app | UNVERIFIED |
| Restart Finder | `/usr/bin/killall Finder` (launchd relaunches it) | None expected | UNVERIFIED |
| Restart Dock | `/usr/bin/killall Dock` (launchd relaunches it) | None expected | UNVERIFIED |
| Availability: ejectable volumes | `FileManager.mountedVolumeURLs` + `volumeIsEjectable`, the same function the eject step uses | None expected | UNVERIFIED |

**Changed on review, still unverified:**

- *AppleScript no longer runs on the main actor.* It used to be `NSAppleScript` on the main
  thread, which would have frozen the launcher whenever the target app was slow to answer
  (System Events launching, a permission prompt, Finder's own "empty the Trash?" warning).
  It is now a child `osascript` process: the caller suspends instead of blocking, and the
  step gives up after `LiveMechanismExecutor.scriptTimeout` (default 120 s, long because the
  clock runs while the user reads a prompt) with `LiveSystemError.timedOut`. `killall` and
  `pmset` have `processTimeout` (default 15 s). A timed-out step may already have taken
  effect: an Apple event that was delivered is not recalled. Task cancellation does not
  stop a step that has started, on purpose (the panel closing after Return must not kill the
  command). The cost is a process launch per script (tens of milliseconds, not measured),
  and that **whether the Automation and Accessibility prompts name the launcher or
  `osascript` is not known**: macOS normally attributes a child's Apple events to the app
  that launched it, but this has not been observed for this app.
- *Eject uses one source of truth.* The availability check and the eject action both go
  through `LiveMechanismExecutor.ejectableVolumeURLs()`, so the row is shown exactly when the
  action has something to do. It replaced Finder scripting (`eject (every disk whose
  ejectable is true)`), whose idea of "ejectable" could differ. Network shares are not
  ejectable in Foundation's sense and are left mounted.

**Open decision, Lock Screen.** `LiveSystemControl.make(lockStrategy:)` has no default, so
the app cannot ship the lock command without choosing. `.keyboardShortcut` (synthesised
Control-Command-Q) costs two prompts, one of them Accessibility, which SPEC section 13
holds for explicit say-so. `.privateLoginFramework` should cost no prompt but calls a
private function. Until the owner decides, the adapter can pass `.privateLoginFramework`
or leave `system.lock` disabled. The `CGSession -suspend` helper mentioned in older write-ups was not
used: as far as I know it switched to the login window (fast user switching) rather than
locking, and its menu-extra bundle is believed gone from current macOS (unverified).

Things the adapter needs to know:

- Automation prompts only appear if the app's Info.plist has `NSAppleEventsUsageDescription`
  (and, under hardened runtime, the Apple Events entitlement). A declined prompt surfaces as
  `LiveSystemError.appleScript(number: -1743, ...)` (`isAutomationDenied`), parsed from
  osascript's stderr.
- Nothing in `LiveMechanismExecutor` needs or touches the main actor.
- The "prompt expected" column is itself a prediction.

## What the tests verify

94 tests (Swift Testing) in two test targets, all with fakes, temporary directories or
harmless child processes:

- Catalogue: unique stable ids, one command per action, confirmation set is exactly restart /
  shut down / log out / empty trash / eject, lock and sleep do not confirm, no phrase shared
  by two commands, every phrase from the brief is an exact top hit.
- Search: ranking tiers, title-before-alias within a tier, hyphens as spaces, case /
  whitespace / diacritics / full-width, no mid-word matches, limit, empty and hostile queries
  (40 kB, emoji, NUL), filtering by settings and availability.
- Runner: each command sends exactly its action; a declined confirmation, a disabled command,
  an unavailable command and a cancelled task each make zero control calls; a task cancelled
  before the run, or during the volume query, shows no confirmation; lock and sleep never
  consult the confirmer; control errors propagate; the requirement is re-asked per run; a
  custom command mapped to any confirming action, or flagged destructive, still confirms.
- Settings: round trip, directory creation, deterministic bytes, 18 malformed inputs, invalid
  UTF-8, newer version with the same or a changed shape, non-string ids dropped while valid
  ones survive, oversized file (direct and behind a symlink), unreadable file, unreadable
  directory, path component that is a file, directory or FIFO at the path, save through a
  symlink / relative chain / dangling link / loop, save failure, unknown ids.
- Mechanism plans: exact script text and process arguments per action, permissions declared
  for every scripted app, steps run in order and stop at the first failure, a failed later
  step runs the rollback, a declined confirmation reaches no executor.
- System-target plumbing only: exit status, launch failure, stderr capture and its 64 kB
  cap, capture file removed, timeout returns promptly and stops the child, timeout/exit
  race never resumes twice, a wait started on the main actor leaves it free, osascript
  error text to `LiveSystemError` (11 shapes plus hostile input).
- Benchmarks: print timings; no thresholds.

Reviewer tests (`AdversarialReviewTests.swift`) are kept as regression tests with their
assertions unchanged.

## What is NOT verified

- Every real mechanism in the table above, and every predicted permission prompt, including
  which app the prompts name now that scripts run through `osascript`.
- That `osascript`, `killall`, `pmset` behave as assumed when launched from the app (only
  the launcher code around them is tested, with other binaries).
- `LiveSystemStateQuery` and `ejectableVolumeURLs()` (never called), and whether
  `volumeIsEjectable` covers what the user thinks of as "disks" (disk images, SD cards).
- `FileManager.unmountVolume` behaviour on a busy volume and with several partitions of one
  disk.
- SF Symbol names: checked for shape only, not against the symbol set (that needs AppKit).
  `restart`, `sparkles.tv`, `menubar.dock.rectangle` and `dock.rectangle` are the ones most
  worth checking in the SF Symbols app.
- The confirmation UI: the kit only defines the request and obeys the answer.
- Behaviour when Finder or System Events is not running, or with a remapped Lock Screen
  shortcut.
- The settings tests for unreadable files assume the tests do not run as root.
