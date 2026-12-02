// xe/xe_glue.tl: node/val_glue.tl's vgl_vt_node_propose in a STATE_FILES=xe
// validator (scripts/node-devnet/build-validator.sh links it after
// val_glue.tl in place of node/val_glue_prop.tl; src-tl/xe/xe.files names
// it): a lone validator (vd_n <= 1) proposes through xe's pipeline
// (xe_pipe.tl xg_propose: selection popped from xe's ready source,
// execution behind xe_exec_run, seal from the kept raw bytes, finalization
// by refs) with no speculative child (vg_spec 0, as node/pipe_glue.tl's
// lone path); more validators keep the old path (node/propose.tl
// vt_node_propose) with TL_XE_MULTI=0 (default on: xe_pipe.tl xpp_multi, every
// validator proposes through xe when it leads, with no speculative child,
// and adds stale=, held= and fnote= to its XP lines), as does a proposal whose
// execution failed whole (its
// transactions back in xe's queue; xg_n_old counts them). After each xe
// proposal, before node_propose's P line, it prints
//   XP <view> <number> n=<transactions> sel_us= exe_us= seal_us= fin_us=
//     feed_us= (this call's stages on the thread: the selection's pop, the
//     execution with its receipts and state roots, the seal, the
//     finalization poll, the v0 feed from the mempool) fed=<records the
//     feed made> hint=<senders the records gave the execution>
//     rounds=<executions> struck=<failed: back to the queue's tail, or
//     dropped when expired> sx3=<struck as expired (valid_before <= the
//     block's time: the handler's code 4, check_and_mark_expiring_nonce's
//     code 3), dropped>
//     sinv=<the handler's invalid code (hd_inv_last) when a round struck one
//     that had not expired> expd=<refs dropped as expired, at the selection
//     or struck> expd_n=<the same since the start> cut=<
//     left for the next block> freed=<refs finalized> back=<refs of dead
//     blocks queued again> ready=<refs queued> live=<refs not free>
//     slow=<blocks verified as a peer's> old=<proposals the old path built>,
//     rx=<finalized blocks executed again for their receipts> rxhit=<those
//     whose kept receipts it took> hxhit=<blocks whose kept hashes took
//     their transactions out of the mempool> (all since the start), then the kernel's counters (xe_nb.tl xe_summary: xe= xe_tx= xe_pass= ...,
//     with TL_XE=1), TL_XE=3's (xe_x3.tl x3_summary) and the general
//     segment's footprints (xe_fp.tl xfp_summary: xfp_n= xfp_keys=
//     xfp_none= xfp_skip= xfp_full= xfp_freed= xfp_recl=) and, over disk3,
//     the store reads L waited for (xe_nst_d3.tl xn_lreads: sealw_us=
//     bpcap= l_sa= l_ss= l_sus=: the seal's waits for disk3's stager ring
//     and the selection's cap from it, TL_D3X_SEALNB); with TL_SVER=1 also
//     sv_us= and sv_send_us= after fhx= (the block parts' time on this
//     thread, and the part of it sending them: xbp_*, below)
// so scripts/engine/loadprof/breakdown.py-style tools read xe's own
// stages; the P line's t=, b=, s=, x=, cls_us (the feed), merge_us (the
// selection), lres_us (the finalization poll), root_us and seal_us are
// xe's too (xe_pipe.tl, and the @budget lines there).
// Every proposal it returns, xe's or the old path's, is first kept in
// JOURNAL.cand (node/pipe_cand.tl ppc_keep, fdatasync'd, linked before this
// file: the voter journals its notarize vote for it once this returns; one
// that could not be kept is declined, 0 with vt_propose_code 96, and xe's
// refs of a declined block go back to its queue at the next finalization
// poll, as a block that never finalizes does), and the first call after a
// start restores the blocks kept there above the committed tip (ppc_init),
// so a restart never holds a notarize vote for a block it cannot serve, as
// node/pipe_glue.tl does.

