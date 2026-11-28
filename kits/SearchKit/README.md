# SearchKit

Custom web-search keywords for Monocle (SPEC §8.5, §10 "Custom searches").
Pure logic: it turns typed text into values (a title, a subtitle, a URL).
It never opens a URL, never touches the network, and only reads or writes the
one directory it is given.

- A user-editable table of engines `{id, keyword, name, urlTemplate, suggestionsTemplate?, iconHint?}`.
- Per-keystroke parsing: `w cats` -> Wikipedia search; `w` -> the engine with an
  empty-query hint; unknown keyword -> no keyword row; a configurable fallback
  list ("Search Google for …"); direct URL / domain detection.
- Percent-encoding for query-string, path and fragment placeholders.
- OpenSearch description XML -> engine (from `Data`; nothing is fetched).
- Validation of user-entered keywords and templates.
- JSON persistence that stores only the user's changes, so edits survive
  updates to the shipped default table, and defaults can be restored.
- For the search-engine mode (SPEC §16): a tile per engine (colour, monogram,
  SF Symbol, text colour by a WCAG rule), name/keyword discovery for the
  "Tab ⇥ to search eBay" row, per-engine switches (suggestions, history,
  fallback), per-engine search history, and keyword-clash messages for the
  app-wide Keywords table.

Requires macOS 15+ (uses `Synchronization.Mutex`), Swift 6 language mode,
Foundation only, no dependencies.

## API

```swift
import SearchKit

// Once, at startup (the app injects its own support directory):
let store = SearchEngineStore(
    storage: FileSearchStorage(directory: supportDirectory),
    reservedKeywords: ["=", "/", "~", ">", "?"])      // the launcher's own prefixes

// Whenever the table changes: take an immutable, precompiled snapshot.
let table = store.table                                 // SearchTable, Sendable

// Per keystroke, on any thread:
var rows: [SearchResult] = []
table.results(for: "w cats", into: &rows)
// rows[0]: .keywordSearch  "Search Wikipedia for “cats”"  en.wikipedia.org
//          url = https://en.wikipedia.org/w/index.php?search=cats
// rows[1]: .fallbackSearch "Search Google for “w cats”"

table.results(for: "w")            // [.keywordHint (url == nil), .fallbackSearch]
table.results(for: "localhost:3000") // [.openURL http://localhost:3000, .fallbackSearch]
table.results(for: "zz cats")      // [.fallbackSearch] only

// Settings:
try store.add(SearchEngine(keyword: "mdn", name: "MDN",
                           urlTemplate: "https://developer.mozilla.org/search?q=%s")) // %s and {query} are accepted
try store.update(editedEngine)       // editing a default records an override
try store.remove(id: "aliexpress")   // a removed default stays removed
try store.setFallbackIDs(["google", "duckduckgo"])
try store.restoreDefault(id: "wikipedia")
try store.restoreDefaults()          // keeps user-added engines; removingCustom: true drops them
store.validate(draft)                // [SearchValidationIssue] for live form feedback
store.loadIssue                      // why the stored file was not (fully) used, if so
store.isEditingBlocked               // true when saving would destroy an unread file
try store.reloadIfChanged()          // pick up a hand edit / another store's save; true if the table changed

// OpenSearch import (the app obtains the bytes; SearchKit does not fetch):
let description = try OpenSearchParser.parse(data)
let engine = description.engine(keyword: description.suggestedKeyword)

// Search-engine mode (SPEC §16):
table.engines(matching: "eb")         // [EngineMatch] eBay: title "eBay", subtitle "Search eBay", id "engine:ebay"
let tile = engine.presentation          // color #0064D2, monogram "eB", symbolName "tag", textStyle .white
table.settings(for: "google")           // SearchEngineSettings(suggestions false, history true, fallback true)
table.suggestionsURLIfEnabled(engineID: "google", query: "lego")   // nil until the switch is on
try store.setSuggestionsEnabled(true, engineID: "google")
try store.setHistoryEnabled(false, engineID: "reddit")
try store.setIncludedInFallbacks(true, engineID: "duckduckgo")
try store.setPresentation(colorHex: "#E53238", monogram: "eB", symbolName: nil, engineID: "ebay")  // nil = derived
try store.setColor("#E53238", engineID: "ebay")    // one part; nil = shipped (derived for user engines)
try store.setMonogram("Eb", engineID: "ebay"); try store.setSymbolName("cart", engineID: "ebay")
try store.resetPresentation(engineID: "ebay")      // shipped tile back

let history = SearchHistoryStore(storage: .history(directory: supportDirectory))  // search-history.json
try history.record(query: "lego", engineID: "ebay", in: table)   // false (nothing stored) if history is off
history.recent(engineID: "ebay", prefix: "le", limit: 8, in: store.table)  // newest first; [] if off in the table
try history.delete(engineID: "ebay", query: "lego")
try history.clear(engineID: "ebay"); try history.clearAll()
try history.prune(keeping: store.table)                           // after the table changes
try store.setHistoryEnabled(false, engineID: "reddit", history: history)  // persisted in history too; deletes stored
history.isEnabled(engineID: "reddit")                             // false: even a stale engine value cannot record

SearchValidation.keywordClashes(for: "clip", engineID: nil, engines: table.engines,
    reserved: [ReservedKeyword(keyword: "clip", owner: "Clipboard History"),
               ReservedKeyword(keyword: ":", owner: "Emoji", matchesAsPrefix: true)])
// [KeywordClash] message: "“clip” is already used by Clipboard History."
store.keywordClashes(for: "?x", engineID: "google", reserved: appKeywords)
// [.invalid(.reserved)] "“?x” is used by Monocle itself." — same rules as store.update
```

