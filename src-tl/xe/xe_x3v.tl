// xe_x3v.tl: xe's verify, on by default with TL_XE=3 in a STATE_FILES=xe
// build (TL_XE_VERIFY=0 keeps the generic import): a peer's block verified
// through xe's kernel, and xe's cache (xe_x3.tl) kept across it. Prefix
// x3v_.
//
// node/voter.tl vt_apply imports a block (decode, header and body checks,
// the senders as hints from the mempool and the recovery workers, then
// node/import.tl imp_execute with every root checked). Around its
// imp_execute:
//   xe_vfy_begin  the block's leading run of 0x76 transactions (at most
//                 PR_MAXTX) copied into records of their own (x3_srec,
//                 x3_sraw: a ref is the block position), each sender the
//                 hint's when the import has one; then what xe_x3.tl's
//                 x3_hot does for a selection in arrival order
//                 (TL_XE3_ARRIVAL=1): the records completed (x3_prep: the
//                 walk, the senders still missing in one batched recovery,
//                 the replay hashes and seen keys, indexes and columns), the
//                 cold cells filled, the ring and seen entries read
//                 (x3_ring_need: a live replay hash refuses its candidate),
//                 and the kernel run over the candidates in block order
//                 until the first one it does not run to a plain success
//                 (XE_SLOW, invalid, a revert taken back, a gas limit past
//                 the block's gas left): the hot segment is the block's
//                 leading h transactions, the import armed to write them.
//                 The block's facts are its header's (timestamp, base fee,
//                 gas limit, beneficiary), which imp_header_parent checked
//                 against the parent before. The senders x3_prep recovered
//                 become the import's hints.
//   the import    imp_execute1's plain verify branch (xok 2) asks
//                 xe_hot_put after exec_block_begin: the segment's writes,
//                 its receipts at 0 .. h - 1, gas and lanes, as on the
//                 leader; its own loop starts at position h (xe_hot_skip)
//                 and runs the rest generically, so a transaction the
//                 kernel refused is the generic path's, with its code; the
//                 gas used, receipts root, bloom and state root are then
//                 compared with the header's as for any block: a mismatch
//                 refuses the block with the generic path's code. When the
//                 import is not that branch (TL_PAR workers, staged
//                 receipts, per-transaction write-back) nothing is written
//                 and the import runs every transaction (the cache dropped).
//   xe_vfy_end    the block imported: the cache follows what the rest of
//                 the block wrote (x3_after1: the ring slots from the
//                 kernel's pointer to the node's, then each cached cell the
//                 block's journal shows written after the segment, x3_inv)
//                 and reflects the block (x3_tag its digest), so the next
//                 proposal on it, or the next peer block on it, keeps the
//                 warm cache instead of dropping it. Refused: the cache is
//                 left unkept (dropped at its next use) and an XV line says
//                 why ("XV <number> refused code=<import code> hot=<h>
//                 n=<transactions>").
// The cache is used only when it reflects the block's parent (x3_tag);
// otherwise it is dropped first (x3_drop) when the block has candidates, as
// a proposal on another parent drops it. A block with no candidate on a
// cache that reflects its parent still arms an empty segment, so the cache
// follows it. With TL_XE=4 as with TL_XE=3: a peer block's receipts are
// built on L (the sealer builds only the leader's), after any answer the
// sealer still owes is waited out (xe_x4.tl x4_unpend). Not while xe's own proposal runs (xe_pipe.tl
// xpp_busy: the blocks a proposal imports itself take the generic import),
// on forks other than T12 to T15, in a zone, or with TL_PAR workers.
// Counters on the XP line (xe_glue.tl) with the verify on: xv_blk= (peer
// blocks whose leading segment ran on the kernel), xv_hot= and xv_gen=
// (their transactions on the kernel and on the generic path), xv_keep=
// (blocks the cache followed: x3_tag moved to a block the node imported),
// xv_drop= (drops for a verified block), xv_bad= (refused after a segment
// ran), xv_fall= (blocks the import's branch kept off the kernel),
// xv_us= (us in xe_vfy_begin and xe_vfy_end, all blocks).

@deterministic;

var x3v_k1: [u8; 16] = "TL_XE_VERIFY=";
// xe's verify switch, read once (x3v_enabled): Unread until the first
// read, then Off or On for the life of the process.
machine X3vOn {
    Unread, Off = 1, On = 2;
    Unread -> Off;
    Off -> On;
}
var x3v_on: X3vOn;
var x3v_log: u64;                  // TL_XE_VERIFY=2: an XVB line a block (its phases' us)
var x3v_t: [u64; 8];               // this block's phase clocks (x3v_note)
var x3v_seq: u64;                  // records made: each one's XR_POS, so no older mark matches it
var x3v_nb: u64;                   // the block's transactions
var x3v_n_blk: u64;
var x3v_n_hot: u64;
var x3v_n_gen: u64;
var x3v_n_keep: u64;
enum X3vImp {
    Run, // the import runs the kernel
    Keep, // this import only follows the cache (x3v_keep: no kernel run)
}
var x3v_kp: X3vImp;
var x3v_n_drop: u64;
var x3v_n_bad: u64;
var x3v_n_fall: u64;
var x3v_u: u64;
var x3v_w: [u8; 64] = "xv_blk xv_hot xv_gen xv_keep xv_drop xv_bad xv_fall xv_us ";

// node/state_disk3_pftx.tl d3pf_block: the leading hot transactions
// xe_vfy_begin already executed for the open verify import (0 elsewhere),
// so block-begin prefetch skips them instead of reading keys they already
// handled.
@total fn xe_vfy_pf_skip() -> u64 {
    if x3_vm == 1 && x3_arm == X3Arm.Armed {
        return x3_h;
    }
    return 0;
}

// node/voter.tl vt_node_block: 1 when a peer block's transactions are kept
// as their bytes at its arrival (codec.tl dec_lazy 1): with xe's verify on,
// unless TL_XE_VEAGER=1 (the whole decode at arrival, as before; read
// once). The kernel copies its hot run's raw bytes (x3v_put) and the
// generic rest decodes where it runs.
// Read once (xe_vfy_lazy), as X3vOn.
machine X3vLz {
    Unread, Off = 1, On = 2;
    Unread -> Off;
    Off -> On;
}
var x3v_lz: X3vLz;
var x3v_k2: [u8; 16] = "TL_XE_VEAGER=";
fn xe_vfy_lazy() -> u64 {
    if x3v_lz == X3vLz.Unread {
        x3v_lz = X3vLz.Off;
        if x3v_enabled() == 1 && xe_getenv(bufaddr(x3v_k2), 13) != 1 {
            x3v_lz = X3vLz.On;
        }
    }
    if x3v_lz == X3vLz.On {
        return 1;
    }
    return 0;
}

// 1 when xe's verify is on (read once): by default with TL_XE=3 and 4, the
// generic import with any other TL_XE; TL_XE_VERIFY=0 keeps the generic import, 1 turns the
// verify on, 2 on with an XVB line a block (x3v_xvb).
fn x3v_enabled() -> u64 {
    if x3v_on == X3vOn.Unread {
        x3v_on = X3vOn.Off;
        let d = 0;
        let m = imp_env(bufaddr(xe_k1), 6, 0);
        if m == 3 || m == 4 {
            d = 1;                   // TL_XE=3's and TL_XE=4's default
        }
        let v = imp_env(bufaddr(x3v_k1), 13, d);
        if v == 1 || v == 2 {
            x3v_on = X3vOn.On;
        }
        if v == 2 {
            x3v_log = 1;
        }
    }
    if x3v_on == X3vOn.On {
        return 1;
    }
    return 0;
}

// Block transaction t (a pool slot of the decoded block) copied into
// position k's raw cell when it is a 0x76 transaction of at most XSV_RAWC
// bytes: its length, else 0.
fn x3v_put(k: u64, t: u64) -> u64 {
    let kind = pool_k(t);
    if kind == FieldKind.TxL {
        let m = pool_l(t);
        let q = pool_span(t, m);
        if rlp_hdr(q, wadd(q, m)) != 0 || rd_list == 1 || rd_off < q {
            return 0;                // a legacy list (or no header): not a 0x76 transaction
        }
        let hl = rd_off - q;
        if hl >= m {
            return 0;
        }
        let n1 = m - hl;
        return x3v_cp(k, mem_sl(q, m, hl, n1), n1);
    }
    if kind == FieldKind.Tx {
        let r = dec_tx_raw(t);
        if r >= POOL {
            return 0;
        }
        let n2 = pool_l(r);
        return x3v_cp(k, pool_span(r, n2), n2);
    }
    return 0;
}

