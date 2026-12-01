// xe_pp.tl: xe's build provider for node/pipe.tl (pp_prov 1, the build var
// PIPE_XE in node/pipe_xe_none.tl's place; docs/engine/xe_pipe_roots.md
// step 3), prefix xe_pp_ / xpb_. With TL_PIPE=1 on a STATE_FILES=xe build
// (TL_XE >= 3) pp_propose's steps run xe's leader: the selection popped from
// xe's ready queue and the block executed by xe's kernel and the general
// segment (xe_pp_build: xe_sel_take, xe_exec_run, with no state root and
// without waiting for the sealer's answer), a provisional seal over a
// header that carries no root (xe_pp_seal: zero state, receipts and
// transactions roots and a zero bloom, so it waits on neither r3 nor the
// sealer Z), and at the real seal (pp_seal of block N once N + 1 executed)
// the three roots joined: r3's state root (pp_st_attach,
// node/pipe_st_r3.tl), Z's receipts root and hot bloom with the general
// segment's bloom, and the transactions root, Z's with TL_XE_RSEAL=1
// (xe_pp_roots); then the block written around Z's list (xe_pp_block,
// xe_pp_bytes) and xe's finalization keep renamed to the real digest
// (xe_pp_sealed). Z's answer is kept per block serial (xe_x4.tl x4_ans)
// and its list is double-buffered by parity (X4_BB2), so Z takes N + 1's
// posts while N's answer and bytes wait for N's real seal.
//
// A block's record here is keyed by its number's parity (xpb_*, two: the
// pending block and the next), tagged with the number: its refs (the
// block's transactions in xe_sel_take's order), the general segment's
// receipts root, bloom and gas (the import's), the sealer's block serial
// (0: Z was not asked: no hot segment, or TL_XE < 4), and its state root
// once known. The glue (xe_pp_glue: drivers/node_build_xe.tl, xe_glue.tl)
// sets pp_prov = PpProv.Xe and PP_F_NOROOTS (pp_set_flags) at its first call with
// TL_PIPE=1 and TL_XE >= 3.
//
// Canaries (tests/node/xe_pp; src-tl/tests/xe_canary.tl tcx_pp,
// TL_XE_PP_CANARY):
//   1  the real seal's receipts root with a bit flipped (a wrong root
//      joined at the real seal): the chain must differ;
//   2  the provisional header carries the general segment's receipts root
//      (a provisional digest with a root): TL_XE_PP_CHECK=1 must refuse
//      each such seal (xpb_bad > 0: the pipeline then idles).
// TL_XE_PP_CHECK=1 (tests): every provisional header's roots and bloom are
// checked zero (xpb_check: the provisional seal refused otherwise).

@deterministic;

var xpb_tag: [u64; 2];               // number + 1 of the block each record holds (0 none)
var xpb_n: [u64; 2];                 // its refs
var xpb_rf: [u8; 262144];            // 2 * XPP_REFB
var xpb_rr: [u8; 64];                // the import's receipts root (the whole block's when Z was not asked)
var xpb_bl: [u8; 512];               // the import's bloom
var xpb_gas: [Gas; 2];
var xpb_zb: [u64; 2];                // Z's block serial (x4_blk), 0 none
var xpb_sr: [u8; 64];                // its state root (xe_pp_block's)
var xpb_open: u64;                   // record + 1 of the block built and not sealed yet (xe_pp_unbuild)
var xpb_dg: [u8; 64];                // its provisional digest (xe_pp_seal's)
var xpb_on: [u64; 2];                // its selection as xe_sel_take popped it (refs, in order)
var xpb_of: [u8; 262144];            // 2 * XPP_REFB
var xpb_lgs: [u64; 65536];           // the ops its build logged on xe's queue (xe_pipe.tl xpp_lg; 2 * PR_MAXTX)
var xpb_lgn: [u64; 2];
var xpb_lgp: [u64; 2];               // number + 1 of the block whose logged ops are not made yet (0: none, or made)
var xpb_zero: [u8; 256];
var xpb_prr: [u8; 32];               // the provisional header's receipts root (zero; canary 2's)
var xpb_ck: u64;                     // TL_XE_PP_CHECK's value + 1, 0 unread
var xpb_can: u64;                    // tcx_pp
var xpb_kck: [u8; 16] = "TL_XE_PP_CHECK=";
var xpb_kpipe: [u8; 16] = "TL_PIPE=";
var xpb_kxe: [u8; 8] = "TL_XE=";
var xpb_xok: u64;                    // the caller vouches for its extra data (pipe.tl pp_xok)
// counters (the builder's RESULT line)
var xpb_n_build: u64;
var xpb_n_pseal: u64;
var xpb_n_rseal: u64;
var xpb_n_zrs: u64;                  // real seals around Z's list
var xpb_n_ltxr: u64;                 // real seals whose transactions root L computed
var xpb_n_back: u64;                 // blocks whose refs went back (dropped)
var xpb_n_bad: u64;                  // refused: provisional headers with a root (TL_XE_PP_CHECK), Z's transactions roots not the seal's (TL_XE4_TXR)