| Type | Role |
|---|---|
| `SearchEngine` | One table row (Codable). |
| `DefaultEngines` | The shipped table and default fallback list. |
| `SearchTemplate` | Compiled `{searchTerms}` template: `init` validates, `expand`/`url(for:)` encode. |
| `SearchTable` | Immutable snapshot for the keystroke path: `results(for:)`, `searchURL`, `suggestionsURL`, `engine(forKeyword:)`, `inactiveEngineIDs`. |
| `SearchResult` | A row: `kind`, stable `id`, `title`, `subtitle`, `url?`, `engineID?`, `iconHint?`, `query`. |
| `URLDetector` | `detect(_:) -> URL?` for typed addresses. |
| `SearchValidation`, `SearchValidationIssue` | Keyword / template / duplicate / reserved checks. |
| `OpenSearchParser`, `OpenSearchDescription` | OpenSearch 1.1 document -> engine. |
| `SearchEngineStore` | Defaults + user changes, validated edits, persistence, `reloadIfChanged()`. |
| `SearchStorage`, `FileSearchStorage`, `InMemorySearchStorage`, `SearchStorageError` | The persistence seam. `FileSearchStorage.history(directory:)` (or `init(directory:fileName:unreadableFileName:)`) points it at another file. |
| `EngineTileColor`, `EnginePresentation`, `SearchEngine.presentation` | Tile colour (sRGB hex, WCAG luminance/contrast), monogram, SF Symbol; stored or derived. |
| `EngineMatch`, `SearchTable.engines(matching:limit:)` | Name/keyword discovery per keystroke. |
| `SearchEngineSettings`, `SearchTable.settings(for:)`, `suggestionsURLIfEnabled`, store setters | Per-engine switches. |
| `SearchHistoryStore`, `SearchHistoryEntry`, `SearchHistoryError` | Per-engine recent searches. |
| `ReservedKeyword`, `KeywordClash`, `SearchValidation.keywordClashes`, `SearchValidation.message(for:keyword:)` | Plain-words keyword clashes against other features. |

### Behaviour worth knowing

- **Result order:** keyword row, then the open-URL row, then fallbacks. Row ids
  (`keyword:<id>`, `url`, `fallback:<id>`) are stable across keystrokes, and the
  hint for `w` has the same id as the search it becomes for `w c`.
- **Keyword matching:** the first whitespace-delimited token, case-insensitive,
  whole token only (`wcats` is not `w`). `w ` (trailing space) is still the hint.
- **Hint rows have `url == nil`.** What Return does on a hint (nothing, or
  complete the keyword) is the app's decision.
- **Encoding:** unreserved characters (`A–Z a–z 0–9 - . _ ~`) are kept; a space
  is `+` in the query string and `%20` in the path or fragment; everything else
  is `%XX` of its UTF-8 bytes, so `+` -> `%2B`, `&` -> `%26`, `#` -> `%23`, and
  `/` -> `%2F` in a path placeholder. Non-ASCII input is NFC-normalised first.
- **Literal template text is made URL-safe when the template is compiled:**
  `[ ] | ^ " < > \ `` ` ``, non-ASCII characters and a `%` that does not start an
  escape are percent-encoded, and a non-ASCII host becomes punycode. So
  `?filter[q]={searchTerms}` works, and the query is encoded exactly once
  (Foundation would otherwise re-encode the whole component, turning `%2B`
  into `%252B`). `SearchTemplate.raw` keeps the text as the user typed it.
- **Input longer than `SearchTable.maxInputBytes` (2048 UTF-8 bytes) gives no
  rows.** A huge paste is not searched in truncated form; row titles are
  therefore bounded by the cap plus the engine name.
- **Templates** must be `http://` or `https://`, have a host, and contain
  `{searchTerms}` outside the host. Other schemes (`claude://`, `file:`,
  `javascript:` …) are rejected, as is any other `{placeholder}`.
