#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Map the samples of a program to a twin build with line tables (KNOWLEDGE K315, K316).

perfsamp-remap.py SAMPLES PROGRAM TWIN OUT
The twin is the same build with -gline-tables-only. With clang 20 its layout differs, but each function has the same size.
The script writes each sample with the address of the same function and offset in TWIN. Then use perfsamp-lines.py OUT TWIN.
Samples in a function with a different size, or outside a function, are dropped and counted.
"""
import bisect, subprocess, sys
samp, prog, twin, out = sys.argv[1:5]
def syms(p):
    d = {}
    for l in subprocess.run(['nm', '-S', p], capture_output=True, text=True).stdout.split('\n'):
        x = l.split()
        if len(x) == 4 and x[2] in 'tTwW': d[x[3]] = (int(x[0], 16), int(x[1], 16))
    return d
a, b = syms(prog), syms(twin)
starts = sorted((v[0], v[1], n) for n, v in a.items())
keys = [s[0] for s in starts]
ok = bad = miss = 0
with open(out, 'w') as o:
    for l in open(samp, errors='replace'):
        if not l.startswith('S '): o.write(l); continue
        p = l.split(); pc = int(p[2], 16)
        i = bisect.bisect_right(keys, pc) - 1
        if i < 0 or pc >= starts[i][0] + starts[i][1]: miss += 1; continue
        s, size, n = starts[i]
        if n not in b or b[n][1] != size: bad += 1; continue
        ok += 1
        o.write(f'S {p[1]} {b[n][0] + pc - s:x}\n')
print('mapped', ok, 'size differs', bad, 'no symbol', miss)
