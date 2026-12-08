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
//   fork    pr_fx_spawn's: ovl_kid_pre(P) first (the validator positioned
//           at P: ovl_open, no block; d3c_arm(P), the child's reader slot
//           with the path's writes as its base, parked through the fork),
//           then ovl_kid_claim in the child (d3c_claim) and ovl_kid_post
//           in the validator (d3c_park with the child's pid). A refused arm builds in this process as before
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


@deterministic;

// TL_D3_FX, read once: on (TL_D3_FX=1) or off (the default)
enum D3kKnob {
    Unread,
    On,
    Off,
}
var d3k_on: D3kKnob;
var d3k_kon: [u8; 16] = "TL_D3_FX=";
var d3k_real: [u8; 32];            // the child's imp_b_preal: its parent's (real) digest
var d3k_sr: [u8; 32];              // the take's state root
var d3k_tk: [u64; 4];              // the last take's ovl_load, state_root and seal us (ovl_kid_take)
var d3k_sfg: u64;                  // nonzero: the take loads through the feed (d3sf_load), the job's generation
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
    if d3k_on == D3kKnob.Unread {
        d3k_on = D3kKnob.On;
        if d3_env_num(bufaddr(d3k_kon), 9, 0, 0) == 0 {
            d3k_on = D3kKnob.Off;
        }
    }
    if d3k_on == D3kKnob.On {
        return 1;
    }
    return 0;
}

// 1 when this disk3 validator builds off its thread (TL_D3_FX=1 or
// TL_D3_PW=1), else 0: node/propose.tl pr_fork then builds here, as
// before either existed, and node/val_glue.tl prints no kid counters.
fn ovl_kid_on() -> u64 {
    if d3k_enabled() == 1 || d3b_enabled() == 1 {
        return 1;
    }
    return 0;
}

// Before pr_fx_spawn forks the build child on block d32 (P): its reader
// slot armed at P and parked through the fork (pid 0), so the child claims
// it (ovl_kid_claim) and the validator parks it with the child's pid
// (ovl_kid_post); the persistent build worker's (d3b_pre) when one is due.
// 1 armed, 0 refused (no child: the build runs here).
fn ovl_kid_pre(d32: u64) -> u64 {
    if d3b_v[11] == 1 {
        return d3b_pre();
    }
    d3b_v[12] = r3s_now();
    if d3k_enabled() == 0 || ovl_open(d32) != IfRes.Ok {
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 0;
    }
    let a = d3c_arm(d32);
    if a == 0 {
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 0;
    }
    d3b_v[13] = d3p_v[1];
    if ovl_d3w_on() == 1 && imp_wm_box != 0 {
        imp_wm_d3_set(ovl_d3w_hand(d32));
    }
    d3c_park(a, 0);
    flush();
    return 1;
}

// In the child, right after the fork: its armed slot claimed.
fn ovl_kid_claim() -> u64 {
    if d3b_v[11] == 1 {
        let w = d3w_unpark(0);
        if w != 0 {
            d3w_claim0(w);
        }
        return 0;
    }
    let a = d3c_unpark();
    if a != 0 {
        d3c_claim(a);
    }
    return 0;
}