- **Template limits:** at most `SearchTemplate.maxTemplateBytes` (2048 UTF-8
  bytes) and `SearchTemplate.maxPlaceholders` (8) occurrences of
  `{searchTerms}` (`.tooLong`, `.tooManyPlaceholders`). With the input cap
  this bounds one expansion at roughly 55 KB however hostile the template.
  The limit lives in `SearchTemplate.init`, so validation, the table (such an
  engine is inactive and never a fallback) and OpenSearch import all share it.
- **Template hosts** must pass the same host and port rules as a typed
  `http(s)://` address (`.invalidHost` otherwise): `https://example.com:99999/`,
  `https://example..com/`, `https://999.999.999.999/` and `https://[zz]/` are
  not valid engines. A test checks the validator and the detector agree on 25
  authorities.
- **URL detection** accepts `http(s)://…` (host and port still have to be
  well formed: `https://example.com:99999` and `http://256.1.1.1` are not
  offered), `localhost[:port]` in any case and with a path, `?query` or
  `#fragment`, IPv4, `[IPv6]`, and dotted hosts ending in a listed TLD or any
  two-letter label. With an explicit scheme an underscore is allowed in a
  host label (`http://my_service:8080/health`,
  `https://my_bucket.s3.amazonaws.com/…`); bare text with an underscore
  (`my_file.py`, `api_v2.example.com`) is not an address. A typed scheme is
  lowercased in the result (`HTTPS://Example.com/A` -> `https://Example.com/A`);
  nothing else is rewritten. A bracketed host must be a real IPv6 address
  (one `::` at most, 1-4 hex digits per group, eight groups or fewer with
  `::`, optional trailing dotted quad; no zone ids). A `://` only counts as a scheme at the
  start, so `example.com/login?next=https://x.com` is a bare address. Bare
  names whose ending is usually a file or bundle extension (`readme.md`,
  `main.rs`, `a.zip`, `archive.tar.gz`, `Safari.app`, `key.pub`) are not URLs
  unless they also have a scheme, `www.`, a port or a path. The cost of that
  choice: `cash.app` typed bare is not offered as a URL (`cash.app/` is).
  Bare hosts get `https://`; localhost, IPs and `.local/.lan/.internal/.home/.test`
  get `http://`. Single-label hosts other than `localhost` (`nas:8080`) are not
  detected. The TLD list is a hand-written common subset, and any two-letter
  ending is accepted without checking it is a real country code.
- **Edits to a shipped default are per field.** An override is stored with
  the shipped values it was made against (`base`). When a later build ships a
  different default, fields the user left alone follow the new default and
  fields they changed keep their value (change only the keyword of AliExpress
  and a corrected URL template still arrives). An override with no `base` (the
  older flat shape) is used whole except for the tile parts that shape could
  not hold: a missing `colorHex`, `monogram` or `symbolName` takes the shipped
  value, so an old eBay override still draws `#0064D2` / "eB". An override
  whose default no longer ships is used whole.
- **Keyword collisions after a default-table update:** the user's engines
  (added, or a default whose keyword they changed) claim their keywords first;
  a shipped default that loses is still listed but appears in
  `table.inactiveEngineIDs`. A shadowed engine does not count as a duplicate
  when validating the engine that shadows it, so the user can keep editing
  their own engine; the shadowed one needs a new keyword to become active.
- **Storage file** (`search-engines.json`): `{version, defaultsVersion, overrides,
  removedDefaultIDs, custom, fallbackIDs}`; each override is the engine's
  fields plus `base`. What happens when it cannot be read cleanly
  (`store.loadIssue`):
  - *Some rows malformed* (`.skippedRows(n)`): the good rows are used; the
    original bytes are copied to `search-engines.unreadable.json` first, so a
    hand-edit typo is not erased by the next save.
  - *Not valid, or a newer format version* (`.corrupt`, `.unsupportedVersion`):
    the table starts from defaults and the bytes are copied aside the same way.
  - *Could not be read at all* (`.unreadable`), or the copy aside failed: the
    table starts from defaults for searching, but every edit throws
    `SearchStoreError.storageNotLoaded` so the file is never overwritten
    unseen. Build a new store once the file is readable, or call
    `overwriteUnreadableStorage()` on the user's say-so.
  Only one preserved copy is kept; a later one replaces it.
- **A storage of your own must implement `preserveUnreadable`.** The protocol's
  default implementation throws `SearchStorageError.preserveNotImplemented`,
  so a storage with only `load` and `save` works on good data but blocks
  editing (rather than overwrite) when it holds bytes the store cannot use.
