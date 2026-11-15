// tl-exec logs.tl: the logs a transaction emits (state tests' post logs
// hash; node receipts). Prefix lg_.
//   lg_reset()                       before each transaction
//   lg_add(addr_w, ntop, data, n)    at LOG0..LOG4 (evm.tl): topics are the
//                                    stack words ev_a(2) .. ev_a(1 + ntop)
//   lg_emit(addr_w, ntop, topics, data, n)
//                                    a log from tl code inside a transaction
//                                    (Tempo precompiles, fee hooks): topics =
//                                    ntop 32-byte big-endian words at topics;
//                                    reverted like an EVM log
//   lg_append(addr_w, ntop, topics, data, n)
//                                    the same, outside any transaction (after
//                                    tx_run, e.g. a node's fee Transfer log):
//                                    never dropped until lg_reset
//   lg_sync()                        before sx_tx_end clears the journal (tx.tl)
// Reading the transaction's logs (after tx_run):
//   lg_count()                       logs kept
//   lg_addr(k) -> 20 bytes   lg_ntop(k)   lg_topic(k, t) -> 32 bytes BE
//   lg_data(k) -> addr       lg_dlen(k)
//   lg_rlp() -> len                  rlp([[addr, [topics], data], ...]) at lg_rlp_buf()
//                                    (valid until the next lg_rlp / lg_hash)
//   lg_item_rlp(k, out) -> len       one log's RLP at out (receipts)
//   lg_hash(out32)                   keccak256(lg_rlp bytes)
// Reverts: each journaled log pushes a journal entry of its own kind (LG_J,
// which jr_revert ignores) naming the log, so a log survives exactly while
// that entry is still in the journal: below jr_n and not overwritten by
// entries pushed after a revert (kind LG_J and index k at its slot).
// lg_sync() (also run at every add, so survivors stay a prefix) drops
// reverted logs; an lg_append log (jpos LG_KEEP) always survives. Records
// live in an mmap'd heap: per log
//   jpos, ntop, dlen (3 words), addr (20 bytes), topics (32 * ntop), data.

const LG_J = 64;              // journal kind (state.tl's J_x stop at 11)
const LG_MAX = 1048576;       // logs per transaction
const LG_HEAP = 1073741824;   // record bytes (mmap'd, touched on use)
const LG_HEAPW = 134217728;   // LG_HEAP / 8 words
const LG_RTOP = 1073741800;   // LG_HEAP - 24: past it no record header fits
const LG_KEEP = 0xffffffffffffffff;   // jpos of an lg_append log

var lg_ready: u64;
@capacity(LG_MAX, fatal) var lg_n: u64;
@range(140737488355328) var lg_tab: u64;    // record offsets, LG_MAX + 1 words
@range(140737488355328) var lg_heap: u64;
var lg_hp: u64;     // bytes used
@range(140737488355328) var lg_out: u64;    // RLP output buffer (mmap'd)

const LG_TOP = 140737488355328;   // 2^47: every mapping lies below it

@trusted("rt_mmap: a fresh mapping (in the SPF an arena block); it traps when that fails") fn lg_mmap(n: u64) -> u64 {
    return rt_mmap(n);
}

@once fn lg_init() -> u64 {
    if lg_ready == 0 {
        lg_ready = 1;
        let t = lg_mmap(8 * (LG_MAX + 1));
        let h = lg_mmap(LG_HEAP);
        let o = lg_mmap(LG_HEAP);
        if t >= LG_TOP { rt_fatal(93); return 0; }
        if h >= LG_TOP { rt_fatal(93); return 0; }
        if o >= LG_TOP { rt_fatal(93); return 0; }
        lg_tab = t;
        lg_heap = h;
        lg_out = o;
    }
    return 0;
}