session XeBlock {
    XeExecuted -> by xpb_park;
    -> XeSealed by xpb_kept;
}

fn xpb_init() -> u64 {
    if xpb_ck == 0 {
        // TL_XE_PP_CHECK's value + 1 (read once)
        xpb_ck = wadd(imp_env(bufaddr(xpb_kck), 15, 0), 1);
        xpb_can = tcx_pp();
    }
    return 0;
}

@total fn xpb_q(num: u64) -> u64 {
    return num & 1;
}

// The selection's refs (xpp_refs, xpp_n) into record q.
fn xpb_save(q: u64) -> u64 {
    let r = xpb_q(q);
    let n = xpp_n;
    if n > PR_MAXTX {
        n = PR_MAXTX;                    // (never: xe_sel_take's cap)
    }
    let nb = wmul(n, 4);
    mem_copy(mem_sl(bufaddr(xpb_rf), 2 * XPP_REFB, r * XPP_REFB, nb), mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), nb);
    xpb_n[r] = n;
    return 0;
}

// Record q's refs back in xpp_refs (xpp_n).
fn xpb_load(q: u64) -> u64 {
    let r = xpb_q(q);
    let n = xpb_n[r];
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    let nb = wmul(n, 4);
    mem_copy(mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), mem_sl(bufaddr(xpb_rf), 2 * XPP_REFB, r * XPP_REFB, nb), nb);
    xpp_n = n;
    return 0;
}

// The selection as popped (xpp_refs, xpp_n) into record q's xpb_of.
fn xpb_osave(q: u64) -> u64 {
    let r = xpb_q(q);
    let n = xpp_n;
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    let nb = wmul(n, 4);
    mem_copy(mem_sl(bufaddr(xpb_of), 2 * XPP_REFB, r * XPP_REFB, nb), mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), nb);
    xpb_on[r] = n;
    xpb_lgn[r] = 0;
    xpb_lgp[r] = 0;
    return 0;
}

// Record q's selection back to the queue's head in its order, the ops its
// build logged dropped: the queue as before its selection.
fn xpb_oback(q: u64) -> u64 {
    let r = xpb_q(q);
    let n = xpb_on[r];
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    while n > 0 fuel PR_MAXTX {
        n = n - 1;
        xe_src_requeue(xe_ld32(mem_sl(bufaddr(xpb_of), 2 * XPP_REFB, wadd(r * XPP_REFB, n * 4), 4)));
    }
    xpb_on[r] = 0;
    xpb_lgn[r] = 0;
    xpb_lgp[r] = 0;
    xpp_n = 0;
    return 0;
}

// The build's logged queue ops (xe_pipe.tl xpp_lg) into record q, not made.
fn xpb_lgsave(q: u64) -> u64 {
    let r = xpb_q(q);
    let n = xpp_lg_n;
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    let i = 0;
    while i < n fuel PR_MAXTX {
        xpb_lgs[r * PR_MAXTX + i] = xpp_lg[i];
        i = i + 1;
    }
    xpb_lgn[r] = n;
    xpb_lgp[r] = xpb_tag[r];
    return 0;
}

// Record q's logged queue ops made (once).
fn xpb_commit(q: u64) -> u64 {
    let r = xpb_q(q);
    if xpb_lgp[r] == 0 || xpb_lgp[r] != xpb_tag[r] {
        return 0;
    }
    xpb_lgp[r] = 0;
    let n = xpb_lgn[r];
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    xpb_lgn[r] = 0;
    let i = 0;
    while i < n fuel PR_MAXTX {
        let w = xpb_lgs[r * PR_MAXTX + i];
        let x = w & 4294967295;
        if (w >> 32) == 1 {
            xe_src_retry(x);
        } else {
            xe_src_requeue(x);
        }
        i = i + 1;
    }
    return n;
}

// The record of the block provisionally sealed as d32, else 2.
@span(d32, 32) fn xpb_find(d32: u64) -> u64 {
    let q = 0;
    while q < 2 fuel 2 {
        if xpb_tag[q] != 0 && mem_eq(mem_sl(bufaddr(xpb_dg), 64, 32 * q, 32), d32, 32) == 1 {
            return q;
        }
        q = q + 1;
    }
    return 2;
}

