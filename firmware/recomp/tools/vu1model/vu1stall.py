#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Causes of the clocks without an issue in a trace of vu1_core_tb (KNOWLEDGE K291)
#  File       : vu1stall.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-24
# -----------------------------------------------------------------------------
#  Description:
#  vu1stall.py <vectors> <trace>
#  The trace of vu1_core_tb (generic TRACE) has one line for each clock while a program runs: the address of the
#  issued pair, or one letter for a clock without an issue (u upper unit, b lower unit busy, f flag queue full,
#  h lower hazard, o other). The letters are exact (simulation). The script gives each such clock to the pair that
#  issues next and finds a finer cause from the words of this pair and of the pairs before it:
#    u: Q (the word reads Q while a DIV, SQRT or RSQRT is open), ACC (MADD or MSUB after a word that writes ACC),
#       load (a lower load writes a register of the word), VF (a register that an upper word writes), other.
#    h: EFU (WAITP or an EFU word while the EFU is busy), DIV (a divide word while the divide unit is busy),
#       VI (the word reads a VI register that ILW or ILWR writes), VF (a VF lane that an upper word writes), other.
#    o: flag word, store during XGKICK, XGKICK during XGKICK, other.
#    b and f: the kind of the word before the wait.
#  The finer causes are estimates: the script looks at the distance of the last writer only.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vu1model import ACC, dec_lower, dec_upper, load_codes  # noqa: E402


def lower_info(lo):
    """(special index or None, major)"""
    major = lo >> 25
    if major == 0x40 and (lo & 63) >= 0x3C:
        return ((lo >> 6) & 31) * 4 + (lo & 3), major
    return None, major


def vi_reads(lo):
    """VI registers that a lower word reads (an estimate of the rules of vu_lower)."""
    idx, major = lower_info(lo)
    it = (lo >> 16) & 15
    is_ = (lo >> 11) & 15
    if idx is not None:
        if idx in (0x34, 0x35, 0x36, 0x37, 0x3E, 0x3F, 0x3C, 0x3D, 0x6C):
            return {is_}
        return set()
    if major in (0x00, 0x01, 0x04, 0x05, 0x08, 0x09, 0x18, 0x1A, 0x1B, 0x24, 0x25):
        return {is_} | ({it} if major in (0x01, 0x05) else set())
    if major in (0x28, 0x29):
        return {is_, it}
    if 0x2C <= major <= 0x2F:
        return {is_}
    if major == 0x40:
        return {is_, it}
    return set()


def vi_write(lo):
    idx, major = lower_info(lo)
    if major == 0x04 or idx == 0x3E:
        return (lo >> 16) & 15
    return None


def kind_name(lo, ibit):
    if ibit:
        return 'immediate'
    idx, major = lower_info(lo)
    if idx is not None:
        return {0x38: 'DIV', 0x39: 'SQRT', 0x3A: 'RSQRT', 0x3B: 'WAITQ', 0x7B: 'WAITP', 0x7C: 'MFP',
                0x6C: 'XGKICK', 0x34: 'LQI', 0x36: 'LQD', 0x35: 'SQI', 0x37: 'SQD', 0x3E: 'ILWR', 0x3F: 'ISWR'}.get(
                    idx, 'EFU' if idx >= 0x70 else 'special %02X' % idx)
    return {0x00: 'LQ', 0x01: 'SQ', 0x04: 'ILW', 0x05: 'ISW'}.get(major, 'major %02X' % major)


