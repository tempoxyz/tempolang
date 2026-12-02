import glob,json,statistics as st,re,os,sys
# usage: pwe_an.py GROUP  (W3 pwe: TL_D3_PWE A/B on the pipelined disk3 bundle)
grp=sys.argv[1]; RD='/data/runs'
def kvs(f): return {a:b for a,b in (x.split('=',1) for x in f if '=' in x)}
def num(v):
    try: return int(v)
    except: return None
def mp(a):
    if not a: return '-'
    return '%.1f(%.1f)'%(st.mean(a),st.median(a))
rs=[json.loads(l) for l in open('/data/storage/results/%s.jsonl'%grp)]
runs=[];cur=None
for r in rs:
    if r.get('axis')=='load' and r.get('metric')=='ok':
        cur={'impl':r['impl']}; runs.append(cur)
    if cur is not None and 'axis' in r: cur[(r['axis'],r['metric'])]=r['value']
tags=[l.split() for l in open(RD+'/mhz.txt') if l.strip().startswith(grp+'-')]
print('RUNS',len(runs),'TAGS',len(tags))
out=[]
for i,(tag,mhz) in enumerate(tags):
    v=runs[i] if i<len(runs) else {}
    a=tag.rsplit('-',1)[1]
    if v and v.get('impl')!='tempolang@'+a: print('WARN order',tag,v.get('impl'))
    L=RD+'/'+tag+'.log'
    if not os.path.exists(L): print('== %s no log'%tag); continue
    P={}; F=[]; PP=[]; PQ=[]; PQW=[]; pqf=0; pwf=0; pw=None; pqs=None; pwfw={}
    for line in open(L,errors='replace'):
        f=line.split()
        if not f: continue
        h=f[0]
        if 'disk3 build worker' in line:
            m=re.search(r'disk3 build worker ([0-9/]+)',line)
            if m: pw=[int(x) for x in m.group(1).split('/') if x!='']
        if h=='P' and len(f)>3:
            k=kvs(f); n=num(f[1])
            if n is not None and num(k.get('t')) is not None: P[n]=k
        elif h=='F':
            k=kvs(f)
            if num(k.get('w')) is not None: F.append((num(k.get('n')),int(k['w'])))
        elif h=='PP': PP.append((num(f[1]),kvs(f)))
        elif h=='PQ': PQ.append(kvs(f))
        elif h=='PQW': PQW.append(kvs(f))
        elif h=='PQF': pqf+=1
        elif h=='PWF':
            pwf+=1; k=kvs(f); pwfw[k.get('w','?')+'/'+k.get('s','?')]=pwfw.get(k.get('w','?')+'/'+k.get('s','?'),0)+1
    ws=sorted(set(w for n,w in F)); iv=[b-a_ for a_,b in zip(ws,ws[1:])][20:]
    big={n:k for n,k in P.items() if int(k['t'])>=1000}
    pt=[int(k['t']) for k in big.values()]
    pwait=[int(k.get('wait_us',0))/1000 for k in big.values() if num(k.get('wait_us')) is not None]
    pb=[int(k['b']) for k in big.values() if num(k.get('b')) is not None]
    px=sum(int(k['x'])*1000 for k in big.values() if num(k.get('x')) is not None)/max(sum(pt),1)
    pre={}
    for k in big.values(): pre[k.get('pre','?')]=pre.get(k.get('pre','?'),0)+1
    ppc=[int(k['call_us'])/1000 for n,k in PP if n in big and num(k.get('call_us')) is not None]
    ppx=[int(k.get('exe_us',0))/1000 for n,k in PP if n in big]
    pps=[int(k.get('sel_us',0))/1000 for n,k in PP if n in big]
    q=[k for k in PQ if num(k.get('n')) and int(k['n'])>=1000]
    qpost=[int(k['post_us'])/1000 for k in q]; qwait=[int(k['wait_us'])/1000 for k in q]; qtake=[int(k['take_us'])/1000 for k in q]
    qjob=[int(k['job_us'])/1000 for k in q]; qage=[int(k.get('age_us',0))/1000 for k in q if 'age_us' in k]
    qe=sum(1 for k in q if k.get('early')=='1')
    wsel=sum(int(k.get('wsel_us',0)) for k in q)/max(sum(int(k['n']) for k in q),1)
    wq=[k for k in PQW if num(k.get('n')) and int(k['n'])>=1000]
    wn=max(sum(int(k['n']) for k in wq),1)
    wcls=sum(int(k.get('cls_us',0)) for k in wq)/wn; winst=sum(int(k.get('inst_us',0)) for k in wq)/wn; wselm=sum(int(k.get('sel_us',0)) for k in wq)/wn; wblk=sum(int(k.get('blk_us',0)) for k in wq)/wn
    last=PQ[-1] if PQ else {}
    wexec='-'
    if pw and len(pw)>=19 and pw[3]>0: wexec='%.2f'%(pw[11]/max(pw[18],1))
    print('== %s mhz %s cold %s warm %s ok %s | blocks>=1k %d txs/blk %d pre %s | interval %s ms | P wait %s ms | P b %s ms | x %.2f us/tx | PP call %s exe %s sel %s ms (n %d)'%(
        tag,mhz,v.get(('load_cold','tps')),v.get(('load_warm','tps')),v.get(('load','ok')),len(big),(sum(pt)//max(len(pt),1)),pre,
        ('%.1f'%st.mean(iv)) if iv else '-',mp(pwait),mp(pb),px,mp(ppc),mp(ppx),mp(pps),len(ppc)))
    if PQ:
        print('   PQ jobs>=1k %d early %d | post %s wait %s take %s job %s age %s ms | wsel %.2f us/tx | totals posted %s taken %s refused %s resync %s mismatch %s ckbad %s eposted %s etaken %s | PQF %d PWF %d %s'%(
            len(q),qe,mp(qpost),mp(qwait),mp(qtake),mp(qjob),mp(qage),wsel,last.get('posted'),last.get('taken'),last.get('refused'),last.get('resync'),last.get('mismatch'),last.get('ckbad'),last.get('eposted'),last.get('etaken'),pqf,pwf,dict(sorted(pwfw.items(),key=lambda x:-x[1])[:4])))
    if wq: print('   PQW jobs %d: cls %.2f inst %.2f sel(merge) %.2f blk %.2f us/tx | W exec %s us/tx (stats line)'%(len(wq),wcls,winst,wselm,wblk,wexec))
    elif pw: print('   W exec %s us/tx (stats line) taken %d'%(wexec,pw[3]))
    out.append(dict(tag=tag,arm=a,mhz=mhz,cold=v.get(('load_cold','tps')),warm=v.get(('load_warm','tps')),iv=st.mean(iv) if iv else None,
        pwait=st.mean(pwait) if pwait else None,pwait50=st.median(pwait) if pwait else None,ppc=st.mean(ppc) if ppc else None,ppc50=st.median(ppc) if ppc else None,
        qn=len(q),qe=qe,qpost=st.mean(qpost) if q else None,qwait=st.mean(qwait) if q else None,qwait50=st.median(qwait) if q else None,qtake=st.mean(qtake) if q else None,
        wsel=wsel if q else None,wexec=wexec,txb=sum(pt)//max(len(pt),1),x=px,pqf=pqf,pwf=pwf,mism=last.get('mismatch')))
json.dump(out,open(RD+'/%s-summary.json'%grp,'w'))
print('ARM SUMMARY')
for a in ['d3','pipe','pwe','pwsele']:
    rr=[o for o in out if o['arm']==a]
    if not rr: continue
    c=[o['cold'] for o in rr if o['cold']]; w=[o['warm'] for o in rr if o['warm']]
    def m(k): x=[o[k] for o in rr if o[k] is not None]; return ('%.1f'%st.mean(x)) if x else '-'
    print(a,'N',len(rr),'cold',[round(x) for x in c],'mean %.0f'%st.mean(c) if c else '-','warm',[round(x) for x in w],'mean %.0f'%st.mean(w) if w else '-',
      'iv',m('iv'),'Pwait',m('pwait'),'PPcall',m('ppc'),'PQwait',m('qwait'),'PQtake',m('qtake'),'post',m('qpost'),'wsel',m('wsel'),'wexec',[o['wexec'] for o in rr],'early/jobs',[(o['qe'],o['qn']) for o in rr],'txb',m('txb'))
