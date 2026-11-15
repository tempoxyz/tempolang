// In-block parallel execution (TL_PAR): moved out of handler.tl, checked.

// ---- in-block parallel execution (node/import.tl) ---------------------------
// exec_par_run (worker): runs tx on exec's emptied caches, recording every
// node read and write (exec/tempo.tl px_*) at rec, cap bytes: the record's
// length, or 0 when the tx must run on the committer instead (not
// recordable, not IF_OK, or it changed a block-wide flag). Record: status,
// if_success, if_gas_used, the logs' offset, the ops to PX_END, the logs'
// length and bytes.
fn exec_par_run(tx: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    if cap < 8192 {
        return 0;
    }
    px_nw = 0;
    tp_miss = 0;
    sx_reset();
    tp_miss = 1;
    let bh = if_bh_miss;
    let nu = hd_nunsup;
    if_txquiet = 1;
    px_begin(rec + 32, cap - 4096);
    let r = exec_tx(tx, sender, env);
    let n = px_end();
    if n == 0 || r != IF_OK || if_bh_miss != bh || tp_bh_hit != 0 || hd_nunsup != nu || tp_cc_bad != 0 {
        return 0;
    }
    let lo = 32 + n;
    if lo + 16 + if_logs_len > cap {
        return 0;
    }
    store64(rec, r);
    store64(rec + 8, if_success);
    store64(rec + 16, if_gas_used);
    store64(rec + 24, lo);
    store64(rec + lo, if_logs_len);
    ev_move(rec + lo + 8, if_logs, if_logs_len);
    return (lo + 15 + if_logs_len) & 18446744073709551608;
}


var px_t: u64;        // committer scratch: 4 words, 16 additive keys (a20, slot, gain)

var px_dn: u64;
var px_c1: u64;      // committer: checking reads (us)
var px_c2: u64;      // committer: applying writes (us)
var px_clk: [u8; 16];

var px_tim: u64;       // TL_PAR_TIME (exec_par_time): the split timers

@total fn exec_par_time(on: u64) -> u64 {
    px_tim = on;
    return 0;
}

fn px_now() -> u64 {
    if px_tim == 0 {
        return 0;
    }
    syscall6(228, (px_tim / 2) * 2 + 1, bufaddr(px_clk), 0, 0, 0, 0);   // TL_PAR_TIME=2: thread CPU time
    return load64(bufaddr(px_clk)) * 1000000 + load64(bufaddr(px_clk) + 8) / 1000;
}

// The committer's split timers for the summary: 0 reads, 1 writes; 2
// reads skipped (no tx of the block wrote the key).
@total fn exec_par_stat(i: u64) -> u64 {
    if i == 0 {
        return px_c1;
    }
    if i == 2 {
        return px_skip;
    }
    if i == 3 {
        return px_nchk;
    }
    if i == 5 {
        return px_nw;            // the last exec_par_run's node writes
    }
    if i == 6 {
        return px_nfast;         // reads the sharded commit left unchecked
    }
    if i == 7 {
        return px_ntr;           // records the trusted commit took (exec_par_trust)
    }
    return px_c2;
}
var px_skip: u64;
var px_nchk: u64;     // reads checked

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

// Sharded commit: the node writes of a record replayed with its reads
// unchecked (exec_par_fast) are noted in the committer's written-key table
// (px_wnote) only once a later record's reads are checked against it, so
// a block whose every record is fast notes nothing.
const PX_PNMAX = 65536;
var px_pn: u64;       // the records whose writes are not noted yet
@capacity(PX_PNMAX, drop) var px_pnn: u64;    // full: px_pn_flush notes the pending records and empties it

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

// 32-byte words compared and tested a u64 at a time (big-endian values)
@total @span(a, 32, b, 32) fn px_eq32(a: u64, b: u64) -> u64 {
    if load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24) {
        return 1;
    }
    return 0;
}

