#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Bound of V2: reschedule of the VU1 pairs inside the basic blocks
#  File       : v2bound.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-15
# -----------------------------------------------------------------------------
#  Description:
#  The script reads the vectors and the trace of vu1_core_tb (the same files as vu1model.py).
#  It cuts each executed path into basic blocks (a branch and its delay slot end a block).
#  For each block it gives the stall clocks (u, h, b) of the program order and of a list schedule of
#  whole pairs, with the latencies of vu1_core (D_up 5, D_acc 2, load 2, VI 1, Q 9).
#  The list schedule keeps the order of the memory words and of all dependences (VF, ACC, VI, Q).
#  Without the argument "relax", the branches, the flag words, the I, E, M, D and T bits, XGKICK, the
#  Q and P waits are barriers, and the 4 pairs before a barrier keep their place (flag timing).
#  With "relax", only the branches are barriers (a bound that is too high).
#  Usage: v2bound.py <vectors> <trace> [relax]
#  The results are estimates of the cycle model, not of the simulation.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import sys, collections
sys.path.insert(0, __import__('os').path.dirname(__import__('os').path.abspath(__file__)))
from vu1model import load_codes, load_trace, dec_upper, dec_lower, ACC, QLAT
DU, DA, DL = 5, 2, 2
RELAX = len(sys.argv) > 3
progs = load_codes(sys.argv[1]); runs = load_trace(sys.argv[2])
def info(hi, lo):
    ok, fs, ft, tgt, uacc, rq = dec_upper(hi)
    r = set(); w = set(); bar = False
    if fs: r.add(('f', fs))
    if ft: r.add(('f', ft))
    if uacc: r.add(('f', ACC))
    if rq: r.add('q')
    if ok and tgt: w.add(('f', tgt))
    if (hi >> 27) & 31 and not RELAX: bar = True
    if not ok: bar = True
    kind = ''; mem = False; flagr = False
    if not (hi >> 31) & 1:
        m = lo >> 25
        rd, wr, kind = dec_lower(lo)
        for x in rd:
            if x: r.add(('f', x))
        if wr: w.add(('f', wr))
        if kind in QLAT: w.add('q'); r.add('q')
        if (m >= 0x20 and m <= 0x2F) and RELAX: bar = True
        elif (0x10 <= m <= 0x1C or (m >= 0x20 and m <= 0x2F)) and not RELAX: bar = True
        if m in (0x00, 0x01, 0x04, 0x05): mem = True
        if m == 0x40:
            f = lo & 63
            if f < 0x3C: r.add('vi'); w.add('vi')
            else:
                idx = ((lo >> 6) & 31) * 4 + (f & 3)
                if idx in (0x34, 0x35, 0x36, 0x37, 0x3E, 0x3F): mem = True
                if idx in (0x3B, 0x6C, 0x7B, 0x64, 0x68, 0x69) or idx >= 0x70: bar = True
                if idx in (0x3C, 0x3D): r.add('vi'); w.add('vi')
        if m in (0x08, 0x09): r.add('vi'); w.add('vi')
        if mem: r.add('vi')
    return r, w, bar, mem, kind, ok and tgt == ACC
def cost(seq, codes):
    ready = collections.defaultdict(int); t = -1; nmin = 0; st = 0
    for (hi, lo) in seq:
        r, w, bar, mem, kind, wacc = codes[(hi, lo)]
        base = max(t + 1, nmin); ti = base
        for x in r: ti = max(ti, ready[x])
        pass
        st += ti - base
        for x in w: ready[x] = ti + (DA if x == ('f', ACC) else 1 if x == 'vi' else DL if kind == 'ld' else 9 if x == 'q' else DU)
        nmin = ti + DL if kind == 'ld' else 0
        if kind == 'ld': st += DL - 1
        t = ti
    return st
def sched(seq, codes):
    n = len(seq); inf = [codes[p] for p in seq]
    pred = [set() for _ in range(n)]
    for j in range(n):
        rj, wj, bj, mj = inf[j][0], inf[j][1], inf[j][2], inf[j][3]
        for i in range(j):
            ri, wi, bi, mi = inf[i][0], inf[i][1], inf[i][2], inf[i][3]
            if bi or bj or (mi and mj) or (wi & rj) or (ri & wj) or (wi & wj): pred[j].add(i)
    # a barrier also fixes the 4 pairs before it (flag timing)
    for j in range(n):
        if inf[j][2] and not RELAX:
            for i in range(max(0, j - 4), j):
                for k in range(i + 1, n): pred[k].add(i)
    done = set(); out = []; ready = collections.defaultdict(int); t = -1; nmin = 0
    while len(out) < n:
        best = None
        for j in range(n):
            if j in done or not pred[j] <= done: continue
            r, w, bar, mem, kind, wacc = inf[j]
            base = max(t + 1, nmin); ti = base
            for x in r: ti = max(ti, ready[x])
            key = (ti, j)
            if best is None or key < best[0]: best = (key, j)
        j = best[1]; done.add(j); out.append(seq[j])
        r, w, bar, mem, kind, wacc = inf[j]
        ti = best[0][0]
        for x in w: ready[x] = ti + (DA if x == ('f', ACC) else 1 if x == 'vi' else DL if kind == 'ld' else 9 if x == 'q' else DU)
        nmin = ti + DL if kind == 'ld' else 0; t = ti
    return out
blocks = collections.Counter(); bcode = {}
codes = {}
for code, run in zip(progs, runs):
    cur = []
    pcs = run['pcs']
    k = 0
    while k < len(pcs):
        pc = pcs[k]; hi, lo = code.get(pc >> 3, (0, 0))
        if (hi, lo) not in codes: codes[(hi, lo)] = info(hi, lo)
        cur.append((hi, lo))
        m = lo >> 25
        isbr = not (hi >> 31) & 1 and 0x20 <= m <= 0x2F
        if isbr and k + 1 < len(pcs):
            k += 1; pc2 = pcs[k]; p2 = code.get(pc2 >> 3, (0, 0))
            if p2 not in codes: codes[p2] = info(*p2)
            cur.append(p2)
            key = tuple(cur); blocks[key] += 1; cur = []
        k += 1
    if cur: blocks[tuple(cur)] += 1
tot0 = tot1 = 0; pairs = 0; rows = []
for b, n in blocks.items():
    c0 = cost(b, codes); c1 = cost(sched(list(b), codes), codes)
    c1 = min(c0, c1)
    tot0 += c0 * n; tot1 += c1 * n; pairs += len(b) * n
    rows.append(((c0 - c1) * n, len(b), n, c0, c1))
print(f'blocks {len(blocks)}, pairs {pairs}: model stalls (u h b) {tot0/pairs:.3f} -> {tot1/pairs:.3f} for each pair')
for r in sorted(rows, reverse=True)[:10]: print('gain', r)