// In the validator after the fork (pid, or an error past 2^64 - 4096): the
// child parked with its pid, or its slot given back.
fn ovl_kid_post(pid: u64) -> u64 {
    if d3b_v[11] == 1 {
        return d3b_forked(pid);
    }
    d3p_v[1] = d3b_v[13];
    imp_wm_d3_set(0);
    let a = d3c_unpark();
    if a == 0 {
        return 0;
    }
    if pid >= 18446744073709547520 {
        d3c_unarm(a);
        d3k_n_ref = wadd(d3k_n_ref, 1);
        return 0;
    }
    d3c_park(a, pid);
    d3k_n_fork = wadd(d3k_n_fork, 1);
    d3k_s_fork = wadd(d3k_s_fork, wsub(r3s_now(), d3b_v[12]) / 1000);
    return 0;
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
// The child's execution of its selection (pr_build: @effect(build), granted
// here for d3k_build, the Build step that takes the child's Selected).
@after(pr_fee_own) @grant(build) fn d3k_exec(ts: Millis, view: View) -> u64 {
    return pr_build(ts, view);
}

@after(pr_fee_own) @grant(decode) fn d3k_build(b: Selected, view: View) -> u64 {
    let h = pr_fxm();
    if imp_rq_buf == 0 {
        imp_rq_buf = nd_mmap(IMP_RQ_CAP);
    }
    let ts = pr_b_ts;
    let whd = imp_wm_d3[0];
    let pb0 = imp_px_blocks;
    imp_b_defer = 1;
    let e = d3k_exec(ts, view);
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
    if imp_px_blocks != pb0 {
        store64(h + 496, whd);
    } else {
        store64(h + 496, 0);
    }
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
    if d3b_v[11] == 1 {
        return d3b_loop();                         // the persistent build worker (TL_D3_PW)
    }
    let st = 3;
    let b = d3k_begin(parent, view, ts_ms);
    if b != 0 {
        if d3k_build(b, view) == 1 {
            st = 2;
        }
    }
    return st;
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
    let whd = load64(h + 496);
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    if len < 32 || len > PR_FX_RAW || len > PR_CAP || wn > cap || (whd != 0 && d3w_hand_ok(whd) == 0) {
        d3k_n_tfail = wadd(d3k_n_tfail, 1);
        return 0;
    }
    pr_init();
    state_abort();
    let ok = 0;
    // the take's split (d3k_tk: load, root, seal us; node/state_disk3_fx.tl d3b_take sums them)
    d3k_tk[0] = 0;
    d3k_tk[1] = 0;
    d3k_tk[2] = 0;
    let lo = 0;
    let ta = imp_now_us();
    if ovl_open(parent) == IfRes.Ok && bk_state_begin_block(num, 0) == IfRes.Ok {
        ta = imp_now_us();
        let lr = 0;
        if d3k_sfg != 0 {
            lr = d3sf_load(mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, wn), wn, d3k_sfg);
        } else {
            lr = ovl_load(mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, wn), wn);
        }
        if lr == IfRes.Ok {
            lo = 1;
        } else {
            lo = 0;                                // a bad write set: refused below
        }
    } else {
        lo = 0;                                    // not opened: refused below
    }
    let tb = imp_now_us();
    d3k_tk[0] = wsub(tb, ta);
    let ro = 0;
    if lo == 1 && state_root(bufaddr(d3k_sr)) == IfRes.Ok {
        ro = 1;
    } else {
        ro = 0;                                    // a step failed: refused below
    }
    let tc = imp_now_us();
    d3k_tk[1] = wsub(tc, tb);
    if ro == 1 {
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
                    } else {
                        ok = 0;                    // not kept, or its seal failed: refused below
                    }
                }
            }
        }
        dec_lazy = dl;
    } else {
        ok = 0;                                    // a step failed: refused below
    }
    vt_rewind();
    d3k_tk[2] = wsub(imp_now_us(), tc);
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
    d3q_idle();                                // node/pipe.tl's provider: its worker (node/state_disk3_pws.tl)
    if d3q_pj_live() == 1 {
        return 0;                              // the pipeline's job (TL_D3_PWE): its next call takes it
    }
    let pw = ovl_pw_live();
    if if_par_veto == IfParVeto.Off || pr_fx == 0 || (pr_fx_pid[0] == 0 && pw == 0) {
        return 0;
    }
    let h = pr_fxm();
    if load64(h) != pr_fx_gen {
        return 0;
    }
    if pw == 1 {
        // the persistent worker's job (TL_D3_PW): its done word
        if ovl_pw_done() == 0 {
            return 0;
        }
        if load64(h + D3B_ST) != 2 {
            ovl_pw_failed();
            pr_fx_reap(3);
            vt_n_spec_lost = wadd(vt_n_spec_lost, 1);
            if d3q_lastwhy() == 9 && d3q_job != D3qJob.Pipe {
                vg_spec_again();               // the worker selected nothing yet: again, with the arrivals since (node/val_glue.tl)
            }
            return 0;
        }
    } else if load64(h + 8) != 2 {
        return 0;
    }
    pr_fx_reap(2);
    pr_sp_ok = PrSpOk.No;
    let tk = 0;
    if pw == 1 {
        tk = d3b_take(mem_sl(h, PR_FX_SZ, 104, 32));
    } else {
        tk = ovl_kid_take(h, mem_sl(h, PR_FX_SZ, 104, 32));
    }
    if tk == 0 {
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
    pr_sp_ok = PrSpOk.Kept;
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

// ---- TL_D3_PW=1: the persistent build worker (prefix d3b_) -------------
//
// The forked child above costs a fork per block: the validator's page
// tables copied (11.5-12.5 ms a block on m4-metal-large), every page either
// side writes after it copied again, and the child's own pages zeroed on
// first touch and torn down at its exit (2.25 minor faults a transaction).
// Here one worker is forked once, at the first speculative build, and kept:
// node/state_disk3_par.tl's persistent verifier worker (W1's d3w_*: a
// forked reader with its own v2 reader slot, the path's writes from the
// committed head to P applied as its overlay's base per job, the newest
// epoch pinned per job, the hand's mark read at its end) is its store side.
//
//   L (the validator), pr_fork: ovl_pw_post selects on P (pr_begin, as an
//           inline build: the pool is this process's), writes the block's
//           bytes with zero roots (pr_block, as pr_build makes them) and
//           the senders' hints into pr_fx's shared mapping, makes the hand
//           (d3w_hand: the stager's ring entries of the kept slots, the rest
//           exported into the shared export ring), and posts the job: P's
//           parent record, the fee recipient, the deadline, then the job's
//           generation (D3B_SEQ, last) and a futex wake. L goes on.
//   worker  waits on D3B_SEQ (futex); per job d3w_hand_of, d3w_begin (its
//           base, a block open on it), the block decoded from the mapping,
//           its transactions root (imp_list_root), executed in build mode
//           with its state root deferred (imp_b_defer, as the child),
//           receipts root and bloom (imp_rq_roots), receipts (vt_rx_put)
//           and write set (ovl_dump) into the mapping, d3w_end (1: no
//           commit left the hand's path); then its result words and
//           D3B_DONE = the generation (last) and a futex wake. It never
//           writes the table or r3's rings (d3w's rules: 92, 100).
//   take    ovl_kid_take on L once D3B_DONE is the job's: the selection
//           kept at the post, the header remade with the worker's roots and
//           gas (pr_block), its body compared with the bytes the worker
//           executed (a pool entry rewritten since: refused), then as the
//           child's take: the write set loaded on P (ovl_load), r3's root,
//           sealed and kept.
//
// A worker that left anything out (a skipped or cut transaction) fails
// the job and the proposal builds in this process, as the child's. One job
// at a time: a post while the worker still runs an abandoned one builds
// here. A dead worker is reaped and forked again at the next post (at most
// D3B_RESPAWN times). Header words of pr_fx past 3072 (PR_FX_HDR's last KiB).
const D3B_SEQ = 3072;      // L: the job's generation, written last
const D3B_HAND = 3080;     // L: the hand
const D3B_LEN = 3088;      // L: the block's bytes at PR_FX_HDR (zero roots)
const D3B_NH = 3096;       // L: hints (21 bytes each)
const D3B_HO = 3104;       // L: their offset past PR_FX_HDR
const D3B_DL = 3112;       // L: the build deadline (imp_now_ms), 0 none
const D3B_MX = 3120;       // L: imp_b_maxtx
const D3B_PR = 3128;       // L: P's record: number, ms, gas limit, gas used, base fee, excess, blob used (7 words)
const D3B_PH = 3184;       // L: P's hash (32)
const D3B_PS = 3216;       // L: P's state root (32)
const D3B_FR = 3248;       // L: the fee recipient (20)
const D3B_TP = 3272;       // L: the post's end (r3s_now ns)
const D3B_HX = 3280;       // L: recovery hints (42 bytes each, after sender hints)
const D3B_DONE = 3328;     // W: the generation it finished, written last
const D3B_ST = 3336;       // W: 2 built, 3 failed
const D3B_WHY = 3344;      // W: 1 no hand or base, 2 decode, 3 execute or roots, 4 skipped, 5 cut, 6 write set, 7 the path left
const D3B_CUT = 3352;      // W: transactions cut by the deadline
const D3B_SKIP = 3360;     // W: transactions skipped
const D3B_GAS = 3368;      // W: gas used
const D3B_TR = 3376;       // W: transactions root (32)
const D3B_RR = 3408;       // W: receipts root (32)
const D3B_BL = 3440;       // W: bloom (256), to 3696
const D3B_TG = 3696;       // W: picked up (r3s_now ns)
const D3B_TB = 3704;       // W: d3w_begin us (its base)
const D3B_TD = 3712;       // W: decode + transactions root us
const D3B_TX = 3720;       // W: execution us
const D3B_TW = 3728;       // W: roots, receipts and write set us
const D3B_TE = 3736;       // W: done (r3s_now ns)
const D3B_FL = 3744;       // W: its minor faults over the job
const D3B_RD = 3752;       // W: reads, store reads, epoch-cache answers (3 words)
const D3B_BO = 3776;       // W: base ops
// TL_D3_PWCH=1 (with TL_D3_PW=1; docs/engine/disk3_states.md machine 38,
// D3sFeed, W's side): the worker streams its write set into the mapping
// in chunks while it executes, so the validator can load each one into r3
// before the job ends. At a transaction boundary (node/import.tl's build
// loop calls ovl_pw_tick) once TL_D3_PWCH_N records (default 2,048) were
// written since the last chunk, and at the job's end (the deadline cut's
// executed prefix included), the records written since the last chunk
// (node/state_disk3_rd.tl d3r_cx_dump: destroys, codes, accounts, slots)
// are appended to the write-set area (PR_FX_HDR + PR_FX_RAW, where the
// take's ovl_load reads), then D3B_WN (the records so far), D3B_WH
// (d3b_mix over the area so far) and D3B_WEND (its bytes so far) last,
// and a futex wake on D3B_WEND. The last chunk ends the write set (h + 24
// is D3B_WEND), the receipts after it, then D3B_DONE as without the knob.
// L zeroes D3B_WEND, D3B_WN, D3B_WH and D3B_WCN and sets D3B_WGEN at the
// post, before D3B_SEQ; only W moves D3B_WEND, forward only within a job.
// A chunk that would pass the area less D3B_RXRES (the receipts' room)
// ends the chunks: D3B_WEND becomes D3B_WVOID (no feed: what was published
// is void) and the whole write set is dumped from the area's start, as
// without the knob. The take checks D3B_WH over the write set unless it is
// void (with TL_D3SF=1 the feed's own replay check stands in for it: the
// take hashes nothing more). The records are kinds 7, 5 and 6 (the hashed
// keys appended, keccak'd in W, so L's feed hashes no key);
// TL_D3_PWCH_HK=0 gives kinds 4, 1 and 2.
// (The flipped-byte canary of the chunks' hash is the build child's in the
// disk3 test, src-tl/tests/d3c_front.tl TL_D3_PWCH_CAN.)
const D3B_WEND = 3784;     // W: the write set's bytes published (chunks), D3B_WVOID none
const D3B_WN = 3792;       // W: their records
const D3B_WH = 3800;       // W: their running hash (d3b_mix from D3SF_H0)
const D3B_WGEN = 3808;     // L: the generation of the job they belong to
const D3B_WCN = 3816;      // W: chunks published
const D3B_RXRES = 16777216;
const D3B_WVOID = 18446744073709551615;
const D3B_RESPAWN = 8;
// d3b_v: 0 on (0 unread, 1 on, 2 off), 1 the worker's pid, 2 the last
// generation posted, 3 the live job's generation (0 none), 4 its hand, 5 the
// sequence a new worker starts after, 6 forks, 7 the job's selected count,
// 8 its header timestamp, 9 its view, 10 the validator's minor faults at
// the post's start
var d3b_v: [u64; 16];
var d3b_kon: [u8; 16] = "TL_D3_PW=";
var d3b_sel: [u64; 32768];        // the job's selection (pr_sel), kept for the take's header
var d3b_real: [u8; 32];           // worker: P's digest (imp_b_preal)
var d3b_key: [u8; 32];            // worker: its receipts' key
var d3b_fr: [u8; 32];            // L: the take's beneficiary
var d3b_tkw: u64;                 // L: the last take's refusal (node/pipe_d3q.tl's PQX line): 0 taken, else the check that refused it
// d3b_c, the counters ovl_kid_stat 15.. reads: 0 posted, 1 refused busy,
// 2 refused other, 3 taken, 4 takes failed, 5 jobs the worker failed, 6
// of them cut, 7 skipped, 8 workers forked, 9 sum post us, 10 sum queue
// us (post end to pickup), 11 sum worker execution us, 12 sum base us, 13
// sum decode + roots + dump us, 14 sum handoff us (worker done to take
// start), 15 sum take us, 16 worker minor faults, 17 validator minor
// faults (post + take), 18 txs taken, 19 worker reads, 20 store reads, 21
// epoch-cache answers, 22 sum worker job us, 23 jobs abandoned, 24 base ops,
// 25 sum take ovl_load us, 26 sum take state_root us, 27 sum take seal us,
// 28 chunks taken (TL_D3_PWCH), 29 takes whose write set came in chunks,
// 30 of chunks void (the area's room), 31 takes the chunks' check refused
var d3b_c: [u64; 32];
// d3b_x (TL_D3_PWCH): 0 the knob (0 unread, 1 on, 2 off), 1 records a
// chunk waits for, 2 hk, 4 the job's chunks (0 none, 1 on, 2
// void), 5 bytes published, 6 records, 7 the running hash, 8 chunks
var d3b_x: [u64; 16];
var d3b_kcx: [u8; 16] = "TL_D3_PWCH=";
var d3b_kcn: [u8; 16] = "TL_D3_PWCH_N=";
var d3b_kch: [u8; 16] = "TL_D3_PWCH_HK=";
// L's side of the feed (W2's D3sFeed, node/state_disk3_r3.tl d3sf_*) with
// TL_D3_PWCH=1 and TL_D3SF=1: d3sf_feed with the write-set area and
// D3B_WEND as read at the voter's hooks (val_glue vg_dl_run) and
// ovl_pw_wait's 1 ms slices, d3sf_load in the take in place of ovl_load,
// d3sf_void where the chunks no longer belong to a take. d3b_sf 0 the
// knob (0 unread, 1 on, 2 off), 1 the D3B_WEND fed up to, 3 the job fed
var d3b_sf: [u64; 8];
var d3b_ksf: [u8; 16] = "TL_D3SF=";

fn d3b_enabled() -> u64 {
    if d3b_v[0] == 0 {
        d3b_v[0] = 1;
        if d3_env_num(bufaddr(d3b_kon), 9, 0, 0) == 0 {
            d3b_v[0] = 2;
        }
    }
    if d3b_v[0] == 1 {
        return 1;
    }
    return 0;
}

// 1 when the worker streams its write set in chunks (TL_D3_PWCH=1).
fn d3b_cx_on() -> u64 {
    if d3b_x[0] == 0 {
        d3b_x[0] = 2;
        if d3_env_num(bufaddr(d3b_kcx), 11, 0, 0) == 1 {
            d3b_x[0] = 1;
        }
        d3b_x[1] = d3_env_num(bufaddr(d3b_kcn), 13, 2048, 0);
        if d3b_x[1] == 0 {
            d3b_x[1] = 1;
        }
        d3b_x[2] = 1;
        if d3_env_num(bufaddr(d3b_kch), 14, 1, 0) == 0 {
            d3b_x[2] = 0;
        }
    }
    if d3b_x[0] == 1 {
        return 1;
    }
    return 0;
}

// 1 when L feeds the worker's chunks into r3 as they come (TL_D3_PWCH=1
// and TL_D3SF=1).
fn d3b_sf_on() -> u64 {
    if d3b_sf[0] == 0 {
        d3b_sf[0] = 2;
        if d3b_cx_on() == 1 && d3_env_num(bufaddr(d3b_ksf), 8, 0, 0) == 1 {
            d3b_sf[0] = 1;
        }
    }
    if d3b_sf[0] == 1 {
        return 1;
    }
    return 0;
}

// The job's feed given up (node/state_disk3_r3.tl d3sf_void: what r3 was
// fed sent again at the table's values): a job abandoned, refused, its
// worker dead, or the next one posted.
fn d3b_sf_void() -> u64 {
    d3b_sf[1] = 0;
    d3b_sf[3] = 0;
    return d3sf_void(D3SF_W_VOID);
}

// The live job's chunks published since the last poll fed (L: the voter's
// hooks, val_glue vg_dl_run, and ovl_pw_wait's 1 ms slices).
fn ovl_pw_feed() -> u64 {
    // (the last job posted: pr_fx_reap drops it as live before its take)
    if d3b_v[2] == 0 || pr_fx == 0 || d3b_sf_on() == 0 {
        return 0;
    }
    let h = pr_fxm();
    let we = load64(h + D3B_WEND);
    if we == d3b_sf[1] || load64(h + D3B_WGEN) != d3b_v[2] {
        return 0;
    }
    if we == D3B_WVOID {
        d3b_sf[1] = we;
        return d3b_sf_void();
    }
    // the base named by P's digest (d3sf_feed_d: armed once P is sealed
    // and r3 stands on it, or P is the committed head); while it returns 0
    // (not armed yet) we is not kept as fed, so the next hook tries again
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    let fed = d3sf_feed_d(mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, cap), cap, we, mem_sl(h, PR_FX_SZ, D3B_PH, 32), d3b_v[2]);
    if fed != 0 {
        d3b_sf[1] = we;
        d3b_sf[3] = d3b_v[2];
    }
    return fed;
}