@deterministic;

var xgg_k1: [u8; 8] = "n";
var xgg_k2: [u8; 8] = "sel_us";
var xgg_k3: [u8; 8] = "exe_us";
var xgg_k4: [u8; 8] = "seal_us";
var xgg_k5: [u8; 8] = "fin_us";
var xgg_k6: [u8; 8] = "feed_us";
var xgg_k7: [u8; 8] = "fed";
var xgg_k8: [u8; 8] = "hint";
var xgg_k9: [u8; 8] = "rounds";
var xgg_k10: [u8; 8] = "struck";
var xgg_k11: [u8; 8] = "cut";
var xgg_k12: [u8; 8] = "freed";
var xgg_k13: [u8; 8] = "back";
var xgg_k14: [u8; 8] = "ready";
var xgg_k15: [u8; 8] = "live";
var xgg_k16: [u8; 8] = "slow";
var xgg_k17: [u8; 8] = "old";
var xgg_k25: [u8; 8] = "bigraw";
var xgg_k26: [u8; 8] = "unprop";
var xgg_k27: [u8; 8] = "sx3";
var xgg_k28: [u8; 8] = "sinv";
var xgg_k29: [u8; 8] = "expd";
var xgg_k30: [u8; 8] = "expd_n";
var xgg_k31: [u8; 8] = "txrh";
var xgg_k32: [u8; 8] = "txrh_l";
var xgg_k33: [u8; 8] = "txrh_w";
var xg_n_old: u64;


// The speculative child off for good (vg_spec is sticky): only a lone
// validator's xe path turns it off (node/pipe_glue.tl ppg_nospec).
@pre(n <= 1) fn xgg_nospec(n: u64) -> u64 {
    vg_spec = 0;
    return 0;
}

// TL_XE_FULL=1 (read once; default 0, the node input's cadence after every
// block, but 2 under TL_XE=3 and 4, where TL_XE_FULL=0 turns it off): after a
// block whose selection stopped at a cap (xe_pipe.tl xpp_l_full: the
// count, the build deadline's estimate, gas or bytes) or whose execution
// cut transactions back to the queue's head
// (xpp_l_cut), the source already holds the next block's worth, so the
// next call proposes at once (vg_block_ms 0, as node/pipe_glue.tl
// ppg_cadence after a full pending block) instead of waiting out the
// cadence with a full queue; after any other block, or a proposal that
// failed, the node input's cadence (vg_block_ms as read_in left it). The
// XP line then carries full=<proposals that skipped the cadence>.
// TL_XE_FULL=2: the cadence skipped only when the ready queue, after the
// block (its cuts back at the head), already holds a whole next block
// (xgg_q_full): as many refs as the selection's count cap, or, at the
// block's mean raw size, the selection's byte budget (PR_CAP - 65,536):
// so a full block is followed by a full one, not by the small block
// TL_XE_FULL=1 proposes from what arrived while it was built. Every
// TL_XE_FULL value adds stop=<why the selection stopped: 0 an empty
// source, 1 the count cap, 2 gas, 3 bytes> to the XP line, and after it,
// while TL_XE_TXRH's helper runs (xe_pipe.tl xpp_th_start), txrh=<blocks
// whose transactions root it answered> txrh_l=<blocks L rooted itself>
// txrh_w=<us the last seal waited for its answer>.
var xgg_kfull: [u8; 16] = "TL_XE_FULL=";
var xgg_kxe: [u8; 8] = "TL_XE=";
var xgg_full: u64;                  // 0 unread, 1 off, 2 on, 3 on when the queue holds a block
var xgg_bms: u64;                   // the node input's cadence
var xgg_n_full: u64;
var xgg_k18: [u8; 8] = "full";
var xgg_k23: [u8; 8] = "stop";

