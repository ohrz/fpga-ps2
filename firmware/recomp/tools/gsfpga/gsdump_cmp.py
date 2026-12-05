#!/usr/bin/env python3
# ----------------------------------------------------------------------------------
#  Title      : Compare the GIF stream of two GS dumps (FPGA GS backend of the runtime)
#  File       : gsdump_cmp.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: gsdump_cmp.py REFERENCE TEST [--frames N]
#               REFERENCE is the dump of the CPU GS (PS2_GS_DUMP). TEST is the dump of the
#               model of the FPGA GS (PS2_GS_FPGA_MODEL). The script joins the GIF payloads of
#               all paths of each file into one byte stream and compares the streams byte for
#               byte. It also compares each VSYNC record (payload and position in the stream)
#               and the position of each GS reset (REFERENCE kind 0 or 1, TEST kind 1).
#               --frames N compares only up to the N-th VSYNC record of REFERENCE.
#               Exit code 0: equal. 1: different. 2: a file is not a dump.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
import struct
import sys


def records(path):
    with open(path, 'rb') as f:
        data = f.read()
    if data[:8] != b'FRGSDUMP' or struct.unpack_from('<I', data, 8)[0] != 1:
        print(f'{path}: not a GS dump of version 1')
        sys.exit(2)
    at = 16
    while at + 8 <= len(data):
        kind, arg = data[at], data[at + 1]
        n = struct.unpack_from('<I', data, at + 4)[0]
        if at + 8 + n > len(data):
            break
        yield kind, arg, data[at + 8:at + 8 + n]
        at += 8 + n


def summary(path, frames):
    stream = bytearray()
    vsyncs = []   # (stream offset, payload)
    resets = []   # (stream offset, kind)
    paths = [0, 0, 0, 0]
    for kind, arg, payload in records(path):
        if kind == 1:
            stream += payload
            paths[arg] += len(payload) // 16
        elif kind == 3:
            resets.append((len(stream), arg))
        elif kind == 4:
            vsyncs.append((len(stream), payload))
            if frames and len(vsyncs) >= frames:
                break
        elif kind == 2:
            print(f'{path}: READ record at stream byte {len(stream)}')
    return stream, vsyncs, resets, paths


def main():
    args = sys.argv[1:]
    frames = 0
    if '--frames' in args:
        i = args.index('--frames')
        frames = int(args[i + 1])
        del args[i:i + 2]
    if len(args) != 2:
        print(__doc__ or 'usage: gsdump_cmp.py REFERENCE TEST [--frames N]')
        return 2
    ref, test = (summary(p, frames) for p in args)
    ok = True
    print(f'reference: {len(ref[0]) // 16} quadwords (path 1/2/3: {ref[3][1]}/{ref[3][2]}/{ref[3][3]}), '
          f'{len(ref[1])} vsync, resets {[k for _, k in ref[2]]}')
    print(f'test:      {len(test[0]) // 16} quadwords, {len(test[1])} vsync, resets {[k for _, k in test[2]]}')
    n = min(len(ref[0]), len(test[0]))
    if frames:  # the test stream can go on after the last vsync of the reference
        test_stream = test[0][:len(ref[0])]
    else:
        test_stream = test[0]
    if ref[0] != test_stream:
        ok = False
        first = next((i for i in range(n) if ref[0][i] != test[0][i]), n)
        print(f'FAIL GIF stream: first difference at byte {first} (quadword {first // 16}), lengths {len(ref[0])} and {len(test_stream)}')
    else:
        print(f'PASS GIF stream: {len(ref[0])} bytes equal')
    if len(test[1]) < len(ref[1]):
        ok = False
        print(f'FAIL vsync: {len(ref[1])} in the reference, {len(test[1])} in the test')
    bad = [i for i, (a, b) in enumerate(zip(ref[1], test[1])) if a != b]
    if bad:
        ok = False
        i = bad[0]
        print(f'FAIL vsync: {len(bad)} records differ, first is record {i}: reference at byte {ref[1][i][0]}, test at byte {test[1][i][0]}')
    else:
        print(f'PASS vsync: {min(len(ref[1]), len(test[1]))} records equal (payload and position in the stream)')
    ref_resets = [o for o, k in ref[2] if k in (0, 1)]
    test_resets = [o for o, k in test[2] if k == 1][:len(ref_resets)]
    if ref_resets != test_resets:
        ok = False
        print(f'FAIL GS resets: reference at {ref_resets[:8]}, test at {test_resets[:8]}')
    else:
        print(f'PASS GS resets: {len(ref_resets)} at the same stream positions')
    print('RESULT ' + ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
