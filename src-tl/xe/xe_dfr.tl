// xe_dfr.tl: the deferred root in xe's pipeline (TL_XE_DEFER=1, default
// off; docs/engine/xe_x3.md "The state root off the leader"): a block's
// state root is computed by the store (r3's workers: node/pipe_st_r3.tl
// over store/state_r3.tl's sr3_post / sr3_take; over disk3 it stays off,
// xe_nst_d3.tl xn_dfr_ok) while the leader executes
// the next block on its provisional post-state, as node/pipe.tl does for
// the full node. A proposal call (xg_propose) with block N pending (executed
// in the call before on its parent, its root posted, provisionally sealed:
// zero state root, its own digest d'_N, kept as a verified candidate and as
// overlay d'_N):
//   1. N + 1 selected and executed on d'_N (xpp_head with node/import.tl's
//      imp_b_xdr 3: no state root, and a read of N's hash, BLOCKHASH or the
//      EIP-2935 history contract, fails the build, and it executes again
//      on d_N after step 2: xdf_again), with timestamp xdf_next_ts(N's);
//   2. N's root taken from the store (pp_st_attach: the wait left), N's
//      header written with it and this call's consensus context and extra
//      data, its digest d_N; the candidate slot (its bytes the real
//      block's), the overlay (pp_st_rename), the kept receipts, the
//      finalization's refs, its parent record and its hashes for the
//      finalization renamed or kept under d_N, d_N in the BLOCKHASH ring;
//   3. N + 1's EIP-2935 slot of its parent rewritten from d'_N to d_N, its
//      root posted (pp_st_defer; refused: rooted at once), and it sealed
//      provisionally on d_N: the pending block, for the next call;
//   4. d_N returned (its bytes in xpp_buf), the state back at the tip.
// With no block pending, or one on another parent (dropped first: its root
// read and discarded, its overlay, candidate and refs back to the queue),
// the call builds N on parent at once (imp_b_xdr 1: no state root), posts
// its root, seals it provisionally, then runs 1-4. Every block is the one
// the sequential pipeline makes from the same transactions in the same
// order with the same timestamps: only where its state root is computed
// moves (TL_XE_DEFER_TS=<ms> gives the block executed ahead the timestamp
// the next call passes, as node/pipe.tl's TL_PIPE_TS, for the builder's
// chain comparisons). What it does not pipeline goes the sequential way
// (xe_pipe.tl xpp_seq): extra data the caller does not vouch for
// (xdf_xok), vt_self_check, a block executed with a failure left in it; a
// next block that selected nothing is not executed ahead, and one whose
// build failed (a parent hash read, any other code) or whose provisional
// seal failed is not kept: the next call builds at once. The glue (xe_glue.tl) follows node/pipe_glue.tl's cadence
// (xdf_cadence) and prints the XP line's dfr fields.

@deterministic;

var xdf_ready: u64;
var xdf_on: u64;                     // TL_XE_DEFER=1
var xdf_tsstep: u64;                 // TL_XE_DEFER_TS=<ms> (tests); 0: max(now, last + 1)
var xdf_k_on: [u8; 16] = "TL_XE_DEFER=";
var xdf_k_ts: [u8; 16] = "TL_XE_DEFER_TS=";
// The canary (xdf_canary: 0 in the node, xe_dfr_canary_none.tl; the test
// seam src-tl/tests/xe_dfr_canary.tl reads TL_XE_DEFER_CANARY), each must
// change the chain: 2, the next block's EIP-2935 slot rewritten after its root was
// posted (a write of block N + 1 that reaches the store after its close);
// 1 is node/pipe_st_r3.tl's (a take that returns the root before).
var xdf_can: u64;
var xdf_n_hist: u64;                 // EIP-2935 slots rewritten (xdf_hist)
var xdf_xok: u64;                    // the caller vouches for its extra data (not a DKG outcome): carried
var xdf_pend: u64;                   // the pending block's slot + 1, 0 none
var xdf_cts: Millis;                 // this call's ts_ms (xdf_next_ts)