fn xgg_full_init() -> u64 {
    if xgg_full == 0 {
        xgg_full = 1;
        let d = 0;
        if imp_env(bufaddr(xgg_kxe), 6, 0) >= 3 {
            d = 2;                  // TL_XE=3 and 4's default
        }
        let v = imp_env(bufaddr(xgg_kfull), 11, d);
        if v == 1 {
            xgg_full = 2;
        } else if v >= 2 {
            xgg_full = 3;
        }
        xgg_bms = vg_block_ms;
    }
    if xgg_full >= 2 {
        vg_block_ms = xgg_bms;
    }
    return xgg_full;
}

// 1 when the ready queue holds a whole block by the last selection's caps.
fn xgg_q_full() -> u64 {
    let q = xe_src_ready();
    if xpp_l_scap > 0 && q >= xpp_l_scap {
        return 1;
    }
    if xpp_l_sn == 0 || xpp_l_budget == 0 {
        return 0;
    }
    if wmul(q, xpp_l_sb) >= wmul(xpp_l_budget, xpp_l_sn) {
        return 1;
    }
    return 0;
}

// After a proposal that returned a block (ok 1): 0 when it was full.
fn xgg_full_after(ok: u64) -> u64 {
    if xgg_full < 2 {
        return 0;
    }
    vg_block_ms = xgg_bms;
    if ok != 1 {
        return 0;
    }
    let skip = 0;
    if xgg_full == 2 && (xpp_l_full == 1 || xpp_l_cut > 0) {
        skip = 1;
    }
    if xgg_full == 3 {
        skip = xgg_q_full();
    }
    if skip == 1 {
        vg_block_ms = 0;
        xgg_n_full = wadd(xgg_n_full, 1);
    }
    return 0;
}

// TL_XE_MULTI (default on) on a validator of several: the speculative child off for
// good (it builds through the old path, which xe's proposals replace) and
// a child an earlier view's verification forked killed (node/propose.tl
// pr_fx_reap).
var xgg_k19: [u8; 8] = "stale";
var xgg_k20: [u8; 8] = "held";
var xgg_k21: [u8; 8] = "fnote";
var xgg_k22: [u8; 8] = "fhx";
var xgg_khx: [u8; 8] = "hxhit";
@pre(n > 1) fn xgg_nospec_multi(n: u64) -> u64 {
    if vg_spec != 0 {
        vg_spec = 0;
        pr_fx_reap(0);
    }
    return 0;
}

// A proposal (r 1: out) kept in JOURNAL.cand before the voter journals its
// notarize vote for it: 1 kept, 0 declined (not kept: vt_propose_code
// PPC_E_UNKEPT); any other r as it was.
@span(out, 32) fn xgg_keep(r: u64, out: u64) -> u64 {
    if r != 1 {
        return r;
    }
    let k = ppc_keep(out);
    if k != 1 {
        return 0;
    }
    return ppc_voted(k);
}

