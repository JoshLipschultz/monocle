# LearningKit

Monocle's memory of what the user picks. Pure Swift (Foundation only), Swift 6
language mode, no dependencies. The launcher wraps it in a thin adapter.

It does three things:

1. **Learns abbreviations from picks.** If you type `ch`, Chess is first, and
   you arrow down to Google Chrome, Chrome gets a boost for `ch`. Pick it
   twice in a row and it becomes the **hard override** for `ch`: ranked first
   whatever the text score. It loses that only when a *different* item is
   picked for `ch` twice in a row (anti-flapping).
2. **Carries weaker boosts to neighbouring queries.** Learning `ch` helps `c`
   and `chr` (half strength) and `chro` (a quarter). Only boosts carry; the
   hard override applies to the exact query only.
3. **Keeps a global usage score per item** (frequency + recency, 30-day
   half-life), used as a tie-breaker that can never by itself beat a clearly
   better text match.

## API

```swift
import LearningKit

let store = LearningStore(
    storage: DirectoryStorage(directory: appSupportURL),  // injected directory
    clock: SystemClock(),                                 // injected clock
    scheduler: DispatchScheduler())                       // save debounce
// store.loadStatus: .noFile / .loaded / .repaired / .corruptMovedAside / ...

// Per keystroke: make sure learned items are in the engine's top-K...
let learned = store.learnedItems(for: query)   // overrideID + boostedIDs
// ...then re-rank the top-K in place (final order + scores).
var rows: [Candidate] = engineTopK.map {
    Candidate(id: $0.path, textScore: $0.score, kind: $0.isApp ? .app : .file)
}
store.adjust(query: query, candidates: &rows)
// rows[i].score / .learnedBoost / .usageBonus / .isOverride

// On Return:
store.recordPick(query: query, itemID: rows[selected].id)

// Forget / reset:
store.forget(query: "ch", itemID: chromePath)   // one association (returns false if none)
store.forget(itemID: chromePath)                // one item everywhere
store.forgetItems { !FileManager.default.fileExists(atPath: $0) }  // vanished items
store.resetAll()   // also deletes moved-aside copies; returns their removal error, if any

// Settings screen:
store.learnedPicks()   // [LearnedPick]: query, itemID, count, lastUsed, isOverride
store.usage()          // [ItemUsage]: itemID, decayed score, lastUsed

// On quit:
try store.flush()
```

`LearningStore` is a `Sendable` final class guarded by one `Mutex`; every call
is short. `LearningTuning` holds every constant (below).

### Scoring

For each candidate:

```
score = textScore + learnedBoost + usageBonus
learnedBoost = max over contributing queries of
               pickBoostMax * unit * (1 - 0.5^count) * carryPerStep^distance
usageBonus   = frecencyBonusMax * unit * s / (s + frecencySaturation)
               where s = stored usage * 2^(-elapsed / halfLife)
```

Contributing queries are the exact query (distance 0), its prefixes and its
extensions up to `maxNeighbourDistance` characters away. Every neighbour the
bounded trie walk reaches is considered; when there are more than
`maxNeighbourQueries`, the ones kept are the nearest, then the strongest habit
(highest pick count in that query), then the most recently used query. So in
a mature store with dozens of learned `c...` queries, the habit `chr` ->
Chrome still carries to `c`. The exact query never counts against the cap. Taking the maximum
rather than the sum keeps the boost bounded. The exact query's override owner,
if it is among the candidates, is placed first with `score = best other + 1 unit`.
Remaining ties break on `ItemKind.rawValue` (apps before folders before files),
then on the incoming order (the sort is stable). A NaN text score ranks last
(reported score `-infinity`).

**Queries are normalised** the same way on both paths: lower-case, NFC, runs
of whitespace collapsed to one space, trimmed. Diacritics are kept.

**Override owners outside the top-K:** `adjust` can only reorder what it is
given. For one- or two-letter queries the engine's top 50 may not contain the
learned item, so the adapter should call `learnedItems(for:)` and make sure
those ids are in the candidate list. Without that, "ranked first regardless of
text score" holds only when the engine returned the item at all.

**Forget and neighbours:** `forget(query:itemID:)` removes the pick for that
exact query only. Picks of the same item under a neighbouring query (say
`chr`) still carry a weaker boost to `ch`. It returns false when there was no
exact pick to remove (the row was boosted only by a neighbour), so the adapter
can offer `forget(itemID:)` instead.