- **Changes made behind the store's back are kept.** Before every edit the
  store re-reads the storage (one extra `load()`). If the bytes are not the
  ones it last read or wrote (a second store on the same storage, a hand
  edit while the app runs), it adopts that state first, then validates and
  applies the edit on top of it. If those bytes are unusable they are handed
  to `preserveUnreadable` first and `loadIssue` is updated; if that fails, or
  the storage cannot be re-read, the edit throws and nothing is written.
  `reloadIfChanged()` does the adoption without an edit. This is
  check-then-write, not a file lock: keep one store per process.
- **Restoring a default also drops a user-added engine that has the same id**
  (it was standing in for that default); `restoreDefaults()` does the same
  for every shipped id and keeps all other user engines.
- **Keywords** may not contain whitespace or control characters, nor format
  characters (zero-width space/joiner, byte-order mark, bidi controls, soft
  hyphen) or start with a combining mark (`.invisibleCharacters`). The cost:
  an emoji sequence joined with U+200D, or a keyword using ZWNJ, is refused;
  single emoji (with or without a variation selector) are fine.
- **`inactiveEngineIDs`** also lists an engine whose keyword contains
  whitespace (possible only in a hand-edited file): it could never be typed.
- **OpenSearch:** takes the first *usable* GET `text/html` results `<Url>` (and
  the first usable JSON suggestions `<Url>`; media-type parameters such as
  `; charset=UTF-8` are ignored): a candidate that needs a parameter SearchKit
  cannot supply, or whose template does not compile, is skipped, and the first
  candidate's error is thrown only when none works. It folds `<Param>` children into the query (form-encoded, placed
  before any `#fragment`), keeps an `<Image>` whole (inline `data:` icons), resolves
  `{inputEncoding}`/`{outputEncoding}` to UTF-8, `{startPage}`/`{startIndex}` to 1,
  `{count}` to 20, `{language}` to `*`, and optional parameters to empty.
  POST-only engines, documents with no usable results `<Url>`, documents over
  1 MB, and any document with a DTD or entity declaration are refused.
  Only UTF-8 (or US-ASCII, ISO-8859-1, windows-1252) and UTF-16 documents are
  read: UTF-32, any other declared encoding, a declaration that disagrees
  with the bytes, and anything not starting with `<` are refused before the
  XML parser sees them (`.unsupportedEncoding`, `.malformedXML`), because the
  DTD check is only made in those encodings. Parsing is linear in the
  document size (a 200 KB `<Param>` of braces takes under 10 ms in release,
  about 0.15 s in debug).

### Search-engine mode (SPEC §16)

- **New `SearchEngine` fields are all optional** (`colorHex`, `monogram`,
  `symbolName`, `suggestionsEnabled`, `historyEnabled`); nil means "derived"
  or "default", so only a change is stored, files from before this change
  load unchanged (format version still 1; older builds ignore the new keys),
  and the new fields follow the shipped table field by field like the others.
- **Presentation** (`engine.presentation`; deriving compiles the template,
  so compute it once per table change). Shipped engines carry a colour, monogram and symbol. Any
  engine without them gets: a colour from a 12-colour palette picked by an
  FNV-1a hash of the template's host (`www.` dropped; the name if there is no
  host), so it is the same in every process and for two engines on one site;
  a monogram from the name (initials of the first two words, "Hacker News" ->
  "HN"; first letter plus the next capital of a camel-case word, "GitHub" ->
  "GH"; else the first letter uppercased); and the symbol `magnifyingglass`.
  A stored colour that is not `#RGB`/`#RRGGBB` or a monogram that is empty
  or contains whitespace/invisible characters is stored as nil (derived),
  never rejected and never a dropped row. Monograms are cut to 3 characters.
- **Text colour rule:** white or dark (`#1D1D1F`), whichever has the higher
  WCAG 2.x contrast ratio with the tile (white on a tie). Every shipped colour
  and every palette colour reaches 4.5:1 (tested). A colour the user picks can
  be as low as about 4.1:1 (mid-greys, where neither does better; tested by a
  sweep).
- **Discovery** (`table.engines(matching:)`): typed text (trimmed) that starts
  the keyword or any word of the name, case-, diacritic- and width-insensitive.
  A word starts after a space or ASCII punctuation. A single typed character
  never matches a single-character keyword (`x` does not offer a "Twitter"
  engine keyed `x`); it can still match the name (`a` offers Amazon by name).
  Order: exact keyword, name start, keyword prefix, later name word; ties in
  table order; default limit 5. Engines with an invalid template are never
  offered; one whose keyword is shadowed is offered by name only. Typed text
  over 64 UTF-8 bytes gives nothing. Ranking against apps ("an app whose name
  starts with the typed text still ranks first") is the app's job.
- **Settings.** Suggestions default **off** for every engine, shipped or
  added; turning them on means the app sends each keystroke typed in that
  engine's mode to the site (`SearchEngineSettings.suggestionsPrivacyNote`
  has a sentence for the switch). Call `suggestionsURLIfEnabled`;
  `suggestionsURL` ignores the switch and is kept as it was. History defaults
  on. "Included in fallbacks" is a view of the ordered `fallbackIDs` (default
  Google only); `setIncludedInFallbacks` appends or removes. The setters skip
  keyword/template validation (they cannot make an engine invalid), so a
  shadowed engine can still be switched; unknown ids throw `unknownEngine`.
