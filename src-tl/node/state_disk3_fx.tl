// state_disk3_fx.tl: STATE_FILES=disk3's speculative build child, the
// validator's side (prefix d3k_; node/propose.tl pr_fork, pr_fx_*). Linked
// by the validator builds (scripts/node-devnet/build-validator.sh,
// scripts/node-build/build.sh) in place of node/state_disk3_fxs.tl, the
// stubs the store-only disk3 builds link (sources.sh's disk3 list).
//
// On full state pr_fork's child builds with pr_propose on its copy-on-write
// copy of the state and hands back the block, its receipts and its
// overlay's write set. On disk3 the record table has one writer and roots
// come from r3, which only the validator feeds, so the child here is
// node/state_disk3_kid.tl's forked build child:
//
//   fork    ovl_kid_fork(P): the validator positioned at P (ovl_open, no
//           block), d3c_arm(P) (the child's reader slot, the path's writes
//           as its base), the fork, d3c_claim in the child, d3c_park in
//           the validator. A refused arm builds in this process as before
//           (pr_fork's pr_sp_build); without TL_D3_FX=1 (the default) every arm is refused.
//   child   ovl_kid_child: pr_begin's selection (pr_at_parent positions
//           without moving the table: ovl_kid_at, the parent record only),
//           executed with the state root deferred (node/import.tl
//           imp_b_defer, as node/pipe.tl pp_xbuild: receipts staged in
//           imp_rq, their root and bloom and the transactions root
//           computed here, BLOCKHASH(P) the real hash; an empty selection
//           builds an empty block, as pr_propose does), the block's bytes
//           with a zero state root, its receipts (vt_rx_put, keyed by the
//           provisional digest) and its write set (ovl_dump) into
//           pr_fx's mapping; then the state word and exit, as pr_fx_child.
//           It never roots, never opens or moves an overlay, never writes
//           the table or r3's rings (d3c_claim's rules).
//   take    ovl_kid_take, from pr_fx_take once the child finished: on P, a
//           block opened, the write set loaded (ovl_load: through the
//           table's write calls, streamed into r3), its state root from r3,
//           written into the header (the same 32 bytes: the RLP lengths do
//           not change), the real digest, the block kept verified with its
//           overlay sealed under it. pr_fx_take then keeps its receipts.
//   gone    ovl_kid_gone, from pr_fx_reap: the child reads no more (it
//           published its state word, or was killed and reaped):
//           d3c_reaped frees its reader slot for the next arm.
//
// The proposed block is the one the take sealed: its state root is r3's
// over P's state and the child's writes, as an inline build's; a child
// whose path a commit left is refused (ovl_load, d3c_ws_ok) and the block
// is built in this process.

var d3k_on: u64;                   // 0: unread, 1 on (TL_D3_FX=1), 2 off (the default)
var d3k_kon: [u8; 16] = "TL_D3_FX=";
var d3k_real: [u8; 32];            // the child's imp_b_preal: its parent's (real) digest
var d3k_sr: [u8; 32];              // the take's state root
var d3k_n_fork: u64;               // children forked
var d3k_n_ref: u64;                // arms refused (built in this process)
var d3k_n_take: u64;               // write sets loaded and sealed
var d3k_n_tfail: u64;              // takes that failed (load, root or header)
var d3k_n_early: u64;              // of the taken, loaded from node_idle (ovl_kid_early)
// sums over the taken children: their base preload us (d3c_claim) and build
// ms; the validator's fork us (ovl_open,
// the arm and the fork) and take us (load, root, seal)
var d3k_s_pre: u64;
var d3k_s_bms: u64;
var d3k_s_fork: u64;
var d3k_s_take: u64;
// and the children's own reads (node/state_disk3_rd.tl d3r_stat: reads,
// store reads, the epoch cache's answers), minor faults since the fork
// (val_glue vg_minflt), claim us (d3c_stat 16) and transactions
var d3k_s_tx: u64;
var d3k_s_rd: u64;
var d3k_s_ms: u64;
var d3k_s_ch: u64;
var d3k_s_flt: u64;
var d3k_s_clm: u64;