// The executed block parked in its record (its token ends here: pipe.tl's
// BlockPipe carries the block from now on).
fn xpb_park(x: XeExecuted, q: u64) -> u64 {
    return 0;
}

// The provisional seal's XeSealed (for xe_fin_keep), once xe_pp_seal kept
// the block as a verified candidate.
fn xpb_kept() -> XeSealed {
    return 1;
}

// The record of the block whose parent record is current (number
// imp_p_number + 1): its parity, else 2 when it holds another block.
fn xpb_cur() -> u64 {
    let num = wadd(imp_p_number, 1);
    let q = xpb_q(num);
    if xpb_tag[q] != wadd(num, 1) {
        return 2;
    }
    return q;
}

// xe_x3.tl's x3_sealed for the block xe_pp_build executed (whose
// xe_exec_run ran x3_after: the cache follows its writes; xe_x4.tl's
// x4_sealed has nothing to check, its answer deferred): the cache is the
// block's post-state, tagged out, once sealed (ok 1).
@span(out, 32) fn xpb_x3_sealed(ok: u64, out: u64) -> u64 {
    if x3_live == 1 && ok == 1 {
        mem_copy(bufaddr(x3_tag), out, 32);
        x3_valid = 1;
    }
    if xe_mode == 3 && ok == 1 {
        x3_l_gen = wsub(xpp_n, x3_base());
        x3_n_gen = wadd(x3_n_gen, x3_l_gen);
        let c = 0;
        while c < X3_WN fuel X3_WN {
            x3_twhy[c] = wadd(x3_twhy[c], x3_lwhy[c]);
            c = c + 1;
        }
    }
    x3_live = 0;
    return 0;
}

// ---- node/pipe.tl's provider ----

// pp_xbegin: the call's start (xg_propose1's), the finalization poll, the
// v0 feed and the state at parent (its beneficiary: pr_at_parent's
// pr_fee_own, on every path); pr_nsel the refs ready (xe_pp_build
// selects), 0 when none.
@span(parent, 32) fn xe_pp_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    vt_init();
    pr_init();
    xsv_init();
    xpp_init();
    xpb_init();
    xpp_t0 = imp_now_us();
    pr_t0 = imp_now_ms();
    vt_n_propose = wadd(vt_n_propose, 1);
    pr_pre = 0;
    pr_stg0();
    xpp_xfail = 0;
    x4_l_dwus = 0;
    // a block built on the pending one: its queue ops made first, as the
    // sequential pipeline made them at its build
    let pq = xpb_find(parent);
    if pq < 2 {
        xpb_commit(pq);
    }
    xe_fin_poll(parent);
    let tf = imp_now_us();
    xpp_l_fed = xe_src_v0_feed(0);
    xpp_l_feed = wsub(imp_now_us(), tf);
    pr_stg[PR_G_CLS] = xpp_l_feed;
    let nanc = pr_at_parent(parent, ts_ms);    // and the beneficiary from T14 (pr_fee_own)
    if nanc == VT_NONE {
        return pr_fail(vt_propose_code);
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = wadd(imp_p_ms, 1);
    }
    pr_pid = wadd(pr_pid, 1);
    pr_nanc = nanc;
    pr_ms_exec = 0;
    pr_us_exec = 0;
    pr_ms_sel = wsub(imp_now_ms(), pr_t0);
    pr_b_ts = ts;
    pr_b_n = nanc;
    mem_copy(bufaddr(xpp_par), parent, 32);
    pr_nsel = xe_src_ready();
    return 1;
}

// pp_exec's test for a block ahead: refs ready, or mempool entries the v0
// feed takes.
fn xe_pp_live() -> u64 {
    if xe_src_ready() > 0 || mp_live > 0 {
        return 1;
    }
    return 0;
}