// lg_heap and lg_tab through these: both stay 0 until lg_init maps them (its
// only assignments), so a call before it halts instead of reaching address 0.
const LG_TABB = 8388616;      // 8 * (LG_MAX + 1): lg_tab's bytes
@trusted("lg_heap is 0 or the LG_HEAP-byte mapping lg_init made (its only assignment); halts on 0") @span(return, LG_HEAP) fn lg_h() -> u64 {
    if lg_heap == 0 { rt_fatal(93); return 0; }
    return lg_heap;
}

@trusted("lg_tab is 0 or the LG_TABB-byte mapping lg_init made (its only assignment); halts on 0") @span(return, LG_TABB) fn lg_t() -> u64 {
    if lg_tab == 0 { rt_fatal(93); return 0; }
    return lg_tab;
}
// Heap bytes and words by offset.
@total fn lg_hb(off: u64) -> u64 {
    if off >= LG_HEAP { rt_fatal(93); return 0; }
    return span_ld8(lg_h(), LG_HEAP, off);
}

@total fn lg_sb(off: u64, v: u64) -> u64 {
    if off >= LG_HEAP { rt_fatal(93); return 0; }
    if v > 255 { rt_fatal(93); return 0; }
    span_st8(lg_h(), LG_HEAP, off, v);
    return 0;
}

@total fn lg_sw(off: u64, v: u64) -> u64 {
    let w = off / 8;
    if w >= LG_HEAPW { rt_fatal(93); return 0; }
    span_st64(lg_h(), LG_HEAPW, w, v);
    return 0;
}

// Byte off of the cap bytes at out.
@total fn lg_w8(out: u64, cap: u64, off: u64, v: u64) -> u64 {
    if off >= cap { rt_fatal(93); return 0; }
    if v > 255 { rt_fatal(93); return 0; }
    span_st8(out, cap, off, v);
    return 0;
}

