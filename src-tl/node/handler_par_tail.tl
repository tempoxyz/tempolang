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
            let hh = px_rkh(k, p, a, s);
            if px_wread(kind, a, s, hh) == 0 {
                k = 0;
                px_skip = px_skip + 1;
            } else if px_ow != 0 && (k != PX_R_SLOT || (load64(p + 112) & 1) != 1) && px_oread(kind, a, s, px_ow, hh, px_rvs(k, p)) == 0 {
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
            store64(p + 136, px_wh(p + 8, 0, 1) ^ px_hcan);
        } else if k == PX_R_SLOT {
            store64(p + 152, state_hint_find(p + 16, p + 40));
            store64(p + 160, px_wh(p + 16, p + 40, 3) ^ px_hcan);
        } else if k == PX_W_ACCT {
            store64(p + 104, state_hint_find(p + 8, 0));
        } else if k == PX_W_SLOT {
            store64(p + 96, state_hint_find(p + 8, p + 32));
        }
        p = p + px_oplen(p);
    }
    return 0;
}

// Key hashes: px_hints also puts each account and slot read's key hash
// (px_wh: tag 1 for an account's fields, 3 for a slot) in its record, so
// the committer, a few records ahead (exec_par_pf), brings in the entries
// its checks probe for that key: the window's owner table (px_oread) and
// the block's written-key table (px_wread). The committer still hashes the
// key itself when it takes the read (px_rkh), once for both tables; the
// worker's hash only picks the cache lines. TL_PX_HCAN=1 (the canary):
// workers write wrong hashes and the committer probes with them instead,
// which must break the chain.
var px_hcan: u64;             // 0, or the canary's mask on the workers' hashes
var px_hcanon: u64;           // 1: the committer takes the workers' hashes as they are
var px_pfc: u64;              // prefetcht0 [rdi]; prefetcht0 [rdi + 64]; ret

fn exec_par_hcan(on: u64) -> u64 {
    px_hcan = 0;
    px_hcanon = 0;
    if on == 1 {
        px_hcan = 0x5bd1e9955bd1e995;
        px_hcanon = 1;
    }
    return 0;
}

// The table entries a check of key hash h probes first, into the cache.
fn px_opf(h: u64) -> u64 {
    if h == 0 {
        return 0;
    }
    if px_pfc == 0 {
        px_pfc = mmap(4096);
        store64(px_pfc, 0xc3404f180f0f180f);    // as store/state.tl st_pf_code
        mprotect(px_pfc, 4096, 5);
    }
    if px_oon == 1 && px_ot != 0 {
        call2(px_pfc, wadd(px_ot, 8 * ((h >> 8) & (PX_ON - 1))), 0);
    }
    if px_wson == 1 && px_ws != 0 {
        call2(px_pfc, wadd(px_ws, 8 * (h & (PX_WSN - 1))), 0);
    }
    return 0;
}

// The key hash of the read at p (kind k, key a20 and k32) for px_wread and
// px_oread: tag 1 for an account read, 3 for a slot read, 0 for the rest
// (they hash their own keys).
@pre(a20 < TP_ADDR_MAX) fn px_rkh(k: u64, p: u64, a20: u64, k32: u64) -> u64 {
    if k == PX_R_ACCT {
        if px_hcanon == 1 && load64(p + 136) != 0 {
            return load64(p + 136);
        }
        return px_wh(a20, 0, 1);
    }
    if k == PX_R_SLOT {
        if px_hcanon == 1 && load64(p + 160) != 0 {
            return load64(p + 160);
        }
        return px_wh(a20, k32, 3);
    }
    return 0;
}

// The committer, a few records ahead of rec's replay: its reads' hinted
// records and key-hash table entries, and its writes' hinted records, into
// the cache (the first 96 entries of the record).
fn exec_par_pf(rec: u64) -> u64 {
    if px_hon == 0 {
        return 0;
    }
    let p = rec + 32;
    let n = 0;
    while n < 96 fuel 96 {
        let k = load64(p);
        if k == PX_R_ACCT {
            state_hint_pf(load64(p + 128));
            px_opf(load64(p + 136));
        } else if k == PX_R_SLOT {
            state_hint_pf(load64(p + 152));
            px_opf(load64(p + 160));
        } else if k == PX_W_SLOT {
            state_hint_pf(load64(p + 96));
        } else if k == PX_W_ACCT {
            state_hint_pf(load64(p + 104));
        } else if k == PX_END {
            return 0;
        }
        p = p + px_oplen(p);
        n = n + 1;
    }
    return 0;
}

