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
var lg_tab: u64;    // record offsets, LG_MAX + 1 words
var lg_heap: u64;
var lg_hp: u64;     // bytes used
var lg_out: u64;    // RLP output buffer (mmap'd)

@once fn lg_init() -> u64 {
    if lg_ready == 0 {
        lg_tab = rt_mmap(8 * (LG_MAX + 1));
        lg_heap = rt_mmap(LG_HEAP);
        lg_out = rt_mmap(LG_HEAP);
        lg_ready = 1;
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
        let o = span_ld64(lg_tab, LG_MAX + 1, n - 1);
        if o >= LG_HEAP { rt_fatal(93); return 0; }
        let j = span_ld64(lg_heap, LG_HEAPW, o / 8);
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
        lg_hp = span_ld64(lg_tab, LG_MAX + 1, n);
        c = c + 1;
    }
    return 0;
}

// The record for a log; topics come from the stack (src 0) or from a
// buffer of 32-byte big-endian words; jpos is LG_KEEP or journaled.
fn lg_put(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64, keep: u64) -> u64 {
    lg_sync();
    if ntop > 4 || lg_n == LG_MAX || lg_hp + 24 + 20 + 32 * ntop + n + 8 > LG_HEAP {
        rt_fatal(93);
    }
    let jpos = LG_KEEP;
    if keep == 0 {
        jpos = jr_n;
        jr_push(LG_J, lg_n, 0);
    }
    store64(lg_tab + 8 * lg_n, lg_hp);
    let r = lg_heap + lg_hp;
    store64(r, jpos);
    store64(r + 8, ntop);
    store64(r + 16, n);
    let p = r + 24;
    let i = 0;
    while i < 20 fuel 20 {
        // address word: little-endian limbs, byte 19 - i of the 20
        let b = 19 - i;
        store8(p + i, (load64(addr_w + 8 * (b / 8)) >> ((b % 8) * 8)) & 255);
        i = i + 1;
    }
    p = p + 20;
    let t = 0;
    while t < ntop fuel 4 {
        if topics == 0 {
            w_to_be(p, 0, ev_a(2 + t));
        } else {
            i = 0;
            while i < 32 fuel 32 {
                store8(p + i, load8(topics + 32 * t + i));
                i = i + 1;
            }
        }
        p = p + 32;
        t = t + 1;
    }
    i = 0;
    while i < n fuel 4294967296 {
        store8(p + i, load8(data + i));
        i = i + 1;
    }
    p = p + n;
    if tr_on == 1 && keep == 0 {
        tr_log(lg_n, r);             // trace.tl
    }
    lg_n = lg_n + 1;
    lg_hp = (p - lg_heap + 7) / 8 * 8;
    store64(lg_tab + 8 * lg_n, lg_hp);
    return 0;
}

fn lg_add(addr_w: u64, ntop: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, 0, data, n, 0);
}

fn lg_emit(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, topics, data, n, 0);
}

fn lg_append(addr_w: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    return lg_put(addr_w, ntop, topics, data, n, 1);
}

fn lg_rec(k: u64) -> u64 {
    return lg_heap + load64(lg_tab + 8 * k);
}

fn lg_addr(k: u64) -> u64 {
    return lg_rec(k) + 24;
}

@total @pre(k <= LG_MAX) fn lg_ntop(k: u64) -> u64 {
    let o = span_ld64(lg_tab, LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    return span_ld64(lg_heap, LG_HEAPW, w + 1);
}

fn lg_topic(k: u64, t: u64) -> u64 {
    return lg_rec(k) + 44 + 32 * t;
}

@total @pre(k <= LG_MAX) fn lg_dlen(k: u64) -> u64 {
    let o = span_ld64(lg_tab, LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    return span_ld64(lg_heap, LG_HEAPW, w + 2);
}

fn lg_data(k: u64) -> u64 {
    return lg_rec(k) + 44 + 32 * lg_ntop(k);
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
    let o = span_ld64(lg_tab, LG_MAX + 1, k);
    if o >= LG_RTOP { rt_fatal(93); return 0; }
    let w = o / 8;
    let ntop = span_ld64(lg_heap, LG_HEAPW, w + 1);
    let n = span_ld64(lg_heap, LG_HEAPW, w + 2);
    if ntop > 4 { rt_fatal(93); return 0; }
    if n >= LG_HEAP { rt_fatal(93); return 0; }
    let tp = 33 * ntop;
    let th = lg_hlen(tp);
    if th > 9 { rt_fatal(93); return 0; }
    // the data string: one byte below 0x80 is itself
    let d = o + 44 + 32 * ntop;
    if d >= LG_HEAP { rt_fatal(93); return 0; }
    if n == 1 {
        if span_ld8(lg_heap, LG_HEAP, d) < 128 {
            return 21 + th + tp + 1;
        }
    }
    let sh = lg_hlen(n);
    if sh > 9 { rt_fatal(93); return 0; }
    return 21 + th + tp + sh + n;
}

// Log k's RLP list at out; returns its length.
fn lg_item_rlp(k: u64, out: u64) -> u64 {
    let r = lg_rec(k);
    let ntop = load64(r + 8);
    let n = load64(r + 16);
    let p = out;
    p = p + lg_hdr(p, 0xc0, lg_plen(k));
    store8(p, 0x80 + 20);
    let i = 0;
    while i < 20 fuel 20 {
        store8(p + 1 + i, load8(r + 24 + i));
        i = i + 1;
    }
    p = p + 21;
    p = p + lg_hdr(p, 0xc0, 33 * ntop);
    let t = 0;
    while t < ntop fuel 4 {
        store8(p, 0x80 + 32);
        i = 0;
        while i < 32 fuel 32 {
            store8(p + 1 + i, load8(r + 44 + 32 * t + i));
            i = i + 1;
        }
        p = p + 33;
        t = t + 1;
    }
    let d = r + 44 + 32 * ntop;
    if n == 1 && load8(d) < 128 {
        store8(p, load8(d));
        p = p + 1;
    } else {
        p = p + lg_hdr(p, 0x80, n);
        i = 0;
        while i < n fuel 4294967296 {
            store8(p + i, load8(d + i));
            i = i + 1;
        }
        p = p + n;
    }
    return p - out;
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
        total = total + lg_hlen(pl) + pl;
        k = k + 1;
    }
    let p = lg_out;
    p = p + lg_hdr(p, 0xc0, total);
    k = 0;
    while k < lg_n fuel LG_MAX {
        p = p + lg_item_rlp(k, p);
        k = k + 1;
    }
    return p - lg_out;
}

fn lg_hash(out32: u64) -> u64 {
    let n = lg_rlp();
    keccak256(lg_out, n, out32);
    return 0;
}
@legacy;
