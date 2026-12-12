#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Line profile of one thread of a perfsamp file: innermost and outermost function, source line,
PS2 label of the unit lines, area of the outermost function (KNOWLEDGE K308).

perfsamp-lines.py SAMPLES PROGRAM [N [TID]]
PROGRAM is a build with -gline-tables-only (the same .text as the measured program). TID: default the thread with
the most samples. Needs llvm-symbolizer-18.
"""
import sys, subprocess, collections, bisect, os, re
samp, prog = sys.argv[1], sys.argv[2]
N = int(sys.argv[3]) if len(sys.argv) > 3 else 30
tid_sel = sys.argv[4] if len(sys.argv) > 4 else None
samples = []
for l in open(samp, errors='replace'):
    if l.startswith('S '):
        p = l.split(); samples.append((p[1], int(p[2], 16)))
by_tid = collections.Counter(t for t, _ in samples)
print('threads:', by_tid.most_common(6))
tid = tid_sel or by_tid.most_common(1)[0][0]
pcs = [pc for t, pc in samples if t == tid]
total = len(pcs)
uniq = sorted(set(pcs))
out = subprocess.run(['llvm-symbolizer-18', '--inlining', '--functions=linkage', '--demangle', '-e', prog],
                     input='\n'.join(hex(a) for a in uniq) + '\n', capture_output=True, text=True).stdout
blocks = out.split('\n\n')
info = {}
for a, b in zip(uniq, blocks):
    ls = [x for x in b.strip().split('\n') if x]
    frames = [(ls[i], ls[i + 1]) for i in range(0, len(ls) - 1, 2)]
    info[a] = frames
cnt = collections.Counter(pcs)
inner = collections.Counter(); outer = collections.Counter(); line = collections.Counter(); label = collections.Counter()
labcache = {}
def label_of(path, ln):
    if path not in labcache:
        try:
            lines = open(path).read().split('\n')
        except OSError:
            labcache[path] = None; return None
        idx = [(i + 1, m.group(1)) for i, s in enumerate(lines) for m in [re.match(r'\s*(L_[0-9A-F]+):', s)] if m]
        labcache[path] = idx
    idx = labcache[path]
    if not idx: return None
    k = bisect.bisect_right([i for i, _ in idx], ln) - 1
    return idx[k][1] if k >= 0 else None
for a, c in cnt.items():
    fr = info.get(a) or [('??', '??:0')]
    inner[fr[0][0][:90]] += c; outer[fr[-1][0][:90]] += c
    f0 = fr[0][1].rsplit(':', 2)
    line[os.path.basename(f0[0]) + ':' + (f0[1] if len(f0) > 1 else '?') + ' ' + fr[0][0][:40]] += c
    # the unit frame: the frame with a gen3 unit file
    for fn, loc in fr:
        if '/gen' in loc and 'unit_' in loc:
            p = loc.rsplit(':', 2)
            lb = label_of(p[0], int(p[1])) if p[1].isdigit() else None
            label[os.path.basename(p[0]) + ' ' + str(lb)] += c
            break
def show(t, c):
    print(f'== {t} (thread {tid}, {total} samples)')
    for k, v in c.most_common(N): print(f'{100 * v / total:6.2f} % {k}')
show('innermost function', inner); show('outermost function', outer); show('line', line); show('PS2 label', label)
# area summary: outermost function grouped
area = collections.Counter()
for k, v in outer.items():
    a = ('EE units' if k.startswith('gen::unit_') else 'vif' if 'vif::' in k else 'iop' if 'iop::' in k and 'spu2' not in k else
         'spu2' if 'spu2' in k else 'gs queue' if 'gs::queue' in k else 'dmac' if 'dmac' in k else 'ipu' if 'ipu' in k else
         'call/dispatch' if k.startswith('ps2::call') or 'dispatch' in k else 'libc/??' if k in ('_end', '??') else 'other')
    area[a] += v
show('area (outermost)', area)
# inside the EE units: innermost function
ee = collections.Counter()
for a, c in cnt.items():
    fr = info.get(a) or [('??', '??:0')]
    if fr[-1][0].startswith('gen::unit_'):
        ee[fr[0][0][:60] if not fr[0][0].startswith('gen::unit_') else 'unit body'] += c
show('innermost inside EE units', ee)
