// node/val_glue.tl's vgl_vt_node_propose in a PIPE_PROPOSE=1 validator
// (scripts/node-devnet/build-validator.sh links it after node/pipe.tl and the
// store's pipe_st_*.tl in place of node/val_glue_prop.tl): with TL_PIPE=1
// a lone validator proposes through node/pipe.tl's pp_propose, on the
// node's cadence (ppg_cadence, below: the next block closes the node
// input's vg_block_ms after the pending one closed, or at once when that
// one stopped at a size or deadline cap) and with no speculative child
// (vg_spec 0); more than one validator idles this
// pipeline (out of its first version) and keeps main's speculative child
// (vg_spec as the node input set it), which the next view's leader then
// builds on its parent while r3 roots that parent (vgl_verify below,
// "Ahead of the parent's root"). Our own DKG dealer log in a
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

// ---- Ahead of the parent's root, on a network (TL_PIPE=1, vd_n > 1) ----
// With several validators the next view's leader builds its proposal on
// the block it just verified (node/val_glue.tl's speculative build,
// vg_spec_want / vg_spec_run: one thread, between messages), and that
// build used to start only once the verification had rooted the block: r3
// roots it (~77 ms on the multi-region load) while the thread waits. Here
// the root runs under the child's execution instead: vgl_verify, asked to
// verify block N of view v unless another validator is known to lead
// view v + 1, executes N with its state root deferred (node/import.tl
// imp_v_defer: N left open, its header's root kept), posts N's root to the
// store (pp_st_defer: r3 closes N, its workers root it), and when this
// validator is then the known leader of v + 1 (the seed may come while N
// executes) builds the child on N at once (vg_spec_run, the parent root unnamed: imp_v_pdef), then
// takes N's root (pp_st_attach: the child's own root settled it first,
// node/state_disk3_pipe.tl) and checks it against N's header before the
// verdict goes back to the voter, so no vote rests on an unchecked root.
// N's notarize vote leaves after the child's build instead of before it
// (the leader's own vote; the quorum is the others'). A root that does not
// match, or a deferral the store lost, verifies N again by executing it
// with its root (ppg_va_again), whose verdict stands; the child is dropped
// then. Anything else (a refused deferral, the pace or an epoch's
// boundary declining the build) roots N right away, as before.
// TL_PIPE_AHEAD=0 turns it off (vgl_verify is then vt_node_verify);
// TL_PIPE_AHEAD=2, a test mode (tests/node/tlnet/pipe_spec.sh, where on
// loopback a block arrives before its view's seed and before its child's
// cadence), builds ahead also while the next leader is unknown and does
// not wait for the child's cadence (vg_pace_wait).
// The proposal of a block built this way is pre=4 on its P line, after
//   PP <view> <number> ahead=1 va=<roots deferred> built=<children
//     built on a deferred root> used=<of them proposed> none=<deferred,
//     no child built> again=<verified again> bad=<roots that differed>
//     lead=<rooted at once: the next leader not known to be this
//     validator> pace=<rooted at once: the child not due yet, vg_pace_wait>
//     vx_us=<N's execution, deferred> bx_us=<the child's build> wait_us=<the
//     wait for N's root after it> idle=<pp_n_idle>
// and disk3 prints a PD line at each attach.
var ppg_k_ah: [u8; 16] = "TL_PIPE_AHEAD=";
var ppg_ah: u64;                   // 1 + TL_PIPE_AHEAD (0: not read)
var ppg_va_n: u64;
var ppg_va_built: u64;
var ppg_va_used: u64;
var ppg_va_none: u64;
var ppg_va_again: u64;
var ppg_va_bad: u64;
var ppg_va_lead: u64;              // rooted at once: the next view's leader not known to be this one
var ppg_va_pace: u64;              // rooted at once: the child not due yet (vg_pace_wait)
var ppg_va_xus: u64;
var ppg_va_bus: u64;
var ppg_va_wus: u64;
var ppg_va_dig: [u8; 32];          // the last child built ahead (proposed: pre=4)
var ppg_va_have: u64;
var ppg_va_root: [u8; 32];
var ppg_ka1: [u8; 8] = "ahead";
var ppg_ka2: [u8; 8] = "va";
var ppg_ka3: [u8; 8] = "built";
var ppg_ka4: [u8; 8] = "used";
var ppg_ka5: [u8; 8] = "none";
var ppg_ka6: [u8; 8] = "again";
var ppg_ka7: [u8; 8] = "bad";
var ppg_ka8: [u8; 8] = "vx_us";
var ppg_ka9: [u8; 8] = "bx_us";
var ppg_ka10: [u8; 8] = "wait_us";
var ppg_ka11: [u8; 8] = "idle";
var ppg_ka12: [u8; 8] = "lead";
var ppg_ka13: [u8; 8] = "pace";

