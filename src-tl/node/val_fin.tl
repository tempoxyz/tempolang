// node_finalized, the F line and the commit it follows (vg_commit), split
// from node/val_glue.tl so node_mc (src-tl/drivers/node_mc.tl, P4) can link
// them without the rest of the validator. scripts/node-devnet/build-validator.sh
// links this right after val_glue.tl with no separator, so for the
// validator it is val_glue.tl's own text (one scope, the same names).

@deterministic;

// The F line's receipt counters (node/voter.tl vt_n_rx, vt_n_rxhit).
var vg_k_rx: [u8; 8] = "rx";
var vg_k_rxhit: [u8; 8] = "rxhit";
// fin_us's parts (us), each set by the last vg_commit: bs_us the block
// store's puts and its bs_durable (one fdatasync), st_us the state commit
// (vt_node_finalized: vt_fin_ovl and the rest) less the RPC store, rpc_us
// the RPC store (node/voter.tl vt_fus_rpc: vt_committed's rpc_after_block
// or xe's xfw_post), keep_us vg_keep_block's and vgc_cert's
var vg_k_fbs: [u8; 8] = "bs_us";
var vg_k_fst: [u8; 8] = "st_us";
var vg_k_frpc: [u8; 8] = "rpc_us";
var vg_k_fkeep: [u8; 8] = "keep_us";
var vg_fus_bs: u64;
var vg_fus_st: u64;
var vg_fus_keep: u64;
var vg_fus_end: u64;               // when the last vg_commit returned (us)

// 1 when digest d's slot failed its verification (an import code below 100).
fn vgc_failed(d: u64) -> u64 {
    let s = vt_find(d);
    if s < VT_N && vt_code[s] != 0 && vt_code[s] < 100 {
        return 1;
    }
    return 0;
}

// The F line's head, "F <view> <digest>" and " *" when we finalized it.
// @after(vt_node_finalized), the commit's core, which vg_commit runs on
// every path (so vg_commit counts as it): every path to the line commits
// first, so nothing the commit prints lands inside it, and the rest of the
// line (n=, fail=, pend) reads the commit's tip (#159: vg_commit ran after
// the line; bugrev/fline_commit_159). Named rather than vg_commit, whose
// spans tl0c infers from its callers (a function an attribute names gets
// none inferred).
@after(vt_node_finalized) @span(digest, 32) fn vg_fline(view: View, digest: u64, mine: u64) -> u64 {
    put('F');
    put(' ');
    put_num(view);
    put(' ');
    vd_puthex(digest, 32);
    if mine == 1 {
        put(' ');
        put('*');
    }
    return 0;
}

// A streamed block open (TL_SVER, node/voter.tl vt_sv_*): the finalization
// waits until it ends (vt_sv_defer), then commits from node_idle
// (node_fin_late) or ahead of the next one, in order.
@budget(stage=finalize, us_tx=1.0, ratchet=4.8, field=F.fin_us, per=F.txs)
@budget(stage=finalize.commit, us_tx=0.5, ratchet=3.0, field=PD.commit_us, per=P.t)
@span(digest, 32, cert, certlen) fn node_finalized(digest: u64, epoch: Epoch, view: View, cert: u64, certlen: u64) -> u64 {
    if vt_sv_defer(digest, epoch, view, cert, certlen) == 1 {
        return 0;
    }
    node_fin_late();
    return node_fin1(digest, epoch, view, cert, certlen);
}

// The finalization that waited for a streamed block (vt_sv_defer), once
// none is open: committed now. 1 when one was.
fn node_fin_late() -> u64 {
    if vt_svf_on == VtSvfOn.Off || vt_sv_live == VtSvLive.On {
        return 0;
    }
    vt_svf_on = VtSvfOn.Off;
    let n = vt_svf_cn;
    if n > VT_SVC {
        return 0;                    // (never: vt_sv_defer keeps at most VT_SVC)
    }
    if vt_svf_cp == VtSvfCp.None {
        // none (node_fin1 and vg_commit read a certificate only past 1 byte)
        node_fin1(bufaddr(vt_svf_d), vt_svf_ep, vt_svf_v, bufaddr(vt_svf_c), 0);
    } else {
        node_fin1(bufaddr(vt_svf_d), vt_svf_ep, vt_svf_v, mem_sl(bufaddr(vt_svf_c), VT_SVC, 0, n), n);
    }
    return 1;
}

