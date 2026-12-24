#!/usr/bin/env python3
"""table_transfer.py reference.csv other.csv ... - the plan's test for a preserved line: a table of
the nearest taps made from the reference build's delays, used in each build. The error of the edges
in ps rms (and the largest) after one offset for each edge, from read_taps.tcl's files."""
import csv, sys
PERIOD, STEPS = 1667.0, 256

def load(name):
    d = {}
    for r in csv.DictReader(open(name)):
        d.setdefault((r["line"], r["corner"], r["edge"]), {})[int(r["tap"])] = float(r["clock"]) + float(r["entry"]) + float(r["chain"])
    return d

def table(taps):
    """the start on the line with the smallest error, and its nearest tap for each fraction of a clock"""
    order = sorted((v, k) for k, v in taps.items()); best = None
    for start in [v for v, _ in order if v + PERIOD <= order[-1][0]][::4]:
        want = [start + PERIOD * i / STEPS for i in range(STEPS)]; pick = []; j = 0
        for w in want:
            while j + 1 < len(order) and abs(order[j + 1][0] - w) <= abs(order[j][0] - w): j += 1
            pick.append(order[j][1])
        e = sum((taps[p] - w) ** 2 for p, w in zip(pick, want))
        if best is None or e < best[0]: best = (e, want, pick)
    return best[1:]

builds = [load(n) for n in sys.argv[1:]]
print(f"{'line':9} {'corner':20} e " + " ".join(f"{n.split('/')[-2]:>14}" for n in sys.argv[1:]))
for key in sorted(builds[0]):
    want, pick = table(builds[0][key]); cells = []
    for b in builds:
        e = [b[key][p] - w for p, w in zip(pick, want)]; m = sum(e) / len(e); e = [x - m for x in e]
        cells.append(f"{(sum(x * x for x in e) / len(e)) ** .5:6.1f} ({max(map(abs, e)):4.0f})")
    print(f"{key[0]:9} {key[1]:20} {key[2]} " + " ".join(f"{c:>14}" for c in cells))
