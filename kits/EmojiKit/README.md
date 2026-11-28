# EmojiKit

Emoji and symbol search for the Monocle launcher: type a name, get matching
emoji and text symbols, Return gives the string to copy or insert.

Pure logic. No GUI, no network, no pasteboard, no `UserDefaults`, no system
reads at run time. The data is a table generated from this Mac's own emoji
resources and compiled into the library. The only side effect is one small
usage file, written through an injected storage protocol.

- 1,912 emoji (base forms; skin tones are derived, not listed) and 184 text
  symbols: arrows, maths, currency, punctuation, and key glyphs (⌘ ⌥ ⌃ ⇧ …).
- Search over names and keywords: whole word, word start, substring.
- 13 categories (the picker's eight, plus five for text symbols).
- Skin tones with a remembered default and a remembered per-emoji choice.
- Recently and frequently used emoji, persisted in a directory you pass in.

Requires macOS 15 or later (it uses `Synchronization.Mutex`), Swift 6 language
mode, Foundation only, no dependencies.

## API

```swift
import EmojiKit

// Once, at launch. Building the bundled index takes about 8 ms the first time
// it is touched, so touch it off the keystroke path.
let searcher = EmojiSearcher(storage: FileEmojiStorage(directory: appSupportDirectory))

// Per keystroke. Synchronous; about 0.03 ms for a typical query (see Cost).
let rows = searcher.search("thumbs up", limit: 50)
rows[0].string        // "👍🏽" if medium is the remembered tone; always one grapheme cluster
rows[0].entry.name    // "thumbs up"
rows[0].entry.category

// On Return: copy or insert rows[0].string yourself, then tell the kit.
// Pass the string that was shown, not entry.string: the tone it carries is
// taken as the user's choice for that emoji.
searcher.recordUse(of: rows[0].string)

// Tab on a row: the six skin-tone forms, or one element if there are none.
searcher.variants(of: rows[0].entry)       // ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"]
searcher.recordUse(of: "👍🏿")              // picking a form remembers it for that emoji
searcher.setDefaultSkinTone(.medium)       // for every tone-capable emoji

searcher.search("")                        // recents, newest first, then the most popular
searcher.search("👍🏽")                     // an emoji or symbol as the query finds its entry
searcher.recents(limit: 30)
searcher.frequentlyUsed(limit: 30)
searcher.forgetUse(of: "👍")
searcher.clearHistory()
searcher.persistenceError                  // nil, or why the usage file was not read or is not being saved
```

| Type | What it is |
|---|---|
| `EmojiSearcher` | The thing the app wraps. Search plus skin-tone and usage memory. `Sendable`, thread-safe. |
| `EmojiResult` | A row: `entry`, `string` (tone applied), `score`. |
| `EmojiEntry` | `string`, `name`, `category`, `keywords`, `supportsSkinTone`, `popularityRank`. |
| `EmojiIndex` | The immutable index. `EmojiIndex.bundled`, `search(_:limit:)`, `search(_:limit:into:)`, `entry(for:)`, `entries(in:)`, `categories`, `variants(of:)`. Use it directly if you want search without usage. |
| `EmojiCategory`, `EmojiSkinTone` | Enums. `EmojiCategory.title` is an English header; `isTextSymbol` separates symbols from emoji. |
| `EmojiText` | Grapheme-safe helpers: `applying(_:to:)`, `base(of:)`, `skinTone(of:)`, `lookupKey(_:)`. |
| `EmojiStorage`, `EmojiClock` | The two injected seams. Real ones: `FileEmojiStorage(directory:)`, `SystemEmojiClock`. `InMemoryEmojiStorage` keeps nothing on disk. |
| `EmojiTable` | The table format and its parser, for custom tables. |

The trigger (":" or a keyword) is the host's business: pass the text after
it. Leading and trailing colons and underscores are ignored anyway, so
`:thumbs_up:` works.

## Matching and ranking

The query is split into words. Case, accents and punctuation are ignored;
apostrophes are dropped ("o'clock" is "oclock"); "&" in a name is the word
"and". Every word must match the entry, except filler words (below). A word
scores by its best hit, and the entry's score is the sum:

| Hit | Score |
|---|---|
| equals a word of the name | 100 (+2 if it is the first word) |
| starts a word of the name | 75 to 85 by how much of the word is typed (+2 if first) |
| equals a keyword | 60 |
| starts a keyword | 40 |
| inside a name word (3+ letters only) | 25 |
| inside a keyword (3+ letters only) | 12 |

Then: +60 if the query is the whole name, +15 if a query of two or more words
is the start of the name, up to +40 for the system's popularity rank (falling
with the logarithm of the rank), and up to +60 for your own use (use count
fading with a 30-day half-life, as in SPEC §13). Ties keep table order.

