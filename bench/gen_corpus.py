#!/usr/bin/env python3
"""Writes data/real.bin (your real names, local only) and data/synth500k.bin."""
import os, random, struct, sys
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
HOME = os.path.expanduser("~")
PKG = (".app", ".photoslibrary", ".bundle", ".framework", ".xcodeproj", ".xcworkspace", ".musiclibrary",
       ".tvlibrary", ".fcpbundle", ".imovielibrary", ".rtfd", ".pages", ".numbers", ".key", ".playground",
       ".xcarchive", ".logicx", ".band", ".sparsebundle", ".lproj", ".plugin", ".kext", ".prefPane")
SKIP = {"node_modules", "build", "target", "venv", "__pycache__", "dist", "Pods", "DerivedData", "vendor", "site-packages"}

def write(path, names):
    names = [n[:255] for n in names if n]
    offs, pos = [0], 0
    for n in names:
        pos += len(n); offs.append(pos)
    with open(path, "wb") as f:
        f.write(struct.pack("<I", len(names)))
        f.write(struct.pack("<%dI" % len(offs), *offs))
        f.write(b"".join(names))
    print(os.path.basename(path), len(names), "names,", pos, "bytes")

def real():
    names = []
    for root in ("Desktop", "Documents", "Downloads", "Pictures", "Movies"):
        for d, dirs, files in os.walk(os.path.join(HOME, root)):
            keep = []
            for x in dirs:
                if x.startswith(".") or x in SKIP: continue
                names.append(os.fsencode(x))
                if not x.lower().endswith(PKG): keep.append(x)
            dirs[:] = keep
            names += [os.fsencode(x) for x in files if not x.startswith(".")]
    for appdir in ("/Applications", "/System/Applications", "/System/Applications/Utilities",
                   "/Applications/Utilities", os.path.join(HOME, "Applications")):
        try: names += [os.fsencode(x) for x in os.listdir(appdir) if x.endswith(".app")]
        except OSError: pass
    return names

def synth(n, seed=20261127):
    r = random.Random(seed)
    syl = ["re","po","in","vo","ice","pho","to","shop","doc","u","ment","screen","shot","read","me","im","g","data",
           "set","fin","al","draft","no","tes","pro","ject","back","up","ex","port","re","port","qui","ck","time",
           "play","er","sa","fa","ri","mu","sic","vi","deo","ar","chive","lo","go","de","sign","spec","test","lib"]
    exts = ["pdf","png","jpg","txt","md","docx","xlsx","zip","mov","heic","csv","json","key","swift","rs","py"]
    seps = [" ", "-", "_", ".", ""]
    out = []
    for _ in range(n):
        words = []
        for _ in range(r.choice([1,1,2,2,2,3,3,4,6])):
            w = "".join(r.choice(syl) for _ in range(r.choice([1,2,2,3])))
            c = r.random()
            if c < 0.35: w = w.capitalize()
            elif c < 0.40: w = w.upper()
            words.append(w)
        sep = r.choice(seps)
        name = sep.join(words) if sep else "".join(w.capitalize() for w in words)
        if r.random() < 0.30: name += r.choice(seps[:3]) + str(r.randrange(1, 10000))
        if r.random() < 0.03: name += " " + r.choice(["é","ü","日本","ñ"])
        if r.random() < 0.80: name += "." + r.choice(exts)
        out.append(name.encode())
    return out

os.makedirs(OUT, exist_ok=True)
write(os.path.join(OUT, "real.bin"), real())
write(os.path.join(OUT, "synth500k.bin"), synth(500_000))
