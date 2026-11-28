# Monocle prototype

A throwaway AppKit prototype that answers the open front-end questions in
`../SPEC.md` section 9 with numbers from this Mac: which focus model, which
result-list implementation, whether Option-Space registers, and how far the
show and keystroke paths are from the section 3 targets. It launches apps and
nothing else. The numbers of the last run are in `results/SUMMARY.md` (generated;
the run before it is kept in `results/previous/`), the conclusions drawn from
them are in [Findings](#findings) below, and pictures of every theme are in
`snapshots/`.

## Build and run

```sh
cd proto
swift build -c release
"$(swift build -c release --show-bin-path)/MonoclePrototype"
```

It is a background agent: no Dock icon, no window until you press the hotkey.
A magnifying-glass item appears in the menu bar.

- **Show / hide:** Option-Space (or the status item's *Show Launcher*).
- **In the panel:** type to filter, Up/Down to move, Return or a click to open
  the app, Command-1 ... Command-0 to open a row directly, Escape to dismiss.
  Clicking elsewhere dismisses it too. Tab does nothing yet (it is reserved for
  the action list of SPEC 4).
- **Quit:** status item > *Quit Monocle Prototype*. From a terminal:
  `pkill -x MonoclePrototype`.

Only one copy runs at a time: a second one, in any mode except `--summarize`,
logs that and exits with status 4. (Two copies would both register the hotkey,
which the system accepts silently, and take the keyboard from each other.)

It registers no login item, asks for no permission (no Accessibility, no Input
Monitoring), and lists only `/Applications`, `/System/Applications`, their
`Utilities` folders and `~/Applications`. Bundles whose name starts with a dot
are left out.

## Switching options

| What | At run time (status item) | At launch |
|---|---|---|
| Theme | Theme submenu | `--theme "Claude Light"` (name or slug, e.g. `claude-light`) |
| Result list | Result List submenu | `--list table` / `swiftui` / `layers` |
| Focus model | Focus Model submenu | `--focus a` (non-activating) / `--focus b` (activating) |

Menu choices are remembered in the prototype's own preferences domain
(`dev.monocle.prototype`). Launch arguments override them for that run and are
not saved. Defaults: Claude Dark, `layers`, focus `a`.

**Hotkey.** Read from the same domain as a Carbon key code and modifier mask;
the default is Space (49) with Option (2048):

```sh
defaults write dev.monocle.prototype hotkeyKeyCode -int 49
defaults write dev.monocle.prototype hotkeyModifiers -int 2304   # Option-Command
defaults delete dev.monocle.prototype                             # back to defaults
```

Modifier values: Command 256, Shift 512, Option 2048, Control 4096 (add them).
A saved value that is not a key code from 0 to 127 with at least one of Command,
Option or Control is refused with a log line and Option-Space is used instead (a
bare or Shift-only key would be taken from every app). The `OSStatus` of
`RegisterEventHotKey` is logged to stderr at start. If the requested chord fails
to register, Option-Command-Space is tried and the log says so.

**Registered is not delivered.** `RegisterEventHotKey` returns 0 even when
another app already holds the same chord (two copies of this prototype both got
0 for Option-Space), so the status only says the chord was accepted. The status
menu's second line says whether a press has ever arrived
("Option-Space has not arrived yet: another app may hold it" until the first
one), and the first press is logged.

**Themes** are JSON files in `Themes/`; edit one or drop in a seventh and
relaunch. The folder is found next to or above the executable; `--themes-dir
DIR` overrides.

- A colour is `#RRGGBB` or `#RRGGBBAA`, or `system:<name>` for a system colour
  resolved under the theme's own appearance: `labelColor`,
  `secondaryLabelColor`, `tertiaryLabelColor`, `textColor`,
  `placeholderTextColor`, `controlAccentColor`,
  `selectedContentBackgroundColor`, `alternateSelectedControlTextColor`,
  `selectedTextBackgroundColor`, `selectedTextColor`, `separatorColor`,
  `windowBackgroundColor`. These follow the accent colour and contrast settings,
  and the panel re-resolves them when those change.
- A font is a family or PostScript name, or `System` followed by any of `Thin`,
  `Light`, `Medium`, `Semibold`, `Bold`, `Rounded`, `Mono`, `Serif`.
- `material` is absent for an opaque panel, one of `popover`, `menu`, `sidebar`,
  `hudWindow`, `underWindowBackground`, `headerView` for classic vibrancy
  (`NSVisualEffectView`), or `glass` for Liquid Glass (`NSGlassEffectView`).
  No shipped theme uses `glass`; to judge SPEC 9's "Material" question, change
  `"material"` in `system-dark.json` or `system-light.json` to `"glass"` and
  look. It loads and renders without error here; how it looks has not been seen.
- A file with a bad colour, an unknown material or a font that cannot be found
  still loads: each problem is logged with its key (`theme x.json: bad colour
  "notacolor" at window.background; using the fallback theme's #262624FF`) and
  the built-in fallback theme's value is used. A key the file lacks is filled
  from the fallback theme and logged, so a file written before a token was
  added keeps loading.

Shipped: Claude Dark, Claude Light, Claude Code (palettes and fonts taken from
the three Alfred themes), System Light and System Dark (the `popover` material
under a 20% tint, text and selection in system colours), and Monocle (ink and
brass, rounded system font).

## Measuring

```sh
./run_matrix.sh
```

builds, runs the self-test for the six focus x list combinations, writes
`results/selftest-<focus>-<list>.json` and `results/SUMMARY.md`, then renders
every theme with every list to `snapshots/` together with `CONTRAST.md`. The
reports of the run before are moved to `results/previous/` and `SUMMARY.md` ends
with a run-to-run table against them. It takes about 15 minutes.

While it runs the panel flashes on screen several hundred times per cell and
holds the keyboard whenever it is up. Keys pressed and clicks made on it
meanwhile are dropped and counted in the report (`foreign_input`); they do not
reach the app you are in. Start it and leave the Mac alone. A cell refuses to
start (exit 5) while the screen is locked or the display asleep, and is marked
void if that happens part-way.

Single runs:

```sh
MonoclePrototype --selftest out.json [--focus a|b] [--list table|swiftui|layers] [--theme NAME]
MonoclePrototype --snapshot DIR [--list ...]
MonoclePrototype --summarize results [--previous results/previous]   # rebuild SUMMARY.md from the JSON files
MonoclePrototype --metrics-out live.json  # normal run; writes interval stats when quit from the menu
MONOCLE_QUICK=1 MonoclePrototype --selftest out.json ...   # a tenth of the samples, to see that it runs
```

A normal run records the same intervals for your real key presses, starting
each keystroke at the key-down event's own timestamp; *Log Timing Summary* in
the status menu prints them to stderr. The intervals are also emitted as
`os_signpost` intervals (subsystem `dev.monocle.prototype`, category Points of
Interest: `HotkeyToFirstFrame`, `Keystroke`, `Engine`, `RowUpdate`,
`LayoutAndDisplay`, `SelectionMove`), so Instruments can line them up against
the window server.

### What the self-test does

1. Registers the hotkey, records the `OSStatus`, registers it a second time on
   the same object (must also be 0) and releases it, so a test run does not
   hold the live chord. Checks the saved-hotkey validation with injected values.
2. Waits for the icon bitmaps, then checks the engine against a plain
   dynamic-programming oracle for every query state in the typing script.
3. Shows and hides the panel by calling the function the Carbon hotkey handler
   calls: one cold show (reported on its own), 200 back to back (the next show
   8-20 ms after the hide), then 60 with 1.0-1.5 s of idle before each. Every
   show has the empty query's ten rows in place. Focus state is read after every
   show and hide.
4. Types a 40-step script (`s<saf<<<xc<<term<<<<ps<<e<re<<calc<endar`, `<` is
   backspace): one unrecorded warm-up pass, five passes at one step per display
   frame, then five passes with 100-150 ms of idle before every step (fixed-seed
   jitter, so every run follows the same schedule). Each step is an `NSEvent`
   key-down handed to the panel's `sendEvent`, the entry point AppKit uses for a
   real key press, so `keyDown`, key-binding interpretation, the input context
   and the field editor all run. The event is never posted to the system. If the
   warm-up shows that these events do not drive the field, the whole run types
   through the field editor's `insertText` instead and says so.
5. Moves the selection 200 times through the field editor's `doCommand(by:)`.
6. Checks that the list was really redrawn inside the timed interval: the list's
   layer tree is rendered to a bitmap straight after a typed update returns and
   again three frames later, and the two must be identical; the same for a show
   that follows a query reset made while the panel was hidden.
7. Records memory (right after the run and again after three idle seconds).
8. With nothing recorded: Tab and Shift-Tab leave the query alone; Command-digit
   works with Caps Lock on and from the numeric keypad; every list and both
   focus models are swapped in the way the status-item submenus do; focus (b)'s
   two failure modes are provoked (see Findings, question 2).
9. Writes the JSON and exits: 0 if every check passed, 1 if not. A watchdog
   exits with status 3 after 480 s.

### What each interval means

All intervals are milliseconds on the mach absolute clock; percentiles are
nearest-rank. A name starting `burst.` is the same interval from a back-to-back
phase; without it, from the paced phase (or from a normal run).

| Interval | From | To |
|---|---|---|
| `show.handler_to_ordered_front` | entry of the hotkey handler | `orderFront` / `makeKey` / first responder set, all returned |
| `show.handler_to_ca_flush` | same | `CATransaction.flush()` returned: the panel's layer tree has been handed to the render server. **The last point the process can see** |
| `show.handler_to_first_frame_callback` | same | the next display-link callback of the panel's view. When the app was next asked for a frame, not when anything appeared |
| `show.handler_to_app_active` | same | `didBecomeActive` notification (focus `b`, only when the activation was granted) |
| `hide.total` | entry of hide | `orderOut` and the hand-back request returned |
| `hide.to_previous_app_frontmost` | same | the workspace reports another app activated (focus `b`) |
| `key.input_to_ca_flush` | the key-down: the event's timestamp for a real press, the moment the event is handed to the panel in the self-test | explicit transaction committed and `CATransaction.flush()` returned. **The SPEC 3 row 2 figure** |
| `key.event_to_dispatch` | the key-down event's timestamp | the panel's `sendEvent`. Window-server and event-queue time; only meaningful for real presses |
| `key.dispatch_to_text_change`, `key.input_to_text_change` | `sendEvent` (or the key-down) | text-change notification: AppKit's key handling and text system |
| `key.engine` (and `.len0/1/2/3plus`) | text-change notification | match + score + top-10 done |
| `key.row_update` | engine done | the list implementation's `update` returned |
| `key.layout_display` | rows updated | `layoutSubtreeIfNeeded` + `displayIfNeeded` returned |
| `key.to_display_done`, `key.to_ca_flush` | text-change notification | display done; transaction committed and flushed |
| `key.to_ca_completion` | text-change notification | the transaction's completion block ran |
| `select.*` | entry of the selection change | as for `key.*` |
| `hotkey.event_to_handler` | the hotkey event's system timestamp | handler entry. Real presses only, so normal runs only |

**Compare the three lists on `key.input_to_ca_flush`.** Layer-backed AppKit
views and SwiftUI do part of their drawing during the Core Animation commit, so
`key.layout_display` flatters them; the custom-layer list draws its rows before
that point.

Memory: `resident_*` is RSS, which counts shared framework pages; `footprint_*`
is the physical footprint (Activity Monitor's Memory column) and is the number
to hold against the 60 MB target.

### What these numbers cannot see

- **Anything after the commit.** Timings stop when the process has handed its
  layer tree to the render server. Window-server compositing, the display
  pipeline and scan-out add at least one frame (8.33 ms here) and are invisible
  from inside the process. SPEC 3 row 1 ("panel visible") and row 3
  (keystroke to pixels) need a camera or Instruments against the signposts.
- **The file corpus.** The engine runs over the app names only (192 here), so
  its column is not a check of the SPEC 12 engine budget, which is about the
  roughly 56,000-name file corpus.
- **The journey to the handler.** The self-test calls the hotkey handler's
  target directly and hands key events straight to the panel. Keyboard, HID,
  window-server and event-queue time before that is in no self-test number.
  Normal runs record the last part of it (`hotkey.event_to_handler`,
  `key.event_to_dispatch`).
- **Long idle.** The paced phases idle for 0.1 s (typing) and 1-1.5 s (show).
  Real use has minutes between shows; that is not tested.

FINDINGS_PLACEHOLDER

## Layout of the code

| File | Contents |
|---|---|
| `Engine.swift` | Flat arena, bitmap prefilter, best-alignment scorer, top-10 heap, ported from `bench/swift` (K is 10, greedy variant dropped), plus the plain-DP oracle |
| `AppIndex.swift` | App folder scan; background icon pre-rendering to row-size bitmaps |
| `Theme.swift` | Theme file format, colour tokens, validation, WCAG contrast, shared row geometry and baselines |
| `Hotkey.swift` | Carbon registration with status reporting, fallback, re-registration and saved-value validation |
| `Launcher.swift` | The two panels, search field, show/hide, focus (b) safeguards, keystroke pipeline, all timing probes |
| `ResultLists.swift` | The `ResultList` protocol and its three implementations |
| `SelfTest.swift` | Self-test and snapshot drivers |
| `Summary.swift` | `SUMMARY.md` generator |
| `Support.swift`, `App.swift`, `main.swift` | Options, preferences, metrics recorder, single-instance guard, status item, start-up |