fn d3k_enabled() -> u64 {
    if d3k_on == 0 {
        d3k_on = 1;
        if d3_env_num(bufaddr(d3k_kon), 9, 0, 0) == 0 {
            d3k_on = 2;
        }
    }
    if d3k_on == 1 {
        return 1;
    }
    return 0;
}

// The build child on block d32 (P): forked with its reader slot armed at
// P. The child's 0 (claimed), the validator's pid, or 2^64 - 1 when no
// child was made (refused or the fork failed: the build runs here).
fn ovl_kid_fork(d32: u64) -> u64 {
    let t0 = r3s_now();
    if d3k_enabled() == 0 || ovl_open(d32) != IfRes.Ok {
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 18446744073709551615;
    }
    let a = d3c_arm(d32);
    if a == 0 {
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 18446744073709551615;
    }
    flush();
    let pid = nd_fork();
    if pid == 0 {
        d3c_claim(a);
        return 0;
    }
    if pid >= 18446744073709547520 {
        d3c_unarm(a);
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 18446744073709551615;
    }
    d3c_park(a, pid);
    d3k_n_fork = wadd(d3k_n_fork, 1);
    d3k_s_fork = wadd(d3k_s_fork, wsub(r3s_now(), t0) / 1000);
    return pid;
}

// The child reads no more: its slot freed (nothing when none is parked).
fn ovl_kid_gone() -> u64 {
    return d3c_reaped();
}

// In the child: the state stands at P (d3c_claim's base) and stays there;
// the parent record of the path's last block (vt_chain[n - 1], or the tip)
// without moving anything (node/voter.tl vt_at's positioning, which opens
// overlays, is the validator's). The child's open block, if any, ends (a
// forked reader's abort keeps its base).
fn ovl_kid_at(n: u64) -> u64 {
    state_abort();
    return vt_parent_at(n);
}

// node/propose.tl's build session through the child's steps (pr_begin's
// selection, executed with its root deferred: pr_end's seal is the take's).
session Build {
    -> Selected by d3k_begin;
    Selected -> by d3k_build;
}

// The child's selection on P (pr_begin; pr_at_parent positions through
// ovl_kid_at): BLOCKHASH(P) is the real hash (imp_b_preal).
@span(parent, 32) fn d3k_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    mem_copy(bufaddr(d3k_real), parent, 32);
    imp_b_preal = bufaddr(d3k_real);
    return pr_begin(parent, view, ts_ms);
}