**Filler words** (a, an, and, the, of, with, in, on, for, to, or) are optional
when the query has any other word: where one matches it adds a quarter of its
score, and where it does not it costs nothing. So "trinidad and tobago" finds
"flag of Trinidad & Tobago", and a row never vanishes while "and" is being
typed. A query made only of filler words ("a", "the") is matched normally.
"st" finds names with "saint".

So "heart" gives ❤️ first because it is the most popular emoji with "heart"
as a name word; use 💔 a few times and it moves ahead; a year later it has
faded back. Usage and popularity only reorder matches: they never add an
entry the text does not match.

This is deliberately not the app's subsequence matcher (SPEC §5): emoji names
are short English phrases with keywords, where prefix and word matching is
what people expect and subsequence matching mostly adds noise. The "typed
this, picked that" memory of SPEC §13 is the app's layer and is not here.

Queries without letters or digits:

| Query | Result |
|---|---|
| Blank: empty, or only whitespace, punctuation, control and format characters, variation selectors (" ", ":", a non-breaking space from ⌥Space, a full-width colon, a lone joiner) | `EmojiIndex`: the most popular entries. `EmojiSearcher`: recents, newest first, then the most popular. |
| A listed emoji or symbol ("👍🏽", "—", "$") | That entry. |
| Several ("👍👍 🚀") | Each listed one, once, in order. |
| Anything else with content ("∰", "+", a lone skin-tone modifier or regional indicator, a mixed-tone pair) | Nothing. |

There is one definition of blank (the internal `EmojiFold.isBlank`), used by both types.

Only the first 256 Unicode scalars of a query are looked at, and of those the
first 96 bytes of letters and 8 words. A limit of zero or less returns nothing.

## Cost

Measured by `BenchmarkTests` on this Mac (Apple Silicon, macOS 27.2.1,
Swift 6.4), `swift test -c release -Xswiftc -enable-testing`, median of 300
runs, limit 50:

| Operation | Release | Debug |
|---|---|---|
| Build the bundled index (once) | 7.8 ms | 20 to 30 ms |
| Query "he" / "heart" / "h" | 30 to 35 µs | 0.5 to 0.7 ms |
| Query "thumbs up" / "flag france" / "trinidad and tobago" | 25 to 82 µs | |
| Query "smiling face with" (3 words) | 80 to 93 µs | |
| Query with no match ("zzzzqq") | 12 µs | |
| One common letter: "a" / "e" (the slowest single word) | 105 / 150 to 175 µs | |
| Eight one-letter words: "a b c d e f g h" / "e e e e e e e e" (worst case found) | 300 to 360 / 475 µs | |
| Blank query | under 1 µs (index); 2 µs (searcher, 5 recents); 1.3 µs (searcher, 300 recents) | |
| An emoji as the query; several emoji | under 1 µs; 2 µs | |
| Accented query ("côte d’ivoire") | 38 µs | |
| A 1,000,000-character paste | 28 µs (ASCII), 47 µs (non-ASCII) | |
| `recordUse`, 5 entries of history, in-memory storage | 14 µs | |
| `recordUse`, 300 entries (the cap): in memory / `FileEmojiStorage` in a temp directory | 0.55 ms / 0.75 to 0.8 ms (worst 1.1 ms) | |
| `EmojiSearcher.init` with a 300-entry file (decode, normalise) | 0.7 ms | |

Debug figures are from plain `swift test` and are only indicative.

How it works: every entry's folded name and keywords sit in one flat byte
buffer (215 KB). A query is one linear pass over that buffer per query
word, using `memchr` to jump to candidate positions. Per keystroke the index
allocates only the result array, and nothing if you reuse your own buffer with
`EmojiIndex.search(_:limit:into:)`; the query is folded into stack memory.
`EmojiSearcher.search` additionally allocates the `EmojiResult` array and one
string per tone-capable result when a skin tone is set. A query with
non-ASCII letters takes a slower path that folds accents with Foundation
(about 40 µs in total). A query longer than 256 bytes is first cut to 256
scalars (one small allocation), so the cost does not grow with a paste.