// Each block's record, slot q (0 or 1: the pending block and the next).
var xdf_dg: [u8; 64];                // provisional digest d'
var xdf_pd: [u8; 64];                // parent digest (real)
var xdf_nm: [u64; 2];                // number
var xdf_tm: [u64; 2];                // header timestamp (ms)
var xdf_txr: [u8; 64];               // transactions root
var xdf_rr: [u8; 64];                // receipts root
var xdf_bl: [u8; 512];               // logs bloom
var xdf_gs: [u64; 2];                // gas used
var xdf_rt: [u8; 64];                // state root (taken, or rooted at once)
var xdf_lc: [u64; 2];                // 1: rooted at once (the store refused the post)
var xdf_xn: [u64; 2];                // vt_extra_n when it was selected
var xdf_fl: [u64; 2];                // 1: its selection stopped at a cap (xpp_l_full, or a cut)
var xdf_rn: [u64; 2];                // its refs (xpp_refs, xpp_n)
var xdf_rf: [u8; 262144];            // 2 * XPP_REFB
// its parent record (node/import.tl imp_p_*) and beneficiary
var xdf_ph: [u8; 64];
var xdf_ps: [u8; 64];
var xdf_fr: [u8; 64];
var xdf_pr: [u64; 14];               // number, ms, gas limit, gas used, base fee, excess, blob used (7 a slot)
var xdf_hb: [u8; 96];                // xdf_hist: address, slot, value

// Counters (the glue's XP line, the builder's RESULT line).
var xdf_n_piped: u64;                // blocks returned that executed in an earlier call
var xdf_n_fresh: u64;                // blocks built, posted and sealed provisionally in one call
var xdf_n_pre: u64;                  // next blocks executed ahead and kept
var xdf_n_drop: u64;                 // pending blocks dropped (another parent, or no longer kept)
var xdf_n_seq: u64;                  // calls or blocks the sequential way
var xdf_n_local: u64;                // blocks rooted at once (the store refused the post)
var xdf_n_lost: u64;                 // next blocks executed ahead and not kept (their build or provisional seal failed)
var xdf_n_empty: u64;                // next blocks not executed ahead: nothing to select
var xdf_n_reexec: u64;               // next blocks executed again on the real hash (they read the pending one's)
var xdf_l_piped: u64;                // the last block returned executed in an earlier call
var xdf_l_wait: u64;                 // its root's wait (us)
var xdf_l_rseal: u64;                // its real seal (us)
var xdf_l_n: u64;                    // its transactions
var xdf_l_nt: u64;                   // the next block's (0: none pending)

fn xdf_init() -> u64 {
    if xdf_ready == 1 {
        return 0;
    }
    xdf_ready = 1;
    xdf_on = imp_env(bufaddr(xdf_k_on), 12, 0);
    xdf_tsstep = imp_env(bufaddr(xdf_k_ts), 15, 0);
    xdf_can = xdf_canary();
    return 0;
}

// 1 when xg_propose goes through the deferred root (TL_XE_DEFER=1, over
// the in-memory state: over disk3 xe's pipeline stays sequential).
fn xdf_want() -> u64 {
    xdf_init();
    if xdf_on == 1 && xn_dfr_ok() == 1 {
        return 1;
    }
    return 0;
}

// Slot r as 0 or 1 (any r but 0 is slot 1).
@total fn xdf_r(r: u64) -> u64 {
    if r == 0 {
        return 0;
    }
    return 1;
}

@span(return, 32) fn xdf_dgp(r: u64) -> u64 {
    return mem_sl(bufaddr(xdf_dg), 64, 32 * xdf_r(r), 32);
}

@span(return, 32) fn xdf_rtp(r: u64) -> u64 {
    return mem_sl(bufaddr(xdf_rt), 64, 32 * xdf_r(r), 32);
}

