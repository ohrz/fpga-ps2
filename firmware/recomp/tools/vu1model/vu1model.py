#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Cycle model of vu1_core (PLAN_PERFORMANCE candidate D)
#  File       : vu1model.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-13
# -----------------------------------------------------------------------------
#  Description:
#  The script reads two files:
#    1. The vectors of vu1_core_tb (record of PS2_VU_STATE, lines "P" and "C" give the code of each program).
#    2. The trace of vu1_core_tb (generic TRACE): the address of each issued pair, a line "G" at each start,
#       and one letter for each clock without an issue (u upper unit, b lower unit busy, f flag queue full,
#       h lower hazard, o other: flag word, store or XGKICK).
#  The script prints the clocks without an issue of the trace (the simulation).
#  Then it replays the issued pairs with an in-order issue and gives the clocks for each pair for a grid
#  of two latencies:
#    D_up   clocks from the issue of an upper word to the issue of a word that reads its target
#    D_acc  clocks from the issue of an upper word that writes ACC to the issue of MADD or MSUB
#  The model has the waits for the VF registers, ACC, Q (DIV 9, SQRT 15, RSQRT 30 clocks) and the second
#  clock of a load word. It does not have the flag words, the stores and the XGKICK: the script adds the
#  clocks "f" and "o" of the trace to each result. The paths of the programs come from the trace, thus
#  the model is correct only for the rules that do not change a branch.
#  Usage: vu1model.py <vectors> <trace>
#  The results are estimates. Compare a design change with the simulation.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import collections
import sys

ACC = 32
QLAT = {'div': 9, 'sqrt': 15, 'rsqrt': 30}


def load_codes(path):
    progs = []
    code = None
    with open(path) as f:
        for line in f:
            tag = line[:1]
            if tag == 'P':
                code = {}
                progs.append(code)
            elif tag == 'C':
                _, k, hi, lo = line.split()
                code[int(k)] = (int(hi, 16), int(lo, 16))
    return progs


def load_trace(path):
    runs = []
    cur = None
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line == 'G':
                cur = {'pcs': [], 'st': collections.Counter()}
                runs.append(cur)
            elif len(line) == 1:
                cur['st'][line] += 1
            elif line:
                cur['pcs'].append(int(line, 16))
    return runs


# decode of the upper word: the rules of decode() in vu_upper.vhd
_UTAB = {}
for _i in range(4):
    _UTAB[_i] = ('add', 'bc')
    _UTAB[4 + _i] = ('sub', 'bc')
    _UTAB[8 + _i] = ('madd', 'bc')
    _UTAB[12 + _i] = ('msub', 'bc')
    _UTAB[0x18 + _i] = ('mul', 'bc')
_UTAB.update({0x1C: ('mul', 'q'), 0x1E: ('mul', 'i'), 0x20: ('add', 'q'), 0x21: ('madd', 'q'),
              0x22: ('add', 'i'), 0x23: ('madd', 'i'), 0x24: ('sub', 'q'), 0x25: ('msub', 'q'),
              0x26: ('sub', 'i'), 0x27: ('msub', 'i'), 0x28: ('add', 'vec'), 0x29: ('madd', 'vec'),
              0x2A: ('mul', 'vec'), 0x2C: ('sub', 'vec'), 0x2D: ('msub', 'vec'), 0x2E: ('opm', 'vec')})


def dec_upper(w):
    """Returns (ok, fs, ft or None, target, reads ACC, reads Q)."""
    f = w & 63
    ft = (w >> 16) & 31
    fs = (w >> 11) & 31
    fd = (w >> 6) & 31
    tgt = fd
    if f < 0x3C:
        idx = f
    else:
        idx = fd * 4 + (f & 3)
        tgt = ACC
    ok = idx in _UTAB
    op, src = _UTAB.get(idx, ('add', 'vec'))
    if op == 'opm':
        op = 'msub' if f < 0x3C else 'mul'
    conv = False
    if f < 0x3C:
        if 0x10 <= f <= 0x17:
            ok, op, src = True, 'max', 'bc'
        elif f in (0x1D, 0x1F):
            ok, op, src = True, 'max', 'i'
        elif f in (0x2B, 0x2F):
            ok, op, src = True, 'max', 'vec'
    else:
        if 0x10 <= idx <= 0x17:
            ok, conv, tgt, src = True, True, ft, 'q'
        elif idx == 0x1F:
            ok, tgt, op = True, 0, 'clip'
        elif idx == 0x1D:
            ok, tgt, op = True, ft, 'abs'
        elif idx == 0x2F:
            ok = False
    uses_ft = src in ('vec', 'bc')
    return ok, fs, (ft if uses_ft else None), tgt, op in ('madd', 'msub'), src == 'q' and not conv