// 1 when block view's verification may defer its root: the pipeline on,
// several validators, the speculative build on and made on the thread
// (vg_spec 1, or 2 where pr_fork builds on the thread: disk3) and fed, and
// no other validator known to lead the next view.
fn ppg_ahead_ok(view: u64) -> u64 {
    if ppg_ah == 0 {
        ppg_ah = wadd(imp_env(bufaddr(ppg_k_ah), 14, 1), 1);
    }
    if pp_on == 0 || ppg_ah < 2 || vd_n <= 1 || vg_spec == 0 || vg_inrun == 0 || pr_ready == 0 {
        return 0;
    }
    // vg_spec 2 forks the child (pr_fork) unless the store vetoes forked
    // work (disk3: if_par_veto) or there is no mapping: then it builds on
    // the thread too, as here; a forked child keeps its own way
    if vg_spec == 2 && pr_fx != 0 && if_par_veto == 0 && if_root_here == 0 {
        return 0;
    }
    if ovl_on() == 0 || vt_have_tip == 0 || vg_spec_fed() == 0 || view == U64_ALL {
        return 0;
    }
    // another validator known to lead the next view: no child to build
    if vg_other_leads(wadd(view, 1)) == 1 {
        return 0;
    }
    return 1;
}

// 1 when this validator is the known leader of the view after view (asked
// again once the block executed: the seed may have come meanwhile).
@total fn ppg_leads_next(view: u64) -> u64 {
    let l = sx_leader(wadd(view, 1));
    if l == SX_NOLEADER && ppg_ah == 3 {
        return 1;                    // TL_PIPE_AHEAD=2: an unknown leader may be this one
    }
    if l == SX_NOLEADER || l != sx_me[sx_inst] {
        return 0;
    }
    return 1;
}

// The child's cadence (vg_pace_wait), not waited for with TL_PIPE_AHEAD=2.
@span(par, 32) fn ppg_pace(par: u64) -> u64 {
    if ppg_ah == 3 {
        return 0;
    }
    return vg_pace_wait(par, sk_now_ms());
}

// vg_spec_run's build on the thread (ppg_ahead_ok), without its forked
// child (pr_fork: the child's shared region is an allocation the voter's
// handlers that reach vgl_verify may not make; ppg_ahead_ok leaves those
// builds to vg_spec_run).
fn ppg_spec_run() -> u64 {
    vg_sp_pend = 0;
    if pr_ready == 0 {
        return 0;
    }
    if vg_other_leads(vg_sp_view) == 1 {
        vg_n_sp_skip = wadd(vg_n_sp_skip, 1);
        return 0;
    }
    let par = bufaddr(vg_sp_par);
    if ppg_pace(par) > 0 {
        vg_sp_pend = 1;              // not before the cadence's build time
        return 0;
    }
    if ep_len != 0 {
        let ph = vg_height(par);
        if ph >= U64_ALL - 2 || ph + 2 >= ep_last(vg_sp_epoch) || vg_can_log(vg_sp_epoch, ph + 1) == 1 {
            return 0;
        }
    }
    vt_extra_n = 0;
    vt_ctx_epoch = vg_sp_epoch;
    vt_ctx_pview = vg_sp_pview;
    sx_participant_pk(vd_me, vgc_v32(VT_N + 1));
    vt_build_ms = vg_build_ms;
    vt_sel_ms = vg_sel_ms;
    let now = sk_now_ms();
    mp_poll(now);
    return pr_sp_build(par, vg_sp_view, now);
}

// Block digest (slot s) verified again by executing it with its root (the
// deferred one lost or differing): its overlay dropped first, so the path
// executes it. 1 valid, 0 invalid (marked), 2 pending.
@span(digest, 32) fn ppg_va_redo(digest: u64) -> u64 {
    ppg_va_again = wadd(ppg_va_again, 1);
    vt_settle(VtSite.Nverify);
    ovl_drop(digest);
    let s = vt_find(digest);
    if s >= VT_N {
        return 2;
    }
    let n = vt_path(s);
    if n == VT_NONE || n == VT_DEPTH + VtSt.Invalid {
        return 2;
    }
    let e = vt_at(n, 0, 0);
    vt_rewind_rec();
    vt_last_code = e;
    let v = vt_verdict(e);
    if v == 0 {
        s = vt_find(digest);
        if s < VT_N {
            vt_mark_bad(s);
        }
    }
    return v;
}

