// The follower's state seam for tracing (node/rpc_trace.tl): every
// node/iface.tl state call goes through here to the backend (the build
// renames the backend's definitions bk_state_*, scripts/node-follow/build.sh).
//
// Capture: while the RPC keeps blocks ("H" line), each block's first answer
// to every read (account, storage slot, config commitment, existence,
// non-empty storage; code by its hash) is recorded, a key written before it
// is read is never recorded (a later read sees the write), and the records
// are filed under the block's number at state_commit (dropped at
// state_abort). Records live in a ring and code in a table by hash.
//
// Sizing: the ring covers the blocks the RPC keeps (node/rpc.tl's block
// ring), within tc_max = TC_RATIO times the block ring's bytes (1 GiB for
// its default 256 MiB: a block's records took 1.6 to 2.8 times its block
// record on the mainnet, moderato and dev chain fixtures, 2.2 times (3.5 KB a
// block) live on mainnet). Its wrap point tc_cap starts at 0 and grows
// by each block that does not fit while the capture's oldest block is
// still in the block ring (a replay needs the block's record), so it holds
// as many blocks as the block ring does and touches only the memory that
// takes (the mapping is lazy); once the capture reaches back past the
// block ring's oldest block, or tc_max, it wraps and the oldest blocks' go
// first. tc_oldest() is the oldest traceable block, in the follower's
// summary line (trace_oldest) with the block ring's oldest (rpc_oldest),
// the bytes the ring holds (trace_bytes, over trace_blocks blocks) and
// the code table's (trace_code_bytes).
//
// Replay (trs_mode 2): reads answer from the replayed block's records and
// writes go to a scratch overlay that later reads see, so the block can be
// re-executed over the state its import saw, on the sparse and the full
// state build alike, without touching the backend. A read the records lack
// sets trs_miss (the replay is unavailable) and answers IF_UNAVAILABLE.

const TC_RATIO = 4;             // capture ring bytes at most, per block ring byte
const TC_STAGE = 33554432;      // one block's records while it imports (and a replay's)
const TC_SLOTS = 65536;         // blocks indexed by number % TC_SLOTS
const TK_ACCT = 1;
const TK_SLOT = 2;
const TK_CC = 3;
const TK_EXISTS = 4;
const TK_HASST = 5;
const TR_REC = 120;             // record: kind | status | nonce or value @16 | pad | addr 20 (24) @32 | key 32 @56 (an account's code hash) | value 32 @88 (a balance)
const TS_N = 1048576;           // seen / replay map entries (power of two)
const TC_CODE_N = 131072;       // code table entries (power of two)
const TC_CODE_HEAP = 134217728;

var trs_mode: u64;              // 0 pass-through (capturing when the RPC keeps blocks), 2 replay
var trs_miss: u64;              // a replay read had no record
var trs_ready: u64;
var tc_ring: u64;
var tc_max: u64;                // capture ring bytes at most (TC_RATIO x rs_cap)
var tc_cap: u64;                // wrap point (grows up to tc_max)
var tc_head: u64;               // next write offset
var tc_used: u64;               // bytes of the filed blocks the ring holds
var tc_fs: [u64; TC_SLOTS];     // filed slots in write order (ring)
var tc_fo: [u64; TC_SLOTS];     // their offsets when filed
var tc_ft: u64;                 // oldest
var tc_fn: u64;
var tc_stage: u64;
var tc_sn: u64;                 // staged bytes
var tc_on: u64;                 // a block's capture is open
var tc_over: u64;               // its records outgrew the stage (not filed)
var tc_num: u64;                // its number
var tc_bnum: [u64; TC_SLOTS];   // number + 1 filed in the slot
var tc_boff: [u64; TC_SLOTS];   // logical ring offset
var tc_blen: [u64; TC_SLOTS];
var ts_key: u64;                // TS_N u64: key hash | 1, 0 empty
var ts_gen: u64;                // TS_N u64: generation of the entry
var ts_val: u64;                // TS_N u64: record address (replay) or 0 (seen)
var ts_g: u64;                  // current generation
var ts_n: u64;                  // entries this generation
var tc_ch: u64;                 // TC_CODE_N x 48: hash 32 | heap offset + 1 | length
var tc_cheap: u64;
var tc_chp: u64;
var trs_arena: u64;             // replay records (copies, overwritten by writes)
var trs_an: u64;
var trs_tmp: u64;               // 256 scratch
var trs_wiped: u64;             // replay: accounts destroyed (their unrecorded slots read zero)