// ---- worker-side validation (TL_PX_WV) ----------------------------------
// TL_PX_WV=1: the window owners (px_oput, px_oother) live in a table shared
// with the workers (px_vt, PX_VN lines of 64 bytes: key hash, gen << 40 |
// seq << 8 | 1 when the value is in, writer, the slot value (4 words), a
// version that is odd while the committer writes the line). seq is the
// window transaction the committer was at (exec/par_ahead.tl PAX_POS) when
// it wrote the key; lines of other windows read as empty, so the table is
// never cleared. A slot write's value goes in with it (exec_par_wvslot,
// from par_ahead.tl pax_lg_slot); any other note of a slot (a delta-window
// sum held back, a refused record's writes) leaves no value. While a worker
// waits for the committer (pax_follow) it goes over its own records not yet
// taken (exec_par_wvpass): a plain slot read whose key's line holds a value
// equal to the one the read saw is stamped with V, the transaction the
// committer was at before the worker looked (vstamp, the read's last
// word). The committer then takes such a read as seen when its key's last
// writer is another worker but that write came before V (seq < V): the
// worker compared the read with exactly that write's value, and the
// committer's own check would have compared it with the same. TL_PX_WV=2
// is the canary: workers stamp reads without comparing values, which must
// break the chain.
const PX_VN = 2097152;        // lines (a power of 2)
var px_wvon: u64;             // TL_PX_WV: 0 off, 1 on, 2 canary
var px_vt: u64;               // the shared lines (exec/par_ahead.tl pax_init), 0: off
var px_vtab: u64;             // par_ahead.tl pax_tab (PAX_GEN at 1024, PAX_POS at 1080)
var px_vgen: u64;             // the window the committer writes lines of
var px_vskip: u64;            // committer: slot reads taken as seen by their vstamp
var px_vst: u64;              // workers: reads stamped (their own count, not printed)

// Called by pax_init in the committer, before the workers fork: on is
// TL_PX_WV, vt PX_VN * 64 shared bytes (0: off), tab pax_tab.
fn exec_par_wvinit(on: u64, vt: u64, tab: u64) -> u64 {
    px_wvon = 0;
    if on != 0 && vt != 0 && tab != 0 {
        px_wvon = on;
        px_vt = vt;
        px_vtab = tab;
    }
    return 0;
}

@total fn exec_par_vskip() -> u64 {
    return px_vskip;
}

// The vstamp of the read at p (kind k): a plain slot read's, else 0.
fn px_rvs(k: u64, p: u64) -> u64 {
    if px_wvon != 0 && k == PX_R_SLOT {
        return load64(p + 168);
    }
    return 0;
}

// The committer's position word: gen << 32 | window transaction.
fn px_vpos() -> u64 {
    return load64(px_vtab + 1080);
}

// The line of key hash h in window gen, else 0 (probing stops at a line
// of another window: the committer fills lines in probe order).
fn px_vfind(h: u64, gen: u64) -> u64 {
    let i = (h >> 8) & (PX_VN - 1);
    let n = 0;
    while n < 64 fuel 64 {
        let e = px_vt + 64 * i;
        if (load64(e + 8) >> 40) != gen {
            return 0;
        }
        if load64(e) == h {
            return e;
        }
        i = (i + 1) & (PX_VN - 1);
        n = n + 1;
    }
    return 0;
}

// The committer notes key hash h written by o (as px_oput): a line with
// the position it is at and no value.
fn px_vput(h: u64, o: u64) -> u64 {
    let gen = px_vgen;
    let pos = px_vpos();
    let seq = 0;
    if ((pos >> 32) & 16777215) == gen {
        seq = pos & 4294967295;
    }
    let i = (h >> 8) & (PX_VN - 1);
    let n = 0;
    while n < 64 fuel 64 {
        let e = px_vt + 64 * i;
        let g = load64(e + 8) >> 40;
        if g != gen || load64(e) == h {
            if g != gen {
                if px_onn >= PX_OMAX {
                    return exec_par_ooff();
                }
                px_onn = px_onn + 1;
            }
            let v = load64(e + 56);
            store64(e + 56, v + 1);          // odd: being written
            store64(e, h);
            store64(e + 16, o & 255);
            store64(e + 8, (gen << 40) | (seq << 8));
            store64(e + 56, v + 2);
            return 0;
        }
        i = (i + 1) & (PX_VN - 1);
        n = n + 1;
    }
    return exec_par_ooff();      // 64 lines probed: the table is too full
}

// 1 when key hash h's last writer is neither nobody nor w1, and no vstamp
// vs vouches for that write (seq < vs).
fn px_vother(h: u64, w1: u64, vs: u64) -> u64 {
    let e = px_vfind(h, px_vgen);
    if e == 0 {
        return 0;
    }
    if (load64(e + 16) & 255) == w1 {
        return 0;
    }
    if vs != 0 && ((load64(e + 8) >> 8) & 4294967295) < vs {
        px_vskip = px_vskip + 1;
        return 0;
    }
    return 1;
}

// The committer's slot write (par_ahead.tl pax_lg_slot, after its
// exec_par_onote): the value v32 into the key's line.
@pre(a20 < TP_ADDR_MAX) fn exec_par_wvslot(a20: u64, k32: u64, v32: u64) -> u64 {
    if px_wvon == 0 || px_oon == 0 {
        return 0;
    }
    let e = px_vfind(px_wh(a20, k32, 3), px_vgen);
    if e == 0 {
        return 0;
    }
    let v = load64(e + 56);
    store64(e + 56, v + 1);
    store64(e + 24, load64(v32));
    store64(e + 32, load64(v32 + 8));
    store64(e + 40, load64(v32 + 16));
    store64(e + 48, load64(v32 + 24));
    store64(e + 8, load64(e + 8) | 1);
    store64(e + 56, v + 2);
    return 0;
}