// 1 when the build worker is on (TL_D3_PW=1) in this disk3 validator.
fn ovl_pw_on() -> u64 {
    if pr_fx == 0 {
        return 0;
    }
    return d3b_enabled();
}

// 1 while a posted job is live (posted, not taken or dropped).
@total fn ovl_pw_live() -> u64 {
    if d3b_v[3] != 0 {
        return 1;
    }
    return 0;
}

// The live job dropped (pr_fx_reap): the worker finishes it on its own.
@total fn ovl_pw_drop() -> u64 {
    if d3b_v[3] != 0 {
        d3b_v[3] = 0;
        d3b_c[23] = wadd(d3b_c[23], 1);
    }
    return 0;
}

// 1 when the worker is to be forked now (pr_fork then forks it through
// pr_fx_spawn: ovl_kid_pre arms it, ovl_kid_child runs d3b_loop): none
// lives (the last one died: reaped), and fewer than D3B_RESPAWN were forked.
fn ovl_pw_need() -> u64 {
    if d3b_v[1] != 0 {
        let g = r3s_reap(d3b_v[1], 1);
        if g == 0 {
            return 0;
        }
        rt_child(RT_CH_D3_BUILD, d3b_v[1], g, r3s_wstatus());
        d3w_reaped(0);
        d3b_v[1] = 0;
        d3b_v[3] = 0;
        if d3b_sf_on() == 1 {
            d3b_sf_void();                         // a dead worker's chunks
        }
    }
    if d3b_v[6] >= D3B_RESPAWN {
        return 0;
    }
    d3b_v[11] = 1;
    return 1;
}

