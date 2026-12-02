
import json,sys,re
def wtx(f):
    PWN=['posted','ref_busy','ref_other','taken','tfail','wfail','cut','skip','forks','post_us','queue_us','exec_us','base_us','dec_dump_us','handoff_us','take_us','w_minflt','v_minflt','txs','reads','store','cache','job_us']
    best=None
    for line in open(f,errors='replace'):
        m=re.search(r'disk3 build worker ([0-9/]+)',line)
        if m:
            v=[int(x) for x in m.group(1).split('/') if x!='']
            if len(v)>=32 and (best is None or v[3]>=best[3]): best=v
    return dict(zip(PWN,best))
L=json.load(open(sys.argv[1])); W=json.load(open(sys.argv[2])); ltx=float(sys.argv[3]); werr=sys.argv[4]
k=wtx(werr); wtxn=float(k['txs'])
print('W txs',wtxn,'W exec_us/tx %.2f'%(k['exec_us']/wtxn), 'reads/tx %.2f store/tx %.3f'%(k['reads']/wtxn,k['store']/wtxn))
lp=max(L, key=lambda p: (L[p]['parent'] is None, sum(L[p]['ev']['cycles'].values())))
wp=max([p for p in W if W[p]['parent'] is not None and 'r3_wmain' not in W[p]['ev']['cycles']], key=lambda p: sum(W[p]['ev']['cycles'].values()))
lc=L[lp]['ev']['cycles']; wc=W[wp]['ev']['cycles']
GHZ=float(sys.argv[5]) if len(sys.argv)>5 else 1.0
print('L pid',lp,'W pid',wp)
names=set(wc)|set(lc)
rows=[]
for n in names:
    a=lc.get(n,0)/ltx/1e3; b=wc.get(n,0)/wtxn/1e3   # kcycles per tx
    rows.append((b-a,n,a,b))
inW=[r for r in rows if wc.get(r[1],0)>0]
print('sum over fns W runs: L %.1f kcyc/tx, W %.1f kcyc/tx'%(sum(r[2] for r in inW), sum(r[3] for r in inW)))
print('W total %.1f kcyc/tx'%(sum(wc.values())/wtxn/1e3))
rows.sort(reverse=True)
print('top W>L:'); [print('  %-36s L %.2f W %.2f d %+.2f'%(n,a,b,d)) for d,n,a,b in rows[:25]]
print('top L>W (in W set):'); [print('  %-36s L %.2f W %.2f d %+.2f'%(n,a,b,d)) for d,n,a,b in sorted(inW)[:12]]