// The block xpp_head just executed (its refs, receipts root, bloom, gas,
// parent record) into slot r, on parent.
@span(parent, 32) fn xdf_keep(r: u64, parent: u64) -> u64 {
    let q = xdf_r(r);
    let n = xpp_n;
    // (n <= PR_MAXTX: the slices' checks halt otherwise)
    let nb = wmul(n, 4);
    mem_copy(mem_sl(bufaddr(xdf_rf), 2 * XPP_REFB, q * XPP_REFB, nb), mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), nb);
    xdf_rn[q] = n;
    mem_copy(bufaddr(xdf_pd) + 32 * q, parent, 32);
    xdf_nm[q] = xpp_num;
    xdf_tm[q] = xpp_ts;
    mem_copy(bufaddr(xdf_rr) + 32 * q, imp_b_rroot_m(), 32);
    mem_copy(bufaddr(xdf_bl) + 256 * q, imp_bloom_m(), 256);
    xdf_gs[q] = imp_b_gas;
    xdf_lc[q] = 0;
    xdf_xn[q] = vt_extra_n;
    xdf_fl[q] = 0;
    if xpp_l_full == 1 || xpp_l_cut > 0 {
        xdf_fl[q] = 1;
    }
    mem_copy(bufaddr(xdf_ph) + 32 * q, imp_p_hash_m(), 32);
    mem_copy(bufaddr(xdf_ps) + 32 * q, imp_p_sroot_m(), 32);
    let b = 7 * q;
    xdf_pr[b] = imp_p_number;
    xdf_pr[b + 1] = imp_p_ms;
    xdf_pr[b + 2] = imp_p_gas_limit;
    xdf_pr[b + 3] = imp_p_gas_used;
    xdf_pr[b + 4] = imp_p_base_fee;
    xdf_pr[b + 5] = imp_p_excess;
    xdf_pr[b + 6] = imp_p_blob_used;
    if vt_fee_recipient != 0 {
        mem_copy(bufaddr(xdf_fr) + 32 * q, vt_fee_recipient, 20);
    }
    return 0;
}

// Slot r's refs back in xpp_refs (xpp_n) and its parent record and
// beneficiary back in imp_p_* and vt_fee_recipient (the next block's
// selection may have resolved another since).
fn xdf_load(r: u64) -> u64 {
    let q = xdf_r(r);
    let n = xdf_rn[q];
    let nb = wmul(n, 4);
    mem_copy(mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), mem_sl(bufaddr(xdf_rf), 2 * XPP_REFB, q * XPP_REFB, nb), nb);
    xpp_n = n;
    imp_have_parent = 1;
    mem_copy(imp_p_hash_m(), bufaddr(xdf_ph) + 32 * q, 32);
    mem_copy(imp_p_sroot_m(), bufaddr(xdf_ps) + 32 * q, 32);
    let b = 7 * q;
    imp_p_number = xdf_pr[b];
    imp_p_ms = xdf_pr[b + 1];
    imp_p_gas_limit = xdf_pr[b + 2];
    imp_p_gas_used = xdf_pr[b + 3];
    imp_p_base_fee = xdf_pr[b + 4];
    imp_p_excess = xdf_pr[b + 5];
    imp_p_blob_used = xdf_pr[b + 6];
    if vt_fee_recipient != 0 {
        mem_copy(vt_fee_recipient, bufaddr(xdf_fr) + 32 * q, 20);
    }
    return 0;
}

// The open block's root posted (slot r; one the store refuses rooted here
// at once): 1, else 0 with the state rewound.
fn xdf_post(r: u64) -> u64 {
    let q = xdf_r(r);
    if pp_st_defer(xdf_nm[q]) == 0 {
        return 1;
    }
    if imp_st_root(xdf_rtp(q)) != IfRes.Ok {
        vt_rewind();
        return 0;
    }
    xdf_lc[q] = 1;
    xdf_n_local = wadd(xdf_n_local, 1);
    return 1;
}