@span(digest, 32, cert, certlen) fn node_fin1(digest: u64, epoch: Epoch, view: View, cert: u64, certlen: u64) -> u64 {
    vt_settle(VtSite.Final);          // voter.tl vt_ds
    vg_dl_run();
    vd_fin = wadd(vd_fin, 1);
    if vd_tr != 0 {
        vd_tr_ev('f', view, 0);
    }
    // the blocks it finalizes go to the block store's writer now, so the
    // writer files them while the feed below is read and vg_commit's
    // bs_durable finds them written rather than waiting for them
    vg_store_early(digest);
    mp_poll(sk_now_ms());
    let s = sxv_slot(view);
    let mine = 0;
    if s != SX_W * SX_NI && sv_myfin[s] != 0 {
        mine = 1;
        vd_fin_mine = wadd(vd_fin_mine, 1);
    }
    // committed before the line is printed, so nothing the commit prints
    // lands inside it
    let fu = imp_now_us();
    vg_commit(digest, epoch, view, cert, certlen);
    vgc_cert(digest, cert, certlen);
    // vgc_cert's time: from vg_commit's end (vg_fus_end), so the two calls
    // stay adjacent (bugrev/fline_commit_159 moves them as a pair)
    vg_fus_keep = wadd(vg_fus_keep, wsub(imp_now_us(), vg_fus_end));
    fu = wsub(imp_now_us(), fu);
    // the metrics page (node/val_harness.tl): the height, and whether this
    // validator led the view
    let led = 0;
    if sxv_n[sx_inst] != 0 && sx_leader(view) == sx_me[sx_inst] {
        led = 1;
    }
    vh_fin(vt_tip_num, led);
    if vd_tr != 0 {
        vd_tr_ev('c', view, 0);
    }
    vg_fline(view, digest, mine);
    if vt_have_tip == 1 && mem_eq(bufaddr(vt_tip), digest, 32) == 1 {
        vg_fin_ok = wadd(vg_fin_ok, 1);
        // committed: its certificate to the devp2p peers (tempo/1), as
        // consensus_getFinalization's bytes (without the certificate tag)
        if cert != 0 && certlen > 1 && VoteKind(mem_ld8(cert, certlen, 0)) == VoteKind.Finalize {
            let fcl = certlen - 1;
            dw_fin(mem_sl(cert, certlen, 1, fcl), fcl);
        }
        vg_pfin_on = VgPfin.Off;
        put(' ');
        put('n');
        put('=');
        put_num(vt_tip_num);
        // the commit's time on this thread: the store's finalization of
        // the blocks it covers, the certificate kept
        vg_kv(bufaddr(vg_k_fin), 8, fu);
        vg_kv(bufaddr(vg_k_fbs), 8, vg_fus_bs);
        vg_kv(bufaddr(vg_k_fst), 8, vg_fus_st);
        vg_kv(bufaddr(vg_k_frpc), 8, vt_fus_rpc);
        vg_kv(bufaddr(vg_k_fkeep), 8, vg_fus_keep);
        // finalized blocks executed again for their receipts, and those
        // whose execution's were kept (node/voter.tl vt_fin_ovl)
        vg_kv(bufaddr(vg_k_rx), 8, vt_n_rx);
        vg_kv(bufaddr(vg_k_rxhit), 8, vt_n_rxhit);
    } else if vgc_failed(digest) == 1 {
        vg_fin_bad = wadd(vg_fin_bad, 1);
        put(' ');
        put('f');
        put('a');
        put('i');
        put('l');
        put('=');
        put_num(vt_last_code);
    } else {
        // bytes missing (here or an ancestor): fetch and retry on arrival
        vg_fin_pend = wadd(vg_fin_pend, 1);
        mem_copy(bufaddr(vga_pfin), digest, 32);
        vg_pfin_on = VgPfin.On;
        vg_pfin_epoch = epoch;
        vg_pfin_view = view;
        vg_want_missing(digest, sx_now[0]);
        put(' ');
        put('p');
        put('e');
        put('n');
        put('d');
    }
    vg_wall();
    put(10);
    flush();
    vg_stats(0);
    // what arrived meanwhile, classified now rather than in our next build
    mp_poll(sk_now_ms());
    pr_preclassify(sk_now_ms(), VG_PRECLASS_MS);
    return 0;
}

var vg_cs: [u64; VT_DEPTH];  // the blocks a commit covers: slots, heights
var vg_ch: [u64; VT_DEPTH];

// vt_node_finalized, keeping the extra data of every block it commits and
// appending each one the block store lacks to it, so the store holds every
// committed height and a restart resumes from it (vg_store_replay). The
// blocks below the finalized one are stored without a certificate (the
// resolver adds one when it gets it, or backfills it); the finalized one
// gets the finalization the voter or the catch-up passed with it (checked:
// a channel-1 certificate, tag then body) through the resolver's own path
// (rv_cert), so the store answers Finalized{h} for it at once and a peer
// catching up never waits on a certificate the store could have kept.
// Certificates the commit had but cwv_known did not (kept without one).
var vg_n_cert_unk: u64;