// TL_D3_PWPIN=1 (off by default): the worker and the validator each on a
// CPU of its own, when their mask holds two or more: the validator onto
// the mask's first CPU once the worker forked (d3b_forked), the worker
// onto its second (d3b_loop's start, after ly_child), so neither shares
// or trades a core with the other (lib/layout.tl ly_pin_nth). The node's
// other processes still float.
machine D3bPin {
    Unread, Off, On;
    Unread -> Off | On;
}
var d3b_pin: D3bPin;
var d3b_kpin: [u8; 16] = "TL_D3_PWPIN=";

// 1 when TL_D3_PWPIN=1 (read once, before the fork: the worker has its
// parent's answer).
fn d3b_pin_on() -> u64 {
    if d3b_pin == D3bPin.Unread {
        if imp_env(bufaddr(d3b_kpin), 12, 0) == 1 {
            d3b_pin = D3bPin.On;
        } else {
            d3b_pin = D3bPin.Off;
        }
    }
    if d3b_pin == D3bPin.On {
        return 1;
    }
    return 0;
}

// The worker's reader slot armed and parked through its fork: 1, else 0.
fn d3b_pre() -> u64 {
    let h = pr_fxm();
    if d3w_reserve(1) == 0 {
        d3b_v[11] = 0;
        return 0;
    }
    let a = d3w_arm0(0);
    if a == 0 {
        d3b_v[11] = 0;
        return 0;
    }
    d3w_park(a, 0);
    d3b_pin_on();                              // (read before the fork)
    d3q_pre();                                 // TL_D3_PWSEL's region and replica (node/state_disk3_pws.tl)
    // the jobs it takes are those posted after this (read before the fork)
    d3b_v[5] = load64(h + D3B_SEQ);
    d3b_v[6] = wadd(d3b_v[6], 1);
    flush();
    return 1;
}

// The worker forked (pid) or not: parked with its pid, or its slot given back.
fn d3b_forked(pid: u64) -> u64 {
    d3b_v[11] = 0;
    let a = d3w_unpark(0);
    if a == 0 {
        return 0;
    }
    if pid >= 18446744073709547520 {
        d3w_unarm(a);
        return 0;
    }
    d3w_park(a, pid);
    if d3b_pin_on() == 1 {
        ly_pin_nth(0, 0, 2);
    }
    d3b_v[1] = pid;
    d3b_v[2] = load64(pr_fxm() + D3B_DONE);
    d3b_c[8] = wadd(d3b_c[8], 1);
    return 0;
}

session Build {
    -> Selected by d3b_begin;
    Selected -> by d3b_post;
}

@span(parent, 32) fn d3b_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    return pr_begin(parent, view, ts_ms);
}

// pr_fork's job for the worker on parent at view: 1 posted (pr_fork's
// header words written before), else 0 (built in this process).
@span(parent, 32) fn ovl_pw_post(parent: u64, view: View, ts_ms: Millis) -> u64 {
    let t0 = r3s_now();
    d3b_v[10] = vg_minflt();
    if d3b_v[1] == 0 {
        d3b_c[2] = wadd(d3b_c[2], 1);
        return 0;
    }
    let h = pr_fxm();
    if load64(h + D3B_DONE) != d3b_v[2] {
        d3b_c[1] = wadd(d3b_c[1], 1);         // still on an abandoned job
        return 0;
    }
    let b = d3q_begin(parent, view, ts_ms);     // d3b_begin, or the worker selects (node/state_disk3_pws.tl)
    if b == 0 {
        d3b_c[2] = wadd(d3b_c[2], 1);
        return 0;
    }
    if d3b_post(b, parent, view) == 0 {
        vt_rewind_rec();
        d3b_c[2] = wadd(d3b_c[2], 1);
        return 0;
    }
    vt_rewind_rec();
    d3b_c[0] = wadd(d3b_c[0], 1);
    store64(h + D3B_TP, r3s_now());
    d3b_c[9] = wadd(d3b_c[9], wsub(r3s_now(), t0) / 1000);
    d3b_c[17] = wadd(d3b_c[17], wsub(vg_minflt(), d3b_v[10]));
    return 1;
}

// Selection b's job written and posted: its bytes with zero roots (as
// pr_build makes them), the hints, the hand, P's record, the deadline,
// then the generation. 1, else 0.
@after(pr_fee_own) @span(parent, 32) fn d3b_post(b: Selected, parent: u64, view: View) -> u64 {
    if d3q_wsel() == 1 {
        return d3q_post(parent, view);          // TL_D3_PWSEL: the worker selects (node/state_disk3_pws.tl)
    }
    let h = pr_fxm();
    let n = pr_nsel;
    if n == 0 || n > PR_MAXTX {
        return 0;
    }
    let ts = pr_b_ts;
    let len = pr_block(ts, view, bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
    if len == 0 || len > PR_CAP || len > PR_FX_RAW {
        return 0;
    }
    let ho = (len + 7) / 8 * 8;
    if ho > PR_FX_RAW || wmul(n, 21) > PR_FX_RAW - ho {
        return 0;
    }
    pr_hints();
    let hd = d3w_hand(parent);
    if hd == 0 {
        return 0;
    }
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), mem_sl(pr_bufm(), PR_CAP, 0, len), len);
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR + ho, wmul(n, 21)), imp_hint_m(), wmul(n, 21));
    let nhx = 0;
    if imp_hx != 0 && imp_hx_n == n && wmul(n, 63) <= PR_FX_RAW - ho {
        mem_copy(mem_sl(h, PR_FX_SZ, wadd(PR_FX_HDR + ho, wmul(n, 21)), wmul(n, 42)), imp_hx_m(), wmul(n, 42));
        nhx = n;
    }
    store64(h + D3B_HX, nhx);
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        d3b_sel[k] = pr_sel[k];
        k = k + 1;
    }
    let dl = 0;
    if vt_build_ms > 0 {
        let z = wmul(n, pr_zns) / 1000000;
        if z > vt_build_ms / 3 {
            z = vt_build_ms / 3;
        }
        dl = wsub(wadd(pr_t0, vt_build_ms), z);
    }
    store64(h + D3B_HAND, hd);
    store64(h + D3B_LEN, len);
    store64(h + D3B_NH, n);
    store64(h + D3B_HO, ho);
    store64(h + D3B_DL, dl);
    store64(h + D3B_MX, vt_build_maxtx);
    store64(h + D3B_PR, imp_p_number);
    store64(h + D3B_PR + 8, imp_p_ms);
    store64(h + D3B_PR + 16, imp_p_gas_limit);
    store64(h + D3B_PR + 24, imp_p_gas_used);
    store64(h + D3B_PR + 32, imp_p_base_fee);
    store64(h + D3B_PR + 40, imp_p_excess);
    store64(h + D3B_PR + 48, imp_p_blob_used);
    mem_copy(h + D3B_PH, imp_p_hash, 32);
    mem_copy(h + D3B_PS, imp_p_state_root, 32);
    if vt_fee_recipient != 0 {
        mem_copy(h + D3B_FR, vt_fee_recipient, 20);
    }
    // the stats the take puts back (pr_fx_take: h + 64.. as the child's)
    store64(h + 72, pr_ms_sel);
    store64(h + 88, n);
    store64(h + 96, pr_selcap);
    store64(h + 168, 0);
    store64(h + 176, 0);
    store64(h + 184, 0);
    store64(h + 344, 0);
    store64(h + 352, 0);
    store64(h + 360, 0);
    let z = 440;
    while z < 504 fuel 8 {
        store64(h + z, 0);                         // the child's counters (ovl_kid_take sums them)
        z = z + 8;
    }
    let g = 0;
    while g < PR_G_N fuel PR_G_N {
        mem_st64(h, PR_FX_SZ / 8, PR_FX_STG / 8 + g, pr_stg[g]);
        g = g + 1;
    }
    d3b_v[7] = n;
    d3b_v[8] = ts;
    d3b_v[9] = view;
    d3b_v[4] = hd;
    let gen = load64(h);
    d3b_v[2] = gen;
    d3b_v[3] = gen;
    d3b_post_feed(h, gen);
    store64(h + D3B_SEQ, gen);
    imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_SEQ, 8), 1, 1, 0);
    return 1;
}

