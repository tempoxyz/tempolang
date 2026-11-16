// In-block parallel execution (TL_PAR), the part not checked yet: the
// drivers and the record walks over node/handler_par.tl's checked helpers.

// ---- in-block parallel execution (node/import.tl) ---------------------------
// exec_par_run (worker): runs tx on exec's emptied caches, recording every
// node read and write (exec/tempo.tl px_*) at rec, cap bytes: the record's
// length, or 0 when the tx must run on the committer instead (not
// recordable, not IF_OK, or it changed a block-wide flag). Record: status
// (1: run on a speculated nonce, below), if_success, if_gas_used, the
// logs' offset, the ops to PX_END, the logs' length and bytes.
//
// Speculated nonces (TL_PARX workers, TL_PARX_SPEC=1, the default): a
// legacy-typed tx refused only for its nonce, the tx's nonce above the one
// this worker's state holds for its sender (an earlier tx of the sender ran
// on another worker or on the committer, so this worker never saw the
// increment), runs again with the sender's nonce set to the tx's in this
// worker's state first (journaled like its other writes, so the window's
// end drops it). In a valid block a tx's nonce is its sender's nonce at its
// place in the block, so the record then reads what the committer will
// have; its status 1 makes the committer check every read of it
// (exec_par_commit: px_full, no fast path, no window-owner skips), so a
// wrong guess is refused there and the tx runs on the committer as before.
// The Moderato replay had about 6% of all transactions refused on their
// worker this way (TXERR_NONCE), each then run on the committer.
fn exec_par_run(tx: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    if cap < 8192 {
        return 0;
    }
    let bh = if_bh_miss;
    let nu = hd_nunsup;
    if_txquiet = 1;
    px_rok = 0;
    let sp = 0;
    let r = 0;
    let n = 0;
    let att = 0;
    while att < 2 fuel 2 {
        att = att + 1;
        px_nw = 0;
        tp_miss = 0;
        sx_reset();
        tp_miss = 1;
        px_begin(rec + 32, cap - 4096);
        r = exec_tx(tx, sender, env);
        n = px_end();
        if att == 1 && r == IF_INVALID && px_spec_on == 1 && na_txerr == TXERR_NONCE && TxType(po[tx]) != TxType.Tempo && px_nonce_set(sender) == 1 {
            sp = 1;
        } else {
            break;
        }
    }
    if r == IF_OK || sp == 1 {
        px_rok = 1;              // its writes are in this worker's state, recorded or not
    }
    if n == 0 || r != IF_OK || if_bh_miss != bh || tp_bh_hit != 0 || hd_nunsup != nu || tp_cc_bad != 0 {
        return 0;
    }
    if px_hon == 1 {
        px_hints(rec + 32);
    }
    let lo = 32 + n;
    if lo + 16 + if_logs_len > cap {
        return 0;
    }
    px_rok = 0;
    store64(rec, sp);
    store64(rec + 8, if_success);
    store64(rec + 16, if_gas_used);
    store64(rec + 24, lo);
    store64(rec + lo, if_logs_len);
    ev_move(rec + lo + 8, if_logs, if_logs_len);
    return (lo + 15 + if_logs_len) & 18446744073709551608;
}

fn px_now() -> u64 {
    if px_tim == 0 {
        return 0;
    }
    syscall6(228, (px_tim / 2) * 2 + 1, bufaddr(px_clk), 0, 0, 0, 0);   // TL_PAR_TIME=2: thread CPU time
    return load64(bufaddr(px_clk)) * 1000000 + load64(bufaddr(px_clk) + 8) / 1000;
}

// The committer starts (on 1) or ends (0) a block run in parallel: from
// the workers' fork on it notes every node write (exec/tempo.tl px_wnote).
fn exec_par_begin(on: u64) -> u64 {
    if px_fd == 0 {
        px_fd = nd_alloc(96 * PX_FDMAX);
    }
    px_fdn = 0;
    if px_pn == 0 {
        px_pn = nd_alloc(8 * PX_PNMAX);
    }
    px_pnn = 0;
    px_bw_clear();
    if px_tf == 0 {
        px_tf = nd_alloc(PX_TFB / 8);
    }
    let z = 0;
    while z < PX_TFB / 8 fuel PX_TFB {
        store64(px_tf + z, 0);
        z = z + 8;
    }
    px_tr_off = 0;
    return px_wbegin(on);
}

fn px_pn_flush() -> u64 {
    let j = 0;
    while j < px_pnn fuel PX_PNMAX {
        let p = load64(px_pn + 8 * j) + 32;
        while load64(p) != PX_END fuel 1048576 {
            let k = load64(p);
            if k == PX_W_DESTROY {
                px_wnote(p + 8, 0, 1);
            } else if k == PX_W_CODE || k == PX_W_ACCT {
                px_wnote(p + 8, 0, 0);
            } else if k == PX_W_CC {
                px_wnote(p + 8, 0, 2);
            } else if k == PX_W_SLOT {
                px_wnote(p + 8, p + 32, 0);
            }
            p = p + px_oplen(p);
        }
        j = j + 1;
    }
    px_pnn = 0;
    return 0;
}

fn px_bw_clear() -> u64 {
    if px_bw == 0 {
        px_bw = nd_alloc(PX_BWE * PX_BWMAX);
        px_bwt = nd_alloc(8 * PX_BWTAB);
        let z = 0;
        while z < PX_BWTAB fuel PX_BWTAB {
            store64(px_bwt + 8 * z, 0);
            z = z + 1;
        }
    }
    // empty the table through its entries, the last added first: each
    // one's probe still passes only the entries added before it (emptied
    // first, an earlier one would end a later one's probe at its slot and
    // leave the later one in the table, which then filled up)
    let j = px_bwn;
    while j > 0 fuel PX_BWMAX {
        j = j - 1;
        let e = px_bw + PX_BWE * j;
        let i = px_bw_slot(load64(e), e + 8, e + 32);
        store64(px_bwt + 8 * i, 0);
    }
    px_bwn = 0;
    return 0;
}

fn px_bw_hash(kind: u64, a20: u64, k32: u64) -> u64 {
    if kind == PX_W_SLOT {
        return px_wh(a20, k32, 3);
    }
    return px_wh(a20, 0, 1);
}

// The table slot of the key (h its px_bw_hash): its entry's, or the empty
// one it would take. A table word is the hash's high half over the
// entry's index + 1, so a probe past another key rarely loads its entry.
fn px_bw_sloth(h: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    let i = h & (PX_BWTAB - 1);
    let tg = h >> 32;
    while load64(px_bwt + 8 * i) != 0 fuel PX_BWTAB {
        let x = load64(px_bwt + 8 * i);
        if (x >> 32) == tg && px_bw_same(px_bw + PX_BWE * ((x & 4294967295) - 1), kind, a20, k32) == 1 {
            return i;
        }
        i = (i + 1) & (PX_BWTAB - 1);
    }
    return i;
}

fn px_bw_slot(kind: u64, a20: u64, k32: u64) -> u64 {
    return px_bw_sloth(px_bw_hash(kind, a20, k32), kind, a20, k32);
}

// The key's entry (h its px_bw_hash), 0 when it holds none.
fn px_bw_findh(h: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    if px_bwn == 0 {
        return 0;
    }
    let x = load64(px_bwt + 8 * px_bw_sloth(h, kind, a20, k32));
    if x == 0 {
        return 0;
    }
    return px_bw + PX_BWE * ((x & 4294967295) - 1);
}

