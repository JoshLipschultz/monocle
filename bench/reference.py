#!/usr/bin/env python3
"""Slow reference implementation of BENCH.md. Writes data/expected_<corpus>.jsonl."""
import heapq, json, struct, sys
NEG = -10**9
def load(path):
    b = open(path, "rb").read(); n = struct.unpack_from("<I", b)[0]
    offs = struct.unpack_from("<%dI" % (n + 1), b, 4); base = 4 + 4 * (n + 1)
    return [b[base + offs[i]: base + offs[i + 1]] for i in range(n)]
def cls(c):
    if 65 <= c <= 90: return 0          # UPPER
    if 97 <= c <= 122 or c >= 128: return 1  # LOWER
    if 48 <= c <= 57: return 2          # DIGIT
    return 3                            # DELIM
def bonuses(name):
    out = []
    for i, c in enumerate(name):
        if i == 0: out.append(10); continue
        p, k = cls(name[i - 1]), cls(c)
        out.append(8 if p == 3 and k != 3 else 7 if p == 1 and k == 0 else 6 if p != 2 and k == 2 else 0)
    return out
def best(low, bon, q):
    n = len(low); prevM = None
    for j, qc in enumerate(q):
        M = [NEG] * n
        if j == 0:
            for i in range(n):
                if low[i] == qc: M[i] = 16 + bon[i]
        else:
            E = NEG
            for i in range(n):
                # E = E[j-1][i]
                e1 = E - 1 if E > NEG else NEG
                e2 = prevM[i - 2] - 3 if i >= 2 and prevM[i - 2] > NEG else NEG
                E = max(e1, e2)
                if low[i] == qc:
                    c = prevM[i - 1] + 6 if i >= 1 and prevM[i - 1] > NEG else NEG
                    t = max(c, E)
                    if t > NEG: M[i] = 16 + bon[i] + t
        prevM = M
    return max(prevM)
def greedy(low, bon, q):
    s, last = 0, -1
    for j, qc in enumerate(q):
        i = low.find(bytes([qc]), last + 1)
        s += 16 + bon[i]
        if j: s += 6 if i == last + 1 else -(3 + (i - last - 2))
        last = i
    return s
def is_subseq(low, q):
    pos = 0
    for qc in q:
        pos = low.find(bytes([qc]), pos) + 1
        if not pos: return False
    return True
def fnv(bs):
    h = 0xcbf29ce484222325
    for b in bs: h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return "%016x" % h
corpus = sys.argv[1]; d = "data/"
names = load(d + corpus + ".bin"); lows = [n.lower() if n.isascii() else bytes(c + 32 if 65 <= c <= 90 else c for c in n) for n in names]
queries = [l.strip().encode() for l in open(d + "queries.txt") if l.strip()]
with open(d + "expected_%s.jsonl" % corpus, "w") as out:
    for q in queries:
        hits = [i for i, l in enumerate(lows) if is_subseq(l, q)]
        for variant, fn in (("best", best), ("greedy", greedy)):
            top = heapq.nsmallest(50, ((-fn(lows[i], bonuses(names[i]), q), len(names[i]), i) for i in hits))
            data = struct.pack("<I", len(hits)) + b"".join(struct.pack("<Ii", i, -s) for s, _, i in top)
            out.write(json.dumps({"corpus": corpus, "variant": variant, "query": q.decode(), "matches": len(hits), "checksum": fnv(data)}) + "\n")
        print(corpus, q.decode(), len(hits), flush=True)
