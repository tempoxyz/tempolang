import sys,re,statistics as S,collections
def kv(line):
    return {m.group(1):int(m.group(2)) for m in re.finditer(r'(\w+)=(\d+)',line)}
def p50(a): return S.median(a) if a else float('nan')
def mean(a): return sum(a)/len(a) if a else float('nan')
PWN=['posted','ref_busy','ref_other','taken','tfail','wfail','cut','skip','forks','post_us','queue_us','exec_us','base_us','dec_dump_us','handoff_us','take_us','w_minflt','v_minflt','txs','reads','store','cache','job_us','abandoned','base_ops','tk_load','tk_root','tk_seal','ch_taken','ch_takes','ch_void','ch_refused']
for W in sys.argv[1:]:
    name=W.rstrip('/').split('/')[-1]
    P=[];PP=[];PQ=[];PQX=[];PQW=[];wl=None
    for line in open(W+'/lone.out',errors='replace'):
        f=line.split()
        if not f: continue
        if f[0]=='P' and len(f)>3 and 't=' in line and 'w=' in line: P.append(kv(line))
        elif f[0]=='PP': PP.append(kv(line))
        elif f[0]=='PQ': PQ.append(kv(line))
        elif f[0]=='PQX': PQX.append(kv(line)|{'raw':line.strip()})
        elif f[0]=='PQW': PQW.append(kv(line))
    for line in open(W+'/lone.err',errors='replace'):
        m=re.search(r'disk3 build worker ([0-9/]+)',line)
        if m: wl=[int(x) for x in m.group(1).split('/') if x!='']
    big=[p for p in P if p.get('t',0)>=1000]
    iv=[]
    for a,b in zip(P,P[1:]):
        if b.get('t',0)>=1000 and a.get('t',0)>=1000: iv.append(b['w']-a['w'])
    txs=sum(p['t'] for p in big)
    span=(big[-1]['w']-big[0]['w']) if len(big)>1 else 0
    tps=(txs-big[0]['t'])/span*1000 if span else 0
    ppb=[p for p in PP if p.get('nt',0)>=1000 or p.get('why',0)!=0]
    why=collections.Counter(p.get('why',0) for p in PP)
    print('== %s: big blocks %d mean txs %.0f | tx/s %.0f | interval p50 %.0f mean %.0f ms | P wait p50 %.1f ms'%(name,len(big),mean([p['t'] for p in big]),tps,p50(iv),mean(iv),p50([p.get('wait_us',0) for p in big])/1000))
    print('   PP calls %d (nt>=1000 or failed: %d) call mean %.1f p50 %.1f ms, exe mean %.1f ms | why %s'%(len(PP),len(ppb),mean([p['call_us'] for p in ppb])/1000,p50([p['call_us'] for p in ppb])/1000,mean([p['exe_us'] for p in ppb])/1000,dict(why)))
    pqb=[q for q in PQ if q.get('n',0)>=1000]
    print('   PQ taken %d (n>=1000: %d, early %d) post %.1f ms wait mean %.1f p50 %.3f ms take %.1f ms job %.1f ms age %.1f ms'%(len(PQ),len(pqb),sum(q.get('early',0) for q in pqb),mean([q['post_us'] for q in pqb])/1000,mean([q['wait_us'] for q in pqb])/1000,p50([q['wait_us'] for q in pqb])/1000,mean([q['take_us'] for q in pqb])/1000,mean([q['job_us'] for q in pqb])/1000,mean([q.get('age_us',0) for q in pqb])/1000))
    if PQ: print('   PQ last: '+' '.join('%s=%d'%(k,PQ[-1][k]) for k in ['posted','taken','refused','resync','mismatch','ckbad','eposted','etaken'] if k in PQ[-1]))
    c=collections.Counter((x.get('st'),x.get('why'),x.get('tk'),x.get('cut',0)>0,x.get('early')) for x in PQX)
    print('   PQX %d: (st,why,tk,cut>0,early) %s'%(len(PQX),dict(c)))
    for x in PQX[:3]: print('     '+x['raw'])
    if PQW:
        n=sum(q['n'] for q in PQW)
        print('   PQW %d jobs: cls %.2f inst %.2f sel %.2f own %.2f us/tx; ncls/job %.0f'%(len(PQW),sum(q.get('cls_us',0) for q in PQW)/n,sum(q.get('inst_us',0) for q in PQW)/n,sum(q.get('sel_us',0) for q in PQW)/n,sum(q.get('own_us',0) for q in PQW)/n,mean([q.get('ncls',0) for q in PQW])))
    if wl and len(wl)>=32:
        k=dict(zip(PWN,wl)); tx=max(k['txs'],1); nt=max(k['taken'],1)
        print('   W: posted %d taken %d tfail %d wfail %d cut %d | exec %.2f us/tx, job %.1f ms, base %.1f ms, queue %.1f ms, dec+dump %.1f ms | reads/tx %.2f store/tx %.2f cache/tx %.2f'%(k['posted'],k['taken'],k['tfail'],k['wfail'],k['cut'],k['exec_us']/tx,k['job_us']/nt/1000,k['base_us']/nt/1000,k['queue_us']/nt/1000,k['dec_dump_us']/nt/1000,k['reads']/tx,k['store']/tx,k['cache']/tx))
    xs=[p['x']*1000/p['t'] for p in big if 'x' in p and p.get('pre',0)!=3]
    print('   L inline x us/tx (P lines, pre!=3): %.2f over %d'%(mean(xs),len(xs)))