// After xpp_tail sealed the open block provisionally as slot r's digest:
// its transactions root (xe_seal_block's) kept; it is the pending block.
fn xdf_sealed(r: u64) -> u64 {
    let q = xdf_r(r);
    mem_copy(bufaddr(xdf_txr) + 32 * q, bufaddr(xpp_txr), 32);
    xdf_pend = wadd(q, 1);
    return 0;
}

// Slot r (sealed provisionally) forgotten: its root read and discarded
// (pp_st_drop: nothing when none is posted), its overlay and candidate
// slot dropped, its refs back to the queue's head.
fn xdf_forget(r: u64) -> u64 {
    let q = xdf_r(r);
    let d = xdf_dgp(q);
    if xdf_lc[q] == 0 {
        pp_st_drop(xdf_nm[q]);
    }
    state_abort();
    vtx_ovl_drop(d);
    let s = vt_find(d);
    if s < VT_N {
        let o = vt_occ_of(s);
        if o != 0 {
            vt_drop(o);
        }
        if vt_used > 0 {
            vt_used = vt_used - 1;
        }
    }
    let i = xfn_find(d);
    if i < XFN_N {
        xfn_back(i);
    }
    return 0;
}

// The pending block dropped, if any (the pipeline idles).
fn xdf_flush() -> u64 {
    let p = xdf_pend;
    xdf_pend = 0;
    if p != 0 {
        xdf_forget(wsub(p, 1));
        xdf_n_drop = wadd(xdf_n_drop, 1);
        vt_rewind();
    }
    return 0;
}

// 1 when the pending block (slot r) is on parent and still kept, and this
// call's extra data fits the budget it was selected under.
@span(parent, 32) fn xdf_fits(r: u64, parent: u64) -> u64 {
    let q = xdf_r(r);
    let d = xdf_dgp(q);
    if mem_eq(bufaddr(xdf_pd) + 32 * q, parent, 32) == 0 {
        return 0;
    }
    if vt_extra_n > MAX_EXTRA && vt_extra_n > xdf_xn[q] {
        return 0;
    }
    let s = vt_find(d);
    if s >= VT_N || vt_st[s] != VtSt.Valid || vtx_ovl_has(d) != 1 || xfn_find(d) >= XFN_N {
        return 0;
    }
    return 1;
}

// The next block's header timestamp after one at ts (ms): this call's
// (the ts_ms the caller passed, as the sequential pipeline stamps the block
// it executes in the call), or ts + 1.
fn xdf_next_ts(ts: Millis) -> Millis {
    if xdf_tsstep > 0 {
        return wadd(ts, xdf_tsstep);
    }
    let now = xdf_cts;
    if now > ts {
        return now;
    }
    return wadd(ts, 1);
}

// The open block's EIP-2935 slot of its parent (block num - 1), written
// with the provisional digest at prov, rewritten with the real one at d32
// (xe_nst.tl's slot read and write). 1 when rewritten.
@span(prov, 32, d32, 32) fn xdf_hist(num: u64, prov: u64, d32: u64) -> u64 {
    let a = bufaddr(xdf_hb);
    hd_zero(a, 96);
    // 0x0000F90827F1C53a10cb7A02335B175320002935
    store64(a, 0x3ac5f12708f90000);
    store64(a + 8, 0x53175b33027acb10);
    store64(a + 12, 0x3529002053175b33);
    let x = wsub(num, 1) % 8191;
    store8(a + 62, x >> 8);
    store8(a + 63, x & 255);
    if xn_rd(a, a + 32, 0, a + 64) == 1 && mem_eq(a + 64, prov, 32) == 1 {
        xn_wr(a, a + 32, 0, d32);
        return 1;
    }
    return 0;
}