@total @span(a, 20, b, 20) fn px_eq20(a: u64, b: u64) -> u64 {
    if load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 12) == load64(b + 12) {
        return 1;
    }
    return 0;
}

@total @span(a, 32) fn px_z32(a: u64) -> u64 {
    if (load64(a) | load64(a + 8) | load64(a + 16) | load64(a + 24)) == 0 {
        return 1;
    }
    return 0;
}

// 1 when the 16 big-endian bytes at a are below those at b
@total @span(a, 16, b, 16) fn px_lt16(a: u64, b: u64) -> u64 {
    let x = w_bswap(load64(a));
    let y = w_bswap(load64(b));
    if x != y {
        if x < y {
            return 1;
        }
        return 0;
    }
    if w_bswap(load64(a + 8)) < w_bswap(load64(b + 8)) {
        return 1;
    }
    return 0;
}

// 1 when the big-endian a < b
@total @span(a, 39, b, 39) fn px_lt32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 4 {
        let x = w_bswap(load64(a + i));
        let y = w_bswap(load64(b + i));
        if x != y {
            if x < y {
                return 1;
            }
            return 0;
        }
        i = i + 8;
    }
    return 0;
}

const PX_ONES = 18446744073709551615;

// Delta-window arithmetic on 32-byte big-endian words, mod 2^256: out =
// a - b (px_dsub) and out = a + d (px_dadd), in 64 bits when the values
// fit (a fee slot's), else through exec/word.tl with the 64-byte scratch w.
@total @span(out, 32, a, 32, b, 32, w, 64) fn px_dsub(out: u64, a: u64, b: u64, w: u64) -> u64 {
    if (load64(a) | load64(a + 8) | load64(a + 16) | load64(b) | load64(b + 8) | load64(b + 16)) == 0 {
        let x = w_bswap(load64(a + 24));
        let y = w_bswap(load64(b + 24));
        let hi = 0;
        let lo = 0;
        if x >= y {
            lo = x - y;
        } else {
            hi = PX_ONES;
            lo = wsub(0, y - x);
        }
        store64(out, hi);
        store64(out + 8, hi);
        store64(out + 16, hi);
        store64(out + 24, w_bswap(lo));
        return 0;
    }
    w_from_be(w, a, 0, 32);
    w_from_be(w + 32, b, 0, 32);
    w_sub(w, w, w + 32);
    w_to_be(out, 0, w);
    return 0;
}

@total @span(out, 32, a, 32, d, 32, w, 64) fn px_dadd(out: u64, a: u64, d: u64, w: u64) -> u64 {
    let dh = load64(d);
    if (load64(a) | load64(a + 8) | load64(a + 16)) == 0 && load64(d + 8) == dh && load64(d + 16) == dh && (dh == 0 || dh == PX_ONES) {
        let x = w_bswap(load64(a + 24));
        let y = w_bswap(load64(d + 24));
        if dh == 0 && x <= PX_ONES - y {
            store64(out, 0);
            store64(out + 8, 0);
            store64(out + 16, 0);
            store64(out + 24, w_bswap(wadd(x, y)));
            return 0;
        }
        if dh == PX_ONES && y != 0 {
            let neg = (PX_ONES - y) + 1;     // a + d = a - neg
            if x >= neg {
                store64(out, 0);
                store64(out + 8, 0);
                store64(out + 16, 0);
                store64(out + 24, w_bswap(x - neg));
            } else {
                store64(out, PX_ONES);
                store64(out + 8, PX_ONES);
                store64(out + 16, PX_ONES);
                store64(out + 24, w_bswap(wadd(x, y)));
            }
            return 0;
        }
    }
    w_from_be(w, a, 0, 32);
    w_from_be(w + 32, d, 0, 32);
    w_add(w, w, w + 32);
    w_to_be(out, 0, w);
    return 0;
}

