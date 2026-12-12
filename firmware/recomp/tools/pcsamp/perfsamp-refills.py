#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Share of the emulation thread by class: cycle samples against L2 refill samples (event 0x17)
(KNOWLEDGE K309).

perfsamp-refills.py CYCLES_SAMPLES REFILL_SAMPLES PROGRAM
"""
import sys, subprocess, collections, re, os
prog = sys.argv[3]
def load(path):
    s = [(l.split()[1], int(l.split()[2], 16)) for l in open(path, errors='replace') if l.startswith('S ')]
    return s
cyc, ref = load(sys.argv[1]), load(sys.argv[2])
tid_c = collections.Counter(t for t, _ in cyc).most_common(1)[0][0]
# the emulation thread of the refill run: the thread with the most cycle-like name is unknown, use the thread with the most unit samples later
allpcs = sorted(set(p for _, p in cyc) | set(p for _, p in ref))
out = subprocess.run(['llvm-symbolizer-18', '--inlining', '--functions=linkage', '--demangle', '-e', prog],
                     input='\n'.join(hex(a) for a in allpcs) + '\n', capture_output=True, text=True).stdout
info = {}
for a, b in zip(allpcs, out.split('\n\n')):
    ls = [x for x in b.strip().split('\n') if x]
    info[a] = [(ls[i], ls[i + 1]) for i in range(0, len(ls) - 1, 2)]
files = {}
def text(path, ln):
    if path not in files:
        try: files[path] = open(path).read().split('\n')
        except OSError: files[path] = []
    L = files[path]; return L[ln - 1].strip() if 0 < ln <= len(L) else ''
def cls(pc):
    fr = info.get(pc) or [('??', '??:0')]
    outer = fr[-1][0]
    if not outer.startswith('gen::unit_'):
        k = outer
        return ('vif' if 'vif::' in k else 'iop' if 'iop::' in k and 'spu2' not in k else 'spu2' if 'spu2' in k else
                'gs queue' if 'gs::queue' in k else 'dmac' if 'dmac' in k else 'libc/??' if k in ('_end', '??') else 'other non-unit')
    # innermost frame in a unit file
    for fn, loc in fr:
        if '/gen' in loc and 'unit_' in loc:
            p = loc.rsplit(':', 2); s = text(p[0], int(p[1])) if p[1].isdigit() else ''
            break
    else:
        s = ''
    inner = fr[0][0]
    if 'vu::' in inner or inner in ('cut', 'cut2', 'high_result', 'high_mask', 'high_mask2', 'redo') or 'vu0' in s or 'vf[' in s: return 'unit vu0'
    if 'fp::' in s or 'fpu' in s or 'c.f[' in s: return 'unit fpu'
    if re.search(r'hst|PS2_HOT_ST', s): return 'unit st'
    if re.search(r'hld|PS2_HOT|load', s): return 'unit ld'
    if 'budget' in s or 'bud ' in s or s.startswith('bud'): return 'unit budget'
    if 'goto' in s or s.startswith('{ const bool'): return 'unit branch'
    if 'unit_' in s and ('return' in s or '(c,' in s): return 'unit call'
    if s.startswith('set32') or s.startswith('c.r['): return 'unit alu'
    return 'unit other'
def tally(s, tid):
    c = collections.Counter(cls(p) for t, p in s if t == tid); return c, sum(c.values())
cc, ct = tally(cyc, tid_c)
# refill run: pick the thread with the most unit samples
best = None
for t in set(t for t, _ in ref):
    n = sum(1 for tt, p in ref if tt == t and (info.get(p) or [('', '')])[-1][0].startswith('gen::unit_'))
    if best is None or n > best[1]: best = (t, n)
rc, rt = tally(ref, best[0])
print(f'cycles: thread {tid_c}, {ct} samples; refills: thread {best[0]}, {rt} samples')
print(f'{"class":16} {"cycles":>8} {"refills":>8}')
for k in sorted(set(cc) | set(rc), key=lambda k: -cc.get(k, 0)):
    print(f'{k:16} {100*cc.get(k,0)/ct:7.2f}% {100*rc.get(k,0)/rt:7.2f}%')