// The pending block (slot r) sealed for real with this call's view: its
// root taken, its header written with it, digest d at out, and what is
// keyed by its provisional digest renamed or kept under d (see the top).
// 1, else 0 (the caller forgets it).
@after(pr_fee_own) @grant(decode) @span(out, 32) fn xdf_real(r: u64, view: View, out: u64) -> u64 {
    let q = xdf_r(r);
    let dq = xdf_dgp(q);
    let t0 = imp_now_us();
    let e = 0;
    if xdf_lc[q] == 0 {
        e = pp_st_attach(xdf_nm[q], xdf_rtp(q));
    }
    let t1 = imp_now_us();
    xdf_l_wait = wsub(t1, t0);
    let s = vt_find(dq);
    if e != 0 || s >= VT_N || vt_st[s] != VtSt.Valid {
        return 0;
    }
    xdf_load(q);
    let len = xpp_block(xdf_tm[q], view, xdf_rtp(q), bufaddr(xdf_txr) + 32 * q, bufaddr(xdf_rr) + 32 * q, bufaddr(xdf_bl) + 256 * q, xdf_gs[q]);
    if xpp_buf == 0 || xpp_hoff > XPP_CAP || xpp_hlen > XPP_CAP - xpp_hoff || len > XPP_CAP {
        return 0;                    // (no header to hash: the caller forgets the block)
    }
    keccak256(xpp_buf + xpp_hoff, xpp_hlen, out);
    if vt_find(out) < VT_N || pp_st_rename(dq, out) != 1 {
        return 0;
    }
    vt_keep_slot(s, xpp_buf, len);
    vt_len[s] = len;
    mem_copy(bufaddr(vt_dig) + s * 32, out, 32);
    if_bh_put(xdf_nm[q], out);
    // its receipts (kept at the provisional seal, for the RPC and its
    // finalization) and its refs for the finalization poll, under d
    let k = 0;
    while k < VT_RXN fuel VT_RXN {
        if vt_rx_ok[k] == 1 && mem_eq(bufaddr(vt_rx_dig) + 32 * k, dq, 32) == 1 {
            mem_copy(bufaddr(vt_rx_dig) + 32 * k, out, 32);
        }
        k = k + 1;
    }
    let i = xfn_find(dq);
    if i < XFN_N {
        mem_copy(bufaddr(xfn_dig) + 32 * i, out, 32);
    }
    // its parent record from the header written here, and its hashes for
    // its finalization (xpp_refs hold its refs again)
    vt_ad_built(out, xdf_rtp(q), xdf_nm[q], xdf_tm[q], xpp_hgl, xdf_gs[q], xpp_hbf);
    xe_seal_keep(out);
    mem_copy(bufaddr(imp_hash), out, 32);
    xdf_l_rseal = wsub(imp_now_us(), t1);
    xdf_l_n = xdf_rn[q];
    return 1;
}

