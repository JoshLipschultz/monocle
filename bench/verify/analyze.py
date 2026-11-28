#!/usr/bin/env python3
"""Aggregates verify/pass1 and verify/pass2 (and the default-CPU Rust pass). Prints timings only."""
import json, os, statistics as st, sys
from collections import defaultdict

V = os.path.dirname(os.path.abspath(__file__))
queries = [l.strip() for l in open(os.path.join(V, "../data/queries.txt")) if l.strip()]
def cls(q): return "1" if len(q) == 1 else "2" if len(q) == 2 else "3+"
def load(path):
    out = {}
    for l in open(path):
        d = json.loads(l)
        if d.get("header"): continue
        out[(d["impl"], d["corpus"], d["variant"], d["query"])] = d
    return out
def load_pass(p):
    out = {}
    for f in sorted(os.listdir(os.path.join(V, p))):
        if f.endswith(".jsonl"): out.update(load(os.path.join(V, p, f)))
    return out
p1, p2 = load_pass("pass1"), load_pass("pass2")
assert p1.keys() == p2.keys()
IMPLS = ["swift-safe", "swift-unsafe", "rust-safe", "rust-unsafe"]
VARS = ["best+mask", "best", "greedy+mask", "greedy"]
CORP = ["real", "synth500k"]
def q50(xs): return st.median(xs)
def pct(xs, p):
    xs = sorted(xs); return xs[min(len(xs) - 1, int(p * len(xs)))]

print("## NOISE pass2/pass1 on med_us (|ratio-1|, per query x variant cell) and on min_us")
for impl in IMPLS + ["rust-nucleo"]:
    for c in CORP:
        ks = [k for k in p1 if k[0] == impl and k[1] == c]
        dm = [abs(p2[k]["med_us"] / p1[k]["med_us"] - 1) for k in ks]
        dn = [abs(p2[k]["min_us"] / p1[k]["min_us"] - 1) for k in ks]
        sg = [p2[k]["med_us"] / p1[k]["med_us"] for k in ks]
        print("%-12s %-9s cells=%3d  med: median %.1f%% p90 %.1f%% max %.1f%% (geomean ratio %.3f)   min: median %.1f%% p90 %.1f%% max %.1f%%" % (
            impl, c, len(ks), 100 * q50(dm), 100 * pct(dm, .9), 100 * max(dm), st.geometric_mean(sg), 100 * q50(dn), 100 * pct(dn, .9), 100 * max(dn)))

def low(k): return min(p1[k]["med_us"], p2[k]["med_us"])
def table(valfn, title):
    print("\n## TABLE (%s), median across queries in class, microseconds" % title)
    print("| corpus | variant | letters | " + " | ".join(IMPLS) + " |")
    print("|---|---|---|" + "---|" * len(IMPLS))
    for c in CORP:
        for v in VARS:
            for g in ["1", "2", "3+"]:
                row = []
                for impl in IMPLS:
                    row.append(q50([valfn((impl, c, v, q)) for q in queries if cls(q) == g]))
                print("| %s | %s | %s | " % (c, v, g) + " | ".join("%.0f" % x for x in row) + " |")
        for g in ["1", "2", "3+"]:
            x = q50([valfn(("rust-nucleo", c, "nucleo", q)) for q in queries if cls(q) == g])
            print("| %s | nucleo (extra, different scoring) | %s | - | - | rust-nucleo %.0f | - |" % (c, g, x))
table(low, "lower of pass1/pass2 med_us per query")
table(lambda k: p1[k]["med_us"], "pass1 med_us")
table(lambda k: p2[k]["med_us"], "pass2 med_us")

print("\n## WORST QUERY per impl/corpus (by lower-of-two median; med and p99 from the same pass)")
for c in CORP:
    for v in ["best+mask", "best"]:
        for impl in IMPLS:
            ks = [(impl, c, v, q) for q in queries]
            k = max(ks, key=low)
            p = p1 if p1[k]["med_us"] <= p2[k]["med_us"] else p2
            o = p2 if p is p1 else p1
            print("%-9s %-9s %-12s worst=%-7s matches=%-6d med=%.0f p99=%.0f (other pass med=%.0f p99=%.0f)" % (
                c, v, impl, k[3], p[k]["matches"], p[k]["med_us"], p[k]["p99_us"], o[k]["med_us"], o[k]["p99_us"]))

print("\n## BUDGET: number of queries (of %d) whose median / p99 exceed 1000 and 2000 us (worse of two passes for p99, lower for med)" % len(queries))
for c in CORP:
    for v in VARS:
        for impl in IMPLS:
            ks = [(impl, c, v, q) for q in queries]
            med = [low(k) for k in ks]; p99 = [max(p1[k]["p99_us"], p2[k]["p99_us"]) for k in ks]
            p99b = [min(p1[k]["p99_us"], p2[k]["p99_us"]) for k in ks]
            print("%-9s %-11s %-12s med>1ms %2d  med>2ms %2d | p99(worse)>1ms %2d >2ms %2d | p99(better)>1ms %2d >2ms %2d | max med %.0f max p99(worse) %.0f" % (
                c, v, impl, sum(x > 1000 for x in med), sum(x > 2000 for x in med), sum(x > 1000 for x in p99), sum(x > 2000 for x in p99),
                sum(x > 1000 for x in p99b), sum(x > 2000 for x in p99b), max(med), max(p99)))