// The n bytes at src into position k's raw cell when they are a 0x76
// transaction xe's walk takes: n, else 0.
@span(src, n) fn x3v_cp(k: u64, src: u64, n: u64) -> u64 {
    if n < 2 || n > XSV_RAWC || n > XFE_MAXRAW || k >= PR_MAXTX {
        return 0;
    }
    if load8(src) != 0x76 {
        return 0;
    }
    mem_copy(mem_sl(x3_vrawm(), X3_VWB, XSV_RAWC * k, n), src, n);
    return n;
}

// The block's leading 0x76 run (from pool slot t0, n transactions) into
// the verify records: each record zeroed, its raw length, a fresh XR_POS,
// and its sender when the import holds a hint for it. Their count.
fn x3v_load(t0: u64, n: u64) -> u64 {
    let hinted = 0;
    if n <= IMP_MAX_TX && imp_hint_n == n {
        hinted = 1;
    }
    let hb = imp_hint_m();
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        let len = x3v_put(k, wadd(t0, k));
        if len == 0 {
            break;
        }
        let x = x3_srec(k);
        hd_zero(x, XR_SZ);
        x3v_seq = wadd(x3v_seq, 1);
        store64(x + XR_POS, x3v_seq);
        xr_set_len(x, len, 0);
        xr_set_idx(x, XR_NOIDX, XR_NOIDX);
        let f = 0;
        if hinted == 1 {
            let hk = mem_sl(hb, IMP_HINT_BYTES, wmul(k, 21), 21);
            if load8(hk) == 0 {
                hd_copy(mem_sl(x, XR_SZ, XR_SENDER, 20), mem_sl(hk, 21, 1, 20), 20);
                f = XR_F_SENDER;
            }
        }
        xr_set_colf(x, XR_NOCOL, XR_NOCOL, f);
        k = k + 1;
    }
    return k;
}

// The hot segment's senders (its records') as the import's hints, so its
// sender loop recovers none of them again; with no hints yet, every other
// transaction marked as having none (n the block's transactions).
fn x3v_hints(n: u64, h: u64) -> u64 {
    if n > IMP_MAX_TX || h > n || h > PR_MAXTX {
        return 0;
    }
    let hb = imp_hint_m();
    if imp_hint_n != n {
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            store8(mem_sl(hb, IMP_HINT_BYTES, wmul(k, 21), 21), 1);
            k = k + 1;
        }
        imp_hint_n = n;
    }
    let i = 0;
    while i < h fuel PR_MAXTX {
        let hk = mem_sl(hb, IMP_HINT_BYTES, wmul(i, 21), 21);
        if load8(hk) != 0 {
            store8(hk, 0);
            hd_copy(mem_sl(hk, 21, 1, 20), mem_sl(x3_rec(i), XR_SZ, XR_SENDER, 20), 20);
        }
        i = i + 1;
    }
    return 0;
}

// x3_drop for a verified block, counted as xv_drop (not the XP line's
// x3_drop, the proposals' own): 1, else 0.
fn x3v_drop() -> u64 {
    let d0 = x3_n_drop;
    let ok = x3_drop();
    x3v_n_drop = wadd(x3v_n_drop, wsub(x3_n_drop, d0));
    x3_n_drop = d0;
    return ok;
}

// The kernel over the block's first n positions (their records loaded),
// on the cache when ok (it reflects the block's parent), else on a dropped
// one; arrival order (x3_arr 1). The hot segment's length (x3_h), the
// import armed by xe_vfy_begin when the cache is kept (x3_live).
// Phase i's clock (TL_XE_VERIFY=2's XVB line): 1 records loaded, 2
// completed, 3 cells filled, 4 ring and seen read, 5 kernel and keys.
@pre(i < 8) fn x3v_note(i: u64) -> u64 {
    if x3v_log == 1 {
        x3v_t[i] = imp_now_us();
    }
    return 0;
}

