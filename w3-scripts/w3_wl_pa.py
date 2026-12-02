
import sys, bisect, collections, subprocess, re, os, json
syms, data, top, outj = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
P='/usr/lib/linux-tools-6.8.0-151/perf'
def load(path, hexfirst=True):
    S=[]
    for l in open(path, errors='replace'):
        f=l.split()
        if hexfirst and len(f)>=2:
            try: S.append((int(f[0],16), None, f[1]))
            except: pass
    return S
S=sorted(load(syms)); SA=[a for a,_,_ in S]
parent={}; binof={}
t=subprocess.run([P,'script','-i',data,'--show-task-events','--show-mmap-events','-F','pid'],capture_output=True,text=True).stdout
for l in t.splitlines():
    m=re.search(r'PERF_RECORD_FORK\((\d+):\d+\):\((\d+):\d+\)',l)
    if m: parent[m.group(1)]=m.group(2)
    m=re.search(r'PERF_RECORD_MMAP2 (\d+)/\d+: \[0x400000.*r-xp (\S+)',l)
    if m: binof[m.group(1)]=m.group(2)
def root(pid):
    while pid in parent and pid not in binof: pid=parent[pid]
    return pid
maps={}
def jm(pid):
    p=pid
    while True:
        f='/tmp/perf-%s.map'%p
        if os.path.exists(f):
            if f not in maps:
                M=[]
                for l in open(f,errors='replace'):
                    x=l.split(None,2)
                    if len(x)==3:
                        try: M.append((int(x[0],16),int(x[1],16),x[2].strip()))
                        except: pass
                M.sort(); maps[f]=(M,[a for a,_,_ in M])
            return maps[f]
        if p not in parent: return None
        p=parent[p]
MEMO={}
def fn(pid, ip):
    k=(jkey(pid), ip)
    r=MEMO.get(k)
    if r is None:
        r=fn0(pid, ip); MEMO[k]=r
    return r
JK={}
def jkey(pid):
    r=JK.get(pid)
    if r is None:
        p=pid
        while not __import__('os').path.exists('/tmp/perf-%s.map'%p) and p in parent: p=parent[p]
        r=(p, root(pid)); JK[pid]=r
    return r
def fn0(pid, ip):
    if ip >= 0xffff800000000000: return '[kernel]'
    b=binof.get(root(pid),'')
    if b.endswith('/bin/m') and SA[0] <= ip < SA[-1]+0x100000:
        i=bisect.bisect_right(SA,ip)-1; return S[i][2]
    if 0x400000 <= ip < 0x1000000: return '[bin:%s]'%os.path.basename(b)
    m=jm(pid)
    if m:
        M,MA=m; i=bisect.bisect_right(MA,ip)-1
        if i>=0 and ip < M[i][0]+M[i][1]: return 'jit:'+M[i][2]
    return '[jit?]'
p=subprocess.Popen([P,'script','-i',data,'-F','pid,event,period,ip'],stdout=subprocess.PIPE,text=True,stderr=subprocess.DEVNULL)
c=collections.defaultdict(lambda: collections.defaultdict(collections.Counter))
for l in p.stdout:
    f=l.split()
    if len(f)<4: continue
    try: pid=f[0]; per=int(f[1]); ev=f[2].rstrip(':'); ip=int(f[3],16)
    except: continue
    c[pid][ev][fn(pid,ip)]+=per
out={}
for pid in c:
    out[pid]={'bin':binof.get(root(pid),''),'parent':parent.get(pid),'ev':{e:dict(c[pid][e]) for e in c[pid]}}
json.dump(out,open(outj,'w'))
for pid in sorted(c, key=lambda q:-sum(c[q]['cycles'].values())):
    cy=sum(c[pid]['cycles'].values())
    if cy<3e9: continue
    print('== pid',pid,'parent',parent.get(pid),os.path.basename(binof.get(root(pid),'?')),'Gcyc %.1f'%(cy/1e9),' '.join('%s=%.3g'%(e,sum(c[pid][e].values())) for e in sorted(c[pid])))
    print('   '+', '.join('%s %.1f'%(k,100.0*v/cy) for k,v in c[pid]['cycles'].most_common(top)))