// out[off..off + n] = the heap's bytes [h..h + n], 8 at a time: one bounds
// check for the whole run instead of one per byte (lg_w8 / lg_hb).
@trusted("raw 8-byte loads and stores inside the checked ranges: off + n <= cap and h + n <= LG_HEAP") @span(out, cap) fn lg_cp(out: u64, cap: u64, off: u64, h: u64, n: u64) -> u64 {
    if n > cap || off > cap - n { rt_fatal(93); return 0; }
    if n > LG_HEAP || h > LG_HEAP - n { rt_fatal(93); return 0; }
    let d = out + off;
    let src = lg_h() + h;
    let i = 0;
    while i + 8 <= n fuel 4294967296 {
        store64(d + i, load64(src + i));
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(d + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

@total fn lg_reset() -> u64 {
    lg_n = 0;
    lg_hp = 0;
    return 0;
}

@total fn lg_count() -> u64 {
    return lg_n;
}

@total fn lg_sync() -> u64 {
    let n = lg_n;
    let c = 0;
    while c < LG_MAX fuel LG_MAX {
        if n == 0 { break; }
        if n > LG_MAX { rt_fatal(93); return 0; }
        let o = span_ld64(lg_t(), LG_MAX + 1, n - 1);
        if o >= LG_HEAP { rt_fatal(93); return 0; }
        let j = span_ld64(lg_h(), LG_HEAPW, o / 8);
        if j == LG_KEEP {
            break;
        }
        let jn = jr_n;
        if j < jn && j < SX_JMAX {
            if jr_k[j] == LG_J && jr_a[j] == n - 1 {
                break;
            }
        }
        n = n - 1;
        lg_n = n;
        lg_hp = span_ld64(lg_t(), LG_MAX + 1, n);
        c = c + 1;
    }
    return 0;
}

// The record for a log; topics come from the stack (src 0) or from a
// buffer of 32-byte big-endian words; jpos is LG_KEEP or journaled.
fn lg_put(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64, keep: u64) -> u64 {
    lg_sync();
    let hp = lg_hp;
    let ln = lg_n;
    if ntop > 4 { rt_fatal(93); return 0; }
    if lg_n == LG_MAX { rt_fatal(93); return 0; }
    if hp >= LG_HEAP { rt_fatal(93); return 0; }
    if n >= LG_HEAP { rt_fatal(93); return 0; }
    if hp + 24 + 20 + 32 * ntop + n + 8 > LG_HEAP { rt_fatal(93); return 0; }
    let jpos = LG_KEEP;
    if keep == 0 {
        jpos = jr_n;
        jr_push(LG_J, ln, 0);
    }
    span_st64(lg_t(), LG_MAX + 1, ln, hp);
    lg_sw(hp, jpos);
    lg_sw(hp + 8, ntop);
    lg_sw(hp + 16, n);
    let i = 0;
    while i < 20 fuel 20 {
        // address word: little-endian limbs, byte 19 - i of the 20
        let b = 19 - i;
        lg_sb(hp + 24 + i, (span_ld64(addr_w, 4, b / 8) >> ((b % 8) * 8)) & 255);
        i = i + 1;
    }
    let tn = 32 * ntop;
    let t = 0;
    while t < ntop fuel 4 {
        let q = hp + 44 + 32 * t;
        if topics == 0 {
            let w = ev_a(2 + t);
            i = 0;
            while i < 32 fuel 32 {
                let b = 31 - i;
                lg_sb(q + i, (span_ld64(w, 4, b / 8) >> ((b % 8) * 8)) & 255);
                i = i + 1;
            }
        } else {
            i = 0;
            while i < 32 fuel 32 {
                let s = 32 * t + i;
                if s >= tn { rt_fatal(93); return 0; }
                lg_sb(q + i, span_ld8(topics, tn, s));
                i = i + 1;
            }
        }
        t = t + 1;
    }
    let d = hp + 44 + 32 * ntop;
    i = 0;
    while i < n fuel 4294967296 {
        lg_sb(d + i, span_ld8(data, n, i));
        i = i + 1;
    }
    if tr_on == 1 && keep == 0 {
        tr_log(ln, lg_h() + hp);    // trace.tl
    }
    let e = (d + n + 7) / 8 * 8;
    lg_n = lg_n + 1;
    lg_hp = e;
    span_st64(lg_t(), LG_MAX + 1, lg_n, e);
    return 0;
}

@span(addr_w, 32, data, n) fn lg_add(addr_w: u64, ntop: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, 0, data, n, 0);
}

fn lg_emit(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, topics, data, n, 0);
}

fn lg_append(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, topics, data, n, 1);
}

