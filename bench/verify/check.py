#!/usr/bin/env python3
"""Independent checksum check. usage: check.py <results.jsonl> ...  (corpus is read from each line)
Every checksum-bearing line must match data/expected_<corpus>.jsonl on matches AND checksum
("+mask" variants map to the unmasked expected line). Also checks coverage: each impl must have
exactly one line for every (variant, query) of the 4 required variants x all queries."""
import json, os, sys
from collections import Counter, defaultdict

BENCH = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REQUIRED = ["best+mask", "best", "greedy+mask", "greedy"]
queries = [l.strip() for l in open(os.path.join(BENCH, "data/queries.txt")) if l.strip()]
expected = {}
for corpus in ("real", "synth500k"):
    for l in open(os.path.join(BENCH, "data/expected_%s.jsonl" % corpus)):
        d = json.loads(l)
        k = (d["corpus"], d["variant"], d["query"])
        assert k not in expected, k
        expected[k] = (d["matches"], d["checksum"])
assert len(expected) == 2 * 2 * len(queries), len(expected)

bad_total = 0
for path in sys.argv[1:]:
    seen = Counter(); ok = Counter(); bad = []; skipped = Counter()
    impl_corpus = set()
    for ln, l in enumerate(open(path), 1):
        l = l.strip()
        if not l: continue
        d = json.loads(l)
        if d.get("header"): skipped["header"] += 1; continue
        if "checksum" not in d:
            skipped["nochecksum:" + d.get("impl", "?")] += 1; continue
        impl, corpus, variant, q = d["impl"], d["corpus"], d["variant"], d["query"]
        impl_corpus.add((impl, corpus))
        seen[(impl, corpus, variant, q)] += 1
        if variant not in REQUIRED:
            bad.append((impl, corpus, variant, q, "unknown variant with checksum")); continue
        exp = expected.get((corpus, variant.replace("+mask", ""), q))
        if exp is None:
            bad.append((impl, corpus, variant, q, "no expected line")); continue
        if d["checksum"] != exp[1] or d["matches"] != exp[0]:
            bad.append((impl, corpus, variant, q, "got matches=%s checksum=%s want matches=%s checksum=%s" % (d["matches"], d["checksum"], exp[0], exp[1])))
        else:
            ok[(impl, corpus)] += 1
        for f in ("min_us", "med_us", "p99_us"):
            if not (isinstance(d.get(f), (int, float)) and d[f] > 0 and d["min_us"] <= d["med_us"] <= d["p99_us"]):
                bad.append((impl, corpus, variant, q, "bad timing fields")); break
    for (impl, corpus) in sorted(impl_corpus):
        for v in REQUIRED:
            for q in queries:
                c = seen[(impl, corpus, v, q)]
                if c != 1: bad.append((impl, corpus, v, q, "line count %d (want 1)" % c))
    print("%s: %s skipped=%s" % (os.path.relpath(path, BENCH), " ".join("%s/%s ok=%d/%d" % (i, c, ok[(i, c)], len(REQUIRED) * len(queries)) for i, c in sorted(impl_corpus)), dict(skipped)))
    for b in bad: print("  MISMATCH impl=%s corpus=%s variant=%s query=%s: %s" % b)
    bad_total += len(bad)
print("TOTAL problems:", bad_total)
sys.exit(1 if bad_total else 0)