fn trs_init() -> u64 {
    if trs_ready == 1 {
        return 0;
    }
    trs_ready = 1;
    tc_max = TC_RATIO * rs_cap;
    tc_ring = mmap(tc_max);
    tc_stage = mmap(TC_STAGE);
    ts_key = mmap(TS_N * 8);
    ts_gen = mmap(TS_N * 8);
    ts_val = mmap(TS_N * 8);
    tc_ch = mmap(TC_CODE_N * 48);
    tc_cheap = mmap(TC_CODE_HEAP);
    trs_arena = mmap(TC_STAGE);
    trs_tmp = arena_alloc(256);
    ts_g = 1;
    return 0;
}

// The key of (kind, addr20, key32 or 0): a 64-bit hash.
fn trs_hash(kind: u64, a20: u64, k32: u64) -> u64 {
    let h = wmul(0x9E3779B97F4A7C15, kind + 1);
    let i = 0;
    while i < 20 fuel 20 {
        h = wmul(h ^ load8(a20 + i), 0x100000001B3);
        i = i + 1;
    }
    if k32 != 0 {
        i = 0;
        while i < 32 fuel 32 {
            h = wmul(h ^ load8(k32 + i), 0x100000001B3);
            i = i + 1;
        }
    }
    h = h ^ (h >> 29);
    h = wmul(h, 0xBF58476D1CE4E5B9);
    return h ^ (h >> 32);
}

// The map entry of key h this generation: its index, or TS_N when absent
// (create: made, value 0).
fn ts_find(h: u64, create: u64) -> u64 {
    let k = h | 1;
    let i = (h >> 3) & (TS_N - 1);
    let j = 0;
    while j < TS_N fuel TS_N {
        let e = (i + j) & (TS_N - 1);
        if load64(ts_gen + e * 8) != ts_g {
            if create == 0 || ts_n * 2 > TS_N {
                return TS_N;
            }
            store64(ts_gen + e * 8, ts_g);
            store64(ts_key + e * 8, k);
            store64(ts_val + e * 8, 0);
            ts_n = ts_n + 1;
            return e;
        }
        if load64(ts_key + e * 8) == k {
            return e;
        }
        j = j + 1;
    }
    return TS_N;
}

fn ts_clear() -> u64 {
    ts_g = ts_g + 1;
    ts_n = 0;
    return 0;
}

// ---- code by hash ------------------------------------------------------------

fn tc_code_find(h32: u64) -> u64 {
    let i = load64(h32) & (TC_CODE_N - 1);
    let j = 0;
    while j < 64 fuel 64 {
        let e = tc_ch + ((i + j) & (TC_CODE_N - 1)) * 48;
        if load64(e + 32) == 0 {
            return e;
        }
        if mem_eq(e, h32, 32) == 1 {
            return e;
        }
        j = j + 1;
    }
    return 0;
}

fn tc_code_put(h32: u64, code: u64, n: u64) -> u64 {
    let e = tc_code_find(h32);
    if e == 0 || load64(e + 32) != 0 {
        return 0;
    }
    if tc_chp + n + 8 > TC_CODE_HEAP {
        return 0;
    }
    mem_copy(tc_cheap + tc_chp, code, n);
    mem_copy(e, h32, 32);
    store64(e + 32, tc_chp + 1);
    store64(e + 40, n);
    tc_chp = tc_chp + (n + 7) / 8 * 8;
    return 0;
}

// ---- capture -------------------------------------------------------------------

fn tc_begin(number: u64) -> u64 {
    trs_init();
    tc_on = 1;
    tc_over = 0;
    tc_sn = 0;
    tc_num = number;
    ts_clear();
    return 0;
}

// 1 when key h is new this block (and marks it seen).
fn tc_first(h: u64) -> u64 {
    let e = ts_find(h, 1);
    if e == TS_N {
        tc_over = 1;
        return 0;
    }
    if load64(ts_val + e * 8) != 0 {
        return 0;
    }
    store64(ts_val + e * 8, 1);
    return 1;
}

// A staged record (zeroed), or 0 when the stage is full.
fn tc_rec(kind: u64, st: u64, a20: u64) -> u64 {
    if tc_sn + TR_REC > TC_STAGE {
        tc_over = 1;
        return 0;
    }
    let r = tc_stage + tc_sn;
    let i = 0;
    while i < TR_REC fuel TR_REC {
        store64(r + i, 0);
        i = i + 8;
    }
    store64(r, kind);
    store64(r + 8, st);
    mem_copy(r + 32, a20, 20);
    tc_sn = tc_sn + TR_REC;
    return r;
}