def main():
    progs = load_codes(sys.argv[1])
    cnt = collections.Counter()
    pairs = 0
    clocks = 0
    with open(sys.argv[2]) as f:
        lines = [l.strip() for l in f]
    # split into runs
    runs, cur = [], None
    for l in lines:
        if l == 'G':
            cur = []
            runs.append(cur)
        elif l and cur is not None:
            cur.append(l)
    for code, run in zip(progs, runs):
        hist = []            # issued pairs: (clock, hi, lo)
        pending = []         # stall letters before the next issue
        q_open = False
        efu_open = False
        for clk, l in enumerate(run):
            clocks += 1
            if len(l) == 1:
                pending.append(l)
                continue
            pc = int(l, 16)
            hi, lo = code.get(pc >> 3, (0, 0))
            ibit = (hi >> 31) & 1
            pairs += 1
            if pending:
                ok, fs, ft, tgt, uacc, rq = dec_upper(hi)
                rd, wr, kind = dec_lower(lo) if not ibit else ([], None, '')
                idx, major = lower_info(lo) if not ibit else (None, None)
                for letter in pending:
                    cause = letter + ' '
                    if letter == 'u':
                        regs = {r for r in (fs, ft) if r}
                        c = 'other'
                        if rq and q_open:
                            c = 'Q'
                        else:
                            for (_, phi, plo) in reversed(hist[-6:]):
                                pok, _, _, ptgt, _, _ = dec_upper(phi)
                                if not (phi >> 31) & 1:
                                    _, pwr, pkind = dec_lower(plo)
                                    if pkind == 'ld' and pwr in regs:
                                        c = 'load'
                                        break
                                if pok and uacc and ptgt == ACC:
                                    c = 'ACC'
                                    break
                                if pok and ptgt and ptgt in regs:
                                    c = 'VF'
                                    break
                        cause += c
                    elif letter == 'h':
                        c = 'other'
                        if idx == 0x7B or (idx is not None and idx >= 0x70 and idx != 0x7C):
                            c = 'EFU'
                        elif idx in (0x38, 0x39, 0x3A):
                            c = 'DIV'
                        else:
                            vr = vi_reads(lo) if not ibit else set()
                            for (_, phi, plo) in reversed(hist[-2:]):
                                if not (phi >> 31) & 1 and vi_write(plo) in vr and vi_write(plo):
                                    c = 'VI after ILW'
                                    break
                            if c == 'other':
                                regs = {r for r in rd if r} | ({wr} if wr else set())
                                for (_, phi, plo) in reversed(hist[-6:]):
                                    pok, _, _, ptgt, _, _ = dec_upper(phi)
                                    if pok and ptgt and ptgt in regs:
                                        c = 'VF'
                                        break
                                    if not (phi >> 31) & 1:
                                        _, pwr, pkind = dec_lower(plo)
                                        if pkind == 'ld' and pwr in regs:
                                            c = 'load'
                                            break
                        cause += c
                    elif letter == 'o':
                        if ibit:
                            cause += 'other'
                        elif 0x10 <= major <= 0x1C and major not in (0x11, 0x15, 0x19):
                            cause += 'flag word'
                        elif major in (0x01, 0x05) or idx in (0x35, 0x37, 0x3F):
                            cause += 'store during XGKICK'
                        elif idx == 0x6C:
                            cause += 'XGKICK during XGKICK'
                        else:
                            cause += 'other ' + kind_name(lo, ibit)
                    else:
                        if hist:
                            cause += 'after ' + kind_name(hist[-1][2], (hist[-1][1] >> 31) & 1)
                    cnt[cause] += 1
                pending = []
            if not ibit:
                if idx_is(lo, (0x38, 0x39, 0x3A)):
                    q_open = True
                if idx_is(lo, (0x3B,)):
                    q_open = False
            if rq_of(hi):
                q_open = False
            hist.append((clk, hi, lo))
        for letter in pending:
            cnt[letter + ' (end)'] += 1
    stalls = sum(cnt.values())
    print('programs %d, pairs %d, clocks %d (%.3f for each pair), clocks without an issue %d (%.3f for each pair)' % (
        len(runs), pairs, clocks, clocks / max(1, pairs), stalls, stalls / max(1, pairs)))
    for k, v in sorted(cnt.items(), key=lambda x: -x[1]):
        print('  %-32s %8d  %.4f for each pair  %5.2f %% of the clocks' % (k, v, v / pairs, 100.0 * v / clocks))


def idx_is(lo, values):
    idx, _ = lower_info(lo)
    return idx in values


def rq_of(hi):
    return dec_upper(hi)[5]


if __name__ == '__main__':
    main()