fn px_bw_find(kind: u64, a20: u64, k32: u64) -> u64 {
    return px_bw_findh(px_bw_hash(kind, a20, k32), kind, a20, k32);
}

// Keeps a write: a slot's value v (32 bytes), or an account's nonce,
// balance and code hash at v (a record's W_ACCT fields).
fn px_bw_put(kind: u64, a20: u64, k32: u64, v: u64) -> u64 {
    return px_bw_putw(kind, a20, k32, v, PX_WR_ANY);
}

fn px_bw_putw(kind: u64, a20: u64, k32: u64, v: u64, wr: u64) -> u64 {
    if px_bwn == PX_BWMAX {
        px_bw_flush();
        px_bwn = 0;
        px_tr_off = 1;           // the writers are gone with the entries
    }
    let h = px_bw_hash(kind, a20, k32);
    let i = px_bw_sloth(h, kind, a20, k32);
    let x = load64(px_bwt + 8 * i);
    let e = 0;
    if x == 0 {
        e = px_bw + PX_BWE * px_bwn;
        px_bwn = px_bwn + 1;
        store64(px_bwt + 8 * i, ((h >> 32) << 32) | px_bwn);
        store64(e, kind);
        ev_move(e + 8, a20, 20);
        if kind == PX_W_SLOT {
            ev_move(e + 32, k32, 32);
        }
        store64(e + 128, wr);
        px_tf_set(h);
        if kind == PX_W_SLOT {
            px_tf_set(px_wh(a20, 0, 4));     // the account has storage written (px_wnote's tag 4)
        }
    } else {
        e = px_bw + PX_BWE * ((x & 4294967295) - 1);
        if load64(e + 128) != wr {
            store64(e + 128, PX_WR_MANY);
        }
    }
    if kind == PX_W_SLOT {
        ev_move(e + 64, v, 32);
    } else {
        store64(e + 32, load64(v));
        ev_move(e + 64, v + 8, 32);
        ev_move(e + 96, v + 40, 32);
    }
    return 0;
}

fn px_bw_flush() -> u64 {
    let oc = px_ocur;
    px_ocur = 0;                 // earlier records' writes: the committer's (exec_par_onote)
    let j = 0;
    while j < px_bwn fuel PX_BWMAX {
        let e = px_bw + PX_BWE * j;
        if load64(e) == PX_W_SLOT {
            state_sstore(e + 8, e + 32, e + 64);
        } else {
            state_set_account(e + 8, load64(e + 32), e + 64, e + 96);
        }
        j = j + 1;
    }
    px_bw_clear();
    px_dirty = 1;
    px_ocur = oc;
    return 0;
}

fn px_fd_flush() -> u64 {
    let oc = px_ocur;
    px_ocur = 0;                 // delta-window sums: the committer's (exec_par_onote)
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        state_sstore(e, e + 24, e + 56);
        j = j + 1;
    }
    px_fdn = 0;
    px_dirty = 1;
    px_ocur = oc;
    return 0;
}

// 1 when a writer other than wr wrote the key (kind, a20, k32).
fn px_tr_other(kind: u64, a20: u64, k32: u64, wr: u64) -> u64 {
    if px_bwn == 0 || px_tr_can == 1 {
        return 0;
    }
    let h = px_bw_hash(kind, a20, k32);
    if px_tf_has(h) == 0 {
        return 0;
    }
    let e = px_bw_findh(h, kind, a20, k32);
    if e == 0 || load64(e + 128) == wr {
        return 0;
    }
    return 1;
}

