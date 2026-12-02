
p='/home/hand/wt/pwe-fix/src-tl/node/state_disk3_fx.tl'
s=open(p).read()
# drop the TEMP knob, keep d3b_bsame
a=s.index('// TEMP A/B: TL_D3_PWHX=1')
b=s.index('// The finished job\'s block on parent (ovl_kid_take, L)')
s=s[:a]+s[b:]
old='''            if d3b_hx_on() == 1 {
                if l0 == len0 {
                    same = mem_eq(mem_sl(pr_bufm(), PR_CAP, 0, l0), mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), l0);
                }
            } else {
                same = d3b_bsame(mem_sl(pr_bufm(), PR_CAP, 0, l0), l0, mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), len0);
            }
'''
new='''            if l0 == len0 {
                same = mem_eq(mem_sl(pr_bufm(), PR_CAP, 0, l0), mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), l0);
            }
'''
assert old in s; s=s.replace(old,new,1)
old2='''        // the deadline cut its last transactions: the posted block made
        // again, its body the bytes the worker executed (the same when no
        // pool entry changed since; the header's consensus context is the
        // take's, which a job posted before its call (TL_D3_PWE) was not),
        // then the executed prefix, its transactions root here
'''
new2='''        // the deadline cut its last transactions: the posted block made
        // again (the same bytes when no pool entry changed since), then
        // the executed prefix, its transactions root here
'''
assert old2 in s; s=s.replace(old2,new2,1)
open(p,'w').write(s)
p='/home/hand/wt/pwe-fix/src-tl/node/state_disk3_pws.tl'
s=open(p).read()
a=s.index('// TEMP A/B: TL_D3_PWFR=1')
b=s.index('// L, d3b_post\'s place with TL_D3_PWSEL')
s=s[:a]+s[b:]
s=s.replace(" && (d3q_job != D3qJob.Pipe || d3q_fr_on() == 1) fuel MP_N"," fuel MP_N",1)
open(p,'w').write(s)
