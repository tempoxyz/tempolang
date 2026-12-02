
import sys, subprocess, bisect, collections, re, os
syms, data, who = sys.argv[1], sys.argv[2], sys.argv[3]
S=[]
for l in open(syms):
    f=l.split()
    if len(f)>=2:
        try: S.append((int(f[0],16),f[1]))
        except: pass
S.sort(); SA=[a for a,_ in S]
memo={}
def fn(ip):
    r=memo.get(ip)
    if r is None:
        if ip>=0xffff800000000000: r='[kernel]'
        elif SA[0]<=ip<SA[-1]+0x100000:
            i=bisect.bisect_right(SA,ip)-1; r=S[i][1]
        else: r='[jit]'
        memo[ip]=r
    return r
P='/usr/lib/linux-tools-6.8.0-151/perf'
p=subprocess.Popen([P,'script','-i',data,'-F','pid,period,ip'],stdout=subprocess.PIPE,text=True,stderr=subprocess.DEVNULL)
stacks=collections.defaultdict(list)
cur=None
samples=[]
for l in p.stdout:
    if not l.strip():
        if cur: samples.append(cur); cur=None
        continue
    if l[0] not in ' \t':
        if cur: samples.append(cur)
        x=l.split()
        try: cur=[x[0],int(x[1]),[]]
        except: cur=None
    elif cur is not None:
        try: cur[2].append(fn(int(l.split()[0],16)))
        except: pass
if cur: samples.append(cur)
byp=collections.Counter(s[0] for s in samples)
def isW(s): return any(f in ('d3b_build',) for f in s[2])
wp=collections.Counter(s[0] for s in samples if isW(s)).most_common(1)
root=byp.most_common(1)[0][0]
target = wp[0][0] if who=='W' and wp else root
tot=0; inx=0; leaf=collections.Counter(); incl=collections.Counter(); callers=collections.Counter()
for pid,per,st in samples:
    if pid!=target: continue
    tot+=per
    if 'imp_execute' in st:
        inx+=per
        lf=st[0] if st else '?'
        leaf[lf]+=per
        seen=set()
        for f in st:
            if f not in seen: incl[f]+=per; seen.add(f)
        i=st.index('imp_execute'); callers[' < '.join(st[i:i+4])]+=per
print('%s pid %s: total Gcyc %.2f, inside imp_execute %.2f'%(who,target,tot/1e9,inx/1e9))
print('callers:', '; '.join('%s %.2f'%(k,v/1e9) for k,v in callers.most_common(4)))
print('leaf top:', ', '.join('%s %.3f'%(k,v/1e9) for k,v in leaf.most_common(25)))
print('incl top:', ', '.join('%s %.3f'%(k,v/1e9) for k,v in incl.most_common(45)))