// The child's build of selection b (pr_fx_child's, disk3), as node/pipe.tl
// pp_xbuild runs it: executed with no state root (imp_b_defer), then its
// transactions root (pr_root), receipts root and bloom (imp_rq_roots); the
// block with a zero state root, its receipts and its write set into pr_fx's
// mapping at pr_fx_child's offsets. 1 when written, else 0.
@after(pr_fee_own) @grant(decode) fn d3k_build(b: Selected, view: View) -> u64 {
    let h = pr_fxm();
    if imp_rq_buf == 0 {
        imp_rq_buf = nd_mmap(IMP_RQ_CAP);
    }
    let ts = pr_b_ts;
    imp_b_defer = 1;
    let e = pr_build(ts, view);
    imp_b_defer = 0;
    if e != 0 || pr_skipped > 0 {
        return 0;
    }
    if pr_root(ts, view) != 0 || imp_rq_roots(imp_rq_buf, imp_rq_cnt, bufaddr(pr_rr), bufaddr(pr_bl)) != 0 {
        return 0;
    }
    hd_zero(bufaddr(pr_sr), 32);
    // the build's work per transaction, kept as pr_end (and node/pipe.tl
    // pp_xbuild) keeps it: the validator takes it back (pr_fx_est, header
    // 192..208), so the next selection's cap (pr_selcap) fits the deadline
    // rather than staying PR_COLD
    let ms = wsub(imp_now_ms(), pr_t0);
    let nsel = pr_nsel;
    if nsel > 0 {
        if nsel >= PR_EST_MIN || (pr_selcap > 0 && pr_selcap < PR_COLD && nsel * 8 >= pr_selcap * 7) {
            let xs = wmul(pr_ms_exec, 1000000) / nsel;
            let zs = 0;
            if ms > wadd(pr_ms_sel, pr_ms_exec) {
                zs = wmul(wsub(ms, wadd(pr_ms_sel, pr_ms_exec)), 1000000) / nsel;
            }
            if pr_xns == 0 {
                pr_xns = xs;
                pr_zns = zs;
            } else {
                pr_xns = wadd(wmul(pr_xns, 3), xs) / 4;
                pr_zns = wadd(wmul(pr_zns, 3), zs) / 4;
            }
        }
    }
    pr_gas = imp_b_gas;
    let len = pr_block(ts, view, bufaddr(pr_sr), bufaddr(pr_txroot), bufaddr(pr_rr), bufaddr(pr_bl), pr_gas);
    if len == 0 || len > PR_FX_RAW || len > PR_CAP {
        return 0;
    }
    let pb = mem_sl(pr_bufm(), PR_CAP, 0, len);
    let dl = dec_lazy;
    dec_lazy = 1;
    let de = vt_decode(pb, len);
    dec_lazy = dl;
    if de != 0 {
        return 0;
    }
    let hdr = fld(0, 0);
    let num = imp_u(hdr, I_NUMBER);
    let ms = imp_ms(hdr);
    mem_copy(h + 136, bufaddr(imp_hash), 32);      // the provisional digest (zero state root): its receipts' key
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    let w = ovl_dump(0, mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, cap), cap);
    if w > cap {
        return 0;
    }
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), pb, len);
    store64(h + 16, len);
    store64(h + 24, w);
    store64(h + 320, num);
    store64(h + 328, ms);
    pr_ms = wsub(imp_now_ms(), pr_t0);
    store64(h + 64, pr_ms);
    store64(h + 72, pr_ms_sel);
    store64(h + 80, pr_ms_exec);
    store64(h + 88, pr_nsel);
    store64(h + 96, pr_selcap);
    store64(h + 168, 0);
    store64(h + 176, 0);
    store64(h + 184, 0);
    store64(h + 344, 0);                           // no TL_PAR workers here
    store64(h + 352, 0);
    store64(h + 360, 0);
    store64(h + 192, pr_xns);
    store64(h + 200, pr_zns);
    store64(h + 208, pr_mns);
    let g = 0;
    while g < PR_G_N fuel PR_G_N {
        mem_st64(h, PR_FX_SZ / 8, PR_FX_STG / 8 + g, pr_stg[g]);
        g = g + 1;
    }
    // its base preload (d3c_claim), for the validator's counters (440:
    // past pr_fx_child's header words)
    store64(h + 440, d3c_stat(9) / 1000);
    // its reads and faults (448..488), for the reader-side numbers
    store64(h + 448, pr_nsel);
    store64(h + 456, d3r_stat(0));
    store64(h + 464, d3r_stat(1));
    store64(h + 472, d3r_stat(5));
    store64(h + 480, vg_minflt());
    store64(h + 488, d3c_stat(16) / 1000);
    // its receipts (the build's, staged by imp_execute) after the write set,
    // and their end (pr_fx_ee: the next child pre-faults that much)
    let e = (w + 7) / 8 * 8;
    if vt_rx_save(h + 136, 3) == 1 && vt_rx_put(h + 136, h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW + e, PR_FX_RX) == 1 {
        e = wadd(e, wadd(24, wadd(wmul(imp_kept_n, 64), imp_kept_used)));
    }
    store64(h + 432, e);
    return 1;
}