fn x3v_hot(n: u64, hf: Hardfork, ok0: u64) -> u64 {
    let ok = ok0;
    let k = 0;
    let step = 0;
    while step < 129 && k < n fuel 129 {
        step = step + 1;
        let c = x3_prep(k, n, hf);
        if c == 0 {
            break;
        }
        k = wadd(k, c);
    }
    x3v_note(2);
    let m = 0;
    let i = 0;
    let stop0 = 0;
    while i < n && i < PR_MAXTX && stop0 == 0 fuel PR_MAXTX {
        if x3_rsn[i] == 0 {
            let xc = x3_rec(i);
            let tok = xr_token_col(xc);
            let ftk = xr_fee_col(xc);
            if tok >= XE_NTOK || ftk >= XE_NTOK {
                x3_rsn[i] = X3_W_IDX;
            } else if x3_toks(tok, ftk) == 0 {
                x3_rsn[i] = X3_W_FEE;
            } else {
                m = wadd(m, 1);
            }
        }
        if x3_rsn[i] != 0 {
            stop0 = 1;                // the leading run only
        }
        i = i + 1;
    }
    if ok == 0 && m == 0 {
        return 0;                    // nothing to run, no cache to follow: the generic import alone
    }
    x3_valid = 0;                    // the arenas change from here until the block imports
    if ok == 0 {
        ok = x3v_drop();
    } else if m > 0 && x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        ok = x3v_drop();
    }
    // (x3v_begin runs with the cache unkept and x3v_load only drops it)
    if ok == 0 || x3_live == X3Live.Live {
        return 0;
    }
    x3_live = X3Live.Live;
    if m == 0 {
        return 0;                    // an empty segment: the cache follows the block
    }
    if xn_pf_on() == 1 {
        x3_pf_block(n);
    }
    let stop = 0;
    let nc = 0;
    let i1 = 0;
    while i1 < n && i1 < PR_MAXTX fuel PR_MAXTX {
        if x3_rsn[i1] == 0 && stop == 1 {
            x3_rsn[i1] = X3_W_AFTER;
        }
        let ia = i1 + 8;
        if ia < n && ia < PR_MAXTX {
            x3_fpf(ia, 0);
        }
        let ib = i1 + 4;
        if ib < n && ib < PR_MAXTX {
            x3_fpf(ib, 1);
        }
        let ic = i1 + 2;
        if ic < n && ic < PR_MAXTX {
            x3_fpf(ic, 2);
        }
        if x3_rsn[i1] == 0 {
            let r = x3_rec(i1);
            let s = xr_sender_idx(r);
            let d = xr_recip_idx(r);
            let tk = xr_token_col(r);
            let fc = xr_fee_col(r);
            let w = 0;
            if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
                w = X3_W_IDX;
            } else if x3_acc(s) == 0 || x3_acc(d) == 0 {
                w = X3_W_READ;
            } else if (x3_mark(r) & X3_MNOFT) != 0 && x3_utok(s) == 0 {
                w = X3_W_UTOK;
            } else if x3_bal(fc, s) == 0 || x3_bal(tk, s) == 0 || x3_bal(tk, d) == 0 {
                w = X3_W_READ;
            }
            x3_rsn[i1] = w;
            if w == 0 && nc < PR_MAXTX {
                x3_cand[nc] = i1;
                nc = wadd(nc, 1);
            }
        }
        if x3_rsn[i1] != 0 {
            stop = 1;
        }
        i1 = i1 + 1;
    }
    x3v_note(3);
    if nc > 0 {
        x3r_step();
        let tr0 = imp_now_us();
        let nk = x3_ring_need(nc);
        let tr1 = imp_now_us();
        if tr1 > tr0 {
            x3_u_rf = wadd(x3_u_rf, tr1 - tr0);
        }
        if nk == XE_U64 {
            x3_live = X3Live.Off;             // a value did not read: no segment, the cache unkept
            return 0;
        }
        nc = nk;
    }
    x3_n_rfn = wadd(x3_n_rfn, x3_l_rfn);
    x3_m = nc;
    x3v_note(4);
    let mm = xe_mm();
    let wsb = xe_wsm();
    let gl = x3_gl;
    let shared = gl / 10;
    if hf_at(hf, Hardfork.T4) {
        shared = 0;
    }
    let left = wsub(gl, shared);
    x3_ptr0 = load64(xe_misc() + XM_PTR);
    let cov = x4_covered();
    let gc = x3_gc;
    if gc != 0 {
        if x3_ring_cov(gc) == 1 {
            cov = 1;
        }
    }
    let gas = 0;
    let h = 0;
    let j = 0;
    stop = 0;
    while j < nc && j < PR_MAXTX && h <= j && stop == 0 fuel PR_MAXTX {
        let pk = x3_cand[j];
        if pk >= PR_MAXTX {
            x3_live = X3Live.Off;             // (never: a candidate is a block position) no segment, the cache unkept
            return 0;
        }
        let r2 = x3_rec(pk);
        if pk != j || load64(r2 + XR_GAS) > left {
            stop = 1;                // (pk: the candidates are the block's leading positions) the rest generic
        } else {
            let j1 = wadd(j, 8);
            if j1 < nc && j1 < PR_MAXTX && x3_cand[j1] < PR_MAXTX {
                xe_pf_tx(mm, x3_rec(x3_cand[j1]));
            }
            let j2 = wadd(j, 24);
            if j2 < nc && j2 < PR_MAXTX && x3_cand[j2] < PR_MAXTX {
                xe_pf_rec(x3_rec(x3_cand[j2]));
            }
            let p = load64(xe_misc() + XM_PTR);
            if p >= XE_RN {
                x3_live = X3Live.Off;         // (never: the ring pointer is below XE_RN) no segment, the cache unkept
                return 0;
            }
            let pq = p + 8;
            if pq >= XE_RN {
                pq = pq - XE_RN;
            }
            if pq < XE_RN {
                xe_pf_ring(mm, pq);
            }
            let x = x3_tsp(h);
            hd_copy(x + X3_TOLD, xe_ring(p), 32);
            store64(x + X3_TEXP, load64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8)));
            store64(x + X3_TPOS, p);
            let sz = 0;
            if cov == 1 {
                let kf = xe_seen_kfind(mm, r2 + XR_REPLAY);
                if kf > XE_SCAP && kf != XE_SRUN {
                    sz = 1;
                }
            }
            store64(x + X3_TCF, sz);
            let cl = x3_cell(h);
            xe_tx1(mm, r2, cl, wsb, 0);
            let cw = load64(cl);
            let st = XeStat(cw & 255);
            if st != XeStat.Ok {
                if st == XeStat.Revert {
                    x3_n_rev = wadd(x3_n_rev, 1);
                    if x3_undo(r2, cl, wsb, x) == 0 {
                        x3_live = X3Live.Off;     // the arenas are not the node's: no segment, the cache unkept
                        return 0;
                    }
                }
                stop = 1;
            } else {
                let used = cw >> 8;
                left = wsub(left, used);
                gas = wadd(gas, used);
                let s2 = xr_sender_idx(r2);
                let d2 = xr_recip_idx(r2);
                let tk2 = xr_token_col(r2);
                let fc2 = xr_fee_col(r2);
                if s2 < XI_MAX && d2 < XI_MAX && tk2 < XE_NTOK && fc2 < XE_NTOK {
                    x3_dirty(fc2, s2);
                    x3_dirty(tk2, d2);
                    if tk2 != fc2 {
                        x3_dirty(tk2, s2);
                    }
                    x3_fu[fc2] = 1;
                }
                h = wadd(h, 1);
            }
        }
        j = j + 1;
    }
    x3_h = h;
    x3_gas = gas;
    x3_ptr1 = load64(xe_misc() + XM_PTR);
    x3_keys(h);
    return h;
}

// node/voter.tl vt_apply, before the block's imp_execute (its header at
// pool slot hdr, decoded into slot 0): with TL_XE=3 and the verify on,
// the block's leading hot run on the kernel and the import armed to write
// it. The segment's length (0: the import runs every transaction).
fn xe_vfy_begin(hdr: u64) -> u64 {
    x3_vm = 0;
    x3_arm = X3Arm.Off;
    xe_init();
    if xe_mode != 3 || xpp_busy == 1 {
        return 0;
    }
    let en = x3v_enabled();
    // TL_XE=4: a peer block's receipts are L's, as under TL_XE=3 (xe_x3.tl
    // xe_hot_put keeps its receipts loop with x3_vm), so the sealer must
    // be idle first: an answer a refused seal left pending is waited out
    // before the import writes the kept receipts Z shares (xe_x4.tl)
    x4_unpend();
    x4s_at(2);                       // TL_XE_S: the state process at the block's parent (xe_x4.tl), before the cache is used
    if en == 0 {
        x3v_keep(hdr);               // the cache follows the block, its segment 0
        return 0;
    }
    x3_init();
    if x3_live == X3Live.Live {
        return 0;                    // (never: a proposal's cache between its x3_hot and x3_sealed)
    }
    let t0 = imp_now_us();
    let h = x3v_begin(hdr);
    x3v_u = wadd(x3v_u, wsub(imp_now_us(), t0));
    return h;
}

// Without the kernel's verify (TL_XE_VERIFY=0, or TL_XE=4): a peer's
// block on the block the cache reflects (x3_tag) is imported with the cache
// live and a segment of 0, as a proposal with no hot segment is
// (xe_x3.tl x3_keep0): the import's xe_hot_put sets the journal's mark at
// the block's start, and xe_vfy_end follows the block's ring slots and
// journal (x3_after1) and tags the cache with it. So a validator that does
// not lead every block keeps a warm cache, and under TL_XE=4 exact ring
// and seen tables (x4_covered), across the blocks others build; it drops
// them only when it proposes on a block the cache does not reflect. The
// import's plain verify branch only, the cache's own fork (x3_fk) and
// ring pointer the node's; otherwise nothing (the cache keeps its tag).
fn x3v_keep(hdr: u64) -> u64 {
    if x3_valid == 0 || x3_live == X3Live.Live {
        return 0;
    }
    if imp_px_w != 0 || imp_pa_on != 0 || imp_rq == 1 || imp_wb_tx == 1 || imp_build != 0 {
        return 0;
    }
    let ts = imp_u(hdr, I_TIMESTAMP);
    let hf = imp_hf_at(ts);
    let fk = na_tempo(hf);
    if fork_before(fk, Fork.T12) || fork_after(fk, Fork.T15) || gas_zone != 0 || hf_num(hf) >= 4294967296 || fork_isnt(fk, x3_fk) {
        return 0;
    }
    let inner = imp_inner(hdr);
    let pf = fld(inner, I_PARENT);
    if pool_l(pf) != 32 || mem_eq(bufaddr(x3_tag), pool_span(pf, 32), 32) == 0 {
        return 0;
    }
    if x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        return 0;
    }
    let cn = x3_s(X3_SCN);
    hd_zero(cn, 32);
    let bfl = fld(inner, I_BENEFICIARY);
    if pool_l(bfl) == 20 {
        mem_copy(mem_sl(cn, 32, 12, 20), pool_span(bfl, 20), 20);
    }
    x3_blk_at(ts, imp_u(hdr, I_BASE_FEE), imp_u(hdr, I_GAS_LIMIT));
    x3_h = 0;
    x3_m = 0;
    x3_cut = 0;
    x3_gas = 0;
    x3_jset = X3Jset.Off;
    x3_l_rfn = 0;
    x3_l_fill = 0;
    x3_l_inv = 0;
    x3_l_ring = 0;
    x3v_nb = 0;
    x3_vm = 1;
    x3_live = X3Live.Live;
    x3_arm = X3Arm.Armed;                      // the import's xe_hot_put sets the journal's mark (h 0)
    x3v_kp = X3vImp.Keep;
    return 0;
}

