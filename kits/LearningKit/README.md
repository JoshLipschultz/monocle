# LearningKit

The launcher's memory of what the user picks. If you type "ch" and Chess is
the first result, but you keep arrowing down to Google Chrome, LearningKit
learns that "ch" means Google Chrome.

It is a pure-logic Swift package (Foundation and Synchronization only, Swift 6
language mode, no third-party dependencies, no AppKit). It re-ranks the
engine's top-K. It does not match text or launch anything.

## What it does

1. **Pick store.** It is keyed by the exact normalised query, then by item id.
   Each entry holds a count, the time of the last pick, and the query's run
   state: who owns the override, which item is in the current run, and how
   long the run is.
2. **Growing boost and hard override.** Each pick of X for q gives X a boost
   for q that grows and then saturates: 0.5, 0.75, 0.875, and so on. After X
   is picked for q twice in a row, X becomes the **hard override** and is
   ranked first for q whatever its text score. It stays first until a
   *different* item is picked for q twice in a row. One stray pick does not
   flip it (anti-flapping). The override owner is stored apart from the run,
   so this survives a restart.
3. **Neighbour carry.** A learned boost also reaches the prefixes and
   extensions of q, up to 3 characters away, weighted `0.5^distance`. Learning
   "ch" helps "c" and "chr" at half strength and "chro" at a quarter.
   Learning "chrome" helps "chr" at an eighth. Carried boosts combine by
   maximum, never by sum, and never create an override.
4. **Global usage (frecency).** Each item has one decayed score and one
   timestamp, with a 30-day half-life. Nothing is recomputed on a schedule.
   The usage bonus is capped below one "clear text margin", so heavy use alone
   can never beat a clearly better text match. It only breaks near-ties.
5. **Forget.** You can forget one (query, item) pair, along with the
   neighbouring learned queries that would still boost it there. You can also
   forget one item everywhere, remove every item that matches a predicate
   (items that have disappeared), or reset everything.
6. **Listing** for a settings screen: the learned picks with counts, dates and
   override flags, and the usage entries with their decayed scores.
7. **Persistence.** The store is compact, versioned JSON in a directory you
   inject. Writes are atomic and debounced. Corrupt bytes are set aside as
   numbered `.corrupt-N` copies (the newest 3 are kept). A read I/O error turns
   writes off so a good file is never overwritten. Oversized files are
   refused. Stale entries are evicted and the size is bounded.
8. **The keystroke path.** `adjust(query:candidates:)` re-scores and re-orders
   the engine's top-K in place.

## API

```swift
import LearningKit

// Once, at launch (reads the file synchronously; do this off the main thread
// if you like, it takes a few milliseconds for a large store).
var config = LearningConfig(clearTextMargin: 16)   // your engine's "clearly better" gap
let store = LearningStore(
    config: config,
    storage: FileLearningStorage(directory: appSupport.appendingPathComponent("Learning")))
// store.loadOutcome tells you .empty / .loaded / .recovered / .readFailed

// Every keystroke, after the engine produced its top-K:
var rows = engineTopK.map { Candidate(id: $0.path, textScore: $0.score, kind: $0.isApp ? .app : .file) }
store.adjust(query: typedText, candidates: &rows)
// rows is now in final order; rows[i].score, .learnedBonus, .usageBonus, .isOverride

// When the user actions a result (Return, or an action from the Tab list):
store.recordPick(query: typedText, item: chosen.id)

// Settings / Forget:
store.learnedPicks()            // [LearnedPick] most recent first
store.usageEntries()            // [UsageEntry] highest score first
store.forget(query: typedText, item: id)
store.forget(item: id)
store.removeItems { $0.hasPrefix("/") && !FileManager.default.fileExists(atPath: $0) }  // paths only; see note below
store.resetAll()

// At quit:
try store.flush()
```