@budget(stage=xe_glue, us_tx=0.3, ratchet=5.0, field=P.wait_us-P.b*1000, per=P.t)
@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    // the blocks our journal may have voted for, held again after a restart
    // (node/pipe_cand.tl): the voter asks again, with the parent known
    if ppc_init() == 1 {
        vt_propose_code = PPC_E_RESTORED;
        return 0;
    }
    let nv = vd_n;
    xpp_nv = nv;                    // xpp_multi_on's count (xe_pipe.tl)
    if nv > 1 {
        pr_cls_skip = 0;             // peers' blocks' verification takes the classified senders (node/voter.tl)
        if xpp_multi_on() == 0 {
            return xgg_keep(vt_node_propose(parent, view, ts_ms, out), out);
        }
        xgg_nospec_multi(nv);
    } else {
        pr_cls_skip = 1;             // xe takes senders only: no classification (node/propose.tl pr_cls_skip)
        xgg_nospec(nv);
    }
    xgg_full_init();
    let r = xg_propose(parent, view, ts_ms, out);
    xgg_full_after(r);
    if r != 1 {
        if xpp_xfail == 1 {
            // its execution failed whole: the old path builds this one
            xg_n_old = wadd(xg_n_old, 1);
            return xgg_keep(vt_node_propose(parent, view, ts_ms, out), out);
        }
        return r;
    }
    let s = vt_find(out);
    put('X');
    put('P');
    put(' ');
    put_num(view);
    put(' ');
    if s < VT_N {
        put_num(vt_num[s]);
    }
    vg_kv(bufaddr(xgg_k1), 8, xpp_l_n);
    vg_kv(bufaddr(xgg_k2), 8, xpp_l_sel);
    vg_kv(bufaddr(xgg_k3), 8, xpp_l_exe);
    vg_kv(bufaddr(xgg_k4), 8, xpp_l_seal);
    vg_kv(bufaddr(xgg_k5), 8, xpp_l_fin);
    vg_kv(bufaddr(xgg_k6), 8, xpp_l_feed);
    vg_kv(bufaddr(xgg_k7), 8, xpp_l_fed);
    vg_kv(bufaddr(xgg_k8), 8, xpp_l_hint);
    vg_kv(bufaddr(xgg_k9), 8, xpp_l_rounds);
    vg_kv(bufaddr(xgg_k10), 8, xpp_l_struck);
    vg_kv(bufaddr(xgg_k27), 8, xpp_l_sx3);
    vg_kv(bufaddr(xgg_k28), 8, xpp_l_sinv);
    vg_kv(bufaddr(xgg_k29), 8, xpp_l_expd);
    vg_kv(bufaddr(xgg_k30), 8, xpp_n_expd);
    vg_kv(bufaddr(xgg_k11), 8, xpp_l_cut);
    vg_kv(bufaddr(xgg_k12), 8, xpp_l_freed);
    vg_kv(bufaddr(xgg_k13), 8, xpp_l_back);
    vg_kv(bufaddr(xgg_k14), 8, xe_src_ready());
    vg_kv(bufaddr(xgg_k15), 8, xe_src_live());
    vg_kv(bufaddr(xgg_k16), 8, xpp_n_slow);
    vg_kv(bufaddr(xgg_k17), 8, xg_n_old);
    if xgg_full >= 2 {
        vg_kv(bufaddr(xgg_k18), 8, xgg_n_full);
    }
    vg_kv(bufaddr(xgg_k23), 8, xpp_l_stop);
    // TL_XE_TXRH's helper (xe_pipe.tl): blocks it rooted, blocks L rooted
    // with it on, the last seal's wait for it (us); only while it runs
    if xpp_th == XppTh.On || xpp_th == XppTh.Check {
        vg_kv(bufaddr(xgg_k31), 8, xpp_n_th);
        vg_kv(bufaddr(xgg_k32), 8, xpp_n_thl);
        vg_kv(bufaddr(xgg_k33), 8, xpp_l_thw);
    }
    // transactions over their source's cell (xe_src.tl's big store): the
    // raws stored so far, and any never proposable (an alert: 0 unless
    // something is wrong), only once there are some
    let bg = xe_src_big(0);
    let up = xe_src_big(4);
    if bg != 0 || up != 0 {
        vg_kv(bufaddr(xgg_k25), 8, bg);
        vg_kv(bufaddr(xgg_k26), 8, up);
    }
    if xpp_multi == 2 {
        vg_kv(bufaddr(xgg_k19), 8, xpp_l_gone);
        vg_kv(bufaddr(xgg_k20), 8, xpp_l_held);
        vg_kv(bufaddr(xgg_k21), 8, xpp_n_fnote);
    }
    vg_kv(bufaddr(xgg_k22), 8, xpp_n_fhx);
    if pb_sver != 0 {
        vg_kv(bufaddr(xgg_k41), 8, xbp_us);   // TL_SVER=1: the parts' time on this thread (below)
        vg_kv(bufaddr(xgg_k42), 16, xbp_fus);
    }
    // finalization's receipts and mempool hashes: blocks executed again,
    // receipts kept, hashes kept (node/voter.tl vt_fin_ovl, mempool.tl mp_hx)
    vg_kv(bufaddr(vg_k_rx), 8, vt_n_rx);
    vg_kv(bufaddr(vg_k_rxhit), 8, vt_n_rxhit);
    vg_kv(bufaddr(xgg_khx), 8, mp_n_hxhit);
    xe_summary();                   // the kernel's counters (src-tl/xe/xe_nb.tl; nothing with TL_XE off)
    x3_summary();                   // TL_XE=3's (src-tl/xe/xe_x3.tl)
    x3v_summary();                  // xe's verify's (src-tl/xe/xe_x3v.tl)
    x3s_summary();                  // the streamed verify's (TL_SVER, xe_x3v.tl)
    xfp_summary();                  // the general segment's footprints (src-tl/xe/xe_fp.tl)
    xn_lreads();                    // store reads on L over disk3 (src-tl/xe/xe_nst_d3.tl)
    put(10);
    // durable before the voter journals its notarize vote for it
    let k = xgg_keep(1, out);
    if k == 0 {
        xbp_unsend();               // TL_SVER: its ended stream dropped
    }
    xbp_end = XbpEnd.No;
    return k;
}

