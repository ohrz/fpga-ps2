#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Samples of the generated units by the kind of the generated line (VU0, load, FPU, budget and others)
(KNOWLEDGE K308).

perfsamp-unit-lines.py SAMPLES PROGRAM TID [KINDS [N]]
KINDS: a comma list of the kinds with the hottest lines in the output.
"""
import sys, subprocess, collections, re
samp, prog, tid = sys.argv[1], sys.argv[2], sys.argv[3]
pcs = [int(l.split()[2],16) for l in open(samp, errors='replace') if l.startswith('S ') and l.split()[1]==tid]
total=len(pcs); cnt=collections.Counter(pcs); uniq=sorted(cnt)
out=subprocess.run(['llvm-symbolizer-18','--inlining','--functions=linkage','--demangle','-e',prog],input='\n'.join(hex(a) for a in uniq)+'\n',capture_output=True,text=True).stdout
files={}
def text(path, ln):
    if path not in files:
        try: files[path]=open(path).read().split('\n')
        except OSError: files[path]=[]
    L=files[path]; return L[ln-1] if 0<ln<=len(L) else ''
cls=collections.Counter(); ex=collections.defaultdict(collections.Counter)
for a,b in zip(uniq,out.split('\n\n')):
    ls=[x for x in b.strip().split('\n') if x]
    fr=[(ls[i],ls[i+1]) for i in range(0,len(ls)-1,2)]
    if not fr or not fr[-1][0].startswith('gen::unit_'): continue
    # the unit frame (outermost), its source line
    fn,loc=fr[-1]; p=loc.rsplit(':',2)
    t=text(p[0],int(p[1])) if len(p)>1 and p[1].isdigit() else ''
    inner=fr[0][0]
    s=t.strip()
    k=('ld' if re.search(r'hld|ld\d+\(|PS2_HOT\(|load',s) and not re.search(r'hst',s) else 'st' if re.search(r'hst|st\d+\(',s) else
       'branch' if 'goto' in s or s.startswith('{ const bool') else 'budget' if s.startswith('c.budget') else
       'fpu' if 'fpu' in s or 'c.f[' in s else 'vu0' if 'vu0' in s or 'vf[' in s else 'mmi' if 'mmi::' in s else
       'alu' if s.startswith('set32') or s.startswith('c.r[') else 'call' if 'call(' in s or 'return' in s else 'other')
    cls[k]+=cnt[a]; ex[k][s[:110]]+=cnt[a]
for k,v in cls.most_common(): print(f'{100*v/total:6.2f} % {k}')
for k in sys.argv[4].split(',') if len(sys.argv)>4 else ['other','ld','alu','branch','call']:
    print('--',k)
    for s,v in ex[k].most_common(int(sys.argv[5]) if len(sys.argv)>5 else 6): print(f'   {100*v/total:5.2f} % {s}')
