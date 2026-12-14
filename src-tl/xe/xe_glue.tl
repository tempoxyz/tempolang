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
//     thread, and the part of it sending them: xe/xe_bp_glue.tl xbp_*)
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
var xgg_k34: [u8; 8] = "rrh";
var xgg_k35: [u8; 8] = "rrh_l";
var xgg_k36: [u8; 8] = "rrh_w";
var xgg_kc0: [u8; 8] = "cf_n";
var xgg_kc1: [u8; 8] = "cf_s";
var xgg_kc2: [u8; 8] = "cf_r";
var xgg_kc3: [u8; 8] = "cf_a";
var xgg_ksrw: [u8; 8] = "sr_w";
var xgg_kbh: [u8; 8] = "bh";
var xgg_krq: [u8; 8] = "rrh_q";
var xgg_krc: [u8; 8] = "rrh_c";
var xgg_kr2: [u8; 8] = "rrh_2";
var xg_n_old: u64;
var xgg_k41: [u8; 8] = "sv_us";
var xgg_k42: [u8; 16] = "sv_send_us";


// The speculative child off for good (vg_spec is sticky): only a lone
// validator's xe path turns it off (node/pipe_glue.tl ppg_nospec).
// node/val_glue.tl vg_pace_net: refs in the pipeline's ready queue (with
// xe's intake, admission's: the mempool stays empty when the front workers
// take the mempool file, xe_in.tl xin_mf_take).
@total fn xe_pace_pool() -> u64 {
    return xe_src_ready();
}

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
// txrh_w=<us the last seal waited for its answer>; while TL_XE_SEALH's
// receipts root goes to it, rrh=<blocks whose receipts root it answered>
// rrh_l=<built blocks L rooted itself> rrh_w=<us the last seal waited>.
var xgg_kfull: [u8; 16] = "TL_XE_FULL=";
var xgg_kxe: [u8; 8] = "TL_XE=";
var xgg_full: u64;                  // 0 unread, 1 off, 2 on, 3 on when the queue holds a block
var xgg_bms: u64;                   // the node input's cadence
var xgg_n_full: u64;
var xgg_k18: [u8; 8] = "full";
var xgg_k23: [u8; 8] = "stop";
var xgg_ksr0: [u8; 8] = "spr0";
var xgg_ksw: [u8; 8] = "spw";
var xgg_ksdl: [u8; 8] = "spdl";
var xgg_kshn: [u8; 8] = "sphn";
var xgg_kssk: [u8; 8] = "spsk";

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
    // TL_XE_SP_FILL (xe_pipe.tl): a block held, built after its fill wait
    if skip == 0 && xsp_hold == XspHold.Held && xsp_hn > 0 && xsp_fill_dl() > 0 {
        skip = 1;
        xsp_n_fsk = wadd(xsp_n_fsk, 1);
    }
    if vt_build_ms > 0 && pr_ms > vt_build_ms {
        skip = 0;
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
var xgg_kxsw: [u8; 8] = "xsweep";
var xgg_kxmk: [u8; 8] = "xmark";
var xgg_kxov: [u8; 8] = "xover";
var xgg_kxfn: [u8; 8] = "xfinal";
var xgg_kxff: [u8; 8] = "xffast";
var xgg_kxsx: [u8; 8] = "xswexp";
var xgg_k22: [u8; 8] = "fhx";
var xgg_khx: [u8; 8] = "hxhit";
@pre(n > 1) fn xgg_nospec_multi(n: u64) -> u64 {
    if vg_spec != 0 {
        vg_spec = 0;
        pr_fx_reap(0);
    }
    return 0;
}

// vg_sl_take (node/val_glue.tl): the held block's keep, started by
// ppc_keep_start, finished before the block goes out: 1 kept, 0 not (the
// held block is dropped and the proposal built again).
@span(d, 32) fn vgl_keep_wait(d: u64) -> u64 {
    let k = ppc_keep_wait(d);
    if k != 1 {
        return 0;
    }
    return ppc_voted_w(k);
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

// ---- TL_PIPE_VERIFY: the next view's block built under the verify ----
// docs/engine/pipe_verify.md. Off by default (TL_PIPE_VERIFY=1 turns it on,
// read once; TL_PIPE_VERIFY=2, for tests, under every peer block's verify,
// whoever leads the next view and whatever the cadence: a block held for a
// view this validator does not lead is dropped at the next verification or
// proposal, never proposed for another view or parent; a validator running
// the faulty-leader canary, TL_XE_CANARY=1 in a CANARIES=1 build, never
// builds under a verify, so the faulty block is the one it proposes).
// node/val_glue.tl's node_verify asks vgl_verify_want before it
// verifies a peer's block n of view v: 1 when this validator is the known
// leader of view v + 1 (the early seed elected it), xe proposes on more
// than one validator (xpp_multi_on), the block is not executed yet, no
// epoch boundary or dealer log is near and the cadence allows a build on
// it. node/voter.tl vt_at then leaves n's state root to vgl_verify_root
// (node/import.tl imp_v_post: every other check made, the block left open
// and not marked verified), which
//   1. posts r3's close of n (xpv_st_defer, no wait) and seals n's overlay
//      under its digest (vt_settle), n's verdict pending (vt_pv_on: the
//      voter answers 2 for it, and node/propose.tl pr_at_parent takes it as
//      this build's parent only);
//   2. builds view v + 1's block on n (xg_propose), whose seal first takes
//      n's root and compares it with n's header (xe_pipe.tl xpv_take): an
//      unequal root refuses the seal, so nothing is ever sealed on it;
//   3. gives the verdict: equal, n is verified and the block is held for
//      view v + 1 (vgl_vt_node_propose returns it when the voter asks for
//      that view on n, after n's notarization); unequal, n is invalid
//      (code 27, its overlay dropped, the x3 cache unkept, the XV line).
// A deferral the store refuses roots n at once, as vt_apply would. Each
// call prints
//   PV <view> <number> go=<1: built under the root, 0: rooted at once>
//     ok=<the verdict> nt=<the held block's transactions, 0 none>
//     pre_ms=<its build> wait_us=<n's root's wait at its seal>
//     v_us=<this call> go_n= now_n= built= used= bad= drop= (totals: used
//     the held blocks proposed, drop those dropped for another parent or
//     view)
var xpv_k: [u8; 16] = "TL_PIPE_VERIFY=";
machine XpvOn {
    Unread, Off, On, All;
    Unread -> Off;
    Unread -> On;
    Unread -> All;
}
var xpv_on: XpvOn;                 // TL_PIPE_VERIFY: not read yet, 0, 1, 2 (All: tests)
machine XpvHold {
    None, Held = 1;
    * -> None;
    * -> Held;
}
var xpv_hold: XpvHold;             // Held: a block built in a verification waits for its view
var xpv_hd: [u8; 32];              // its digest
var xpv_hpar: [u8; 32];            // its parent, the verified block
var xpv_hview: View;               // its view
var xpv_lead: [u8; 32];            // the verified block's proposer key, kept across the build
var xpv_n_go: u64;
var xpv_n_now: u64;
var xpv_n_built: u64;
var xpv_n_used: u64;
var xpv_n_bad: u64;
var xpv_n_drop: u64;
var xpv_l_nt: u64;
var xpv_l_pre: u64;
var xpv_m1: [u8; 8] = "go";
var xpv_m2: [u8; 8] = "ok";
var xpv_m3: [u8; 8] = "nt";
var xpv_m4: [u8; 8] = "pre_ms";
var xpv_m5: [u8; 8] = "wait_us";
var xpv_m6: [u8; 8] = "v_us";
var xpv_m7: [u8; 8] = "go_n";
var xpv_m8: [u8; 8] = "now_n";
var xpv_m9: [u8; 8] = "built";
var xpv_m10: [u8; 8] = "used";
var xpv_m11: [u8; 8] = "bad";
var xpv_m12: [u8; 8] = "drop";
var xpv_m13: [u8; 8] = "pv";

// 1 when TL_PIPE_VERIFY is on (1 or 2), else 0.
fn xpv_init() -> u64 {
    if xpv_on == XpvOn.Unread {
        let k = imp_env(bufaddr(xpv_k), 15, 0);
        if k == 1 {
            xpv_on = XpvOn.On;
        } else if k >= 2 {
            xpv_on = XpvOn.All;
        } else {
            xpv_on = XpvOn.Off;
        }
    }
    if xpv_on == XpvOn.On || xpv_on == XpvOn.All {
        return 1;
    }
    return 0;
}

// 1 when view v's leader is known and is this validator (with
// TL_PIPE_VERIFY=2, xpv_on All: always).
@total fn xpv_me_leads(v: u64) -> u64 {
    if xpv_on == XpvOn.All {
        return 1;
    }
    let l = sx_leader(v);
    if l == SX_NOLEADER || l >= SX_NMAX || l != sx_me[sx_inst] {
        return 0;
    }
    return 1;
}

@span(parent, 32, digest, 32) fn vgl_verify_want(parent: u64, digest: u64) -> u64 {
    if xpv_init() == 0 {
        return 0;
    }
    let nv = vd_n;
    if nv <= 1 || vt_self_check != 0 || tcx_bal() != 0 {
        return 0;
    }
    xpp_nv = nv;
    if xpp_multi_on() == 0 || vg_inrun == VgInRun.Off || pr_ready == PrReady.Unset {
        return 0;
    }
    let s = vt_find(digest);
    if s >= VT_N || vt_st[s] != VtSt.Have || ovl_has(digest) == 1 {
        return 0;
    }
    let v = sx_hook_view;
    if v >= U64_ALL - 1 || xpv_me_leads(v + 1) == 0 {
        return 0;
    }
    if ep_len != 0 {
        let ph = vg_height(digest);
        if ph >= U64_ALL - 2 {
            return 0;
        }
        if ph + 2 >= ep_last(sx_hook_epoch) || vg_can_log(sx_hook_epoch, ph + 1) == 1 {
            return 0;
        }
    }
    if xpv_on == XpvOn.On && vg_pace_wait(digest, sk_now_ms()) > 0 {
        return 0;
    }
    return 1;
}

// Block digest's verdict, its state root left posted by its import (r:
// the voter's verdict without it, 1). 1 when its root is its header's.
@span(parent, 32, digest, 32) fn vgl_verify_root(parent: u64, digest: u64, r: u64) -> u64 {
    let t0 = imp_now_us();
    let s = vt_find(digest);
    if r != 1 || s >= VT_N || vt_ds != VtDs.Open || mem_eq(bufaddr(vt_ds_d), digest, 32) == 0 {
        // its root unchecked and the block no longer open: never a vote
        if s < VT_N {
            vt_mark_bad(s);
        }
        xpv_n_bad = wadd(xpv_n_bad, 1);
        return 0;
    }
    let num = vt_num[s];
    let view = sx_hook_view;
    let now = sk_now_ms();
    let ok = 0;
    let go = 1;
    xpv_l_nt = 0;
    xpv_l_pre = 0;
    xpv_wait = 0;
    if xpv_st_defer(num) != 0 {
        go = 0;
    }
    if go == 0 {
        // the root now, the block still open (vt_settle seals it after the vote)
        xpv_n_now = wadd(xpv_n_now, 1);
        if state_root(bufaddr(xpv_rt)) == IfRes.Ok && mem_eq(bufaddr(xpv_rt), bufaddr(imp_v_hroot), 32) == 1 {
            ok = 1;
        } else {
            if vt_ds == VtDs.Open {
                vt_ds = VtDs.None;     // never sealed: the block is not verified
            }
            vt_rewind();
        }
    } else {
        xpv_n_go = wadd(xpv_n_go, 1);
        vt_settle(VtSite.Verify);     // its receipts kept, its overlay sealed under its digest, the state rewound
        if ovl_has(digest) != 1 {
            xpv_st_drop(num);
        } else {
            if xpv_hold == XpvHold.Held {
                // a block an earlier verification held: its chance went with its view
                xpv_hold = XpvHold.None;
                xpv_n_drop = wadd(xpv_n_drop, 1);
            }
            mem_copy(bufaddr(vt_pv_d), digest, 32);
            vt_pv_on = VtPv.On;
            // the next view's build context, as node_propose sets it
            let co = vt_ctx_on;
            let ce = vt_ctx_epoch;
            let cv = vt_ctx_view;
            let cp = vt_ctx_pview;
            mem_copy(bufaddr(xpv_lead), bufaddr(vt_ctx_leader), 32);
            vt_ctx_on = 0;
            vt_extra_n = 0;
            vt_ctx_epoch = sx_hook_epoch;
            vt_ctx_pview = view;
            sx_participant_pk(vd_me, vgc_v32(VT_N + 1));
            vt_build_ms = vg_build_ms;
            vt_sel_ms = vg_sel_ms;
            mp_poll(now);
            spv_drain();
            pr_cls_skip = 0;
            let nv = vd_n;
            if nv > 1 {
                xgg_nospec_multi(nv);
            }
            xgg_full_init();
            xpv_num = num;
            xpv_ok = 0;
            xpv_armed = XpvArm.Armed;  // n's root taken and compared before the seal (xe_pipe.tl xpv_take)
            let tb = imp_now_ms();
            let rb = xg_propose(digest, wadd(view, 1), now, bufaddr(xpv_hd));
            xpv_l_pre = wsub(imp_now_ms(), tb);
            if xpv_armed == XpvArm.Armed {
                // the build stopped before its seal: n's root now
                xpv_take();
            }
            ok = xpv_ok;
            vt_pv_on = VtPv.Off;
            vt_ctx_on = co;
            vt_ctx_epoch = ce;
            vt_ctx_view = cv;
            vt_ctx_pview = cp;
            mem_copy(bufaddr(vt_ctx_leader), bufaddr(xpv_lead), 32);
            if ok == 1 && rb == 1 {
                xpv_hold = XpvHold.Held;
                mem_copy(bufaddr(xpv_hpar), digest, 32);
                xpv_hview = wadd(view, 1);
                xpv_l_nt = xpp_l_n;
                xpv_n_built = wadd(xpv_n_built, 1);
            }
            if ok == 0 {
                ovl_drop(digest);
            }
        }
    }
    if ok == 1 {
        vt_mark_ok(s);
        vt_n_valid = wadd(vt_n_valid, 1);
    } else {
        vt_mark_bad(s);
        vt_code[s] = ImpErr.StateRoot;
        vt_last_code = ImpErr.StateRoot;
        vt_n_invalid = wadd(vt_n_invalid, 1);
        xpv_n_bad = wadd(xpv_n_bad, 1);
        x3v_late_refuse(ImpErr.StateRoot);
    }
    put('P');
    put('V');
    put(' ');
    put_num(view);
    put(' ');
    put_num(num);
    vg_kv(bufaddr(xpv_m1), 8, go);
    vg_kv(bufaddr(xpv_m2), 8, ok);
    vg_kv(bufaddr(xpv_m3), 8, xpv_l_nt);
    vg_kv(bufaddr(xpv_m4), 8, xpv_l_pre);
    vg_kv(bufaddr(xpv_m5), 8, xpv_wait);
    vg_kv(bufaddr(xpv_m6), 8, wsub(imp_now_us(), t0));
    vg_kv(bufaddr(xpv_m7), 8, xpv_n_go);
    vg_kv(bufaddr(xpv_m8), 8, xpv_n_now);
    vg_kv(bufaddr(xpv_m9), 8, xpv_n_built);
    vg_kv(bufaddr(xpv_m10), 8, xpv_n_used);
    vg_kv(bufaddr(xpv_m11), 8, xpv_n_bad);
    vg_kv(bufaddr(xpv_m12), 8, xpv_n_drop);
    put(10);
    return ok;
}

// The block a verification built for parent at view, its digest at out:
// 1, else 0 (none held, or held for another parent or view: dropped, its
// refs back at the next finalization poll as any block that never
// finalizes).
@span(parent, 32, out, 32) fn xpv_take_held(parent: u64, view: View, out: u64) -> u64 {
    if xpv_hold == XpvHold.None {
        return 0;
    }
    xpv_hold = XpvHold.None;
    let s = vt_find(bufaddr(xpv_hd));
    let pok = 0;
    let ps = vt_find(parent);
    if ps < VT_N && vt_st[ps] == VtSt.Valid {
        pok = 1;
    }
    if vt_have_tip == 1 && mem_eq(parent, bufaddr(vt_tip), 32) == 1 {
        pok = 1;
    }
    if view != xpv_hview || mem_eq(parent, bufaddr(xpv_hpar), 32) == 0 || pok == 0 || s >= VT_N || vt_st[s] != VtSt.Valid {
        xpv_n_drop = wadd(xpv_n_drop, 1);
        return 0;
    }
    mem_copy(out, bufaddr(xpv_hd), 32);
    xpv_n_used = wadd(xpv_n_used, 1);
    return 1;
}

// TL_XE_SP (xe_pipe.tl xsp_propose): 1 when the block after this
// proposal's may be built with it: no epoch boundary in its reach (as
// vgl_verify_want's for TL_PIPE_VERIFY's build).
@span(parent, 32) fn xsp_glue_ok(parent: u64) -> u64 {
    if ep_len == 0 {
        return 1;
    }
    let ph = vg_height(parent);
    if ph >= U64_ALL - 4 {
        return 0;
    }
    if wadd(ph, 3) >= ep_last(sx_hook_epoch) || vg_can_log(sx_hook_epoch, wadd(ph, 2)) == 1 {
        return 0;
    }
    return 1;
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
        xsp_refuse(nv);              // TL_XE_SP: single proposer only (xe_pipe.tl)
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
    // TL_PIPE_VERIFY: the block the parent's verification built for this view
    let held = 0;
    if nv > 1 {
        held = xpv_take_held(parent, view, out);
    }
    let r = 1;
    if held == 0 {
        if nv <= 1 && xsp_on() == 1 {
            // TL_XE_SP: the next view's block built while S roots this one (xe_pipe.tl)
            r = xsp_propose(parent, view, ts_ms, out, xsp_glue_ok(parent), sx_hook_epoch, sk_now_ms());
        } else {
            r = xg_propose(parent, view, ts_ms, out);
        }
    }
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
    if xsp_e == XspEnv.On {
        // TL_XE_SP's fill trace (xe_pipe.tl TL_XE_SP_FILL)
        vg_kv(bufaddr(xgg_ksr0), 8, xsp_l_r0);
        vg_kv(bufaddr(xgg_ksw), 8, xsp_l_fw);
        vg_kv(bufaddr(xgg_ksdl), 8, xsp_n_fdl);
        vg_kv(bufaddr(xgg_kshn), 8, xsp_hn);
        vg_kv(bufaddr(xgg_kssk), 8, xsp_n_fsk);
    }
    // TL_XE_TXRH's helper (xe_pipe.tl): blocks it rooted, blocks L rooted
    // with it on, the last seal's wait for it (us); only while it runs
    if xpp_th == XppTh.On || xpp_th == XppTh.Check {
        vg_kv(bufaddr(xgg_k31), 8, xpp_n_th);
        vg_kv(bufaddr(xgg_k32), 8, xpp_n_thl);
        vg_kv(bufaddr(xgg_k33), 8, xpp_l_thw);
    }
    // TL_XE_SEALH's receipts root on it (xe_pipe.tl): the same three
    if xpp_rch == XppTh.On || xpp_rch == XppTh.Check {
        vg_kv(bufaddr(xgg_k34), 8, xpp_n_rch);
        vg_kv(bufaddr(xgg_k35), 8, xpp_n_rchl);
        vg_kv(bufaddr(xgg_k36), 8, xpp_l_rchw);
        vg_kv(bufaddr(xgg_krq), 8, xpp_l_rq);
        vg_kv(bufaddr(xgg_krc), 8, xpp_l_rc);
        vg_kv(bufaddr(xgg_kr2), 8, xpp_l_r2);
    }
    // xe_x3.tl's conflict counter: the proposal's hot transactions, and those whose
    // sender, recipient, either the block before it wrote
    if x3_cf() == 1 {
        vg_kv(bufaddr(xgg_kc0), 8, x3_cf_l[0]);
        vg_kv(bufaddr(xgg_kc1), 8, x3_cf_l[1]);
        vg_kv(bufaddr(xgg_kc2), 8, x3_cf_l[2]);
        vg_kv(bufaddr(xgg_kc3), 8, x3_cf_l[3]);
    }
    // TL_XE_SRD: the last seal's wait for its deferred state root (us)
    if xpp_srd == XppSrd.On {
        vg_kv(bufaddr(xgg_ksrw), 8, xpp_l_srw);
    }
    // TL_XE_BLKH: blocks sealed around the helper's list, once there are some
    if xpp_n_bh != 0 {
        vg_kv(bufaddr(xgg_kbh), 8, xpp_n_bh);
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
    if mh_xon == MhX.On {
        // with xe_in.tl xin_mf_take: refs the sweeps freed (xe_src.tl
        // xe_src_sweep), hashes marked and marks overwritten (pr_held.tl)
        vg_kv(bufaddr(xgg_kxsw), 8, xsv_n_sweep);
        vg_kv(bufaddr(xgg_kxmk), 8, vt_n_mhx_mark);
        vg_kv(bufaddr(xgg_kxov), 8, vt_n_mhx_over);
        vg_kv(bufaddr(xgg_kxfn), 8, vt_n_mhx_fin);
        vg_kv(bufaddr(xgg_kxff), 8, vt_n_mhx_fast);
        vg_kv(bufaddr(xgg_kxsx), 8, xsv_n_swx);
    }
    vg_kv(bufaddr(xgg_k22), 8, xpp_n_fhx);
    if pb_sver != 0 {
        vg_kv(bufaddr(xgg_k41), 8, xbp_us);   // TL_SVER=1: the parts' time on this thread (xe_bp_glue.tl)
        vg_kv(bufaddr(xgg_k42), 16, xbp_fus);
    }
    // finalization's receipts and mempool hashes: blocks executed again,
    // receipts kept, hashes kept (node/voter.tl vt_fin_ovl, mempool.tl mp_hx)
    vg_kv(bufaddr(vg_k_rx), 8, vt_n_rx);
    vg_kv(bufaddr(vg_k_rxhit), 8, vt_n_rxhit);
    vg_kv(bufaddr(xgg_khx), 8, mp_n_hxhit);
    if xpv_on == XpvOn.On || xpv_on == XpvOn.All {
        vg_kv(bufaddr(xpv_m13), 8, held);
    }
    xe_summary();                   // the kernel's counters (src-tl/xe/xe_nb.tl; nothing with TL_XE off)
    x3_summary();                   // TL_XE=3's (src-tl/xe/xe_x3.tl)
    x3v_summary();                  // xe's verify's (src-tl/xe/xe_x3v.tl)
    x3s_summary();                  // the streamed verify's (TL_SVER, xe_x3v.tl)
    xfp_summary();                  // the general segment's footprints (src-tl/xe/xe_fp.tl)
    xn_lreads();                    // store reads on L over disk3 (src-tl/xe/xe_nst_d3.tl)
    put(10);
    // durable before the voter journals its notarize vote for it: a block
    // vg_sl_build holds is kept by the time vg_sl_take gives it out
    // (vgl_keep_wait), its writes meanwhile in the kernel's hands
    let k = 0;
    if vg_sl_async == VgSlAsync.On {
        k = ppc_keep_start(out);
    } else {
        k = xgg_keep(1, out);
    }
    if k == 0 {
        xbp_unsend();               // TL_SVER: its ended stream dropped
    }
    xbp_end = XbpEnd.No;
    return k;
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
    x4k_pre();                       // TL_X3_KW=1: x3_tsm's and x3_mka's mappings made shared first (xe_x4.tl)
    x3_vmap();                       // a peer block's records and raw bytes, shared (xe_x3.tl)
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
    ppcu_init();                    // node/pipe_cand.tl's ring for the asynchronous keep
    return 0;
}