// pp_xbuild: the selection (xe_sel_take) executed on the parent with no
// state root (node/import.tl imp_b_xdr 1; 3 on the pending block's
// provisional digest, pp_exec's imp_b_preal 0: a read of its hash fails
// the build, PpErr.Bh) and Z's answer left for the real seal (xe_x4.tl
// x4_take under imp_b_xdr); the block open, recorded by its number. On any other answer
// its refs are back in the queue (pp_xbuild rewinds).
@after(pr_fee_own) @grant(decode) fn xe_pp_build(b: Selected, view: View) -> PpErr {
    let d = imp_b_defer;
    let xdr = 1;
    if imp_b_preal == 0 {
        xdr = 3;
    }
    let ts = pr_b_ts;
    let sel = xe_sel_take(ts, view);
    vr_sel_note(xpp_n);
    pr_stg[PR_G_MERGE] = xpp_l_sel;
    let num = wadd(imp_p_number, 1);
    let q = xpb_q(num);
    xpb_tag[q] = 0;
    xpb_osave(q);
    // the queue's ops logged (xe_pipe.tl xpp_lg): made once a block is
    // built on this one, or undone with it when it is dropped
    xpp_lg_cap = PR_MAXTX;
    xpp_lg_n = 0;
    imp_b_defer = 0;
    imp_b_xdr = xdr;
    let zb0 = x4_n_blk;
    let tx0 = imp_now_ms();
    let exe = xe_exec_run(sel, ts, view, pr_b_n);
    xpp_lg_cap = 0;
    imp_b_xdr = 0;
    imp_b_defer = d;
    pr_ms_exec = wsub(imp_now_ms(), tx0);
    if exe == 0 {
        let bh = 0;
        if if_bh_miss == 1 || tp_bh_hit == 1 {
            bh = 1;
        }
        tp_bh_guard = 0;
        tp_bh_hit = 0;
        xpb_oback(q);                    // its selection back whole, as never popped
        xpp_xfail = 1;
        xpp_n_xfail = wadd(xpp_n_xfail, 1);
        if bh == 1 {
            return PpErr.Bh;
        }
        return PpErr.Exec;
    }
    tp_bh_guard = 0;
    xpb_park(exe, q);
    if xpp_dirty == 1 {
        // a failure left in it (pipe.tl leaves it to xg_propose, which
        // executes it again and verifies it as a peer's): its selection
        // back whole. A block whose every transaction was struck is a
        // block (empty), as xg_propose seals it
        x3_sealed(0, bufaddr(xpp_par));
        xpb_oback(q);
        return PpErr.Skip;
    }
    xpb_save(q);
    xpb_tag[q] = wadd(num, 1);
    xpb_lgsave(q);
    mem_copy(mem_sl(bufaddr(xpb_rr), 64, 32 * q, 32), imp_b_rroot_m(), 32);
    mem_copy(mem_sl(bufaddr(xpb_bl), 512, 256 * q, 256), imp_bloom_m(), 256);
    xpb_gas[q] = imp_b_gas;
    xpb_zb[q] = 0;
    if x4_n_blk != zb0 && x4_dseq != 0 {
        xpb_zb[q] = x4_dblk;     // Z's answer to its FIN deferred (xe_x4.tl x4_take)
    }
    xpb_open = wadd(q, 1);
    pr_gas = imp_b_gas;
    pr_nsel = xpp_n;
    pr_skipped = 0;
    hd_zero(bufaddr(pr_sr), 32);
    hd_zero(bufaddr(pr_txroot), 32);
    hd_zero(bufaddr(pr_rr), 32);
    hd_zero(bufaddr(pr_bl), 256);
    // the execution's cost a transaction, learned as xg_propose1 learns it
    let n = xpp_n;
    let once = x3_once_us();
    let ex = 0;
    if xpp_l_exe > once {
        ex = xpp_l_exe - once;
    }
    if n > 0 && (n >= XPP_EST_N || n >= PR_EST_MIN) {
        let xs = wmul(ex, 1000) / n;
        if xs > xpp_xs_max {
            xpp_xs_max = xs;
        }
        if xs > XPP_XNS_MAX {
            xs = XPP_XNS_MAX;
        }
        if xpp_xns == 0 {
            xpp_xns = xs;
        } else {
            xpp_xns = wadd(wmul(xpp_xns, 3), xs) / 4;
        }
    }
    xpp_l_n = n;
    xpp_n_struck = wadd(xpp_n_struck, xpp_l_struck);
    xpp_n_cut = wadd(xpp_n_cut, xpp_l_cut);
    xpb_n_build = wadd(xpb_n_build, 1);
    return PpErr.Ok;
}

// TL_XE_PP_CHECK=1: 0 when the provisional header at xpp_buf holds no
// state, receipts or transactions root and a zero bloom (or the check is
// off), else 1 (counted in xpb_bad: the provisional seal is refused).
@grant(decode) fn xpb_check(len: Len) -> u64 {
    if xpb_ck != 2 {
        return 0;
    }
    let dl = dec_lazy;
    dec_lazy = 1;
    let de = vt_decode(xpp_buf, len);
    dec_lazy = dl;
    let bad = 0;
    if de != 0 {
        bad = 1;
    } else {
        let inner = imp_inner(fld(0, 0));
        let z = bufaddr(xpb_zero);
        if mem_eq(pool_span(fld(inner, I_STATE_ROOT), 32), z, 32) == 0 || mem_eq(pool_span(fld(inner, I_RECEIPTS_ROOT), 32), z, 32) == 0 || mem_eq(pool_span(fld(inner, I_TX_ROOT), 32), z, 32) == 0 || mem_eq(pool_span(fld(inner, I_BLOOM), 256), z, 256) == 0 {
            bad = 1;
        }
    }
    xpb_n_bad = wadd(xpb_n_bad, bad);
    return bad;
}

