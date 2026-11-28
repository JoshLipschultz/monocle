# ActionsKit

The catalogue of contextual actions Monocle shows when Tab is pressed on a
selected item (object, then action), and the rule for what Return does.

It is a model plus executors behind protocols. The core target imports
Foundation only and performs no side effect itself: opening, revealing,
quitting, the pasteboard, the Trash, Quick Look, the terminal, the Claude Code
hand-off and the confirmation prompt are all injected.

## Targets

| Target | Imports | Contents | Tested |
|---|---|---|---|
| `ActionsKit` | Foundation | model, registry, built-in catalogue, runner | yes, with fakes |
| `ActionsKitAppKit` | AppKit | real executors (`SystemWorkspace`, `SystemPasteboard`, `SystemFileOps`, `SystemTerminal`, `SystemOpenWithProvider`) | compiled only, never run (the rule that picks which running app to quit lives in the core target and is tested there) |

## API

- `ItemKind`, `ActionID`: open-ended string identifiers. Built-in kinds are `.app`, `.file`, `.folder`.
- `ItemContext`: `kind`, `url`, `isRunning`, `isPackage`, `exists`, `isWritable`, plus `bundleIdentifier` and `processIdentifier` for apps. `ItemContext.probe(url:)` fills it from the disk, afresh on every call (see "probe" below; once per Tab press). `ItemContext.readBundleIdentifier(ofBundleAt:)` reads `CFBundleIdentifier` from a bundle's `Info.plist` without caching.
- `Action`: `id`, `title`, `subtitle`, `symbolName`, `keyHint`, `flags` (`destructive`, `needsConfirmation`, `changesSelection`, `keepsPanelOpen`), `keywords`, `searchStrings` (title then keywords, built once), `requires` (optional services), `isAvailable(for:)`, `confirmationRequest(for:)`. Passing a `confirmation:` builder adds `needsConfirmation` to the flags. There is no public way to run an action's body except `ActionRunner.run`.
- `ActionRegistry`: a value type. `standard()` gives the built-in catalogue; `register(_:for:)`, `unregister(_:for:)` and `setDefaultRule(_:for:)` extend it; `defaultAction(for:capabilities:)` and `actions(for:capabilities:usage:)` read it.
- `ActionRunner.run(_:on:in:)`: the one way to execute. Checks availability, then capabilities, then asks for confirmation if needed, then runs the body.
- `ActionEnvironment`: the injected `WorkspaceActing`, `PasteboardWriting`, `FileOperating`, `Confirming`, the optional `QuickLookPreviewing`, `TerminalOpening`, `OpenWithProviding`, `ClaudeCodeHandingOff`, and `additionalCapabilities` for services owned by other modules.
- `ActionCapabilities`: `.quickLook`, `.terminal`, `.openWith`, `.claudeCode` (`.builtIn`), `.custom(n)` for an extension's own service, `.all` (every bit: the default when listing without an environment).
- `AppTarget.resolve(among:)` with `RunningAppCandidate` and `RunningAppResolution`: the pure rule a workspace executor uses to pick the process to quit, hide or force quit.
- `UsageScoring`: the injected usage score used for ordering.
- `ActionOutcome`: `.completed`, `.cancelled`, `.browseInto(URL)`, `.chooseApplication(candidates:target:)`.
- `ActionError`: `.unavailable(id)`, `.missingCapability(id)`.

```swift
import ActionsKit

var registry = ActionRegistry.standard()          // once, at launch
registry.register(myClipboardActions, for: "clipboard")   // e.g. requires: .custom(0)
registry.setDefaultRule(["paste"], for: "clipboard")

let environment = ActionEnvironment(
    workspace: workspace, pasteboard: pasteboard, fileOps: fileOps, confirm: prompt,
    quickLook: quickLook, terminal: terminal, openWith: openWith, claudeCode: nil,
    additionalCapabilities: .custom(0))            // the clipboard module's store is present

// Tab pressed on a result:
// Running state and the pid come from the host; for an app, probe reads the
// bundle identifier from Info.plist unless one is passed in.
let context = ItemContext.probe(url: item.url, isRunning: item.isRunning,
                                bundleIdentifier: item.bundleIdentifier,   // nil is fine
                                processIdentifier: item.pid)
let list = registry.actions(for: context, capabilities: environment.capabilities, usage: usage)
// Filter `list` with the host matcher over each action's `searchStrings`.

// Return in the result list:
if let action = registry.defaultAction(for: context, capabilities: environment.capabilities) {
    switch try await ActionRunner.run(action, on: context, in: environment) {
    case .completed, .cancelled: break
    case .browseInto(let folder): showContents(of: folder)
    case .chooseApplication(let apps, _): showActionList(StandardActions.openWithChoices(apps))
    }
}
```

## Built-in catalogue

Ids are stable and safe to persist. Order shown is registration order, which
is the list order when there is no usage data.