// The chunks' words (TL_D3_PWCH) of job gen, before its generation
// (d3b_post, node/state_disk3_pws.tl d3q_post): the last job's feed void
// first (an abandoned take's); the feed names the base by P's digest
// (D3B_PH, ovl_pw_feed).
@span(h, PR_FX_SZ) fn d3b_post_feed(h: u64, gen: u64) -> u64 {
    if d3b_sf_on() == 1 {
        d3b_sf_void();
    }
    store64(h + D3B_WEND, 0);
    store64(h + D3B_WN, 0);
    store64(h + D3B_WH, 0);
    store64(h + D3B_WCN, 0);
    store64(h + D3B_WGEN, gen);
    return 0;
}

// The take's wait (pr_fx_take, L): until the worker finished the live job
// or deadline dl (imp_now_ms) passed. Its state: 2 built, 3 failed, 1 not
// done (lost).
fn ovl_pw_wait(dl: u64) -> u64 {
    let h = pr_fxm();
    let gen = d3b_v[3];
    let k = 0;
    while k < 100000000 && load64(h + D3B_DONE) != gen && imp_now_ms() < dl fuel 100000000 {
        let d = load64(h + D3B_DONE);
        if d != gen {
            imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_DONE, 8), 0, d, 1000000);
        }
        let g = 0;
        if d3b_v[1] != 0 && (k & 63) == 63 {
            g = r3s_reap(d3b_v[1], 1);
        }
        if g != 0 {
            rt_child(RT_CH_D3_BUILD, d3b_v[1], g, r3s_wstatus());
            d3w_reaped(0);
            d3b_v[1] = 0;
            if d3b_sf_on() == 1 {
                d3b_sf_void();                     // a dead worker's chunks
            }
            break;
        }
        ovl_pw_feed();                             // the chunks published meanwhile
        k = k + 1;
    }
    if gen == 0 || load64(h + D3B_DONE) != gen {
        return 1;
    }
    return load64(h + D3B_ST);
}

// 1 when the live job finished (L, node_idle's early take).
@total fn ovl_pw_done() -> u64 {
    if d3b_v[3] == 0 || pr_fx == 0 {
        return 0;
    }
    if load64(pr_fxm() + D3B_DONE) == d3b_v[3] {
        return 1;
    }
    return 0;
}

// --- the worker ---

// The worker's loop (pr_fx_child's setup done, ovl_kid_child's): the
// mapping's pages mapped in once, then each job posted after d3b_v[5],
// asleep on D3B_SEQ in between (the validator's death kills it:
// imp_pdeath's PR_SET_PDEATHSIG). Its state word when its fuel ends.
fn d3b_loop() -> u64 {
    imp_bp_on = 0;
    if d3b_pin_on() == 1 {
        ly_pin_nth(0, 1, 2);
    }
    let h = pr_fxm();
    nd_prefault(h, PR_FX_SZ, 0);
    if imp_rq_buf == 0 {
        imp_rq_buf = nd_mmap(IMP_RQ_CAP);
    }
    let seen = d3b_v[5];
    while 1 fuel 18446744073709551615 {
        let s = load64(h + D3B_SEQ);
        if s == seen {
            imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_SEQ, 8), 0, seen, 100000000);
            continue;
        }
        seen = s;
        d3b_job(s);
    }
    return 3;
}

// Job gen: built on its hand's base, its result words, then D3B_DONE.
fn d3b_job(gen: u64) -> u64 {
    let h = pr_fxm();
    let c0 = r3s_now();
    store64(h + D3B_TG, c0);
    let f0 = vg_minflt();
    let r0 = d3r_stat(0);
    let m0 = d3r_stat(1);
    let q0 = d3r_stat(5);
    store64(h + D3B_CUT, 0);
    store64(h + D3B_SKIP, 0);
    store64(h + D3B_TB, 0);
    store64(h + D3B_TD, 0);
    store64(h + D3B_TX, 0);
    store64(h + D3B_TW, 0);
    store64(h + D3B_BO, 0);
    let st = 3;
    let why = 1;
    let hd = d3w_hand_of(load64(h + D3B_HAND));
    if hd != 0 {
        let b = d3w_begin(hd);
        store64(h + D3B_TB, wsub(r3s_now(), c0) / 1000);
        store64(h + D3B_BO, d3w_stat(12));
        if b != 0 {
            why = d3q_wbuild(h, gen);          // d3b_build, after the worker's selection with TL_D3_PWSEL
            state_abort();
            if d3w_end(b) == 0 && why == 0 {
                why = 7;
            }
            if why == 0 {
                st = 2;
            }
        }
    }
    let ce = r3s_now();
    store64(h + 64, wadd(load64(h + 72), wsub(ce, c0) / 1000000));
    store64(h + D3B_FL, wsub(vg_minflt(), f0));
    store64(h + D3B_RD, wsub(d3r_stat(0), r0));
    store64(h + D3B_RD + 8, wsub(d3r_stat(1), m0));
    store64(h + D3B_RD + 16, wsub(d3r_stat(5), q0));
    store64(h + D3B_WHY, why);
    store64(h + D3B_ST, st);
    store64(h + D3B_TE, ce);
    store64(h + D3B_DONE, gen);
    imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_DONE, 8), 1, 1, 0);
    return 0;
}

