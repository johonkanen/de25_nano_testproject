#!/usr/bin/env python3
"""analyse_taps.py taps.csv [other.csv] - the lines' taps from read_taps.tcl: span, bins of the
sorted taps, and with a second file the change of each tap from one build to the other (ps)."""
import csv, sys
from collections import defaultdict

def load(name):
    taps = defaultdict(dict)
    for r in csv.DictReader(open(name)):
        inside = float(r["clock"]) + float(r["entry"]) + float(r["chain"])
        taps[r["corner"], r["line"], r["edge"]][int(r["tap"])] = (inside, float(r["exit"]), r["location"])
    return taps

def rms(x): return (sum(v * v for v in x) / len(x)) ** 0.5

one = load(sys.argv[1])
if len(sys.argv) == 2:
    print(f"{'corner':20} {'line':9} e taps span  | best 1667 ps window: mean  max bin, rms error of the nearest tap")
    for key, t in sorted(one.items()):
        d = sorted(v[0] for v in t.values())
        best = None
        for start in d:                                   # the clock's length of line with the smallest worst bin
            if start + 1667 > d[-1]: break
            w = [x for x in d if start <= x] ; w = w[:next(i for i, x in enumerate(w) if x >= start + 1667) + 1]
            bins = [b - a for a, b in zip(w, w[1:])]
            e = (sum(b ** 3 for b in bins) / 12 / sum(bins)) ** 0.5
            if best is None or max(bins) < best[1]: best = (sum(bins) / len(bins), max(bins), e)
        text = f"{best[0]:5.1f} {best[1]:5.0f} {best[2]:5.1f}" if best else "line shorter than a clock"
        print(f"{key[0]:20} {key[1]:9} {key[2]} {len(d):4} {d[-1] - d[0]:5.0f} | {text}")
else:
    two = load(sys.argv[2])
    print(f"{'corner':20} {'line':9} e | inside the line: offset, rms, max after it | exit to the pin | moved registers")
    for key in sorted(one):
        a, b = one[key], two[key]
        d = [b[k][0] - a[k][0] for k in a]; m = sum(d) / len(d)
        x = sum(b[k][1] - a[k][1] for k in a) / len(a)
        moved = sum(a[k][2] != b[k][2] for k in a)
        print(f"{key[0]:20} {key[1]:9} {key[2]} | {m:7.1f} {rms([v - m for v in d]):7.2f} {max(abs(v - m) for v in d):7.1f} | {x:7.1f} | {moved}")
