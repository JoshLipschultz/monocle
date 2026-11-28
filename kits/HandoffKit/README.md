# HandoffKit

Builders for handing text, files and folders to the Claude and Gemini desktop
apps. Pure logic: the kit **opens nothing**. It returns URL values, launch
requests and clipboard text for the host to act on. Foundation only, Swift 6
language mode, no dependencies.

## What it does

- Models hand-off intents: new chat with text, send files/folders, new code
  session on a folder, open the app, new temporary chat, new blank chat.
- Builds a typed plan for each intent and app:
  - `.openURL(URL)`: one step.
  - `.launchApp(bundleIdentifier:)`: no URL route is established, launch by
    bundle id.
  - `.openURLThenPaste(url:clipboardText:)`: two steps. Used for Gemini text,
    because no way to pass prompt text to Gemini by URL is confirmed. The host
    puts the text on the clipboard, opens the URL, and the user pastes.
- Percent-encodes strictly: only `A-Z a-z 0-9 - . _ ~` stay literal. Space is
  `%20`, and `+ & # % = / ?`, newlines and all non-ASCII bytes are `%XX`
  (upper-case hex over UTF-8). No Unicode normalisation.
- Applies length limits to Claude prompt text (default 14,000 UTF-16 units),
  cuts only between grapheme clusters, and reports what was dropped.
- Validates paths without touching the disk: must be absolute; empty,
  relative, `~`-prefixed and NUL-containing paths are refused. Tilde
  expansion is the host's job.
- Checks availability through an injected `AppLocator`.
- Supplies action titles and subtitles, and a capability table marking each
  route confirmed or unconfirmed.

## URLs produced

| Intent | App | Result |
|---|---|---|
| `.newChat(text: "a b&c")` | Claude | `claude://claude.ai/new?q=a%20b%26c` (prefilled, **not sent**) |
| `.sendItems(files:folders:)` | Claude | `claude://cowork/new?file=%2Fa%2F1.txt&folder=%2Fb` (files first, order kept, repeatable) |
| `.newCodeSession(folder:)` | Claude | `claude://code/new?folder=%2FUsers%2Fme%2Fdev` |
| `.openApp` | Claude | `.launchApp("com.anthropic.claudefordesktop")` |
| `.newChat(text: nil)` | Claude | unconfirmed; `claude://claude.ai/new` only with `allowsUnconfirmedRoutes` |
| `.newChat(text: nil)` | Gemini | `googlegemini://newchat` |
| `.newTemporaryChat` | Gemini | `googlegemini://newtempchat` |
| `.newChat(text: "…")` | Gemini | `.openURLThenPaste(googlegemini://newchat, clipboardText: text)` |
| `.openApp` | Gemini | `.launchApp("com.google.GeminiMacOS")` |
| `.sendItems` | Gemini | throws `.unconfirmedRoute(.geminiAttachFile)` always (parameters unknown) |
| `.newTemporaryChat` | Claude | throws `.unsupported` |
| `.newCodeSession` | Gemini | throws `.unsupported` |

## API

```swift
enum HandoffApp { case claude, gemini }            // bundleIdentifier, displayName
enum HandoffIntent {                               // .kind -> HandoffIntentKind
    case newChat(text: String?)                    // nil = blank chat
    case sendItems(files: [String], folders: [String])
    case newCodeSession(folder: String)
    case openApp
    case newTemporaryChat
}
enum HandoffPlan {                                 // .url, .clipboardText
    case openURL(URL)
    case launchApp(bundleIdentifier: String)
    case openURLThenPaste(url: URL, clipboardText: String)
}
struct HandoffResult { app; route; plan; truncation: HandoffTruncation?; urlString }
struct HandoffTruncation { originalLength; keptLength; reason (.textLength/.urlLength); droppedLength
                           init(originalLength:keptLength:reason:) }
struct HandoffLimits { maxTextLength: Int? = 14_000; maxURLLength: Int? = nil }  // .default, .unlimited
enum HandoffError { unsupported, unconfirmedRoute, emptyText, textDoesNotFit, noItems, invalidPath, invalidURL }

struct HandoffBuilder {
    init(limits: HandoffLimits = .default, allowsUnconfirmedRoutes: Bool = false)
    func build(_ intent: HandoffIntent, for app: HandoffApp) throws(HandoffError) -> HandoffResult
}

protocol AppLocator: Sendable { func isInstalled(bundleIdentifier: String) -> Bool }
struct StaticAppLocator: AppLocator       // fixed set, for tests
struct DirectoryAppLocator: AppLocator    // scans directories for .app bundles, reads Info.plist
struct HandoffAvailability { claude: Bool; gemini: Bool; init(locator:); .all; .none }

enum HandoffSubject { case text, files, folder, none }
struct HandoffAction { id; app; intent; route; title; subtitle }
enum HandoffCatalog {
    static func actions(for: HandoffSubject, availability: HandoffAvailability,
                        includeUnconfirmed: Bool = false) -> [HandoffAction]
    static let allActions: [HandoffAction]
}

enum HandoffRoute            // 13 routes, buildable or not
struct HandoffCapability { route; app; intent; status; isBuildable; pattern; note; isConfirmed; isOfferable }
enum HandoffCapabilities { static let all; capability(for:); route(for:app:) }
enum PercentEncoding { encode(_:); encodedLength(_:) }
```