// (A zero value is never vouched for: the read's status might differ.)
// A worker's look at the lines for the slot read at p, the committer at
// window transaction vpos of window gen: 1 when stamped.
fn px_vread(p: u64, gen: u64, vpos: u64) -> u64 {
    let e = px_vfind(px_wh(p + 16, p + 40, 3), gen);
    if e == 0 {
        return 0;                // not written this window: nothing to vouch for
    }
    let v1 = load64(e + 56);
    if (v1 & 1) == 1 {
        return 0;
    }
    let w = load64(e + 8);
    let ok = 0;
    let z = load64(e + 24) | load64(e + 32) | load64(e + 40) | load64(e + 48);
    if (w & 1) == 1 && z != 0 && load64(e + 24) == load64(p + 80) && load64(e + 32) == load64(p + 88) && load64(e + 40) == load64(p + 96) && load64(e + 48) == load64(p + 104) {
        ok = 1;
    }
    if px_wvon == 2 {
        ok = 1;                  // the canary: stamped without comparing
    }
    if ok == 0 || load64(e + 56) != v1 || load64(e + 8) != w {
        return 0;
    }
    if load64(p + 168) < vpos {
        store64(p + 168, vpos);
    }
    return 1;
}

// Worker wk (of nk) waiting in window gen: its records at window
// transactions from the committer's on (up to 64 ahead, txn in all; hdr
// the headers, mb their base) get their plain slot reads stamped. The
// records looked at (0: none left to look at).
fn exec_par_wvpass(wk: u64, nk: u64, gen: u64, hdr: u64, mb: u64, txn: u64) -> u64 {
    if px_wvon == 0 || nk == 0 {
        return 0;
    }
    let pos = px_vpos();
    if (pos >> 32) != gen {
        return 0;
    }
    let c = pos & 4294967295;
    let g = c;
    let seen = 0;
    while g < txn && g < c + 64 fuel 64 {
        let h = hdr + 72 * g;
        let s = load64(h);
        let own = g % nk;
        if load64(h + 24) != 0 {
            own = load64(h + 24) - 1;
        }
        if (s >> 8) == gen && (s & 255) == 1 && own == wk {
            seen = seen + 1;
            let p = mb + load64(h + 8) + 32;
            let n = 0;
            while load64(p) != PX_END && n < 4096 fuel 4096 {
                let k = load64(p);
                if k == PX_R_SLOT && load64(p + 112) == 0 && load64(p + 72) == IF_OK {
                    px_vst = px_vst + px_vread(p, gen & 16777215, c);
                }
                p = p + px_oplen(p);
                n = n + 1;
            }
        }
        g = g + 1;
    }
    return seen;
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
var px_omode: u64;            // TL_PARX_OWN: 0 off, 1 on, 2 canary (every plain read skipped)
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
    if px_wvon != 0 && on == 1 && px_vtab != 0 {
        px_vgen = load64(px_vtab + 1024) & 16777215;   // exec/par_ahead.tl PAX_GEN, set before
        px_onn = 0;
    }
    if px_onn != 0 && px_wvon == 0 {
        let z = 0;
        while z < PX_ON fuel PX_ON {
            span_st64(px_ot, PX_ON, z, 0);
            z = z + 1;
        }
    }
    px_onn = 0;
    px_odn = 0;
    px_oon = 0;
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
    return 0;
}

// One 8-byte entry per key (one cache line a probe): the hash's high 56
// bits, nonzero, and the writer in the low byte.
fn px_oput(h: u64, o: u64) -> u64 {
    if px_wvon != 0 {
        return px_vput(h, o);
    }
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
    if px_wvon != 0 {
        return px_vother(h, w1, 0);
    }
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

// 1 when a read of worker w1 - 1's record must be checked (px_wread's
// kinds; hh as px_wread's)
@pre(a20 < TP_ADDR_MAX) fn px_oread(kind: u64, a20: u64, k32: u64, w1: u64, hh0: u64, vs: u64) -> u64 {
    if px_oon == 0 || w1 == 0 {
        return 1;
    }
    if px_omode == 2 {
        return 0;                // the canary: every plain read taken as seen
    }
    let hh = hh0;
    if kind == PX_R_SLOT {
        if hh == 0 {
            hh = px_wh(a20, k32, 3);
        }
        if px_wvon != 0 {
            let vs1 = vs;
            if px_fdn != 0 && px_fd_find(a20, k32) != 0 {
                vs1 = 0;         // a delta-window sum held back: the line's value is behind
            }
            if px_vother(hh, w1, vs1) == 1 {
                return 1;
            }
        } else if px_oother(hh, w1) == 1 {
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
    if hh == 0 {
        hh = px_wh(a20, 0, 1);
    }
    if kind == PX_R_EXISTS {
        if px_oother(hh, w1) == 1 {
            return 1;
        }
        return px_oother(px_wh(a20, 0, 4), w1);
    }
    return px_oother(hh, w1);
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