// 1 when slot (a20, k32) is one of the nd delta-window reads the index at
// fx lists for the record at rec.
fn px_tr_isd(rec: u64, fx: u64, nd: u64, a20: u64, k32: u64) -> u64 {
    let j = 0;
    while j < nd fuel 16 {
        let q = rec + load64(fx + 16 + 8 * j);
        if px_eq20(q + 16, a20) == 1 && px_eq32(q + 40, k32) == 1 {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// Committer: the record at rec of worker wr - 1, with its fast-commit index
// at fx (exec_par_index), taken as above: IF_OK as exec_par_commit's; else
// IF_INVALID with nothing written and trust off for the rest of the block.
fn exec_par_trust(rec: u64, env: u64, wr: u64, fx: u64) -> u64 {
    if px_tr_off == 1 || px_fdn != 0 || fx == 0 || px_canary != 0 || px_full == 1 {
        return px_tr_no();
    }
    if px_t == 0 {
        px_t = nd_alloc(128 + 16 * 96);
    }
    let t = px_t;
    let dk = px_t + 128;
    let nd = load64(fx);
    let pw = rec + load64(fx + 8);
    let p = pw;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_ACCT {
            if px_bw_acct(p) == 0 {
                return px_tr_no();
            }
        } else if k != PX_W_SLOT || px_tr_isd(rec, fx, nd, p + 8, p + 32) == 0 {
            return px_tr_no();
        }
        p = p + px_oplen(p);
    }
    p = rec + 32;
    while p < pw fuel 1048576 {
        let k = load64(p);
        if k == PX_R_SLOT {
            if (load64(p + 112) & 1) == 0 && px_tr_other(PX_W_SLOT, p + 16, p + 40, wr) == 1 {
                return px_tr_no();
            }
        } else if k == PX_R_ACCT || k == PX_R_EXISTS {
            // an account another worker wrote; a missing one any slot
            // write may have made
            let miss = 0;
            if (k == PX_R_ACCT && load64(p + 32) != IF_OK) || (k == PX_R_EXISTS && load64(p + 32) != 1) {
                miss = 1;
            }
            if px_tr_other(PX_W_ACCT, p + 8, 0, wr) == 1 || (miss == 1 && px_tf_has(px_wh(p + 8, 0, 4)) == 1) {
                return px_tr_no();
            }
        } else if k == PX_R_HASST {
            if px_tf_has(px_wh(p + 8, 0, 4)) == 1 {
                return px_tr_no();
            }
        } else if k != PX_R_CC {
            // a config commitment changes only by a W_CC, which ends the
            // trusted commit before it is written
            return px_tr_no();
        }
        p = p + px_oplen(p);
    }
    px_dn = 0;
    let j = 0;
    while j < nd fuel 16 {
        let q = rec + load64(fx + 16 + 8 * j);
        let e = 0;
        if px_bwn != 0 {
            let hq = px_bw_hash(PX_W_SLOT, q + 16, q + 40);
            if px_tf_has(hq) == 1 {
                e = px_bw_findh(hq, PX_W_SLOT, q + 16, q + 40);
            }
        }
        if e != 0 && load64(e + 128) != wr && px_tr_can == 0 {
            ev_move(t, e + 64, 32);
            if px_dchk(q, t, dk, IF_OK) != 0 {
                return px_tr_no();
            }
        }
        j = j + 1;
    }
    p = pw;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_ACCT {
            px_bw_putw(PX_W_ACCT, p + 8, 0, p + 32, wr);
        } else {
            let v = p + 64;
            j = 0;
            while j < px_dn fuel 16 {
                let d = dk + 96 * j;
                if px_eq20(d, p + 8) == 1 && px_eq32(d + 32, p + 32) == 1 {
                    px_dadd(t, p + 64, d + 64, t + 64);
                    v = t;
                }
                j = j + 1;
            }
            px_bw_putw(PX_W_SLOT, p + 8, p + 32, v, wr);
        }
        p = p + px_oplen(p);
    }
    // noted when a later record's reads are checked (px_pn_flush)
    if px_pnn == PX_PNMAX {
        px_pn_flush();
        px_pnn = 0;
    }
    store64(px_pn + 8 * px_pnn, rec);
    px_pnn = px_pnn + 1;
    px_ntr = px_ntr + 1;
    px_dirty = 1;
    if_success = load64(rec + 8);
    if_gas_used = load64(rec + 16);
    let lo = load64(rec + 24);
    if_logs_len = load64(rec + lo);
    if_logs = rec + lo + 8;
    hd_txg(env, IF_OK);
    return IF_OK;
}

// A record's storage-slot read at p checked against the node state (t: 128
// bytes of scratch): 0 when it still answers the same, a delta-window slot
// (an additive one) noted in dk with its difference; else IF_INVALID.
fn px_rslot(p: u64, t: u64, dk: u64) -> u64 {
    let st = IF_OK;
    let e = px_fd_find(p + 16, p + 40);
    if e != 0 {
        ev_move(t, e + 56, 32);
    } else {
        e = px_bw_find(PX_W_SLOT, p + 16, p + 40);
        if e != 0 {
            ev_move(t, e + 64, 32);
        } else {
            if px_hon == 1 && load64(p + 152) != 0 {
                state_hint_set(load64(p + 152));
                px_hoff = px_hoff + 1;
            }
            st = state_sload(p + 16, p + 40, t);
        }
    }
    return px_dchk(p, t, dk, st);
}

// exec_par_commit (committer): replays the record at rec when every read
// still answers the same from the node state (an additive slot: any value
// below 2^192): IF_OK with if_success, if_gas_used and if_logs set; else
// IF_INVALID with nothing written (run the tx here); IF_UNAVAILABLE when a
// write failed.
// A record run on a speculated nonce (status 1, exec_par_run) has every
// read checked, whatever the window's notes or the block's writes say.
fn exec_par_commit(rec: u64, env: u64) -> u64 {
    if load64(rec) != 1 {
        return exec_par_commit1(rec, env);
    }
    px_nspec = px_nspec + 1;
    if px_spec_nochk == 1 {
        return exec_par_commit1(rec, env);
    }
    let full0 = px_full;
    px_full = 1;
    px_fast = 0;
    px_fidx = 0;
    let r = exec_par_commit1(rec, env);
    px_full = full0;
    if r != IF_OK {
        px_nspecbad = px_nspecbad + 1;
    }
    return r;
}

fn exec_par_commit1(rec: u64, env: u64) -> u64 {
    if px_fanon != 0 {
        px_fan_rec(rec);
        px_fm4 = 0;
        px_fm8 = 0;
    }
    if px_t == 0 {
        px_t = nd_alloc(128 + 16 * 96);
    }
    let t = px_t;
    let dk = px_t + 128;
    let pt0 = px_now();
    px_dn = 0;
    let p = rec + 32;
    if px_canary == 1 {
        p = px_skip_reads(p);
    }
    let fast = px_fast;
    px_fast = 0;
    if px_canary == 3 {
        fast = 0;                // every read checked
    }
    if fast == 0 && px_pnn != 0 {
        px_pn_flush();
    }
    if fast == 0 && px_bwn != 0 {
        px_bw_flush();
    }
    let fx = px_fidx;
    px_fidx = 0;
    let pw = rec + 32;
    if fast == 1 && fx != 0 && px_canary == 0 {
        // the worker's index (exec_par_index): only the delta-window slot
        // reads are checked, then straight to the writes
        let j = 0;
        while j < load64(fx) fuel 16 {
            if px_rslot(rec + load64(fx + 16 + 8 * j), t, dk) != 0 {
                return IF_INVALID;
            }
            j = j + 1;
        }
        pw = rec + load64(fx + 8);
        p = pw;
    }
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if fast == 1 && k < PX_W_DESTROY && (k != PX_R_SLOT || (load64(p + 112) & 1) != 1 || px_canary == 4) {
            // sharded commit: no other worker wrote the key (exec_par_cls;
            // TL_PAR_CANARY=4: its delta-window slots unchecked too, their
            // writes taken as recorded)
            k = 0;
            px_nfast = px_nfast + 1;
        } else if fast == 0 && k < PX_W_DESTROY && px_canary != 3 && px_full == 0 {
            // a key no tx of this block wrote reads as the workers saw it
            // (a fast record's delta-window slots are always checked: the
            // writes of the fast records before it are not noted yet)
            let a = p + 8;
            let s = 0;
            if k == PX_R_SLOT {
                a = p + 16;
                s = p + 40;
            }
            let kind = k;
            if k == PX_R_ACCT && load64(p + 32) != IF_OK {
                kind = PX_R_EXISTS;      // a slot write may make a missing account
            }
            if k == PX_R_ACCT && px_oon == 1 && px_omode != 2 && px_am_hit(p) == 1 {
                // the account as the committer last checked it in this
                // block, written by nobody since (px_am): one compare
                k = 0;
                px_amhit = px_amhit + 1;
            } else if px_wread(kind, a, s) == 0 {
                k = 0;
                px_skip = px_skip + 1;
            } else if px_ow != 0 && (k != PX_R_SLOT || (load64(p + 112) & 1) != 1) && px_oread(kind, a, s, px_ow) == 0 {
                // TL_PARX: nothing but this record's worker wrote the key
                // since the window began (a delta-window slot read is
                // always checked)
                k = 0;
                px_oskip = px_oskip + 1;
            } else {
                px_nchk = px_nchk + 1;
                if px_ow != 0 {
                    px_ochk = px_ochk + 1;
                }
            }
        }
        if px_fanon != 0 && k != 0 && k < PX_W_DESTROY {
            if k == PX_R_SLOT {
                px_fan_op(p + 16, p + 40, k);
            } else {
                px_fan_op(p + 8, 0, k);
            }
        }
        if k == PX_R_ACCT {
            tp_load_failed = 0;
            tp_live_empty = 0;
            if px_hon == 1 && load64(p + 128) != 0 {
                state_hint_set(load64(p + 128));
                px_hoff = px_hoff + 1;
            }
            let st = state_account(p + 8, t, t + 32);
            if st != load64(p + 32) || tp_load_failed != load64(p + 112) || tp_live_empty != load64(p + 120) {
                return px_why(p);
            }
            if st == IF_OK && (if_nonce != load64(p + 40) || hd_eq(t, p + 48, 32) == 0 || hd_eq(t + 32, p + 80, 32) == 0) {
                return px_why(p);
            }
            if st == IF_OK && px_oon == 1 {
                px_am_fill(p);
            }
        } else if k == PX_R_SLOT {
            if px_rslot(p, t, dk) != 0 {
                return IF_INVALID;
            }
        } else if k == PX_R_EXISTS {
            if px_fdn != 0 && px_fd_on(p + 8) == 1 {
                px_fd_flush();
            }
            if state_exists(p + 8) != load64(p + 32) {
                return px_why(p);
            }
        } else if k == PX_R_HASST {
            if px_fdn != 0 && px_fd_on(p + 8) == 1 {
                px_fd_flush();
            }
            if state_has_storage(p + 8) != load64(p + 32) {
                return px_why(p);
            }
        } else if k == PX_R_CC {
            let st = state_config_commitment(p + 8, t);
            if st != load64(p + 32) || px_cmp_word(st == IF_OK, t, p + 40) == 0 {
                return px_why(p);
            }
        }
        p = p + px_oplen(p);
    }
    let pt1 = px_now();
    px_c1 = px_c1 + pt1 - pt0;
    let note = 1;
    if fast == 1 {
        // noted when a later record's reads are checked (px_pn_flush)
        if px_pnn == PX_PNMAX {
            px_pn_flush();
            px_pnn = 0;
        }
        store64(px_pn + 8 * px_pnn, rec);
        px_pnn = px_pnn + 1;
        note = 0;
    }
    p = pw;
    px_ocur = px_ow;             // the node writes below are this record's worker's
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if note == 0 && px_bwn != 0 && (k == PX_W_DESTROY || k == PX_W_CODE || k == PX_W_CC || (k == PX_W_ACCT && px_bw_acct(p) == 0)) {
            px_bw_flush();       // written in order from here
        }
        if px_fanon != 0 && k >= PX_W_DESTROY && k < PX_W_SLOT {
            px_fan_op(p + 8, 0, k);
        }
        if k == PX_W_DESTROY {
            if note == 1 {
                px_wnote(p + 8, 0, 1);
            }
            if px_fdn != 0 {
                px_fd_flush();
            }
            if state_destroy(p + 8) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_CODE {
            if note == 1 {
                px_wnote(p + 8, 0, 0);
            }
            if state_set_code(p + 8, p + 40, load64(p + 32)) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_ACCT {
            if note == 1 {
                px_wnote(p + 8, 0, 0);
            }
            if note == 0 && px_bw_acct(p) == 1 {
                px_bw_put(PX_W_ACCT, p + 8, 0, p + 32);
            } else {
                if px_hon == 1 && load64(p + 104) != 0 {
                    state_hint_set(load64(p + 104));
                    px_hoff = px_hoff + 1;
                }
                state_set_account(p + 8, load64(p + 32), p + 40, p + 72);
            }
        } else if k == PX_W_CC {
            if note == 1 {
                px_wnote(p + 8, 0, 2);
            }
            if state_set_config_commitment(p + 8, p + 32) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_SLOT {
            let v = p + 64;
            let dl = 0;
            let j = 0;
            while j < px_dn fuel 16 {
                let d = dk + 96 * j;
                if px_eq20(d, p + 8) == 1 && px_eq32(d + 32, p + 32) == 1 {
                    px_dadd(t, p + 64, d + 64, t + 64);
                    v = t;
                    dl = 1;
                }
                j = j + 1;
            }
            if note == 1 {
                px_wnote(p + 8, p + 32, 0);
            }
            let e = px_fd_find(p + 8, p + 32);
            if e == 0 && dl == 1 && px_fdn < PX_FDMAX {
                // a delta-window slot (fee accounting every tx adds to):
                // kept here and written once, before exec next reads the
                // node (exec_par_sync)
                e = px_fd + 96 * px_fdn;
                ev_move(e, p + 8, 24);
                ev_move(e + 24, p + 32, 32);
                px_fdn = px_fdn + 1;
            }
            if px_fanon != 0 && e == 0 && dl == 0 {
                px_fan_op(p + 8, p + 32, k);
            }
            let ocs = px_ocur;
            if (e != 0 || dl == 1) && px_ocur != 0 {
                // a delta-window sum, or held back: the committer's value
                // from here, not the worker's (exec_par_onote)
                px_ocur = 0;
                exec_par_onote(p + 8, p + 32, 0);
            }
            if e != 0 {
                ev_move(e + 56, v, 32);
            } else if note == 0 {
                px_bw_put(PX_W_SLOT, p + 8, p + 32, v);
            } else {
                if px_hon == 1 && load64(p + 96) != 0 {
                    state_hint_set(load64(p + 96));
                    px_hoff = px_hoff + 1;
                }
                state_sstore(p + 8, p + 32, v);
            }
            px_ocur = ocs;
        }
        p = p + px_oplen(p);
    }
    if px_fanon != 0 {
        px_fan_done();
    }
    px_ocur = 0;
    px_dirty = 1;
    px_c2 = px_c2 + px_now() - pt1;
    if_success = load64(rec + 8);
    if_gas_used = load64(rec + 16);
    let lo = load64(rec + 24);
    if_logs_len = load64(rec + lo);
    if_logs = rec + lo + 8;
    hd_txg(env, IF_OK);
    return IF_OK;
}

// The canary's record walk: past the reads to the first write.
fn px_skip_reads(p: u64) -> u64 {
    while load64(p) != PX_END && load64(p) < PX_W_DESTROY fuel 1048576 {
        p = p + px_oplen(p);
    }
    return p;
}

// Before exec runs on the committer: writes the deferred delta-window
// slots and drops exec's caches when a replay wrote the node state behind
// them.
fn exec_par_sync() -> u64 {
    if px_bwn != 0 {
        px_bw_flush();
    }
    if px_fdn != 0 {
        px_fd_flush();
    }
    if px_dirty == 1 {
        tp_miss = 0;
        sx_reset();
        tp_miss = 1;
        px_dirty = 0;
    }
    return 0;
}

fn px_kemit(out: u64, n: u64, cap: u64, x: u64) -> u64 {
    if n < cap {
        store64(out + 8 * n, x);
    }
    return n + 1;
}

// The key words of the record's writes appended at out (cap words): their
// count (above cap when they did not fit).
fn exec_par_wkeys(rec: u64, out: u64, cap: u64) -> u64 {
    let nd = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        if load64(p) == PX_R_SLOT && (load64(p + 112) & 1) == 1 && nd < 16 {
            px_kd[nd] = px_kkey(px_wh(p + 16, p + 40, 3));
            nd = nd + 1;
        }
        p = p + px_oplen(p);
    }
    let n = 0;
    p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_SLOT {
            let x = px_kkey(px_wh(p + 8, p + 32, 3));
            let d = 0;
            let j = 0;
            while j < nd fuel 16 {
                if px_kd[j] == x {
                    d = 1;
                }
                j = j + 1;
            }
            n = px_kemit(out, n, cap, x | d);
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 4)));
        } else if k == PX_W_CC {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 5)));
        } else if k == PX_W_ACCT || k == PX_W_CODE {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 1)));
        } else if k == PX_W_DESTROY {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 1)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 2)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 4)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 5)));
        }
        p = p + px_oplen(p);
    }
    return n;
}