// The job's block executed on the open base (P's state): 0, else D3B_WHY's
// code.
@grant(decode) fn d3b_build(h: u64, gen: u64) -> u64 {
    let len = load64(h + D3B_LEN);
    let n = load64(h + D3B_NH);
    let ho = load64(h + D3B_HO);
    if len == 0 || len > PR_FX_RAW || ho > PR_FX_RAW || n == 0 || n > IMP_MAX_TX || wmul(n, 21) > PR_FX_RAW - ho {
        return 2;
    }
    let t0 = imp_now_us();
    // P's record, as vt_ad_take makes it current
    imp_have_parent = 1;
    mem_copy(imp_p_hash, h + D3B_PH, 32);
    mem_copy(imp_p_state_root, h + D3B_PS, 32);
    imp_p_number = load64(h + D3B_PR);
    imp_p_ms = load64(h + D3B_PR + 8);
    imp_p_gas_limit = load64(h + D3B_PR + 16);
    imp_p_gas_used = load64(h + D3B_PR + 24);
    imp_p_base_fee = load64(h + D3B_PR + 32);
    imp_p_excess = load64(h + D3B_PR + 40);
    imp_p_blob_used = load64(h + D3B_PR + 48);
    if vt_fee_recipient != 0 {
        mem_copy(vt_fee_recipient, h + D3B_FR, 20);
    }
    // every BLOCKHASH a state read (EIP-2935) but P's (its real digest)
    if_bh_reset();
    mem_copy(bufaddr(d3b_real), h + 104, 32);
    imp_b_preal = d3q_preal(bufaddr(d3b_real));   // 0: a provisional parent (node/pipe_d3q.tl)
    if vt_decode(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), len) != 0 {
        return 2;
    }
    mem_copy(imp_hint_m(), mem_sl(h, PR_FX_SZ, PR_FX_HDR + ho, wmul(n, 21)), wmul(n, 21));
    imp_hint_n = n;
    imp_hx_n = 0;
    let nhx = load64(h + D3B_HX);
    if nhx == n && imp_hx != 0 && wmul(n, 63) <= PR_FX_RAW - ho {
        mem_copy(imp_hx_m(), mem_sl(h, PR_FX_SZ, wadd(PR_FX_HDR + ho, wmul(n, 21)), wmul(n, 42)), wmul(n, 42));
        imp_hx_n = n;
    }
    if imp_list_root(fld(0, B_TXS), 1, mem_sl(h, PR_FX_SZ, D3B_TR, 32)) != IfRes.Ok {
        return 2;
    }
    let t1 = imp_now_us();
    store64(h + D3B_TD, wsub(t1, t0));
    imp_build = 1;
    imp_b_skip = 1;
    imp_b_deadline = load64(h + D3B_DL);
    imp_b_maxtx = load64(h + D3B_MX);
    imp_b_root_us = 0;
    imp_b_defer = 1;
    d3b_x[4] = 0;
    if d3b_cx_on() == 1 && ovl_cx_begin(d3b_x[2]) == 1 {
        d3b_x[4] = 1;
        d3b_x[5] = 0;
        d3b_x[6] = 0;
        d3b_x[7] = D3SF_H0;
        d3b_x[8] = 0;
    }
    let wmh = 0;
    if ovl_d3w_on() == 1 && imp_wm != 0 {
        imp_wm_d3_set(load64(h + D3B_HAND));
        wmh = imp_wm_give(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), len);
    }
    let e = imp_execute(0);
    if wmh != 0 {
        imp_wm_done();
    }
    imp_b_defer = 0;
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_deadline = 0;
    imp_b_maxtx = 0;
    let t2 = imp_now_us();
    store64(h + D3B_TX, wsub(t2, t1));
    store64(h + 80, wsub(t2, t1) / 1000);
    if e != 0 {
        return 3;
    }
    if imp_n_skip > 0 {
        let sk = imp_skip_m();
        let ns = 0;
        let nc = 0;
        let k = 0;
        while k < n && k < IMP_MAX_TX fuel IMP_MAX_TX {
            if mem_ld8(sk, IMP_MAX_TX, k) == 1 {
                if k < imp_b_cut {
                    ns = wadd(ns, 1);
                } else {
                    nc = wadd(nc, 1);
                }
            }
            k = k + 1;
        }
        store64(h + D3B_SKIP, ns);
        store64(h + D3B_CUT, nc);
        if ns > 0 {
            return 4;
        }
    }
    if imp_rq_roots(imp_rq_buf, imp_rq_cnt, mem_sl(h, PR_FX_SZ, D3B_RR, 32), mem_sl(h, PR_FX_SZ, D3B_BL, 256)) != 0 {
        return 3;
    }
    store64(h + D3B_GAS, imp_b_gas);
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    let w = d3b_wset(h, cap);
    if w > cap {
        return 6;
    }
    store64(h + 24, w);
    store64(h + PR_FX_RX, 0);
    let e2 = (w + 7) / 8 * 8;
    store64(bufaddr(d3b_key), gen);
    if vt_rx_save(bufaddr(d3b_key), 3) == 1 && vt_rx_put(bufaddr(d3b_key), h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW + e2, PR_FX_RX) == 1 {
        e2 = wadd(e2, wadd(24, wadd(wmul(imp_kept_n, 64), imp_kept_used)));
    }
    store64(h + 432, e2);
    store64(h + D3B_TW, wsub(imp_now_us(), t2));
    return 0;
}

// The job's write set ended in the area (cap bytes): with chunks the last
// one (the rest of the block's writes), else (none, or void) the whole
// write set dumped. Its length, or more than cap when it does not fit.
fn d3b_wset(h: u64, cap: u64) -> u64 {
    if d3b_x[4] == 1 {
        d3b_chunk(h);
    }
    if d3b_x[4] == 1 {
        ovl_cx_end();
        return d3b_x[5];
    }
    ovl_cx_end();
    return ovl_dump(0, mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, cap), cap);
}

// The worker's chunk (TL_D3_PWCH): the records written since the last one
// appended to the write-set area and published (the knob's comment). 1,
// else 0 (they did not fit: the chunks void).
fn d3b_chunk(h: u64) -> u64 {
    let a = PR_FX_HDR + PR_FX_RAW;
    let lim = PR_FX_SZ - a - D3B_RXRES;
    let we = d3b_x[5];
    if we > lim {
        return d3b_cx_void(h);
    }
    let room = lim - we;
    let n = ovl_cx_dump(mem_sl(h, PR_FX_SZ, a + we, room), room, d3b_x[2]);
    if n > room {
        return d3b_cx_void(h);
    }
    if n == 0 {
        return 1;
    }
    d3b_x[7] = d3b_mix(d3b_x[7], a + we, n);
    d3b_x[6] = wadd(d3b_x[6], ovl_cx_nrec());
    d3b_x[5] = wadd(we, n);
    d3b_x[8] = wadd(d3b_x[8], 1);
    store64(h + D3B_WN, d3b_x[6]);
    store64(h + D3B_WH, d3b_x[7]);
    store64(h + D3B_WCN, d3b_x[8]);
    store64(h + D3B_WEND, d3b_x[5]);
    imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_WEND, 8), 1, 1, 0);
    return 1;
}

// The chunks' running hash (D3B_WH): from x, the n bytes of pr_fx's
// mapping at off mixed in by node/state_disk3_r3.tl's d3sf_mix (a word at a
// time, 4 MiB a call). The worker's runs over the write-set area from its
// start (from D3SF_H0) to each chunk's end, so the validator checks a chunk
// from the hash at the last one's end.
fn d3b_mix(x: u64, off: Off, n: Len) -> u64 {
    let m = pr_fxm();
    let y = x;
    let d = 0;
    let it = 0;
    while d < n && it < 64 fuel 64 {
        let k = n - d;
        if k > 4194304 {
            k = 4194304;
        }
        y = d3sf_mix(y, m, PR_FX_SZ, wadd(off, d), k);
        d = wadd(d, k);
        it = it + 1;
    }
    return y;
}

// The job's chunks void (the area's room ran out): D3B_WEND says so, and
// the write set is dumped whole at the job's end. 0.
fn d3b_cx_void(h: u64) -> u64 {
    d3b_x[4] = 2;
    ovl_cx_end();
    store64(h + D3B_WEND, D3B_WVOID);
    imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_WEND, 8), 1, 1, 0);
    return 0;
}

// node/import.tl's build loop after each transaction of a build whose root
// is deferred (imp_b_defer): in the worker's job with chunks, a chunk once enough records were written
// since the last one, the block's batched writes (exec/tempo.tl tp_bat)
// written back first.
fn ovl_pw_tick() -> u64 {
    if d3b_x[4] != 1 || (imp_px_on != 0 && ovl_d3w_on() == 0) {
        return 0;
    }
    if wadd(ovl_cx_dirty(), wadd(tp_ban, tp_ben)) < d3b_x[1] {
        return 0;
    }
    if tp_ban != 0 || tp_ben != 0 {
        if tp_bat_flush() != IfRes.Ok {
            return d3b_cx_void(pr_fxm());
        }
    }
    if ovl_cx_dirty() == 0 {
        return 0;
    }
    return d3b_chunk(pr_fxm());
}

// --- disk3 parallel verify / warm build hooks (TL_D3_PAR=1) ----------------
// Array-backed state (0 new scalar globals):
//   d3p_v[0]: 0 unread, 1 off, 2 on
//   d3p_v[1]: last d3w hand id handed for peer verify
var d3p_v: [u64; 8];
var d3p_kon: [u8; 16] = "TL_D3_PAR=";

fn ovl_d3w_on() -> u64 {
    if d3p_v[0] == 0 {
        if d3_env_num(bufaddr(d3p_kon), 10, 0, 0) == 1 {
            d3p_v[0] = 2;
        } else {
            d3p_v[0] = 1;
        }
    }
    if d3p_v[0] == 2 {
        return 1;
    }
    return 0;
}

fn ovl_d3w_open() -> u64 {
    if ovl_d3w_on() == 1 {
        return d3w_reserve(17);
    }
    return 0;
}