A one-letter query costs more than a longer one because every occurrence of
that letter in the 215 KB buffer is a candidate; "e" is the most frequent.
Every query median measured stays under half a millisecond (worst single run
0.6 ms); a pick or the load at launch can take up to about 1 ms.

`recordUse`, `setDefaultSkinTone`, `forgetUse` and `clearHistory` update
memory under a short lock (the same one `search` takes to read its snapshot),
then encode and write the usage file synchronously on the calling thread,
outside that lock: an atomic write of a JSON file of at most 300 entries.
A search on another thread never waits for the disk. If two picks race, the
older state is never written after the newer one. They run on a pick, never
per keystroke; most of the half millisecond at the cap is JSON encoding.

## Where the data comes from

Everything is read-only, from this Mac, at generation time. Found and used, all
under `/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources/`:

| File | What it gave |
|---|---|
| `emojimeta.dat` | The ordered list of 4,142 emoji strings (base forms and their skin-tone variants), a popularity rank for 823 of them, upper-case Unicode names for some, and the link from each variant to its base. Undocumented binary; the layout was worked out by inspection and is described on `EmojiMetaParser`. Every offset is bounds-checked. |
| `en.lproj/AppleName.strings` | Friendly English names ("thumbs up", "flag of France") for all 1,912 entries. |
| `SearchModel-en/document_index.plist` | Weighted English search terms per emoji (for 1,874 entries), keyed by the record number in `emojimeta.dat`. |

Derived from that:

- **Entries.** Every record that carries no skin-tone modifier is an entry.
  That includes the twelve hair-style emoji (👩‍🦰 👨‍🦱 🧑‍🦳 🧑‍🦲 …), which the
  system links to 👩 / 👨 / 🧑 as if they were variants although they have
  their own names, search terms and skin tones. A test checks that every
  string in the system list resolves to an entry, apart from the exclusions
  listed below (3,838 resolve, 304 are excluded).
- **Skin tones.** An entry is tone-capable only if all five forms that
  `EmojiText.applying` produces are strings the system lists as variants of
  that same emoji: 328 entries. A test re-checks every one against the system
  list.
- **Categories.** The resources have no category field. The first 1,284
  records are in the picker's order, so eight anchor emoji split them into the
  picker's groups. The 628 emoji outside that block are assigned by hand-written
  rules in `CategoryRules.swift` (flags, people, code-point ranges). Those are
  a best effort, not a system fact; a few will differ from Apple's picker.
- **Flags** also get their two-letter region code as a keyword ("fr"), and
  names with "Saint" get "st".

Left out on purpose:

- Unqualified duplicates ("☺" beside "☺️"): merged into the qualified form.
- 👨‍🤝‍👨, 👩‍🤝‍👩, 👩‍🤝‍👨 and 🫱‍🫲: the system keeps these long forms only as bases
  for mixed-skin-tone pairs; they draw the same as 👬 👭 👫 🤝.
- Mixed skin tones for pairs (one tone per person). The kit applies one tone
  to everyone in an emoji.
- Skin tones for 💑 and 💏 (the system spells their variants as different
  sequences) and for 👪 (listed by the system, never offered by its picker).
- So these strings from the system list have no entry and `entry(for:)`
  returns nil for them (304 of 4,142): the four long forms above with their
  tone pairs, and the per-person spellings the system uses for toned couples,
  kisses, bunny-ear pairs and wrestlers (🧑‍❤️‍🧑, 🧑‍❤️‍💋‍🧑, 🧑‍🐰‍🧑, 👨‍🐰‍👨, 👩‍🐰‍👩,
  🧑‍🫯‍🧑, 👨‍🫯‍👨, 👩‍🫯‍👩 with tones). Their default forms 💑 💏 👯 🤼 … are entries.

Found and not used:

- `SearchModel-en/term_index.plist` and the `_stemmed` variants (inverse and
  stemmed forms of the same data), `SearchEngineOverrideLists/en.plist`
  (hand-pinned results for a few dozen queries), `equivalences.plist`,
  and the other languages' names and search models.
- Not examined (binary or unrelated to search): `emoji.dat`, `emoji.bitmap`,
  `LocaleData-en.dat`, `Emoticons.dat`, `monochrome_symbol.dat`,
  `monochrome_symbolmeta.dat`, and in `en.lproj` `Voiceover.strings`,
  `TextToSpeech.stringsdict` and the Genmoji description strings.
- `EmojiFoundation.framework` and `CharacterPicker.framework` hold no emoji
  names, keywords or category lists in their resources (anchor strings, text
  effects and category icons only).