**Items that disappeared** simply never appear among candidates and cost
nothing; they age out (or `forgetItems(where:)` removes them).

**Item ids are compared byte for byte** (UTF-8), not with Swift's
canonical-equivalence `==`. That keeps the hot path flat for decomposed (NFD)
file names, which is what APFS/FileManager return for accented, Japanese or
Korean names. Consequence: an NFC and an NFD spelling of the same path are two
different items, so the adapter must pass the spelling its index holds to
both `recordPick` and `adjust` (it naturally does).

### Cost

`adjust` (release build, ASCII query, K = 50): normalise the key into a stack
buffer, one walk of a byte trie (exact entry and prefixes in one pass, a
bounded breadth-first walk of at most 256 nodes for extensions, then keeping
the best 16 neighbours by a bounded insertion), one byte-wise hash lookup per
candidate id (ids are interned to integers; cost independent of Unicode form),
integer compares against at most (1 + 16) x 8 picks per candidate, and a
stable in-place insertion sort.
No heap allocation once warm, if `candidates` is uniquely referenced.
Non-ASCII queries allocate a few small strings during normalisation. K > 64
uses the standard library's sort (allocates). Debug builds are about 10x
slower and do allocate (unspecialised generics, boxed captures).

Measured on the target machine (Apple Silicon, macOS 27.2.1), store near its
caps (2,000 queries, ~5,000 path-length ids), query hitting exact + override,
prefix and extensions, order reset each iteration:

| Call (release: `swift test -c release -Xswiftc -enable-testing`) | median | p99 |
|---|---|---|
| `adjust` K=50, query `ch` (exact + override + prefix + extensions) | 8.8 us | 10.8 us |
| `adjust` K=50, query `c` (widest neighbour fan-out) | 9.3 us | 11.8 us |
| `adjust` K=50, query with no learned entry | 8.2 us | 10.5 us |
| `adjust` K=50, all 50 ids ~100-byte NFD paths (`Société Générale/...`) | 9.6 us (ASCII twin: 9.5) | |
| `adjust` K=50, non-ASCII query `café` (mean, incl. reset) | 9.4 us | |
| `learnedItems(for: "ch")` / `("c")` (mean; allocates its result) | 1.0 / 2.4 us | |
| `recordPick` near caps (mean) | 0.2 us | |

Heap allocations in warm `adjust` calls: **0** in release, for ASCII ids
(1,000 calls) and for NFD ids (0 extra per call versus ASCII ids of the same
shape, measured in a child process). Counted with libmalloc's `malloc_logger`
hook on the test thread; a control loop confirms the hook sees allocations,
and the test fails (rather than passing silently) if the hook is unavailable.
Most of the `adjust` time is hashing the 50 path-length ids and the sort.

