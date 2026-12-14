// drivers/node_mc_xe.tl: what node_mc's xe build (src-tl/tests/node_mc_xe.files)
// links in place of node/pipe_glue.tl and xe/xe_none.tl, so
// drivers/node_mc.tl's P3 checks src-tl/xe/xe_glue.tl's vgl_vt_node_propose
// (with node/pipe_cand.tl before it, as scripts/node-devnet/
// build-validator.sh links a STATE_FILES=xe validator) instead of
// node/pipe_glue.tl's: xe's pipeline is the plain build here (xg_propose is
// vt_node_propose, as node_mc's pp_propose is), so what the glue does around
// it (the proposal kept in JOURNAL.cand before the voter journals its vote,
// the kept blocks restored at the first call after a start) is what is
// checked. P3's paths there: 0, 2 and 3 a lone validator (xe's lone path), 1 a
// validator of several (TL_XE_MULTI on: xe's path too).

@deterministic;

// xe/xe_none.tl's hooks (the node's calls into xe), but its xe_warm, which
// xe_glue.tl defines
@total fn xe_init() -> u64 { return 0; }
@total @span(a20, 20) fn xe_seed(a20: u64) -> u64 { return 0; }
@total fn xe_block_begin(t0: u64, n: u64, env: u64, ok: u64) -> u64 { return 0; }
@total fn xe_run_tx(k: u64, t: u64, env: u64) -> u64 { return XE_PASS; }
@total fn xe_after(k: u64, s: u64) -> u64 { return 0; }
@total fn xe_owns(k: u64) -> u64 { return 0; }
@total fn xe_leave() -> u64 { return 0; }
@total fn xe_summary() -> u64 { return 0; }
@total fn xe_hot_base() -> u64 { return 0; }
@total fn xe_hot_skip() -> u64 { return 0; }
@total fn xe_vfy_begin(hdr: u64) -> u64 { return 0; }
// node/voter.tl vt_node_block: a peer block decoded whole at its arrival here
@total fn xe_vfy_lazy() -> u64 { return 0; }
@total fn xe_vfy_end(e: u64) -> u64 { return 0; }
@total @span(out, 32) fn xe_rroot(out: u64) -> u64 { return 0; }
// node/voter.tl's sender workers: the keys cache (xe/xe_idx.tl xic_*);
// nothing kept here, so every entry stays invalid and xi_fill hashes
const XIC_E = 128;
@total @span(a20, 20, e, XIC_E) fn xic_make(a20: u64, e: u64) -> u64 { return 0; }
@total @span(e, XIC_E) fn xic_put(e: u64) -> u64 { return 0; }
@total @span(e, XIC_E) fn xic_pf(e: u64) -> u64 { return 0; }
// and the replay cache (xrc_*): nothing kept, pass 4 hashes
const XRC_E = 160;
@total @span(e, XRC_E, p, n) fn xrc_make(e: u64, p: u64, n: u64) -> u64 { return 0; }
@total @span(e, XRC_E) fn xrc_put(e: u64) -> u64 { return 0; }
@total @span(e, XRC_E) fn xrc_pf(e: u64) -> u64 { return 0; }
@total @span(d32, 32) fn xe_fin_note(d32: u64) -> u64 { return 0; }
@total @span(d32, 32) fn xe_fin_hx(d32: u64) -> u64 { return 0; }
@total @span(par, 32, cb, 20) fn xe_sv_begin(par: u64, ts_ms: Millis, bf: u64, gl: u64, cb: u64) -> u64 { return 0; }
@total @span(recs, n) fn xe_sv_chunk(recs: u64, n: u64, k: u64) -> u64 { return 0; }
@total fn xe_sv_end() -> u64 { return 18446744073709551615; }
@total fn xe_sv_abort() -> u64 { return 0; }
@total fn xe_sv_close(e: u64) -> u64 { return 0; }
@total fn xe_sv_rpost() -> u64 { return 0; }
@total fn xe_sv_total(n: u64) -> u64 { return 0; }
@total fn xe_sv_rposted() -> u64 { return 0; }
@total @span(out, 32) fn xe_sv_rroot(out: u64) -> u64 { return 0; }