- `/usr/share/icu/icudt78l.dat` is present; nothing was read from it directly
  (Foundation's region names come from ICU).
- `/usr/share/unicode` does not exist on this Mac.
- `CharacterPalette.app` has category lists for scripts and symbol blocks but
  none for emoji.
- `CFStringTransform` to Unicode names was not needed: the Swift standard
  library's `Unicode.Scalar.Properties.name` gives the same names.

The **text symbols** are a hand-picked list in `SymbolCatalog.swift`, with
each character's Unicode name words added as keywords. A symbol whose name an
emoji already has is marked "(text)", as in "down arrow (text)" for ↓.

### Fallback

Each resource is optional on its own. Names fall back from `AppleName.strings`
to `emojimeta.dat`'s names to Unicode scalar names. Without the search model
there are no keywords beyond the names. Without `emojimeta.dat` the builder
enumerates emoji from Unicode properties alone: scalars with the Emoji
property, keycaps, flags for the 259 region codes that have an emoji flag
(a fixed list: Foundation also names regions such as EZ and QO that have
none), and the six fixed sequence flags (rainbow, transgender, pirate,
England, Scotland, Wales). That gives 1,668 emoji plus the 184 symbols, with
no other ZWJ sequences, no popularity and coarse categories. The run-time library never reads
`/System`: if the resources vanish, the checked-in table keeps working.

### Rebuilding the table

```sh
cd kits/EmojiKit
swift run emojikit-generate --output Sources/EmojiKit/Generated/BundledEmojiTable.swift
```

It reads the resources above, writes that one file, and prints what it used.
`--resources <dir>` points it at another directory. The table header records
the macOS build; `BundledTableFreshnessTests` regenerates in memory and
compares with the checked-in table when the build matches, and prints a note
instead when it does not (after a macOS update, rerun the generator).

## Usage file

`<directory>/emoji-usage.json`, version 1, keyed by emoji string (not table
position, so regenerating the table keeps your history):

```json
{"defaultSkinTone":3,"skinTones":{"👍":5},"usage":{"🚀":{"count":4,"last":800000000,"score":2.7,"seq":12}},"version":1}
```

`seq` is the pick order (higher is newer). Recents sort by it and not by the
timestamp, so a clock that steps back cannot reorder them. `last` and `score`
drive the 30-day fade. Every key is optional when reading; a file from before
`seq` existed orders by `last`.

What the file on disk means for a run:

| At launch | This run | The file |
|---|---|---|
| No file | Fresh start | Created on the first change |
| Read fails (`load` throws: permissions, a sync hiccup) | Fresh start in memory; `persistenceError` stays set | **Never written in this run**, so the history is back next launch |
| Written by a newer version (`version` > 1) | Same | **Never written** by this build |
| Readable but not a usage file (empty, not JSON, wrong types, version 0) | Fresh start; `persistenceError` says so | Replaced on the next save |
| A good file | Loaded | Rewritten on each change |

A failed save is reported by `persistenceError` and the state stays in memory
for the run; the next successful save clears the error.

On load the data is made safe: scores and counts are clamped (a stored
`1e300` or `Int.max` cannot overflow anything later), negative or non-finite
entries are dropped, a `last` more than a day in the future is pulled back to
now, unknown skin-tone values are dropped, keys that name the same entry
("👍" and "👍🏽", "☺" and "☺️") are merged under the entry's own string, and
anything beyond 300 entries is trimmed. Keys the table does not know are kept
as they are.

At the cap, a pick evicts the entry with the lowest faded score, never the
one just picked.

`recordUse(of:)` accepts exactly one listed emoji: an entry's own string (with
or without its variation selector) or one of the forms `variants(of:)`
returns. It returns false and records nothing for text, two emoji, a stray
modifier, a tone on an emoji without tones, or mixed tones.

## What the tests verify

`swift test`: 118 tests in 17 suites, about six seconds in debug.

- **Lookups:** "thumbs up", "heart", "flag france", "france", "command key",
  "em dash", "euro sign", keyword aliases ("cmd", "backspace", "gbp"), case,
  accents ("côte d’ivoire"), shortcode punctuation, prefixes, substrings, the
  two-letter rule, every-word-must-match, sorting, limits, an emoji as the query,
  filler words ("trinidad and tobago", "heart and", "st lucia"), the hair-style
  emoji ("bald", "curly hair", "woman with red hair").