@state(x3_live, X3Live.Off)
fn x3v_begin(hdr: u64) -> u64 {
    x3_h = 0;
    x3_m = 0;
    x3_cut = 0;
    x3_gas = 0;
    x3_jset = X3Jset.Off;
    x3_l_rfn = 0;
    x3_l_fill = 0;
    let txs = fld(0, B_TXS);
    let n = pool_l(txs);
    let t0 = pool_v(txs);
    x3v_nb = n;
    if n > IMP_MAX_TX {
        return 0;
    }
    // the import's plain verify branch only (node/import.tl imp_execute1's
    // xok 2): no TL_PAR workers, staged receipts or per-transaction
    // write-back
    if imp_px_w != 0 || imp_pa_on != 0 || imp_rq == 1 || imp_wb_tx == 1 || imp_build != 0 {
        x3v_n_fall = wadd(x3v_n_fall, 1);
        return 0;
    }
    let ts = imp_u(hdr, I_TIMESTAMP);
    let hf = imp_hf_at(ts);
    let fk = na_tempo(hf);
    if fork_before(fk, Fork.T12) || fork_after(fk, Fork.T15) || gas_zone != 0 || hf_num(hf) >= 4294967296 {
        x3v_n_fall = wadd(x3v_n_fall, 1);
        return 0;
    }
    let inner = imp_inner(hdr);
    let pf = fld(inner, I_PARENT);
    let ok = 0;
    if x3_valid == 1 && pool_l(pf) == 32 && mem_eq(bufaddr(x3_tag), pool_span(pf, 32), 32) == 1 {
        ok = 1;
    }
    if fork_isnt(fk, x3_fk) {
        ok = 0;                      // the facts depend on the fork
        x3_valid = 0;
        x3_fk = fk;
    }
    gas_set_fork(FORK_OSAKA, fk);
    xe_fe_cfg(imp_chain, gp(GP_TX), gp(GP_TX_DATA_ZERO), gp(GP_TX_FLOOR_PER_TOKEN), HD_EXP_GAS);
    let cn = x3_s(X3_SCN);
    hd_zero(cn, 32);
    let bfl = fld(inner, I_BENEFICIARY);
    if pool_l(bfl) == 20 {
        mem_copy(mem_sl(cn, 32, 12, 20), pool_span(bfl, 20), 20);
    }
    x3_blk_at(ts, imp_u(hdr, I_BASE_FEE), imp_u(hdr, I_GAS_LIMIT));
    x3_ser = wadd(x3_ser, 1);
    x3_dn = 0;
    let t = 0;
    while t < 4 fuel 4 {
        x3_fu[t] = 0;
        t = t + 1;
    }
    x3_vm = 1;
    let w = 0;
    while w < 8 fuel 8 {
        x3v_t[w] = 0;
        w = w + 1;
    }
    x3v_note(0);
    let nv = x3v_load(t0, n);
    x3v_note(1);
    let arr0 = x3_arr;
    x3_arr = 1;
    let h = x3v_hot(nv, hf, ok);
    x3_arr = arr0;
    x3v_note(5);
    if x3_live == X3Live.Live {
        x3_arm = X3Arm.Armed;                  // the import's xe_hot_put writes the segment (h may be 0)
        if h > 0 {
            x3v_hints(n, h);
        }
    } else {
        x3_h = 0;
    }
    return x3_h;
}

// node/voter.tl vt_apply, after the block's imp_execute (its code e, 0
// when every check and root matched): the cache follows the block and
// reflects it, else it is left unkept.
@after(xe_vfy_begin) fn xe_vfy_end(e: u64) -> u64 {
    let r = x3v_end(e);
    x3v_load4();
    return r;
}

// TL_XE=4: the whole ring loaded (xe_x4.tl x4_ring_load, once) after a
// follower's first verified block too, not only at the first hot segment
// it proposes: on a network every follower loads it after verifying the
// first loaded block, in parallel and after its verdict, instead of each
// leader at its first proposal, in turn (four ~0.6 s stalls on n4). The
// cache then reflects the block just imported (x3_tag), as a leader's does
// when it loads before its first segment.
fn x3v_load4() -> u64 {
    if xe_x4 == 0 || x4_loaded == 1 || x3_valid == 0 || x3_live == X3Live.Live {
        return 0;
    }
    if x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        return 0;
    }
    return x4_ring_load();
}

// The streamed verify's end (TL_SVER: node/voter.tl vt_sv_finish), for the
// block xe_sv_begin ran its chunks into: xe_vfy_end's.
fn xe_sv_close(e: u64) -> u64 {
    let r = x3v_end(e);
    x3v_load4();
    return r;
}

fn x3v_end(e: u64) -> u64 {
    if x3_vm == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    x3_arm = X3Arm.Off;
    let h = x3_vskip;                // the segment the import wrote (0: none)
    if e == 0 && h > 0 && x3_cf() == 1 {
        x3_cf_mark(h);               // xe_x3.tl's conflict counter
    }
    x3v_l_hot = h;
    x3v_l_nb = x3v_nb;
    x3v_l_num = wsub(imp_kept_num, 1);
    if h > 0 {
        x3v_n_blk = wadd(x3v_n_blk, 1);
        x3v_n_hot = wadd(x3v_n_hot, h);
        x3v_n_gen = wadd(x3v_n_gen, wsub(x3v_nb, h));
    }
    if e == 0 && x3_live == X3Live.Live && x3_jset == X3Jset.Set {
        x3_after1(1);
        if x3_live == X3Live.Live {
            mem_copy(bufaddr(x3_tag), bufaddr(imp_hash), 32);
            x3_valid = 1;
            x3v_n_keep = wadd(x3v_n_keep, 1);
            if x3v_kp == X3vImp.Keep {
                x3_n_keep = wadd(x3_n_keep, 1);
            }
        } else {
            x3_valid = 0;            // the catch-up stopped part way: the arenas are neither block's
        }
    } else if e != 0 && h > 0 {
        x3v_n_bad = wadd(x3v_n_bad, 1);
        put('X');
        put('V');
        put(' ');
        put_num(wsub(imp_kept_num, 1));
        x3v_kvs(bufaddr(x3v_r1), 16, e);
        x3v_kvs(bufaddr(x3v_r2), 16, h);
        x3v_kvs(bufaddr(x3v_r3), 16, x3v_nb);
        put(10);
    }
    // the verified block's close (xe_nst*.tl): e 0 when every check matched
    let vok = 0;
    if e == 0 {
        vok = 1;
    }
    xn_block_close(wadd(imp_p_number, 1), vok);
    x3_live = X3Live.Off;
    x3_vm = 0;
    x3_vskip = 0;
    x3v_kp = X3vImp.Run;
    let t1 = imp_now_us();
    x3v_u = wadd(x3v_u, wsub(t1, t0));
    if x3v_log == 1 {
        x3v_xvb(h, wsub(t1, t0));
    }
    return 0;
}

var x3v_b1: [u8; 64] = "txs hot ld_us prep_us fill_us ring_us k_us end_us x3_fill ";

// TL_XE_VERIFY=2: "XVB <number> txs= hot= ld_us= prep_us= fill_us= ring_us=
// k_us= end_us= x3_fill=" for the block just imported: its transactions,
// its hot segment, xe_vfy_begin's phases (records loaded, completed, cells
// filled, ring and seen read, kernel and keys; 0 for a phase it did not
// reach), xe_vfy_end's us (the cache's catch-up) and the cells filled
// from the node state.
fn x3v_xvb(h: u64, eus: u64) -> u64 {
    put('X');
    put('V');
    put('B');
    put(' ');
    put_num(wsub(imp_kept_num, 1));
    x3v_bkv(0, x3v_nb);
    x3v_bkv(1, h);
    let i = 1;
    while i < 6 fuel 6 {
        let d = 0;
        if x3v_t[i] != 0 && x3v_t[i - 1] != 0 {
            d = wsub(x3v_t[i], x3v_t[i - 1]);
        }
        x3v_bkv(i + 1, d);
        i = i + 1;
    }
    x3v_bkv(7, eus);
    x3v_bkv(8, x3_l_fill);
    put(10);
    return 0;
}