// The child (pr_fx_child's tail on disk3; hh is pr_fx): builds, writes its
// state word (2 built, 3 failed) and exits as pr_fx_child does (exit(2),
// its inherited output buffer not flushed).
@span(parent, 32) fn ovl_kid_child(hh: u64, parent: u64, view: View, ts_ms: Millis) -> u64 {
    let h = pr_fxm();
    let st = 3;
    let b = d3k_begin(parent, view, ts_ms);
    if b == 0 {
        store64(h + 8, st);
        syscall6(60, 0, 0, 0, 0, 0, 0);
        return 0;
    }
    if d3k_build(b, view) == 1 {
        st = 2;
    }
    store64(h + 8, st);
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// The finished child's block (pr_fx's mapping; hh is pr_fx) on parent: its
// write set loaded on parent and rooted by r3, its header given that root
// (the same 32 bytes: the RLP lengths do not change), kept verified with
// its overlay sealed; its real digest at h + 136. 1 when sealed, else 0
// with the open block aborted (pr_fx_take counts it lost and the proposal
// builds in this process).
@grant(decode) @span(parent, 32) fn ovl_kid_take(hh: u64, parent: u64) -> u64 {
    let t0 = imp_now_us();
    let h = pr_fxm();
    let len = load64(h + 16);
    let wn = load64(h + 24);
    let num = load64(h + 320);
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    if len < 32 || len > PR_FX_RAW || len > PR_CAP || wn > cap {
        d3k_n_tfail = wadd(d3k_n_tfail, 1);
        return 0;
    }
    pr_init();
    state_abort();
    let ok = 0;
    if ovl_open(parent) == IfRes.Ok && bk_state_begin_block(num, 0) == IfRes.Ok && ovl_load(mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, wn), wn) == IfRes.Ok && state_root(bufaddr(d3k_sr)) == IfRes.Ok {
        let pb = mem_sl(pr_bufm(), PR_CAP, 0, len);
        mem_copy(pb, mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), len);
        let dl = dec_lazy;
        dec_lazy = 1;
        if vt_decode(pb, len) == 0 {
            let hdr = fld(0, 0);
            let sp = vtx_po(fld(imp_inner(hdr), I_STATE_ROOT));
            if sp >= pb && wsub(sp, pb) <= wsub(len, 32) && imp_u(hdr, I_NUMBER) == num {
                mem_copy(mem_sl(pb, len, wsub(sp, pb), 32), bufaddr(d3k_sr), 32);
                if vt_decode(pb, len) == 0 && imp_header_alone(fld(0, 0)) == 0 && vt_find(bufaddr(imp_hash)) >= VT_N {
                    let hd = fld(0, 0);
                    let gl = imp_u(hd, I_GAS_LIMIT);
                    let gu = imp_u(hd, I_GAS_USED);
                    let bf = imp_u(hd, I_BASE_FEE);
                    mem_copy(h + 136, bufaddr(imp_hash), 32);
                    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), pb, len);
                    vt_node_keep(h + 136, h + PR_FX_HDR, len, num, load64(h + 328), parent);
                    let s = vt_find(h + 136);
                    if s < VT_N && mem_eq(bufaddr(vt_par) + s * 32, parent, 32) == 1 && ovl_seal(h + 136) == IfRes.Ok {
                        // its parent record from the header just decoded, as
                        // pr_seal keeps one: its finalization decodes nothing
                        vt_ad_built(h + 136, bufaddr(d3k_sr), num, load64(h + 328), gl, gu, bf);
                        vt_mark_ok(s);
                        vt_code[s] = 0;
                        vt_n_self = wadd(vt_n_self, 1);
                        ok = 1;
                    }
                }
            }
        }
        dec_lazy = dl;
    }
    vt_rewind();
    if ok == 0 {
        d3k_n_tfail = wadd(d3k_n_tfail, 1);
        return 0;
    }
    d3k_n_take = wadd(d3k_n_take, 1);
    pr_fx_eb = len;
    pr_fx_ee = load64(h + 432);
    if pr_fx_ee > PR_FX_SZ - PR_FX_HDR - PR_FX_RAW { pr_fx_ee = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW; }
    d3k_s_pre = wadd(d3k_s_pre, load64(h + 440));
    d3k_s_bms = wadd(d3k_s_bms, load64(h + 64));
    d3k_s_take = wadd(d3k_s_take, wsub(imp_now_us(), t0));
    d3k_s_tx = wadd(d3k_s_tx, load64(h + 448));
    d3k_s_rd = wadd(d3k_s_rd, load64(h + 456));
    d3k_s_ms = wadd(d3k_s_ms, load64(h + 464));
    d3k_s_ch = wadd(d3k_s_ch, load64(h + 472));
    d3k_s_flt = wadd(d3k_s_flt, load64(h + 480));
    d3k_s_clm = wadd(d3k_s_clm, load64(h + 488));
    return 1;
}

