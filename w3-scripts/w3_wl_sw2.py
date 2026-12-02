
import sys, subprocess, bisect, collections, re
syms, data = sys.argv[1], sys.argv[2]
S=[]
for l in open(syms):
    f=l.split()
    if len(f)>=2:
        try: S.append((int(f[0],16),f[1]))
        except: pass
S.sort(); SA=[a for a,_ in S]
def fn(ip):
    if ip>=0xffff800000000000: return None
    if SA[0]<=ip<SA[-1]+0x100000:
        i=bisect.bisect_right(SA,ip)-1; return S[i][1]
    return '[jit]'
P='/usr/lib/linux-tools-6.8.0-151/perf'
out=subprocess.run([P,'script','-i',data,'--show-switch-events','-F','pid,time,event,ip,sym'],capture_output=True,text=True).stdout
recs=[]  # (pid,t,kind,payload)
cur=None
for l in out.splitlines():
    if not l.strip():
        if cur: recs.append(cur); cur=None
        continue
    if l[0] not in ' \t':
        if cur: recs.append(cur); cur=None
        m=re.match(r'\s*(\d+)\s+([0-9.]+):\s+(.*)',l)
        if not m: continue
        pid,t,rest=m.group(1),float(m.group(2)),m.group(3)
        if 'PERF_RECORD_SWITCH' in rest:
            recs.append((pid,t,'OUT' if 'OUT' in rest else 'IN', 'preempt' in rest)); 
        else:
            cur=[pid,t,'CS',[]]
    else:
        if cur:
            x=l.split(None,1)
            try: ip=int(x[0],16)
            except: continue
            ks=x[1].strip() if len(x)>1 else ''
            cur[3].append((ip,ks))
if cur: recs.append(cur)
# W pid: stacks containing d3b_build
cnt=collections.Counter()
for r in recs:
    if r[2]=='CS':
        for ip,ks in r[3]:
            if ip<0xffff800000000000 and fn(ip) in ('d3b_build','d3b_loop'): cnt[r[0]]+=1; break
W=cnt.most_common(1)[0][0] if cnt else None
import os
if os.environ.get('WHO')=='L': W=collections.Counter(r[0] for r in recs if r[2]=='CS' and any(ip<0xffff800000000000 and fn(ip) in ('node_propose','pp_exec') for ip,ks in r[3])).most_common(1)[0][0]
L=None
print('W pid',W,'switch samples with d3b frames',cnt.most_common(3))
lastcs=None; outt=None; outinfo=None
agg=collections.defaultdict(lambda:[0,0.0]); tot=collections.defaultdict(lambda:[0,0.0])
KSKIP=('schedule','__schedule','schedule_hrtimeout','preempt_schedule','io_schedule','schedule_timeout','__cond_resched','preempt_schedule_irq','irqentry_exit','asm_sysvec_apic_timer_interrupt','sysvec_apic_timer_interrupt','asm_sysvec_reschedule_ipi','sysvec_reschedule_ipi','irqentry_exit_to_user_mode','exit_to_user_mode_loop','syscall_exit_to_user_mode','do_syscall_64','entry_SYSCALL_64_after_hwframe','asm_exc_page_fault','exc_page_fault','raw_irqentry_exit_cond_resched','preempt_schedule_common','__x64_sys_futex','do_futex','x64_sys_call','schedule_preempt_disabled')
for r in recs:
    if r[0]!=W: continue
    if r[2]=='CS': lastcs=r; continue
    if r[2]=='OUT':
        outt=r[1]
        k=[ks for ip,ks in (lastcs[3] if lastcs else []) if ip>=0xffff800000000000]
        u=[fn(ip) for ip,ks in (lastcs[3] if lastcs else []) if ip<0xffff800000000000]
        kr=next((x for x in k if x and x not in KSKIP), k[0] if k else '?')
        inx='exec' if 'imp_execute' in u or 'imp_execute1' in u else ('job' if 'd3b_build' in u or 'd3q_wbuild' in u else 'idle/other')
        ul=next((x for x in u if x and x not in ('[jit]',)), '?')
        outinfo=(inx, 'preempted' if r[3] else 'sleep:'+kr, ul)
    elif r[2]=='IN' and outt is not None:
        d=r[1]-outt; outt=None
        agg[outinfo][0]+=1; agg[outinfo][1]+=d
        tot[outinfo[:2]][0]+=1; tot[outinfo[:2]][1]+=d
print('by (where, why): count, off-CPU s')
for k,v in sorted(tot.items(), key=lambda kv:-kv[1][1])[:15]: print('  %-60s %6d %8.3f'%(k,v[0],v[1]))
print('top (where, why, user leaf):')
for k,v in sorted(agg.items(), key=lambda kv:-kv[1][1])[:20]: print('  %-90s %6d %8.3f'%(k,v[0],v[1]))