// Sharded commit's bulk write-apply: the node writes of the records replayed
// with their reads unchecked (exec_par_fast) are kept here, one entry per
// key holding its last value (a key one worker wrote again and again is
// written once), and written to the node state in the order the keys were
// first written (writes to different keys commute) before anything else
// reads it: a record checked in full, exec on the committer, the block's
// end (exec_par_sync), or a write kept out of here (a destruction, code, a
// commitment, an account emptied: px_bw_acct). The fast records' own reads
// (delta-window slots) look here first (px_rslot). Entries: kind (W_ACCT or
// W_SLOT), a20 (24), slot (32; an account: its nonce), value (32: a slot's
// or the balance), code hash (32): 128 bytes.
const PX_BWMAX = 262144;
const PX_BWTAB = 524288;     // a power of 2, twice PX_BWMAX
const PX_BWE = 160;          // entry bytes: the fields above, then at 128 the writer (exec_par_trust)
var px_bw: u64;
var px_bwt: u64;             // the hash table: entry index + 1 (0 empty)
@capacity(PX_BWMAX, drop) var px_bwn: u64;    // full: px_bw_flush writes the buffer to the node and empties it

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

@total @span(e, 64, a20, 20, k32, 32) fn px_bw_same(e: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    if load64(e) != kind || load64(e + 8) != load64(a20) || load64(e + 16) != load64(a20 + 8) || load64(e + 20) != load64(a20 + 12) {
        return 0;
    }
    if kind == PX_W_SLOT && px_eq32(e + 32, k32) == 0 {
        return 0;
    }
    return 1;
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

// px_bw_put by writer wr (exec_par_trust: worker w + 1; PX_WR_ANY any other
// writer), kept in the entry: PX_WR_MANY once two writers wrote the key.
const PX_WR_ANY = 254;
const PX_WR_MANY = 255;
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

// 1 when the account write at p keeps the account (state_set_account
// deletes an emptied one, EIP-161): only those are kept back.
@total @span(p, 72) fn px_bw_acct(p: u64) -> u64 {
    if load64(p + 32) == 0 && px_z32(p + 40) == 1 {
        return 0;
    }
    return 1;
}

fn px_bw_flush() -> u64 {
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
    return 0;
}

// Deferred delta-window slots (exec_par_commit): a20 (24), slot (32),
// value (32) each; written to the node by px_fd_flush.
const PX_FDMAX = 16;
var px_fd: u64;
@capacity(PX_FDMAX, drop) var px_fdn: u64;    // full: the slot is written to the node at once

fn px_fd_find(a20: u64, k32: u64) -> u64 {
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        if load64(e) == load64(a20) && load64(e + 8) == load64(a20 + 8) && load64(e + 12) == load64(a20 + 12) && load64(e + 24) == load64(k32) && load64(e + 32) == load64(k32 + 8) && load64(e + 40) == load64(k32 + 16) && load64(e + 48) == load64(k32 + 24) {
            return e;
        }
        j = j + 1;
    }
    return 0;
}

// 1 when a deferred slot belongs to the account (whose existence or
// storage a record reads: px_fd_flush first; slot reads use px_fd_find).
fn px_fd_on(a20: u64) -> u64 {
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        if load64(e) == load64(a20) && load64(e + 8) == load64(a20 + 8) && load64(e + 12) == load64(a20 + 12) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

fn px_fd_flush() -> u64 {
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        state_sstore(e, e + 24, e + 56);
        j = j + 1;
    }
    px_fdn = 0;
    px_dirty = 1;
    return 0;
}
var px_dirty: u64;    // a replay wrote the node behind exec's caches

