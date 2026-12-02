
p='/home/hand/wt/pwe-fix/src-tl/node/state_disk3_fx.tl'
s=open(p).read()
old='''        // the deadline cut its last transactions: the posted block made
        // again (the same bytes when no pool entry changed since), then
        // the executed prefix, its transactions root here
        let l0 = pr_block(ts, d3b_v[9], bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
        if l0 > 0 && l0 <= PR_CAP && len0 <= PR_FX_RAW {
            if l0 == len0 {
                same = mem_eq(mem_sl(pr_bufm(), PR_CAP, 0, l0), mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), l0);
            }
        }
'''
new='''        // the deadline cut its last transactions: the posted block made
        // again, its body the bytes the worker executed (the same when no
        // pool entry changed since; its header is the take's, whose
        // consensus context a job posted before its call, TL_D3_PWE, did
        // not have, so the whole block never matched there), then the
        // executed prefix, its transactions root here
        let l0 = pr_block(ts, d3b_v[9], bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
        if l0 > 0 && l0 <= PR_CAP && len0 <= PR_FX_RAW {
            same = d3b_bsame(mem_sl(pr_bufm(), PR_CAP, 0, l0), l0, mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), len0);
        }
'''
assert old in s; s=s.replace(old,new,1)
open(p,'w').write(s)
