// node/val_glue.tl's vgl_vt_node_propose in a PIPE_PROPOSE=1 validator
// (scripts/node-devnet/build-validator.sh links it after node/pipe.tl and the
// store's pipe_st_*.tl in place of node/val_glue_prop.tl): with TL_PIPE=1
// a lone validator proposes through node/pipe.tl's pp_propose, on the
// node's cadence (ppg_cadence, below: the next block closes the node
// input's vg_block_ms after the pending one closed, or at once when that
// one stopped at a size or deadline cap) and with no speculative child
// (vg_spec 0); more than one validator idles the
// pipeline (out of its first version) and keeps main's speculative child
// (vg_spec as the node input set it). Our own DKG dealer log in a
// proposal's extra data is carried (pp_xok; node/pipe.tl "Extra data"). Before node_propose's P line, each
// pipelined proposal prints
//   PP <view> <number> piped=<1: executed in an earlier call> pre_ms=<the
//     next block's execution ahead> nt=<its transactions> wait_us=<the wait
//     for this block's root> seal_us=<its real seal> fresh= pre= reexec=
//     drop= idle= local= empty= (pp_n_* totals: idle the calls left to
//     vt_node_propose, empty those of them with nothing to select)
//     full=<1: the next block stopped at a size or deadline cap, so the
//     next call does not wait for the cadence (pp_last_full)>
//     why=<the last call's reason it went the old way, node/pipe.tl
//     PP_W_*: 2 extra data not ours to carry, 6 an empty pool; 0 none>,
//     then this call's time on the
//     thread by stage (us): sel_us= exe_us= (the selections, and the
//     executions with their transactions and receipts roots), dfr_us=
//     psl_us= (the roots deferred, the provisional seals), call_us= (the
//     whole call; wait_us and seal_us are of it), rx= rxhit= (finalized
//     blocks executed again for their receipts, and receipts found kept:
//     node/voter.tl vt_n_rx, vt_n_rxhit), hx= hxhit= (blocks whose hashes
//     the seal kept, finalizations that found them: pp_n_hx, mp_n_hxhit)
// and the P line's pre= is 3 for a block executed in an earlier call (its
// root_us the root wait, seal_us the real seal).
// Every proposal it returns, pipelined or not, is first kept in
// JOURNAL.cand (node/pipe_cand.tl ppc_keep, fdatasync'd: the voter journals
// its notarize vote for it once this returns), and the first call after a
// start restores the blocks kept there above the committed tip (ppc_init),
// so a restart never holds a notarize vote for a block it cannot serve.

@deterministic;

var ppg_have: u64;
var ppg_bms: u64;                  // the node input's cadence (vg_block_ms before the pipeline)
var ppg_k1: [u8; 8] = "piped";
var ppg_k2: [u8; 8] = "pre_ms";
var ppg_k3: [u8; 8] = "nt";
var ppg_k4: [u8; 8] = "wait_us";
var ppg_k5: [u8; 8] = "seal_us";
var ppg_k6: [u8; 8] = "fresh";
var ppg_k7: [u8; 8] = "pre";
var ppg_k8: [u8; 8] = "reexec";
var ppg_k9: [u8; 8] = "drop";
var ppg_k10: [u8; 8] = "idle";
var ppg_k11: [u8; 8] = "local";
var ppg_k12: [u8; 8] = "empty";
var ppg_k13: [u8; 8] = "why";
var ppg_k14: [u8; 8] = "sel_us";
var ppg_k15: [u8; 8] = "exe_us";
var ppg_k16: [u8; 8] = "dfr_us";
var ppg_k17: [u8; 8] = "psl_us";
var ppg_k18: [u8; 8] = "call_us";
var ppg_k19: [u8; 8] = "rx";
var ppg_k20: [u8; 8] = "rxhit";
var ppg_k21: [u8; 8] = "hx";
var ppg_k22: [u8; 8] = "hxhit";
var ppg_k23: [u8; 8] = "full";

