import sys,re,glob,os
name,W=sys.argv[1],sys.argv[2]
PWN=['posted','ref_busy','ref_other','taken','tfail','wfail','cut','skip','forks','post_us','queue_us','exec_us','base_us','dec_dump_us','handoff_us','take_us','w_minflt','v_minflt','txs','reads','store','cache','job_us','abandoned','base_ops','tk_load','tk_root','tk_seal','ch_taken','ch_takes','ch_void','ch_refused']
SFN=['arms','fwds','records','bytes','adopted','resent','e_moved','e_close','e_void','e_take','e_bad','e_mism','e_lost','fwd_ns','arm_refused','x15']
best=None; sf=None; ch=None
for L in glob.glob(W+'/*'):
    if not os.path.isfile(L) or os.path.getsize(L)>2e8: continue
    for line in open(L,errors='replace'):
        m=re.search(r'disk3 build worker ([0-9/]+)',line)
        if m:
            v=[int(x) for x in m.group(1).split('/') if x!='']
            if len(v)>=32 and (best is None or v[3]>=best[3]):
                best=v
                m3=re.search(r' disk3 chunks w_ns/records ([0-9]+)/([0-9]+)',line)
                ch=(int(m3.group(1)),int(m3.group(2))) if m3 else None
                m2=re.search(r' disk3 feed ([0-9/]+)',line)
                sf=[int(x) for x in m2.group(1).split('/') if x!=''] if m2 else None
if not best: print('  %s: no worker line'%name); sys.exit()
k=dict(zip(PWN,best)); n=max(k['taken'],1); tx=max(k['txs'],1)
print('  %s: posted %d taken %d cut %d txs/blk %d | EXEC us/tx %.3f exec ms/blk %.1f dec+dump ms %.2f job ms %.1f take ms %.2f [load %.2f root %.2f seal %.2f] chunks %d/%d void %d ref %d'%(name,k['posted'],k['taken'],k['cut'],tx//n,k['exec_us']/tx,k['exec_us']/n/1000,k['dec_dump_us']/n/1000,k['job_us']/n/1000,k['take_us']/n/1000,k['tk_load']/n/1000,k['tk_root']/n/1000,k['tk_seal']/n/1000,k['ch_taken'],k['ch_takes'],k['ch_void'],k['ch_refused']))
if sf:
    s=dict(zip(SFN,sf))
    print('    feed: arms %d adopted %d fwds %d records %d (%.0f/job, %.2f/tx) bytes %d resent %d moved %d close %d void %d take %d bad %d mism %d lost %d'%(s['arms'],s['adopted'],s['fwds'],s['records'],s['records']/max(s['arms'],1),s['records']/tx,s['bytes'],s['resent'],s['e_moved'],s['e_close'],s['e_void'],s['e_take'],s['e_bad'],s['e_mism'],s['e_lost']))
if ch:
    print('    chunker: W in chunks %.3f us/tx (%.2f ms/blk), records published %d (%.2f/tx, %.0f/job)'%(ch[0]/1000/tx, ch[0]/1e6/n, ch[1], ch[1]/tx, ch[1]/n))
