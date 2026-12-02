
import json,sys,re,glob,collections
sys.path.insert(0,'/home/hand/w3/wl')
PWN=['posted','ref_busy','ref_other','taken','tfail','wfail','cut','skip','forks','post_us','queue_us','exec_us','base_us','dec_dump_us','handoff_us','take_us','w_minflt','v_minflt','txs','reads','store','cache','job_us']
def wtx(f):
    best=None
    for line in open(f,errors='replace'):
        m=re.search(r'disk3 build worker ([0-9/]+)',line)
        if m:
            v=[int(x) for x in m.group(1).split('/') if x!='']
            if len(v)>=32 and (best is None or v[3]>=best[3]): best=v
    return dict(zip(PWN,best)) if best else None
def ltx(log):
    for l in open(log):
        m=re.search(r'the chain holds (\d+) transactions',l)
        if m: return int(m.group(1))
def sched(f):
    first={}; last={}
    for l in open(f):
        x=l.split()
        if len(x)<6: continue
        t=float(x[0]); pid=x[1]; on=int(x[2]); rq=int(x[3]); sl=int(x[4])
        rest=x[5:]
        v=(t,on,rq,sl,rest)
        if pid not in first: first[pid]=v
        last[pid]=v
    return first,last
def pick(J):
    lp=[p for p in J if J[p]['parent'] is None][0]
    kids=[p for p in J if J[p]['parent']==lp]
    def has(p,fn): return J[p]['ev'].get('cycles',J[p]['ev'].get(list(J[p]['ev'])[0])).get(fn,0)>0
    wp=[p for p in J if any(k.startswith('d3r_') for k in J[p]['ev'][list(J[p]['ev'])[0]])]
    return lp,wp
import os
res=collections.defaultdict(list)
for arm in ['pipe','pwe']:
  for r in '123':
    base='/home/hand/w3/wl/pq/m-%s-c%s'%(arm,r)
    J=json.load(open(base+'.prof.json'))
    lp,wps=pick(J)
    first,last=sched(base+'.sched')
    tx=ltx(base+'.log')
    k=wtx(base+'/lone.err')
    line='%s c%s txs %d'%(arm,r,tx)
    def cyc(p): return sum(J[p]['ev']['cycles'].values())
    def ins(p): return sum(J[p]['ev'].get('instructions',{}).values())
    line+=' | L pid %s Gcyc %.2f IPC %.2f'%(lp,cyc(lp)/1e9, ins(lp)/max(cyc(lp),1))
    if lp in last:
        a,b=first[lp],last[lp]; line+=' L oncpu %.2fs rq %.2fs'%((b[1]-a[1])/1e9,(b[2]-a[2])/1e9)
    for wp in wps:
        if wp==lp: continue
        line+=' | W pid %s Gcyc %.2f IPC %.2f'%(wp,cyc(wp)/1e9, ins(wp)/max(cyc(wp),1))
        if wp in last:
            a,b=first[wp],last[wp]; line+=' oncpu %.2fs rq %.2fs slices %d span %.1fs'%((b[1]-a[1])/1e9,(b[2]-a[2])/1e9,b[3]-a[3],b[0]-a[0])
    if k and k['txs']:
        line+=' | Wtx %d exec %.2fus/tx(total %.2fs) job %.2fs minflt/tx %.3f'%(k['txs'],k['exec_us']/k['txs'],k['exec_us']/1e6,k['job_us']/1e6,k['w_minflt']/k['txs'])
    print(line)

