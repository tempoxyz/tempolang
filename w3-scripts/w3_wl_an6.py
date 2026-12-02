
import json,collections,re
B='/home/hand/w3/wl/pq/m-%s-%s%s.prof.json'
TX=150994.0
def proc(J, which):
    lp=[p for p in J if J[p]['parent'] is None][0]
    if which=='L': return J[lp]['ev']
    ws=[p for p in J if any(k.startswith('d3r_') for e in J[p]['ev'] for k in J[p]['ev'][e]) and p!=lp]
    ws.sort(key=lambda p:-sum(J[p]['ev'][list(J[p]['ev'])[0]].values()))
    return J[ws[0]]['ev']
def cat(n):
    if n=='[kernel]': return 'kernel'
    if n.startswith('d3r_') or n.startswith('v3t_rd') or n.startswith('v2l_') or n.startswith('sd2r_') or n.startswith('d3w_'): return 'forked-reader'
    if n.startswith('v3t_') or n.startswith('r3_') : return 'table-direct'
    if n.startswith('mp_') or n.startswith('rcw_') or n.startswith('ak_') or n.startswith('spv_') or n.startswith('nd_sip') or n.startswith('jit:bls') or n in ('mp_line',): return 'L-other'
    if n.startswith('d3b_') or n.startswith('d3q_') or n.startswith('ovl_') or n.startswith('pr_') or n.startswith('d3sf') or n.startswith('mem_copy') : return 'job/pipeline'
    return 'exec'
agg={}
for who,arm in (('L','pipe'),('W','pwe')):
    for ev,pref in (('cycles','c'),('instructions','c'),('cache-misses','m'),('dTLB-load-misses','m')):
        tot=collections.Counter(); fns=collections.Counter()
        for r in '123':
            J=json.load(open(B%(arm,pref,r)))
            e=proc(J,who).get(ev,{})
            for n,v in e.items(): tot[cat(n)]+=v/3/TX; fns[n]+=v/3/TX
        agg[(who,ev)]=(tot,fns)
cats=['exec','forked-reader','table-direct','job/pipeline','kernel','L-other']
print('per tx, mean of 3 runs each (L: pipe arm validator; W: pwe arm build worker)')
for ev in ('cycles','instructions','cache-misses','dTLB-load-misses'):
    print(ev)
    for c in cats:
        print('   %-14s L %9.1f  W %9.1f'%(c, agg[('L',ev)][0][c], agg[('W',ev)][0][c]))
# exec fns common: ratio
Lc=agg[('L','cycles')][1]; Wc=agg[('W','cycles')][1]; Li=agg[('L','instructions')][1]; Wi=agg[('W','instructions')][1]
Lm=agg[('L','cache-misses')][1]; Wm=agg[('W','cache-misses')][1]; Lt=agg[('L','dTLB-load-misses')][1]; Wt=agg[('W','dTLB-load-misses')][1]
common=[n for n in Wc if cat(n)=='exec' and Lc.get(n,0)>0]
sl=sum(Lc[n] for n in common); sw=sum(Wc[n] for n in common)
il=sum(Li.get(n,0) for n in common); iw=sum(Wi.get(n,0) for n in common)
print('exec fns in both: L %.0f cyc/tx (%.0f ins, IPC %.2f, cm %.1f, tlb %.1f)  W %.0f cyc/tx (%.0f ins, IPC %.2f, cm %.1f, tlb %.1f)'%(sl,il,il/sl,sum(Lm.get(n,0) for n in common),sum(Lt.get(n,0) for n in common),sw,iw,iw/sw,sum(Wm.get(n,0) for n in common),sum(Wt.get(n,0) for n in common)))
d=sorted(((Wc[n]-Lc.get(n,0),n) for n in Wc if cat(n)=='exec'), reverse=True)[:15]
print('exec fns W-L cyc/tx:', ', '.join('%s %+.0f (L %.0f W %.0f)'%(n,x,Lc.get(n,0),Wc[n]) for x,n in d))
d=sorted(((Wc.get(n,0)-Lc.get(n,0),n) for n in Lc if cat(n)=='exec'))[:10]
print('exec fns L-W cyc/tx:', ', '.join('%s %+.0f (L %.0f W %.0f)'%(n,x,Lc.get(n,0),Wc.get(n,0)) for x,n in d))
fr=sorted(((v,n) for n,v in Wc.items() if cat(n)=='forked-reader'), reverse=True)[:12]
print('W forked-reader:', ', '.join('%s %.0f'%(n,v) for v,n in fr))
td=sorted(((v,n) for n,v in Lc.items() if cat(n)=='table-direct' and not n.startswith('r3_')), reverse=True)[:10]
print('L table-direct:', ', '.join('%s %.0f'%(n,v) for v,n in td))
jp=sorted(((v,n) for n,v in Wc.items() if cat(n)=='job/pipeline'), reverse=True)[:10]
print('W job/pipeline:', ', '.join('%s %.0f'%(n,v) for v,n in jp))

