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
store.resetAll()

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
extensions up to `maxNeighbourDistance` characters away. Taking the maximum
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

### Cost

`adjust` (release build, ASCII query, K = 50): normalise the key into a stack
buffer, one walk of a byte trie (exact entry and prefixes in one pass, a
bounded breadth-first walk for extensions), one hash lookup per candidate id
(ids are interned to integers), integer compares against at most
(1 + 16) x 8 picks per candidate, and a stable in-place insertion sort.
No heap allocation once warm, if `candidates` is uniquely referenced.
Non-ASCII queries allocate a few small strings during normalisation. K > 64
uses the standard library's sort (allocates). Debug builds are about 10x
slower and do allocate (unspecialised generics, boxed captures).

Measured on the target machine (Apple Silicon, macOS 27.2.1), store near its
caps (2,000 queries, ~5,000 path-length ids), query hitting exact + override,
prefix and extensions, order reset each iteration:

| Call (release: `swift test -c release -Xswiftc -enable-testing`) | median | p99 |
|---|---|---|
| `adjust` K=50, query `ch` (exact + override + prefix + extensions) | 8.3 us | 10.7 us |
| `adjust` K=50, query `c` (widest neighbour fan-out) | 8.6 us | 11.3 us |
| `adjust` K=50, query with no learned entry | 7.9 us | 9.8 us |
| `adjust` K=50, non-ASCII query `café` (mean, incl. reset) | 9.3 us | |
| `learnedItems(for: "ch")` / `("c")` (mean; allocates its result) | 1.0 / 2.4 us | |
| `recordPick` near caps (mean) | 0.2 us | |

Heap allocations in 1,000 warm `adjust` calls with ASCII queries: **0** in
release (counted with libmalloc's `malloc_logger` hook on the test thread;
a control loop confirms the hook sees allocations). Most of the `adjust`
time is hashing the 50 path-length ids and the sort.

Plain `swift test` is an unoptimised debug build: `adjust` takes about
80-140 us median there and allocates (~950 per call); those figures are not
representative of the app's release build.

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
| `maxNeighbourQueries` | 16 | Bounds the fan-out of a one-letter query in a large store (nearest first). |
| `frecencyHalfLife` | 30 days | User requirement; Alfred uses a 4-week window. Stored as one decayed value + timestamp: nothing recomputed daily. |
| `frecencyBonusMax` | 0.5 units | Strictly below one unit (clamped < 1), so usage alone never beats a clearly better text match. |
| `frecencySaturation` | 10 | Decayed count at half the bonus: ~daily use sits near the cap, monthly use gets a nudge. |
| `maxQueries` | 2,000 | Years of new abbreviations; about 0.6 MB of JSON at all caps (measured). |
| `maxPicksPerQuery` | 8 | The visible rows; the override owner is never the one evicted (unless the cap is 1). |
| `maxItems` | 5,000 | Apps plus the files a person actually opens. Unreferenced, least-used evicted first. |
| `evictionTarget` | 0.9 | Evict to 90% of a cap so index rebuilds are amortised. |
| `maxQueryAge` | 365 days | A taught abbreviation survives a long holiday; older ones are dropped at compaction. |
| `frecencyFloor` | 0.01 | One use decays to this after ~200 days; unreferenced items below it are dropped. |
| `maxQueryBytes` | 64 | Longer text is not an abbreviation; not learned (usage still counts). |
| `maxItemIDBytes` | 4,096 | PATH_MAX. Longer ids are ignored. |
| `saveDebounce` | 2 s | Bursts cost one write; at most 2 s lost on a crash (`flush()` on quit). |
| `maxFileBytes` | 8 MB | ~13x the largest file the caps produce; larger is treated as corrupt, not read. |

Out-of-range values (NaN, negative, zero half-life) are sanitised to safe ones.

### Internal constants

