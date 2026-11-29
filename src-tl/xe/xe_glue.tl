// xe/xe_glue.tl: node/val_glue.tl's vgl_vt_node_propose in a STATE_FILES=xe
// validator (scripts/node-devnet/build-validator.sh links it after
// val_glue.tl in place of node/val_glue_prop.tl; src-tl/xe/xe.files names
// it): a lone validator (vd_n <= 1) proposes through xe's pipeline
// (xe_pipe.tl xg_propose: selection popped from xe's ready source,
// execution behind xe_exec_run, seal from the kept raw bytes, finalization
// by refs) with no speculative child (vg_spec 0, as node/pipe_glue.tl's
// lone path); more validators keep the old path (node/propose.tl
// vt_node_propose), as does a proposal whose execution failed whole (its
// transactions back in xe's queue; xg_n_old counts them). After each xe
// proposal, before node_propose's P line, it prints
//   XP <view> <number> n=<transactions> sel_us= exe_us= seal_us= fin_us=
//     feed_us= (this call's stages on the thread: the selection's pop, the
//     execution with its receipts and state roots, the seal, the
//     finalization poll, the v0 feed from the mempool) fed=<records the
//     feed made> hint=<senders the records gave the execution>
//     rounds=<executions> struck=<failed, back to the queue's tail> cut=<
//     left for the next block> freed=<refs finalized> back=<refs of dead
//     blocks queued again> ready=<refs queued> live=<refs not free>
//     slow=<blocks verified as a peer's> old=<proposals the old path built>,
//     then the kernel's counters (xe_nb.tl xe_summary: xe= xe_tx= xe_pass= ...,
//     with TL_XE=1), TL_XE=3's (xe_x3.tl x3_summary) and the general
//     segment's footprints (xe_fp.tl xfp_summary: xfp_n= xfp_keys=
//     xfp_none= xfp_skip= xfp_full= xfp_freed= xfp_recl=) and, with
//     TL_XE_DEFER=1, the deferred root's (xe_dfr.tl xdf_result: dfr=1
//     dfr_piped= dfr_wait_us= dfr_rseal_us= dfr_n= dfr_nt= and the xdf_*
//     totals; n=, sel_us and exe_us are then the block executed in this
//     call, the next one, and the P line's t= the block returned); the
//     glue then takes node/pipe_glue.tl's cadence (xdf_cadence)
// so scripts/engine/loadprof/breakdown.py-style tools read xe's own
// stages; the P line's t=, b=, s=, x=, cls_us (the feed), merge_us (the
// selection), lres_us (the finalization poll), root_us and seal_us are
// xe's too (xe_pipe.tl, and the @budget lines there).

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
var xg_n_old: u64;
var xgg_have: u64;
var xgg_bms: u64;                  // the node input's cadence (vg_block_ms before TL_XE_DEFER's)


// The speculative child off for good (vg_spec is sticky): only a lone
// validator's xe path turns it off (node/pipe_glue.tl ppg_nospec).
@pre(n <= 1) fn xgg_nospec(n: u64) -> u64 {
    vg_spec = 0;
    return 0;
}

@budget(stage=xe_glue, us_tx=0.3, ratchet=5.0, field=P.wait_us-P.b*1000, per=P.t)
@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    let nv = vd_n;
    if nv > 1 {
        xdf_flush();
        return vt_node_propose(parent, view, ts_ms, out);
    }
    xgg_nospec(nv);
    // TL_XE_DEFER=1 (src-tl/xe/xe_dfr.tl): our own DKG dealer log is
    // carried in the header it seals (as node/pipe_glue.tl's pp_xok), and
    // the next call comes on the pipelined cadence (xdf_cadence)
    let dfr = xdf_want();
    if dfr == 1 {
        if xgg_have == 0 {
            xgg_have = 1;
            xgg_bms = vg_block_ms;
        }
        vg_block_ms = xgg_bms;
        xdf_xok = 0;
        if vt_extra_n != 0 && vt_extra_n == vd_dlogn && vt_extra == bufaddr(vd_dlog) {
            xdf_xok = 1;
        }
    }
    let r = xg_propose(parent, view, ts_ms, out);
    xdf_xok = 0;
    if r == 1 && dfr == 1 {
        vg_block_ms = xdf_cadence(xgg_bms, out);
        if xdf_l_piped == 1 {
            pr_pre = 3;
        }
    }
    if r != 1 {
        if xpp_xfail == 1 {
            // its execution failed whole: the old path builds this one
            xg_n_old = wadd(xg_n_old, 1);
            return vt_node_propose(parent, view, ts_ms, out);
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
    vg_kv(bufaddr(xgg_k11), 8, xpp_l_cut);
    vg_kv(bufaddr(xgg_k12), 8, xpp_l_freed);
    vg_kv(bufaddr(xgg_k13), 8, xpp_l_back);
    vg_kv(bufaddr(xgg_k14), 8, xe_src_ready());
    vg_kv(bufaddr(xgg_k15), 8, xe_src_live());
    vg_kv(bufaddr(xgg_k16), 8, xpp_n_slow);
    vg_kv(bufaddr(xgg_k17), 8, xg_n_old);
    xe_summary();                   // the kernel's counters (src-tl/xe/xe_nb.tl; nothing with TL_XE off)
    x3_summary();                   // TL_XE=3's (src-tl/xe/xe_x3.tl)
    xfp_summary();                  // the general segment's footprints (src-tl/xe/xe_fp.tl)
    xdf_result(1);                  // TL_XE_DEFER=1's (src-tl/xe/xe_dfr.tl): dfr=1 dfr_piped= ...
    put(10);
    return 1;
}