- **History** (`SearchHistoryStore`, its own file `search-history.json`
  through the injected storage; `FileSearchStorage` writes atomically). Newest
  first; recording a query again moves it to the top with the new date and
  spelling. Same query = equal after trimming, ignoring case (`Lego` = `lego`,
  `café` ≠ `cafe`). `recent(engineID:prefix:limit:)` filters by a case- and
  diacritic-insensitive prefix of the query. Bounds: 50 per engine and 1,000
  in all by default (oldest dropped; a file over the bounds is trimmed on
  load). Nothing is stored for an engine whose history is off, an empty
  query, or one over `SearchTable.maxInputBytes`. The history store keeps its
  own persisted list of engines with history off (`disabledEngineIDs` in the
  same file; absent in older files, ignored by older builds), checked by
  every `record` and by `recent`, so a stale `SearchEngine` value that still
  says "on" cannot record and switched-off engines list nothing. Turn history
  off with `store.setHistoryEnabled(false, engineID:history:)` (or
  `history.setEnabled(false, engineID:)`), which sets that list and deletes
  the engine's stored searches in one write. Off wins: it stays off until
  `setEnabled(true, …)` / the three-argument setter turns it on, or
  `prune(keeping:)` sees it on (or gone) in the table. `prune` sets the list
  to the table's switched-off engines, so calling it after every table change
  (any setter, `update`, restore) keeps both in step, in both directions; a
  switch changed only through the engine store is not seen by the history
  store until then. A refused `record` never adds to the list (it writes
  nothing unless something must be deleted). The mode should list searches
  with `recent(engineID:prefix:limit:in: store.table)`, which is empty as
  soon as the table says off, whichever setter was used. If only the plain
  two-argument setter was used, the next refused
  `record` for that engine deletes them, and `prune(keeping:)` drops every
  switched-off engine and every engine no longer in the table. Pass `prune`
  the store's real table: a defaults-only placeholder, or the table of a store
  whose file did not load (`loadIssue != nil`), would delete the history of
  every user-added engine. A failed
  save changes nothing; unusable bytes are kept aside
  (`search-history.unreadable.json`) and history starts empty; if they cannot
  be kept or the file cannot be read, writes throw `storageNotLoaded` until
  `overwriteUnreadableStorage()`. One store per process: unlike the engine
  store it does not re-read the file before each write. Dates are injected
  (tests) and stored as seconds since 1970.
- **Keyword clashes** take the other features' keywords as
  `[ReservedKeyword]` (keyword, owner name, whether it routes any text that
  starts with it). Messages: "“clip” is already used by Clipboard History.",
  "Text starting with “:” goes to Emoji, so “:x” would never reach this
  search.", "“ebay” is already the keyword for eBay.", plus one sentence per
  rule violation (`message(for:keyword:)`). The table-wide form reports both
  engines of a duplicate. The rule checks include the launcher's own reserved
  keywords (`builtIn:`, default `SearchValidation.defaultReservedKeywords`:
  `= / ~ > ?`, and any keyword starting with one of those symbols), so an
  empty result means `store.update` accepts the keyword too. Use
  `store.keywordClashes(for:engineID:reserved:)` (or pass
  `builtIn: store.reservedKeywords`) when the store has its own reserved set.
  If the app also passes one of those symbols as a `ReservedKeyword`, the one
  keyword gets two clashes (`.invalid(.reserved)` and `.feature…`); show the
  first.