Public types: `LearningStore`, `LearningConfig`, `Candidate`, `ItemKind`,
`LearnedPick`, `UsageEntry`, `PickOutcome`, `LoadOutcome`, `QueryNormalizer`,
and the seams `LearningClock` / `SystemLearningClock`, `LearningScheduler` /
`DispatchLearningScheduler`, `LearningStorage` / `FileLearningStorage` /
`InMemoryLearningStorage`, and `LearningStorageReadError`.

### Scoring

M is `clearTextMargin`, the difference in the engine's own score units that
counts as a *clearly* better match. The host must supply it, because the kit
does not know the engine's scale. For each candidate:

```
score = textScore + learnedBonus + usageBonus
learnedBonus = M * boostWeight * b         b in 0...1, max(exact, carryFactor^d * neighbour)
             b(exact) = (1 - (1 - boostGrowth)^count) * 2^(-age / boostHalfLife)
usageBonus   = M * usageWeight * s / (s + usageHalfSaturation)   s = decayed usage, usageWeight <= 0.9
```

The override owner, if it is among the candidates, goes first, and its score
is raised to at least one M above every other candidate. The rest are ordered
by score, then kind (app, file, other), then their incoming order (the sort is
stable). Scores in the output are monotone with the order, so a host that
re-sorts by score keeps the same order. An override whose item is missing from
the candidates does nothing and is kept.

### Constants (all in `LearningConfig`, each documented in the source)

| Constant | Default | Why |
|---|---|---|
| `clearTextMargin` | required | The engine's scale is unknown to the kit; every bonus is a multiple of it |
| `overrideRunLength` | 2 | "After the same pick twice running it becomes the top result"; the same count of a different item is needed to take it away |
| `boostWeight` | 2 margins | One pick adds one margin: enough to pass a slightly better match, not a much better one |
| `boostGrowth` | 0.5 | Boost 0.5, 0.75, 0.875 and so on: each pick helps, the first the most, and it saturates |
| `boostHalfLife` | 90 days | The kit's own choice: an old habit fades unless reinforced. The override never decays |
| `carryFactor` | 0.5 | Half strength per character of distance |
| `maxCarryDistance` | 3 | Beyond 3 the share is at most 1/16 and the queries are different words |
| `maxExtensionsScanned` | 32 | Bounds the work for a 1-letter query that has many learned extensions; the earliest-learned are scanned |
| `usageHalfLife` | 30 days | From the spec |
| `usageHalfSaturation` | 3 picks | A few recent uses separate an item from an unused one; heavy use cannot run away |
| `usageWeight` | 0.5 margins (ceiling 0.9) | Tie-breaker-sized by construction: always less than one margin |
| `maxQueryBytes` | 64 | Real queries are short; this bounds keystroke work and file size |
| `maxItemIDBytes` | 4096 | Anything longer is malformed |
| `maxPicksPerQuery` | 8 | Nobody habitually picks more than a few things for one abbreviation; the override owner is never evicted |
| `maxQueries` / `maxUsageItems` | 2000 / 5000 | Bound memory and file size; when exceeded, the oldest or lowest tenth is evicted in one pass |
| `learnedLifetime` | 365 days | A learned query not picked for a year is dropped, which also cleans up items that disappeared |
| `minimumUsageScore` | 0.01 | One pick decays to this in about 200 days |
| `debounceInterval` | 2 s | A burst of picks costs one write; at most 2 s of learning is at risk without `flush()` |
| eviction batch | one tenth | Evicting a tenth at once makes the O(n log n) eviction rare instead of once per pick at capacity |
| `LearningModel.maxCount` (internal) | 1,000,000 | Ceiling on counts, run lengths and usage scores so corrupt files cannot overflow; the boost saturates long before |
| `QueryNormalizer.maxInputBytes` (internal) | 4096 | Typed text longer than this is not even normalised |
| `FileLearningStorage.maxBytes` | 8 MB | Larger files are refused (set aside), never parsed |
| `FileLearningStorage.keptCorruptCopies` | 3 | Earlier corrupt files are not destroyed by a later one, and the copies stay bounded |

### Normalisation

