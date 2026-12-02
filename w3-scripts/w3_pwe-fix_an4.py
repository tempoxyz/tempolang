import sys,re,statistics as S
# an4.py DIR...: where the interval goes, per call whose block held >= 1000 txs (P line t), with the PP stages
def kv(line): return {m.group(1):int(m.group(2)) for m in re.finditer(r'(\w+)=(\d+)',line)}
def mean(a): return sum(a)/len(a) if a else float('nan')
def p50(a): return S.median(a) if a else float('nan')
for W in sys.argv[1:]:
    P=[];PP={}
    for line in open(W+'/lone.out',errors='replace'):
        f=line.split()
        if not f: continue
        if f[0]=='P' and len(f)>3 and ' t=' in line and ' w=' in line:
            d=kv(line); d['h']=int(f[1]) if f[1].isdigit() else -1; P.append(d)
        elif f[0]=='PP' and len(f)>2 and f[1].isdigit(): PP[int(f[1])]=kv(line)
    rows=[]
    for a,b in zip(P,P[1:]):
        if b.get('t',0)<1000 or a.get('t',0)<1000: continue
        iv=b['w']-a['w']; pp=PP.get(b['h'],{})
        rows.append(dict(iv=iv,t=b['t'],wait=b.get('wait_us',0)/1000,b=b.get('b',0),x=b.get('x',0),pace=b.get('pace_ms',0),
            sel=pp.get('sel_us',0)/1000,exe=pp.get('exe_us',0)/1000,dfr=pp.get('dfr_us',0)/1000,psl=pp.get('psl_us',0)/1000,call=pp.get('call_us',0)/1000,att=pp.get('wait_us',0)/1000,seal=pp.get('seal_us',0)/1000,nt=pp.get('nt',0)))
    if not rows: print(W,'no rows'); continue
    k=['iv','t','nt','wait','pace','b','x','call','sel','exe','dfr','psl','att','seal']
    print('== %s: %d intervals of blocks >=1000 txs, tx/s %.0f'%(W.rstrip('/').split('/')[-1],len(rows),sum(r['t'] for r in rows)/sum(r['iv'] for r in rows)*1000))
    print('   mean: '+' '.join('%s=%.1f'%(c,mean([r[c] for r in rows])) for c in k))
    print('   p50:  '+' '.join('%s=%.1f'%(c,p50([r[c] for r in rows])) for c in k))