// The deferred-root xg_propose: 1 with the digest of a block on parent at
// out (sealed with view's consensus context), else 0 (vt_propose_code).
@after(pr_fee_own) @grant(decode) @span(parent, 32, out, 32) fn xdf_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    xdf_cts = ts_ms;
    xdf_l_piped = 0;
    xdf_l_wait = 0;
    xdf_l_rseal = 0;
    xdf_l_nt = 0;
    xdf_l_n = 0;
    if (vt_extra_n != 0 && xdf_xok == 0) || vt_self_check != 0 {
        xdf_flush();
        xdf_n_seq = wadd(xdf_n_seq, 1);
        return xpp_seq(parent, view, ts_ms, out);
    }
    // a pending block on another parent is dropped before the
    // finalization poll requeues any dead block's refs, so the refs land
    // in their order (the dead block's first)
    let p = xdf_pend;
    if p != 0 && xdf_fits(wsub(p, 1), parent) == 0 {
        xdf_flush();
        p = 0;
    }
    xpp_start();
    if p != 0 {
        xdf_pend = 0;
        xdf_l_piped = 1;
        xdf_n_piped = wadd(xdf_n_piped, 1);
        return xdf_step(wsub(p, 1), view, out);
    }
    // the block on parent built now, its root posted, sealed provisionally
    let exe = xpp_head(parent, view, ts_ms, 1);
    if exe == 0 {
        return xpp_fail(xpp_hcode);
    }
    if xpp_dirty == 1 {
        // a failure left in it: rooted now and verified as a peer's
        // (xe_seal_block's slow path)
        xdf_n_seq = wadd(xdf_n_seq, 1);
        if imp_st_root(imp_root_m()) != IfRes.Ok {
            xpp_drop_x(exe);
            return xpp_fail(ImpErr.UnavStateRoot);
        }
        return xpp_tail(exe, parent, view, out, 0);
    }
    xdf_keep(0, parent);
    if xdf_post(0) == 0 {
        xpp_drop_x(exe);
        return xpp_fail(ImpErr.UnavStateRoot);
    }
    if xpp_tail(exe, parent, view, xdf_dgp(0), 1) != 1 {
        if xdf_lc[0] == 0 {
            pp_st_drop(xdf_nm[0]);
        }
        return 0;
    }
    xdf_sealed(0);
    xdf_pend = 0;                    // (xdf_step parks the next block)
    xdf_n_fresh = wadd(xdf_n_fresh, 1);
    // the next block's selection gets its own build time
    pr_t0 = imp_now_ms();
    return xdf_step(0, view, out);
}

// Steps 1-4 with the block in slot q pending (sealed provisionally).
@after(pr_fee_own) @grant(decode) @span(out, 32) fn xdf_step(r: u64, view: View, out: u64) -> u64 {
    let q = xdf_r(r);
    let nq = 1;
    if q == 1 {
        nq = 0;
    }
    let dq = xdf_dgp(q);
    let tsn = xdf_next_ts(xdf_tm[q]);
    // 1: the next block executed on the pending one's provisional state
    let sel0 = xpp_l_sel;
    let b = xpp_head(dq, view, tsn, 3);
    let bd = xpp_dirty;
    let bh = 0;
    if b == 0 && xpp_hcode != XPP_E_NONE && (tp_bh_hit == 1 || if_bh_miss == 1) {
        bh = 1;                      // it read the pending block's hash
    }
    tp_bh_hit = 0;
    if b == 0 {
        // nothing kept (its refs are back in the queue): nothing to select,
        // or its build failed
        if xpp_hcode == XPP_E_NONE {
            xdf_n_empty = wadd(xdf_n_empty, 1);
            xpp_l_sel = sel0;        // (the XP line's stages stay the block executed last)
        } else if bh == 0 {
            xdf_n_lost = wadd(xdf_n_lost, 1);
        }
        vt_rewind();
    } else {
        xdf_keep(nq, dq);
    }
    let xus = wmul(xpp_xms, 1000);
    // 2: the pending block's root and its real seal
    if xdf_real(q, view, out) != 1 {
        // (the next block's refs back first, then the pending one's
        // ahead of them)
        if b != 0 {
            xdf_load(nq);
            xpp_drop_x(b);
        }
        xdf_forget(q);
        vt_rewind();
        vt_propose_code = PrNoBlock.Invalid;
        vt_n_propose_fail = wadd(vt_n_propose_fail, 1);
        return 0;
    }
    let s = vt_find(out);
    // 3: the next block reparented on d, its root posted, sealed
    // provisionally (one executed with a failure left in it is not kept)
    if b != 0 {
        xdf_load(nq);
        if bd == 1 {
            xpp_drop_x(b);
            xdf_n_lost = wadd(xdf_n_lost, 1);
        } else {
            // its parent is the real block now (its record kept so, for
            // its real seal in the next call)
            mem_copy(bufaddr(xdf_pd) + 32 * nq, out, 32);
            mem_copy(bufaddr(xdf_ph) + 32 * nq, out, 32);
            mem_copy(bufaddr(xdf_ps) + 32 * nq, xdf_rtp(q), 32);
            mem_copy(imp_p_hash_m(), out, 32);
            mem_copy(imp_p_sroot_m(), xdf_rtp(q), 32);
            if xdf_can != 2 {
                xdf_n_hist = wadd(xdf_n_hist, xdf_hist(xdf_nm[nq], dq, out));
            }
            let po = xdf_post(nq);
            if xdf_can == 2 {
                xdf_n_hist = wadd(xdf_n_hist, xdf_hist(xdf_nm[nq], dq, out));
            }
            if po == 1 {
                if xpp_tail(b, out, view, xdf_dgp(nq), 1) == 1 {
                    xdf_sealed(nq);
                    xdf_n_pre = wadd(xdf_n_pre, 1);
                    xdf_l_nt = xdf_rn[nq];
                } else {
                    if xdf_lc[nq] == 0 {
                        pp_st_drop(xdf_nm[nq]);
                    }
                    xdf_n_lost = wadd(xdf_n_lost, 1);
                }
            } else {
                xpp_drop_x(b);
                xdf_n_lost = wadd(xdf_n_lost, 1);
            }
        }
    } else if bh == 1 {
        // it read the pending block's hash: executed again on the real one
        xdf_again(nq, out, view, tsn);
    }
    // 4: the sealed block's bytes for the caller, its figures the last
    // build's (the execution and seal this call ran, the wait for its
    // root), the state back at the tip
    if s < VT_N && vt_len[s] <= XPP_CAP && xpp_buf != 0 {
        mem_copy(xpp_buf, vt_raw[s], vt_len[s]);
        xpp_len = vt_len[s];
    }
    mem_copy(bufaddr(imp_hash), out, 32);
    pr_nsel = xdf_rn[q];
    pr_gas = xdf_gs[q];
    pr_ms_exec = wadd(xus, xdf_l_wait) / 1000;
    pr_stg[PR_G_ROOT] = wadd(pr_stg[PR_G_ROOT], xdf_l_wait);
    pr_stg[PR_G_SEAL] = wadd(pr_stg[PR_G_SEAL], xdf_l_rseal);
    pr_ms = wsub(imp_now_ms(), pr_t0);
    if xdf_rn[q] > 0 {
        vt_n_prop_tx = wadd(vt_n_prop_tx, xdf_rn[q]);
        vt_n_prop_txblk = wadd(vt_n_prop_txblk, 1);
    }
    vt_rewind_rec();
    vt_propose_code = 0;
    return 1;
}