**Where these claims are checked:** only by the release run,
`swift test -c release -Xswiftc -enable-testing`, which asserts zero
allocations and a median under 50 us (the brief's budget). Plain
`swift test` is an unoptimised debug build: `adjust` takes about 80-140 us
median there and allocates (~950 per call, closure contexts and unspecialised
generics), so the allocation tests show as *skipped* and the latency test
only checks a loose sanity bound. The done check is both commands.

If a mutation lands while a background save is writing its snapshot, that
mutation copies the store's arrays once (copy-on-write). That is on the pick
path, never the keystroke path: the save snapshot does not hold the hot-path
scratch buffers.

## Constants (`LearningTuning`) and why

Boosts are in **units** of `scoreUnit`, the smallest text-score gap the engine
considers "clearly better", so retuning the scorer does not silently change
how strong learning is.

| Constant | Default | Why |
|---|---|---|
| `scoreUnit` | 8 | One word-boundary bonus in an fzf-v2-style scorer. The adapter sets the real value. |
| `pickBoostMax` | 3 units | `boost(n) = 3(1 - 0.5^n)`: 1.5, 2.25, 2.625 ... One pick lifts an item over a rival up to 1.5 units ahead; a single stray pick cannot bury a clearly better habitual match. |
| `overrideRun` | 2 | "After the same pick twice running it becomes the top result" (SPEC §13); also the run another item needs to take over (anti-flapping). |
| `carryPerStep` | 0.5 | Neighbour one character away gets half, two get a quarter: always weaker than the exact query. |
| `maxNeighbourDistance` | 2 | A third step would be worth 1/8, below the usage tie-breaker: cost without effect. |
| `maxNeighbourQueries` | 16 | Bounds the per-candidate work for a one-letter query in a large store. Kept: nearest, then strongest, then most recent. Clamped to 0...1,024. |
| `frecencyHalfLife` | 30 days | User requirement; Alfred uses a 4-week window. Stored as one decayed value + timestamp: nothing recomputed daily. |
| `frecencyBonusMax` | 0.5 units | Strictly below one unit (clamped < 1), so usage alone never beats a clearly better text match. |
| `frecencySaturation` | 10 | Decayed count at half the bonus: ~daily use sits near the cap, monthly use gets a nudge. |
| `maxQueries` | 2,000 | Years of new abbreviations; about 0.6 MB of JSON at all caps with ~100-byte paths (measured). |
| `maxPicksPerQuery` | 8 | The visible rows; the override owner is never the one evicted (unless the cap is 1). |
| `maxItems` | 5,000 | Apps plus the files a person actually opens. When over: unreferenced items go first, then items only picked (not owning an override), least used first; override owners go last. |
| `evictionTarget` | 0.9 | Evict to 90% of a cap so index rebuilds are amortised. |
| `maxQueryAge` | 365 days | A query, or a single pick inside a query, this much older than the user's latest activity is dropped at compaction (never a query's override owner or run holder). Measured against `min(now, newest stored timestamp)`, so a long absence or a launch with a wrong clock never wipes learning. |
| `frecencyFloor` | 0.01 | One use decays to this after ~200 days; unreferenced items below it are dropped. |
| `maxQueryBytes` | 64 | Longer text is not an abbreviation; not learned (usage still counts). |
| `maxItemIDBytes` | 1,024 | PATH_MAX on macOS. Longer ids are ignored. Also bounds the worst-case file to ~6 MB, under `maxFileBytes`. |
| `saveDebounce` | 2 s | Bursts cost one write; at most 2 s lost on a crash (`flush()` on quit). |
| `maxFileBytes` | 8 MB | ~13x the file the caps produce with realistic paths, above the ~6 MB worst case. A larger file is treated as corrupt, not read; the store never *writes* a larger one (the saved snapshot is trimmed first, see Persistence). |

Out-of-range values (NaN, infinities, negative, zero half-life, `Int.max` /
`Int.min` in the integer fields) are sanitised to safe ones.

### Internal constants

| Constant | Value | Why |
|---|---|---|
| `maxCount` (pick count, run length ceiling) | 1,000,000 | Far beyond real use; keeps Int32 arithmetic overflow-free. |
| `maxUsage` (usage score ceiling) | 1,000,000 | Same, for the decayed usage value. |
| `QueryNormalizer.maxRawBytes` | 1,024 | Bounds the stack buffer of the allocation-free normaliser; longer raw input is not learned. |
| Insertion-sort threshold | 64 | K = 50 is the engine's top-K; insertion sort is allocation-free and ~600 compares there. Above 64 the stdlib sort is used. |
| Extension walk node budget | `max(32, maxNeighbourQueries x 16)` = 256 | Bounds trie nodes visited for a one-letter query, independent of store size (at most 16,384 with the cap clamp). |
| Scratch capacities | budget + distance + 2 contributions, budget walk nodes | Reserved once so a warm `adjust` never grows them. |
| Quarantine copies kept per tag | 3 (`DirectoryStorage.quarantineCopies`) | A second failure never destroys the first copy; bounded so it never grows for ever. |
| Write-trim rounds | 16 (items only for the first 4) | Converges in one or two rounds in practice; ends at worst in an empty file. |
| Usage bonus clamp | 0.999 units | Enforces "strictly below one unit" even if `frecencyBonusMax` is set higher. |
| Neighbour distance clamp | 0...8 | A sanity bound; useful values are 0-3. |
| Quarantine tag | alphanumerics, at most 16 | Keeps the moved-aside file name safe (`learning.<tag>.json`). |

## Persistence