@total fn ovl_d3w_worker() -> u64 {
    return d3w_in_worker();
}

@total fn ovl_d3w_reserve(n: u64) -> u64 {
    let k = d3w_workers();
    if n < k {
        return n;
    }
    return k;
}

fn ovl_d3w_arm(slot: u64) -> u64 {
    let a = d3w_arm0(slot);
    if a == 0 {
        return 0;
    }
    d3w_park(a, 0);
    return 1;
}

fn ovl_d3w_claim(slot: u64) -> u64 {
    let a = d3w_unpark(slot);
    if a == 0 {
        return 0;
    }
    d3w_claim0(a);
    return 1;
}

fn ovl_d3w_forked(slot: u64, pid: u64) -> u64 {
    let a = d3w_unpark(slot);
    if a == 0 {
        return 0;
    }
    if pid >= 18446744073709547520 {
        d3w_unarm(a);
        return 0;
    }
    d3w_park(a, pid);
    return 1;
}

fn ovl_d3w_reaped(slot: u64) -> u64 {
    return d3w_reaped(slot);
}

fn ovl_d3w_hand(pd: u64) -> u64 {
    if ovl_d3w_on() == 0 || d3_inblk == D3InBlk.Open {
        return 0;
    }
    let x = d3_slot_of(pd);
    if x == D3_NONE - 1 {
        return 0;
    }
    if x != v3t_tip_slot() {
        if ovl_open(pd) != IfRes.Ok {
            return 0;
        }
    }
    let hd = d3w_hand(pd);
    if hd != 0 {
        d3p_v[1] = hd;
    }
    return hd;
}

fn ovl_d3w_hand_ok() -> u64 {
    return d3w_hand_ok(d3p_v[1]);
}

@run(report) @grant(decode) fn ovl_d3w_exec_v(hd_id: u64, w: u64) -> u64 {
    let hd = d3w_hand_of(hd_id);
    if hd == 0 {
        return 1;
    }
    let b = d3w_begin(hd);
    if b == 0 {
        return 1;
    }
    let rc = vpx_w_exec_body(w);
    state_abort();
    if d3w_end(b) == 0 {
        return 1;
    }
    return rc;
}

@run(report) @grant(wmbox) fn ovl_d3w_exec_b(hd_id: u64, w: u64) -> u64 {
    let hd = d3w_hand_of(hd_id);
    if hd == 0 {
        return 1;
    }
    let b = d3w_begin(hd);
    if b == 0 {
        return 1;
    }
    let rc = vpx_w_build_body(w);
    state_abort();
    if d3w_end(b) == 0 {
        return 1;
    }
    return rc;
}

// The take's check of the job's chunks (TL_D3_PWCH): 1 when the write set
// (wn bytes) is what they published (its hash) or they are void, else 0.
fn d3b_cx_take(h: u64, wn: u64) -> u64 {
    if d3b_cx_on() == 0 {
        return 1;
    }
    let we = load64(h + D3B_WEND);
    if we == D3B_WVOID {
        d3b_c[30] = wadd(d3b_c[30], 1);
        return 1;
    }
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    if load64(h + D3B_WGEN) != d3b_v[2] || we != wn || we > cap {
        d3b_c[31] = wadd(d3b_c[31], 1);
        return 0;
    }
    if d3b_sf_on() == 0 && d3b_mix(D3SF_H0, PR_FX_HDR + PR_FX_RAW, we) != load64(h + D3B_WH) {
        d3b_c[31] = wadd(d3b_c[31], 1);
        return 0;
    }
    d3b_c[28] = wadd(d3b_c[28], load64(h + D3B_WCN));
    d3b_c[29] = wadd(d3b_c[29], 1);
    return 1;
}

// --- the take (L) ---

// The end of the first item (the header) of the RLP list at p (n bytes):
// its offset, or n + 1 when malformed.
@span(p, n) fn d3b_hend(p: u64, n: u64) -> u64 {
    if n < 2 {
        return wadd(n, 1);
    }
    let b0 = mem_ld8(p, n, 0);
    let o = 1;
    if b0 < 192 {
        return wadd(n, 1);
    }
    if b0 > 247 {
        o = wadd(1, b0 - 247);
    }
    if o >= n {
        return wadd(n, 1);
    }
    let b = mem_ld8(p, n, o);
    if b < 192 {
        return wadd(n, 1);
    }
    if b <= 247 {
        return wadd(wadd(o, 1), b - 192);
    }
    let ll = b - 247;
    if ll > 4 || wadd(o, ll) >= n {
        return wadd(n, 1);
    }
    let l = 0;
    let i = 0;
    while i < ll && i < 4 fuel 4 {
        let q = wadd(wadd(o, 1), i);
        if q >= n {
            return wadd(n, 1);
        }
        l = wadd(wmul(l, 256), mem_ld8(p, n, q));
        i = i + 1;
    }
    return wadd(wadd(wadd(o, 1), ll), l);
}

// 1 when the bodies (the bytes past the header item) of the blocks at a
// (na bytes) and b (nb bytes) are the same bytes, else 0.
@span(a, na, b, nb) fn d3b_bsame(a: u64, na: u64, b: u64, nb: u64) -> u64 {
    let ea = d3b_hend(a, na);
    let eb = d3b_hend(b, nb);
    if ea > na || eb > nb {
        return 0;
    }
    let bn = na - ea;
    if bn != nb - eb {
        return 0;
    }
    return mem_eq(mem_sl(a, na, ea, bn), mem_sl(b, nb, eb, bn), bn);
}

// The finished job's block on parent (ovl_kid_take, L): the header with
// the worker's roots and gas over the selection kept at the post, the body
// the worker executed, then the child's take (load, r3's root, seal). 1,
// else 0 (the proposal builds in this process).
@grant(decode) @span(parent, 32) fn d3b_take(parent: u64) -> u64 {
    let ok = d3b_take1(parent);
    if ok == 0 && d3b_sf_on() == 1 {
        d3b_sf_void();                             // a refused take's chunks
    }
    return ok;
}