// The cadence the next call waits for (vg_block_ms, read by
// node/val_glue.tl vg_pace_wait before node_propose builds): a block
// closes when its selection runs, so under the pipeline the pending block
// (executed ahead in this call) closed in this call, at its header
// timestamp, and the next one closes the node input's cadence (ppg_bms)
// after it, less the lead the plain node takes (the last build's ms, at
// most half the cadence): the same interval as the plain node's between
// a parent and its child. A block every call instead (vg_block_ms 0 while
// the pool had entries) cut one every ~51 ms with ~850 transactions under
// txgen's load, each paying a block's fixed costs: 12,761 tx/s against
// the plain node's 16,795 (docs/REAL_STATE.md, "Pipelined disk3 under
// load"). When the pending block stopped at a size or deadline cap
// (node/pipe.tl pp_pend_full: its selection's cap, a full block or the
// build deadline's cut), the pool already held a block's worth: 0, the
// next call proposes at once (the build bench's whole pool pipelines).
// With no block pending (an idle pool, or one the pipeline left to the
// old path) the cadence after the returned block as before, so empty
// blocks do not follow back to back (d90e57f4). vg_pace_wait waits until
// the parent's timestamp (to, the returned block's: the next call's
// parent) plus vg_block_ms less min(pr_ms, vg_block_ms / 2); the value
// returned makes that the pending block's timestamp (tp) plus the
// cadence less min(pr_ms, cadence / 2).
@span(out, 32) fn ppg_cadence(out: u64) -> u64 {
    let c = ppg_bms;
    if c == 0 || pp_tok[0] == 0 {
        return c;
    }
    if pp_pend_full() == 1 {
        return 0;
    }
    let s = vt_find(out);
    if s >= VT_N {
        return c;
    }
    let to = vt_ms[s];
    let tp = pp_pend_ms();
    if tp <= to {
        return c;
    }
    let l = pr_ms;
    if l > c / 2 {
        l = c / 2;
    }
    // t: the wait's end after to; V with V - min(pr_ms, V / 2) = t
    let t = wsub(wadd(wsub(tp, to), c), l);
    if t <= pr_ms {
        return wadd(t, t);
    }
    return wadd(t, pr_ms);
}

// The speculative child off (node/val_glue.tl vg_spec): only a lone
// validator's pipeline replaces it, n the validator count (vd_n). vg_spec
// is sticky (set once from VG_SPEC or the node input's P line), so turning
// it off in a call that then gave a network of several validators to the
// old path took main's speculative builds (vg_spec_want) from every
// later view; @pre(n <= 1) makes a call outside the lone path error
// 72 (bugrev/pipe_spec_multi).
@pre(n <= 1) fn ppg_nospec(n: u64) -> u64 {
    vg_spec = 0;
    return 0;
}

@budget(stage=glue, us_tx=0.3, ratchet=0.5, field=P.wait_us-PP.call_us, per=P.t)
@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    pp_init();
    // the blocks our journal may have voted for, held again after a restart
    // (node/pipe_cand.tl): the voter asks again, with the parent known
    if ppc_init() == 1 {
        vt_propose_code = PPC_E_RESTORED;
        return 0;
    }
    if ppc_die_h != 0 {
        let ps = vt_find(parent);
        if ps < VT_N && (vt_have_tip == 0 || vt_num[ps] > vt_tip_num) {
            ppc_die(4, vt_num[ps]);
        }
    }
    if pp_on == 0 {
        if pp_xpropose(parent, view, ts_ms, out) != 1 {
            return 0;
        }
        ppc_keep(out);
        return ppc_voted();
    }
    // the node input's cadence, kept for ppg_cadence
    if ppg_have == 0 {
        ppg_have = 1;
        ppg_bms = vg_block_ms;
    }
    vg_block_ms = ppg_bms;
    let nv = vd_n;
    if nv > 1 {
        // TL_PIPE_NET=1: the block a verification built on this parent
        // (vgl_verify_root), its root taken and its header sealed now
        let rn = 0;
        if ppn_on != 0 && pp_tok[0] != 0 {
            pp_xok = 0;
            if vt_extra_n != 0 && vt_extra_n == vd_dlogn && vt_extra == bufaddr(vd_dlog) {
                pp_xok = 1;
            }
            if vt_extra_n == 0 || pp_xok == 1 {
                rn = ppn_propose(parent, view, ts_ms, out);
            }
            pp_xok = 0;
        }
        if rn == 1 {
            pr_pre = 3;
            ppg_pline(view, out, 1);
            ppc_keep(out);
            return ppc_voted();
        }
        pp_flush();
        pp_n_idle = wadd(pp_n_idle, 1);
        if pp_xpropose(parent, view, ts_ms, out) != 1 {
            return 0;
        }
        ppc_keep(out);
        return ppc_voted();
    }
    ppg_nospec(nv);
    // our own DKG dealer log (node/val_glue.tl node_propose, vg_can_log:
    // below the epoch's boundary) changes no execution: the pipeline
    // carries it in the header it seals (node/pipe.tl, "Extra data");
    // an outcome or any other extra data stays the old path
    pp_xok = 0;
    if vt_extra_n != 0 && vt_extra_n == vd_dlogn && vt_extra == bufaddr(vd_dlog) {
        pp_xok = 1;
    }
    let r = pp_propose(parent, view, ts_ms, out);
    pp_xok = 0;
    if r != 1 {
        return r;
    }
    vg_block_ms = ppg_cadence(out);
    if pp_last_piped == 1 {
        pr_pre = 3;
    }
    ppg_pline(view, out, 0);
    // durable before the voter journals its notarize vote for it
    ppc_keep(out);
    return ppc_voted();
}

