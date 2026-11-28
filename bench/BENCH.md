# Phase 0 engine benchmark — exact definition

Throwaway. Every arm implements exactly this, single-threaded, and must
reproduce the checksums in `data/expected_<corpus>.jsonl`.

## Corpus file (`data/<corpus>.bin`, little-endian)
- `u32 count`
- `u32 offsets[count+1]` (byte offsets into the blob; name i = blob[offsets[i]..offsets[i+1]])
- blob bytes (raw UTF-8 names, no separators). Max name length 255.
Entry id = index i. mmap or read the file once, outside the timed region.

## Preprocessing (outside the timed region, allowed to build side arrays)
- `lower[b]`: ASCII A–Z → a–z, every other byte unchanged. Matching compares lower(name byte) to query byte. Queries are lowercase ASCII.
- Class of an ORIGINAL byte: UPPER (A–Z), LOWER (a–z and every byte ≥ 0x80), DIGIT (0–9), DELIM (everything else, i.e. space and all ASCII punctuation/control).
- `bonus(i)` for position i of a name:
  - i == 0 → 10
  - class(i-1) == DELIM and class(i) != DELIM → 8
  - class(i-1) == LOWER and class(i) == UPPER → 7
  - class(i-1) != DIGIT and class(i) == DIGIT → 6
  - otherwise 0
  (first matching rule wins, in this order)
- Prefilter mask (64-bit) per name: bit (c - 'a') for each lowered byte a–z, bit 26 + (c - '0') for digits, bit 36 for any other byte. Query mask built the same way. A name can match only if (nameMask & queryMask) == queryMask.

## Match
A name matches iff the query is a subsequence of the lowered name.

## Score A: best alignment (`best`)
Let n = name length, m = query length, NEG = a very negative sentinel.
M[j][i] = best score of an alignment of query[0..j] whose j-th char is matched at name position i (NEG if lower(name[i]) != query[j]).
E[j][i] = max over k ≤ i-2 of ( M[j][k] − (3 + (i − k − 2)) ), i.e. the best score ending at k with the gap up to i penalised: first skipped byte −3, each further skipped byte −1.
- E[j][i] = max( E[j][i-1] − 1, M[j][i-2] − 3 ), with E[j][0] = E[j][1] = NEG (terms with negative indices are NEG; NEG must never be allowed to wrap).
- M[0][i] = 16 + bonus(i)                         when name[i] matches query[0]
- M[j][i] = 16 + bonus(i) + max( M[j-1][i-1] + 6, E[j-1][i] )   for j ≥ 1 (NEG if both terms are NEG)
- score = max over i of M[m-1][i]. No penalty for bytes before the first or after the last matched char.

## Score B: greedy (`greedy`)
Positions p[0..m): p[0] = leftmost i with name[i] == query[0]; p[j] = leftmost i > p[j-1] matching query[j].
score = Σ_j (16 + bonus(p[j])) + Σ_{j≥1} ( p[j] == p[j-1]+1 ? +6 : −(3 + (p[j] − p[j-1] − 2)) ).

## Top-K and checksum
- Keep the best K = 50 matches ordered by (score descending, name length ascending, id ascending). Selection happens INSIDE the timed region (bounded heap or equivalent; do not sort all matches).
- checksum = FNV-1a 64-bit (offset 0xcbf29ce484222325, prime 0x100000001b3) over these bytes in order: match_count as u32 LE; then for each of the top-K in order: id as u32 LE, score as i32 LE. Printed as 16 lowercase hex digits.

## Variants each arm times (per corpus, per query)
- `best+mask`, `best` (no prefilter), `greedy+mask`, `greedy`
Any arm may add extra clearly-labelled variants (e.g. an off-the-shelf library); those need no checksum.

## Timing
- Queries: the lines of `data/queries.txt`.
- Warm up 3 runs, then N timed runs of the whole query (scan + score + top-K): N = 200 for corpora under 100k entries, 30 otherwise. Monotonic clock. Report min, median, p99 in microseconds.
- Single thread, release/optimised build, native CPU allowed. State exact compiler flags in the output header.

## Output
One JSON object per line on stdout:
`{"impl":"swift-unsafe","corpus":"real","variant":"best+mask","query":"ps","matches":1234,"checksum":"…","min_us":1.0,"med_us":1.1,"p99_us":1.5}`
Run as: `<binary> data/real.bin data/queries.txt real` (same for synth500k).