// 1 when fifo entry f still holds its slot's records.
fn tc_live(f: u64) -> u64 {
    let s = tc_fs[f];
    return tc_bnum[s] != 0 && tc_boff[s] == tc_fo[f];
}

// Drops the oldest fifo entry (and its records when it holds them).
fn tc_pop() -> u64 {
    if tc_live(tc_ft) == 1 {
        let s = tc_fs[tc_ft];
        tc_bnum[s] = 0;
        tc_used = tc_used - tc_blen[s];
    }
    tc_ft = (tc_ft + 1) % TC_SLOTS;
    tc_fn = tc_fn - 1;
    return 0;
}

// The oldest block whose records the ring holds, or RS_NONE.
fn tc_oldest() -> u64 {
    let i = 0;
    while i < tc_fn fuel TC_SLOTS {
        let f = (tc_ft + i) % TC_SLOTS;
        if tc_live(f) == 1 {
            return tc_bnum[tc_fs[f]] - 1;
        }
        i = i + 1;
    }
    return RS_NONE;
}

// The blocks whose records the ring holds.
fn tc_blocks() -> u64 {
    let n = 0;
    let i = 0;
    while i < tc_fn fuel TC_SLOTS {
        n = n + tc_live((tc_ft + i) % TC_SLOTS);
        i = i + 1;
    }
    return n;
}

// The ring bytes a block of n record bytes takes: at least 8, so a block
// that read nothing (an empty one) still has a place in the ring's order.
fn tc_room(n: u64) -> u64 {
    if n < 8 {
        return 8;
    }
    return n;
}

// Room for n bytes of records (as rpc.tl's rs_alloc): grows the wrap point
// while the capture reaches back no further than the block ring, else
// wraps, evicting the records it overlaps; returns the offset.
fn tc_alloc(n: u64) -> u64 {
    let h = tc_head;
    if h + n > tc_cap {
        let co = tc_oldest();
        let ro = rs_oldest();
        if h + n <= tc_max && (co == RS_NONE || ro == RS_NONE || co >= ro) {
            tc_cap = h + n;
        } else {
            while tc_fn > 0 && tc_fo[tc_ft] >= h fuel TC_SLOTS {
                tc_pop();
            }
            h = 0;
        }
    }
    while tc_fn > 0 fuel TC_SLOTS {
        if tc_live(tc_ft) == 1 {
            let o = tc_fo[tc_ft];
            if o + tc_room(tc_blen[tc_fs[tc_ft]]) <= h || o >= h + n {
                break;
            }
        }
        tc_pop();
    }
    tc_head = h + n;
    return h;
}

fn tc_commit() -> u64 {
    if tc_on == 0 {
        return 0;
    }
    tc_on = 0;
    let s = tc_num % TC_SLOTS;
    // a re-imported number (a reorg) or a slot reused: its old records go
    if tc_bnum[s] != 0 {
        tc_bnum[s] = 0;
        tc_used = tc_used - tc_blen[s];
    }
    if tc_over == 1 || tc_sn > tc_max / 4 {
        return 0;
    }
    let p = tc_alloc(tc_room(tc_sn));
    mem_copy(tc_ring + p, tc_stage, tc_sn);
    tc_bnum[s] = tc_num + 1;
    tc_boff[s] = p;
    tc_blen[s] = tc_sn;
    tc_used = tc_used + tc_sn;
    if tc_fn == TC_SLOTS {
        tc_pop();
    }
    let i = (tc_ft + tc_fn) % TC_SLOTS;
    tc_fs[i] = s;
    tc_fo[i] = p;
    tc_fn = tc_fn + 1;
    return 0;
}

// The records of block number: their address (length in tc_found_len), or
// 0 when they were not kept or the ring has overwritten them.
var tc_found_len: u64;
fn tc_block(number: u64) -> u64 {
    if trs_ready == 0 {
        return 0;
    }
    let s = number % TC_SLOTS;
    if tc_bnum[s] != number + 1 {
        return 0;
    }
    tc_found_len = tc_blen[s];
    return tc_ring + tc_boff[s];
}

// ---- replay ----------------------------------------------------------------------

