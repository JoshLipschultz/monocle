# FileIndexKit

The file-system side of Monocle's file finder. It produces and maintains the list of names; it
is not the search engine. Pure logic: Foundation + CoreServices (FSEvents), no AppKit, no
third-party dependencies, Swift 6 language mode.

What it does:

1. **Crawls** root folders with `getattrlistbulk` (chosen by measurement, below) into a compact
   table: name, parent directory id, kind (file / folder / package), modification date, size.
   Full paths are never stored; they are rebuilt from the parent column.
2. **Exclusion rules as data** (`ExclusionRules`, Codable): hidden entries, packages as leaves
   (extension list + Finder bundle bit), skipped directory names, glob patterns, per-root overrides.
3. **Snapshot** in an injected location: versioned, checksummed, atomic write, loaded with one
   read and one `memcpy` per column, fully validated.
4. **Live updates** from FSEvents with file-level events; the last event id and the volume's
   history UUID are persisted so a relaunch replays what it missed instead of crawling.
5. **Change feed** to a consumer: added / removed / renamed / modified, stable entry ids, batched.
6. **Per-root status** for an index-management screen, including "access denied" as a state.
7. **Unicode**: names stored byte-for-byte as the file system returns them, plus `SearchKey`
   (NFC + case fold).
8. **Rescan on demand** and safe cancellation.

The kit ships no default roots and never expands `~`: which folders to index is the app's decision.

## API

```swift
import FileIndexKit

final class Engine: FileIndexConsumer {
    // Called on the index's private serial queue, in order. Copy what you need and return.
    func fileIndex(_ index: FileIndex, didApply batch: ChangeBatch, view: IndexView) {
        for change in batch.changes {
            switch change {
            case .added(let id):
                view.withNameBytes(of: id) { bytes in /* SearchKey.append(nameBytes: bytes, to: &arena) */ }
            case .removed(let id): break            // tombstone id
            case .renamed(let id, _, _): break      // re-read name / parent from the view
            case .modified(let id): break           // re-read date / size
            }
        }
    }
    func fileIndex(_ index: FileIndex, didUpdateStatus statuses: [RootStatus]) { /* refresh UI */ }
}

var rules = ExclusionRules.standard
rules.globPatterns = ["*.log", "Archive/**/old-*"]
let config = IndexConfiguration(
    roots: [RootConfiguration(path: "/absolute/path/to/Documents"),
            RootConfiguration(path: "/absolute/path/to/Code",
                              overrides: RuleOverrides(removedSkippedDirectoryNames: ["build"]))],
    rules: rules)

let index = FileIndex(
    configuration: config,
    storage: DirectorySnapshotStorage(directory: appSupportDirectory),  // injected
    eventSource: FSEventsSource(),                                       // or nil / a fake
    clock: SystemIndexClock())
let engine = Engine()
index.consumer = engine          // held weakly
index.start()                    // snapshot -> replay or crawl -> watch; returns immediately

index.statuses                   // [RootStatus], never blocks behind a scan
index.rescan(root: nil)          // reconcile all roots against the disk
index.cancelScans()              // stops at the next directory boundary
index.setConfiguration(config)   // add/remove roots, change rules
index.withView { $0.path(of: someID) }
index.stop()                     // cancels, stops watching, saves; no callbacks afterwards
```

