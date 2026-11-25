// pr_cls.tl: pr_classify's result shipped by the admission process to the
// builder (prefix pr_cx / pr_cls_; node/propose.tl pr_cls_ship and
// pr_classify call it). pr_classify's fields depend on a transaction's bytes
// and the fork only, so the split mempool process (TL_SPLITVAL,
// node/val_rpc.tl spv_sink) classifies each new transaction it hands the
// builder, with the same pr_classify over a slot of its own otherwise unused
// mempool, and sends the fields as a ready record (type 4) ahead of the
// transaction's. The builder keeps them in pr_cxa (one entry per hash's low
// bits, the full hash and the fork checked) and pr_classify takes them
// instead of decoding, re-encoding and hashing the transaction on the
// validator's thread: at ~9.5k tx/s on bloat10gf that was ~50 ms of each
// block's selection (its cls_us). An entry (PR_CB bytes): +0 the hash, +32
// the fork + 1, +40 PR_CU words (pr_g .. pr_timec), +184 PR_CW 32-byte words
// (pr_from .. pr_prw), +472 pr_klim's PR_KL * 64. TL_CLS_SHIP=0 in the
// mempool process's environment sends none. PR_CLS_CHK = 1 builds a check:
// the builder classifies every entry itself as well and exits 62 when its own
// fields differ from the shipped ones.

const PR_CU = 18;
const PR_CW = 9;
const PR_CB = 728;
const PR_CXN = 65536;
const PR_CXBYTES = 47710208;       // PR_CXN * PR_CB
const PR_CLS_CHK = 0;
var pr_cxa: [u8; 47710208];        // the builder's entries (untouched elsewhere)
var pr_cxt: [u8; 728];             // an entry packed here (pr_cls_chk)
var pr_cxp: u64;                   // PR_CLS_CHK: the shipped entry of the slot being classified + 1
var vt_n_cls_ship: u64;            // mempool process: entries sent
var vt_n_cls_put: u64;             // builder: entries kept
var vt_n_cls_take: u64;            // builder: classifications taken
var vt_n_cls_chk: u64;             // PR_CLS_CHK: entries compared

// The mempool process (node/propose.tl pr_cls_ship): p[0..n), hash h32,
// into a slot of its own mempool for pr_classify; MP_NONE when it is not
// new there.
@span(p, n, h32, 32) fn pr_cx_slot(p: u64, n: u64, h32: u64) -> u64 {
    mp_hh_pre = h32;
    let r = mp_add(p, n);
    mp_hh_pre = 0;
    if r != 1 {
        return MP_NONE;
    }
    let s = mp_find(h32);
    if s < MP_N {
        rcw_jp[s] = 0;
    }
    return s;
}

// The mempool process: slot s after pr_classify (ok: its result) packed
// into out under fork hf when usable, then dropped; PR_CB, or 0.
@span(h32, 32, out, PR_CB) fn pr_cx_out(s: u64, ok: u64, hf: u64, h32: u64, out: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    let len = 0;
    if ok == 1 && mp_st[s] == MP_OK {
        rlp_copy(out, h32, 32);
        store64(out + 32, wadd(hf, 1));
        pr_cx_pack(s, out);
        len = PR_CB;
        vt_n_cls_ship = wadd(vt_n_cls_ship, 1);
    }
    if mp_st[s] != MP_FREE {
        mp_drop(s);
    }
    return len;
}

// Slot s's classification into the PR_CB bytes at o (+40 on).
@span(o, PR_CB) fn pr_cx_pack(s: u64, o: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    store64(o + 40, pr_g[s]);
    store64(o + 48, pr_pay[s]);
    store64(o + 56, pr_hf[s]);
    store64(o + 64, pr_hs[s]);
    store64(o + 72, pr_nchk[s]);
    store64(o + 80, pr_non[s]);
    store64(o + 88, pr_va[s]);
    store64(o + 96, pr_vb[s]);
    store64(o + 104, pr_fk[s]);
    store64(o + 112, pr_kc[s]);
    store64(o + 120, pr_kty[s]);
    store64(o + 128, pr_kka[s]);
    store64(o + 136, pr_kl[s]);
    store64(o + 144, pr_gapc[s]);
    store64(o + 152, pr_feec[s]);
    store64(o + 160, pr_mf[s]);
    store64(o + 168, pr_bfc[s]);
    store64(o + 176, pr_timec[s]);
    mem_copy(o + 184, pr_from + 32 * s, 32);
    mem_copy(o + 216, pr_nkey + 32 * s, 32);
    mem_copy(o + 248, pr_xh + 32 * s, 32);
    mem_copy(o + 280, pr_ftok + 32 * s, 32);
    mem_copy(o + 312, pr_maxw + 32 * s, 32);
    mem_copy(o + 344, pr_payer + 32 * s, 32);
    mem_copy(o + 376, pr_kid + 32 * s, 32);
    mem_copy(o + 408, pr_mfw + 32 * s, 32);
    mem_copy(o + 440, pr_prw + 32 * s, 32);
    mem_copy(o + 472, pr_klim + s * PR_KL * 64, PR_KL * 64);
    return 0;
}

