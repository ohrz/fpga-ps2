#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  Title      : Window of a gs_core_tb stimulus file (short simulation of a frame)
#  File       : stimslice.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-13
# -----------------------------------------------------------------------------
#  Description:
#  stimslice.py <in> <out> <start %> <end %> [noimage]
#  The script reads a stimulus file of core_stimulus (lines "G <path> <qword>", the last line "V ...").
#  It writes a stimulus file that draws only the primitives of the window of quadwords from <start %> to
#  <end %> of the G lines. The quadwords before the window stay, thus the registers, the CLUT and the
#  textures have the values of the full frame. In these quadwords the script removes the drawing kicks:
#    1. PACKED XYZ2 and XYZF2 (descriptors 5 and 4): bit 111 (ADC) is set. gif_unpack then writes XYZ3 or XYZF3.
#    2. A+D writes of XYZ2 (0x05) and XYZF2 (0x04): the address becomes 0x0D or 0x0C.
#    3. REGLIST tags: the descriptors 5 and 4 become 0xD and 0xC.
#  With noimage, the script also removes the IMAGE packets, the A+D writes of TRXDIR (0x53) and HWREG (0x54)
#  before the window. Then give gs_core_tb the memory at the start of the window (generic MEMIN). Make this file
#  once with a run of the prefix only (window <start %> to <start %> + 0.01, generic MEMOUT, without noimage).
#  The IMAGE transfers of the prefix cost most of its clocks (fight frame 10500: 15 clocks for each quadword).
#  The output ends at the first GIF tag after the window when all paths are between two packets.
#  The V line of the input is the last line of the output.
#  The window gives a sample of the frame for a quick comparison of two designs (base and variant with
#  the same window). Its clocks are not the clocks of the full frame. Calibrate a window once against a full run.
# -----------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import sys

ADC = 1 << 111


def parse_tag(q):
    nloop = q & 0x7FFF
    flg = (q >> 58) & 3
    nreg = (q >> 60) & 15 or 16
    regs = [(q >> (64 + 4 * i)) & 15 for i in range(nreg)]
    if flg == 0:
        n = nloop * nreg
    elif flg == 1:
        n = (nloop * nreg + 1) // 2
    else:
        n = nloop
    return flg, regs, n


def main():
    if len(sys.argv) not in (5, 6) or (len(sys.argv) == 6 and sys.argv[5] != 'noimage'):
        sys.exit('usage: stimslice.py <in> <out> <start %> <end %> [noimage]')
    noimage = len(sys.argv) == 6
    lines = open(sys.argv[1]).read().splitlines()
    vline = [x for x in lines if x.startswith('V')]
    glines = [x for x in lines if x.startswith('G')]
    if len(vline) != 1 or len(glines) + 1 != len(lines):
        sys.exit('stimslice.py: only G lines and one V line are supported')
    a = len(glines) * float(sys.argv[3]) // 100
    b = len(glines) * float(sys.argv[4]) // 100
    st = {}        # path -> [remaining quadwords, flg, regs, index in the packet]
    out = []
    kicks = 0
    dropped = 0
    for i, ln in enumerate(glines):
        _, path, hx = ln.split()
        q = int(hx, 16)
        s = st.get(path)
        if s is None or s[0] == 0:
            # a GIF tag
            if i >= b and all(v[0] == 0 for v in st.values()):
                break
            flg, regs, n = parse_tag(q)
            if i < a and flg == 1:
                nq = q
                for k, r in enumerate(regs):
                    if r in (4, 5):
                        nq |= 8 << (64 + 4 * k)
                        kicks += 1
                q = nq
            st[path] = [n, flg, regs, 0]
            if noimage and i < a and flg >= 2:
                st[path][1] = -1          # drop the tag and the data of this IMAGE packet
                dropped += 1
                continue
        else:
            if s[1] == -1:
                s[0] -= 1
                dropped += 1
                continue
            if noimage and i < a and s[1] == 0 and s[2][s[3] % len(s[2])] == 0xE and (q >> 64) & 0xFF in (0x53, 0x54):
                # drop the A+D write, the packet keeps its length: write the address 0x7F (no register)
                q = (q & ~(0xFF << 64)) | (0x7F << 64)
                dropped += 1
            if i < a and s[1] == 0:
                r = s[2][s[3] % len(s[2])]
                if r in (4, 5) and not q & ADC:
                    q |= ADC
                    kicks += 1
                elif r == 0xE and (q >> 64) & 0xFF in (4, 5):
                    q |= 8 << 64
                    kicks += 1
            s[0] -= 1
            s[3] += 1
        out.append(f'G {path} {q:032X}')
    out.append(vline[0])
    with open(sys.argv[2], 'w') as f:
        f.write('\n'.join(out) + '\n')
    print(f'{len(glines)} quadwords in, {len(out) - 1} out, window {int(a)} to {int(b)}, {kicks} kicks removed, {dropped} IMAGE items removed')


if __name__ == '__main__':
    main()