// Loads block number's records into the map: 0 ok, 1 not kept.
fn trs_load(number: u64) -> u64 {
    let p = tc_block(number);
    if p == 0 {
        return 1;
    }
    ts_clear();
    trs_an = 0;
    trs_wiped = 0;
    trs_miss = 0;
    trs_bnum = number;
    let n = tc_found_len;
    let o = 0;
    while o < n fuel TC_STAGE {
        let r = trs_arena + o;
        mem_copy(r, p + o, TR_REC);
        let kind = load64(r);
        let k = 0;
        if kind == TK_SLOT {
            k = r + 56;
        }
        let e = ts_find(trs_hash(kind, r + 32, k), 1);
        if e != TS_N {
            store64(ts_val + e * 8, r);
        }
        o = o + TR_REC;
    }
    trs_an = n;
    return 0;
}

// The replay record of a key, made (zeroed, status IF_OK) when create; 0
// when absent.
fn trs_get(kind: u64, a20: u64, k32: u64, create: u64) -> u64 {
    let e = ts_find(trs_hash(kind, a20, k32), create);
    if e == TS_N {
        return 0;
    }
    let r = load64(ts_val + e * 8);
    if r != 0 || create == 0 {
        return r;
    }
    if trs_an + TR_REC > TC_STAGE {
        return 0;
    }
    r = trs_arena + trs_an;
    trs_an = trs_an + TR_REC;
    let i = 0;
    while i < TR_REC fuel TR_REC {
        store64(r + i, 0);
        i = i + 8;
    }
    store64(r, kind);
    mem_copy(r + 32, a20, 20);
    if k32 != 0 {
        mem_copy(r + 56, k32, 32);
    }
    store64(ts_val + e * 8, r);
    return r;
}

fn trs_missed() -> u64 {
    trs_miss = 1;
    return IF_UNAVAILABLE;
}

// 1 when addr20 was destroyed during the replay.
fn trs_is_wiped(a20: u64) -> u64 {
    let r = trs_get(6, a20, 0, 0);
    return r != 0;
}

// ---- later-state fallback (debug_traceCall txIndex) ------------------------------
// trs_fb 1 (node/rpc_trace_call.tl, only while a txIndex call runs): a key
// the replayed block's records lack kept its value through that block, so
// the first later block that read it recorded the same value; with none, on
// the full state, the backend's head value is it (an import reads every key
// before it changes it, and every later block's records must be kept). A
// later block that touched the address without the read's own record (or,
// for the storage-emptiness read, any slot of it) leaves the key
// unavailable, as do the EIP-2935 history slots, written unread each block.
// trs_fb_find: 0 unavailable, 1 the head state, else the record.

var trs_fb: u64;
var trs_bnum: u64;              // the replayed block (trs_load)

fn trs_fb_find(kind: u64, a20: u64, k32: u64) -> u64 {
    if trs_fb == 0 {
        return 0;
    }
    if load8(a20) == 0 && load8(a20 + 1) == 0 && load8(a20 + 2) == 0xf9 && load8(a20 + 3) == 0x08 && load8(a20 + 18) == 0x29 && load8(a20 + 19) == 0x35 {
        return 0;
    }
    let b = trs_bnum + 1;
    while b <= rs_head fuel TC_SLOTS {
        let p = tc_block(b);
        if p == 0 {
            return 0;
        }
        let n = tc_found_len;
        let seen = 0;
        let o = 0;
        while o < n fuel TC_STAGE {
            let r = p + o;
            if mem_eq(r + 32, a20, 20) == 1 {
                let kd = load64(r);
                if kd == kind && (kind != TK_SLOT || mem_eq(r + 56, k32, 32) == 1) {
                    return r;
                }
                // (tempo.tl's write-back reads a commitment before it
                // writes one, so a block without its record left it)
                if kind != TK_SLOT && kind != TK_CC && (kind == TK_HASST || kd != TK_SLOT) {
                    seen = 1;
                }
            }
            o = o + TR_REC;
        }
        if seen == 1 {
            return 0;
        }
        b = b + 1;
    }
    if na_full_state == 0 {
        return 0;
    }
    return 1;
}

// ---- the iface.tl state calls ----------------------------------------------------

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
    if rpc_on == 1 && trs_mode == 0 {
        tc_begin(number);
    }
    return bk_state_begin_block(number, parent_root32);
}

fn state_commit() -> u64 {
    if tc_on == 1 {
        tc_commit();
    }
    return bk_state_commit();
}

fn state_abort() -> u64 {
    tc_on = 0;
    return bk_state_abort();
}

fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_ACCT, addr20, 0, 0);
        if r == 0 {
            if trs_is_wiped(addr20) == 1 {
                if_nonce = 0;
                imp_zero(bal32, 32);
                mem_copy(codehash32, imp_ehash, 32);
                return IF_OK;
            }
            let fr = trs_fb_find(TK_ACCT, addr20, 0);
            if fr == 1 {
                return bk_state_account(addr20, bal32, codehash32);
            }
            if fr > 1 {
                if_nonce = load64(fr + 16);
                mem_copy(bal32, fr + 88, 32);
                mem_copy(codehash32, fr + 56, 32);
                return load64(fr + 8);
            }
            return trs_missed();
        }
        if_nonce = load64(r + 16);
        mem_copy(bal32, r + 88, 32);
        mem_copy(codehash32, r + 56, 32);
        return load64(r + 8);
    }
    let st = bk_state_account(addr20, bal32, codehash32);
    if tc_on == 1 && tc_first(trs_hash(TK_ACCT, addr20, 0)) == 1 {
        let r = tc_rec(TK_ACCT, st, addr20);
        if r != 0 {
            store64(r + 16, if_nonce);
            mem_copy(r + 88, bal32, 32);
            mem_copy(r + 56, codehash32, 32);
        }
    }
    return st;
}

fn state_set_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_ACCT, addr20, 0, 1);
        if r == 0 {
            return trs_missed();
        }
        store64(r + 8, IF_OK);
        store64(r + 16, nonce);
        mem_copy(r + 88, bal32, 32);
        mem_copy(r + 56, codehash32, 32);
        let x = trs_get(TK_EXISTS, addr20, 0, 1);
        if x != 0 {
            store64(x + 16, 1);
        }
        return IF_OK;
    }
    if tc_on == 1 {
        tc_first(trs_hash(TK_ACCT, addr20, 0));
        tc_first(trs_hash(TK_EXISTS, addr20, 0));
    }
    return bk_state_set_account(addr20, nonce, bal32, codehash32);
}

fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_SLOT, addr20, slot32, 0);
        if r == 0 {
            if trs_is_wiped(addr20) == 1 {
                imp_zero(out32, 32);
                return IF_OK;
            }
            let fr = trs_fb_find(TK_SLOT, addr20, slot32);
            if fr == 1 {
                return bk_state_sload(addr20, slot32, out32);
            }
            if fr > 1 {
                mem_copy(out32, fr + 88, 32);
                return load64(fr + 8);
            }
            return trs_missed();
        }
        mem_copy(out32, r + 88, 32);
        return load64(r + 8);
    }
    let st = bk_state_sload(addr20, slot32, out32);
    if tc_on == 1 && tc_first(trs_hash(TK_SLOT, addr20, slot32)) == 1 {
        let r = tc_rec(TK_SLOT, st, addr20);
        if r != 0 {
            mem_copy(r + 56, slot32, 32);
            mem_copy(r + 88, out32, 32);
        }
    }
    return st;
}

fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_SLOT, addr20, slot32, 1);
        if r == 0 {
            return trs_missed();
        }
        store64(r + 8, IF_OK);
        mem_copy(r + 88, val32, 32);
        return IF_OK;
    }
    if tc_on == 1 {
        tc_first(trs_hash(TK_SLOT, addr20, slot32));
    }
    return bk_state_sstore(addr20, slot32, val32);
}

fn state_code(codehash32: u64) -> u64 {
    if trs_mode == 2 {
        let e = tc_code_find(codehash32);
        if e == 0 || load64(e + 32) == 0 {
            // code by hash never changes: the backend's when it has it
            if trs_fb == 1 && na_full_state == 1 && bk_state_code(codehash32) == IF_OK {
                return IF_OK;
            }
            if_code = 0;
            if_code_len = 0;
            return trs_missed();
        }
        if_code = tc_cheap + load64(e + 32) - 1;
        if_code_len = load64(e + 40);
        return IF_OK;
    }
    let st = bk_state_code(codehash32);
    if tc_on == 1 && st == IF_OK {
        tc_code_put(codehash32, if_code, if_code_len);
    }
    return st;
}

fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    if trs_mode == 2 {
        keccak256(code, code_len, trs_tmp);
        tc_code_put(trs_tmp, code, code_len);
        return IF_OK;
    }
    return bk_state_set_code(addr20, code, code_len);
}