print("\n## RATIOS (per-query ratio of lower-of-two med_us; median [min..max] over queries in class)")
def ratio(a, b, c, v, g, va=None):
    r = [low((a, c, v, q)) / low((b, c, va or v, q)) for q in queries if g == "all" or cls(q) == g]
    return "%.2f [%.2f..%.2f]" % (q50(r), min(r), max(r))
for a, b in [("swift-safe", "rust-safe"), ("swift-unsafe", "rust-unsafe"), ("swift-safe", "swift-unsafe"), ("rust-safe", "rust-unsafe")]:
    for c in CORP:
        for v in VARS:
            print("%-12s / %-12s %-9s %-11s " % (a, b, c, v) + "  ".join("%s: %s" % (g, ratio(a, b, c, v, g)) for g in ["1", "2", "3+", "all"]))
print("\n## best / greedy and nomask / mask (same impl)")
for impl in IMPLS:
    for c in CORP:
        print("%-12s %-9s best+mask/greedy+mask " % (impl, c) + "  ".join("%s: %s" % (g, ratio(impl, impl, c, "best+mask", g, "greedy+mask")) for g in ["1", "2", "3+"]))
        print("%-12s %-9s best/greedy           " % (impl, c) + "  ".join("%s: %s" % (g, ratio(impl, impl, c, "best", g, "greedy")) for g in ["1", "2", "3+"]))
        print("%-12s %-9s best/best+mask        " % (impl, c) + "  ".join("%s: %s" % (g, ratio(impl, impl, c, "best", g, "best+mask")) for g in ["1", "2", "3+"]))
        print("%-12s %-9s greedy/greedy+mask    " % (impl, c) + "  ".join("%s: %s" % (g, ratio(impl, impl, c, "greedy", g, "greedy+mask")) for g in ["1", "2", "3+"]))

d3 = os.path.join(V, "pass3_rust_defaultcpu")
if os.path.isdir(d3):
    p3 = load_pass("pass3_rust_defaultcpu")
    print("\n## RUST default CPU (apple-m1) / native (apple-m4): per-cell ratio of med_us (default pass vs lower-of-two native)")
    for impl in ["rust-safe", "rust-unsafe"]:
        for c in CORP:
            for v in VARS:
                r = [p3[(impl, c, v, q)]["med_us"] / low((impl, c, v, q)) for q in queries]
                r1 = [p3[(impl, c, v, q)]["med_us"] / p1[(impl, c, v, q)]["med_us"] for q in queries]
                print("%-12s %-9s %-11s vs low: median %.3f [%.2f..%.2f]   vs pass1: median %.3f" % (impl, c, v, q50(r), min(r), max(r), q50(r1)))

print("\n## MIN-BASED cross-check: per-query ratio of min(min_us over both passes); median [min..max] per class")
def lowmin(k): return min(p1[k]["min_us"], p2[k]["min_us"])
for a, b in [("swift-safe", "rust-safe"), ("swift-unsafe", "rust-unsafe"), ("swift-safe", "swift-unsafe"), ("rust-safe", "rust-unsafe")]:
    for c in CORP:
        for v in VARS:
            out = []
            for g in ["1", "2", "3+"]:
                r = [lowmin((a, c, v, q)) / lowmin((b, c, v, q)) for q in queries if cls(q) == g]
                out.append("%s: %.2f [%.2f..%.2f]" % (g, q50(r), min(r), max(r)))
            print("%-12s / %-12s %-9s %-11s " % (a, b, c, v) + "  ".join(out))
print("\n## p99 > 1000us on real, per pass")
for name, p in (("pass1", p1), ("pass2", p2)):
    for k, d in sorted(p.items()):
        if k[1] == "real" and k[0] != "rust-nucleo" and d["p99_us"] > 1000:
            print(name, k, "min=%.0f med=%.0f p99=%.0f" % (d["min_us"], d["med_us"], d["p99_us"]))
print("\n## real, every query: lower-of-two med_us for best+mask per impl, with matches")
for q in queries:
    print("%-8s matches=%-6d " % (q, p1[("rust-safe", "real", "best", q)]["matches"]) + "  ".join("%s=%.0f" % (i, low((i, "real", "best+mask", q))) for i in IMPLS) + "   | best: " + "  ".join("%.0f" % low((i, "real", "best", q)) for i in IMPLS))
print("\n## synth500k, every query: lower-of-two med_us for best+mask per impl, with matches")
for q in queries:
    print("%-8s matches=%-6d " % (q, p1[("rust-safe", "synth500k", "best", q)]["matches"]) + "  ".join("%s=%.0f" % (i, low((i, "synth500k", "best+mask", q))) for i in IMPLS) + "   | greedy+mask: " + "  ".join("%.0f" % low((i, "synth500k", "greedy+mask", q)) for i in IMPLS))
