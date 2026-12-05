#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Count of the VU1 pairs that a rewrite of the programs can remove (KNOWLEDGE K288)
#  File       : vu1pairs.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-24
# -----------------------------------------------------------------------------
#  Description:
#  vu1pairs.py <trace> [frames] [D_up] [D_acc]
#  The trace comes from PS2_VU_PAIRS (fork branch exp/vu1-pairs) with PS2_VU_INTERPRET=1: the code of each program
#  and the address of each executed pair of each VU1 call.
#  The script gives:
#    1. The pairs for each frame, and the pairs with one or two NOP halves.
#    2. The NOP pairs (upper NOP, lower NOP, no I, E, M, D or T bit) that a rewrite can remove. It keeps a NOP pair in a
#       branch delay slot, in the slot after the E bit, in the 4 pairs before a flag word (FSxxx, FMxxx, FCxxx), and
#       while a DIV, SQRT, RSQRT or EFU result is open (up to the next WAITQ, WAITP, Q or P read).
#    3. A bound of a new pairing: in each block between two fixed pairs (branch, delay slot, E bit and its slot, I, M, D
#       or T bit, flag word, DIV, SQRT, RSQRT, EFU, WAITQ, WAITP, XGKICK), the upper words and the lower words that are not
#       NOP need at least max(upper words, lower words) pairs. The bound has no dependences and no latencies.
#       Two looser bounds: blocks that end only at a branch, its delay slot and the E bit, and one block for each call
#       (all words of a call packed without any rule, also across the passes of a loop).
#    4. The clocks of an in-order cycle model (the latencies of vu1model.py: D_up, D_acc, load 2, Q 9/15/30) with all
#       pairs and without the removable NOP pairs. A NOP pair that covers a latency gives a stall instead.
#  The cycle model does not have the flag words, the stores and XGKICK. The results are estimates.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import collections
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vu1model import ACC, QLAT, dec_lower, dec_upper  # noqa: E402

LOWER_NOP = 0x8000033C


def read_trace(path):
    codes, runs = {}, []
    with open(path, 'rb') as f:
        while True:
            tag = f.read(1)
            if not tag:
                break
            if tag == b'C':
                h = struct.unpack('<Q', f.read(8))[0]
                codes[h] = f.read(16384)
            elif tag == b'R':
                h, entry, n = struct.unpack('<QHI', f.read(14))
                pcs = struct.unpack('<%dH' % n, f.read(2 * n))
                runs.append((h, pcs))
            else:
                sys.exit('vu1pairs: bad record')
    return codes, runs


def words(code, slot):
    lo, hi = struct.unpack_from('<II', code, slot * 8)
    return hi, lo


def lower_index(lo):
    """(major, special index or None)"""
    major = lo >> 25
    if major == 0x40 and (lo & 63) >= 0x3C:
        return major, ((lo >> 6) & 31) * 4 + (lo & 3)
    return major, None


class Pair:
    __slots__ = ('unop', 'lnop', 'bits', 'branch', 'flagread', 'qstart', 'qread', 'pstart', 'pread', 'kick', 'up', 'low')

    def __init__(self, hi, lo):
        self.bits = (hi >> 27) & 31
        self.unop = (hi & 0x7FF) == 0x2FF
        imm = (hi >> 31) & 1
        self.lnop = (not imm) and lo == LOWER_NOP
        major, idx = lower_index(lo) if not imm else (None, None)
        self.branch = major is not None and 0x20 <= major <= 0x2F
        self.flagread = major is not None and 0x10 <= major <= 0x1C
        self.qstart = idx in (0x38, 0x39, 0x3A)
        self.qread = idx == 0x3B
        self.pstart = idx is not None and idx >= 0x70 and idx not in (0x7B, 0x7C)
        self.pread = idx in (0x7B, 0x7C)
        self.kick = idx == 0x6C
        ok, fs, ft, tgt, uacc, rq = dec_upper(hi)
        if rq:
            self.qread = True
        self.up = (ok, fs, ft, tgt, uacc, rq)
        self.low = dec_lower(lo) if not imm else ([], None, '')


def removable(pairs):
    """For each executed pair: True if the rewrite can remove it (see the description)."""
    n = len(pairs)
    keep = [True] * n
    q_open = p_open = False
    for i, p in enumerate(pairs):
        if p.qstart:
            q_open = True
        if p.pstart:
            p_open = True
        if p.qread:
            q_open = False
        if p.pread:
            p_open = False
        if not (p.unop and p.lnop) or p.bits:
            continue
        if i > 0 and (pairs[i - 1].branch or pairs[i - 1].bits & 16):
            continue
        if q_open or p_open:
            continue
        if any(pairs[j].flagread for j in range(i + 1, min(n, i + 5))):
            continue
        keep[i] = False
    return keep


def fixed(p, prev):
    """True if the pair keeps its place in a new pairing"""
    if p.bits or p.branch or p.flagread or p.qstart or p.pstart or p.pread or (p.qread and not p.up[5]):
        return True
    if prev is not None and (prev.branch or prev.bits & 16):
        return True
    return p.kick