// ---- trusted commit (exec_par_trust) ----------------------------------------
// From the block's first record on, while every record so far was taken
// as recorded and every write went to the write buffer (px_bw), each
// buffered key names who wrote it (PX_BWE's writer: worker w + 1, or
// PX_WR_MANY). A record of worker w then needs no node read at all: a key
// no record wrote yet, or only worker w's earlier records, reads as w saw
// it (under sender affinity w ran on the block's state plus its own
// earlier records, all taken before this one: round robin workers keep
// nothing, so it is affinity only); only a key another worker wrote can
// differ. So
// exec_par_trust checks each plain read against the buffer (a 2^20-bit
// filter of the keys written first, px_tf, then the entry's writer) and
// each delta-window read only when another worker wrote that slot,
// against the buffered value (px_dchk), and writes a slot only w wrote as
// recorded. The conflict groups a pipelined selector chooses
// (drivers/node_build.tl nbp_groups) keep every key of a transfer but the
// fee manager's slots on one worker, so their records go through without
// a node read and with no wait for the sharded commit's marks. Anything
// else (a write other than an account that stays or a delta-window slot,
// a read of a missing account or of storage presence, a failed check, a
// full buffer) ends it for the rest of the block: that record and the rest
// take exec_par_commit as before (the buffer flushed, the records taken
// here noted through px_pn). TL_PAR_TRUST=0 turns it off; TL_PAR_CANARY
// (any) too, so TL_PAR_CANARY=3 still checks every read.
const PX_TFB = 1048576;
var px_tf: u64;               // PX_TFB / 8 bytes
var px_tr_off: u64;           // 1: not for the rest of the block
var px_ntr: u64;              // records taken here
var px_tr_can: u64;           // TL_PAR_TRUST=2 (tests): other workers' writes ignored, which must break a chain with conflicts

@total fn exec_par_trust_canary(on: u64) -> u64 {
    px_tr_can = on;
    return 0;
}

fn px_tf_set(h: u64) -> u64 {
    let b = (h >> 44) & (PX_TFB - 1);
    let q = px_tf + (b >> 3);
    store8(q, load8(q) | (1 << (b & 7)));
    return 0;
}

fn px_tf_has(h: u64) -> u64 {
    let b = (h >> 44) & (PX_TFB - 1);
    return (load8(px_tf + (b >> 3)) >> (b & 7)) & 1;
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

@total fn px_tr_no() -> u64 {
    px_tr_off = 1;
    return IF_INVALID;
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

var px_canary: u64;   // TL_PAR_CANARY: 1 replays every record unchecked, 2 prints why one is not

// The canary for the differential tests (node/import.tl, TL_PAR_CANARY=1):
// the committer replays records without checking their reads, so a block
// with a conflict must give the wrong state.
@total fn exec_par_canary(on: u64) -> u64 {
    px_canary = on;
    return 0;
}

// Worker (sender affinity): on 1 exec_par_run passes the tx's writes on to
// this process's node state as well as recording them.
@total fn exec_par_keep(on: u64) -> u64 {
    px_keep = on;
    return 0;
}

var px_full: u64;

// Committer: on 1 the next record has every read checked (its worker's
// state left the committer's, so a key no tx wrote here may read otherwise
// there).
@total fn exec_par_full(on: u64) -> u64 {
    px_full = on;
    return 0;
}

// TL_PAR_CANARY=2 (diagnostics): the read that sent a record back, as
// "PXI <kind> <address word> <slot word>".
@total @span(p, 120) fn px_why(p: u64) -> u64 {
    if px_canary == 2 {
        put(80); put(88); put(73); put(32); put_num(load64(p)); put(32);
        put_num(load64(p + 16)); put(32); put_num(load64(p + 40)); put(32); put_num(load64(p + 112)); put(10);
    }
    return IF_INVALID;
}

@total fn px_cmp_word(st_ok: u64, a: u64, b: u64) -> u64 {
    if st_ok == 0 {
        return 1;
    }
    return hd_eq(a, b, 32);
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
            st = state_sload(p + 16, p + 40, t);
        }
    }
    return px_dchk(p, t, dk, st);
}