// An owner table part at tab: word 0 its capacity (a power of 2), then from
// tab + 64 16-byte cells: key word, writers (bit w a plain write by worker
// w, bit 16 + w a delta-window one).
fn exec_par_kinit(tab: u64, cap: u64) -> u64 {
    store64(tab, cap);
    let i = 0;
    while i < 2 * cap fuel 18446744073709551615 {
        store64(tab + 64 + 8 * i, 0);
        i = i + 1;
    }
    return 0;
}

fn exec_par_kput(tab: u64, x: u64, w: u64) -> u64 {
    let key = x & 18446744073709551614;
    let bit = 1 << w;
    if (x & 1) == 1 {
        bit = 1 << (16 + w);
    }
    let m = load64(tab) - 1;
    let i = (key >> 1) & m;
    while 1 fuel 18446744073709551615 {
        let c = tab + 64 + 16 * i;
        let e = load64(c);
        if e == 0 {
            store64(c, key);
            store64(c + 8, bit);
            return 0;
        }
        if e == key {
            store64(c + 8, load64(c + 8) | bit);
            return 0;
        }
        i = (i + 1) & m;
    }
    return 0;
}

// The writers of key word x: the part (x >> 40) % n of the table at tabs,
// stride bytes apart.
fn px_kmask(tabs: u64, stride: u64, n: u64, x: u64) -> u64 {
    let tab = tabs + stride * ((x >> 40) % n);
    let m = load64(tab) - 1;
    let i = (x >> 1) & m;
    while 1 fuel 18446744073709551615 {
        let c = tab + 64 + 16 * i;
        let e = load64(c);
        if e == 0 {
            return 0;
        }
        if e == x {
            return load64(c + 8);
        }
        i = (i + 1) & m;
    }
    return 0;
}

