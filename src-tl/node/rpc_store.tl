// The JSON-RPC block store's writers and tx lookup, checked (no @legacy):
// the ring allocator (rs_alloc) and the open-addressed block and tx hash
// tables (rs_ht_put, rs_tx_put, rs_tx_by_hash) over node/rpc.tl's rs_*
// globals. rs_ht_key and rs_ht_num are span globals of RS_HTB bytes;
// rs_tx_tab of rs_txht 16-byte cells (the key, then the block number << 16
// | the index in the block), fixed by rpc_init (@once) before it maps it:
// one cell per transaction, so an insert or a lookup touches one cache line
// and one page of the table (three when the key, number and index were
// three tables). The readers are node/rpc_leaf.tl's.

@deterministic;

// Word w (0 the key, 1 the number and index) of cell e of the cap-cell
// tx table tab (0 past it); its store (none past it).
@total @span(tab, cap * 16) fn rs_cget(tab: u64, cap: u64, e: u64, w: u64) -> u64 {
    if e >= cap || w > 1 {
        return 0;
    }
    return load64(tab + e * 16 + w * 8);
}
@total @span(tab, cap * 16) fn rs_cset(tab: u64, cap: u64, e: u64, w: u64, v: u64) -> u64 {
    if e < cap && w < 2 {
        store64(tab + e * 16 + w * 8, v);
    }
    return 0;
}

// Tx by hash: returns the slot and sets rs_found_idx, or RS_NONE.
var rs_found_idx: u64;
@total @span(h32, 32) fn rs_tx_by_hash(h32: u64) -> u64 {
    if rs_tx_tab == 0 || rs_txht == 0 {
        return RS_NONE;
    }
    let k = rs_key(h32);
    let i = (k >> 8) % rs_txht;
    let j = 0;
    while j < RS_PROBE fuel RS_PROBE {
        let e = wadd(i, j) % rs_txht;
        if rs_cget(rs_tx_tab, rs_txht, e, 0) == k {
            let v = rs_cget(rs_tx_tab, rs_txht, e, 1);
            let s = rs_slot(v >> 16);
            let x = v & RS_TXI_MASK;
            if s != RS_NONE {
                let ntx = load64(rs_rec(s) + 8);
                if x < ntx && x < IMP_MAX_TX {
                    let o = RS_HDR + x * RS_TX + 32;
                    if mem_eq(rs_at(s, o, 32), h32, 32) == 1 {
                        rs_found_idx = x;
                        return s;
                    }
                }
            }
        }
        j = j + 1;
    }
    // past the ring: the embedder's index (node/rpc_state_*.tl
    // rs_fetch_tx sets rs_found_idx)
    return rs_fetch_tx(h32);
}

// Insert into an open-addressed table: the first free or stale cell of the
// probe run, else the home cell.
@total @span(h32, 32) fn rs_ht_put(h32: u64, num: u64) -> u64 {
    if rs_ht_key == 0 || rs_ht_num == 0 {
        return 0;
    }
    let k = rs_key(h32);
    let i = (k >> 8) % RS_HT;
    let j = 0;
    let pick = i;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % RS_HT;
        let ek = load64(rs_ht_key + e * 8);
        let en = load64(rs_ht_num + e * 8);
        if ek == 0 || ek == k || (rs_slot(en) == RS_NONE && rsl_has(en) == 0) {
            pick = e;
            break;
        }
        j = j + 1;
    }
    store64(rs_ht_key + pick * 8, k);
    store64(rs_ht_num + pick * 8, num);
    return 0;
}

// The cell is the first of the probe run that is empty, holds the same key
// or belongs to a block the store does not hold, other than this one:
// rpc_after_block puts every transaction of a block before it publishes
// the block's slot, so until then the block's own cells look like a
// dropped block's, and taking one would lose that transaction by hash.
// A transaction of a block numbered RS_TXN_LIM or above (2^48: ~8.9
// million years of one-second blocks) or at an index past RS_TXI_MASK
// (above IMP_MAX_TX - 1: no block holds one) is not indexed.
@total @span(h32, 32) fn rs_tx_put(h32: u64, num: u64, idx: u64) -> u64 {
    if rs_tx_tab == 0 || rs_txht == 0 || num >= RS_TXN_LIM || idx > RS_TXI_MASK {
        return 0;
    }
    let k = rs_key(h32);
    let i = (k >> 8) % rs_txht;
    let j = 0;
    let pick = i;
    while j < RS_PROBE fuel RS_PROBE {
        let e = wadd(i, j) % rs_txht;
        let ek = rs_cget(rs_tx_tab, rs_txht, e, 0);
        let en = rs_cget(rs_tx_tab, rs_txht, e, 1) >> 16;
        if ek == 0 || ek == k || (en != num && rs_slot(en) == RS_NONE) {
            pick = e;
            break;
        }
        j = j + 1;
    }
    rs_cset(rs_tx_tab, rs_txht, pick, 0, k);
    rs_cset(rs_tx_tab, rs_txht, pick, 1, (num << 16) | idx);
    return 0;
}