### Example

```swift
import HandoffKit

// Once, off the main thread (disk I/O):
let availability = HandoffAvailability(
    locator: DirectoryAppLocator(searchDirectories: DirectoryAppLocator.standardDirectories))

// Per keystroke (cheap): rows for the action list.
let rows = HandoffCatalog.actions(for: .text, availability: availability)
// -> "Ask Claude…", "Ask Gemini…"

// When the user commits a row:
let result = try HandoffBuilder().build(.newChat(text: query), for: rows[0].app)
switch result.plan {
case .openURL(let url):                       host.open(url)
case .launchApp(let bundleID):                host.launch(bundleID)
case .openURLThenPaste(let url, let text):    host.setClipboard(text); host.open(url)
}
if let cut = result.truncation { host.note("Prompt shortened by \(cut.droppedLength) characters") }
```

### Action titles

| id | Title | Subtitle |
|---|---|---|
| `handoff.claude.ask` | Ask Claude… | Opens a new chat with your text filled in. Press Return in Claude to send it. |
| `handoff.gemini.ask` | Ask Gemini… | Copies your text, replacing the clipboard, and opens a new chat. Press ⌘V, then Return. |
| `handoff.claude.send` | Send to Claude | Hands the selection to a new Cowork task in Claude. |
| `handoff.claude.code` | Open in Claude Code | Starts a new Code session on this folder in Claude. |
| `handoff.claude.newchat` | New Claude chat (unconfirmed, hidden by default) | Opens a new, empty chat in Claude. |
| `handoff.claude.open` | Open Claude | Brings Claude to the front. |
| `handoff.gemini.newchat` | New Gemini chat | Opens a new, empty chat in Gemini. |
| `handoff.gemini.tempchat` | New temporary Gemini chat | Opens a temporary chat in Gemini. |
| `handoff.gemini.open` | Open Gemini | Brings Gemini to the front. |

### Capability table

`HandoffCapabilities.all` has one row per `HandoffRoute`. Filter on
**`isOfferable`** (confirmed and buildable) to decide what to show.
`isConfirmed` alone only says the route is established: two confirmed Gemini
navigation routes (`conversation/<id>`, `?target=<name>`) cannot be built
because no intent maps to them.

| Route | Status | Buildable |
|---|---|---|
| claudeNewChatWithText, claudeSendItems, claudeCodeSession | confirmed by static inspection | yes |
| claudeLaunch, geminiLaunch | system launch by bundle id | yes |
| geminiNewChat, geminiNewTemporaryChat, geminiTextViaClipboard | confirmed by static inspection | yes |
| claudeNewBlankChat | unconfirmed | yes, opt-in |
| geminiPromptByURL, geminiAttachFile | unconfirmed | no |
| geminiConversation, geminiTarget | confirmed by static inspection | no |

## Rules worth knowing

- **Text must have visible content.** Text that is empty, or holds only
  whitespace, invisible format characters (zero-width space, BOM, word
  joiner; any default-ignorable code point) or control characters (NUL
  included) throws `.emptyText`, for both apps. Text with any visible
  character is passed on verbatim, invisible characters and all (a NUL inside
  real text becomes `%00`).
