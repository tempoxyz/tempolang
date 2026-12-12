// xe/xe_bp_glue.tl: xe's build's block parts (TL_SVER=1), a STATE_FILES=xe
// validator's glue (src-tl/xe/xe.files: linked after node/val_glue.tl with
// xe_glue.tl, not into the offline builder, which links xe/xe_bp_none.tl's
// no-ops): xe_pipe.tl xg_propose1 and xe_x3.tl x3_hot call it, over the
// glue's block parts sender (vg_bp_open, vg_bp_put, vgb_bp_flush,
// vg_bp_close, vg_bp_unsend).

@deterministic;

// ---- the block's parts as it builds (TL_SVER=1, node/pr_bp.tl) ----
//
// xe's proposal streams its block in the block's final order (xpp_refs
// [0..xpp_n): the hot segment in the kernel's order, then the general
// segment in selection order less what the rounds struck or cut), each
// transaction its kept raw bytes (xe_src_rawx: EIP-2718, the parts' own
// form). xg_propose1 opens the stream once the parent is loaded and the
// block's timestamp fixed (the env vg_bp_open writes is the header's:
// xe_pipe.tl xpp_header); x3_hot puts the hot segment right after
// x3_order fixed it, and the part goes out (xbp_hot; most of it already
// went as the kernel ran, xbp_hot_run); after the rounds the
// rest goes, and the part (xbp_rest); after the seal, the final part
// (xbp_close), only when the stream carried exactly the block's xpp_n;
// xpp_fail aborts it (xbp_abort). Each hook does nothing without an open
// stream (TL_SVER=0, TL_BP=2, a forked child: vg_bp_open's checks), and
// xe/xe_bp_none.tl has their no-op twins for the offline builder.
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

// x3_hot's kernel loop (xe_x3.tl), every 2048 transactions it ran to a
// plain success: x3_cand[0..h) are the hot segment's first h and final (a
// later one that fails goes past the segment; an undo that fails drops the
// cache, and xbp_rest finds the refs sent differ and sends the block again
// from part 0), so x3_cand[xbp_s..h) go out now, each as the ref x3_order
// will put at its position (xpp_refs[x3_cand[k]], xpp_refs still in
// selection order): the peers start on the segment while the kernel runs
// the rest of it, ~17 ms earlier at 32k transactions a block.
fn xbp_hot_run(h: u64) -> u64 {
    if xbp_live == XbpLive.Off || h > PR_MAXTX || h > xpp_n {
        return 0;
    }
    let t0 = imp_now_us();
    let rb = bufaddr(xpp_refs);
    let k = xbp_s;
    while k < h && k < PR_MAXTX fuel PR_MAXTX {
        let pk = x3_cand[k];
        if pk >= PR_MAXTX {
            return xbp_abort();
        }
        let r = xe_ld32(mem_sl(rb, XPP_REFB, wmul(pk, 4), 4));
        let x = xe_src_rec(r);
        let m = xr_raw_len(x);
        if vg_bp_sk >= BP_TXS || (vg_bp_sk > 0 && wadd(vg_bp_sb, m) > BP_BYTES) {
            if xbp_flush() == 0 {
                return 0;
            }
        }
        if vg_bp_put(xe_src_rawx(r, x, m), m) == 0 {
            return xbp_abort();
        }
        xe_st32(mem_sl(bufaddr(xbp_refs), XPP_REFB, wmul(k, 4), 4), r);
        k = k + 1;
    }
    xbp_s = h;
    let rr = xbp_flush();
    xbp_us = wadd(xbp_us, wsub(imp_now_us(), t0));
    return rr;
}

// x3_hot (xe_x3.tl), right after x3_order: the hot segment, h refs at
// xpp_refs[0..h), is the block's first h (the rounds execute and strike
// only past it), so it goes out now, with the env as part 0.
fn xbp_hot(h: u64) -> u64 {
    if xbp_live == XbpLive.Off || h == 0 {
        return 0;
    }
    if h > xpp_n || xbp_s > h {
        return xbp_abort();
    }
    let t0 = imp_now_us();
    let r = xbp_put(xbp_s, h);           // what xbp_hot_run did not send yet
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