// Room for a record of n bytes: wraps the ring and evicts the oldest
// records it overlaps; returns the offset, or RS_NONE when n is too big.
// On a wrap the records left between the last write and the ring's end
// (the oldest) go first, so the eviction below meets the records at the
// ring's start in write order.
@total @drain(RS_SLOTS) fn rs_alloc(n: u64) -> u64 {
    if n > rs_cap / 4 || rs_head_off > rs_cap {
        return RS_NONE;
    }
    let h = wadd(rs_head_off, 7) / 8 * 8;
    if wadd(h, n) > rs_cap {
        while rs_fifo_n > 0 fuel RS_SLOTS {
            let t = rs_fifo_t % RS_SLOTS;
            if rs_fifo_o[t] < h {
                break;
            }
            let s = rs_fifo_s[t];
            if s < RS_SLOTS {
                if rs_off[s] == rs_fifo_o[t] {
                    rs_num[s] = 0;
                }
            }
            rs_fifo_t = (t + 1) % RS_SLOTS;
            rs_fifo_n = rs_fifo_n - 1;
        }
        h = 0;
    }
    while rs_fifo_n > 0 fuel RS_SLOTS {
        let t = rs_fifo_t % RS_SLOTS;
        let s = rs_fifo_s[t];
        let o = rs_fifo_o[t];
        if s < RS_SLOTS {
            if rs_num[s] != 0 && rs_off[s] == o {
                if wadd(o, rs_len[s]) <= h || o >= wadd(h, n) {
                    break;
                }
                rs_num[s] = 0;
            }
        }
        rs_fifo_t = (t + 1) % RS_SLOTS;
        rs_fifo_n = rs_fifo_n - 1;
    }
    rs_head_off = wadd(h, n);
    return h;
}

// The summary ring's (node/rpc_leaf.tl rsl_*) room for n bytes, as rs_alloc
// does for the record ring: the oldest summaries it overlaps evicted; the
// offset, or RS_NONE when n is too big.
@total fn rsl_alloc(n: u64) -> u64 {
    if n > rsl_cap / 4 || rsl_head_off > rsl_cap {
        return RS_NONE;
    }
    let h = wadd(rsl_head_off, 7) / 8 * 8;
    if wadd(h, n) > rsl_cap {
        while rsl_fn > 0 fuel RS_SLOTS {
            let t = rsl_ft % RS_SLOTS;
            if rsl_fo[t] < h {
                break;
            }
            let s = rsl_fs[t];
            if s < RS_SLOTS {
                if rsl_off[s] == rsl_fo[t] {
                    rsl_num[s] = 0;
                }
            }
            rsl_ft = (t + 1) % RS_SLOTS;
            rsl_fn = rsl_fn - 1;
        }
        h = 0;
    }
    while rsl_fn > 0 fuel RS_SLOTS {
        let t = rsl_ft % RS_SLOTS;
        let s = rsl_fs[t];
        let o = rsl_fo[t];
        if s < RS_SLOTS {
            if rsl_num[s] != 0 && rsl_off[s] == o {
                if wadd(o, rsl_len[s]) <= h || o >= wadd(h, n) {
                    break;
                }
                rsl_num[s] = 0;
            }
        }
        rsl_ft = (t + 1) % RS_SLOTS;
        rsl_fn = rsl_fn - 1;
    }
    rsl_head_off = wadd(h, n);
    return h;
}

@total fn rsl_fifo_push(s: u64, o: u64) -> u64 {
    if rsl_fn == RS_SLOTS {
        rsl_ft = (rsl_ft + 1) % RS_SLOTS;
        rsl_fn = rsl_fn - 1;
    }
    let i = (rsl_ft + rsl_fn) % RS_SLOTS;
    rsl_fs[i] = s;
    rsl_fo[i] = o;
    rsl_fn = rsl_fn + 1;
    return 0;
}