- **Tile edits.** `setPresentation` sets all three parts and nil means
  derived, even for a shipped default (kept as it was). To change one part,
  use `setColor` / `setMonogram` / `setSymbolName`, where nil means the
  shipped value (derived for a user engine); `resetPresentation` puts the
  whole shipped tile back. A user-added engine whose id a default now ships
  takes the shipped tile for any part it leaves nil, so for it nil cannot
  mean derived. Monograms "DDG", "MDN", "Img" and "Ali" have three
  letters (the brief's own example "Ali" does too); `normalizedMonogram`
  caps at three.

## Cost on the keystroke path

Measured by `benchmarkKeystrokePath` on this Mac (Apple Silicon, macOS 27.2),
mixed inputs averaging 1.7 rows per call, one run each, not a controlled
benchmark:

| | release | debug |
|---|---|---|
| `SearchTable.results(for:into:)` | ~1.6-1.8 µs per call | ~7-11 µs |
| `SearchTemplate.expand` | ~0.12 µs | ~2.3-2.7 µs |
| `URLDetector.detect` | ~0.35 µs | ~0.9 µs |
| `SearchTable.engines(matching:into:)` (19 engines, 1.8 matches per call) | ~0.36-0.39 µs | ~19-21 µs |

`results(for:)` does one O(1) length check, one keyword dictionary lookup, one URL-detection pass, and
per row produced: one template expansion (a single allocation), one
`URL(string:)`, and the title and subtitle strings. Most of the time is
`URL(string:)` and string building; it is not allocation-free. Input that
matches nothing and has no fallbacks produces no rows and no row allocations.

Release figures are from `--filter benchmark` runs; inside a full parallel
`swift test -c release` run they rose to about 0.46 µs and 2.1 µs.

`engines(matching:)` (`benchmarkDiscovery`, same caveats) folds the typed
text once (plain byte lowercasing when it is ASCII; Foundation folding
otherwise), then compares bytes against each engine's precomputed folded
keyword and name words: O(engines × name words × typed length). It allocates
the folded needle and a small match list; the debug figure is dominated by
unspecialised generic code and is not representative.

## Default engines

Templates were written from memory and **could not be fetched or tried** (no
network in this build). **Every template below is written from knowledge and
unverified**, the four added in table version 2 included. Every one compiles
and encodes correctly; whether the site still answers at that address is
unverified.

| Keyword | Engine | Template | Confidence |
|---|---|---|---|
| `g` | Google | `https://www.google.com/search?q={searchTerms}` | high |
| `w` | Wikipedia | `https://en.wikipedia.org/w/index.php?search={searchTerms}` | high (English only) |
| `yt` | YouTube | `https://www.youtube.com/results?search_query={searchTerms}` | high |
| `maps` | Google Maps | `https://www.google.com/maps/search/?api=1&query={searchTerms}` | high (documented Maps URL form) |
| `img` | Google Images | `https://www.google.com/search?tbm=isch&q={searchTerms}` | medium: Google has been moving to `udm=2`; `tbm=isch` may redirect or stop working |
| `a` | Amazon | `https://www.amazon.com/s?k={searchTerms}` | high (US store) |
| `ebay` | eBay | `https://www.ebay.com/sch/i.html?_nkw={searchTerms}` | **less sure**: long-standing form, US site, not checked |
| `ali` | AliExpress | `https://www.aliexpress.com/wholesale?SearchText={searchTerms}` | **least sure**: the site has also used `/w/wholesale-<terms>.html`; this form may redirect or fail |
| `gh` | GitHub | `https://github.com/search?q={searchTerms}` | high |
| `so` | Stack Overflow | `https://stackoverflow.com/search?q={searchTerms}` | high |
| `ddg` | DuckDuckGo | `https://duckduckgo.com/?q={searchTerms}` | high |
| `wa` | Wolfram Alpha | `https://www.wolframalpha.com/input?i={searchTerms}` | medium-high (older links used `/input/?i=`) |
| `tr` | Google Translate | `https://translate.google.com/?sl=auto&tl=en&op=translate&text={searchTerms}` | medium: target language fixed to English |
| `imdb` | IMDb | `https://www.imdb.com/find/?q={searchTerms}` | medium-high |
| `r` | Reddit | `https://www.reddit.com/search/?q={searchTerms}` | high |
| `hn` | Hacker News | `https://hn.algolia.com/?query={searchTerms}` | medium: written from knowledge, **unverified**; the Algolia UI's own links carry more parameters (`sort`, `type`, `dateRange`) and may expect them |
| `mdn` | MDN | `https://developer.mozilla.org/en-US/search?q={searchTerms}` | high, but written from knowledge, **unverified** (English) |
| `etsy` | Etsy | `https://www.etsy.com/search?q={searchTerms}` | high, but written from knowledge, **unverified** |
| `bing` | Bing | `https://www.bing.com/search?q={searchTerms}` | high, but written from knowledge, **unverified** |

Tiles (colour, monogram, text by the WCAG rule, SF Symbol), chosen to be
recognisably the brand's colour without any logo. Some brand colours were
darkened slightly to reach 4.5:1 (YouTube, AliExpress, DuckDuckGo, Google
Images); the hex values are from memory of each brand, not from brand guides.

| Engine | Colour | Text | Monogram | Symbol |
|---|---|---|---|---|
| Google | `#1A73E8` | white | G | `magnifyingglass` |
| Wikipedia | `#3A3A3C` | white | W | `book.closed` |
| YouTube | `#E00000` | white | YT | `play.rectangle.fill` |
| Google Maps | `#188038` | white | Ma | `map` |
| Google Images | `#D93025` | white | Img | `photo` |
| Amazon | `#FF9900` | dark | Am | `cart` |
| eBay | `#0064D2` | white | eB | `tag` |
| AliExpress | `#D72C04` | white | Ali | `bag` |
| GitHub | `#24292F` | white | GH | `chevron.left.forwardslash.chevron.right` |
| Stack Overflow | `#F48024` | dark | SO | `questionmark.bubble` |
| DuckDuckGo | `#C9472A` | white | DDG | `magnifyingglass` |
| Wolfram Alpha | `#DD1100` | white | WA | `function` |
| Google Translate | `#4285F4` | dark | Tr | `character.bubble` |
| IMDb | `#F5C518` | dark | IM | `film` |
| Reddit | `#FF4500` | dark | R | `bubble.left.and.bubble.right` |
| Hacker News | `#FF6600` | dark | HN | `newspaper` |
| MDN | `#15141A` | white | MDN | `book` |
| Etsy | `#F1641E` | dark | Et | `basket` |
| Bing | `#00809D` | white | B | `magnifyingglass` |

Every symbol name is checked to exist on this Mac by loading it off-screen
(`NSImage(systemSymbolName:)`, no window).

Suggestions templates are shipped for Google, YouTube (both
`suggestqueries.google.com`, `client=firefox`), Wikipedia (`api.php?action=opensearch`)
and DuckDuckGo (`/ac/?type=list`). They are unofficial endpoints, medium
confidence, and nothing in SearchKit calls them. The default fallback list is
Google only.

## Verified by tests (`swift test`, 216 tests, debug and release)

- Mode review (`ModeReviewTests.swift`, kept as written: 2 defect tests that
  now pass and 7 probes) and its fixes (`ModeReviewFixTests.swift`, 14 tests):
  `keywordClashes` agreeing with `store.update` on `= / ~ > ?` and prefixed
  forms, a store's own reserved set, the table-wide form; history off held by
  the history store against a stale engine value, across a reopen, for
  `recent`, re-enabling, `prune` taking engines off the list, a file without
  the list, entries of a switched-off engine dropped on load, the two-argument
  setter followed by `prune` stopping a stale value, `recent(…, in: table)`
  hiding searches at once; a flat override
  keeping the shipped tile (and a colour the user did set); per-part tile
  setters and reset, for shipped and user engines.
  `HardeningTests.overrideWithoutABaseIsUsedWhole` now expects the shipped
  tile parts on top of the user's fields (finding 3 asked for that change), and
  `SearchModeTests.pruneDropsSwitchedOffAndRemovedEngines` checks the stored
  entries instead of the raw text, which now names "wikipedia" in the off
  list.

- Search-engine mode (`SearchModeTests.swift`, 41 tests): the four new
  defaults and their URLs, the original indexes unchanged, defaults already in
  stored form, a user's own `mdn` keeping its keyword over the shipped one;
  hex parsing, WCAG numbers, every shipped and palette tile at 4.5:1 or more,
  the text-colour rule over a colour sweep and its floor, derived monograms
  (12 names), host-based stable derived colours, bad stored values falling
  back, presentation persisted and following the shipped table field by
  field, a version-1 file without the new fields, shipped SF Symbols existing;
  discovery (keyword and word prefixes, ranking, limit, the single-letter
  rule, case/diacritic/width folding, invalid and shadowed engines, empty and
  over-long input, buffer reuse, benchmark); settings defaults, persistence,
  return to defaults, fallbacks, switches on user and shadowed engines;
  history ordering, de-duplication, prefix filter, delete/clear/clear all,
  both bounds, nothing stored (no bytes written) with history off, stored
  searches deleted from the file when history is switched off, prune,
  atomic file beside the engine file, failed save, unusable files kept aside,
  skipped rows, blocked writes, concurrent records; keyword clashes of each
  kind with their exact messages, the table-wide form, the shipped table
  against the app's launcher keywords.
- Existing tests changed for table version 2: `defaultsAreCompleteAndValid`
  now lists 19 engines; `StoreTests` used a user-added "MDN" (id and keyword
  `mdn`) as its custom engine, which now clashes with the shipped one, so its
  fixture is a "Kagi" engine (`kagi`) instead; and
  `userEngineCanStillBeEditedAfterADefaultTableUpdateCollides` builds its "v1"
  table without the shipped MDN. Their assertions are otherwise unchanged.

- Encoding: spaces, `+ & # = % ? /`, quotes and braces, control characters,
  unicode (NFC, CJK, emoji), empty and 10,000-character queries, round trip
  through `URLComponents`, multiple placeholders in path, query and fragment.
  Templates with literal `[ ]`, `|`, non-ASCII, stray `%`, a second `#`, an
  IPv6 or international host: exact expected output, no double encoding, and
  every scalar U+0000–U+024F as a query yields a URL Foundation accepts
  unchanged.
- Template rejection: empty, missing/unknown placeholder, unbalanced braces,
  non-http schemes, placeholder in host or userinfo, missing host, whitespace.
- URL detection: about 45 accepted and 100 rejected forms (file-like and
  bundle names, multi-dot file names, numbers, e-mail, other schemes, bad
  ports and hosts with and without a scheme, nested URLs in a path or query,
  bad IPv4/IPv6), unicode whitespace, over-long input, an IDN host, and 5,000
  random garbage strings.
- Parsing: keyword search, case and whitespace handling, hint, unknown keyword,
  empty input, URL rows, fallback configuration, collisions, invalid engines,
  the input cap (at, over, multi-byte, buffer cleared).
- All 19 defaults present with the stated keywords, valid, and unique.
- Validation: duplicate, reserved, whitespace, length, URL-like keywords,
  empty fields, bad templates.
- OpenSearch: a typical document, prefixed namespaces, `<Param>` children
  (encoding, joining, fragments, placeholders), media-type parameters, UTF-16,
  parameter resolution, 13 error cases, malformed XML, DTD/entity refusal in
  UTF-8 and UTF-16 (BOM, LE, BE), oversized text, a 80 KB inline image.
- Store: persistence in a temporary directory, only changes stored, edits
  surviving a changed default table field by field (edited, untouched and
  cleared fields; a vanished default; an override without a base), restore
  one/all, validation on edit, editing an engine that shadows a default,
  re-adding an id with a stale removal, failed save leaving state unchanged,
  corrupt/newer/partly malformed files with the bytes preserved, edits refused
  after a failed load or a failed preserve, concurrent edits and reads.

- Second review: template length/placeholder limits at and over the bound and
  the worst-case expansion size; hostile `<Param>` brace runs of five shapes
  at 200 KB (timed); OpenSearch candidate choice; a DOCTYPE refused in 16
  encodings under 52 encoding/label combinations, plus the two UCS-4 byte orders
  Foundation cannot produce, declarations outside the allow-list and
  non-markup bytes; two stores on one storage keeping each
  other's edits (in memory and through `FileSearchStorage` in a temporary
  directory), a hand edit of the file picked up, unusable foreign bytes kept aside,
  edits refused while the storage cannot be re-read or nothing can be kept,
  one `load()` per edit and none per keystroke; a storage without a preserve
  step; restoring a default shadowed by a user engine; 10 valid and 24
  malformed IPv6 literals, underscore hosts, localhost spellings, scheme
  case; validator/detector agreement; invisible keyword characters; the
  garbage test now reaches the explicit-scheme branch.