**File:** `open`, `reveal` (Show in Finder), `openWith`, `quickLook`, `copyPath`, `copyFile` (Copy), `copyName`, `getInfo`, `trash`.

**Folder:** `open`, `browseInto`, `reveal`, `openWith`, `quickLook`, `openInTerminal`, `claudeCodeSession`, `copyPath`, `copyFile`, `copyName`, `getInfo`, `trash`.

**App:** `open`, `reveal`, `hide`, `getInfo` (titled Show Info), `copyBundleIdentifier`, `copyPath`, `quit`, `forceQuit`.

Availability:

| Action | Listed when |
|---|---|
| open, reveal, openWith, quickLook, copyFile, getInfo, openInTerminal, claudeCodeSession | `exists` |
| copyPath, copyName | always (the strings are valid even if the item has gone) |
| trash | `exists && isWritable` |
| browseInto | `exists && !isPackage` |
| quit, hide, forceQuit | `isRunning` |
| copyBundleIdentifier | a non-empty `bundleIdentifier` |

`quickLook`, `openWith`, `openInTerminal` and `claudeCodeSession` are also
hidden when the environment does not provide their service.

Flags: `trash` is destructive, needs confirmation and changes the selection;
`forceQuit` is destructive and needs confirmation; `quit` is destructive only
(fixed tail of the list, no prompt); `browseInto` changes the selection and
keeps the panel open; `quickLook` and `openWith` keep the panel open.

Key hints: Open ↩, Show in Finder ⌘↩, Open With ⌘O, Quick Look ⌘Y, Copy Path
⌥⌘C, Copy ⇧⌘C, Copy Name ⌃⌘C, Get Info ⌘I, Move to Trash ⌃⌘⌫, Browse Into ⌘],
Open in Terminal ⌃⌘T, Claude Code ⌃⌘K, Quit ⌥⌘Q, Force Quit ⌃⌥⌘Q, Hide ⌃⌘H,
Copy Bundle Identifier ⌃⌘B. None is an arrow with or without ⌘, ⌥ or ⇧, since
those move the caret in the search field.

## probe

`ItemContext.probe(url:kind:isRunning:bundleIdentifier:processIdentifier:)`:

- Reads the disk on every call (`lstat`/`stat` and an uncached package-flag read), so probing a `URL` the host has kept gives the current answer: a deleted item is missing, a file replaced by a folder is a folder.
- Only file URLs are looked up. Any other URL gives `exists == false`, `isWritable == false`.
- A symbolic link is classified by its target (link to a folder is `.folder`, link to an app is `.app`), while `url` stays the link, so Trash and Copy act on the link. A dangling or looping link is missing.
- `isWritable` is `FileManager.isDeletableFile` and not locked (user- or system-immutable flag), judged on the item itself.
- For kind `.app`, a `bundleIdentifier` that is not passed in is read from `Contents/Info.plist`; a missing or malformed plist gives nil.
- Cost, measured in a debug build on this machine: about 12 µs for a file, 35 µs for an app bundle with the identifier passed in, 55 µs when it is read from `Info.plist`.

## Rules

- **Return:** each kind has a default rule, a list of ids in order of preference. The first that is registered, available and supported is the default. For the built-in kinds the rule is `[open]`; a missing item has no default.
- **Tab list order:** the default action first; then non-destructive actions by falling usage score, ties in registration order; then destructive actions (`quit`, `forceQuit`, `trash`) in registration order, whatever their usage. A NaN score counts as 0.
- **Confirmation:** `trash` and `forceQuit` ask through `Confirming`. If the answer is no, `run` returns `.cancelled` and no executor is called. `quit` is "destructive-lite": flagged destructive, so usage can never lift it out of the tail of the list, but it does not ask, since the app can prompt for unsaved work itself. An action created with a `confirmation:` builder always asks, whether or not its flags said so.
- **Capabilities:** an action is listed and runnable only if `environment.capabilities` covers its `requires`. The four built-in bits are present exactly when the matching service was injected; `additionalCapabilities` cannot fake them. Another module declares its own service with `ActionCapabilities.custom(n)` and the host announces it in `additionalCapabilities`.
- **Which running app:** `AppTarget.resolve(among:)` trusts a process id only if that process is still the same bundle, matches the bundle URL before the bundle identifier, falls back to the identifier only when exactly one process has it, and answers `.ambiguous` instead of guessing.
- **Duplicate ids:** registering an id that already exists for a kind replaces that action in the same position and returns `true`. The same id under different kinds is independent.
- **Open With…** is two steps: the action returns the provider's candidates; `StandardActions.openWithChoices` turns them into a second list (default handler first; one row per application, de-duplicated on the standardized path the id `openWith:<path>` is built from) whose actions call `workspace.open(item, withApplicationAt:)`.
- **Claude Code:** the kit only calls the injected `ClaudeCodeHandingOff.startSession(in:)`. It contains no URL scheme and builds no URL.

