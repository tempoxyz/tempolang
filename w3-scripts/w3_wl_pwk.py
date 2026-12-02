
import sys,re
PWN=['posted','ref_busy','ref_other','taken','tfail','wfail','cut','skip','forks','post_us','queue_us','exec_us','base_us','dec_dump_us','handoff_us','take_us','w_minflt','v_minflt','txs','reads','store','cache','job_us','abandoned','base_ops','tk_load','tk_root','tk_seal','ch_taken','ch_takes','ch_void','ch_refused']
for f in sys.argv[1:]:
    best=None
    for line in open(f,errors='replace'):
        m=re.search(r'disk3 build worker ([0-9/]+)',line)
        if m:
            v=[int(x) for x in m.group(1).split('/') if x!='']
            if len(v)>=32 and (best is None or v[3]>=best[3]): best=v
    if not best: print(f,'none'); continue
    k=dict(zip(PWN,best)); tx=max(k['txs'],1); n=max(k['taken'],1)
    print('%s taken %d txs/job %d exec %.2f us/tx w_minflt/tx %.3f v_minflt/tx %.3f reads/tx %.2f store/tx %.3f cache/tx %.3f base %.2f ms dec+dump %.1f ms'%(f.split('/')[-1],k['taken'],tx//n,k['exec_us']/tx,k['w_minflt']/tx,k['v_minflt']/tx,k['reads']/tx,k['store']/tx,k['cache']/tx,k['base_us']/n/1000,k['dec_dump_us']/n/1000))

