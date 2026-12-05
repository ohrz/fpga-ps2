#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : VU1 commands of a GS dump as vu1_port sees them (KNOWLEDGE K280)
#  File       : vu1gaps.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-23
# -----------------------------------------------------------------------------
#  Description:
#  vu1gaps.py <dump> <first frame> [<last frame>]
#  The dump comes from a run with PS2_VU1_FPGA=1 and PS2_GS_DUMP (format: docs/gs-dump.md of the fork). Each GIF tag
#  of the stream is one command of vu1_port: a VU1 command (FLG 2 and the magic value) or PASS (all other tags, with
#  the body). The script gives for each frame the count and the quadwords of each command type.
#  With DOVL, only a DATA command without sync can start while a program runs. CODE, DATA with sync and PASS wait
#  for the end of the program, and the commands behind them in the ring also wait. The script adds the quadwords of
#  these commands from a blocking command to the next RUN. This is an estimate of the time without a program: one
#  VU clock for each quadword, two for CODE. The script does not know the length of the programs.
#  It also gives the sizes of the PASS packets and of the runs of PASS packets without a VU1 command between them.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import collections
import struct
import sys

MAGIC = 0x56553143


def read(path, first, last):
    """Commands [frame, kind, quadwords with the tag, sync] of the frames first to last."""
    cmds, left, frame = [], 0, -1
    with open(path, 'rb') as f:
        if f.read(8) != b'FRGSDUMP':
            sys.exit('vu1gaps: not a GS dump')
        f.read(8)
        while True:
            h = f.read(8)
            if len(h) < 8:
                break
            typ, arg, _, length = struct.unpack('<BBHI', h)
            if typ == 4:
                frame = struct.unpack('<Q', f.read(length)[:8])[0]
                if frame > last:
                    break
                continue
            if typ != 1 or frame < first:
                f.seek(length, 1)
                continue
            data = f.read(length)
            i, n = 0, length // 16
            while i < n:
                if left:
                    k = min(left, n - i)
                    left -= k
                    cmds[-1][2] += k
                    i += k
                    continue
                lo, hi = struct.unpack_from('<QQ', data, i * 16)
                nloop, flg, nreg = lo & 0x7FFF, (lo >> 58) & 3, (lo >> 60) & 15 or 16
                if flg == 2 and (lo >> 16) & 0xFFFFFFFF == MAGIC:
                    op = hi & 0xFF
                    kind = {1: 'CODE', 2: 'DATA', 3: 'RUN'}.get(op, 'OP%d' % op)
                    sync = (hi >> 57) & 1 if op == 2 else 0
                    left = nloop if op in (1, 2) else 0
                else:
                    kind, sync = 'PASS', 0
                    left = nloop * nreg if flg == 0 else (nloop * nreg + 1) // 2 if flg == 1 else nloop
                cmds.append([frame, kind + ('s' if sync else ''), 1, sync])
                i += 1
    return cmds


def report(fr, cs):
    count, qw, after = collections.Counter(), collections.Counter(), collections.Counter()
    runs = blocked = 0
    run_seen = blocking = False
    for _, kind, q, _ in cs:
        count[kind] += 1
        qw[kind] += q
        if kind == 'RUN':
            runs += 1
            run_seen, blocking = True, False
            continue
        if run_seen and not blocking and kind != 'DATA':
            blocking = True
            blocked += 1
        if blocking:
            after[kind] += q
    clocks = sum(after.values()) + after['CODE']
    print('frame %d: RUN %d, gaps with a blocking command %d' % (fr, runs, blocked))
    for kind in sorted(count):
        print('  %-5s %6d commands %8d quadwords, %7d after the end of a program' % (kind, count[kind], qw[kind], after[kind]))
    print('  estimate of the VU clocks without a program: %d' % clocks)
    sizes = sorted(q for _, kind, q, _ in cs if kind == 'PASS')
    if sizes:
        print('  PASS packets: %d, median %d, maximum %d quadwords' % (len(sizes), sizes[len(sizes) // 2], sizes[-1]))
    seq, cur = [], 0
    for _, kind, q, _ in cs:
        if kind == 'PASS':
            cur += q
        elif cur:
            seq.append(cur)
            cur = 0
    if seq:
        print('  runs of PASS packets: %d, maximum %d quadwords' % (len(seq), max(seq)))


def main():
    if len(sys.argv) < 3:
        sys.exit('usage: vu1gaps.py <dump> <first frame> [<last frame>]')
    first = int(sys.argv[2])
    last = int(sys.argv[3]) if len(sys.argv) > 3 else first
    cmds = read(sys.argv[1], first, last)
    for fr in range(first, last + 1):
        cs = [c for c in cmds if c[0] == fr]
        if cs:
            report(fr, cs)


if __name__ == '__main__':
    main()
