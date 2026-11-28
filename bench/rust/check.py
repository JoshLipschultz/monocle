#!/usr/bin/env python3
"""Compare results_<corpus>.jsonl with ../data/expected_<corpus>.jsonl. Prints counts only."""
import json, sys
corpus = sys.argv[1]; res = sys.argv[2] if len(sys.argv) > 2 else "results_%s.jsonl" % corpus
exp = {}
for l in open("../data/expected_%s.jsonl" % corpus):
    d = json.loads(l); exp[(d["variant"], d["query"])] = (d["matches"], d["checksum"])
ok = bad = missing = 0; seen = set()
for l in open(res):
    d = json.loads(l)
    if d.get("header") or "checksum" not in d: continue
    key = (d["variant"].replace("+mask", ""), d["query"]); seen.add((d["impl"], d["variant"], d["query"]))
    if key not in exp: missing += 1; continue
    if exp[key] == (d["matches"], d["checksum"]): ok += 1
    else: bad += 1; print("MISMATCH", d["impl"], d["variant"], d["query"], d["matches"], exp[key][0])
print(corpus, "expected lines", len(exp), "checked", len(seen), "ok", ok, "bad", bad, "no-expected", missing)
sys.exit(1 if bad or missing or not ok else 0)