// 1 when a worker other than those in om (as writer bits) wrote x, plainly
// or (any 1) as a delta-window slot as well.
fn px_kother(tabs: u64, stride: u64, n: u64, x: u64, om: u64, any: u64) -> u64 {
    let m = px_kmask(tabs, stride, n, x);
    if any == 1 {
        m = m | (m >> 16);
    }
    if (m & om) != 0 {
        return 1;
    }
    return 0;
}

// Worker w's record at rec: 1 when no other worker wrote a key it reads
// (px_wread's tags; a delta-window slot read only against plain writes),
// else 2. TL_PAR_CANARY=4 marks every record 1 (and the committer leaves
// their delta-window reads unchecked).
fn exec_par_cls(rec: u64, tabs: u64, stride: u64, n: u64, w: u64) -> u64 {
    if px_canary == 4 {
        return 1;
    }
    let om = 65535 ^ (1 << w);
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        let c = 0;
        if k == PX_R_SLOT {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 16, p + 40, 3)), om, 1 - (load64(p + 112) & 1));
            c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 16, 0, 2)), om, 1);
        } else if k == PX_R_ACCT {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 1)), om, 1);
            if load64(p + 32) != IF_OK {
                c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
            }
        } else if k == PX_R_EXISTS {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 1)), om, 1);
            c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
        } else if k == PX_R_HASST {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
        } else if k == PX_R_CC {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 5)), om, 1);
        }
        if c != 0 {
            return 2;
        }
        p = p + px_oplen(p);
    }
    return 1;
}

// Worker: the fast-commit index of the record at rec, written at out (room
// bytes): the count of its delta-window slot reads, the offset of its first
// write, then the reads' offsets, so a fast commit goes straight to them;
// its size, 0 when it does not fit (the committer walks the record).
fn exec_par_index(rec: u64, out: u64, room: u64) -> u64 {
    let n = 0;
    let w = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_R_SLOT && (load64(p + 112) & 1) == 1 {
            if n == 16 || 8 * (n + 3) > room {
                return 0;
            }
            store64(out + 16 + 8 * n, p - rec);
            n = n + 1;
        } else if k >= PX_W_DESTROY && w == 0 {
            w = p - rec;
        } else if k < PX_W_DESTROY && w != 0 {
            return 0;                // a read after a write
        }
        p = p + px_oplen(p);
    }
    if room < 16 {
        return 0;
    }
    if w == 0 {
        w = p - rec;
    }
    store64(out, n);
    store64(out + 8, w);
    return 16 + 8 * n;
}

// ---- record hints (store/state.tl state_hint_*) ----------------------------
// After a worker's tx, px_hints notes in each account and slot read of its
// record the address of the state record its own tables hold for the key
// (0: none). The committer offers it to the node state with the read's check
// (state_hint_set), which takes it only when it is the committer's own
// record of that key, and, a few records ahead, brings those records into
// the cache (exec_par_pf), so the check finds them without probing the
// tables.
@total fn exec_par_hints(on: u64) -> u64 {
    px_hon = on;
    return 0;
}

fn px_hints(p: u64) -> u64 {
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_R_ACCT {
            store64(p + 128, state_hint_find(p + 8, 0));
        } else if k == PX_R_SLOT {
            store64(p + 152, state_hint_find(p + 16, p + 40));
        } else if k == PX_W_ACCT {
            store64(p + 104, state_hint_find(p + 8, 0));
        } else if k == PX_W_SLOT {
            store64(p + 96, state_hint_find(p + 8, p + 32));
        }
        p = p + px_oplen(p);
    }
    return 0;
}