// pp_xseal: the open block sealed provisionally on parent with no root (its
// header's state, receipts and transactions roots and bloom zero, no
// transactions list: the real seal writes both), its digest d' at out:
// kept as a verified candidate with its overlay and parent record, the
// state left at it; xe's cache and finalization keep under d'. 1, else 0
// (its refs back in the queue).
// (node/pipe.tl passes its slot pointers, which the checker cannot size:
// the digest is made in xpb_d, the parent read from xpb_pp)
var xpb_d: [u8; 32];
var xpb_pp: [u8; 32];
@after(pr_fee_own) @grant(decode) fn xe_pp_seal(parent: u64, ts: Millis, view: View, out: u64) -> u64 {
    mem_copy(bufaddr(xpb_pp), parent, 32);
    hd_zero(bufaddr(xpb_d), 32);
    let v = xpb_pseal(bufaddr(xpb_pp), ts, view, bufaddr(xpb_d));
    if v != 1 {
        // (pp_post forgets the digest it is given: none here)
        hd_zero(bufaddr(xpb_d), 32);
    }
    mem_copy(out, bufaddr(xpb_d), 32);
    return v;
}
@after(pr_fee_own) @grant(decode) @span(parent, 32, out, 32) fn xpb_pseal(parent: u64, ts: Millis, view: View, out: u64) -> u64 {
    let t0 = imp_now_us();
    let q = xpb_cur();
    xpb_open = 0;
    if q > 1 {
        return 0;
    }
    xpb_load(q);
    let num = wadd(imp_p_number, 1);
    hd_zero(bufaddr(xpb_prr), 32);
    if xpb_can == 2 {
        mem_copy(bufaddr(xpb_prr), mem_sl(bufaddr(xpb_rr), 64, 32 * q, 32), 32);   // canary 2: the provisional header carries a root
    }
    xpp_bo = xpp_n;                      // (no transactions list)
    let len = xpp_block(ts, view, bufaddr(xpb_zero), bufaddr(xpb_zero), bufaddr(xpb_prr), bufaddr(xpb_zero), xpb_gas[q]);
    xpp_bo = 0;
    x4_bz = 0;
    if xpp_buf == 0 || xpp_hoff > XPP_CAP || xpp_hlen > XPP_CAP - xpp_hoff || vt_self_check != 0 {
        xpb_x3_sealed(0, out);
        xpb_oback(q);
        xpb_tag[q] = 0;
        return 0;
    }
    if xpb_check(len) != 0 {
        xpb_x3_sealed(0, out);
        xpb_oback(q);
        xpb_tag[q] = 0;
        return 0;
    }
    keccak256(xpp_buf + xpp_hoff, xpp_hlen, out);
    vt_node_keep(out, xpp_buf, len, num, ts, parent);
    let s = vt_find(out);
    if s >= VT_N || mem_eq(bufaddr(vt_par) + s * 32, parent, 32) == 0 {
        xpb_x3_sealed(0, out);
        xpb_oback(q);
        xpb_tag[q] = 0;
        pp_vt_forget(out);               // the candidate vt_node_keep kept, if any
        return 0;
    }
    mem_copy(mem_sl(bufaddr(xpb_dg), 64, 32 * q, 32), out, 32);
    if vt_st[s] != VtSt.Valid && ovl_on() == 1 {
        ovl_seal(out);
    }
    vt_mark_ok(s);
    vt_code[s] = 0;
    vt_n_self = wadd(vt_n_self, 1);
    mem_copy(bufaddr(imp_hash), out, 32);
    // its parent record (no state root yet), for the next block's
    // selection on it (pr_at_parent: no decode)
    vt_ad_built(out, bufaddr(xpb_zero), num, ts, xpp_hgl, xpb_gas[q], xpp_hbf);
    xpb_x3_sealed(1, out);               // the cache reflects it, as d'
    let k = xpb_kept();
    xe_fin_keep(k, out, parent, num);
    // the kept receipts' hot log lists are Z's: pp_post's vt_rx_save next
    // copies the rest now and leaves them to x4_drain (N + 1's hot segment,
    // or an import's start) or to this block's real seal, so the
    // provisional seal waits for no answer of Z
    if xpb_zb[q] != 0 && VT_RX == 1 && vt_wants_receipts() == 1 {
        x4_rx_defer();
    }
    xpp_l_seal = wsub(imp_now_us(), t0);
    xpb_n_pseal = wadd(xpb_n_pseal, 1);
    return 1;
}

