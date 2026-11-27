// node pre_take.tl: the builder's half of node/pre_cls.tl (linked after
// node/propose.tl): each mempool slot's pre-classified block (pc_put, from
// the ready record: node/spv.tl spv_take; unsplit, node/val_rpc.tl
// pl_sink_add) and pr_classify's use of it (pc_take). Names pc_.

const PC_TAB = 29360128;         // MP_N * PC_SZ
var pc_tab: [u8; PC_TAB];        // per mempool slot: its block (pc_put)
var pc_on: u64;                  // TL_PRECLS (node/pre_cls.tl)
var pc_n_take: u64;              // entries pc_take classified
var pc_n_fork: u64;              // with a block of another fork (classified as before)
var pc_n_put: u64;               // blocks pc_put stored

// Mempool slot s's block := the one at src when it is one for the entry
// hash h32, else none.
@span(src, PC_SZ, h32, 32) fn pc_put(s: u64, src: u64, h32: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    let d = mem_sl(bufaddr(pc_tab), PC_TAB, s * PC_SZ, PC_SZ);
    if load64(src) == 0 || hd_eqs(src + 192, h32, 32) == 0 {
        store64(d, 0);
        return 0;
    }
    hd_copy(d, src, PC_SZ);
    pc_n_put = wadd(pc_n_put, 1);
    return 1;
}

// pr_classify of entry s (hash h32) under fork hf from its block: 1 with
// every field pr_classify sets for it (its sender at from20, the fee payer
// at pay20, the replay hash at xh32, the token at tok32, the max fee at
// mw32), the entry MP_OK (its caller links it); 0 when it has none for
// this fork (or pc_on is 0).
@span(h32, 32, from20, 20, pay20, 20, xh32, 32, tok32, 20, mw32, 32) fn pc_take(s: u64, hf: u64, h32: u64, from20: u64, pay20: u64, xh32: u64, tok32: u64, mw32: u64) -> u64 {
    if pc_on == 0 || s >= MP_N {
        return 0;
    }
    let b = mem_sl(bufaddr(pc_tab), PC_TAB, s * PC_SZ, PC_SZ);
    let f = load64(b);
    if f == 0 || hd_eqs(b + 192, h32, 32) == 0 {
        return 0;
    }
    if f != wadd(hf, 1) {
        pc_n_fork = wadd(pc_n_fork, 1);
        return 0;
    }
    pr_g[s] = load64(b + 8);
    if pc_on == 2 {
        pr_g[s] = wadd(pr_g[s], 1);        // the canary
    }
    pr_mf[s] = load64(b + 16);
    pr_bfc[s] = 0;
    pr_pay[s] = load64(b + 24);
    pr_hf[s] = f;
    pr_hs[s] = 1;
    pr_nchk[s] = PR_N_EXP;
    pr_non[s] = load64(b + 48);
    pr_fk[s] = PR_F_FIXED;
    pr_kc[s] = PR_K_NONE;
    pr_vb[s] = load64(b + 32);
    pr_va[s] = load64(b + 40);
    pr_gapc[s] = 0;
    pr_feec[s] = 0;
    pr_timec[s] = 0;
    hd_copy(from20, b + 160, 20);
    hd_copy(pay20, b + 160, 20);
    hd_copy(xh32, b + 64, 32);
    hd_copy(tok32, b + 128, 20);
    hd_copy(mw32, b + 96, 32);
    rcw_jp[s] = 0;
    // the sender cache as pr_classify leaves it (a sender it recovered goes in)
    if sc_get(h32) == 0 {
        sc_put(h32, from20, 0, 0, b + 160);
    }
    mp_st[s] = MP_OK;
    pc_n_take = wadd(pc_n_take, 1);
    return 1;
}
