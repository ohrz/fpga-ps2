#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Share of the samples on an MSR or MRS of the FPCR and on the instructions after it (KNOWLEDGE K309).

perfsamp-fpcr.py SAMPLES PROGRAM TID
"""
import sys, struct, collections
samp, prog, tid = sys.argv[1], sys.argv[2], sys.argv[3]
data = open(prog, 'rb').read()
# ELF64 section headers
shoff = struct.unpack_from('<Q', data, 0x28)[0]; shentsize, shnum, shstrndx = struct.unpack_from('<HHH', data, 0x3A)
secs = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * shentsize) for i in range(shnum)]
strtab = secs[shstrndx]
def nm(o): e = data.index(b'\0', strtab[4] + o); return data[strtab[4] + o:e].decode()
text = [s for s in secs if nm(s[0]) == '.text'][0]
addr, off, size = text[3], text[4], text[5]
def word(pc):
    if addr <= pc < addr + size: return struct.unpack_from('<I', data, off + pc - addr)[0]
    return None
pcs = collections.Counter(int(l.split()[2], 16) for l in open(samp, errors='replace') if l.startswith('S ') and l.split()[1] == tid)
tot = sum(pcs.values())
msr = lambda w: w is not None and (w & 0xFFFFFFE0) == 0xD51B4400
mrs = lambda w: w is not None and (w & 0xFFFFFFE0) == 0xD53B4400
at = sum(c for pc, c in pcs.items() if msr(word(pc)))
after = sum(c for pc, c in pcs.items() if msr(word(pc - 4)))
after2 = sum(c for pc, c in pcs.items() if msr(word(pc - 8)))
mr = sum(c for pc, c in pcs.items() if mrs(word(pc)) or mrs(word(pc - 4)))
nmsr = sum(1 for i in range(0, size, 4) if msr(struct.unpack_from('<I', data, off + i)[0]))
print(f'samples {tot}: on msr fpcr {100*at/tot:.2f} %, next instr {100*after/tot:.2f} %, +2 {100*after2/tot:.2f} %, mrs or after {100*mr/tot:.2f} %; static msr fpcr {nmsr}')