// vg_commit's puts, ahead of it (node_fin1): each block the finalization
// of digest covers above the tip, put in the block store (its writer, when
// forked, files it meanwhile). vg_commit puts them again, a no-op for each
// one stored here (bs_by_height). Nothing is durable until its bs_durable.
fn vg_store_early(digest: u64) -> u64 {
    if vt_have_tip != 1 {
        return 0;
    }
    let s = vt_find(digest);
    if s == VT_NONE {
        return 0;
    }
    let n = vt_path(s);
    if n == VT_NONE || n == VT_DEPTH + VtSt.Invalid {
        return 0;
    }
    let tip0 = vt_tip_num;
    let i = 0;
    while i < n && i < VT_DEPTH fuel VT_DEPTH {
        let c = vt_chain[i];
        if c >= VT_N {
            return 0;
        }
        let h = vt_num[c];
        if h > tip0 {
            let cl = vt_len[c];
            let z = 0;
            if bs_by_height(h) == U64_ALL && bs_put(h, vgc_v32(c), mem_sl(bufaddr(vg_va), 32, 0, z), z, vt_rawb(c, cl), cl) == 1 {
                vg_n_stored = wadd(vg_n_stored, 1);
                rv_bf_stored(h);
            }
        }
        i = i + 1;
    }
    return 0;
}

fn vg_commit(digest: u64, epoch: Epoch, view: View, cert: u64, certlen: u64) -> u64 {
    let n = 0;
    let s = vt_find(digest);
    if s != VT_NONE {
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VtSt.Invalid {
            n = 0;
        }
    }
    let i = 0;
    while i < n && i < VT_DEPTH fuel VT_DEPTH {
        let c = vt_chain[i];
        // no return before vt_node_finalized: every path that returns
        // commits, so vg_commit counts as it (vg_fline's @after)
        if c < VT_N {
            vg_cs[i] = c;
            vg_ch[i] = vt_num[c];
        } else {
            px_exit(70);
        }
        i = i + 1;
    }
    let tip0 = vt_tip_num;
    let t = imp_now_us();
    if n == 1 {
        vpx_want(digest, 0);         // a block committed unverified (node/vpx.tl)
    }
    // the blocks it finalizes above the tip go into the block store first,
    // and the store is durable (one fdatasync for the whole chain) before
    // the state that includes them is committed: vg_fin_state is
    // @after(bs_durable), so a power loss never leaves the state ahead of
    // the store the node serves and restarts from (bugrev/bs_commit_unsynced)
    i = 0;
    while i < n && i < VT_DEPTH fuel VT_DEPTH {
        if vt_have_tip == 1 && vg_ch[i] > tip0 {
            let c = vg_cs[i];
            let cl = vt_len[c];
            let z = 0;
            if bs_by_height(vg_ch[i]) == U64_ALL && bs_put(vg_ch[i], vgc_v32(c), mem_sl(bufaddr(vg_va), 32, 0, z), z, vt_rawb(c, cl), cl) == 1 {
                vg_n_stored = wadd(vg_n_stored, 1);
                rv_bf_stored(vg_ch[i]);
            }
        }
        i = i + 1;
    }
    let dr = bs_durable();
    if sk_bad(dr) {
        vd_die(66);
    }
    vg_fus_bs = wsub(imp_now_us(), t);
    vt_fus_rpc = 0;
    t = imp_now_us();
    vg_fin_state(digest, epoch, view, cert, certlen);
    let su = wsub(imp_now_us(), t);
    vg_fus_st = 0;
    if su > vt_fus_rpc {
        vg_fus_st = su - vt_fus_rpc;
    }
    t = imp_now_us();
    i = 0;
    while i < n && i < VT_DEPTH fuel VT_DEPTH {
        if vt_have_tip == 1 && vg_ch[i] <= vt_tip_num && vg_ch[i] > tip0 {
            let c = vg_cs[i];
            let cl = vt_len[c];
            vg_keep_block(vt_rawb(c, cl), cl, vgc_v32(c));
        }
        i = i + 1;
    }
    vg_fus_end = imp_now_us();
    vg_fus_keep = wsub(vg_fus_end, t);
    return 0;
}

// vg_commit's state commit: only after the block store is durable
// (net/bstore.tl bs_durable), so every block the committed state includes
// is on disk in JOURNAL.blocks first; a commit before it is 132.
@after(bs_durable) @span(digest, 32) fn vg_fin_state(digest: u64, epoch: Epoch, view: View, cert: u64, certlen: u64) -> u64 {
    return vt_node_finalized(digest, epoch, view, cert, certlen);
}

