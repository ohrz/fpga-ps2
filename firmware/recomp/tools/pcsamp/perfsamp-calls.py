#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Samples of the unit functions in the entry part (start to the first BR, the jump table of the entries)
and in the epilogues (loads from sp to RET) (KNOWLEDGE K311).

perfsamp-calls.py SAMPLES PROGRAM TID
"""
import sys, struct, subprocess, bisect, collections
samp, prog, tid = sys.argv[1:4]
data = open(prog, 'rb').read()
shoff = struct.unpack_from('<Q', data, 0x28)[0]; shentsize, shnum, shstrndx = struct.unpack_from('<HHH', data, 0x3A)
secs = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * shentsize) for i in range(shnum)]
st = secs[shstrndx]
nm = lambda o: data[st[4] + o:data.index(b'\0', st[4] + o)].decode()
text = [s for s in secs if nm(s[0]) == '.text'][0]; base, off, size = text[3], text[4], text[5]
word = lambda pc: struct.unpack_from('<I', data, off + pc - base)[0] if base <= pc < base + size else 0
syms = []
for l in subprocess.run(['llvm-nm-18', '-n', '--defined-only', prog], capture_output=True, text=True).stdout.split('\n'):
    p = l.split()
    if len(p) == 3 and p[1] in 'tT': syms.append((int(p[0], 16), p[2]))
addrs = [a for a, _ in syms]
pcs = collections.Counter(int(l.split()[2], 16) for l in open(samp, errors='replace') if l.startswith('S ') and l.split()[1] == tid)
tot = sum(pcs.values())
is_ret = lambda w: w == 0xD65F03C0
def epi(w):
    return ((w & 0xFFC003E0) in (0xA94003E0, 0xA8C003E0, 0x6D4003E0, 0x6CC003E0, 0xFD4003E0)) or (w & 0xFF8003FF) == 0x910003FF or is_ret(w)
entry_end = {}
c = collections.Counter()
for pc, n in pcs.items():
    i = bisect.bisect_right(addrs, pc) - 1
    if i < 0 or not syms[i][1].startswith('_ZN3gen9unit_'): continue
    f = syms[i][0]
    c['unit'] += n
    if f not in entry_end:
        a = f
        while a < f + 4096 and (word(a) & 0xFFFFFC1F) != 0xD61F0000: a += 4
        entry_end[f] = a
    if pc <= entry_end[f]: c['entry'] += n; continue
    if epi(word(pc)):
        a = pc
        while a < pc + 64 and epi(word(a)) and not is_ret(word(a)): a += 4
        if is_ret(word(a)): c['epilogue'] += n; continue
    if epi(word(pc - 4)):  # the instruction after a load pair of the tail
        a = pc - 4
        while a < pc + 64 and epi(word(a)) and not is_ret(word(a)): a += 4
        if is_ret(word(a)) : c['after epilogue load'] += n
print(f'samples {tot}, in unit functions {100*c["unit"]/tot:.2f} %')
for k in ('entry', 'epilogue', 'after epilogue load'): print(f'  {k}: {100*c[k]/tot:.2f} %')