`learning.json` in the injected directory: compact JSON, schema `version: 1`
(layout documented in `Persistence.swift`), item ids stored once and referenced
by index, timestamps in whole seconds. Writes are debounced through the
injected scheduler, serialised, and atomic (temp file + rename). A failed
write keeps the changes pending, records `lastSaveError`, and retries on the
next change or `flush()`.

On write, if the encoded file would exceed `maxFileBytes` (only possible with
pathological ids or raised caps), the *saved snapshot* is compacted to
proportionally smaller caps (least valuable items first, override owners
last) and re-encoded until it fits, so the store never writes a file it will
refuse to read. The live store is not trimmed.

On load:
- **Malformed entries** (bad types, NaN/negative values, out-of-range
  indexes, duplicate ids or queries, empty keys, oversized picks lists) are
  dropped one by one: `.repaired(droppedEntries:)`, and the cleaned file is
  saved back.
- **Timestamps are never rewritten.** Ones ahead of this launch's clock are
  kept as stored and clamped only when read (decay uses `max(0, now - t)`, the
  listing shows `min(t, now)`), so one launch with the clock behind cannot
  corrupt history, and one with the clock ahead cannot make everything stale
  (staleness is measured against the newest stored activity, see `maxQueryAge`).
- **Unparseable file, wrong schema, or over `maxFileBytes`**: moved aside to
  `learning.corrupt.json`, store starts empty: `.corruptMovedAside`. Earlier
  copies rotate to `learning.corrupt.1.json` and `.2.json` (the newest three
  are kept; a fourth failure deletes the oldest).
- **Newer schema version**: moved aside to `learning.v<N>.json` (same
  rotation) so a downgrade never destroys it: `.newerVersionMovedAside`.
- `resetAll()` deletes the moved-aside copies too, since they hold typed queries.
- When trimming a query's picks to `maxPicksPerQuery`, the override owner is kept.
- **Unreadable, or cannot be moved aside**: store starts empty and *never
  saves*, so it cannot overwrite data it could not read: `.unreadable`.
- Stale queries, stale picks inside live queries, and dead items are
  compacted away (load, forget, and when a pick crosses a cap).

## Verified by tests (`swift test`: 104 tests, 2 skipped in debug; release: all 104)

- The exact `ch` -> Chess / Google Chrome scenario, step by step: boost after
  one pick, override after two, stray pick ignored, habit change after two.
- Anti-flapping sequences (X X; X X Y; X X Y X Y X ...; X X Y Y; X Y X Y),
  configurable run length, boost growth and saturation.
- Neighbour carry: prefix and extension, distance 1 and 2, none at 3 or off
  the chain, unknown typed query, multi-byte characters measured in
  characters, max-not-sum, fan-out bound, carry never displaces an exact
  override; which neighbours are kept when over the cap (nearest, then
  strongest, then most recent; independent of insertion order), the strongest
  habit still carrying to a one-letter query among 18 learned `c...` queries.
- Usage: half after 30 days, months of simulated use and disuse, single stored
  value, backwards clock never inflates, reads never mutate, maximal usage
  never beats a one-unit better match but breaks near-ties.
- Forget one pair / one item everywhere / predicate / reset-all, with
  renumbering staying consistent; forget leaves neighbour carry and reports it.
- Ranking edges: empty input, unsorted input, kind ties, stability, NaN and
  infinite scores, duplicate ids, missing override owner, K > 64 fallback,
  insane tuning values including `Int.max` / `Int.min` integer fields.
- Item identity: byte-wise ids, a bridged (non-contiguous) NSString id
  matching its native twin, NFC and NFD spellings as distinct items.
- Normaliser: rules, NFD -> NFC, and the allocation-free ASCII path agreeing
  byte for byte with the general path (randomised).
- Persistence: round trip (in memory and via `DirectoryStorage` in a temp
  directory), run state survives reload, debounce coalescing, failed writes
  retry, timer after reset or after the store is released, eleven kinds of
  corrupt file, newer version preserved, unreadable file never overwritten,
  per-entry repair, stale data dropped relative to the latest activity, a
  long absence keeping everything, a launch with the clock two years behind
  or 400 days ahead not erasing learning, stored timestamps never rewritten,
  stray picks expiring inside an active query (owner kept), size caps and
  their eviction order (owner kept on load trim and on item-cap eviction),
  file size at the caps, writes trimmed to the read limit, quarantine
  rotation keeping earlier copies, `resetAll` deleting only our copies.
