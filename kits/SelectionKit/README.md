# SelectionKit

The pieces behind Instant Send (SPEC §20): select something, then **press and hold** the
Monocle hotkey, and the panel opens with that item ready to act on. A short tap still opens
the launcher as usual.

The kit has two targets, in the same house style as RunningAppsKit and SystemCommandsKit:

| Target | Imports | Contents |
|---|---|---|
| `SelectionKit` | Foundation, os | `HoldDetector`, the selection model, the `SelectionSource` / `PermissionChecking` / `FrontmostAppProviding` protocols, `SelectionCoordinator` (strategy, deadline, privacy rules), pure Apple Event and AXError mappings |
| `SelectionKitSystem` | AppKit, ApplicationServices, CoreServices | `FinderSelectionReader` (Apple Event), `AccessibilityTextReader` (AX), `SystemPermissions`, `WorkspaceFrontmostAppReader`, `SelectionCoordinator.system()` |

**Nothing in `SelectionKitSystem` has ever been executed.** It compiles under Swift 6 strict
concurrency. The test target does not link it, so no test can send an Apple Event, query
Accessibility or read another app's selection.

## API

### Hold detection

```swift
@MainActor final class HoldDetector {
    init(configuration: HoldConfiguration = .init(),        // threshold 0.30 s
         clock: any HoldClock = SystemUptimeClock(),
         scheduler: any HoldScheduler = MainQueueHoldScheduler(),
         onEvent: (@MainActor (HoldEvent) -> Void)? = nil)
    @discardableResult func pressed(at: TimeInterval? = nil) -> [HoldEvent]   // kEventHotKeyPressed
    @discardableResult func released(at: TimeInterval? = nil) -> [HoldEvent]  // kEventHotKeyReleased
    @discardableResult func reset() -> [HoldEvent]           // panel closed; key may still be down
    @discardableResult func forgetKeyState() -> [HoldEvent]  // hotkey unregistered: reset + go idle
    var isHolding: Bool { get }
    var isKeyDown: Bool { get }
    var isSuppressed: Bool { get }                           // after reset(), until the release
}

enum HoldEvent { case tap(duration:), holdBegan(HoldToken), holdEnded(HoldToken, duration:, end: HoldEnd) }
enum HoldEnd   { case released, reset, lostRelease, retracted }
struct HoldToken { let id: UInt64; let pressedAt, recognisedAt: TimeInterval
                   var isRevoked: Bool { get }; var isConsumed: Bool { get } }
```

The rules:

