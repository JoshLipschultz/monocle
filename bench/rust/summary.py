#!/usr/bin/env python3
"""Median-of-med_us per impl/variant, grouped by query length (1, 2, 3+). Timings only."""
import json, sys, statistics as st
from collections import defaultdict
for f in sys.argv[1:]:
    g = defaultdict(list)
    for l in open(f):
        d = json.loads(l)
        if d.get("header"): continue
        n = len(d["query"]); g[(d["impl"], d["variant"], "1" if n == 1 else "2" if n == 2 else "3+")].append(d["med_us"])
    print(f)
    for k in sorted(g): print("  %-12s %-12s len %-2s  median med_us %10.1f  (min %.1f max %.1f, %d queries)" % (*k, st.median(g[k]), min(g[k]), max(g[k]), len(g[k])))