## Cost

`probe` costs are listed above. Nothing in this kit runs per keystroke except the host's own matching over
`searchStrings`, which are precomputed arrays (no allocation to read).
`actions(for:capabilities:usage:)` runs once per Tab press: one pass over at
most a dozen actions, one usage lookup each, one small sort and two array
allocations. Measured on this machine at about 7.4 µs per list in a debug
build and about 1.2 µs in a release build (`testListBuildingBenchmark` prints
the figure; it asserts no threshold).

## Verified by tests

106 tests, all against fakes that record calls; the only disk access is
`ItemContext.probe` and `readBundleIdentifier` inside fresh temporary
directories (plain files, folders, symbolic links, a lock flag set and
cleared; no Trash).

- Availability for each kind across every combination of the context flags, and exact list contents for the common contexts.
- Optional services: actions hidden and `missingCapability` thrown when a service is absent, with no calls made. Extension capabilities: hidden and refused when the environment lacks them, listed and run when it announces them; built-in bits cannot be faked.
- Ordering: default first, usage in the middle, destructive last, ties, NaN and infinite scores, per-kind scores, no default; Quit and Force Quit stay in the tail whatever their usage.
- Confirmation: declined runs nothing; accepted asks once and then calls the executor; exact prompt text; the generic prompt for extension actions; a builder without the flag still asks; Quit never asks.
- Every built-in action calls the right executor with the exact arguments, and executor errors propagate.
- Unavailable actions throw before any prompt or call.
- Registry: new kinds, extending a built-in kind, replace in place, unregister, default-rule fall-through, value semantics.
- Metadata: required search terms, unique ids, titles and key hints per kind, hints clear of launcher keys, text-editing keys and caret-movement keys.
- Open With candidates, ordering, de-duplication (including the same app with and without a trailing slash or with `..` in the path) and execution.
- `probe`: file, folder, `.app` directory, non-app package, missing item, explicit kind, item in a read-only folder, locked file (and unlocked again), probing the same URL after the item was deleted, created or changed type (on and off the main thread), symbolic links to a folder, a file and an app, dangling and looping links, non-file URLs, bundle identifier read, re-read after a change, explicit identifier winning, malformed and odd `Info.plist` files.
- `AppTarget.resolve(among:)`: valid pid, recycled pid, pid belonging to another copy with the same identifier, URL before identifier, several instances, identifier fallback only when unique, processes without a bundle URL, nothing running.

`AdversarialReviewTests.swift` holds the reviewer's 14 tests unchanged apart
from its header comment; all pass.

## Not verified

- **Everything in `ActionsKitAppKit`.** It compiles under Swift 6 strict concurrency and has never been run: opening and revealing through `NSWorkspace`, quit, hide and force quit through `NSRunningApplication`, the general pasteboard, the real Trash, opening Terminal at a folder, and the Launch Services list of apps. The rule for choosing the process is tested; the glue that feeds it `NSWorkspace.runningApplications` (with symbolic links resolved on both sides) and acts on the answer is not.
- **`SystemWorkspace.showInfo`** runs `/usr/bin/osascript` as a child process, off the main actor, to send the Finder an "open information window" Apple event, with the path passed as a script argument. Only the argument passing was checked (with a script that returns its argument and talks to no application). Whether the Finder accepts the event on macOS 27.2, how the Automation consent prompt is attributed to the host, and that the panel stays responsive while it waits are untested. It needs `NSAppleEventsUsageDescription` in the host and cannot work from a sandboxed host.
- **`SystemOpenWithProvider`** now reads names and bundle identifiers off the main actor; never run.
- **`SystemTerminal`** assumes that opening a folder with Terminal.app gives a new window at that folder; untested here.
- **Quick Look, the confirmation prompt and the Claude Code hand-off** have no real implementation in this package; the host supplies them.
- **Key hints** are suggestions. They were checked against a list of reserved keys, not against a real key-handling loop or the system's own shortcuts. ⌘↩ (Show in Finder) is also the entry key of the Ask-mode concept in SPEC section 15; if that is built, one of the two has to move.
- **SF Symbol names** were not checked against the symbol set on this machine.
- **`probe` on real application bundles and other package types** was exercised only on directories made in a temporary folder (`Fake.app` with a hand-written `Info.plist`, an empty `.bundle`), never on an installed app, a `.photoslibrary`, an iOS-style wrapped bundle or a translocated app.
- **A locked file failing to move to the Trash** is inferred from a rename inside the temporary directory failing; no Trash operation was performed.
- **Locked or append-only parent folders, ACLs and SIP-protected items** are judged only by `FileManager.isDeletableFile`; `isWritable` may still be true for an item the Trash move then refuses. The executor's error propagates in that case.
- **Non-file kinds** still need a `URL` in `ItemContext` (it has no other payload); an extension kind passes its own scheme and gets `exists == false` from `probe`, or builds the context by hand.