// Slot s's classification from the PR_CB bytes at o.
@span(o, PR_CB) fn pr_cx_unpack(s: u64, o: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    pr_g[s] = load64(o + 40);
    pr_pay[s] = load64(o + 48);
    pr_hf[s] = load64(o + 56);
    pr_hs[s] = load64(o + 64);
    pr_nchk[s] = load64(o + 72);
    pr_non[s] = load64(o + 80);
    pr_va[s] = load64(o + 88);
    pr_vb[s] = load64(o + 96);
    pr_fk[s] = load64(o + 104);
    pr_kc[s] = load64(o + 112);
    pr_kty[s] = load64(o + 120);
    pr_kka[s] = load64(o + 128);
    pr_kl[s] = load64(o + 136);
    pr_gapc[s] = load64(o + 144);
    pr_feec[s] = load64(o + 152);
    pr_mf[s] = load64(o + 160);
    pr_bfc[s] = load64(o + 168);
    pr_timec[s] = load64(o + 176);
    mem_copy(pr_from + 32 * s, o + 184, 32);
    mem_copy(pr_nkey + 32 * s, o + 216, 32);
    mem_copy(pr_xh + 32 * s, o + 248, 32);
    mem_copy(pr_ftok + 32 * s, o + 280, 32);
    mem_copy(pr_maxw + 32 * s, o + 312, 32);
    mem_copy(pr_payer + 32 * s, o + 344, 32);
    mem_copy(pr_kid + 32 * s, o + 376, 32);
    mem_copy(pr_mfw + 32 * s, o + 408, 32);
    mem_copy(pr_prw + 32 * s, o + 440, 32);
    mem_copy(pr_klim + s * PR_KL * 64, o + 472, PR_KL * 64);
    return 0;
}

// The cache entry for hash h32.
@span(h32, 32, return, PR_CB) fn pr_cx_ent(h32: u64) -> u64 {
    return mem_sl(bufaddr(pr_cxa), PR_CXBYTES, (load64(h32) & (PR_CXN - 1)) * PR_CB, PR_CB);
}

// The builder: a shipped entry (ready record type 4) kept; 1, or 0 when it
// has not an entry's length.
@span(o, n) fn pr_cls_put(o: u64, n: u64) -> u64 {
    if n != PR_CB {
        return 0;
    }
    let e = pr_cx_ent(o);
    rlp_copy(e, o, PR_CB);
    vt_n_cls_put = wadd(vt_n_cls_put, 1);
    return 1;
}

// pr_classify of slot s under fork hf from its shipped entry: 1 taken (the
// slot classified, MP_OK), 0 none (or PR_CLS_CHK: remembered for pr_cls_chk).
fn pr_cls_take(s: u64, hf: u64) -> u64 {
    pr_cxp = 0;
    if vt_n_cls_put == 0 || s >= MP_N {
        return 0;
    }
    let h = mp_hash_of(s);
    let e = pr_cx_ent(h);
    if load64(e + 32) != wadd(hf, 1) || mem_eq(e, h, 32) == 0 {
        return 0;
    }
    if PR_CLS_CHK == 1 {
        pr_cxp = wadd(e, 1);
        return 0;
    }
    pr_cx_unpack(s, e);
    store64(e + 32, 0);
    rcw_jp[s] = 0;
    mp_st[s] = MP_OK;
    vt_n_cls_take = wadd(vt_n_cls_take, 1);
    return 1;
}

// PR_CLS_CHK: slot s as pr_classify left it, against its shipped entry.
fn pr_cls_chk(s: u64) -> u64 {
    if pr_cxp == 0 {
        return 0;
    }
    let e = pr_cx_ent(mp_hash_of(s));
    pr_cxp = 0;
    pr_cx_pack(s, bufaddr(pr_cxt));
    if mem_eq(mem_sl(bufaddr(pr_cxt), PR_CB, 40, PR_CB - 40), mem_sl(e, PR_CB, 40, PR_CB - 40), PR_CB - 40) == 0 {
        exit(62);
    }
    vt_n_cls_chk = wadd(vt_n_cls_chk, 1);
    return 0;
}