@grant(decode) @span(parent, 32) fn d3b_take1(parent: u64) -> u64 {
    let t0 = r3s_now();
    d3b_tkw = 0;
    let f0 = vg_minflt();
    let h = pr_fxm();
    let te = load64(h + D3B_TE);
    if t0 > te {
        d3b_c[14] = wadd(d3b_c[14], wsub(t0, te) / 1000);
    }
    if d3q_tsel() == 0 {
        d3b_tkw = 1;
        return 0;                              // TL_D3_PWSEL: an entry the worker selected changed since
    }
    let n = d3b_v[7];
    let len0 = load64(h + D3B_LEN);
    let wn = load64(h + 24);
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    if n == 0 || n > PR_MAXTX || len0 > PR_FX_RAW || wn > cap || d3w_hand_ok(d3b_v[4]) == 0 {
        d3b_tkw = 2;
        return 0;
    }
    if d3b_cx_take(h, wn) == 0 {
        d3b_tkw = 3;
        return 0;
    }
    pr_init();
    state_abort();
    if ovl_open(parent) != IfRes.Ok {
        d3b_tkw = 4;
        return 0;
    }
    // P's record and the beneficiary as at the post
    imp_have_parent = 1;
    mem_copy(imp_p_hash, h + D3B_PH, 32);
    mem_copy(imp_p_state_root, h + D3B_PS, 32);
    imp_p_number = load64(h + D3B_PR);
    imp_p_ms = load64(h + D3B_PR + 8);
    imp_p_gas_limit = load64(h + D3B_PR + 16);
    imp_p_gas_used = load64(h + D3B_PR + 24);
    imp_p_base_fee = load64(h + D3B_PR + 32);
    imp_p_excess = load64(h + D3B_PR + 40);
    imp_p_blob_used = load64(h + D3B_PR + 48);
    let ts = d3b_v[8];
    pr_fee_own(ts, 1);
    if vt_fee_recipient != 0 {
        mem_copy(bufaddr(d3b_fr), vt_fee_recipient, 20);
    }
    if mem_eq(bufaddr(d3b_fr), h + D3B_FR, 20) == 0 {
        vt_rewind();
        d3b_tkw = 5;
        return 0;
    }
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        pr_sel[k] = d3b_sel[k];
        k = k + 1;
    }
    pr_nsel = n;
    let cut = load64(h + D3B_CUT);
    if cut >= n {
        vt_rewind();
        d3b_tkw = 6;
        return 0;
    }
    let same = 0;
    let len = 0;
    if cut == 0 {
        // the header with the worker's roots; its body the bytes it executed
        let lb = pr_block(ts, d3b_v[9], bufaddr(pr_zero), mem_sl(h, PR_FX_SZ, D3B_TR, 32), mem_sl(h, PR_FX_SZ, D3B_RR, 32), mem_sl(h, PR_FX_SZ, D3B_BL, 256), load64(h + D3B_GAS));
        len = lb;
        let l0 = len0;
        if lb > 0 && lb <= PR_CAP && lb <= PR_FX_RAW && l0 <= PR_FX_RAW {
            same = d3b_bsame(mem_sl(pr_bufm(), PR_CAP, 0, lb), lb, mem_sl(h, PR_FX_SZ, PR_FX_HDR, l0), l0);
        }
    } else {
        // the deadline cut its last transactions: the posted block made
        // again, its body the bytes the worker executed (the same when no
        // pool entry changed since; its header is the take's, whose
        // consensus context a job posted before its call, TL_D3_PWE, did
        // not have, so the whole block never matched there), then the
        // executed prefix, its transactions root here
        let l0 = pr_block(ts, d3b_v[9], bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
        if l0 > 0 && l0 <= PR_CAP && len0 <= PR_FX_RAW {
            same = d3b_bsame(mem_sl(pr_bufm(), PR_CAP, 0, l0), l0, mem_sl(h, PR_FX_SZ, PR_FX_HDR, len0), len0);
        }
        if same == 1 {
            pr_nsel = n - cut;
            same = 0;
            if pr_root(ts, d3b_v[9]) == 0 {
                len = pr_block(ts, d3b_v[9], bufaddr(pr_zero), bufaddr(pr_txroot), mem_sl(h, PR_FX_SZ, D3B_RR, 32), mem_sl(h, PR_FX_SZ, D3B_BL, 256), load64(h + D3B_GAS));
                if len > 0 && len <= PR_FX_RAW {
                    same = 1;
                }
            }
        }
    }
    if same != 1 || len == 0 || len > PR_FX_RAW || len > PR_CAP {
        vt_rewind();
        d3b_tkw = 7;
        if cut > 0 {
            d3b_tkw = 9;                           // (a deadline cut's posted block made again)
        }
        return 0;
    }
    let pb = mem_sl(pr_bufm(), PR_CAP, 0, len);
    let dl = dec_lazy;
    dec_lazy = 1;
    let de = vt_decode(pb, len);
    dec_lazy = dl;
    if de != 0 {
        vt_rewind();
        d3b_tkw = 8;
        return 0;
    }
    let hdr = fld(0, 0);
    let num = imp_u(hdr, I_NUMBER);
    store64(h + 320, num);
    store64(h + 328, imp_ms(hdr));
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), pb, len);
    store64(h + 16, len);
    if d3b_sf_on() == 1 {
        ovl_pw_feed();                             // the last chunk
        if load64(h + D3B_WEND) != D3B_WVOID {
            d3k_sfg = d3b_v[2];                    // the take loads through d3sf_load
        }
    }
    let ok = d3q_ttail(h, parent);             // ovl_kid_take, or left open for node/pipe_d3q.tl
    d3k_sfg = 0;
    if ok != 1 {
        d3b_tkw = 10;
    }
    d3q_took(ok);
    if ok == 1 {
        d3b_c[3] = wadd(d3b_c[3], 1);
        d3b_c[18] = wadd(d3b_c[18], pr_nsel);
        if cut > 0 {
            d3b_c[6] = wadd(d3b_c[6], 1);
        }
        let ex = load64(h + D3B_TX);
        d3b_c[11] = wadd(d3b_c[11], ex);
        d3b_c[12] = wadd(d3b_c[12], load64(h + D3B_TB));
        d3b_c[13] = wadd(d3b_c[13], wadd(load64(h + D3B_TD), load64(h + D3B_TW)));
        d3b_c[16] = wadd(d3b_c[16], load64(h + D3B_FL));
        d3b_c[19] = wadd(d3b_c[19], load64(h + D3B_RD));
        d3b_c[20] = wadd(d3b_c[20], load64(h + D3B_RD + 8));
        d3b_c[21] = wadd(d3b_c[21], load64(h + D3B_RD + 16));
        d3b_c[22] = wadd(d3b_c[22], wsub(te, load64(h + D3B_TG)) / 1000);
        d3b_c[24] = wadd(d3b_c[24], load64(h + D3B_BO));
        d3b_c[25] = wadd(d3b_c[25], d3k_tk[0]);
        d3b_c[26] = wadd(d3b_c[26], d3k_tk[1]);
        d3b_c[27] = wadd(d3b_c[27], d3k_tk[2]);
        let tg = load64(h + D3B_TG);
        let tp = load64(h + D3B_TP);
        if tg > tp {
            d3b_c[10] = wadd(d3b_c[10], wsub(tg, tp) / 1000);
        }
        // the worker's execution per transaction (pr_end's estimate)
        if pr_nsel >= PR_EST_MIN {
            let xs = wmul(ex, 1000) / pr_nsel;
            if pr_xns == 0 {
                pr_xns = xs;
            } else {
                pr_xns = wadd(wmul(pr_xns, 3), xs) / 4;
            }
        }
    } else {
        d3b_c[4] = wadd(d3b_c[4], 1);
    }
    d3b_c[15] = wadd(d3b_c[15], wsub(r3s_now(), t0) / 1000);
    d3b_c[17] = wadd(d3b_c[17], wsub(vg_minflt(), f0));
    return ok;
}

// The finished job's block on parent (pr_fx_take): d3b_take.
@span(parent, 32) fn ovl_pw_take(parent: u64) -> u64 {
    return d3b_take(parent);
}

// The worker's failures, by the live job's D3B_WHY (L, pr_fx_take).
fn ovl_pw_failed() -> u64 {
    let h = pr_fxm();
    let qw = d3q_failed();                     // TL_D3_PWSEL: a replica the worker refused resyncs
    d3b_c[5] = wadd(d3b_c[5], 1);
    let w = load64(h + D3B_WHY);
    // PWF <parent number + 1> why=<D3B_WHY> sel=<D3Q_WWHY, 11: read the parent's hash>
    put('P');
    put('W');
    put('F');
    put(' ');
    put_num(wadd(load64(h + D3B_PR), 1));
    put(' ');
    put('w');
    put('=');
    put_num(w);
    put(' ');
    put('s');
    put('=');
    put_num(qw);
    put(10);
    if w == 4 {
        d3b_c[7] = wadd(d3b_c[7], 1);
    }
    return 0;
}

// 0..31 d3b_c; 32..47 the feed's counters (node/state_disk3_r3.tl
// d3sf_stat 0..15); 48 1 when L feeds the chunks (TL_D3_PWCH, TL_D3SF).
@total fn ovl_pw_stat(i: u64) -> u64 {
    if i < 32 {
        return d3b_c[i];
    }
    if i < 48 {
        return d3sf_stat(i - 32);
    }
    if i == 48 && d3b_sf[0] == 1 {
        return 1;
    }
    return 0;
}
unitless d3k_s_ms "a sum of the build children's store reads (d3r_stat 1), a count, not milliseconds";