`ReviewRegressionTests.swift` and `SecondAdversarialReviewTests.swift` hold the
cases from two adversarial reviews (public API only); `HardeningTests.swift`
and `SecondReviewFixTests.swift` cover the fixes. Three older tests were
changed because the second review asked for the opposite behaviour:
`https://exa_mple.com` is now accepted (the bare form is still rejected), an
uppercase scheme is now lowercased, and the "unreadable storage" test double
becomes readable once it has been overwritten (a storage that can never be
read is, by design, never written).

## NOT verified

- **That any default URL actually returns search results today** (needs the
  network and a person). eBay, AliExpress and Google Images are the most
  likely to need correcting.
- The suggestions endpoints: reachability, response format, terms of use.
  Fetching and parsing suggestions is not implemented here at all.
- OpenSearch documents from real sites; the tests use hand-written documents.
- Localised sites (non-US Amazon/eBay, non-English Wikipedia): the user edits
  the template.
- Titles and subtitles are English strings built here, with no localisation.
- The URL-detection heuristic against real typing habits: the TLD and
  "looks like a file" lists are hand-written, and the `.app` trade-off above
  is a judgement call.
- International hosts rely on Foundation's IDNA conversion (one case tested).
- `FileSearchStorage` against the app's real support directory (exercised only
  in temporary directories).
- Two processes saving at the same instant. The re-read before each edit is
  check-then-write with no file lock, so one of two simultaneous saves can
  still be lost. Two stores in one process taking turns is tested; a true
  race is not.
- What `XMLParser` does with a DOCTYPE that carries an external identifier.
  No test feeds it one (it could trigger a load). The kit relies on refusing
  every DOCTYPE before parsing, in the encodings it accepts, and on
  `shouldResolveExternalEntities = false`.
- That the encoding allow-list covers every real OpenSearch document; a site
  serving, say, Shift_JIS with non-ASCII text is refused.
- The timings above under real typing, alongside the rest of the pipeline.
- Integration with the app: the adapter that turns `SearchResult` into rows
  and performs the open is not part of this kit.
- Search-engine mode: the brand colours (from memory, not brand guides), how
  the tiles look rendered, the derived palette's taste, the HN template's
  behaviour, and whether discovery's word rules feel right while typing. The
  app is not yet wired to any of the new API. Its own tests that assume 15
  engines or add a custom `mdn` engine will need updating.