| Type | Role |
|---|---|
| `FileIndex` | The orchestrator. `start`, `stop`, `rescan(root:)`, `cancelScans`, `setConfiguration`, `statuses`, `withView`, `saveSnapshot`, `flushEvents`, `waitUntilIdle`, `lastSnapshotError`. Single-use (start once, stop once). |
| `FileIndexConsumer` | The change feed: `didApply batch:view:` and `didUpdateStatus`. |
| `ChangeBatch`, `EntryChange` | `sequence`, `cause` (`.snapshot` / `.scan` / `.events` / `.configuration`), `root`, and the changes in delivery order: removals, renames, additions (parents before children), modifications. |
| `IndexView` | Read access by id: `name`, `withNameBytes`, `parent`, `kind`, `modificationDate`, `size`, `record`, `path`, `appendPath`, `children`, `root(of:)`, `isRoot`, `entryID(forPath:)`, `forEachEntry`, `count`, `idUpperBound`. A value; retaining one past the callback is safe (copy-on-write). |
| `EntryID`, `EntryKind`, `EntryRecord` | `EntryID` is a `UInt32` slot. Stable across renames, moves inside a root, metadata changes and relaunches. May be reused after its `removed` was delivered. |
| `RootStatus` | `state` (`.pending`, `.scanning(entriesSeen:fraction:)`, `.idle`, `.incomplete`, `.accessDenied`, `.missing`, `.failed(errno:)`), `entryCount`, `lastScan`, `unreadableDirectoryCount`, `isWatching`, `lastEventID`. |
| `IndexConfiguration`, `RootConfiguration`, `ExclusionRules`, `RuleOverrides`, `GlobPattern` | What gets indexed. All Codable data. |
| `Crawler`, `CrawlResult`, `CrawlStrategy` | The standalone crawler (`.bulk` or `.fts`), usable without `FileIndex`. |
| `SearchKey` | `make(_:)` and the allocation-free `append(nameBytes:to:)`. |
| Injection points | `SnapshotStorage` (`DirectorySnapshotStorage`, `InMemorySnapshotStorage`), `FileEventSource` / `FileEventStream` (`FSEventsSource`), `IndexClock` (`SystemIndexClock`), `CancellationFlag`. |

### Entries and ids

Each root folder is itself an entry (`parent == nil`, name = canonical root path), so every path
is "walk the parents and join". Roots are canonicalised with `realpath` because FSEvents reports
canonical paths (`/private/var/...`, not `/var/...`); `RootStatus.path` keeps the configured
spelling. Symbolic links are never followed and are reported as `.file`. A root nested inside
another root is indexed once, under the inner root.

### Rules

`ExclusionRules.standard` skips dot-files and `UF_HIDDEN` entries, treats about 45 package
extensions and the bundle bit as leaves, and skips `node_modules`, `.git`, `build`, `target`,
`venv`, `DerivedData`, `Pods`, `__pycache__`, `dist`, `site-packages` and similar (see
`defaultSkippedDirectoryNames`). Skipped directory names are case-sensitive and apply to
directories only. Globs: `*`, `?`, `[a-z]`, `[!x]`, `**`, `**/`; ASCII case-insensitive; a
pattern containing `/` is matched against the path relative to the root, any other against the
bare name. Malformed patterns are taken literally. Changing rules triggers a reconciling rescan
of the affected roots; surviving entries keep their ids.

### How live updates decide what changed

Event flags are treated as hints, never as truth (FSEvents ORs the flags of coalesced events, and
on a case-insensitive volume `lstat` of the old name still succeeds after a case-only rename):

- Events under an excluded name, an excluded glob, or inside a package are dropped after a few
  hash lookups, before any disk access.
- A modify-only event for a known entry costs one `lstat`.
- Any structural event (create, remove, rename, Finder-info or xattr change) marks the *parent
  directory* dirty; each dirty directory is listed once per batch and diffed against the table.
  New folders are crawled to the bottom, vanished folders are removed with their subtree.
- **Rename pairing**: a vanished entry and an appeared entry are the same item when the rename
  event for the old name carries the inode that the new name has on disk (falling back to
  adjacency of the two rename events when the source supplies no inodes). The entry keeps its
  id, and so does everything inside a renamed folder. A rename whose halves arrive in different
  batches, or that crosses roots, is reported as remove + add.
- `MustScanSubDirs` / `UserDropped` / `KernelDropped` reconcile the named subtree recursively;
  `RootChanged`, mount/unmount and `EventIdsWrapped` reconcile the whole root (and for a wrap
  reset the stored event id).
