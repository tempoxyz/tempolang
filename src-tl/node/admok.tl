// node/admok.tl: AdmOk, the token for an entry a recovery worker classified
// off the serial thread (node/propose.tl rcw_cls, since c8f337a7), and the
// one path that takes such an entry into the selection's pr_* arrays.
//
// The worker wrote its result into its job in the rcw ring, a MAP_SHARED
// mapping the workers keep writing while the thread reads it. So the TOCTOU
// rule (docs/ARCHITECTURE.md, "Units and sealed types"): ak_take copies the
// job's header out of the ring into the thread's own ak_rec first (one
// memmove), ak_ok checks that copy's stamp (the job of entry s, done, the
// tx hash mp_h[s], classified under fork hf, sender recovered), and the
// token names that checked copy of entry s. ak_fill, the take, reads only
// the copy: it fills the pr_* fields pr_classify would, with no decode,
// re-encode or re-hash of the transaction, and holds no @grant(decode), so
// vt_decode, enc_tx_2718, tx_sigenc or tx_sighash there is error 90.
// node/propose.tl's pr_classify calls ak_admit and links the entry after.
// Linked after node/propose.tl in every build that links it.
sealed AdmOk = ak_ok(s);

var ak_rec: [u8; 448];             // RCW_HDR bytes: the private copy of one job's header
var ak_s: u64;                     // the entry the copy is of (MP_N: none)
var ak_hf1: u64;                   // the fork + 1 it must have been classified under

// Word k of the copy (the job's bytes 8k..8k+8).
@total fn ak_w(k: u64) -> u64 {
    if k >= 56 {
        return 0;
    }
    return mem_ld64(bufaddr(ak_rec), 56, k);
}

// Copies entry s's job (rcw_res, which rcw_state just found done) out of
// the shared ring into ak_rec, for fork hf.
@ensures(result == 0 && ak_s <= MP_N)
@modifies(ak_s, ak_hf1, ak_rec)
@total fn ak_take(s: u64, hf: u64) -> u64 {
    ak_s = MP_N;
    if rcw_res == 0 || s >= MP_N {
        return 0;
    }
    mem_copy(bufaddr(ak_rec), rcw_res, RCW_HDR);
    ak_s = s;
    ak_hf1 = wadd(hf, 1);
    return 0;
}

// The predicate: ak_rec is entry s's own job, done, for its bytes (tx hash
// mp_h[s]), classified under fork ak_hf1 - 1 with its sender recovered.
// Reads only the copy and the thread's own memory.
@ensures(result <= 1)
@modifies(ak_rec)
@total fn ak_ok(s: u64) -> u64 {
    if s >= MP_N || s != ak_s || ak_hf1 == 0 {
        return 0;
    }
    let jp = rcw_jp[s];
    if jp == 0 || ak_w(0) != jp || ak_w(1) != jp {
        return 0;
    }
    if ak_w(3) != IF_OK || ak_w(RCW_C_HF / 8) != ak_hf1 {
        return 0;
    }
    let h = mp_hash_of(s);
    if ak_w(12) != mem_ld64(h, 4, 0) || ak_w(13) != mem_ld64(h, 4, 1) {
        return 0;
    }
    return ak_w(14) == mem_ld64(h, 4, 2) && ak_w(15) == mem_ld64(h, 4, 3);
}

// pr_classify's fields of entry a from its worker's classification (the
// copy's words at the job offsets rcw_cls wrote): entry a is MP_OK, 1.
@ensures(result <= 1)
@total fn ak_fill(a: AdmOk) -> u64 {
    if a >= MP_N {
        return 0;
    }
    let r = bufaddr(ak_rec);
    let o = a * 32;
    mem_copy(wadd(pr_from, o), wadd(r, 32), 20);
    sc_put(mp_hash_of(a), wadd(r, 32), 0, 0, wadd(r, 64));
    pr_g[a] = ak_w(17);
    pr_mf[a] = ak_w(18);
    pr_bfc[a] = 0;
    pr_pay[a] = ak_w(19);
    pr_hf[a] = ak_hf1;
    pr_hs[a] = 1;
    pr_nchk[a] = ak_w(21);
    pr_non[a] = ak_w(20);
    pr_kc[a] = PR_K_NONE;
    pr_va[a] = 0;
    pr_vb[a] = 0;
    pr_gapc[a] = 0;
    pr_feec[a] = 0;
    pr_timec[a] = 0;
    mem_copy(wadd(pr_payer, o), wadd(r, 32), 20);
    if ak_w(RCW_A_ON / 8) == 1 {
        pr_va[a] = ak_w(RCW_A_VA / 8);
        pr_vb[a] = ak_w(RCW_A_VB / 8);
        mem_copy(wadd(pr_payer, o), wadd(r, RCW_A_PAY), 20);
        // the replay hash or the nonce key: each read only under its check
        mem_copy(wadd(pr_xh, o), wadd(r, RCW_A_H), 32);
        mem_copy(wadd(pr_nkey, o), wadd(r, RCW_A_H), 32);
        // an expiring one's seen slot and hashed key (rcw_cls's hd_seen_pair),
        // kept with the replay hash and the mempool hash they are for (pr_seen
        // uses them only while both still match the entry's)
        if pr_nchk[a] == PR_N_EXP && pr_xs != 0 {
            let x = wadd(pr_xs, a * 128);
            mem_copy(x, wadd(r, RCW_A_XS), 64);
            mem_copy(wadd(x, 64), wadd(r, RCW_A_H), 32);
            mem_copy(wadd(x, 96), mp_hash_of(a), 32);
        }
        prl_take(a, r);              // its fee payer's balance slot: node/pr_lane.tl
    }
    pr_fk[a] = ak_w(22);
    mem_copy(wadd(pr_ftok, o), wadd(r, 184), 20);
    mem_copy(wadd(pr_maxw, o), wadd(r, 216), 32);
    rcw_jp[a] = 0;
    vt_n_rcw_hit = wadd(vt_n_rcw_hit, 1);
    vt_n_rcw_cls = wadd(vt_n_rcw_cls, 1);
    mp_st[a] = MP_OK;
    return 1;
}

// Entry s from its worker's job (rcw_state(s) 1, rcw_res the job) under
// fork hf: 1 taken (pr_classify then links it), 0 when the copy does not
// check (pr_classify classifies it itself).
@ensures(result <= 1)
@total fn ak_admit(s: u64, hf: u64) -> u64 {
    ak_take(s, hf);
    if ak_ok(s) == 0 {
        return 0;
    }
    return ak_fill(s);
}