def pairing_bound(pairs):
    total = u = l = 0
    prev = None
    for p in pairs:
        if fixed(p, prev):
            total += max(u, l) + 1
            u = l = 0
        else:
            u += 0 if p.unop else 1
            l += 0 if p.lnop else 1
        prev = p
    return total + max(u, l)


def loose_bounds(pairs):
    """(bound with the branches as the only block ends, bound with one block for each call)"""
    total = u = l = 0
    prev = None
    for p in pairs:
        if p.branch or p.bits & 16 or (prev is not None and (prev.branch or prev.bits & 16)):
            total += max(u, l) + 1
            u = l = 0
        else:
            u += 0 if p.unop else 1
            l += 0 if p.lnop else 1
        prev = p
    total += max(u, l)
    return total, max(sum(0 if p.unop else 1 for p in pairs), sum(0 if p.lnop else 1 for p in pairs))


def clocks(pairs, use, d_up, d_acc, d_ld=2):
    ready = [0] * 33
    acc_ready = q_ready = 0
    t = -1
    nxt_min = 0
    for p, u in zip(pairs, use):
        if not u:
            continue
        ok, fs, ft, tgt, uacc, rq = p.up
        base = max(t + 1, nxt_min)
        up = base
        if ok:
            if fs:
                up = max(up, ready[fs])
            if ft:
                up = max(up, ready[ft])
            if uacc:
                up = max(up, acc_ready)
            if rq:
                up = max(up, q_ready)
        low = base
        rd, wr, kind = p.low
        for r in rd:
            if r:
                low = max(low, ready[r])
        if wr:
            low = max(low, ready[wr])
        if kind in QLAT:
            low = max(low, q_ready)
        ti = max(up, low)
        if ok and tgt:
            if tgt == ACC:
                acc_ready = ti + d_acc
            ready[tgt] = max(ready[tgt], ti + d_up)
        if kind in QLAT:
            q_ready = ti + QLAT[kind]
        nxt_min = ti + d_ld if kind == 'ld' else 0
        t = ti
    return t + 1


def main():
    codes, runs = read_trace(sys.argv[1])
    frames = int(sys.argv[2]) if len(sys.argv) > 2 else 10
    d_up = int(sys.argv[3]) if len(sys.argv) > 3 else 5
    d_acc = int(sys.argv[4]) if len(sys.argv) > 4 else 1
    cache = {}
    cnt = collections.Counter()
    by_prog = collections.Counter()
    for h, pcs in runs:
        code = codes[h]
        pairs = []
        for s in pcs:
            key = (h, s)
            p = cache.get(key)
            if p is None:
                p = cache[key] = Pair(*words(code, s))
            pairs.append(p)
        keep = removable(pairs)
        cnt['pairs'] += len(pairs)
        for p, k in zip(pairs, keep):
            if p.unop and p.lnop:
                cnt['nop pairs'] += 1
            elif p.unop:
                cnt['upper NOP only'] += 1
            elif p.lnop:
                cnt['lower NOP only'] += 1
            if not k:
                cnt['removable'] += 1
        all_use = [True] * len(pairs)
        c0 = clocks(pairs, all_use, d_up, d_acc)
        c1 = clocks(pairs, keep, d_up, d_acc)
        c2 = clocks(pairs, [not (p.unop and p.lnop) for p in pairs], d_up, d_acc)
        cnt['pairing bound'] += pairing_bound(pairs)
        bb, whole = loose_bounds(pairs)
        cnt['bound branches'] += bb
        cnt['bound call'] += whole
        cnt['clocks'] += c0
        cnt['clocks removable'] += c1
        cnt['clocks all nop'] += c2
        by_prog[(h, pcs[0] if pcs else 0)] += sum(1 for k in keep if not k)
    pf = lambda x: '%.3f M' % (cnt[x] / frames / 1e6)
    print('runs %d, codes %d, frames %d, D_up %d, D_acc %d' % (len(runs), len(codes), frames, d_up, d_acc))
    for k in ('pairs', 'nop pairs', 'upper NOP only', 'lower NOP only', 'removable', 'pairing bound', 'bound branches', 'bound call'):
        print('%-16s %s for each frame (%.1f %% of the pairs)' % (k, pf(k), 100.0 * cnt[k] / max(1, cnt['pairs'])))
    print('model clocks: all pairs %s, without the removable NOP pairs %s (%.1f %%), without all NOP pairs %s (%.1f %%)' % (
        pf('clocks'), pf('clocks removable'), 100.0 * (cnt['clocks removable'] - cnt['clocks']) / cnt['clocks'],
        pf('clocks all nop'), 100.0 * (cnt['clocks all nop'] - cnt['clocks']) / cnt['clocks']))
    print('model clocks for each pair: %.3f' % (cnt['clocks'] / cnt['pairs']))
    print('programs with the most removable pairs (code hash, first pair, pairs in the window):')
    for (h, s), v in by_prog.most_common(8):
        print('  %016X %04X %d' % (h, s * 8, v))


if __name__ == '__main__':
    main()