- **Scoring tiers** on a small hand-made table, independent of system data.
- **Malformed queries:** empty, whitespace, control characters, NUL, lone
  ZWJ / variation selector / skin-tone modifier / regional indicator, tag
  characters, other scripts, full-width letters, 10,000-character and
  3,000-emoji strings, a 1,000,000-character paste, a cut inside a ZWJ
  sequence, limits of -5, 0 and `Int.max` on every query kind (including the
  blank query with history, which used to trap), the blank predicate
  character by character, and symbols or several emoji as the query.
- **Table integrity:** parses with no issues; no empty names; no duplicate
  strings; names unique except Apple's own repeat ("fountain pen" for 🖋️ and
  ✒️); every entry and every skin-tone form is exactly one grapheme cluster;
  six distinct forms that round-trip to the base; categories populated and
  grouped; keywords folded; render and parse round-trip, including CRLF and
  old Mac line endings and an entry whose string is "#"; **completeness**:
  every string in this Mac's `emojimeta.dat` resolves through `entry(for:)`
  except the documented exclusions (skipped if the file is missing or the
  table is from another macOS build).
- **Skin tones:** variation selector replaced by the modifier (☝️, 🕵️‍♂️);
  both people toned in 🧑‍🤝‍🧑 but not the handshake; default tone; per-emoji
  choice; tone ignored where unsupported; every synthesized form exists in the
  system's list.
- **Recents and frequency:** order, deduplication, fading with a fake clock,
  forget, clear, the 300-entry cap (a new pick always stays; an oversized file
  is trimmed), a clock that goes backwards (order kept, also across a save),
  a future-dated entry, two keys for one entry merged into one row.
- **`recordUse` input:** every form the kit produces is accepted for every
  tone-capable entry; twenty kinds of string it does not produce are rejected
  and leave no tone behind.
- **Persistence:** in memory and in a temporary directory (creates nested
  directories, writes only its own file); a dozen kinds of corrupt file
  (replaced); a file made unreadable with mode 000 in a temporary directory,
  one failed read, and newer-version files (none of them written to: the save
  count stays zero); files with keys missing; extreme stored values (three of
  which used to trap, run as exit tests); storage that always fails;
  concurrent use from eight tasks, after which the file holds the latest
  state.
- **Builder:** the binary parser against truncation, bad offsets, bad UTF-8
  and 300 rounds of random and mutated bytes; a build from a fake resource
  directory; each resource missing in turn; garbage resources; the pure-Unicode
  fallback (only real flags, plus the six sequence flags); a base-linked
  record without a tone becoming its own entry; missing category anchors; the
  symbol catalog.
- **Benchmarks:** printed, with only generous sanity bounds.

`AdversarialReviewTests.swift` holds the reviewer's tests, unchanged apart
from one print string; `ReviewFixTests.swift` holds the tests added with the
fixes.

## What is not verified

- **How anything looks.** No emoji was drawn. That every string renders as a
  single glyph in the system font, in particular the newest emoji and the
  skin-tone forms, needs a human to look. The tests show only that each is
  one grapheme cluster and that the system lists it.
- **The meaning of the undocumented fields.** That the rank in `emojimeta.dat`
  is popularity is an inference (😂 is 1, ❤️ is 2, 😭 is 5). The search-model
  weights are used only to order keywords. Other fields are ignored.
- **Categories of the 628 emoji outside the picker-ordered block** against Apple's picker: hand-written
  rules, spot-checked, not compared entry by entry.
- **Ranking quality** beyond the listed lookups. The weights, the filler-word
  list and the quarter score for a filler word are a first setting, untested
  on real typing. Some natural phrases still find nothing because no entry
  has both words ("salt and pepper": 🧂 has no "pepper" keyword).
- **Other languages.** Names and keywords are English only.
- **A future macOS.** The parser fails cleanly on a changed `emojimeta.dat`
  and the builder falls back, but that path has only been run on fakes.
- **`FileEmojiStorage` in the app's real directory**, and two processes
  writing the same usage file (last writer wins).
- **A usage file that stays unreadable.** Nothing is saved while `load`
  throws, by design; if that persists across launches the history never
  persists until the file is fixed or removed. The host should surface
  `persistenceError`.
- **A wrong system clock.** Pick order is safe from it. The fade is not: a
  pick stamped while the clock was far ahead is pulled back to "now" at the
  next launch, and picks made while it was far behind fade early once it is
  corrected.
- **Integration.** The app adapter, the trigger, copying or inserting the
  string, and latency from a real key press are the app's side.
