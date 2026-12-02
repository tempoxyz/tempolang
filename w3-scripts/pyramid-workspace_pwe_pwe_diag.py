import re,sys,statistics as st,collections
# pwe_diag.py LOG...: PP lines split by whether a PQ line (a taken worker job) printed for the block
for L in sys.argv[1:]:
    pq={}; pp=[]; P={}
    for line in open(L,errors='replace'):
        f=line.split()
        if not f: continue
        if f[0]=='PQ': pq[f[1]]=dict(x.split('=',1) for x in f if '=' in x)
        elif f[0]=='PP': pp.append((f[1],dict(x.split('=',1) for x in f if '=' in x)))
        elif f[0]=='P' and len(f)>3: P[f[1]]=dict(x.split('=',1) for x in f if '=' in x)
    print('=====',L,'PP',len(pp),'PQ',len(pq))
    groups=collections.defaultdict(list)
    for n,k in pp:
        t=int(P.get(n,{}).get('t','0') or 0)
        if t<1000: continue
        g=('pq' if n in pq else 'nopq')+'/pre'+P.get(n,{}).get('pre','?')
        groups[g].append(k)
    for g,ks in sorted(groups.items()):
        keys=[k for k in ks[0] if ks[0][k].isdigit()]
        print(' ',g,'n',len(ks),' '.join('%s=%.0f'%(k,st.mean(int(x.get(k,0)) for x in ks if x.get(k,'').isdigit())) for k in keys))
        c=collections.Counter((x.get('why'),x.get('reexec'),x.get('fresh')) for x in ks).most_common(4); print('    why/reexec/fresh',c)
    for g in groups:
        pass
    shown=0
    for n,k in pp[60:]:
        if shown>=4: break
        print('   PP',n,' '.join('%s=%s'%(a,b) for a,b in k.items())[:400]); 
        if n in pq: print('   PQ',n,' '.join('%s=%s'%(a,b) for a,b in pq[n].items())[:300])
        print('   P ',n,' '.join('%s=%s'%(a,b) for a,b in P.get(n,{}).items())[:300]); shown+=1