// ---- the block's parts as it builds (TL_SVER=1, node/pr_bp.tl) ----
//
// xe's proposal streams its block in the block's final order (xpp_refs
// [0..xpp_n): the hot segment in the kernel's order, then the general
// segment in selection order less what the rounds struck or cut), each
// transaction its kept raw bytes (xe_src_rawx: EIP-2718, the parts' own
// form). xg_propose1 opens the stream once the parent is loaded and the
// block's timestamp fixed (the env vg_bp_open writes is the header's:
// xe_pipe.tl xpp_header); x3_hot puts the hot segment right after
// x3_order fixed it, and the part goes out (xbp_hot); after the rounds the
// rest goes, and the part (xbp_rest); after the seal, the final part
// (xbp_close), only when the stream carried exactly the block's xpp_n;
// xpp_fail aborts it (xbp_abort). Each hook does nothing without an open
// stream (TL_SVER=0, TL_BP=2, a forked child: vg_bp_open's checks), and
// node/pr_bp_none.tl has their no-op twins for the offline builder.
// This proposal's stream is open (On).
machine XbpLive {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var xbp_live: XbpLive;
var xbp_view: View;                 // its view and timestamp (a resend's)
var xbp_ts: Millis;
var xbp_s: u64;                     // xpp_refs[0..xbp_s) sent
var xbp_refs: [u8; XPP_REFB];       // those refs as sent
// The stream ended (its final part out) and its block is not kept yet (Ended).
machine XbpEnd {
    No, Ended = 1;
    * -> No;
    * -> Ended;
}
var xbp_end: XbpEnd;
var xbp_epoch: Epoch;               // that stream's epoch, view and part count
var xbp_eview: View;
var xbp_si: u64;
var xbp_us: u64;                    // this proposal's time in the hooks (the XP line's sv_us=)
var xbp_fus: u64;                   // ... of it sending parts (sv_send_us=: vgb_bp_flush, vg_bp_close)
var xgg_k41: [u8; 8] = "sv_us";
var xgg_k42: [u8; 16] = "sv_send_us";

// xg_propose1, the parent loaded (imp_p_*, vt_fee_recipient) and the
// block's timestamp ts_ms fixed: the stream opens (nothing goes out yet).
// A speculative stream of ours ends first, as pb_open's does. 1 opened.
fn xbp_open(view: View, ts_ms: Millis) -> u64 {
    xbp_live = XbpLive.Off;
    xbp_s = 0;
    xbp_end = XbpEnd.No;
    xbp_us = 0;
    xbp_fus = 0;
    if pb_sver == 0 || vg_bp != 1 {
        return 0;
    }
    pb_fx_gone();
    pb_sp_drop();
    if vg_bp_open(view, ts_ms) != 1 {
        return 0;
    }
    xbp_live = XbpLive.On;
    xbp_view = view;
    xbp_ts = ts_ms;
    pb_n_xopen = wadd(pb_n_xopen, 1);
    return 1;
}

// The stream aborted (its abort part, once a part went out). 0.
fn xbp_abort() -> u64 {
    if xbp_live == XbpLive.Off {
        return 0;
    }
    xbp_live = XbpLive.Off;
    vg_bp_abort();
    pb_n_xabort = wadd(pb_n_xabort, 1);
    return 0;
}

// xpp_refs[k0..k1) put on the stream (vg_bp_put: a full part goes out
// first) and kept in xbp_refs; 1, else 0 with the stream aborted.
fn xbp_put(k0: u64, k1: u64) -> u64 {
    if k1 > PR_MAXTX || k0 > k1 {
        return xbp_abort();
    }
    let rb = bufaddr(xpp_refs);
    let k = k0;
    while k < k1 && k < PR_MAXTX fuel PR_MAXTX {
        let r = xe_ld32(mem_sl(rb, XPP_REFB, wmul(k, 4), 4));
        let x = xe_src_rec(r);
        let m = xr_raw_len(x);
        if vg_bp_sk >= BP_TXS || (vg_bp_sk > 0 && wadd(vg_bp_sb, m) > BP_BYTES) {
            // the part is full: out first (vg_bp_put's own rule), timed apart
            if xbp_flush() == 0 {
                return 0;
            }
        }
        if vg_bp_put(xe_src_rawx(r, x, m), m) == 0 {
            return xbp_abort();
        }
        k = k + 1;
    }
    if k1 > k0 {
        let o = k0 * 4;
        let c = (k1 - k0) * 4;
        mem_copy(mem_sl(bufaddr(xbp_refs), XPP_REFB, o, c), mem_sl(rb, XPP_REFB, o, c), c);
    }
    xbp_s = k1;
    return 1;
}

// The part being filled goes out now (when it holds a transaction); 1,
// else 0 with the stream aborted.
fn xbp_flush() -> u64 {
    if vg_bp_son == VgBpSon.Off {
        return xbp_abort();
    }
    if vg_bp_sk == 0 {
        return 1;
    }
    let t0 = imp_now_us();
    let pk = np_pf_ib(NP_PF_BP);
    let fr = vgb_bp_flush(0, bufaddr(vga_bp_z32));
    np_pf_ie(pk, NP_PF_BP);
    xbp_fus = wadd(xbp_fus, wsub(imp_now_us(), t0));
    if fr == 0 {
        return xbp_abort();
    }
    return 1;
}

// x3_hot (xe_x3.tl), right after x3_order: the hot segment, h refs at
// xpp_refs[0..h), is the block's first h (the rounds execute and strike
// only past it), so it goes out now, with the env as part 0.
fn xbp_hot(h: u64) -> u64 {
    if xbp_live == XbpLive.Off || h == 0 {
        return 0;
    }
    if h > xpp_n || xbp_s != 0 {
        return xbp_abort();
    }
    let t0 = imp_now_us();
    let r = xbp_put(0, h);
    if r == 1 {
        r = xbp_flush();
    }
    xbp_us = wadd(xbp_us, wsub(imp_now_us(), t0));
    return r;
}

// xe_exec_run returned the block executed: the rest of xpp_refs goes out.
// When the refs sent are not the block's first ones (never expected: the
// rounds keep the hot segment), the stream is aborted and sent again whole
// from part 0 (pb_n_xagain).
fn xbp_rest() -> u64 {
    if xbp_live == XbpLive.Off {
        return 0;
    }
    let t0 = imp_now_us();
    let r = xbp_rest1();
    xbp_us = wadd(xbp_us, wsub(imp_now_us(), t0));
    return r;
}

fn xbp_rest1() -> u64 {
    let n = xpp_n;
    if n > PR_MAXTX {
        return xbp_abort();
    }
    let s = xbp_s;
    let same = 1;
    if s > n {
        same = 0;
    } else if s > 0 {
        let c = s * 4;
        same = mem_eq(mem_sl(bufaddr(xbp_refs), XPP_REFB, 0, c), mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, c), c);
    }
    if same == 0 {
        xbp_live = XbpLive.Off;
        vg_bp_abort();
        pb_n_xagain = wadd(pb_n_xagain, 1);
        if vg_bp_open(xbp_view, xbp_ts) != 1 {
            return 0;
        }
        xbp_live = XbpLive.On;
        s = 0;
    }
    if xbp_put(s, n) == 0 {
        return 0;
    }
    return xbp_flush();
}