// The committer, a few records ahead of rec's replay: its reads' hinted
// records into the cache. Reads come first in a record and have fixed
// lengths, so the walk stops at the first write or after 64 reads.
fn exec_par_pf(rec: u64) -> u64 {
    if px_hon == 0 {
        return 0;
    }
    let p = rec + 32;
    let n = 0;
    while n < 64 fuel 64 {
        let k = load64(p);
        if k == PX_R_ACCT {
            state_hint_pf(load64(p + 128));
            p = p + 136;
        } else if k == PX_R_SLOT {
            state_hint_pf(load64(p + 152));
            p = p + 160;
        } else if k == PX_R_EXISTS || k == PX_R_HASST {
            p = p + 40;
        } else if k == PX_R_CC {
            p = p + 72;
        } else {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}

// ---- window owners (TL_PARX_OWN, default 1; node/import.tl imp_px_exec) ----
// Under TL_PARX a worker runs window g's transactions over the committer's
// state at g's start (it followed g - 1's log to its end first, or forked
// there) plus its own records' writes, in order. So a record's read of a
// key nothing wrote since g started, or whose last write was a record of
// the same worker taken as recorded, answers what the worker saw, and its
// check can go. The committer notes the last writer of every key it writes
// in the window (exec/par_ahead.tl's log hooks see every node write): w + 1
// for a record of worker w, PX_OFOR for anything else (its own runs, system
// transactions, block writes, delta-window slots, the deferred writes). A
// record the committer refuses, and a late transaction a worker ran anyway,
// leave their writes in that worker's state only: their keys are noted
// PX_OFOR (exec_par_ofore); a worker that ran a transaction with writes and
// no record checks every read until the window ends (import.tl
// imp_po_taint). Keys are 56 bits of px_wh's hash (two keys sharing them
// would share a writer: about 1 in 10^5 windows of a million keys, and the
// roots verifier would still catch the block); a full table, or a window
// log that cannot be followed, turns the skips off until the next window.
const PX_ON = 2097152;        // entries (a power of 2)
const PX_OMAX = 1572864;      // 3/4: then every read is checked
const PX_OFOR = 255;          // writer: the committer
const PX_OKEY = 18446744073709551360;   // an entry's key bits: all but the low byte, its writer
@range(140737488355328) var px_ot: u64;    // entries: key hash bits | last writer (0: empty)
@capacity(PX_OMAX, drop) var px_onn: u64;
var px_odn: u64;              // 1: a destruction was noted this window (a slot read looks at it)
var px_oon: u64;              // 1: this window's notes hold
var px_ocur: u64;             // writer of the node writes now (0: the committer)
var px_ow: u64;               // the record being taken: its worker + 1 (0: check every read)
var px_omode: u64;            // TL_PARX_OWN: 0 off, 1 on, 2 canary (every plain read skipped), 3 px_am's canary (px_am_hit)
var px_oskip: u64;            // reads not checked (exec_par_ostat 0)
var px_ochk: u64;             // reads checked under TL_PARX (1)
var px_ooff: u64;             // windows whose notes went off (2)
var px_rok: u64;              // worker: the last exec_par_run ran with writes and gave no record

@total fn exec_par_omode(m: u64) -> u64 {
    px_omode = m;
    return 0;
}

// TL_PARX_SPEC (exec/par_ahead.tl): in its workers (pax_child, wk 1) any
// nonzero mode speculates a sender's nonce (exec_par_run); in the committer
// (pax_init, wk 0) mode 2 (diagnostics) takes speculated records like any
// other, with the block's and the window's skips: on the Moderato replay
// the reads that refuse them are refused that way too, so mode 1's full
// check is what keeps a wrong guess out in the case no skip covers (a
// sender's account no transaction of the window wrote).
var px_spec_on: u64;
var px_spec_nochk: u64;
var px_nspec: u64;            // committer: speculated-nonce records offered, refused
var px_nspecbad: u64;
var px_nsb: u64;              // px_nonce_set's scratch: balance 32, code hash 32

@total fn exec_par_smode(m: u64, wk: u64) -> u64 {
    if wk == 1 {
        px_spec_on = 0;
        if m != 0 {
            px_spec_on = 1;
        }
        return 0;
    }
    px_spec_nochk = 0;
    if m == 2 {
        px_spec_nochk = 1;
    }
    return 0;
}

// The sender's nonce in this worker's state set to the failed tx's (exec
// tx.tl left it at TX_NONCE) when that is above it: 1 when set.
fn px_nonce_set(sender: u64) -> u64 {
    let tn = tz_f(TX_NONCE);
    if w_fits64(tn) == 0 {
        return 0;
    }
    let want = w_low64(tn);
    if px_nsb == 0 {
        px_nsb = nd_alloc(64);
    }
    if state_account(sender, px_nsb, px_nsb + 32) != IF_OK {
        return 0;
    }
    if if_nonce >= want {
        return 0;
    }
    if state_set_account(sender, want, px_nsb, px_nsb + 32) != IF_OK {
        return 0;
    }
    return 1;
}

@total fn exec_par_ostat(i: u64) -> u64 {
    if i == 0 {
        return px_oskip;
    }
    if i == 1 {
        return px_ochk;
    }
    if i == 3 {
        return px_nspec;
    }
    if i == 4 {
        return px_nspecbad;
    }
    if i == 5 {
        return px_amhit;
    }
    return px_ooff;
}

@total fn exec_par_rok() -> u64 {
    return px_rok;
}

// The committer starts a window's notes (on 1 with TL_PARX_OWN) or keeps
// none (0).
@trusted("zeroes the PX_ON words of px_ot, allocated here at 8 * PX_ON bytes") fn exec_par_oclear(on: u64) -> u64 {
    if on == 1 && px_ot == 0 {
        px_ot = arena_alloc(8 * PX_ON);
        px_onn = 0;
    }
    if px_onn != 0 {
        let z = 0;
        while z < PX_ON fuel PX_ON {
            span_st64(px_ot, PX_ON, z, 0);
            z = z + 1;
        }
    }
    px_onn = 0;
    px_odn = 0;
    px_oon = 0;
    exec_par_amclear();
    if on == 1 && px_omode != 0 {
        px_oon = 1;
    }
    px_ocur = 0;
    px_ow = 0;
    return 0;
}

// Notes off for the rest of the window (a full table, a log the workers
// cannot follow).
@total fn exec_par_ooff() -> u64 {
    if px_oon == 1 && px_ooff < 4294967296 {
        px_ooff = px_ooff + 1;
    }
    px_oon = 0;
    px_ow = 0;
    exec_par_amclear();
    return 0;
}

// One 8-byte entry per key (one cache line a probe): the hash's high 56
// bits, nonzero, and the writer in the low byte.
fn px_oput(h: u64, o: u64) -> u64 {
    let kp = (h | 256) & PX_OKEY;
    let i = (h >> 8) & (PX_ON - 1);
    let n = 0;
    while n < PX_ON fuel PX_ON {
        let e = span_ld64(px_ot, PX_ON, i);
        if (e & PX_OKEY) == kp {
            span_st64(px_ot, PX_ON, i, kp | (o & 255));
            return 0;
        }
        if e == 0 {
            if px_onn >= PX_OMAX {
                return exec_par_ooff();
            }
            span_st64(px_ot, PX_ON, i, kp | (o & 255));
            px_onn = px_onn + 1;
            return 0;
        }
        i = (i + 1) & (PX_ON - 1);
        n = n + 1;
    }
    return exec_par_ooff();
}

// 1 when the key hash h's last writer is neither nobody nor w1
fn px_oother(h: u64, w1: u64) -> u64 {
    let kp = (h | 256) & PX_OKEY;
    let i = (h >> 8) & (PX_ON - 1);
    let n = 0;
    while n < PX_ON fuel PX_ON {
        let e = span_ld64(px_ot, PX_ON, i);
        if e == 0 {
            return 0;
        }
        if (e & PX_OKEY) == kp {
            if (e & 255) == w1 {
                return 0;
            }
            return 1;
        }
        i = (i + 1) & (PX_ON - 1);
        n = n + 1;
    }
    return 1;
}

// The committer's node write (par_ahead.tl pax_lg_*), tagged as px_wnote:
// a slot (k32 nonzero), else what 0 the account's fields or code, 1 its
// destruction, 2 its config commitment.
@pre(a20 < TP_ADDR_MAX) fn exec_par_onote(a20: u64, k32: u64, what: u64) -> u64 {
    if k32 == 0 && px_am != 0 {
        px_am_drop(a20);
    }
    if px_oon == 0 {
        return 0;
    }
    let o = px_ocur;
    if o == 0 {
        o = PX_OFOR;
    }
    if k32 != 0 {
        px_oput(px_wh(a20, k32, 3), o);
        px_oput(px_wh(a20, 0, 4), o);
        return 0;
    }
    if what == 2 {
        px_oput(px_wh(a20, 0, 5), o);
        return 0;
    }
    px_oput(px_wh(a20, 0, 1), o);
    if what == 1 {
        px_odn = 1;
        px_oput(px_wh(a20, 0, 2), o);
        px_oput(px_wh(a20, 0, 4), o);
        px_oput(px_wh(a20, 0, 5), o);
    }
    return 0;
}

// 1 when a read of worker w1 - 1's record must be checked (px_wread's kinds)
@pre(a20 < TP_ADDR_MAX) fn px_oread(kind: u64, a20: u64, k32: u64, w1: u64) -> u64 {
    if px_oon == 0 || w1 == 0 {
        return 1;
    }
    if px_omode == 2 {
        return 0;                // the canary: every plain read taken as seen
    }
    if kind == PX_R_SLOT {
        if px_oother(px_wh(a20, k32, 3), w1) == 1 {
            return 1;
        }
        if px_odn == 0 {
            return 0;            // no account destroyed this window
        }
        return px_oother(px_wh(a20, 0, 2), w1);
    }
    if kind == PX_R_CC {
        return px_oother(px_wh(a20, 0, 5), w1);
    }
    if kind == PX_R_HASST {
        return px_oother(px_wh(a20, 0, 4), w1);
    }
    if kind == PX_R_EXISTS {
        if px_oother(px_wh(a20, 0, 1), w1) == 1 {
            return 1;
        }
        return px_oother(px_wh(a20, 0, 4), w1);
    }
    return px_oother(px_wh(a20, 0, 1), w1);
}

// ---- the committer's account memo (TL_PARX, with the window owners) ----
// A handful of system accounts (the fee manager 0xfeec, 0xaaaaaaaa,
// pathUSD, the nonce precompile) are read by nearly every record, and the
// committer's own runs, system transactions and delta-window sums write
// them as PX_OFOR: from there to the window's end each of those reads was
// a full check (px_oread's hash and probe, then the node's). px_am keeps,
// per address, the account as a full check last found it (status IF_OK,
// load_failed, live_empty, nonce, balance, code hash): a later read that
// answers the same is taken with one compare, with no hash and no probe.
// An entry holds only while nothing wrote the account since it was filled:
// every node write of an account's fields, code, destruction or config
// commitment drops it (exec_par_onote, which par_ahead.tl's log hooks call
// for every node write while the window's notes hold), and the whole memo
// goes at every block's start and abort (node/rpc_trace_state.tl: an
// aborted block puts the node back without a write to note) and whenever
// the notes start or go off. A read that answers otherwise falls through
// to the full check, which refuses it. Slot writes leave an existing
// account's fields as they were, so they keep its entry.
const PX_AMN = 256;           // entries (a power of 2), 128 bytes each, direct-mapped
var px_am: u64;               // 0: none yet
var px_amep: u64;             // the memo's epoch: an entry holds when its word 0 equals it
var px_amhit: u64;            // reads the memo took (exec_par_ostat 5)
var px_amoff: u64;            // 1: the epoch ran out, no entry holds

@total fn exec_par_amclear() -> u64 {
    if px_amep < 4611686018427387904 {
        px_amep = px_amep + 1;
    } else {
        px_amoff = 1;         // never in practice: the memo off from here
    }
    return 0;
}

fn px_am_ix(a20: u64) -> u64 {
    let x = load64(a20) ^ load64(a20 + 12);
    return px_am + 128 * (wmul(x ^ (x >> 29), 11400714819323198485) >> 56);
}

// 1 when the R_ACCT read at p answers what the memo holds for its address
fn px_am_hit(p: u64) -> u64 {
    if px_am == 0 || px_amoff == 1 || load64(p + 32) != IF_OK {
        return 0;
    }
    let e = px_am_ix(p + 8);
    if px_omode == 3 && load64(e) == px_amep && load64(e + 8) == load64(p + 8) && load64(e + 16) == load64(p + 16) && load64(e + 24) == load64(p + 20) {
        // TL_PARX_OWN=3, the memo's canary: every read of an address it
        // holds answers a wrong nonce, which the memo and then the full
        // check must refuse (parx_amhit 0, the record run again)
        store64(p + 40, load64(p + 40) + 1);
    }
    if load64(e) != px_amep || load64(e + 8) != load64(p + 8) || load64(e + 16) != load64(p + 16) || load64(e + 24) != load64(p + 20) {
        return 0;
    }
    if load64(e + 32) != load64(p + 112) || load64(e + 40) != load64(p + 120) || load64(e + 48) != load64(p + 40) {
        return 0;
    }
    if hd_eq(e + 56, p + 48, 32) == 0 || hd_eq(e + 88, p + 80, 32) == 0 {
        return 0;
    }
    return 1;
}

// The R_ACCT read at p just passed its full check with status IF_OK.
fn px_am_fill(p: u64) -> u64 {
    if px_am == 0 {
        px_am = nd_alloc(128 * PX_AMN);
        let z = 0;
        while z < PX_AMN fuel PX_AMN {
            store64(px_am + 128 * z, 0);
            z = z + 1;
        }
        if px_amep == 0 {
            px_amep = 1;
        }
    }
    let e = px_am_ix(p + 8);
    store64(e + 8, load64(p + 8));
    store64(e + 16, load64(p + 16));
    store64(e + 24, load64(p + 20));
    store64(e + 32, load64(p + 112));
    store64(e + 40, load64(p + 120));
    store64(e + 48, load64(p + 40));
    ev_move(e + 56, p + 48, 32);
    ev_move(e + 88, p + 80, 32);
    store64(e, px_amep);
    return 0;
}

fn px_am_drop(a20: u64) -> u64 {
    let e = px_am_ix(a20);
    if load64(e + 8) == load64(a20) && load64(e + 16) == load64(a20 + 8) && load64(e + 24) == load64(a20 + 12) {
        store64(e, 0);
    }
    return 0;
}

// The next record taken is worker w1 - 1's (0: none, every read checked).
@total fn exec_par_own(w1: u64) -> u64 {
    px_ow = 0;
    if px_oon == 1 {
        px_ow = w1;
    }
    px_ocur = 0;
    return 0;
}

// The writes of the record at rec stay in its worker's state only (refused,
// or run after the committer took the transaction itself): their keys are
// the committer's from here.
fn exec_par_ofore(rec: u64) -> u64 {
    if px_oon == 0 {
        return 0;
    }
    let oc = px_ocur;
    px_ocur = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_DESTROY {
            exec_par_onote(p + 8, 0, 1);
        } else if k == PX_W_CODE || k == PX_W_ACCT {
            exec_par_onote(p + 8, 0, 0);
        } else if k == PX_W_CC {
            exec_par_onote(p + 8, 0, 2);
        } else if k == PX_W_SLOT {
            exec_par_onote(p + 8, p + 32, 0);
        }
        p = p + px_oplen(p);
    }
    px_ocur = oc;
    return 0;
}

@legacy;

// ---- TL_PX_FAN (diagnostics): shard fan-out of the replayed records ----
// For S = 4 and 8 shards: how many shards each replayed record's keys
// touch, and each shard's share of the keys, under four keyings: 0 every
// key by its own hash (an account's fields by address, a slot by address
// and slot); 1 every key by its address; 2 as 0 without the delta-window
// slots (fee accounting, commutative adds); 3 as 2, writes only; 4 the
// committer's own work (the reads it checked, the writes it applied
// outside the delta windows) per committed record, with its hottest keys
// (PXHK: count, op kind, address, slot's last 8 bytes). Moderato
// 350001..351000 at S = 4: 56% of the records' mode 4 keys span all 4
// shards, the busiest shard holds 40% of the keys.
var px_fan: u64;       // 0: off; else 4096 bytes of counters
var px_fanon: u64;
var px_fm4: u64;       // mode 4 masks of the record being committed (S = 4, 8)
var px_fm8: u64;

fn px_fan_op(a: u64, s: u64, k: u64) -> u64 {
    let h = px_wh(a, 0, 1);
    if s != 0 {
        h = px_wh(a, s, 3);
    }
    px_fm4 = px_fm4 | (1 << ((h >> 40) & 3));
    px_fm8 = px_fm8 | (1 << ((h >> 40) & 7));
    px_hk_add(h + 7919 * k, a, s, k);
    px_fan_add(320 + ((h >> 40) & 3), 1);
    px_fan_add(328 + ((h >> 40) & 7), 1);
    return 0;
}

// mode 4's tally of a committed record
fn px_fan_done() -> u64 {
    let si = 0;
    while si < 2 fuel 2 {
        let x = px_fm4;
        if si == 1 {
            x = px_fm8;
        }
        let c = 0;
        let b = 0;
        while b < 8 fuel 8 {
            c = c + ((x >> b) & 1);
            b = b + 1;
        }
        px_fan_add(128 + 16 * si + c, 1);
        si = si + 1;
    }
    return 0;
}

@total fn exec_par_fanmode(on: u64) -> u64 {
    px_fanon = on;
    return 0;
}

fn px_fan_add(i: u64, v: u64) -> u64 {
    if i < 512 {
        store64(px_fan + 8 * i, load64(px_fan + 8 * i) + v);
    }
    return 0;
}

fn px_fan_rec(rec: u64) -> u64 {
    if px_fan == 0 {
        px_fan = nd_alloc(4096);
        let z = 0;
        while z < 512 fuel 512 {
            store64(px_fan + 8 * z, 0);
            z = z + 1;
        }
    }
    let nd = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        if load64(p) == PX_R_SLOT && (load64(p + 112) & 1) == 1 && nd < 16 {
            px_kd[nd] = px_wh(p + 16, p + 40, 3);
            nd = nd + 1;
        }
        p = p + px_oplen(p);
    }
    // mask words: mode m, size index si at px_fan + 3200 + 8 * (2 m + si)
    let z = 0;
    while z < 8 fuel 8 {
        store64(px_fan + 3200 + 8 * z, 0);
        z = z + 1;
    }
    let nops = 0;
    p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        let a = p + 8;
        let s = 0;
        if k == PX_R_SLOT {
            a = p + 16;
            s = p + 40;
        } else if k == PX_W_SLOT {
            s = p + 32;
        }
        let hk = px_wh(a, 0, 1);
        if s != 0 {
            hk = px_wh(a, s, 3);
        }
        let ha = px_wh(a, 0, 1);
        let dl = 0;
        if s != 0 {
            let j = 0;
            while j < nd fuel 16 {
                if px_kd[j] == hk {
                    dl = 1;
                }
                j = j + 1;
            }
        }
        let wr = 0;
        if k >= PX_W_DESTROY {
            wr = 1;
        }
        nops = nops + 1;
        let m = 0;
        while m < 4 fuel 4 {
            let h = hk;
            if m == 1 {
                h = ha;
            }
            let use = 1;
            if m >= 2 && dl == 1 {
                use = 0;
            }
            if m == 3 && wr == 0 {
                use = 0;
            }
            if use == 1 {
                let si = 0;
                while si < 2 fuel 2 {
                    let sz = 4;
                    if si == 1 {
                        sz = 8;
                    }
                    let sh = (h >> 40) & (sz - 1);
                    let mw = px_fan + 3200 + 8 * (2 * m + si);
                    store64(mw, load64(mw) | (1 << sh));
                    px_fan_add(256 + 16 * m + 8 * si + sh, 1);
                    si = si + 1;
                }
            }
            m = m + 1;
        }
        p = p + px_oplen(p);
    }
    let m2 = 0;
    while m2 < 4 fuel 4 {
        let si = 0;
        while si < 2 fuel 2 {
            let x = load64(px_fan + 3200 + 8 * (2 * m2 + si));
            let c = 0;
            let b = 0;
            while b < 8 fuel 8 {
                c = c + ((x >> b) & 1);
                b = b + 1;
            }
            px_fan_add(32 * m2 + 16 * si + c, 1);
            si = si + 1;
        }
        m2 = m2 + 1;
    }
    px_fan_add(480, 1);
    px_fan_add(481, nops);
    px_fan_add(482, nd);
    return 0;
}

