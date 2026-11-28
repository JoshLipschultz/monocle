#!/usr/bin/env python3
"""summarize.py <results.jsonl>... : median of med_us per impl/variant/query-length bucket."""
import json, sys, statistics as st
from collections import defaultdict
for f in sys.argv[1:]:
    d = defaultdict(list)
    for l in open(f):
        r = json.loads(l)
        if "variant" not in r: continue
        n = len(r["query"]); b = "1" if n == 1 else "2" if n == 2 else "3+"
        d[(r["impl"], r["variant"], b)].append(r["med_us"])
    print(f)
    for v in ("best+mask", "best", "greedy+mask", "greedy"):
        row = []
        for i in ("swift-safe", "swift-unsafe"):
            row.append(i + " " + " ".join("%s:%9.1f" % (b, st.median(d[(i, v, b)])) for b in ("1", "2", "3+")))
        print("  %-12s %s" % (v, " | ".join(row)))
    tot = {i: sum(x for (ii, v, b), xs in d.items() if ii == i for x in xs) for i in ("swift-safe", "swift-unsafe")}
    print("  sum of medians: safe %.0f us, unsafe %.0f us, safe/unsafe = %.3f" % (tot["swift-safe"], tot["swift-unsafe"], tot["swift-safe"] / tot["swift-unsafe"]))