// The next block (slot r) executed again on the block just sealed at d32,
// whose hash its first execution read before it was known (xdf_step), then
// posted and sealed provisionally: 1 when it is the pending block, else 0
// (its refs back in the queue).
@after(pr_fee_own) @grant(decode) @span(d32, 32) fn xdf_again(r: u64, d32: u64, view: View, ts: Millis) -> u64 {
    let q = xdf_r(r);
    let b = xpp_head(d32, view, ts, 1);
    if b == 0 {
        xdf_n_lost = wadd(xdf_n_lost, 1);
        vt_rewind();
        return 0;
    }
    if xpp_dirty == 1 {
        xpp_drop_x(b);
        xdf_n_lost = wadd(xdf_n_lost, 1);
        return 0;
    }
    xdf_keep(q, d32);
    if xdf_post(q) == 0 {
        xpp_drop_x(b);
        xdf_n_lost = wadd(xdf_n_lost, 1);
        return 0;
    }
    if xpp_tail(b, d32, view, xdf_dgp(q), 1) != 1 {
        if xdf_lc[q] == 0 {
            pp_st_drop(xdf_nm[q]);
        }
        xdf_n_lost = wadd(xdf_n_lost, 1);
        return 0;
    }
    xdf_sealed(q);
    xdf_n_reexec = wadd(xdf_n_reexec, 1);
    xdf_l_nt = xdf_rn[q];
    return 1;
}

