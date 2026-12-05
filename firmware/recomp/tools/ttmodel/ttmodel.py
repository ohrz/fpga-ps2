#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Cycle model of the tile chain of gs_core (PLAN_PERFORMANCE S9)
#  File       : ttmodel.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-13
# -----------------------------------------------------------------------------
#  Description:
#  ttmodel.py <probe_t.txt> [name=value ...]
#  The script reads the trace of the probe T of gs_core (generic PROBE_T of gs_core_tb, one line for each tile
#  triangle: t_dec t_start pre t_pv t_rec1 t_done nrec nsteps npix ngroups pops nempty lanewait).
#  It keeps the raster time and the pops of each triangle and replays the triangles with the rules of a design. The result is the sum of the clocks from the first start to
#  the last done of each chain, for each design of the table DESIGNS and for a design from the command line.
#  Parameters:
#    pipe  1: setup pipe (S9b with the fix of o_qok), 0: setup after the raster of the triangle before (S9a)
#    ls    clocks of the setup of gs_tri_dda (start to valid planes, 41 in S9a to S9c)
#    lc    clocks from ti_done of a triangle to the first record of the queued triangle (restart of gs_tri_cov)
#    cw    clocks from the decision or from ti_done to a start in TT_CW
#    dec   clocks of the decision window (tt_cnt)
#    cpop  clocks for each pop
#    ecov  clocks of gs_tri_cov for a triangle without a record
#    ii    0: a queued start needs the end of the setup before (o_qok). n: a setup pipe that takes a start each n clocks
#  The raster time of each triangle (first record to ti_done) comes from the trace. Thus the credits and the lane
#  waits of the trace stay. Compare designs with the model, then check the best one with the simulation.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import sys

DESIGNS = [
    ('S9a', dict(pipe=0)),
    ('S9b', dict(pipe=1)),
    ('S9b, setup 33', dict(pipe=1, ls=33)),
    ('S9b, setup 25', dict(pipe=1, ls=25)),
    ('S9b, setup 17', dict(pipe=1, ls=17)),
    ('S9b, setup 25, cov restart 8', dict(pipe=1, ls=25, lc=8)),
    ('S9b, setup 41, a start each 12', dict(pipe=1, ii=12)),
    ('S9b, setup 25, a start each 12', dict(pipe=1, ls=25, ii=12)),
]
BASE = dict(pipe=1, ls=41, lc=17, cw=1, dec=7, cpop=1.0, ecov=17, ii=0)


def load(path):
    rows = []
    for ln in open(path):
        v = ln.split()
        if len(v) == 13:
            rows.append(dict(zip('tdec tst pre tpv tr1 tdone nrec nst npx ngr pops nemp lw'.split(), map(int, v))))
    return rows


def chains(rows, gap=64):
    """Split the trace into chains: a new chain starts when the start is far after the done before it."""
    out, cur = [], []
    for r in rows:
        if cur and r['tst'] - cur[-1]['tdone'] > gap and r['pre'] == 0:
            out.append(cur)
            cur = []
        cur.append(r)
    if cur:
        out.append(cur)
    return out


def raster(r, p):
    """Clocks from the first record to ti_done (from the trace). A triangle without a record: ecov clocks."""
    if r['nrec'] == 0:
        return None
    return r['tdone'] - r['tr1']


def run(chs, p):
    """Replay each chain. Rules (calibrated with the probe T trace of S9b, fight frame 10500, window 45 to 47 %):
    pipe 0 (S9a): the pops of the next triangle start at ti_done of the triangle before.
    pipe 1: the pops start at the swap (queued start) or at the start (direct start) of the triangle before.
      A queued start needs the end of the setup of the triangle before (o_qok) and must come before its ti_done.
      Else the triangle starts after ti_done (TT_CW). gs_tri_cov restarts lc clocks after ti_done."""
    total = 0
    for ch in chs:
        start = pv = rec1 = done = 0.0
        for k, r in enumerate(ch):
            ras = raster(r, p)
            if k == 0:
                start = 0.0
                q = False
            else:
                fe = r['pops'] * p['cpop'] + p['dec']
                if p['pipe']:
                    dec = (rec1 if q else start) + fe
                    s_q = max(dec, (start + p['ii']) if p['ii'] else pv + 1)
                    if s_q < done:
                        start, q = s_q, True
                    else:
                        start, q = max(dec, done) + p['cw'], False
                else:
                    dec = done + fe
                    start, q = dec + p['cw'], False
            pv = start + p['ls']
            if ras is None:
                rec1 = start
                done = max(start + p['ecov'], done + p['lc']) if q else start + p['ecov']
                pv = start + 1          # no setup result is used, the next start does not wait
            else:
                rec1 = max(pv + 1, done + p['lc']) if q else pv + 1
                done = rec1 + ras
        total += done
    return total


def main():
    if len(sys.argv) < 2:
        sys.exit('usage: ttmodel.py <probe_t.txt> [name=value ...]')
    rows = load(sys.argv[1])
    chs = chains(rows)
    meas = sum(ch[-1]['tdone'] - ch[0]['tst'] for ch in chs)
    n = len(rows)
    print(f'{n} tile triangles, {len(chs)} chains, measured {meas} clocks ({meas / n:.1f} for each triangle)')
    print(f'means: steps {sum(r["nst"] for r in rows) / n:.1f}, records {sum(r["nrec"] for r in rows) / n:.1f}, '
          f'groups {sum(r["ngr"] for r in rows) / n:.1f}, pixels {sum(r["npx"] for r in rows) / n:.1f}, '
          f'pops {sum(r["pops"] for r in rows) / n:.1f}, lane waits {sum(r["lw"] for r in rows) / n:.1f}')
    st = [r['tpv'] - r['tst'] for r in rows if r['tpv'] and r['pre'] == 0]
    if st:
        print(f'measured setup (start to valid planes, direct starts): {sum(st) / len(st):.1f}')
    designs = list(DESIGNS)
    if len(sys.argv) > 2:
        extra = {}
        for a in sys.argv[2:]:
            k, v = a.split('=')
            extra[k] = float(v)
        designs.append(('command line', extra))
    for name, d in designs:
        p = dict(BASE)
        p.update(d)
        c = run(chs, p)
        print(f'{name:32s} {c:12.0f} clocks  {c / n:6.1f} for each triangle')


if __name__ == '__main__':
    main()