- On relaunch the stored event id is used only if the root's scan was complete, the rules are
  unchanged, the volume's history UUID still matches and the id is not ahead of the system's
  current id; otherwise the root is reconciled by a rescan. Either way ids from the snapshot
  survive. The event id is captured before a scan starts and is persisted in the same atomic
  file as the table, so replay never skips a change; applying an event twice is harmless.

### Snapshot format (version 1, little-endian)

64-byte header (magic `MNCLFIDX`, version, slot count, arena length, metadata length, checksum),
then the columns back to back: mtimes (i64 ns), sizes (u64), name offsets (u32), parents (u32),
name lengths (u16), kinds (u8), the name arena, and a small JSON block with per-root state
(entry id, rules fingerprint, scan-complete flag, last scan, last event id, history UUID).
27 bytes per entry plus the name. Decoding rejects, without trapping: short or truncated files,
wrong magic/version, size or checksum mismatch, bad metadata, out-of-range name ranges, bad
kinds, parents that are missing / not folders / cyclic, orphans, duplicate names. A rejected
snapshot is reported through `lastSnapshotError` and the roots are simply crawled.

## Measurements

Apple Silicon, macOS 27.2.1, `swift test -c release`, warm cache, median of 5 to 7 runs, on a
generated temp tree of 60,360 entries (2,400 generated folders with six subfolders each, files
spread evenly, plus 40 projects containing `node_modules`, `.git` and an `.app`; 60,080 entries
after the standard rules). The benchmark tests print these lines (`[bench]`) on every run and
assert nothing about speed.

| What | Result |
|---|---|
| Crawl, `getattrlistbulk`, standard rules | **82 ms** |
| Crawl, `fts`, standard rules | 108 ms |
| Crawl, `getattrlistbulk`, no rules | 84 ms |
| Crawl, `fts`, no rules | 90 ms |
| `FileIndex` first crawl end to end (walk + table + feed) | 87 ms |
| `FileIndex` rescan with nothing changed (list + diff) | 101 ms |
| Snapshot encode (2.67 MB, 44.4 bytes/entry) | 0.55 ms |
| Snapshot decode + validation + lookup rebuild | 4.0 ms |
| Relaunch from snapshot file, no crawl (read, decode, feed 60k `added`) | 4.6 ms |
| 1,000 creates in one folder, one batch | 1.5 ms |
| 1,000 modify-only events | 1.9 ms |
| 10,000 events under an excluded folder | 6.6 ms (0.66 µs each) |
| `SearchKey.append` for 60,000 names (0.2% non-ASCII) | 1.3 ms (22 ns/name) |

**Choice: `getattrlistbulk`.** It returns name, type, dates, BSD flags, Finder info (bundle
bit), inode and size for a whole directory in a couple of syscalls. `fts` needs one `lstat` per
entry and, to honour the bundle bit, an extra xattr read per directory, which is where the gap
with rules on comes from. Both strategies stay available (`CrawlStrategy`) and are tested to
produce identical output. Two honest caveats: in a debug build the order flips (bulk 156 ms,
fts 140 ms) because the attribute-buffer parsing is unoptimised Swift there; and the cost is
dominated by per-directory syscalls, so it scales with the number of folders more than files
(an earlier tree shape with 12,000 mostly empty folders took 234 ms bulk / 362 ms fts).

Per-keystroke code: nothing in this kit runs per keystroke. The pieces an engine calls while
building its own arena are allocation-free for ASCII names: `IndexView.withNameBytes`,
`SearchKey.append` (22 ns/name; non-ASCII names go through Foundation and allocate) and
`GlobPattern.matches` (iterative, at most two backtrack points, no allocation).

Memory: about 5 MB for 60k entries (27 bytes of columns + 16 bytes of sibling/hash links + one
dictionary slot per entry + the names).

## Verified by tests

82 tests, all against temp directories created by the tests (`swift test`, also passing with
`-c release`):

- **Crawler**: rules applied; both strategies agree with each other and with `lstat` on names,
  kinds, sizes and nanosecond mtimes; bundle bit set through `com.apple.FinderInfo`; `UF_HIDDEN`;
  decomposed Unicode names preserved byte for byte; 250-byte and odd names; symlinks not
  followed; missing root, file as root; unreadable root and subfolder (`chmod 000`, EACCES);
  cancellation; several and nested roots.