- The real `DispatchScheduler` + `SystemClock` saving to a temp directory, and
  a concurrency smoke test (8 threads mixing `adjust`, `recordPick`,
  `forget`, `flush` against `DirectoryStorage` in a temp directory, then a
  consistent reload).
- Micro-benchmarks (printed); in release, median < 50 us asserted and zero
  allocations asserted for ASCII and NFD ids.

## Integration notes (for the launcher adapter)

- **Create one store at launch**, off the main thread if convenient (reads
  the file synchronously; typically KBs, < 1 ms):
  `LearningStore(storage: DirectoryStorage(directory: <App Support>/Monocle/Learning), clock: SystemClock(), scheduler: DispatchScheduler(), tuning: t)`.
  Set `t.scoreUnit` to the real scorer's "clearly better" gap. Surface
  `loadStatus` in logs (`.unreadable` means learning will not be saved this run).
- **Per keystroke** (any thread; one short internal lock): call
  `learnedItems(for: query)` and make sure `overrideID` and `boostedIDs` are
  in the engine's top-K (add them with their real text score if the engine
  cut them), then `adjust(query:candidates:&rows)` on a uniquely referenced
  array you reuse between keystrokes. Display `rows` in that order.
- **Item ids** must be the same byte spelling everywhere (the index's stored
  path or bundle id); do not re-normalise them in the adapter. Make them
  native contiguous Swift strings when building the index
  (`id.makeContiguousUTF8()`, once per item, not per keystroke): a bridged
  NSString id still works but is hashed through a slower byte-by-byte path.
- **On Return / open**: `recordPick(query: typedQuery, itemID: rows[selected].id)`
  with the raw typed text (the kit normalises). An empty query only updates usage.
- **On quit**: `try? store.flush()` (writes are otherwise debounced 2 s on a
  private utility queue; the injected `DispatchScheduler`).
- **Vanished items**: when the index reports deletions call
  `forget(itemIDs:)`; occasionally (e.g. daily, on a background queue)
  `forgetItems { !FileManager.default.fileExists(atPath: $0) }` for path ids
  (the predicate runs outside the lock).
- **Settings screen**: `learnedPicks()` (query, item, count, last used,
  override flag) and `usage()`; per-row "forget" is `forget(query:itemID:)`
  (returns false if the row was boosted only by a neighbour; offer
  `forget(itemID:)`), "forget everywhere" is `forget(itemID:)`, "reset" is
  `resetAll()` (also deletes moved-aside copies).
- Protocols to implement only if the defaults do not fit: `LearningStorage`
  (`read(maxBytes:)`, atomic `write`, `quarantine(tag:)`,
  `discardQuarantined()`), `LearningClock`, `LearningScheduler`.

## Not verified

- **The engine's real score scale.** `scoreUnit = 8` is an assumption until
  the scorer is final; the adapter must set it.
- **How it feels.** Whether 1.5 / 2.25 units and the 0.5 carry match the
  user's expectations needs a human using the launcher.
- **`DirectoryStorage` in the real Application Support folder** (only
  temporary directories were used), including behaviour under sandboxing,
  full disks or iCloud-synced folders. A crash mid-write relies on
  `Data.write(options: .atomic)`; not simulated.
- The zero-allocation and latency claims are measured for release builds of
  this package (ASCII queries; ASCII and NFD ids), via libmalloc's
  `malloc_logger` hook; not for the app's build settings, and not for ids
  that arrive as bridged NSStrings (hashed byte by byte through the slower
  non-contiguous path; correct, not benchmarked).
- **Clock skew, residual cases:** if the user *picks* during a launch whose
  clock is far ahead, those picks are stamped in the future; they are shown
  as "now" and their usage does not decay until real time catches up. A pick
  made while the clock is far ahead and a cap is crossed in that same session
  can still compact by that wrong clock.
- **Neighbour walk budget:** the walk below the typed query visits at most
  256 trie nodes (breadth first, so every distance-1 neighbour is reached
  first). Under a prefix with more than ~256 learned nodes within two
  characters, distance-2 neighbours beyond the budget are not considered;
  which ones are reached then depends on trie order. Not reachable at the
  default caps in tests, but possible in a very large store.
- Stale picks are removed at compaction (load, forget, cap), not the moment
  they turn stale; between launches a stray pick keeps its boost.
