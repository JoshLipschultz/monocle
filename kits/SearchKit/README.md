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
| `SearchStorage`, `FileSearchStorage`, `InMemorySearchStorage`, `SearchStorageError` | The persistence seam. |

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
  and a corrected URL template still arrives). An override with no `base`, or
  whose default no longer ships, is used whole.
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

## Cost on the keystroke path

Measured by `benchmarkKeystrokePath` on this Mac (Apple Silicon, macOS 27.2),
mixed inputs averaging 1.7 rows per call, one run each, not a controlled
benchmark:

| | release | debug |
|---|---|---|
| `SearchTable.results(for:into:)` | ~1.6-1.7 µs per call | ~7-10 µs |
| `SearchTemplate.expand` | ~0.12 µs | ~2.3-2.7 µs |
| `URLDetector.detect` | ~0.35 µs | ~0.9 µs |

`results(for:)` does one O(1) length check, one keyword dictionary lookup, one URL-detection pass, and
per row produced: one template expansion (a single allocation), one
`URL(string:)`, and the title and subtitle strings. Most of the time is
`URL(string:)` and string building; it is not allocation-free. Input that
matches nothing and has no fallbacks produces no rows and no row allocations.

## Default engines

Templates were written from memory and **could not be fetched or tried** (no
network in this build). Every one compiles and encodes correctly; whether the
site still answers at that address is unverified.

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

Suggestions templates are shipped for Google, YouTube (both
`suggestqueries.google.com`, `client=firefox`), Wikipedia (`api.php?action=opensearch`)
and DuckDuckGo (`/ac/?type=list`). They are unofficial endpoints, medium
confidence, and nothing in SearchKit calls them. The default fallback list is
Google only.

## Verified by tests (`swift test`, 152 tests, debug and release)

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
- All 15 defaults present with the stated keywords, valid, and unique.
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
