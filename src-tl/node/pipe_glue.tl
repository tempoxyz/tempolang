// node/val_glue.tl's vgl_vt_node_propose in a PIPE_PROPOSE=1 validator
// (scripts/node-devnet/build-validator.sh links it after node/pipe.tl and the
// store's pipe_st_*.tl in place of node/val_glue_prop.tl): with TL_PIPE=1
// a lone validator proposes through node/pipe.tl's pp_propose, with no
// cadence wait while there is work (vg_block_ms 0 while a block is pending
// or the pool holds entries: the build deadline is the cadence; the node
// input's cadence for an idle pool) and no speculative child (vg_spec 0);
// more than one validator idles the
// pipeline (out of its first version). Our own DKG dealer log in a
// proposal's extra data is carried (pp_xok; node/pipe.tl "Extra data"). Before node_propose's P line, each
// pipelined proposal prints
//   PP <view> <number> piped=<1: executed in an earlier call> pre_ms=<the
//     next block's execution ahead> nt=<its transactions> wait_us=<the wait
//     for this block's root> seal_us=<its real seal> fresh= pre= reexec=
//     drop= idle= local= empty= (pp_n_* totals: idle the calls left to
//     vt_node_propose, empty those of them with nothing to select)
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

@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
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
    // no cadence while there is work (a pending block or a pool with
    // entries): the build deadline is the cadence; an idle pool keeps the
    // node input's cadence, so empty blocks do not follow back to back
    if ppg_have == 0 {
        ppg_have = 1;
        ppg_bms = vg_block_ms;
    }
    vg_spec = 0;
    if vd_n > 1 {
        pp_flush();
        pp_n_idle = wadd(pp_n_idle, 1);
        if pp_xpropose(parent, view, ts_ms, out) != 1 {
            return 0;
        }
        ppc_keep(out);
        return ppc_voted();
    }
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
    vg_block_ms = ppg_bms;
    if mp_live > 0 || pp_tok[0] != 0 {
        vg_block_ms = 0;
    }
    if r != 1 {
        return r;
    }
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