// The checks of px_rslot on the slot's current value at t (its status st).
fn px_dchk(p: u64, t: u64, dk: u64, st: u64) -> u64 {
    if st != load64(p + 72) {
        return px_why(p);
    }
    let fl = load64(p + 112);
    if (fl & 1) == 1 {
        if px_dn == 16 {
            return px_why(p);
        }
        if fl == 3 {
            // a packed delta-window slot (exec/tempo.tl px_pneed): its high
            // half at least, its low half at most what the record allows
            if px_lt16(t, p + 120) == 1 || px_lt16(p + 136, t + 16) == 1 {
                return px_why(p);
            }
        } else if fl == 5 {
            // a capped delta-window slot (exec/tempo.tl px_uneed): nonzero
            // and at most what the record allows
            if px_z32(t) == 1 || px_lt32(p + 120, t) == 1 {
                return px_why(p);
            }
        } else if load64(t) != 0 || (px_z32(p + 120) == 0 && px_lt32(t, p + 120) == 1) {
            // a delta-window slot: at least the value its checks need
            return px_why(p);
        }
        let d = dk + 96 * px_dn;
        ev_move(d, p + 16, 24);
        ev_move(d + 32, p + 40, 32);
        px_dsub(d + 64, t, p + 80, t + 64);
        px_dn = px_dn + 1;
    } else if px_cmp_word(st == IF_OK, t, p + 80) == 0 {
        return px_why(p);
    }
    return 0;
}

// exec_par_commit (committer): replays the record at rec when every read
// still answers the same from the node state (an additive slot: any value
// below 2^192): IF_OK with if_success, if_gas_used and if_logs set; else
// IF_INVALID with nothing written (run the tx here); IF_UNAVAILABLE when a
// write failed.
fn exec_par_commit(rec: u64, env: u64) -> u64 {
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
            if px_wread(kind, a, s) == 0 {
                k = 0;
                px_skip = px_skip + 1;
            } else {
                px_nchk = px_nchk + 1;
            }
        }
        if k == PX_R_ACCT {
            tp_load_failed = 0;
            tp_live_empty = 0;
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
            if e != 0 {
                ev_move(e + 56, v, 32);
            } else if note == 0 {
                px_bw_put(PX_W_SLOT, p + 8, p + 32, v);
            } else {
                state_sstore(p + 8, p + 32, v);
            }
        }
        p = p + px_oplen(p);
    }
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

// ---- sharded commit (node/import.tl imp_px_shard) ------------------------
// Under sender affinity, once every worker ran its txs, each one lists the
// keys its records wrote (exec_par_wkeys), the workers merge the lists into
// an owner table split in one part per worker (exec_par_kinit,
// exec_par_kput: key -> the workers that wrote it, plainly or only as a
// delta-window slot), and each marks a record of its own whose every read
// is of a key no other worker wrote (exec_par_cls). Its worker ran it on
// the block's state plus its own earlier records only, so while the
// committer has taken every earlier record of the block as recorded those
// reads hold: exec_par_fast(1) before its commit checks only its
// delta-window slots. Key words: px_wnote's key hashes (the same tags),
// bit 0 cleared, set in a list for a delta-window slot write.
var px_kd: [u64; 16];
var px_fast: u64;
var px_nfast: u64;     // reads left unchecked by the sharded commit

@total fn px_kkey(h: u64) -> u64 {
    let x = h & 18446744073709551614;
    if x == 0 {
        return 2;
    }
    return x;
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

// Committer: on 1 the next record's reads other than its delta-window
// slots go unchecked (sharded commit).
@total fn exec_par_fast(on: u64) -> u64 {
    px_fast = on;
    return 0;
}

// Committer: the next record's fast-commit index (exec_par_index; 0 none),
// used with exec_par_fast(1).
var px_fidx: u64;

@total fn exec_par_fidx(x: u64) -> u64 {
    px_fidx = x;
    return 0;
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