// The cadence the next call waits for (node/val_glue.tl vg_block_ms), as
// node/pipe_glue.tl's ppg_cadence: c the node input's; with a block
// pending, it closed in this call at its header timestamp, so the next
// call comes c after that less the plain node's lead (the last build's
// ms, at most c / 2); with full 1 (the glue's TL_XE_FULL=1, as the
// sequential pipeline's xgg_full_after) at once when its selection stopped
// at a cap (the pool held a block's worth). Without it a full block waits
// the cadence as the sequential pipeline's does: proposing at once took the
// next block's selection before the pool refilled (blocks alternated
// between the byte cap and what arrived meanwhile). out: the block
// returned.
@span(out, 32) fn xdf_cadence(c: u64, out: u64, full: u64) -> u64 {
    let p = xdf_pend;
    if c == 0 || p == 0 {
        return c;
    }
    let q = xdf_r(wsub(p, 1));
    if xdf_fl[q] == 1 && full == 1 {
        return 0;
    }
    let s = vt_find(out);
    if s >= VT_N || xdf_tm[q] <= vt_ms[s] {
        return c;
    }
    let lead = pr_ms;
    if lead > c / 2 {
        lead = c / 2;
    }
    // the wait ends t after the returned block's timestamp; vg_pace_wait
    // takes V less min(pr_ms, V / 2), so V solves V - min(pr_ms, V / 2) = t
    let t = wsub(wadd(wsub(xdf_tm[q], vt_ms[s]), c), lead);
    if t > pr_ms {
        return wadd(t, pr_ms);
    }
    return wmul(t, 2);
}

// The counters as " xdf=1 xdf_piped=..." words (the builder's RESULT
// line: totals) or, with last 1, the XP line's " dfr=1 dfr_piped=<the
// block returned executed in the call before> dfr_wait_us=<its root's
// wait> dfr_rseal_us=<its real seal> dfr_n=<its transactions> dfr_nt=<the
// next block's, 0 none pending>" then the totals; nothing when off.
var xdf_w: [u8; 160] = "piped fresh pre drop seq local lost wait_us rseal_us n nt empty reexec r3post hist ";
fn xdf_kv(last: u64, k: u64, v: u64) -> u64 {
    put(' ');
    if last == 1 {
        put('d'); put('f'); put('r');
    } else {
        put('x'); put('d'); put('f');
    }
    put('_');
    let i = 0;
    let w = 0;
    while i < 160 && w <= k fuel 160 {
        let c = xdf_w[i];
        if c == ' ' {
            w = w + 1;
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

fn xdf_result(last: u64) -> u64 {
    if xdf_want() == 0 {
        return 0;
    }
    put(' ');
    if last == 1 {
        put('d'); put('f'); put('r');
    } else {
        put('x'); put('d'); put('f');
    }
    put('=');
    put('1');
    if last == 1 {
        xdf_kv(1, 0, xdf_l_piped);
        xdf_kv(1, 7, xdf_l_wait);
        xdf_kv(1, 8, xdf_l_rseal);
        xdf_kv(1, 9, xdf_l_n);
        xdf_kv(1, 10, xdf_l_nt);
        xdf_kv(0, 0, xdf_n_piped);
    } else {
        xdf_kv(0, 0, xdf_n_piped);
    }
    xdf_kv(0, 1, xdf_n_fresh);
    xdf_kv(0, 2, xdf_n_pre);
    xdf_kv(0, 3, xdf_n_drop);
    xdf_kv(0, 4, xdf_n_seq);
    xdf_kv(0, 5, xdf_n_local);
    xdf_kv(0, 6, xdf_n_lost);
    xdf_kv(0, 11, xdf_n_empty);
    xdf_kv(0, 12, xdf_n_reexec);
    xdf_kv(0, 13, xn_r3_us(13));     // roots posted to r3 and read later (store/state_r3.tl)
    xdf_kv(0, 14, xdf_n_hist);       // the next blocks' EIP-2935 slots rewritten with the real digest
    return 0;
}
