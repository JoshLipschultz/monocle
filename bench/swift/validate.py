#!/usr/bin/env python3
"""validate.py <results.jsonl> <expected.jsonl> : strict coverage + checksum check. Prints counts only."""
import json, sys
res = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
res = [r for r in res if "variant" in r]
exp = {}
for l in open(sys.argv[2]):
    if l.strip():
        e = json.loads(l); exp[(e["variant"], e["query"])] = e
queries = [l.strip() for l in open(sys.argv[3]) if l.strip()]
ok = bad = missing_exp = 0
seen = set()
for r in res:
    seen.add((r["impl"], r["variant"], r["query"]))
    e = exp.get((r["variant"].replace("+mask", ""), r["query"]))
    if e is None: missing_exp += 1; continue
    if e["checksum"] == r["checksum"] and e["matches"] == r["matches"]: ok += 1
    else: bad += 1; print("MISMATCH", r["impl"], r["variant"], "qlen", len(r["query"]))
want = {(i, v, q) for i in ("swift-safe", "swift-unsafe") for v in ("best+mask", "best", "greedy+mask", "greedy") for q in queries}
print(f"lines={len(res)} ok={ok} bad={bad} no_expected_yet={missing_exp} missing_result_lines={len(want - seen)} expected_lines={len(exp)}/{2*len(queries)}")
sys.exit(0 if bad == 0 and missing_exp == 0 and not (want - seen) and len(exp) == 2 * len(queries) else 1)