| Constant | Value | Why |
|---|---|---|
| `maxCount` (pick count, run length ceiling) | 1,000,000 | Far beyond real use; keeps Int32 arithmetic overflow-free. |
| `maxUsage` (usage score ceiling) | 1,000,000 | Same, for the decayed usage value. |
| `QueryNormalizer.maxRawBytes` | 1,024 | Bounds the stack buffer of the allocation-free normaliser; longer raw input is not learned. |
| Insertion-sort threshold | 64 | K = 50 is the engine's top-K; insertion sort is allocation-free and ~600 compares there. Above 64 the stdlib sort is used. |
| Extension walk node budget | `max(32, maxNeighbourQueries x 16)` = 256 | Bounds trie nodes visited for a one-letter query, independent of store size. |
| Scratch capacities | 64 contributions, 256 walk nodes | Reserved once so a warm `adjust` never grows them. |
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

On load:
- **Malformed entries** (bad types, NaN/negative values, out-of-range
  indexes, duplicate ids or queries, empty keys, oversized picks lists) are
  dropped one by one: `.repaired(droppedEntries:)`, and the cleaned file is
  saved back. Future timestamps are clamped to now.
- **Unparseable file, wrong schema, or over `maxFileBytes`**: moved aside to
  `learning.corrupt.json` (never deleted), store starts empty: `.corruptMovedAside`.
- **Newer schema version**: moved aside to `learning.v<N>.json` so a
  downgrade never destroys it: `.newerVersionMovedAside`.
- When trimming a query's picks to `maxPicksPerQuery`, the override owner is kept.
- **Unreadable, or cannot be moved aside**: store starts empty and *never
  saves*, so it cannot overwrite data it could not read: `.unreadable`.
- Stale queries and dead items are compacted away.

## Verified by tests (`swift test`, 79 tests)

- The exact `ch` -> Chess / Google Chrome scenario, step by step: boost after
  one pick, override after two, stray pick ignored, habit change after two.
- Anti-flapping sequences (X X; X X Y; X X Y X Y X ...; X X Y Y; X Y X Y),
  configurable run length, boost growth and saturation.
- Neighbour carry: prefix and extension, distance 1 and 2, none at 3 or off
  the chain, unknown typed query, multi-byte characters measured in
  characters, max-not-sum, fan-out bound, carry never displaces an exact override.
- Usage: half after 30 days, months of simulated use and disuse, single stored
  value, backwards clock never inflates, reads never mutate, maximal usage
  never beats a one-unit better match but breaks near-ties.
- Forget one pair / one item everywhere / predicate / reset-all, with
  renumbering staying consistent; forget leaves neighbour carry and reports it.
- Ranking edges: empty input, unsorted input, kind ties, stability, NaN and
  infinite scores, duplicate ids, missing override owner, K > 64 fallback,
  insane tuning values.
- Normaliser: rules, NFD -> NFC, and the allocation-free ASCII path agreeing
  byte for byte with the general path (randomised).
- Persistence: round trip (in memory and via `DirectoryStorage` in a temp
  directory), run state survives reload, debounce coalescing, failed writes
  retry, timer after reset or after the store is released, eleven kinds of
  corrupt file, newer version preserved, unreadable file never overwritten,
  per-entry repair, stale data dropped, size caps and their eviction order
  (owner kept on load trim), file size at the caps.
- The real `DispatchScheduler` + `SystemClock` saving to a temp directory, and
  a concurrency smoke test (8 threads mixing `adjust`, `recordPick`,
  `forget`, `flush` against `DirectoryStorage` in a temp directory, then a
  consistent reload).
- Micro-benchmarks (printed, not asserted tightly) and a zero-allocation
  assertion in release builds.

## Not verified

- **The engine's real score scale.** `scoreUnit = 8` is an assumption until
  the scorer is final; the adapter must set it.
- **How it feels.** Whether 1.5 / 2.25 units and the 0.5 carry match the
  user's expectations needs a human using the launcher.
- **`DirectoryStorage` in the real Application Support folder** (only
  temporary directories were used), including behaviour under sandboxing,
  full disks or iCloud-synced folders. A crash mid-write relies on
  `Data.write(options: .atomic)`; not simulated.
- The zero-allocation claim is measured for release builds of this package
  with ASCII queries, via libmalloc's `malloc_logger` hook; not for the app's
  build settings.
