#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Evaluation of the samples of pcsamp.c.

pcsamp-sym.py SAMPLES SYMBOLS [LINES [WINDOW_MS]]
SAMPLES is the file PCSAMP_OUT. SYMBOLS comes from: nm -C --defined-only -n <program> | grep -i " [tw] ".
The program must have "ps2run" in its name. The output is the share of each function for each thread.
A PC in a library has the function of the link register after "<-". LINES is the number of functions
for each thread (default 14). WINDOW_MS selects the last WINDOW_MS milliseconds of the run.
"""
import sys,bisect,collections
syms=[]
for l in open(sys.argv[2]):
    p=l.rstrip('\n').split(' ',2)
    syms.append((int(p[0],16),p[2]))
addrs=[a for a,_ in syms]
maps=[]; samples=[]
for l in open(sys.argv[1],errors='replace'):
    if l.startswith('S '):
        p=l.split(); samples.append((p[1],int(p[2],16),int(p[3],16),int(p[4],16)))
    elif '-' in l[:30]:
        p=l.split(); a,b=p[0].split('-'); maps.append((int(a,16),int(b,16),int(p[2],16),p[5] if len(p)>5 else ''))
base=min(a for a,b,o,n in maps if 'ps2run' in n)
# A program without PIE (K179) has absolute symbol addresses: then the PC is the symbol address
if addrs and addrs[0]>=base: base=0
def name(pc):
    for a,b,o,n in maps:
        if a<=pc<b:
            if 'ps2run' in n:
                i=bisect.bisect_right(addrs,pc-base)-1
                return syms[i][1] if i>=0 else '?'
            return '['+n.split('/')[-1]+']'
    return '[?]'
tend=max(x[3] for x in samples); win=int(sys.argv[4]) if len(sys.argv)>4 else 10**9
print('window ms',win,'run ms',tend-min(x[3] for x in samples))
by=collections.defaultdict(collections.Counter)
for t,pc,lr,ms in samples:
    if ms<tend-win: continue
    n=name(pc)
    if n.startswith('['): n=n+' <- '+name(lr)
    by[t][n]+=1
for t,c in sorted(by.items(), key=lambda x:-sum(x[1].values())):
    tot=sum(c.values()); print('thread',t,tot)
    for n,k in c.most_common(int(sys.argv[3]) if len(sys.argv)>3 else 14): print(f'  {100*k/tot:5.1f} % {k:5d} {n[:110]}')