// Heap offset of log k's record.
@total fn lg_ro(k: u64) -> u64 {
    if k > LG_MAX { rt_fatal(93); return 0; }
    let o = span_ld64(lg_t(), LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    return o;
}

@total fn lg_rec(k: u64) -> u64 {
    let o = lg_ro(k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    return lg_h() + o;
}

@total fn lg_addr(k: u64) -> u64 {
    let o = lg_ro(k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    return lg_h() + o + 24;
}

@total @pre(k <= LG_MAX) fn lg_ntop(k: u64) -> u64 {
    let o = span_ld64(lg_t(), LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    return span_ld64(lg_h(), LG_HEAPW, w + 1);
}

@total fn lg_topic(k: u64, t: u64) -> u64 {
    let o = lg_ro(k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    if t >= 4 { rt_fatal(93); return 0; }
    return lg_h() + o + 44 + 32 * t;
}

@total @pre(k <= LG_MAX) fn lg_dlen(k: u64) -> u64 {
    let o = span_ld64(lg_t(), LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    return span_ld64(lg_h(), LG_HEAPW, w + 2);
}

@total fn lg_data(k: u64) -> u64 {
    let o = lg_ro(k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let ntop = span_ld64(lg_h(), LG_HEAPW, o / 8 + 1);
    if ntop > 4 { rt_fatal(93); return 0; }
    return lg_h() + o + 44 + 32 * ntop;
}

// RLP header length for a payload of len bytes (list or string > 55 / not).
@total fn lg_hlen(len: u64) -> u64 {
    if len < 56 {
        return 1;
    }
    // 1 + the bytes of len
    if len < 0x100 {
        return 2;
    }
    if len < 0x10000 {
        return 3;
    }
    if len < 0x1000000 {
        return 4;
    }
    if len < 0x100000000 {
        return 5;
    }
    if len < 0x10000000000 {
        return 6;
    }
    if len < 0x1000000000000 {
        return 7;
    }
    if len < 0x100000000000000 {
        return 8;
    }
    return 9;
}

// Writes an RLP header (base 0x80 string, 0xc0 list) at out; returns its length.
// base is 0x80 or 0xc0; the header is at most 9 bytes.
@total @pre(base <= 0xc0) fn lg_hdr(out: u64, base: u64, len: u64) -> u64 {
    if len < 56 {
        span_st8(out, 9, 0, base + len);
        return 1;
    }
    let h = lg_hlen(len);
    if h < 2 { rt_fatal(93); return 0; }
    if h > 9 { rt_fatal(93); return 0; }
    let k = h - 1;
    span_st8(out, 9, 0, base + 55 + k);
    // big-endian: byte 1 + i is len >> 8 * s, s = k - 1 - i
    let i = 0;
    let s = k - 1;
    while i < k fuel 8 {
        if i >= 8 { rt_fatal(93); return 0; }
        if s >= 8 { rt_fatal(93); return 0; }
        span_st8(out, 9, 1 + i, (len >> (8 * s)) & 255);
        if s > 0 {
            s = s - 1;
        }
        i = i + 1;
    }
    return 1 + k;
}

// lg_hdr at byte off of the cap bytes at out; returns its length.
@total @pre(base <= 0xc0) fn lg_hdr_at(out: u64, cap: u64, off: u64, base: u64, len: u64) -> u64 {
    if cap > LG_HEAP { rt_fatal(93); return 0; }
    if off >= cap { rt_fatal(93); return 0; }
    if len < 56 {
        lg_w8(out, cap, off, base + len);
        return 1;
    }
    let h = lg_hlen(len);
    if h < 2 { rt_fatal(93); return 0; }
    if h > 9 { rt_fatal(93); return 0; }
    let k = h - 1;
    lg_w8(out, cap, off, base + 55 + k);
    let i = 0;
    let s = k - 1;
    while i < k fuel 8 {
        if i >= 8 { rt_fatal(93); return 0; }
        if s >= 8 { rt_fatal(93); return 0; }
        lg_w8(out, cap, off + 1 + i, (len >> (8 * s)) & 255);
        if s > 0 {
            s = s - 1;
        }
        i = i + 1;
    }
    return 1 + k;
}

// RLP length of the data string (single byte < 0x80 is itself).
@total @pre(n < LG_HEAP) fn lg_slen(d: u64, n: u64) -> u64 {
    if n == 1 {
        if span_ld8(d, 1, 0) < 128 {
            return 1;
        }
    }
    let h = lg_hlen(n);
    if h > 9 { rt_fatal(93); return 0; }
    return h + n;
}

// Payload length of log k's list.
@total @pre(k <= LG_MAX) fn lg_plen(k: u64) -> u64 {
    let o = span_ld64(lg_t(), LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    let ntop = span_ld64(lg_h(), LG_HEAPW, w + 1);
    let n = span_ld64(lg_h(), LG_HEAPW, w + 2);
    if ntop > 4 { rt_fatal(93); return 0; }
    if n >= LG_HEAP { rt_fatal(93); return 0; }
    let tp = 33 * ntop;
    let th = lg_hlen(tp);
    if th > 9 { rt_fatal(93); return 0; }
    // the data string: one byte below 0x80 is itself
    let d = o + 44 + 32 * ntop;
    if d >= LG_HEAP { rt_fatal(93); return 0; }
    if n == 1 {
        if span_ld8(lg_h(), LG_HEAP, d) < 128 {
            return 21 + th + tp + 1;
        }
    }
    let sh = lg_hlen(n);
    if sh > 9 { rt_fatal(93); return 0; }
    return 21 + th + tp + sh + n;
}

// Log k's RLP list at byte off0 of the cap bytes at out; returns its length.
fn lg_item_at(k: u64, out: u64, cap: u64, off0: u64) -> u64 {
    if cap > LG_HEAP { rt_fatal(93); return 0; }
    if off0 >= cap { rt_fatal(93); return 0; }
    let o = lg_ro(k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    let ntop = span_ld64(lg_h(), LG_HEAPW, w + 1);
    let n = span_ld64(lg_h(), LG_HEAPW, w + 2);
    if ntop > 4 { rt_fatal(93); return 0; }
    if n >= LG_HEAP { rt_fatal(93); return 0; }
    let len = lg_hdr_at(out, cap, off0, 0xc0, lg_plen(k));
    if len > 9 { rt_fatal(93); return 0; }
    lg_w8(out, cap, off0 + len, 0x80 + 20);
    lg_cp(out, cap, off0 + len + 1, o + 24, 20);
    len = len + 21;
    let h = lg_hdr_at(out, cap, off0 + len, 0xc0, 33 * ntop);
    if h > 9 { rt_fatal(93); return 0; }
    len = len + h;
    let t = 0;
    while t < ntop fuel 4 {
        let q = off0 + len + 33 * t;
        lg_w8(out, cap, q, 0x80 + 32);
        lg_cp(out, cap, q + 1, o + 44 + 32 * t, 32);
        t = t + 1;
    }
    len = len + 33 * ntop;
    let d = o + 44 + 32 * ntop;
    if n == 1 && lg_hb(d) < 128 {
        lg_w8(out, cap, off0 + len, lg_hb(d));
        len = len + 1;
    } else {
        h = lg_hdr_at(out, cap, off0 + len, 0x80, n);
        if h > 9 { rt_fatal(93); return 0; }
        len = len + h;
        lg_cp(out, cap, off0 + len, d, n);
        len = len + n;
    }
    return len;
}

// Log k's RLP list at out (room for it: lg_hlen(lg_plen(k)) + lg_plen(k)
// bytes); returns its length.
fn lg_item_rlp(k: u64, out: u64) -> u64 {
    if k > LG_MAX { rt_fatal(93); return 0; }
    let pl = lg_plen(k);
    if pl >= LG_HEAP { rt_fatal(93); return 0; }
    let hl = lg_hlen(pl);
    if hl > 9 { rt_fatal(93); return 0; }
    return lg_item_at(k, out, hl + pl, 0);
}

@total fn lg_rlp_buf() -> u64 {
    return lg_out;
}

// rlp(list of logs) at lg_out; returns its length.
fn lg_rlp() -> u64 {
    let total = 0;
    let k = 0;
    while k < lg_n fuel LG_MAX {
        let pl = lg_plen(k);
        if pl >= LG_HEAP { rt_fatal(93); return 0; }
        let hl = lg_hlen(pl);
        if hl > 9 { rt_fatal(93); return 0; }
        if total >= LG_HEAP { rt_fatal(93); return 0; }
        total = total + hl + pl;
        k = k + 1;
    }
    let off = lg_hdr_at(lg_out, LG_HEAP, 0, 0xc0, total);
    k = 0;
    while k < lg_n fuel LG_MAX {
        if off >= LG_HEAP { rt_fatal(93); return 0; }
        let m = lg_item_at(k, lg_out, LG_HEAP, off);
        if m >= LG_HEAP { rt_fatal(93); return 0; }
        off = off + m;
        k = k + 1;
    }
    return off;
}

fn lg_hash(out32: u64) -> u64 {
    let n = lg_rlp();
    keccak256(lg_out, n, out32);
    return 0;
}