// The PP line of a pipelined proposal (net 1: TL_PIPE_NET's, a block built
// in the verification of its parent).
@span(out, 32) fn ppg_pline(view: u64, out: u64, net: u64) -> u64 {
    let s = vt_find(out);
    put('P');
    put('P');
    put(' ');
    put_num(view);
    put(' ');
    if s < VT_N {
        put_num(vt_num[s]);
    }
    vg_kv(bufaddr(ppg_k1), 8, pp_last_piped);
    vg_kv(bufaddr(ppg_k2), 8, pp_last_pre_ms);
    vg_kv(bufaddr(ppg_k3), 8, pp_last_nt);
    vg_kv(bufaddr(ppg_k4), 8, pp_last_wait_us);
    vg_kv(bufaddr(ppg_k5), 8, pp_last_seal_us);
    vg_kv(bufaddr(ppg_k6), 8, pp_n_fresh);
    vg_kv(bufaddr(ppg_k7), 8, pp_n_pre);
    vg_kv(bufaddr(ppg_k8), 8, pp_n_reexec);
    vg_kv(bufaddr(ppg_k9), 8, pp_n_drop);
    vg_kv(bufaddr(ppg_k10), 8, pp_n_idle);
    vg_kv(bufaddr(ppg_k11), 8, pp_n_local);
    vg_kv(bufaddr(ppg_k12), 8, pp_n_empty);
    vg_kv(bufaddr(ppg_k23), 8, pp_last_full);
    vg_kv(bufaddr(ppg_k13), 8, pp_why);
    vg_kv(bufaddr(ppg_k14), 8, pp_c_sel);
    vg_kv(bufaddr(ppg_k15), 8, pp_c_exe);
    vg_kv(bufaddr(ppg_k16), 8, pp_c_dfr);
    vg_kv(bufaddr(ppg_k17), 8, pp_c_psl);
    vg_kv(bufaddr(ppg_k18), 8, pp_c_call);
    vg_kv(bufaddr(ppg_k19), 8, vt_n_rx);
    vg_kv(bufaddr(ppg_k20), 8, vt_n_rxhit);
    vg_kv(bufaddr(ppg_k21), 8, pp_n_hx);
    vg_kv(bufaddr(ppg_k22), 8, mp_n_hxhit);
    vg_kv(bufaddr(ppg_k24), 8, net);
    put(10);
    return 0;
}

// ---- TL_PIPE_NET=1: the verifier's root under the next block's execution ----
// node/pipe.tl's networked deferred root. node_verify asks vgl_verify_want
// before it verifies a peer's block: 1 when this validator would build the
// next view's block on it now (it leads that view or its leader is not
// known yet, speculative builds are on and fed, no epoch boundary, its
// dealer log or outcome near, and its builds run on this thread: disk3, or
// r3's roots; TL_PIPE_NET=2 everywhere, for the in-memory tests). The
// voter then leaves the block's state root posted, not compared
// (node/voter.tl vt_vr_want, node/import.tl imp_v_post), and
// vgl_verify_root gives the verdict: with the cadence's build time come
// and the store's deferral taken, the block sealed under its digest, the
// next one executed on it and parked (node/pipe.tl ppn_build), then the
// root taken and compared; else the root now, as vt_apply takes it. Each
// call prints
//   PN <view> <number> go=<1: the root under the next block's execution,
//     0: at once> ok=<the verdict> nt=<the parked block's transactions, 0
//     none> why=<none parked: node/pipe.tl PP_W_*, 6 nothing to select> pre_ms=<its selection and execution> wait_us=<the root's wait
//     after it> v_us=<this call> go_n= now_n= built= used= bad=
//     (node/pipe.tl ppn_n_* totals)
var ppg_k24: [u8; 8] = "net";
var ppg_n1: [u8; 8] = "go";
var ppg_n2: [u8; 8] = "ok";
var ppg_n3: [u8; 8] = "pre_ms";
var ppg_n4: [u8; 8] = "wait_us";
var ppg_n5: [u8; 8] = "v_us";
var ppg_n6: [u8; 8] = "go_n";
var ppg_n7: [u8; 8] = "now_n";
var ppg_n8: [u8; 8] = "built";
var ppg_n9: [u8; 8] = "used";
var ppg_n10: [u8; 8] = "bad";
var ppg_n11: [u8; 8] = "nt";