// pp_roots: the real seal's roots of the pending block (its parent record
// current): Z's receipts root, the bloom (the import's with Z's hot
// receipts'), and the transactions root (Z's with TL_XE_RSEAL, else over
// its refs on L; with TL_XE4_TXR=1 Z's must equal L's: exit 91). 0, else 1.
@span(rr32, 32, bloom, 256, txr32, 32) fn xe_pp_roots(rr32: u64, bloom: u64, txr32: u64) -> u64 {
    let q = xpb_cur();
    if q > 1 {
        return 1;
    }
    xpb_load(q);
    mem_copy(bloom, mem_sl(bufaddr(xpb_bl), 512, 256 * q, 256), 256);
    let zb = xpb_zb[q];
    if zb == 0 {
        mem_copy(rr32, mem_sl(bufaddr(xpb_rr), 64, 32 * q, 32), 32);
        if xpp_txroot() != 0 {
            return 1;
        }
        mem_copy(txr32, bufaddr(xpp_txr), 32);
        xpb_n_ltxr = wadd(xpb_n_ltxr, 1);
    } else {
        if x4_ans(zb) != 1 {
            return 1;
        }
        x4_rx_fill();                    // its kept receipts' hot log lists, when no block followed it yet
        let zt = x4_ans_roots(zb, rr32, bloom, txr32);
        if zt == 0 || x4_ans_list(zb, xpp_n) == 0 {
            if xpp_txroot() != 0 {
                return 1;
            }
            if zt == 1 && xe_eq32(txr32, bufaddr(xpp_txr)) == 0 {
                // TL_XE4_TXR=1: Z's transactions root must be the seal's;
                // refused, the block is built again on the sequential path,
                // whose x4_sealed halts on a mismatch
                xpb_n_bad = wadd(xpb_n_bad, 1);
                return 1;
            }
            mem_copy(txr32, bufaddr(xpp_txr), 32);
            xpb_n_ltxr = wadd(xpb_n_ltxr, 1);
        }
    }
    if xpb_can == 1 {
        store8(rr32, (load8(rr32) ^ 1) & 255);   // canary 1: a wrong receipts root joined
    }
    return 0;
}

// pp_xblock: the pending block's bytes with its real roots: the header in
// front of Z's list (TL_XE_RSEAL, never copied on L), else written whole
// from its refs (xe_pipe.tl xpp_block). Its length.
@after(pr_fee_own) @span(sr32, 32, txr32, 32, rr32, 32, bloom, 256) fn xe_pp_block(ts: Millis, view: View, sr32: u64, txr32: u64, rr32: u64, bloom: u64, gas: Gas) -> u64 {
    let q = xpb_cur();
    if q > 1 {
        return PR_CAP + 1;
    }
    xpb_load(q);
    mem_copy(mem_sl(bufaddr(xpb_sr), 64, 32 * q, 32), sr32, 32);
    let zb = xpb_zb[q];
    let len = 0;
    if zb != 0 && x4_ans_list(zb, xpp_n) == 1 {
        len = x4_ans_block(zb, ts, view, sr32, txr32, rr32, bloom, gas);
        if len != 0 {
            xpb_n_zrs = wadd(xpb_n_zrs, 1);
        }
    }
    if len == 0 {
        x4_bz = 0;
        len = xpp_block(ts, view, sr32, txr32, rr32, bloom, gas);
    }
    return len;
}

// pp_xbytes: the first of the n bytes xe_pp_block wrote.
@span(return, n) fn xe_pp_bytes(n: u64) -> u64 {
    return mem_sl(x4_bkp(), XPP_CAP, 0, n);
}

// pp_seal's end (in pp_hx's place): xe's finalization keep and the pool's
// kept hashes (from the records) under the real digest, its parent record
// with its real state root.
@span(d32_prov, 32, out, 32) fn xe_pp_sealed(d32_prov: u64, out: u64) -> u64 {
    let q = xpb_cur();
    if q > 1 {
        return 0;
    }
    xpb_commit(q);
    xpb_load(q);
    let i = xfn_find(d32_prov);
    if i < XFN_N {
        mem_copy(bufaddr(xfn_dig) + 32 * i, out, 32);
    }
    let num = wadd(imp_p_number, 1);
    let s = vt_find(out);
    let ms: Millis = 0;
    if s < VT_N {
        ms = vt_ms[s];
    }
    vt_ad_built(out, mem_sl(bufaddr(xpb_sr), 64, 32 * q, 32), num, ms, xpp_hgl, xpb_gas[q], xpp_hbf);
    xe_seal_keep(out);
    xpb_tag[q] = 0;
    xpp_n_prop = wadd(xpp_n_prop, 1);
    xpb_n_rseal = wadd(xpb_n_rseal, 1);
    return 0;
}