- **Rules / globs / search key**: defaults, overrides, fingerprints, Codable round trip and
  malformed JSON; glob classes, `**`, anchoring, malformed and pathological patterns, invalid
  UTF-8; NFC + case folding incl. Hangul, idempotence, byte API equals string API.
- **Table and snapshot**: insert/lookup/move/remove, id reuse, hash chains, arena compaction;
  round trip and determinism; truncation at *every* length; *every* single flipped byte;
  fourteen kinds of structurally corrupt content with a valid checksum (cycles, orphans, bad
  ranges, duplicates); atomic directory storage leaving no temporary files.
- **Index with injected events on real files**: create / modify / delete; coalescing of 300
  events into three changes; rename pairing by inode, by adjacency, and unpaired halves; folder
  rename keeping descendant ids; case-only rename; atomic save keeping the document's id; kind
  change; package-interior and excluded-path events ignored; `MustScanSubDirs` scoped to its
  subtree; root removed and restored (`RootChanged`); event-id wrap; replayed events idempotent;
  globs and per-root overrides; nested roots; configuration changes; access denied as a status
  with other roots unaffected, then granted and revoked; rescan on demand keeping ids;
  cancellation mid-scan leaving a consistent, `.incomplete`, not-persisted-as-complete index
  that a relaunch finishes; `stop()` final and callable from a callback; status readable while
  the index queue is blocked mid-scan; batch chunking; relaunch from a snapshot with replay,
  and with each reason to distrust the history; corrupt snapshots ignored; id reuse under churn.
  A test consumer rebuilds a mirror purely from the feed and checks it against the view after
  every batch (parents before children, no unknown ids, no sequence gaps).
- **Real FSEvents** (temp directories, polling with 30 s timeouts): raw stream delivers
  file-level events carrying inodes and stops cleanly; live create / modify / rename (id kept) /
  delete; trees, packages and excluded folders; a 300-file burst converging in fewer batches
  than files; a real relaunch that catches up from the stored event id with no rescan; a root
  that is created after start and later deleted.

## Not verified

- **TCC privacy denial (EPERM)** on the real Desktop / Documents / Downloads. Tests exercise the
  same code path with `chmod 000` (EACCES); the EPERM branch is handled identically but was not
  triggered, and no prompt behaviour was observed. Whether FSEvents delivers events for a
  TCC-denied root is also untested.
- **The user's real folders** and real-world scale and shape (the measured tree is generated;
  real trees have deeper nesting, longer names and cold caches). Cold-cache crawl time was not
  measured.
- **Event history across a reboot, a purged history or a real event-id wrap.** The decision
  logic is tested with a fake source; the replay itself only across a stop/start within one
  test process, seconds apart.
- **Real dropped-event conditions** (`MustScanSubDirs`, `KernelDropped`) and real mount/unmount:
  only injected.
- **Non-APFS volumes** (network shares, exFAT, case-sensitive volumes): `getattrlistbulk`
  support, inode stability for rename pairing, and history UUIDs were only observed on the
  system volume. There is no automatic fallback to `fts` if `getattrlistbulk` is unsupported;
  such a root would report `.failed(errno:)`.
- **Long-running behaviour**: memory and the FSEvents stream over days, very large batches after
  long sleeps.
- **Integration**: the app adapter, the search engine consuming the feed, and the
  index-management screen do not exist here.

## Known limits

- A move between two roots, or a rename split across two event batches, is remove + add (new id).
- A folder's `modified` change is reported when its listing is re-read and its date changed;
  it is accurate but not guaranteed for every content change.
- Entry names longer than 65,535 bytes are skipped; an index holds at most 2^32 - 1 slots.
- `withView`, `saveSnapshot`, `waitUntilIdle` and `stop` wait for a running scan (or, for
  `stop`, for its cancellation at the next directory boundary).
- Consumer callbacks run on the index queue: a slow consumer delays event processing.