// The summary's fan-out lines (one per keying and size).
@trusted("prints the TL_PX_FAN counters at px_fan (4096 bytes, nd_alloc) when set") fn exec_par_fan_put() -> u64 {
    if px_fan == 0 {
        return 0;
    }
    put(10);
    put(80); put(88); put(70); put(65); put(78);      // PXFAN
    put(32); put(114); put(61); put_num(load64(px_fan + 8 * 480));
    put(32); put(111); put(61); put_num(load64(px_fan + 8 * 481));
    put(32); put(100); put(61); put_num(load64(px_fan + 8 * 482));
    put(32); put(99); put(49); put(61); put_num(px_c1);
    put(32); put(99); put(50); put(61); put_num(px_c2);
    let m = 0;
    while m < 5 fuel 5 {
        let si = 0;
        while si < 2 fuel 2 {
            put(10);
            put(80); put(88); put(70); put(65); put(78);
            put(32); put(109); put(61); put_num(m);
            put(32); put(115); put(61); put_num(4 + 4 * si);
            put(32); put(104); put(61);                      // h=n0,n1,...
            let c = 0;
            while c < 9 fuel 9 {
                put_num(load64(px_fan + 8 * (32 * m + 16 * si + c)));
                put(44);
                c = c + 1;
            }
            put(32); put(108); put(61);                      // l=shard loads
            let sh = 0;
            while sh < 4 + 4 * si fuel 8 {
                put_num(load64(px_fan + 8 * (256 + 16 * m + 8 * si + sh)));
                put(44);
                sh = sh + 1;
            }
            si = si + 1;
        }
        m = m + 1;
    }
    put(10);
    px_hk_put();
    return 0;
}