- **Tap:** reported inside `released`, synchronously, with no added delay. The tap path costs
  the same as having no hold detection at all, apart from one cancelled timer (§20, "adds
  nothing to a normal tap's show latency").
- **Hold:** reported as soon as the threshold passes while the key is still down, so the panel
  can appear without waiting for the release. The timer is set for
  `threshold - (now - pressTime)`, so delivery lag does not postpone it. When the timer
  fires, the clock is checked again: a timer that fires early is set again for the time
  left, and one that fires up to 0.5 ms early still counts.
- **A hold is never decided inside `pressed`.** This holds even when the press arrives after
  the threshold. A late press is set up with a zero-delay timer, so a release already queued
  behind it (the main thread stalled during a quick tap) is seen first, and the press stays a
  tap.
- **A late timer never turns a queued tap into a hold.** If the main thread stalls, the
  threshold timer and a release stamped before the threshold can both be ready.
  - A timer that runs more than 10 ms late does not report the hold at once. It re-posts
    itself once with zero delay, so a release already queued has a chance to run first and
    the press stays a tap. This is best effort: the order of the main dispatch queue against
    queued Carbon events is not guaranteed (unverified).
  - The guarantee is retraction. If the release still arrives after `.holdBegan` but is
    stamped before `pressedAt + threshold`, the hold ends with
    `.holdEnded(token, duration: <real, sub-threshold>, end: .retracted)` and the token is
    revoked. The coordinator then reads nothing, or drops an answer already on its way. The
    host undoes the hold UI and treats the press as a tap.
  - Only a plausible release stamp can retract: finite, not before the press, and within
    1 s of the clock. Any other stamp (another timebase, say) falls back to the clock and
    ends the hold with `.released`. So a stall longer than 1 s is never retracted.
  - So a `.holdEnded(.released)` always has `duration >= threshold`. The random test checks
    this.
- **Exactly the threshold counts as a hold.** If the release arrives at or past the threshold
  before the timer has run (a busy main thread), `released` returns `[.holdBegan, .holdEnded]`.
  It never returns a tap in that case.
- **One result per press:** either `.tap` or `.holdBegan`. Every `.holdBegan` is followed by
  exactly one `.holdEnded` with the same token. Every end other than `.released` revokes the
  token. A 20,000-step random test checks all of this.
- **Key repeat:** a press while the key is already down is ignored, and the timer is left
  alone. This applies before and after the threshold.
- **Lost release:** if a press arrives more than `lostReleaseGap` after the previous press
  event (default 2.5 s, longer than the slowest "Delay until repeat") with no release in
  between, the release is assumed lost. The detector reports `.holdEnded(.lostRelease)` and
  starts a new press. That 2.5 s should exceed the slowest repeat delay, but it has not been
  measured.
- **`reset()` with the key still down** (Escape during a hold, the panel closes) ends the hold
  with `.reset`, revokes its token, and enters a *suppressed* state. In that state, repeat
  presses of the same physical press are swallowed. The release reports nothing (no tap) and
  returns to idle. A press more than `lostReleaseGap` after the previous one is a new press,
  which is how a lost release is recovered. Trade-off: a genuinely new press within 2.5 s of a
  reset press whose release was lost is swallowed, because it cannot be told apart from
  repeat. `forgetKeyState()` resets and goes straight to idle; use it when the hotkey is
  unregistered.
- **Stray events:** a release without a press, or a second release, is ignored. Each press has
  a generation, so a timer left over from an earlier press can never report a hold for a
  later one.
- **Timestamps:** these use the clock's timebase. A timestamp that is NaN or infinite, more
  than 1 s in the future, or more than 1 s in the past is replaced by `clock.now`. A release
  earlier than its press gives duration 0, and a release in the future is clamped to now.
- **Threshold:** clamped to 0.05–5 s, and NaN falls back to 0.30. A zero threshold would make
  every press a hold and kill the tap.

### Selection model

```swift
struct SourceApp { var bundleID: String?; var name: String; var pid: Int32? }
enum SelectedItem { case files([URL]), text(String), none
    var normalized: SelectedItem      // .files([]) / blank text -> .none, non-file URLs and duplicates dropped
    func displayTitle(maximumLength: Int = 40) -> String   // "Report.pdf", "Safari", "3 items", first words…
    var symbolName: String            // folder, app, doc.richtext, photo, film, music.note, doc.zipper, doc.text, doc, doc.on.doc, text.quote, questionmark.square.dashed
}
```

### Reading

```swift
protocol SelectionSource: Sendable { func readSelection(_ request: SelectionRequest) async -> SelectionReadResult }
enum SelectionReadResult { case files([URL]), text(String), nothingSelected, permissionNeeded(PermissionStatus), failed(SelectionReadError) }

final class SelectionCoordinator: Sendable {
    init(finderReader:, textReader:, configuration: SelectionConfiguration = .init(), clock:, sleeper:)
    func readSelection(for hold: HoldToken, frontmost: SourceApp?, settings: SelectionSettings) async -> SelectionOutcome
}
struct SelectionOutcome { var item: SelectedItem; var source: SourceApp?; var status: SelectionStatus; var wasTruncated: Bool
                          var displayTitle: String; var symbolName: String }
enum SelectionStatus { case read, nothingSelected, skipped(SelectionSkipReason), permissionNeeded(SelectionPermission, PermissionStatus),
                       timedOut, cancelled, failed(SelectionReadError), tokenRejected }

protocol PermissionChecking { func status(of: SelectionPermission) async -> PermissionStatus   // never prompts
                              func request(_: SelectionPermission) async -> PermissionStatus }  // may prompt
enum PermissionStatus { case granted, denied, notDetermined, notGranted, unknown }
```

The coordinator chooses a strategy with a pure function, `SelectionStrategy.choose`. Bundle
ids are compared without regard to case.

1. If no app is frontmost, it reads nothing (`.skipped(.noFrontmostApp)`).
2. If the launcher itself is frontmost (`launcherBundleID`), it reads nothing.
3. If Finder (`com.apple.finder`) is frontmost, it uses the Finder reader. Text reading does
   not need to be on.
4. If the app is on the exclusion list (Keychain Access, Passwords, 1Password, Bitwarden,
   Enpass, LastPass, KeePassXC by default), it reads nothing.
5. For any other app, it uses the Accessibility text reader, but only when
   `settings.textFromOtherAppsEnabled` is on. Otherwise it returns
   `.skipped(.textReadingDisabled)`.

**Deadline.** The default is 250 ms. The reader races a sleeper, and the coordinator returns on
whichever finishes first. It does **not** wait for the loser. A task group would wait, and the
real readers block in calls that ignore cancellation. A late answer is dropped. If the caller's
task is cancelled (the panel was dismissed), the call returns `.cancelled` at once. Readers
bound their own system call by `systemCallTimeout` (default 1 s, never shorter than the
deadline). That way Finder is not cut off mid-reply, but nobody waits for it either.

**Never on the keystroke path.** The host shows the panel first, then awaits the coordinator in
a `Task`.

### Privacy rules, enforced in code

- **Reads happen only for a live hold.** `readSelection` requires a `HoldToken`, and only
  `HoldDetector` can create one, because the initialiser is internal. Copies of a token share
  one lock-protected state.
  - A token works once, across every coordinator in the process.
  - The detector revokes a token when its hold ends by `.reset` (the panel closed),
    `.lostRelease` or `.retracted`. A plain `.released` does not revoke, because the panel
    stays up after the key is let go.
  - The coordinator also refuses a token that is revoked, older than one this coordinator has
    already used, older than `tokenLifetime` (5 s), or from the future.
  - Each refusal gives `.tokenRejected`, and no reader is called. If the token is revoked
    while the reader runs, the answer is dropped and the call returns `.cancelled`. `SelectionRequest` has an internal initialiser, so only the coordinator
  can drive a reader: a host cannot call `FinderSelectionReader` without a hold.
- **No late reads.** When the coordinator stops waiting, it marks the request abandoned
  (`isAbandoned`), whether the read timed out, was cancelled or answered normally. Both real
  readers queue work on a serial queue, and a blocked send or a consent prompt can hold that
  queue up. So each reader checks the flag when its work starts. A stale request returns
  without touching Finder or Accessibility.
- **No caching.** The coordinator stores no selection: its only state is the id of the last
  token it used, and a token's state is two flags. Every hold asks the reader again. A reader that answers after the deadline is
  discarded, and an empty selection never falls back to the previous one. The kit keeps no
  outcome, so the host has to drop it when the panel closes (§20).
- **Truncation.** Text is cut to `maximumTextLength` characters (default 2,000).
  - The cut counts grapheme clusters, so an emoji is never split.
  - Text that fits is kept exactly. Text that is too long has its leading whitespace dropped
    before the cut, so a cut can never keep only blanks: a `.read` item is never blank.
  - Files are capped at `maximumFileCount` (default 1,000). `wasTruncated` reports either
    cut.
- **Limits are always in range.** Every `SelectionConfiguration` limit is clamped in `init`
  and again on every later assignment to its `public var`. The coordinator re-clamps when it
  is created.
  - `deadline`: 1 ms to 10 s.
  - `systemCallTimeout`: never below the deadline, at most 30 s.
  - `tokenLifetime`: 0.05 to 60 s.
  - Text and file limits: 1 to 1,000,000.
  - NaN, a value of zero or less, and `Int.max` cannot reach a reader.
  - The readers' "cap + 1" arithmetic is also overflow-safe.
- **Secure text fields are never read.** The Accessibility reader checks for subrole
  `AXSecureTextField`, and it fails closed: if the subrole cannot be read for any reason
  other than "this element has none" (`attributeUnsupported`, `noValue`), the element counts
  as secure. The decision is `AccessibilityErrorMapping.subroleErrorMeansSecure`, which is
  unit-tested. Password managers are never read either (the exclusion list).

## The app's flow

```swift
import SelectionKit
import SelectionKitSystem

@MainActor final class InstantSend {
    let coordinator = SelectionCoordinator.system()      // launcherBundleID = Bundle.main.bundleIdentifier
    let frontmost = WorkspaceFrontmostAppReader()
    var readTask: Task<Void, Never>?
    lazy var detector = HoldDetector { [weak self] event in self?.handle(event) }

    // Carbon handler (main thread):
    //   kEventHotKeyPressed  -> MainActor.assumeIsolated { detector.pressed(at: GetEventTime(event)) }
    //   kEventHotKeyReleased -> MainActor.assumeIsolated { detector.released(at: GetEventTime(event)) }

    func handle(_ event: HoldEvent) {
        switch event {
        case .tap:
            panel.showLauncher()                                    // unchanged tap path
        case .holdBegan(let token):
            let app = frontmost.frontmostApp()                      // BEFORE the panel can take focus
            panel.showInstantSendPending(source: app)               // panel up within §3 row 1
            readTask = Task {
                let outcome = await coordinator.readSelection(
                    for: token, frontmost: app,
                    settings: .init(textFromOtherAppsEnabled: settings.selectedTextEnabled))
                switch outcome.status {
                case .read:
                    panel.enterInstantSend(item: outcome.item,      // header: icon + outcome.displayTitle + "send" badge
                                           title: outcome.displayTitle, symbol: outcome.symbolName)
                case .permissionNeeded(let permission, let status):
                    panel.showPermissionExplainer(permission, status) // "Allow…" -> SystemPermissions().request(permission);
                                                                    // tokens are single-use, so the explainer then asks the
                                                                    // user to hold the shortcut again
                default:
                    panel.showLauncher()                            // nothing selected / timed out / skipped: normal launcher
                }
            }
        case .holdEnded(_, _, .retracted):
            readTask?.cancel(); readTask = nil                      // the "hold" was a stalled tap: token is revoked,
            panel.showLauncher()                                    // nothing is read; behave as for .tap
        case .holdEnded:
            break                                                   // the panel stays; release means nothing here
        }
    }

    func panelDidClose() {
        readTask?.cancel(); readTask = nil
        detector.reset()                                            // revokes the token; repeats of a key still
                                                                    // held are swallowed until its release
        panel.dropInstantSendItem()                                 // never keep the selection (§20)
    }
}
```

## Permission matrix

| What | Permission | Info.plist / entitlement | When the prompt appears | Status without a prompt | If denied |
|---|---|---|---|---|---|
| Finder selection (`FinderSelectionReader`) | Automation → Finder | **`NSAppleEventsUsageDescription`**. This is required: without it, the send is reported to fail at once with -1743 and no prompt (unverified). If Hardened Runtime is on, also **`com.apple.security.automation.apple-events`**. Not sandboxed (§9), so no temporary-exception entitlement is needed. | With the default `.doNotPrompt` policy, never on the hold path. The hold returns `.permissionNeeded(.finderAutomation, .notDetermined)`, the panel explains why, and `SystemPermissions().request(.finderAutomation)` puts up "“Monocle” wants access to control “Finder”…". With `.promptIfNeeded`, the prompt appears on the first hold in Finder. That send blocks until the user answers, so the first hold times out and the next one works. | `SystemPermissions().status(of: .finderAutomation)` uses `AEDeterminePermissionToAutomateTarget(…, askUserIfNeeded: false)` and returns `.granted`, `.denied` or `.notDetermined` (`.unknown` if Finder is not running). It can block, so it runs off the main thread. | `.permissionNeeded(.finderAutomation, .denied)` (-1743). Only System Settings › Privacy & Security › Automation can undo it, so the explainer should say that. |
| Selected text in other apps (`AccessibilityTextReader`) | Accessibility | No Info.plist key exists for Accessibility. | Only when the user turns on "Selected text from other apps" in Settings. The host then calls `SystemPermissions().request(.accessibility)` (`AXIsProcessTrustedWithOptions` with the prompt option). This shows the system dialog pointing to System Settings and returns at once. The grant arrives later, so poll `status`. The reader itself never prompts. | `AXIsProcessTrusted()`: `.granted` or `.notGranted`. It cannot tell "never asked" from "switched off". | `.permissionNeeded(.accessibility, .notGranted)`. A rebuild signed with a different identity can silently lose the grant. |
| Frontmost app (`WorkspaceFrontmostAppReader`) | none | none | never | n/a | n/a |

Suggested `NSAppleEventsUsageDescription` wording:

> Monocle asks Finder for the files you have selected when you press and hold the Monocle
> shortcut, so you can open, move or send them. It reads nothing at any other time.

**About "Automation can only be learned by trying".** No TCC API lists Automation grants.
Each target app has its own grant, and the answer comes back when an event is sent (-1743 or
-1744). `AEDeterminePermissionToAutomateTarget` (macOS 10.14+) asks the same check without
sending anything. With `askUserIfNeeded: false` it should answer without a prompt. This kit
uses it for `status`, but the behaviour has not been verified on macOS 27.2. If it turns out
to prompt or to misreport, `status(of: .finderAutomation)` should go back to `.unknown`, and
the app can learn the state from the first real hold.

## Finder mechanism (choice and why)

`FinderSelectionReader` builds one Apple Event in process, with `NSAppleEventDescriptor`. It
is the same request as `tell application "Finder" to get selection as alias list`:
`core/getd`, with the direct object set to property `sele` of the application and `rtyp` set
to `alst`. Each item in the reply is coerced to `typeFileURL`.

- I chose it over `NSAppleScript`, which is tied to the main thread and compiles source each
  time.
- I chose it over OSAKit, which uses the same engine and is heavier.
- I chose it over an `osascript` child process, which costs a process launch and would use up
  most of the 250 ms.
- I chose it over ScriptingBridge, which needs a generated header and is harder to bound with
  a timeout.

The send runs on a private serial queue with `[.waitForReply, .neverInteract]`, plus
`kAEDoNotPromptForUserConsent` (`0x00020000`) under `.doNotPrompt`. Its timeout is
`systemCallTimeout`. Reply items that do not coerce to a file URL are skipped. The reply
counts as `.failed(.unexpectedReply)` only when there were items and none of them coerced.
Thrown `NSError` codes and any `errn` in the reply are mapped by
`AppleEventStatusMapping`:

| Code | Name | Result |
|---|---|---|
| -1743 | `errAEEventNotPermitted` | `.permissionNeeded(.denied)` |
| -1744 | `errAEEventWouldRequireUserConsent` | `.permissionNeeded(.notDetermined)` |
| -1712 | `errAETimeout` | `.failed(.timedOut)` |
| -600, -609 | not running, connection invalid | `.failed(.appNotRunning)` |
| -1728 | `errAENoSuchObject` | `.nothingSelected` |
| -1700 | `errAECoercionFail` | `.failed(.unexpectedReply)` |
| -128 | `userCanceled` | `.failed(.userCancelled)` |

The numbers above were checked against the SDK headers (`AE.framework/Headers/AppleEvents.h`,
`CarbonCore/MacErrors.h`, `HIServices/AXError.h`). `kAEDoNotPromptForUserConsent` is used as
the imported symbol. Finder's own `Finder.sdef` defines `selection` (`sele`) and
`alias list` (`alst`). The header also documents that `AEDeterminePermissionToAutomateTarget`
returns noErr, -1743, -1744 or -600, is thread safe, and must not be called on the main thread.

`AccessibilityErrorMapping` maps AXError values:

| AXError | Result |
|---|---|
| `apiDisabled` | `.permissionNeeded(.notGranted)` |
| `noValue`, `attributeUnsupported`, `notImplemented`, `invalidUIElement` | `.nothingSelected` |
| `cannotComplete` | `.failed(.timedOut)` |

## Verified vs unverified

**Verified by tests.** There are 95 tests, written with Swift Testing. They use fakes only and
do not link `SelectionKitSystem`. They pass under `swift test`.

- **HoldDetector:**
  - tap inside the release call;
  - zero-length taps and taps just below the threshold;
  - a hold reported by the timer while the key is held;
  - the timer set for the remaining time;
  - a press delivered after the threshold becomes a hold only through a zero-delay timer;
  - a late-delivered tap (press and release both queued behind a stall) stays a tap;
  - a release exactly at the threshold, and a late release, both count as holds before the
    timer runs;
  - an early timer is set again, and the tolerance applies;
  - key repeat before and during a hold;
  - a release with no press, and a double release;
  - holds of 600 s with repeat and 3,600 s without;
  - lost-release recovery, and repeat within the gap;
  - `reset()` during a hold and before the threshold;
  - a stale timer from an earlier press (the fake ignores `cancel()`);
  - token ids that are unique and increasing;
  - non-monotonic, future, bogus, NaN and infinite timestamps;
  - threshold and gap sanitising;
  - a custom threshold;
  - a handler that resets from inside `.holdBegan`;
  - a late timer hops once so a queued release is seen first (fake that runs one queued item
    at a late clock), still reports the hold after its hop, and an on-time timer does not hop;
  - a sub-threshold release after `.holdBegan` is retracted and revokes the token, and the
    coordinator then reads nothing;
  - `.released` does not revoke, while `.reset` and `.lostRelease` do;
  - after `reset()` with the key down, repeat produces no second hold, the release produces
    no tap, and the next press is normal; the same holds for a reset before the threshold;
  - `forgetKeyState()`;
  - an implausible release stamp (another timebase, before the press, NaN) never retracts a hold;
  - a 20,000-step random sequence checking the invariants, including that a `.released`
    duration is at least the threshold and that every other end revokes.
- **MainQueueHoldScheduler:** fires on the main actor, and `cancel()` works. This uses only
  Dispatch inside the test process.
- **Coordinator:**
  - strategy for Finder (any case, text reading on or off), other apps with text reading on or
    off, the launcher, the exclusion list, a missing app and a nil bundle id;
  - which reader is called, and how many times;
  - the request carries the configured limits;
  - `permissionNeeded` carries which permission;
  - failures map to `.none`;
  - a reader that never returns and ignores cancellation times out in about the deadline (the
    250 ms default is measured);
  - deterministic timeouts with an injected sleeper;
  - a fast reader wins against a sleeper that never wakes;
  - the request is marked abandoned after a timeout and after a normal answer, but not while
    the reader is still awaited;
  - a late answer is not reused;
  - every hold reads again;
  - cancellation returns promptly;
  - an already-cancelled task reads nothing;
  - tokens are single-use, including across two coordinators; older tokens are refused;
    expired, future and revoked tokens are refused; a token revoked during the read has its
    answer dropped; a token from a reset hold reads nothing; and a token from a real
    `HoldDetector` hold is accepted;
  - text truncation by grapheme, including the exact-limit case;
  - leading whitespace is dropped only when the text is cut, and a cut never yields a blank
    `.read` item;
  - limits clamped on assignment after `init`, including NaN, infinity, `Int.max` and
    `Int.min`, with headroom left for the readers' `+ 1`;
  - blank text and empty files give nothing;
  - files are deduped, filtered and capped;
  - configuration sanitising.
- **Model:** titles, first-words cutting, middle truncation of long file names (keeping the
  extension, tiny limits, over-long extensions), symbols, normalisation, bundle-id comparison.
- **Mappings:** every Apple Event and AXError row in the tables above, and the fail-closed
  subrole-error rule.

**Unverified (never executed).** This covers everything that touches a real app or a real
permission:

- `FinderSelectionReader`. Open questions:
  - whether Finder honours `rtyp 'alst'` for `selection` when the event is built this way;
  - what it returns for the desktop, for a non-browser front window (Get Info) and for
    "Computer" or sidebar items;
  - whether directories come back with a trailing slash;
  - whether `sendEvent` throws for an `errn` in the reply;
  - whether the send is safe off the main thread;
  - the real latency (the 250 ms budget assumes Finder answers in tens of milliseconds).
- `kAEDoNotPromptForUserConsent` returning -1744 rather than prompting.
- That a missing `NSAppleEventsUsageDescription` gives -1743 without a prompt.
- The abandoned-request check in both readers. The flag is tested, but the readers' use of it
  never ran.
- `AEDeterminePermissionToAutomateTarget`: whether it prompts or blocks, and whether it
  answers correctly on macOS 27.2.
- `AccessibilityTextReader`. Open questions:
  - focused-element and selected-text behaviour in real apps (Electron, Chrome and other web
    views often need `AXEnhancedUserInterface`, which this kit does not set);
  - whether the secure-field check catches every password field, and how often failing
    closed on a subrole error hides text that could have been read;
  - whether the messaging timeout is honoured;
  - whether calling from a background queue is safe.
- `SystemPermissions.request(.accessibility)` dialog behaviour.
- `WorkspaceFrontmostAppReader`, and whether the frontmost app at `.holdBegan` is still the
  user's app under the panel focus model (§9 MEASURE).
- That Carbon's `GetEventTime` shares a timebase with `ProcessInfo.systemUptime`. If it does
  not, pass `nil` timestamps.
- Whether Carbon hot keys auto-repeat `kEventHotKeyPressed` at all. The detector handles both
  cases.
- Whether the late-timer zero-delay hop really lets a queued Carbon release run first. The
  main dispatch queue and Carbon events are both serviced by the main run loop, in an order
  that is not documented. Retraction covers the case where it does not.
- `FinderSelectionReader` skipping non-coercible items: which items Finder returns that do
  not coerce has not been observed.
- That a 0.30 s threshold feels right next to LaunchBar.

## Build

```sh
swift build --scratch-path .build-scratch && swift test --scratch-path .build-scratch && rm -rf .build-scratch
```