@span(parent, 32, digest, 32) fn vgl_verify(parent: u64, digest: u64, view: u64) -> u64 {
    pp_init();
    if ppg_ahead_ok(view) == 0 {
        return vt_node_verify(parent, digest);
    }
    let t0 = imp_now_us();
    imp_v_defer = 1;
    imp_v_dfr = 0;
    let r = vt_node_verify(parent, digest);
    imp_v_defer = 0;
    let dn = imp_v_dfr;
    imp_v_dfr = 0;
    if dn == 0 {
        return r;                    // rooted as before (or not executed here)
    }
    let num = dn - 1;
    let t1 = imp_now_us();
    ppg_va_xus = wsub(t1, t0);
    // N is open (its seal after the vote, voter.tl vt_ds). No child to build
    // now (another or no known leader of the next view, or the child not due
    // yet): N's root at once, on the open block, as the import would
    let why = 0;
    if r != 1 || vt_ds != 1 {
        why = 3;
    } else if ppg_leads_next(view) == 0 {
        why = 1;
    } else if ppg_pace(digest) > 0 {
        why = 2;
    }
    let dfr = 1;
    if why == 0 {
        dfr = pp_st_defer(num);      // r3 closes N, its workers root it
    }
    if dfr != 0 {
        if why == 1 {
            ppg_va_lead = wadd(ppg_va_lead, 1);
        } else if why == 2 {
            ppg_va_pace = wadd(ppg_va_pace, 1);
        }
        if why != 3 && pp_xroot(bufaddr(ppg_va_root)) == 0 && mem_eq(bufaddr(ppg_va_root), bufaddr(imp_v_hroot), 32) == 1 {
            return r;
        }
        return ppg_va_redo(digest);
    }
    ppg_va_n = wadd(ppg_va_n, 1);
    // the child on N while r3's workers root N
    let had = pr_sp_ok;
    imp_v_pdef = 1;
    vg_spec_want(digest, view);
    if vg_sp_pend == 1 {
        ppg_spec_run();
    }
    imp_v_pdef = 0;
    let built = 0;
    if pr_sp_ok == 1 && mem_eq(bufaddr(pr_sp_par), digest, 32) == 1 && (had == 0 || ppg_va_have == 0 || mem_eq(bufaddr(pr_sp_dig), bufaddr(ppg_va_dig), 32) == 0) {
        built = 1;
    }
    let t2 = imp_now_us();
    ppg_va_bus = wsub(t2, t1);
    // N sealed when the build did not seal it, then its root
    vt_settle(VtSite.Nverify);
    let e = pp_st_attach(num, bufaddr(ppg_va_root));
    ppg_va_wus = wsub(imp_now_us(), t2);
    if e == 0 && mem_eq(bufaddr(ppg_va_root), bufaddr(imp_v_hroot), 32) == 1 {
        if built == 1 {
            ppg_va_built = wadd(ppg_va_built, 1);
            mem_copy(bufaddr(ppg_va_dig), bufaddr(pr_sp_dig), 32);
            ppg_va_have = 1;
        } else {
            ppg_va_none = wadd(ppg_va_none, 1);
        }
        return 1;
    }
    // lost or different: the child is dropped, N verified again
    if e == 0 {
        ppg_va_bad = wadd(ppg_va_bad, 1);
    } else {
        pp_st_drop(num);
    }
    if built == 1 {
        pr_sp_ok = 0;
        ovl_drop(bufaddr(pr_sp_dig));
    }
    return ppg_va_redo(digest);
}

// The PP line of a proposal built ahead (vgl_verify), on a network.
@span(out, 32) fn ppg_va_line(view: u64, out: u64) -> u64 {
    if ppg_va_have == 0 || mem_eq(out, bufaddr(ppg_va_dig), 32) == 0 {
        return 0;
    }
    ppg_va_have = 0;
    ppg_va_used = wadd(ppg_va_used, 1);
    pr_pre = 4;
    let s = vt_find(out);
    put('P');
    put('P');
    put(' ');
    put_num(view);
    put(' ');
    if s < VT_N {
        put_num(vt_num[s]);
    }
    vg_kv(bufaddr(ppg_ka1), 8, 1);
    vg_kv(bufaddr(ppg_ka2), 8, ppg_va_n);
    vg_kv(bufaddr(ppg_ka3), 8, ppg_va_built);
    vg_kv(bufaddr(ppg_ka4), 8, ppg_va_used);
    vg_kv(bufaddr(ppg_ka5), 8, ppg_va_none);
    vg_kv(bufaddr(ppg_ka6), 8, ppg_va_again);
    vg_kv(bufaddr(ppg_ka7), 8, ppg_va_bad);
    vg_kv(bufaddr(ppg_ka12), 8, ppg_va_lead);
    vg_kv(bufaddr(ppg_ka13), 8, ppg_va_pace);
    vg_kv(bufaddr(ppg_ka8), 8, ppg_va_xus);
    vg_kv(bufaddr(ppg_ka9), 8, ppg_va_bus);
    vg_kv(bufaddr(ppg_ka10), 8, ppg_va_wus);
    vg_kv(bufaddr(ppg_ka11), 8, pp_n_idle);
    put(10);
    return 1;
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
        pp_flush();
        pp_n_idle = wadd(pp_n_idle, 1);
        if pp_xpropose(parent, view, ts_ms, out) != 1 {
            return 0;
        }
        // built ahead of its parent's root (vgl_verify): the PP line
        ppg_va_line(view, out);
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
    put(10);
    // durable before the voter journals its notarize vote for it
    ppc_keep(out);
    return ppc_voted();
}