// pp_vt_forget: a provisional block dropped: its refs back to the queue's
// head, xe's cache dropped when it reflects it.
@span(d32, 32) fn xe_pp_forget(d32: u64) -> u64 {
    let i = xfn_find(d32);
    let q = xpb_find(d32);
    if q < 2 && xpb_lgp[q] != 0 && xpb_lgp[q] == xpb_tag[q] {
        // its queue ops never made: its finalization keep forgotten, its
        // selection back whole (the queue as it found it)
        if i < XFN_N {
            xfn_take(i);
        }
        xpb_oback(q);
        xpb_n_back = wadd(xpb_n_back, 1);
    } else if i < XFN_N {
        xfn_back(i);
        xpb_n_back = wadd(xpb_n_back, 1);
    }
    if q < 2 {
        xpb_tag[q] = 0;
    }
    // its kept receipts forgotten: a block built again on the same parent,
    // timestamp and gas has the same provisional digest, and its real seal
    // renames what it keeps (node/pipe.tl pp_rx_rename)
    vt_rx_unfill(d32);
    let e = 0;
    while e < VT_RXN fuel VT_RXN {
        if vt_rx_ok[e] == 1 && mem_eq(bufaddr(vt_rx_dig) + 32 * e, d32, 32) == 1 {
            vt_rx_ok[e] = 0;
        }
        e = e + 1;
    }
    if x3_valid == 1 && mem_eq(bufaddr(x3_tag), d32, 32) == 1 {
        x3_valid = 0;
    }
    return 0;
}

// pp_drop_x: the block built and not posted dropped: its refs back.
fn xe_pp_unbuild() -> u64 {
    let o = xpb_open;
    xpb_open = 0;
    if o == 0 {
        return 0;
    }
    let q = xpb_q(wsub(o, 1));
    xpb_oback(q);
    xpb_tag[q] = 0;
    x3_valid = 0;
    xpb_n_back = wadd(xpb_n_back, 1);
    return 0;
}

// pp_xpropose: what the pipeline does not take, xe's sequential pipeline.
@span(parent, 32, out, 32) fn xe_pp_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    return xg_propose(parent, view, ts_ms, out);
}

// ---- the glue's ----

// 1 when the glue proposes through node/pipe.tl (TL_PIPE=1, TL_XE >= 3):
// pp_prov 1 and the provisional header with no root, set once.
var xpb_pv: u64;                     // TL_PIPE's value + 1, 0 unread
fn xe_pp_want() -> u64 {
    if xpb_pv == 0 {
        xpb_pv = wadd(imp_env(bufaddr(xpb_kpipe), 8, 0), 1);
        if xpb_pv == 2 && imp_env(bufaddr(xpb_kxe), 6, 0) >= 3 {
            pp_prov = PpProv.Xe;
            pp_set_flags(pp_flags | PP_F_NOROOTS);
        }
    }
    if pp_prov == PpProv.Xe {
        return 1;
    }
    return 0;
}

// A proposal: through node/pipe.tl (xe_pp_want), else xg_propose. xok 1:
// the caller vouches for its extra data (pipe.tl pp_xok).
@span(parent, 32, out, 32) fn xe_pp_glue(parent: u64, view: View, ts_ms: Millis, out: u64, xok: u64) -> u64 {
    if xe_pp_want() == 0 {
        return xg_propose(parent, view, ts_ms, out);
    }
    pp_xok = xok;
    let r = pp_propose(parent, view, ts_ms, out);
    pp_xok = 0;
    return r;
}

// 1 when the last proposal's block was sealed by node/pipe.tl, not left
// to xg_propose (pp_why 0): its bytes are its candidate slot's (vt_raw,
// vt_len of its digest; node/pipe.tl pp_redone leaves pr_buf).
fn xe_pp_inbuf() -> u64 {
    if pp_prov == PpProv.Xe && pp_why == 0 {
        return 1;
    }
    return 0;
}