// TL_PX_FAN's hot keys: the committer's work by key (mode 4), 16384
// entries of 64 bytes (hash, count, slot flag, address 24 bytes, slot's
// last 8 bytes), the top 16 printed.
var px_hk: u64;

fn px_hk_add(h: u64, a: u64, s: u64, k: u64) -> u64 {
    if px_hk == 0 {
        px_hk = nd_alloc(1048576);
        let z = 0;
        while z < 131072 fuel 131072 {
            store64(px_hk + 8 * z, 0);
            z = z + 1;
        }
    }
    let i = h & 16383;
    let n = 0;
    while n < 64 fuel 64 {
        let e = px_hk + 64 * i;
        if load64(e + 8) == 0 {
            store64(e, h);
            store64(e + 8, 1);
            store64(e + 16, 2 * k);
            if s != 0 {
                store64(e + 16, 2 * k + 1);
                store64(e + 48, load64(s + 24));
            }
            store64(e + 24, load64(a));
            store64(e + 32, load64(a + 8));
            store64(e + 40, load64(a + 16));
            return 0;
        }
        if load64(e) == h {
            store64(e + 8, load64(e + 8) + 1);
            return 0;
        }
        i = (i + 1) & 16383;
        n = n + 1;
    }
    return 0;
}

@trusted("prints the top 16 of px_hk (16384 x 64 bytes, nd_alloc) when set") fn px_hk_put() -> u64 {
    if px_hk == 0 {
        return 0;
    }
    let t = 0;
    while t < 24 fuel 24 {
        let bi = 0;
        let bc = 0;
        let i = 0;
        while i < 16384 fuel 16384 {
            let c = load64(px_hk + 64 * i + 8);
            if c > bc && c < 1099511627776 {
                bc = c;
                bi = i;
            }
            i = i + 1;
        }
        if bc == 0 {
            return 0;
        }
        let e = px_hk + 64 * bi;
        put(80); put(88); put(72); put(75); put(32);       // PXHK
        put_num(bc);
        put(32); put(107); put(61);                        // k=op kind
        put_num(load64(e + 16) >> 1);
        put(32);
        put_hex(e + 24, 20);
        if (load64(e + 16) & 1) == 1 {
            put(32);
            put_hex(e + 48, 8);
        }
        put(10);
        store64(e + 8, bc + 1099511627776);                 // printed
        t = t + 1;
    }
    return 0;
}