// The seal (digest out), before xe_fin_keep and the glue's journal and
// channel 3 broadcast: the final part (the digest, the count) when the
// stream carried exactly the block's xpp_n transactions, else aborted. 1
// ended.
@span(out, 32) fn xbp_close(out: u64) -> u64 {
    if xbp_live == XbpLive.Off {
        return 0;
    }
    if xbp_s != xpp_n || vg_bp_stot != xpp_n {
        return xbp_abort();
    }
    xbp_live = XbpLive.Off;
    let t0 = imp_now_us();
    let c = vg_bp_close(out);
    let d = wsub(imp_now_us(), t0);
    xbp_us = wadd(xbp_us, d);
    xbp_fus = wadd(xbp_fus, d);
    if c != 1 {
        pb_n_xabort = wadd(pb_n_xabort, 1);
        return 0;
    }
    xbp_end = XbpEnd.Ended;
    xbp_epoch = vg_bp_sep;
    xbp_eview = vg_bp_sv;
    xbp_si = vg_bp_si;
    pb_n_xclose = wadd(pb_n_xclose, 1);
    return 1;
}

// The glue declined the sealed block (not kept: never proposed): its ended
// stream's abort part, so the peers drop it (vg_bp_unsend). 1 sent.
fn xbp_unsend() -> u64 {
    if xbp_end == XbpEnd.No {
        return 0;
    }
    xbp_end = XbpEnd.No;
    pb_n_xunsend = wadd(pb_n_xunsend, 1);
    return vg_bp_unsend(xbp_epoch, xbp_eview, xbp_si);
}