@pre(k < 16) fn x3v_bkv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 64 && w <= k fuel 64 {
        let c = x3v_b1[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The last import's segment, transactions and number (xe_vfy_end), for
// x3v_late_refuse.
var x3v_l_hot: u64;
var x3v_l_nb: u64;
var x3v_l_num: u64;

// A block whose import passed with its state root left to the glue
// (TL_PIPE_VERIFY, docs/engine/pipe_verify.md; xe/xe_glue.tl
// vgl_verify_root) refused once that root compared unequal (code e): the
// cache unkept, and counted and printed as xe_vfy_end refuses a block
// whose segment ran (xv_bad=, the XV line).
fn x3v_late_refuse(e: u64) -> u64 {
    x3_valid = 0;
    if x3v_l_hot == 0 {
        return 0;
    }
    x3v_n_bad = wadd(x3v_n_bad, 1);
    put('X');
    put('V');
    put(' ');
    put_num(x3v_l_num);
    x3v_kvs(bufaddr(x3v_r1), 16, e);
    x3v_kvs(bufaddr(x3v_r2), 16, x3v_l_hot);
    x3v_kvs(bufaddr(x3v_r3), 16, x3v_l_nb);
    put(10);
    return 0;
}

var x3v_r1: [u8; 16] = "refused code";
var x3v_r2: [u8; 16] = "hot";
var x3v_r3: [u8; 16] = "n";

// " <key>=<v>", the key the first bytes of k up to a zero (at most kn).
@span(k, kn) fn x3v_kvs(k: u64, kn: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < kn fuel 64 {
        let c = load8(k + i);
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// " <the k-th name of x3v_w>=<v>".
fn x3v_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 64 && w <= k fuel 64 {
        let c = x3v_w[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The XP line's verify counters (xe_glue.tl), with the verify on only.
fn x3v_summary() -> u64 {
    if x3v_on != X3vOn.On {
        return 0;
    }
    x3v_kv(0, x3v_n_blk);
    x3v_kv(1, x3v_n_hot);
    x3v_kv(2, x3v_n_gen);
    x3v_kv(3, x3v_n_keep);
    x3v_kv(4, x3v_n_drop);
    x3v_kv(5, x3v_n_bad);
    x3v_kv(6, x3v_n_fall);
    x3v_kv(7, x3v_u);
    return 0;
}


// ---- streamed verify (TL_SVER: node/val_glue.tl vg_sv_*) ----------------------
// A peer's block executed as its parts arrive (net/bparts.tl: the leader's
// build streams its transactions in block order), into the block the glue
// opened on its parent's post-state (node/voter.tl vt_sv_at, node/import.tl
// imp_sv_open). Every transaction must run hot on the kernel: each chunk is
// loaded, completed, filled, read and run as xe_vfy_begin runs a block's
// leading run (x3v_hot), at positions x3s_n .., and its writes (x3_put_bal,
// x3_put_nonce_at) and receipts (x3_tail, imp_receipt_tail) go into the open
// block at once, so r3 roots them while the next parts arrive. One that does
// not run hot (another shape, a fill that did not read, a replay, a gas
// limit past the block's gas left, a refusal or a revert) ends the stream
// (xe_sv_abort: the cache unkept, as for a refused block) and the block is
// verified whole as before.
//   xe_sv_begin(par, ts_ms, bf, gl, cb)  the block's facts (its parent's
//     digest, timestamp in ms, base fee, gas limit, beneficiary): the cache
//     checked against the parent (dropped when it does not reflect it), the
//     kernel's facts set. The state is at the parent's post-state, the block
//     not open yet (as xe_vfy_begin before the import). 1 the stream runs.
//   xe_sv_chunk(recs, n, k)  the next k transactions, n bytes of records
//     (u64 LE length, raw bytes), their senders' hints at their positions in
//     imp_hint (21 bytes each: 0 then the sender, else 1): 1 all ran hot, 0
//     the stream ended (xe_sv_abort ran).
//   xe_sv_end()  after the last chunk: the segment's end as xe_hot_put leaves
//     it (exec's cache reset, the journal's mark, x3_vskip) for imp_sv_end
//     and xe_vfy_end; its length.
//   xe_sv_abort()  the stream ends without its block: the cache unkept.
// x3s_why counts the ends by reason: 1 positions, 2 a record, 3 not a 0x76
// transaction the kernel takes, 4 not the hot shape (x3_prep), 5 its tokens,
// 6 a fill, 7 the ring and seen reads, 8 a refused candidate, 9 gas, 10 the
// kernel, 11 a revert, 12 the begin's guards, 13 a test's (TL_SV_UNDO_T).
var x3s_n: u64;                    // its transactions run: positions 0 .. x3s_n
var x3s_hf: u64;                   // its fork
var x3s_left: u64;                 // its gas left (gas limit less shared gas, less each one's)
var x3s_gas: Gas;                  // its gas used
var x3s_arr: u64;                  // x3_arr before it
var x3s_n_blk: u64;                // streams run to their end (xe_sv_end)
var x3s_n_tx: u64;                 // their transactions
var x3s_n_ck: u64;                 // chunks run
var x3s_n_ab: u64;                 // streams ended early
var x3s_n_undo: u64;               // of those, their kernel run taken back (x3s_undo: the cache kept)
var x3s_ran: u64;                  // the stream's positions the kernel ran (0 .. x3s_ran)
var x3s_why: [u64; 16];            // by reason (above)
var x3s_us: u64;                   // us in xe_sv_chunk
// TL_SV_RDIRECT=1: the stream's receipts go straight into xe_seal.tl's
// region (xe_x3.tl xe_hot_put); Trie: into the open receipts trie, then
// copied there (xsl_lput)
enum X3sRd {
    Trie,
    Direct,
}
var x3s_rd: X3sRd;
var x3s_rdk: [u8; 16] = "TL_SV_RDIRECT=";
enum X3sRdOn {
    Unread,
    On,
    Off,
}
var x3s_rdo: X3sRdOn;
fn x3s_rdon() -> u64 {
    if x3s_rdo == X3sRdOn.Unread {
        x3s_rdo = X3sRdOn.Off;
        if xe_getenv(bufaddr(x3s_rdk), 14) == 1 {
            x3s_rdo = X3sRdOn.On;
        }
    }
    if x3s_rdo == X3sRdOn.On {
        return 1;
    }
    return 0;
}
var x3s_rq: u64;                   // the stream's receipts post (xe_sv_rpost: xe_seal.tl xsl_lpost's sequence number; 0: none)
var x3s_n_rh: u64;                 // streams whose receipts root the helper gave (xe_pipe.tl xe_sv_rroot)

@pre(w < 16) fn x3s_fail(w: u64) -> u64 {
    x3s_why[w] = wadd(x3s_why[w], 1);
    xe_sv_abort();
    return 0;
}

fn xe_sv_abort() -> u64 {
    if x3s_on == X3sOn.Off && x3_vm == 0 {
        return 0;
    }
    if x3s_on == X3sOn.On {
        x3s_n_ab = wadd(x3s_n_ab, 1);
        x3_arr = x3s_arr;
    }
    x3s_on = X3sOn.Off;
    x3s_rq = 0;
    x3_arm = X3Arm.Off;
    x3_live = X3Live.Off;
    x3_valid = 0;                    // the arenas are neither block's: dropped at their next use, unless
    if x3_vm == 1 && x3s_undo() == 1 {
        x3_valid = 1;                // the kernel's run taken back: they reflect the parent (x3_tag) again
        x3s_n_undo = wadd(x3s_n_undo, 1);
    }
    if x3_vm == 1 {
        xn_block_close(wadd(imp_p_number, 1), 0);
    }
    x3_vm = 0;
    x3_vskip = 0;
    x3_hb = 0;
    x3_h = 0;
    x3s_ran = 0;
    return 0;
}

// TL_XE_S (xe_x4.tl, x4s_on at the stream's begin): every cell a chunk's
// kernel run can write (each position's payer's fee-token and token
// balances, its recipient's, the fee manager's fee-token balance and the
// collected fees) logged as it was before the run (x3s_ulog), so x3s_undo
// puts them back instead of dropping them: L's tables lag S's for the
// balances earlier hot segments wrote, which only the cells hold (a cell
// filled from them again would be stale), and the fee manager's cells are
// read from xe's own (xe_x4.tl x4s_rd). Entry e: x3s_ul[3 e] the cell (t |
// i << 8, i XE_MAXA: collected fees in token t), then its lo and hi.
const X3S_UN = 163840;             // entries at most: PR_MAXTX positions of 5 cells
var x3s_ul: [u64; 491520];         // 3 X3S_UN
@capacity(X3S_UN, drop) var x3s_un: u64;   // entries logged (a full log marks the stream Over: x3s_undo drops)
machine X3sUl {
    Off, On, Over;
    * -> Off;
    * -> On;
    * -> Over;
}
var x3s_ulo: X3sUl;                // On: this stream logs; Over: the log filled (x3s_undo drops)
var x3s_n_ulr: u64;                // undos that put the cells back from the log

// Cell (t, i) (i XE_MAXA: collected fees in token t) as it is now, logged.
@pre(t < XE_NTOK && i <= XE_MAXA) fn x3s_ulog(t: u64, i: u64) -> u64 {
    if x3s_un >= X3S_UN {
        x3s_ulo = X3sUl.Over;
        return 0;
    }
    let o = 3 * x3s_un;
    x3s_ul[o] = t | (i << 8);
    if i < XE_MAXA {
        let c = xe_cell(t, i);
        x3s_ul[o + 1] = load64(c);
        x3s_ul[o + 2] = load64(c + 8);
    } else {
        let cl = mem_sl(xe_misc(), 512, XM_COLL + 16 * t, 16);
        x3s_ul[o + 1] = load64(cl);
        x3s_ul[o + 2] = load64(cl + 8);
    }
    x3s_un = x3s_un + 1;
    return 0;
}

// The cells positions k0 .. k1 can write, logged before the kernel runs them.
fn x3s_ulog_at(k0: u64, k1: u64) -> u64 {
    if x3s_ulo != X3sUl.On {
        return 0;
    }
    let fm = xi_fm;
    let i = k0;
    while i < k1 && i < PR_MAXTX fuel PR_MAXTX {
        let r = x3_rec(i);
        let s = xr_sender_idx(r);
        let d = xr_recip_idx(r);
        let tk = xr_token_col(r);
        let fc = xr_fee_col(r);
        if s >= XE_MAXA || d >= XE_MAXA || fm >= XE_MAXA || tk >= XE_NTOK || fc >= XE_NTOK {
            x3s_ulo = X3sUl.Over;
            return 0;
        }
        x3s_ulog(fc, s);
        x3s_ulog(tk, s);
        x3s_ulog(tk, d);
        x3s_ulog(fc, fm);
        x3s_ulog(fc, XE_MAXA);
        i = i + 1;
    }
    return 0;
}

// The logged cells back, the newest first (the oldest value of each wins).
fn x3s_ulog_undo() -> u64 {
    let e = x3s_un;
    while e > 0 && e <= X3S_UN fuel X3S_UN {
        e = e - 1;
        let o = 3 * e;
        let w = x3s_ul[o];
        let t = w & 255;
        let i = w >> 8;
        if t < XE_NTOK && i < XE_MAXA {
            let c = xe_cell(t, i);
            store64(c, x3s_ul[o + 1]);
            store64(c + 8, x3s_ul[o + 2]);
        } else if t < XE_NTOK && i == XE_MAXA {
            let cl = mem_sl(xe_misc(), 512, XM_COLL + 16 * t, 16);
            store64(cl, x3s_ul[o + 1]);
            store64(cl + 8, x3s_ul[o + 2]);
        }
    }
    x3s_un = 0;
    x3s_n_ulr = wadd(x3s_n_ulr, 1);
    return 0;
}

// TL_SV_UNDO_T=<n> (a test of x3s_undo; read once, default 0: off): every
// n-th chunk whose kernel ran positions fails before its hot post
// (x3s_why[13]), so its stream aborts with positions S never saw.
var x3s_kut: [u8; 16] = "TL_SV_UNDO_T=";
var x3s_ut: u64;
machine X3sUtR {
    Unread, Read;
    Unread -> Read;
}
var x3s_utr: X3sUtR;
var x3s_n_utc: u64;                // chunks counted for it
fn x3s_ut_hit() -> u64 {
    if x3s_utr == X3sUtR.Unread {
        x3s_ut = imp_env(bufaddr(x3s_kut), 13, 0);
        x3s_utr = X3sUtR.Read;
    }
    if x3s_ut == 0 {
        return 0;
    }
    x3s_n_utc = wadd(x3s_n_utc, 1);
    if x3s_n_utc % x3s_ut == 0 {
        return 1;
    }
    return 0;
}

// The stream's kernel run taken back out of the arenas, so a stream that
// ends without its block costs no cache drop (x3_drop: a new epoch, the
// ring's coverage lost until it is held again): positions x3s_ran - 1 down
// to 0 as x3_undo takes back a revert (each one's replay hash out of the
// seen table, its ring slot's old hash and expiry back, the evicted hash's
// seen cell again), the ring pointer x3_ptr0, and every balance cell they
// ran on stale (filled again from the node state, the parent's once the
// glue rewound the open block). The rest the chunks filled or read is the
// parent's (the open block held only the kernel's own writes), and the fee
// manager's cells are read again every block. Under TL_XE_S the balance
// cells and the fee manager's go back to their logged values instead
// (x3s_ulog: L's tables lag S's), and a log that overflowed undoes
// nothing. 1 done, 0 not (the cache is then dropped at its next use).
fn x3s_undo() -> u64 {
    let n = x3s_ran;
    if n > PR_MAXTX || x3_ptr0 >= XE_RN || x3s_ulo == X3sUl.Over {
        return 0;
    }
    let mm = xe_mm();
    let j = n;
    while j > 0 fuel PR_MAXTX {
        j = j - 1;
        let x = x3_tsp(j);
        let r = x3_rec(j);
        let p = load64(x + X3_TPOS);
        if p >= XE_RN {
            return 0;
        }
        let hc = xe_seen_find(mm, r + XR_REPLAY);
        if hc != 0 && hc <= XE_SCAP {
            xe_seen_del(mm, hc - 1);
        }
        let rs = xe_ring(p);
        hd_copy(rs, x + X3_TOLD, 32);
        let ex = load64(x + X3_TEXP);
        if ex != 0 && std_bytes_is_zero32(rs) == 0 && xe_seen_find(mm, rs) == 0 {
            if ex > x3_now {
                return 0;            // (never: a live hash is never evicted)
            }
            xe_seen_put(mm, rs, p, ex);
        }
        store64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8), ex);
        let s = xr_sender_idx(r);
        let d = xr_recip_idx(r);
        let tk = xr_token_col(r);
        let fc = xr_fee_col(r);
        if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
            return 0;
        }
        if x3s_ulo != X3sUl.On {
            store64(x3_ar(s) + X3_ABE + 8 * fc, 0);
            store64(x3_ar(s) + X3_ABE + 8 * tk, 0);
            store64(x3_ar(d) + X3_ABE + 8 * tk, 0);
        }
    }
    if x3s_ulo == X3sUl.On {
        x3s_ulog_undo();
    }
    store64(xe_misc() + XM_PTR, x3_ptr0);
    return 1;
}

@span(par, 32, cb, 20) fn xe_sv_begin(par: u64, ts_ms: Millis, bf: u64, gl: u64, cb: u64) -> u64 {
    if x3s_on == X3sOn.On {
        xe_sv_abort();
    }
    x3_vm = 0;
    x3_arm = X3Arm.Off;
    xe_init();
    if xe_mode != 3 || xpp_busy == 1 || x3v_enabled() == 0 {
        x3s_why[12] = wadd(x3s_why[12], 1);
        return 0;
    }
    x4_unpend();                     // TL_XE=4: the sealer idle before L writes the kept receipts it shares
    x3_init();
    x4s_at(3);                       // TL_XE_S: the state process at the parent (xe_x4.tl), before the cache is used
    if x3_live == X3Live.Live {
        x3s_why[12] = wadd(x3s_why[12], 1);
        return 0;
    }
    if imp_px_w != 0 || imp_pa_on != 0 || imp_rq == 1 || imp_wb_tx == 1 || imp_build != 0 {
        x3s_why[12] = wadd(x3s_why[12], 1);
        return 0;
    }
    let ts: u64 = ts_ms / 1000;
    let hf = imp_hf_at(ts);
    let fk = na_tempo(hf);
    if fork_before(fk, Fork.T12) || fork_after(fk, Fork.T15) || gas_zone != 0 || hf_num(hf) >= 4294967296 {
        x3s_why[12] = wadd(x3s_why[12], 1);
        return 0;
    }
    let ok = 0;
    if x3_valid == 1 && mem_eq(bufaddr(x3_tag), par, 32) == 1 {
        ok = 1;
    }
    if fork_isnt(fk, x3_fk) {
        ok = 0;                      // the facts depend on the fork
        x3_valid = 0;
        x3_fk = fk;
    }
    gas_set_fork(FORK_OSAKA, fk);
    xe_fe_cfg(imp_chain, gp(GP_TX), gp(GP_TX_DATA_ZERO), gp(GP_TX_FLOOR_PER_TOKEN), HD_EXP_GAS);
    let cn = x3_s(X3_SCN);
    hd_zero(cn, 32);
    mem_copy(mem_sl(cn, 32, 12, 20), cb, 20);
    x3_blk_at(ts, bf, gl);
    x3_ser = wadd(x3_ser, 1);
    x3_dn = 0;
    let t = 0;
    while t < 4 fuel 4 {
        x3_fu[t] = 0;
        t = t + 1;
    }
    x3_h = 0;
    x3_m = 0;
    x3_cut = 0;
    x3_gas = 0;
    x3_jset = X3Jset.Off;
    x3_l_rfn = 0;
    x3_l_fill = 0;
    x3_vm = 1;
    x3_valid = 0;                    // the arenas change from here until the block imports
    if ok == 0 {
        ok = x3v_drop();
    } else if x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        ok = x3v_drop();
    }
    if ok == 0 {
        x3_vm = 0;
        x3s_why[12] = wadd(x3s_why[12], 1);
        return 0;
    }
    x3_live = X3Live.Live;
    mem_copy(bufaddr(x3_tag), par, 32);    // the arenas reflect the parent (dropped to it if they did not)
    x3s_ran = 0;
    x3s_un = 0;
    x3s_ulo = X3sUl.Off;
    if x4s_on() == 1 {
        x3s_ulo = X3sUl.On;          // TL_XE_S: the kernel's cells logged (x3s_ulog)
    }
    x3s_arr = x3_arr;
    x3_arr = 1;
    x3r_step();
    x3_ptr0 = load64(xe_misc() + XM_PTR);
    x3_ptr1 = x3_ptr0;
    let shared = gl / 10;
    if hf_at(hf, Hardfork.T4) {
        shared = 0;
    }
    x3s_left = wsub(gl, shared);
    x3s_gas = 0;
    x3s_cum = 0;
    x3s_n = 0;
    x3s_rd = X3sRd.Trie;
    x3s_hf = hf;
    x3_r3c = 0;
    if xsl_ready == XslReady.Unset {
        xsl_init();                  // x3_tail's encoder's constants (xe_seal.tl)
    }
    x3v_nb = 0;
    x3s_rq = 0;
    xsl_lbegin();                    // its receipts on the helper as the chunks run (xe_seal.tl)
    x3s_on = X3sOn.On;
    return 1;
}

// node/val_glue.tl, the stream's transaction count known (its final part):
// told to xe_seal.tl's helper, which lays out the receipts trie of that
// many ahead (xsl_ltot), so the post at the end finds the layout made.
fn xe_sv_total(n: u64) -> u64 {
    if x3s_on == X3sOn.Off || x3_vm == 0 {
        return 0;
    }
    return xsl_ltot(n);
}

// node/val_glue.tl vg_sv_pump, the stream's last chunk run: its receipts
// root posted to xe_seal.tl's helper (xsl_lpost: the values every chunk put
// there, xe_x3.tl xe_hot_put, and the leaf hashes the helper made from
// them meanwhile), so it roots them while the finish runs (node/voter.tl
// vt_sv_finish) and node/import.tl imp_sv_end takes the answer
// (xe_pipe.tl xe_sv_rroot) after the state root. Its sequence number, 0
// when nothing was posted (the finish roots the trie on L).
fn xe_sv_rpost() -> u64 {
    if x3s_on == X3sOn.Off || x3_vm == 0 || x3s_rq != 0 {
        return x3s_rq;
    }
    if x3s_rd == X3sRd.Direct && x3s_n == 1 {
        // TL_SV_RDIRECT: the helper roots no trie of one entry (xsl_lpost),
        // and its one receipt went only to the helper's region: put into
        // the open receipts trie too, which the finish roots on L
        x3s_n_r1 = wadd(x3s_n_r1, 1);
        x3s_rd = X3sRd.Trie;
        if sti_depth > 0 {
            x3s_r1();                // (an error: the finish's root differs, the whole verify decides)
        }
        return 0;
    }
    x3s_rq = xsl_lpost(x3s_n);
    return x3s_rq;
}

// A one-transaction stream's receipt (position 0, x3_tail's encoding, its
// cumulative gas its own) into the open receipts trie as xe_hot_put's Trie
// path puts it: 0, else imp_receipt_t76's error.
var x3s_n_r1: u64;                 // one-transaction streams whose receipt went into the trie at the end
fn x3s_r1() -> u64 {
    let g = load64(x3_cell(0)) >> 8;
    let rt = x3_tail(0);
    if rt == xe_rtm() {
        return imp_receipt_t76(0, g, mem_sl(xe_rtm(), XE_RT, 8, XE_RT - 8), XE_RT - 8);
    }
    return imp_receipt_t76(0, g, mem_sl(xe_rt2m(), XE_RT2, 8, XE_RT2 - 8), XE_RT2 - 8);
}

@span(recs, n) fn xe_sv_chunk(recs: u64, n: u64, k: u64) -> u64 {
    if x3s_on == X3sOn.Off || x3_vm == 0 {
        return 0;
    }
    if k == 0 {
        return 1;
    }
    let t0 = imp_now_us();
    let k0 = x3s_n;
    if k > PR_MAXTX || k0 > PR_MAXTX - k || k0 >= IMP_MAX_TX || k > IMP_MAX_TX - k0 {
        return x3s_fail(1);
    }
    let k1 = k0 + k;
    // the records: raw bytes into their cells, each record fresh, its
    // sender the hint's when there is one
    let hb = imp_hint_m();
    let o = 0;
    let i = k0;
    while i < k1 && i < PR_MAXTX fuel PR_MAXTX {
        if o > n {
            return x3s_fail(2);
        }
        let rr = n - o;
        if rr < 8 {
            return x3s_fail(2);
        }
        let m = load64(mem_sl(recs, n, o, 8));
        if m > rr - 8 {
            return x3s_fail(2);
        }
        let len = x3v_cp(i, mem_sl(recs, n, o + 8, m), m);
        if len == 0 {
            return x3s_fail(3);
        }
        let x = x3_srec(i);
        hd_zero(x, XR_SZ);
        x3v_seq = wadd(x3v_seq, 1);
        store64(x + XR_POS, x3v_seq);
        xr_set_len(x, len, 0);
        xr_set_idx(x, XR_NOIDX, XR_NOIDX);
        let f = 0;
        let hk = mem_sl(hb, IMP_HINT_BYTES, wmul(i, 21), 21);
        if load8(hk) == 0 {
            hd_copy(mem_sl(x, XR_SZ, XR_SENDER, 20), mem_sl(hk, 21, 1, 20), 20);
            f = XR_F_SENDER;
        }
        xr_set_colf(x, XR_NOCOL, XR_NOCOL, f);
        o = o + 8 + m;
        i = i + 1;
    }
    if o != n {
        return x3s_fail(2);
    }
    // completed (walk, missing senders, replay hashes and seen keys, indexes)
    let kp = k0;
    let step = 0;
    while step < 129 && kp < k1 fuel 129 {
        step = step + 1;
        let c = x3_prep(kp, k1, x3s_hf);
        if c == 0 {
            break;
        }
        kp = wadd(kp, c);
    }
    let i2 = k0;
    while i2 < k1 && i2 < PR_MAXTX fuel PR_MAXTX {
        if x3_rsn[i2] != 0 {
            return x3s_fail(4);
        }
        let xc = x3_rec(i2);
        let tok = xr_token_col(xc);
        let ftk = xr_fee_col(xc);
        if tok >= XE_NTOK || ftk >= XE_NTOK || x3_toks(tok, ftk) == 0 {
            return x3s_fail(5);
        }
        i2 = i2 + 1;
    }
    // the cold cells
    if xn_pf_on() == 1 {
        x3_pf_at(k0, k1);
    }
    let i3 = k0;
    while i3 < k1 && i3 < PR_MAXTX fuel PR_MAXTX {
        let r = x3_rec(i3);
        let s = xr_sender_idx(r);
        let d = xr_recip_idx(r);
        let tk = xr_token_col(r);
        let fc = xr_fee_col(r);
        if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
            return x3s_fail(6);
        }
        if x3_acc(s) == 0 || x3_acc(d) == 0 {
            return x3s_fail(6);
        }
        if (x3_mark(r) & X3_MNOFT) != 0 && x3_utok(s) == 0 {
            return x3s_fail(6);
        }
        if x3_bal(fc, s) == 0 || x3_bal(tk, s) == 0 || x3_bal(tk, d) == 0 {
            return x3s_fail(6);
        }
        x3_cand[i3] = i3;
        i3 = i3 + 1;
    }
    // the ring slots and seen entries they can reach (a live replay hash
    // refuses its candidate: the stream ends)
    let nk = x3_ring_need_at(k0, k);
    if nk == XE_U64 {
        return x3s_fail(7);
    }
    if nk != k {
        return x3s_fail(8);
    }
    x3_n_rfn = wadd(x3_n_rfn, x3_l_rfn);
    x3_l_rfn = 0;
    x3s_ulog_at(k0, k1);             // TL_XE_S: the cells the kernel can write, as they are
    // the kernel, in block order
    let mm = xe_mm();
    let wsb = xe_wsm();
    let left = x3s_left;
    let gas = x3s_gas;
    let cov = x4_covered();
    let gc = x3_gc;
    if gc != 0 {
        if x3_ring_cov(gc) == 1 {
            cov = 1;
        }
    }
    let h = k0;
    let j = k0;
    while j < k1 && j < PR_MAXTX && h < PR_MAXTX fuel PR_MAXTX {
        let pk = x3_cand[j];
        if pk != j || h != j {
            return x3s_fail(8);
        }
        let r2 = x3_rec(pk);
        if load64(r2 + XR_GAS) > left {
            return x3s_fail(9);
        }
        let j1 = wadd(j, 8);
        if j1 < k1 && j1 < PR_MAXTX && x3_cand[j1] < PR_MAXTX {
            xe_pf_tx(mm, x3_rec(x3_cand[j1]));
        }
        let j2 = wadd(j, 24);
        if j2 < k1 && j2 < PR_MAXTX && x3_cand[j2] < PR_MAXTX {
            xe_pf_rec(x3_rec(x3_cand[j2]));
        }
        let p = load64(xe_misc() + XM_PTR);
        if p >= XE_RN {
            return x3s_fail(10);
        }
        let pq = p + 8;
        if pq >= XE_RN {
            pq = pq - XE_RN;
        }
        if pq < XE_RN {
            xe_pf_ring(mm, pq);
        }
        let x2 = x3_tsp(h);
        hd_copy(x2 + X3_TOLD, xe_ring(p), 32);
        store64(x2 + X3_TEXP, load64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8)));
        store64(x2 + X3_TPOS, p);
        let sz = 0;
        if cov == 1 {
            let kf = xe_seen_kfind(mm, r2 + XR_REPLAY);
            if kf > XE_SCAP && kf != XE_SRUN {
                sz = 1;
            }
        }
        store64(x2 + X3_TCF, sz);
        let cl = x3_cell(h);
        xe_tx1(mm, r2, cl, wsb, 0);
        let cw = load64(cl);
        let st = XeStat(cw & 255);
        if st != XeStat.Ok {
            if st == XeStat.Revert {
                x3_n_rev = wadd(x3_n_rev, 1);
                x3_undo(r2, cl, wsb, x2);
                return x3s_fail(11);
            }
            return x3s_fail(10);
        }
        let used = cw >> 8;
        left = wsub(left, used);
        gas = wadd(gas, used);
        let s2 = xr_sender_idx(r2);
        let d2 = xr_recip_idx(r2);
        let tk2 = xr_token_col(r2);
        let fc2 = xr_fee_col(r2);
        if s2 < XI_MAX && d2 < XI_MAX && tk2 < XE_NTOK && fc2 < XE_NTOK {
            x3_dirty(fc2, s2);
            x3_dirty(tk2, d2);
            if tk2 != fc2 {
                x3_dirty(tk2, s2);
            }
            x3_fu[fc2] = 1;
        }
        h = wadd(h, 1);
        x3s_ran = h;
        j = j + 1;
    }
    x3s_left = left;
    x3s_gas = gas;
    x3_h = h;
    x3_gas = gas;
    x3_ptr1 = load64(xe_misc() + XM_PTR);
    if h > k0 && x3s_ut_hit() == 1 {
        return x3s_fail(13);         // TL_SV_UNDO_T: the run never posted
    }
    // the chunk's keys, then its writes and receipts into the open block
    // (xe_x3.tl xe_hot_put, the writer of the hot segment's cells, with
    // x3s_on: x3s_put over positions k0 .. h)
    x3_keys_at(k0, h);
    x3s_k0 = k0;
    if xe_hot_put(2, imp_env_m()) != h {
        return x3s_fail(10);
    }
    x3s_n = h;
    x3s_n_ck = wadd(x3s_n_ck, 1);
    x3s_us = wadd(x3s_us, wsub(imp_now_us(), t0));
    return 1;
}