// The finished child's block loaded as soon as the validator is idle
// (val_glue node_idle), not on the proposal's path: pr_fx_take's work after
// its wait (the child reaped, ovl_kid_take, its receipts kept), the block
// then named as pr_sp_build names one (pr_sp_*), so vt_node_propose takes it
// as a speculative block for exactly that parent, view and context. 1 when
// loaded, else 0 (nothing finished, or the take failed: counted lost).
fn ovl_kid_early() -> u64 {
    if if_par_veto == 0 || pr_fx == 0 || pr_fx_pid[0] == 0 {
        return 0;
    }
    let h = pr_fxm();
    if load64(h) != pr_fx_gen || load64(h + 8) != 2 {
        return 0;
    }
    pr_fx_reap(2);
    pr_sp_ok = 0;
    if ovl_kid_take(h, mem_sl(h, PR_FX_SZ, 104, 32)) == 0 {
        vt_n_spec_lost = wadd(vt_n_spec_lost, 1);
        return 0;
    }
    vt_rx_take(h + 136, h, PR_FX_SZ, PR_FX_RX);
    mem_copy(bufaddr(pr_sp_dig), h + 136, 32);
    mem_copy(bufaddr(pr_sp_par), h + 104, 32);
    pr_sp_view = load64(h + 32);
    pr_sp_pview = load64(h + 40);
    pr_sp_epoch = load64(h + 48);
    pr_sp_ts = load64(h + 56);
    pr_sp_ms = load64(h + 64);
    pr_sp_sel = load64(h + 72);
    pr_sp_exec = load64(h + 80);
    pr_sp_nsel = load64(h + 88);
    pr_sp_cap = load64(h + 96);
    let g = 0;
    while g < PR_G_N fuel PR_G_N {
        pr_sp_stg[g] = mem_ld64(h, PR_FX_SZ / 8, PR_FX_STG / 8 + g);
        g = g + 1;
    }
    pr_sp_ok = 1;
    d3k_n_early = wadd(d3k_n_early, 1);
    return 1;
}

// Counters: 0 forked, 1 refused, 2 taken, 3 takes failed, 4 loaded early;
// sums over the taken: 5 base preload ms, 6 build ms; 7 the validator's
// fork ms, 8 its take ms; 9 transactions, 10 reads, 11 store reads, 12
// epoch-cache answers, 13 minor faults, 14 claim ms.
@total fn ovl_kid_stat(i: u64) -> u64 {
    if i == 9 {
        return d3k_s_tx;
    }
    if i == 10 {
        return d3k_s_rd;
    }
    if i == 11 {
        return d3k_s_ms;
    }
    if i == 12 {
        return d3k_s_ch;
    }
    if i == 13 {
        return d3k_s_flt;
    }
    if i == 14 {
        return d3k_s_clm / 1000;
    }
    if i == 0 {
        return d3k_n_fork;
    }
    if i == 1 {
        return d3k_n_ref;
    }
    if i == 2 {
        return d3k_n_take;
    }
    if i == 3 {
        return d3k_n_tfail;
    }
    if i == 4 {
        return d3k_n_early;
    }
    if i == 5 {
        return d3k_s_pre / 1000;
    }
    if i == 6 {
        return d3k_s_bms;
    }
    if i == 7 {
        return d3k_s_fork / 1000;
    }
    return d3k_s_take / 1000;
}