// xe_pipe.tl's proposal: the plain build
var xpp_xfail: u64;
var xpp_nv: u64;
var xpp_multi: u64;
var xpp_l_n: u64;
var xpp_l_sel: u64;
var xpp_l_exe: u64;
var xpp_l_seal: u64;
var xpp_l_fin: u64;
var xpp_l_feed: u64;
var xpp_l_fed: u64;
var xpp_l_hint: u64;
var xpp_l_rounds: u64;
var xpp_l_struck: u64;
var xpp_l_sx3: u64;
var xpp_l_sinv: u64;
var xpp_l_expd: u64;
var xpp_n_expd: u64;
var xpp_l_cut: u64;
var xpp_l_freed: u64;
var xpp_l_back: u64;
var xpp_l_full: u64;
var xpp_l_stop: u64;
var xpp_l_sn: u64;
var xpp_l_sb: u64;
var xpp_l_budget: u64;
var xpp_l_scap: u64;
var xpp_l_gone: u64;
var xpp_l_held: u64;
var xpp_n_slow: u64;
var xpp_n_fnote: u64;
var xpp_n_fhx: u64;
// xe_pipe.tl's TL_XE_TXRH state, read by xe_glue.tl's XP line
enum XppTh {
    Unread,
    Off,
    On,
    Check,
}
var xpp_th: XppTh;
var xpp_n_th: u64;
var xpp_rch: XppTh;                  // TL_XE_SEALH's receipts root (xe_pipe.tl)
var xpp_n_rch: u64;
var xpp_n_rchl: u64;
var xpp_l_rchw: u64;
var xpp_l_rq: u64;
var xpp_l_rc: u64;
var xpp_l_r2: u64;
// xe_x3.tl's conflict counter (TL_XE_CF), off here
var x3_cf_l: [u64; 4];
fn x3_cf() -> u64 { return 0; }
// xe_pipe.tl's TL_XE_SRD state, read by xe_glue.tl's XP line
enum XppSrd {
    Unread,
    Off,
    On,
}
var xpp_srd: XppSrd;
var xpp_l_srw: u64;
var xpp_n_thl: u64;
var xpp_l_thw: u64;
var xpp_n_bh: u64;                   // TL_XE_BLKH's count, read by xe_glue.tl's XP line
fn xpp_multi_on() -> u64 { return 1; }
@span(parent, 32, out, 32) fn xg_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return vt_node_propose(parent, view, ts_ms, out);
}
fn xe_src_ready() -> u64 { return 0; }
fn xe_src_live() -> u64 { return 0; }
fn xe_src_big(k: u64) -> u64 { return 0; }
fn x3_summary() -> u64 { return 0; }
fn x3v_summary() -> u64 { return 0; }
fn x3s_summary() -> u64 { return 0; }
// xe/xe_bp_glue.tl's and node/pr_bp.tl's TL_SVER state, read by xe_glue.tl's
// XP line and proposal (no stream ever opens here)
var pb_sver: u64;
machine XbpEnd {
    No, Ended = 1;
    * -> No;
    * -> Ended;
}
var xbp_end: XbpEnd;
var xbp_us: u64;
var xbp_fus: u64;
fn xbp_unsend() -> u64 { return 0; }
const SX_NMAX = 16;
const SX_NOLEADER = 18446744073709551615;
// TL_PIPE_VERIFY (docs/engine/pipe_verify.md): xe_pipe.tl's seal hook,
// xe/xe_pv_mem.tl's store side and xe_x3v.tl's late refusal, none of them
// linked here; the glue's switch is off (vgl_verify_want answers 0)
machine XpvArm {
    Off, Armed = 1;
    * -> Off;
    * -> Armed;
}
var xpv_armed: XpvArm;
var xpv_num: u64;
var xpv_ok: u64;
var xpv_rt: [u8; 32];
var xpv_wait: u64;
fn xpv_take() -> u64 {
    xpv_armed = XpvArm.Off;
    xpv_ok = 0;
    return 0;
}
fn xpv_st_defer(num: u64) -> u64 { return 1; }
@span(out32, 32) fn xpv_st_attach(num: u64, out32: u64) -> u64 { return 1; }
fn xpv_st_drop(num: u64) -> u64 { return 0; }
fn x3v_late_refuse(e: u64) -> u64 { return 0; }
fn tcx_bal() -> u64 { return 0; }
// TL_XE_SP (xe_pipe.tl xsp_*): off here
fn xsp_on() -> u64 { return 0; }
fn xsp_refuse(nv: u64) -> u64 { return 0; }
@span(parent, 32, out, 32) fn xsp_propose(parent: u64, view: View, ts_ms: Millis, out: u64, ok: u64, ep: u64, now: u64) -> u64 { return 0; }
machine VgInRun {
    Off, On = 1;
    * -> On;
}
var vg_inrun: VgInRun;
var ep_len: Len;
var sx_hook_epoch: Epoch;
var sx_hook_view: u64;
fn ep_last(e: u64) -> u64 { return 0; }
fn vg_can_log(e: u64, h: u64) -> u64 { return 0; }
fn vg_pace_wait(parent: u64, now: u64) -> u64 { return 0; }
fn spv_drain() -> u64 { return 0; }
var vd_me: u64;
var vg_build_ms: Millis;
var vg_sel_ms: Millis;
@span(d, 32) fn vg_height(d: u64) -> BlockNum { return 0; }
@span(out, 32) fn sx_participant_pk(i: u64, out: u64) -> u64 { return 0; }
fn xfp_summary() -> u64 { return 0; }
fn xn_lreads() -> u64 { return 0; }

// xe_glue.tl xe_warm's buffers: none here
fn xe_mm() -> u64 { return 0; }
fn xe_recm() -> u64 { return 0; }
fn xe_tsm() -> u64 { return 0; }
fn xe_gm() -> u64 { return 0; }
fn xe_kam() -> u64 { return 0; }
fn xe_wsm() -> u64 { return 0; }
fn xe_rtm() -> u64 { return 0; }
fn xe_rt2m() -> u64 { return 0; }
fn xe_bltm() -> u64 { return 0; }
fn xe_sbm() -> u64 { return 0; }
fn xe_shb() -> u64 { return 0; }
fn xi_tabm() -> u64 { return 0; }
fn xi_accm() -> u64 { return 0; }
fn xi_tokm() -> u64 { return 0; }
fn xi_fixm() -> u64 { return 0; }
fn xi_okp(a: u64) -> u64 { return 0; }
fn x3_accm() -> u64 { return 0; }
fn x3_tsm() -> u64 { return 0; }
fn x3_rmm() -> u64 { return 0; }
fn x3_rsm() -> u64 { return 0; }
fn x3_hdm() -> u64 { return 0; }
fn x3_hlm() -> u64 { return 0; }
fn x3_dlm() -> u64 { return 0; }
fn x3_sbm() -> u64 { return 0; }
fn x3_resm() -> u64 { return 0; }
fn x3_tmpm() -> u64 { return 0; }
fn x3_stpb(a: u64) -> u64 { return 0; }
fn x3_stsl(a: u64) -> u64 { return 0; }
fn x3_mkm() -> u64 { return 0; }
fn xpp_init() -> u64 { return 0; }
fn xsv_init() -> u64 { return 0; }