fn xe_sv_end() -> u64 {
    if x3s_on == X3sOn.Off || x3_vm == 0 {
        return XE_U64;
    }
    let h = x3s_n;
    if h > 0 {
        // exec's per-block cache reads the node state again (as xe_hot_put)
        let tm = tp_miss;
        tp_miss = 0;
        sx_reset();
        tp_miss = tm;
        if x3_r3e == 1 {
            xn_root_early();
        }
    }
    x3_jm = xn_jmark();
    if x3_jset == X3Jset.Off {
        x3_jset = X3Jset.Set;
    }
    x3_arm = X3Arm.Off;
    x3_h = h;
    x3_gas = x3s_gas;
    x3_hb = h;
    x3_vskip = h;
    x3v_nb = h;
    x3_arr = x3s_arr;
    x3s_on = X3sOn.Off;
    x3s_n_blk = wadd(x3s_n_blk, 1);
    x3s_n_tx = wadd(x3s_n_tx, h);
    return h;
}

var x3s_w: [u8; 80] = "svr_blk svr_tx svr_ck svr_ab svr_us svr_why svr_undo svr_rh ";

// " <the k-th name of x3s_w>=<v>".
fn x3s_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 80 && w <= k fuel 80 {
        let c = x3s_w[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The streamed verify's counters (xe_glue.tl's XP line, once one ran):
// svr_why= the ends by reason, slash-separated from reason 1.
fn x3s_summary() -> u64 {
    if x3s_n_blk == 0 && x3s_n_ab == 0 {
        return 0;
    }
    x3s_kv(0, x3s_n_blk);
    x3s_kv(1, x3s_n_tx);
    x3s_kv(2, x3s_n_ck);
    x3s_kv(3, x3s_n_ab);
    x3s_kv(4, x3s_us);
    x3s_kv(6, x3s_n_undo);
    x3s_kv(7, x3s_n_rh);
    x3s_kv(5, x3s_why[1]);
    let w = 2;
    while w < 14 fuel 16 {
        put('/');
        put_num(x3s_why[w]);
        w = w + 1;
    }
    return 0;
}