// The XP line's TL_PIPE=1 fields (node/pipe.tl's for the call): pp=1
// pp_piped=<the block returned executed in the call before> pp_wait_us=<the
// real seal's wait for r3's root> pp_rseal_us=<the real seal> pp_psl_us=<the
// provisional seals> pp_exe_us=<the executions> pp_zw_us=<the real seal's
// wait for Z's answer> pp_nt=<the next block's transactions> pp_why=<why
// the call left its block to xg_propose, 0 none> pp_n=<the block returned's>
var xpb_x1: [u8; 16] = "pp";
var xpb_x2: [u8; 16] = "pp_piped";
var xpb_x3: [u8; 16] = "pp_wait_us";
var xpb_x4: [u8; 16] = "pp_rseal_us";
var xpb_x5: [u8; 16] = "pp_psl_us";
var xpb_x6: [u8; 16] = "pp_exe_us";
var xpb_x7: [u8; 16] = "pp_zw_us";
var xpb_x8: [u8; 16] = "pp_nt";
var xpb_x9: [u8; 16] = "pp_why";
var xpb_x10: [u8; 16] = "pp_n";
fn xe_pp_xp() -> u64 {
    if pp_prov != PpProv.Xe {
        return 0;
    }
    xpb_kv(bufaddr(xpb_x1), 1);
    xpb_kv(bufaddr(xpb_x2), pp_last_piped);
    xpb_kv(bufaddr(xpb_x3), pp_last_wait_us);
    xpb_kv(bufaddr(xpb_x4), pp_last_seal_us);
    xpb_kv(bufaddr(xpb_x5), pp_c_psl);
    xpb_kv(bufaddr(xpb_x6), pp_c_exe);
    xpb_kv(bufaddr(xpb_x7), x4_l_dwus);
    xpb_kv(bufaddr(xpb_x8), pp_last_nt);
    xpb_kv(bufaddr(xpb_x9), pp_why);
    xpb_kv(bufaddr(xpb_x10), pr_nsel);
    return 0;
}

// The pipeline's counters as RESULT words (nothing when it is off).
fn xpb_kv(w: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < 16 fuel 16 {
        let c = load8(w + i);
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}
var xpb_w1: [u8; 16] = "xpb";
var xpb_w2: [u8; 16] = "pp_piped";
var xpb_w3: [u8; 16] = "pp_fresh";
var xpb_w4: [u8; 16] = "pp_idle";
var xpb_w5: [u8; 16] = "pp_drop";
var xpb_w6: [u8; 16] = "pp_reexec";
var xpb_w7: [u8; 16] = "pp_local";
var xpb_w8: [u8; 16] = "xpb_pseal";
var xpb_w9: [u8; 16] = "xpb_rseal";
var xpb_w10: [u8; 16] = "xpb_zrs";
var xpb_w11: [u8; 16] = "xpb_ltxr";
var xpb_w12: [u8; 16] = "xpb_back";
var xpb_w13: [u8; 16] = "x4_dkeep";
var xpb_w14: [u8; 16] = "x4_dwus";
var xpb_w15: [u8; 16] = "xpb_bad";
var xpb_w16: [u8; 16] = "x4_drw";
var xpb_w17: [u8; 16] = "vt_rxfill";
var xpb_w18: [u8; 16] = "x4_kw";
fn xe_pp_result() -> u64 {
    if xe_pp_want() == 0 {
        return 0;
    }
    pp_init();
    xpb_kv(bufaddr(xpb_w1), 1);
    xpb_kv(bufaddr(xpb_w2), pp_n_piped);
    xpb_kv(bufaddr(xpb_w3), pp_n_fresh);
    xpb_kv(bufaddr(xpb_w4), pp_n_idle);
    xpb_kv(bufaddr(xpb_w5), pp_n_drop);
    xpb_kv(bufaddr(xpb_w6), pp_n_reexec);
    xpb_kv(bufaddr(xpb_w7), pp_n_local);
    xpb_kv(bufaddr(xpb_w8), xpb_n_pseal);
    xpb_kv(bufaddr(xpb_w9), xpb_n_rseal);
    xpb_kv(bufaddr(xpb_w10), xpb_n_zrs);
    xpb_kv(bufaddr(xpb_w11), xpb_n_ltxr);
    xpb_kv(bufaddr(xpb_w12), xpb_n_back);
    xpb_kv(bufaddr(xpb_w13), x4_n_dkeep);
    xpb_kv(bufaddr(xpb_w14), x4_n_dwus);
    xpb_kv(bufaddr(xpb_w15), xpb_n_bad);
    xpb_kv(bufaddr(xpb_w16), x4_n_drw);
    xpb_kv(bufaddr(xpb_w17), vt_n_rxfill);
    xpb_kv(bufaddr(xpb_w18), x4_n_kw);
    return 0;
}