def dec_lower(w):
    """Returns (VF registers that the word reads, VF register that it writes or None, kind)."""
    major = w >> 25
    funct = w & 63
    ft = (w >> 16) & 31
    fs = (w >> 11) & 31
    rd, wr, kind = [], None, ''
    if major == 0x40 and funct >= 0x3C:
        idx = ((w >> 6) & 31) * 4 + (funct & 3)
        if idx in (0x30, 0x31):
            rd, wr = [fs], ft
        elif idx in (0x34, 0x36):
            wr, kind = ft, 'ld'
        elif idx in (0x35, 0x37, 0x3C, 0x42, 0x43):
            rd = [fs]
        elif idx == 0x38:
            rd, kind = [fs, ft], 'div'
        elif idx == 0x39:
            rd, kind = [ft], 'sqrt'
        elif idx == 0x3A:
            rd, kind = [fs, ft], 'rsqrt'
        elif idx in (0x3D, 0x40, 0x41, 0x64):
            wr = ft
        elif idx in (0x70, 0x71, 0x72, 0x73, 0x76, 0x78, 0x79, 0x7A, 0x7E):
            rd = [fs]
        elif idx == 0x3E:
            kind = 'ld'
    elif major == 0x00:
        wr, kind = ft, 'ld'
    elif major == 0x01:
        rd = [fs]
    elif major == 0x04:
        kind = 'ld'
    if wr == 0:
        wr = None
    return rd, wr, kind


def model(progs, runs, d_up, d_acc, d_ld=2):
    tot = collections.Counter()
    for code, run in zip(progs, runs):
        ready = [0] * 33
        acc_ready = q_ready = 0
        t = -1
        nxt_min = 0
        for pc in run['pcs']:
            hi, lo = code.get(pc >> 3, (0, 0))
            ok, fs, ft, tgt, uacc, rq = dec_upper(hi)
            base = max(t + 1, nxt_min)
            u = base
            if ok:
                if fs:
                    u = max(u, ready[fs])
                if ft:
                    u = max(u, ready[ft])
                if uacc:
                    u = max(u, acc_ready)
                if rq:
                    u = max(u, q_ready)
            low = base
            kind = ''
            if not (hi >> 31) & 1:
                rd, wr, kind = dec_lower(lo)
                for r in rd:
                    if r:
                        low = max(low, ready[r])
                if wr:
                    low = max(low, ready[wr])
                if kind in QLAT:
                    low = max(low, q_ready)
            ti = max(u, low)
            tot['u'] += u - base
            tot['h'] += max(0, low - u)
            if ok and tgt:
                if tgt == ACC:
                    acc_ready = ti + d_acc
                ready[tgt] = max(ready[tgt], ti + d_up)
            if kind in QLAT:
                q_ready = ti + QLAT[kind]
            nxt_min = ti + d_ld if kind == 'ld' else 0
            if kind == 'ld':
                tot['b'] += d_ld - 1
            t = ti
        tot['pairs'] += len(run['pcs'])
        for k, v in run['st'].items():
            tot['sim_' + k] += v
    return tot


def main():
    if len(sys.argv) != 3:
        print("usage: vu1model.py <vectors> <trace>")
        sys.exit(1)
    progs = load_codes(sys.argv[1])
    runs = load_trace(sys.argv[2])
    if len(progs) != len(runs):
        sys.exit(f'{len(progs)} programs in the vectors, {len(runs)} starts in the trace')
    base = model(progs, runs, 8, 4)
    p = base['pairs']
    sim = {k[4:]: base[k] / p for k in sorted(base) if k.startswith('sim_')}
    print(f'pairs {p}, clocks without an issue for each pair (sim): ' +
          ' '.join(f'{k} {v:.3f}' for k, v in sim.items()))
    fixed = (base['sim_f'] + base['sim_o']) / p
    print('D_up D_acc   u      h      b     clocks for each pair (model + f + o of the sim)')
    for d_up in (8, 7, 6, 5, 4):
        for d_acc in (4, 3, 2, 1):
            r = model(progs, runs, d_up, d_acc)
            print(f'{d_up:4d} {d_acc:5d}  {r["u"] / p:.3f}  {r["h"] / p:.3f}  {r["b"] / p:.3f}  '
                  f'{1 + (r["u"] + r["h"] + r["b"]) / p + fixed:.3f}')


if __name__ == '__main__':
    main()