// Startup (node/val_glue.tl node_start calls it first, before any fork):
// xe's first-use buffers made now instead of at the block path's first call
// into each accessor. Each accessor only maps (nd_mmap: MAP_PRIVATE |
// MAP_NORESERVE, untouched until xe writes it) or takes a few KiB of the
// arena (nd_alloc), so no page is touched that a run would not touch; a
// process forked after this inherits the untouched private mapping, which
// holds what a fresh mapping of its own held (zeroes). xpp_init also hashes
// two one-byte constants into its 32-byte roots. xsv_init's
// slabs are MAP_SHARED with TL_XE=4 (for the sealer, forked later): the
// workers forked after this inherit them untouched and never use them (the
// leader's feed and proposal are their only users), and its free list is
// no longer written out (xsv_lo). Not here: x4_start (it forks the sealer
// process: src-tl/xe/xe_x4.tl x4_warm, after node_start).
@init fn xe_warm() -> u64 {
    xe_mm();
    xe_recm();
    xe_tsm();
    xe_gm();
    xe_kam();
    xe_wsm();
    xe_rtm();
    xe_rt2m();
    xe_bltm();
    xe_sbm();
    xe_shb();
    xi_tabm();
    xi_accm();
    xi_tokm();
    xi_fixm();
    xi_okp(0);
    x3_accm();
    x3_tsm();
    x3_rmm();
    x3_rsm();
    x3_hdm();
    x3_hlm();
    x3_dlm();
    x3_sbm();
    x3_resm();
    x3_tmpm();
    x3_stpb(0);
    x3_stsl(0);
    x3_mkm();
    xpp_init();
    xsv_init();
    return 0;
}