@span(parent, 32, digest, 32) fn vgl_verify_want(parent: u64, digest: u64) -> u64 {
    pp_init();
    if pp_on == 0 || ppn_on == 0 {
        return 0;
    }
    let s = vt_find(digest);
    if s >= VT_N || vt_st[s] == VtSt.Valid || vtx_ovl_has(digest) == 1 {
        return 0;
    }
    // a block that executes: a parked one's chance went with its view
    pp_flush();
    let nv = vd_n;
    if nv <= 1 || vt_self_check != 0 {
        return 0;
    }
    if ppn_on == 1 && if_par_veto == 0 && if_root_here == 0 {
        return 0;
    }
    if vg_spec == 0 || vg_inrun == 0 || vg_spec_fed() == 0 || pr_ready == 0 {
        return 0;
    }
    let v = sx_hook_view;
    if v >= U64_ALL - 1 {
        return 0;
    }
    if vg_other_leads(v + 1) == 1 {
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
    return 1;
}

// Block digest's verdict, its state root posted and not compared (r: the
// voter's verdict without it, 1). 1 when its root is its header's.
@span(parent, 32, digest, 32) fn vgl_verify_root(parent: u64, digest: u64, r: u64) -> u64 {
    let t0 = imp_now_us();
    vg_vr_built = 0;
    let s = vt_find(digest);
    if r != 1 || s >= VT_N || vt_ds != 1 || mem_eq(bufaddr(vt_ds_d), digest, 32) == 0 {
        // its root unchecked, the block no longer open: never a vote
        if s < VT_N {
            vt_mark_bad(s);
        }
        ppn_n_bad = wadd(ppn_n_bad, 1);
        return 0;
    }
    let num = vt_num[s];
    let view = sx_hook_view;
    let now = sk_now_ms();
    let go = 1;
    if vg_pace_wait(digest, now) > 0 {
        go = 0;
    }
    if go == 1 {
        if pp_st_defer(num) != 0 {
            go = 0;
        }
    }
    let ok = 0;
    ppn_l_nt = 0;
    ppn_l_pre = 0;
    ppn_l_wait = 0;
    pp_why = 0;
    if go == 0 {
        // the root now, the block still open (vt_settle seals it later)
        ppn_n_now = wadd(ppn_n_now, 1);
        if pp_xroot(bufaddr(ppn_rt)) == 0 && ppn_same(bufaddr(imp_v_hroot)) == 1 {
            ok = 1;
        } else {
            vt_ds = 0;
            vt_rewind();
        }
    } else {
        ppn_n_go = wadd(ppn_n_go, 1);
        vt_settle(VtSite.Verify);     // its receipts kept, its overlay sealed under its digest, rewound
        if vtx_ovl_has(digest) != 1 {
            pp_st_drop(num);
        } else {
            // the next view's build context, as node/val_glue.tl vg_spec_run sets it
            let co = vt_ctx_on;
            vt_ctx_on = 0;
            vt_extra_n = 0;
            vt_ctx_epoch = sx_hook_epoch;
            vt_ctx_pview = view;
            sx_participant_pk(vd_me, vgc_v32(VT_N + 1));
            vt_build_ms = vg_build_ms;
            vt_sel_ms = vg_sel_ms;
            mp_poll(now);
            spv_drain();
            ok = ppn_build(num, digest, view, now, bufaddr(imp_v_hroot));
            vt_ctx_on = co;
            vg_vr_built = ppn_built;
            if ok == 0 {
                vtx_ovl_drop(digest);
            }
        }
    }
    if ok == 0 {
        vt_mark_bad(s);
        vt_code[s] = ImpErr.StateRoot;
        vt_last_code = ImpErr.StateRoot;
        vt_n_valid = wsub(vt_n_valid, 1);
        vt_n_invalid = wadd(vt_n_invalid, 1);
    }
    put('P');
    put('N');
    put(' ');
    put_num(view);
    put(' ');
    put_num(num);
    vg_kv(bufaddr(ppg_n1), 8, go);
    vg_kv(bufaddr(ppg_n2), 8, ok);
    vg_kv(bufaddr(ppg_n11), 8, ppn_l_nt);
    vg_kv(bufaddr(ppg_k13), 8, pp_why);
    vg_kv(bufaddr(ppg_n3), 8, ppn_l_pre);
    vg_kv(bufaddr(ppg_n4), 8, ppn_l_wait);
    vg_kv(bufaddr(ppg_n5), 8, wsub(imp_now_us(), t0));
    vg_kv(bufaddr(ppg_n6), 8, ppn_n_go);
    vg_kv(bufaddr(ppg_n7), 8, ppn_n_now);
    vg_kv(bufaddr(ppg_n8), 8, ppn_n_built);
    vg_kv(bufaddr(ppg_n9), 8, ppn_n_used);
    vg_kv(bufaddr(ppg_n10), 8, ppn_n_bad);
    put(10);
    return ok;
}
