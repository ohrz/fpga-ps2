#!/usr/bin/env python3
# ----------------------------------------------------------------------------------
#  Title      : Evaluation of the phase probe of gs_core (PLAN_PERFORMANCE candidate A)
#  File       : probe_phases.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-12
# ----------------------------------------------------------------------------------
#  Description: probe_phases.py <dir>. Reads probe_prims.txt and probe_sum.txt that the
#               probe process of probe_phases_gs_core.diff writes in gs_core_tb. Prints the
#               exclusive phases of each primitive class, the distribution and the gap
#               between two primitives. Procedure (KNOWLEDGE K145):
#               1. Apply the diff to a scratch copy of gs_core.vhd (patch -p1 in a copy of hdl/gs).
#               2. Analyse CORE_HDL of Makefiles/recomp/Makefile with nvc --std=2008 -a.
#               3. Run gs_core_tb with the generics of bitstream S8c and -gPERF_CLASS=true
#                  -gMEM_READY=0 -gSTIM=<core_stimulus output of one frame> (gsdcut.py, core_stimulus).
#               4. Run this script on the directory of the run.
#               The testbench reports 5 counter errors with PERF_CLASS. These are expected.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
import sys, statistics as st
d = sys.argv[1]
PH = "DEC CHK SETUP COVSTART ISSUE DDAGAP LOADB CRED DRAIN_TEX DRAIN_LANE DRAIN_TILE TAIL PIXPATH OTHER DRAIN_XTBP".split()
N = len(PH)
CL = ["tile TRI tex", "tile SPRITE tex", "tile TRI notex", "ttc->pixel (ovl)", "ttc->pixel (other)", "other SPR", "other LIN", "other rest"]
rows = [list(map(int, l.split())) for l in open(d + "/probe_prims.txt")]
print("prims", len(rows))
def q(v, p):
    v = sorted(v); return v[min(len(v) - 1, int(p * len(v)))]
tot = {}
for c in range(8):
    r = [x for x in rows if x[0] == c]
    if not r: continue
    s = [sum(x[3 + i] for x in r) for i in range(N)]
    T = sum(x[2] for x in r)
    tot[c] = (len(r), T, s)
    print(f"\n== class {c} {CL[c]}: n={len(r)} clocks={T} mean={T/len(r):.1f} median={st.median(x[2] for x in r)} p10={q([x[2] for x in r],.1)} p90={q([x[2] for x in r],.9)}")
    for i in range(N):
        if s[i]: print(f"   {PH[i]:11s} {s[i]:9d}  {s[i]/len(r):7.2f}/prim  median {st.median(x[3+i] for x in r)}")
    g = sum(x[3+N] for x in r); t = sum(x[4+N] for x in r); rc = sum(x[5+N] for x in r)
    print(f"   groups {g} tiles {t} records {rc}")
    # histogram
    b = [0, 20, 40, 60, 80, 100, 120, 150, 200, 300, 500, 1000, 10**9]
    h = [sum(1 for x in r if b[k] <= x[2] < b[k+1]) for k in range(len(b)-1)]
    print("   hist " + " ".join(f"[{b[k]},{b[k+1] if b[k+1]<10**9 else 'inf'}):{h[k]}" for k in range(len(h))))
# all tile path prims (0..2)
tp = [x for x in rows if x[0] in (0, 1, 2)]
if tp:
    T = sum(x[2] for x in tp); s = [sum(x[3 + i] for x in tp) for i in range(N)]
    print(f"\n== tile path all: n={len(tp)} clocks={T} mean={T/len(tp):.1f} median={st.median(x[2] for x in tp)}")
    for i in range(N):
        if s[i]: print(f"   {PH[i]:11s} {s[i]:9d} {100*s[i]/T:5.1f}%  {s[i]/len(tp):7.2f}/prim")
    print("   groups", sum(x[3+N] for x in tp), "tiles", sum(x[4+N] for x in tp))
# front-end gap: lgap of the primitive that follows a tile path primitive
gaps = [(rows[i+1][6+N], rows[i+1][7+N], rows[i+1][8+N]) for i in range(len(rows)-1) if rows[i][0] in (0, 1, 2)]
if gaps:
    gg = [g[0] for g in gaps]
    print(f"\n== front-end gap after a tile prim: n={len(gg)} sum={sum(gg)} mean={sum(gg)/len(gg):.2f} median={st.median(gg)} p10={q(gg,.1)} p90={q(gg,.9)} max={max(gg)}")
    print(f"   pop clocks {sum(g[1] for g in gaps)} ({sum(g[1] for g in gaps)/len(gg):.2f}/gap), FIFO empty {sum(g[2] for g in gaps)} ({sum(g[2] for g in gaps)/len(gg):.2f}/gap)")
    b = [0, 4, 8, 12, 16, 24, 32, 64, 10**9]
    print("   hist " + " ".join(f"[{b[k]},{b[k+1]}):{sum(1 for v in gg if b[k]<=v<b[k+1])}" for k in range(len(b)-1)))
allg = [x[6+N] for x in rows]
print(f"\n== all gaps sum {sum(allg)}  (first prim gap {rows[0][6+N]})")
print(open(d + "/probe_sum.txt").read())