fn state_config_commitment(addr20: u64, out32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_CC, addr20, 0, 0);
        if r == 0 {
            if trs_is_wiped(addr20) == 1 {
                imp_zero(out32, 32);
                return IF_OK;
            }
            let fr = trs_fb_find(TK_CC, addr20, 0);
            if fr == 1 {
                return bk_state_config_commitment(addr20, out32);
            }
            if fr > 1 {
                mem_copy(out32, fr + 88, 32);
                return load64(fr + 8);
            }
            return trs_missed();
        }
        mem_copy(out32, r + 88, 32);
        return load64(r + 8);
    }
    let st = bk_state_config_commitment(addr20, out32);
    if tc_on == 1 && tc_first(trs_hash(TK_CC, addr20, 0)) == 1 {
        let r = tc_rec(TK_CC, st, addr20);
        if r != 0 {
            mem_copy(r + 88, out32, 32);
        }
    }
    return st;
}

fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_CC, addr20, 0, 1);
        if r == 0 {
            return trs_missed();
        }
        store64(r + 8, IF_OK);
        mem_copy(r + 88, h32, 32);
        return IF_OK;
    }
    if tc_on == 1 {
        tc_first(trs_hash(TK_CC, addr20, 0));
    }
    return bk_state_set_config_commitment(addr20, h32);
}

fn state_exists(addr20: u64) -> u64 {
    if trs_mode == 2 {
        let r = trs_get(TK_EXISTS, addr20, 0, 0);
        if r == 0 {
            if trs_is_wiped(addr20) == 1 {
                return 0;
            }
            let fr = trs_fb_find(TK_EXISTS, addr20, 0);
            if fr == 1 {
                return bk_state_exists(addr20);
            }
            if fr > 1 {
                return load64(fr + 16);
            }
            trs_miss = 1;
            return 0;
        }
        return load64(r + 16);
    }
    let v = bk_state_exists(addr20);
    if tc_on == 1 && tc_first(trs_hash(TK_EXISTS, addr20, 0)) == 1 {
        let r = tc_rec(TK_EXISTS, IF_OK, addr20);
        if r != 0 {
            store64(r + 16, v);
        }
    }
    return v;
}

fn state_has_storage(addr20: u64) -> u64 {
    if trs_mode == 2 {
        let w = trs_is_wiped(addr20);
        // a non-zero slot written (or recorded) for it answers 1
        let o = 0;
        while o < trs_an fuel TC_STAGE {
            let s = trs_arena + o;
            if load64(s) == TK_SLOT && mem_eq(s + 32, addr20, 20) == 1 && hd_iszero(s + 88, 32) == 0 {
                return 1;
            }
            o = o + TR_REC;
        }
        if w == 1 {
            return 0;
        }
        let r = trs_get(TK_HASST, addr20, 0, 0);
        if r == 0 {
            let fr = trs_fb_find(TK_HASST, addr20, 0);
            if fr == 1 {
                return bk_state_has_storage(addr20);
            }
            if fr > 1 {
                return load64(fr + 16);
            }
            trs_miss = 1;
            return 0;
        }
        return load64(r + 16);
    }
    let v = bk_state_has_storage(addr20);
    if tc_on == 1 && tc_first(trs_hash(TK_HASST, addr20, 0)) == 1 {
        let r = tc_rec(TK_HASST, IF_OK, addr20);
        if r != 0 {
            store64(r + 16, v);
        }
    }
    return v;
}

fn state_destroy(addr20: u64) -> u64 {
    if trs_mode == 2 {
        trs_get(6, addr20, 0, 1);
        let o = 0;
        while o < trs_an fuel TC_STAGE {
            let s = trs_arena + o;
            if load64(s) == TK_SLOT && mem_eq(s + 32, addr20, 20) == 1 {
                imp_zero(s + 88, 32);
            }
            o = o + TR_REC;
        }
        let r = trs_get(TK_ACCT, addr20, 0, 1);
        if r != 0 {
            store64(r + 8, IF_OK);
            store64(r + 16, 0);
            imp_zero(r + 88, 32);
            mem_copy(r + 56, imp_ehash, 32);
        }
        r = trs_get(TK_CC, addr20, 0, 1);
        if r != 0 {
            store64(r + 8, IF_OK);
            imp_zero(r + 88, 32);
        }
        r = trs_get(TK_EXISTS, addr20, 0, 1);
        if r != 0 {
            store64(r + 16, 0);
        }
        return IF_OK;
    }
    if tc_on == 1 {
        tc_first(trs_hash(TK_ACCT, addr20, 0));
        tc_first(trs_hash(TK_CC, addr20, 0));
        tc_first(trs_hash(TK_EXISTS, addr20, 0));
        tc_first(trs_hash(TK_HASST, addr20, 0));
    }
    return bk_state_destroy(addr20);
}