`QueryNormalizer.normalize` trims surrounding whitespace, lower-cases, and
converts to NFC. Inner whitespace is kept. "CH", " ch " and "Ch" all share
learning. Item ids are compared with `String` equality, so the NFC and NFD
spellings of a path are the same item.

### Cost

These figures come from `swift test -c release --filter BenchmarkTests` (and the debug equivalent) on this machine (Apple Silicon,
Swift 6.4). The store holds about 1,500 learned queries and 3,400 usage
items, with 60-byte path ids, and the query has an override plus prefix and
extension neighbours. Each figure includes the cost of copying the input
array (about 0.3 µs).

| Call | debug | release |
|---|---|---|
| `adjust`, K = 50, "ch" (override and neighbours) | 24 µs | **6.6 µs** |
| `adjust`, K = 50, "c" (many learned extensions) | 36 µs | **9.8 µs** |
| `adjust`, K = 50, query with no learning | 19 µs | 3.2 µs |
| `adjust`, K = 50, non-ASCII query | 23 µs | 6.4 µs |
| `recordPick` | 4 µs | 0.6 µs |
| write of the whole store (off the caller's thread), about 600 KB | 15 ms | 8 ms |

Per keystroke, `adjust` does the following:
- It normalises the query in a reused buffer, with no allocation for ASCII.
- It makes at most 1 + `maxCarryDistance` exact hash probes, plus one probe
  of the extension index that scans at most `maxExtensionsScanned` keys.
- It makes two dictionary lookups per candidate and calls `exp2` once per
  candidate that has usage.
- It runs an in-place stable insertion sort: about K²/4 comparisons, or about
  600 for K = 50.

It holds the store's lock for the whole call. Writes take only an O(1)
copy-on-write snapshot under that lock, and they prune and encode outside it.
When a write pruned something and nothing changed in the meantime, the pruned
copy replaces the live model (an O(1) swap), so expired entries also leave
memory during a long session.

## Tests

`swift test` (debug) and `swift test -c release` both run 61 tests in 12
suites through the public API only (no `@testable`). The tests use a fake
clock, a fake scheduler, in-memory storage and temporary directories.

**Verified by tests:**
- The 'ch' → Chess / Google Chrome scenario, step by step: text order first.
  After one pick, Chrome overtakes a match one margin better but not one two
  margins better. After two picks it is the override and beats even a huge
  text lead. One Chess pick does not flip it back; two do.
- The boost grows and saturates, with exact values.
- Anti-flapping for A,A / A,A,B / A,A,B,A,B / A,A,B,C,B / A,A,B,B /
  A,B,A,B / A / A,A,A,B,B,B,A. Each is checked live and again after a save
  and reload, including the run state.
- An override absent from the candidates does nothing and is kept. The
  override is per exact query and is not carried to neighbours. The returned
  scores are monotone with the order.
- Neighbour carry: exact factors at distances 1, 2 and 3 in both directions,
  nothing at distance 4, combination by maximum and not by sum, non-ASCII
  distance counted by character, carry switched off, and the bounded
  extension scan.
- Usage: 10,000 picks cannot beat a match one margin better (even with
  `usageWeight` set to 50, which is clamped). Usage breaks ties, apps come
  before files on equal scores, and the order is otherwise stable.
- Decay over simulated months:
  - Usage halves every 30 days.
  - Recent use overtakes old heavy use after 4 months.
  - The learned boost halves in 90 days while the override holds.
  - Entries older than a year, and faded usage, are pruned on reload.
  - A clock that runs backwards does no harm.
- Forget: a pair with its neighbours, a pair alone, an item everywhere,
  removal of disappeared items by predicate, and reset. Forget and reset
  write promptly (delay 0) and stay forgotten after a reload.
- Listing contents and order.
- Bounds: picks per query (the override survives), learned queries, and
  usage items.
- Persistence:
  - A round trip of picks, override, run state and usage.
  - Deterministic, compact output.
  - 11 kinds of corrupt or mis-shaped file recover and are set aside exactly
    once.
  - Random byte flips and truncations never crash.
  - An unknown version is set aside.
  - Damaged entries are dropped one by one.
  - Future timestamps and huge counts are clamped.
  - A read I/O error disables writes.
  - An oversized file is refused.
  - Set-aside copies are numbered and bounded (3 of 5 are kept).
  - The real `FileLearningStorage` works in a temporary directory and leaves
    no stray temporary file behind.
- Debounced writes:
  - A burst of picks gives one write.
  - `flush` writes at once and only when the store is dirty.
  - A mutation during a write leaves the store dirty.
  - A failed write is reported and retried.
  - A pending write is dropped once the store is released.
  - The real `DispatchLearningScheduler` writes in the background (to a
    temporary directory).
- Malformed input: empty or over-long ids and queries, NaN and infinite text
  scores, duplicate candidates, empty candidate lists, NFC and NFD ids, and
  sanitised bad configuration.
- Concurrent `adjust` and `recordPick` from 8 tasks.
- A measured micro-benchmark. It prints figures and asserts only a loose
  sanity bound.

**Not verified:**
- *No heap allocation in `adjust`* is a property of the design (reused
  buffers, an in-place sort, and lookups with existing strings), not
  something the tests measure. Non-ASCII queries do allocate, in Foundation's
  normalisation. If the caller's array is shared, Swift copies it once.
- The figures come from one machine, measured in a test process, not in the
  app under real typing.
- Whether the default constants *feel* right (`boostWeight`, the 90-day boost
  half-life, the carry factor) needs a human using the launcher.
- `clearTextMargin` has to be chosen against the real engine's scores. The
  tests use a toy scale.
- Behaviour with the real Application Support folder, real file permissions,
  a full disk, or a crash during an atomic write (the kit relies on
  `Data.write(options: .atomic)`).
- `removeItems(where:)` with real filesystem existence checks.

## Integration notes for the launcher

- **Construction:** create one `LearningStore` at launch with
  `FileLearningStorage(directory: <Application Support>/Monocle/Learning)`
  and a `LearningConfig(clearTextMargin:)` tuned to the engine. Log
  `loadOutcome` and surface `.readFailed` (learning will not be saved this
  session).
- **Per keystroke:** after the engine fills its top-K, map the rows to
  `[Candidate]` (id = file path or bundle id, as used everywhere else) and call
  `adjust(query:candidates:)` with the raw typed text. Use the resulting order
  and `score`. This is synchronous and takes about 6–10 µs in release for
  K = 50. Keep the array uniquely owned (build it fresh, or reuse one buffer)
  to avoid a copy.
- **On action:** call `recordPick(query:item:)` with the typed text at the
  moment of actioning (Return, or an action chosen from the Tab list), not on
  selection changes. Usage-only picks (an empty query, or browsing) are fine.
- **Forget UI:** add a "Forget" action to the Tab action list that calls
  `forget(query:item:)`, and a settings pane listing `learnedPicks()` with
  per-row Forget, "Forget this item everywhere" (`forget(item:)`) and "Reset
  learning" (`resetAll()`).
- **Disappeared items:** ids that are bundle ids are not paths. Never test
  them with `fileExists`, or every app would be forgotten. When the index
  notices that an app or file is gone,
  call `forget(item:)`. Alternatively, run `removeItems(where:)` occasionally
  off the main thread with a cheap existence check. The predicate runs under
  the store's lock, so it should not stat thousands of files there. Collect
  the ids with `learnedPicks()` and `usageEntries()`, check them outside, then
  call `forget(item:)`. Stale items also age out after a year.
- **Threads:** every method is thread-safe and synchronous. Writes run on
  `DispatchLearningScheduler`'s private utility queue.
- **Quit:** call `try store.flush()` in `applicationWillTerminate`. Pending
  debounced writes hold the store weakly and are dropped if it is released
  first.
- **Seams to fake:** `LearningClock` (time), `LearningScheduler` (when writes
  run) and `LearningStorage` (where bytes go).
