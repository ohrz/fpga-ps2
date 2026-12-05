#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Cuts frames from a GS dump of ps2-native-recomp.

gsdcut.py DUMP OUT A B
The output has the header of DUMP and the records after the VSYNC record number A, up to the VSYNC
record number B (1 is the first VSYNC record of the file). Thus A = 234 and B = 235 give frame 235.
The last record of the output is the VSYNC record B with the frame count 1.
Use: core_stimulus makes a stimulus for gs_core_tb from OUT (PLAN_PERFORMANCE).
Do not put a dump of a game into a repository.
"""
import struct
import sys

src = open(sys.argv[1], 'rb')
out = open(sys.argv[2], 'wb')
first = int(sys.argv[3])
last = int(sys.argv[4])
out.write(src.read(16))
vsync = 0
gif_qw = 0
records = 0
while True:
    head = src.read(8)
    if len(head) < 8:
        break
    kind, _, _, size = struct.unpack('<BBHI', head)
    data = src.read(size)
    if kind == 4:
        vsync += 1
        if vsync == last:
            out.write(head + struct.pack('<Q', 1) + data[8:])
            break
        continue
    if vsync >= first:
        out.write(head + data)
        records += 1
        if kind == 1:
            gif_qw += size // 16
print('records', records, 'gif qw', gif_qw)