- **Truncation.** Only Claude prompt text is shortened. The limit is counted
  in UTF-16 code units; the cut falls between grapheme clusters, so an emoji
  or `\r\n` at the boundary is dropped whole. If the cut would leave nothing
  visible (a long blank lead-in), the build throws `.emptyText`. If not even
  the first character fits, it throws `.textDoesNotFit`. Limits that are
  zero, negative or `Int.min` throw; they never trap.
- **Clipboard text and paths are never shortened.**
- **Paths** are encoded with `/` as `%2F`.

## Cost

- `HandoffCatalog.actions(for:availability:)` is the only call meant to run
  per keystroke: it filters a static list of at most five rows (one small
  array allocation). Measured about 0.13 to 0.26 µs per call in a release
  build, 1 to 3 µs in debug, on this machine.
- `HandoffBuilder.build` runs when the user commits. Measured in release:
  about 0.5 µs for a 30-character prompt, 6 µs for 21 paths, 0.3 µs for the
  Gemini plan, and about 0.34 ms for a 15,200-character prompt that has to be
  truncated (2 ms in debug; grapheme walking dominates). Text whose UTF-8
  byte count is within the limit skips the grapheme walk; longer text (for
  example 14,000 two-byte characters, which still fit) is walked.
- `DirectoryAppLocator` does disk I/O (directory listings and plist reads):
  milliseconds. Never per keystroke; snapshot into `HandoffAvailability`.

The timing test prints these numbers and asserts no thresholds. The release
figures come from one `swift test -c release` run.

## Verified by tests (`swift test`, 65 tests)

- Exact URL strings, as hand-written literals, for Claude text (unicode,
  newlines, tabs, `& + # % = ? /`, quotes and brackets, emoji, BOM, NUL,
  decomposed characters), files, folders, mixed and repeated parameters, code
  sessions, and the Gemini routes; plus a round trip through Foundation's
  `URLComponents` decoder.
- `URL(string:)` keeps every produced string byte for byte.
- Percent-encoding of every ASCII byte, known multi-byte values, substrings,
  bridged strings and malformed UTF-8/UTF-16 input.
- Truncation: at, one over and straddling the limit; multi-byte text; emoji,
  ZWJ sequences and `\r\n` not split; URL-length cuts never inside a `%XX`;
  which limit is reported; degenerate limits throw rather than trap;
  whitespace-only remainder refused.
- Path refusals (empty, relative, `~`, `~user`, NUL), one bad path among good
  ones, no items, paths never truncated.
- The Gemini two-step plan: typed as such, text verbatim and unshortened,
  none of it in the URL.
- Every (app, intent) pair builds or throws a typed error; unsupported versus
  unconfirmed; opt-in for the unconfirmed Claude blank chat.
- Capability table: one row per route, statuses, `isOfferable`, consistency
  with the builder and the catalogue.
- Catalogue: titles and subtitles, per-subject lists, availability
  filtering, every action builds through the route it names.
- `StaticAppLocator`, and `DirectoryAppLocator` against temporary
  directories only: XML and binary plists, missing/empty/malformed plists,
  non-string identifiers, a plain file named `.app`, one-level nesting found
  and two-level not, hidden entries, missing search directories.

## NOT verified

- **No route was exercised live.** Nothing was opened, so it is not verified
  that Claude or Gemini accept any of these URLs, that Claude prefills rather
  than sends, or that Cowork and Code open as described. The routes come from
  earlier static inspection and are taken as given.
- Whether Claude wants `/` in `file=` and `folder=` values as `%2F` (what the
  kit sends) or literal. If literal is needed, it is a one-line change.
- How long a URL macOS and the apps accept. The default sets no URL cap; a
  14,000-character prompt of non-ASCII text can exceed 80,000 bytes. Set
  `maxURLLength` if a ceiling is found.
- Whether Claude's 14,000-character cap counts UTF-16 units (assumed) or
  something else.
- The Gemini paste step: needs the host's pasteboard and a human pressing ⌘V.
- `DirectoryAppLocator.standardDirectories` against the real `/Applications`
  (tests check the paths only and never scan them). Apps installed elsewhere
  are not found; a host with AppKit can supply its own `AppLocator`.
- `claude://claude.ai/new` without `q` (marked unconfirmed, hidden by default).
- The `comgooglegemini` scheme is never emitted.
