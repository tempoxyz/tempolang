// Trace compaction (build after rt.tl): the v3 trace's delta replies.
//
// A recorded session repeats CELLS, EXTERNS and EXTERNS2 every step, and
// their replies are mostly the previous reply again (the whole state, or
// every extern cell). In a "TLORTRC3" trace an OK reply to one of those
// requests may be written as status 3, DELTA: its words are (index, value)
// pairs, and the reply is the previous OK reply to the same request kind
// with word index replaced by value for each pair (same length). Only
// traces carry DELTA; tl-ref never sends it.
//
// tc_dec expands what a reader read; tc_enc chooses what a writer writes.
// Each keeps its own previous replies, so one program may do both.

const TC_FW = 196608;
const TC_FW4 = 786432;
const TC_DELTA = 3;
const TC_MAGIC3 = 0x33435254524f4c54; // "TLORTRC3"

var tc_dn: [u64; 3];
var tc_en: [u64; 3];
var tc_dw: u64;
var tc_ew: u64;
var tc_ow: u64;
var tc_tag: u64;
var tc_n: u64;
var tc_w: u64;
var tc_bad: u64;

fn tc_init() -> u64 {
    if tc_dw == 0 {
        tc_dw = arena_alloc(3 * TC_FW * 32);
        tc_ew = arena_alloc(3 * TC_FW * 32);
        tc_ow = arena_alloc(TC_FW * 32);
    }
    return 0;
}

// 0, 1, 2 for CELLS, EXTERNS, EXTERNS2; 3 for every other request.
@total fn tc_slot(rq: u64) -> u64 {
    if rq == 3 {
        return 0;
    }
    if rq == 4 {
        return 1;
    }
    if rq == 16 {
        return 2;
    }
    return 3;
}

fn tc_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n * 4 fuel TC_FW4 {
        store64(d + i * 8, load64(s + i * 8));
        i = i + 1;
    }
    return 0;
}

fn tc_same(a: u64, b: u64) -> u64 {
    return load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24);
}

// The reply (tag, n words at w) to request rq as read: sets tc_tag and tc_n,
// expanding a DELTA into w. tc_bad = 1 (and the reply left as read) for a
// DELTA that has no previous reply to patch, an odd length or an index out
// of range.
fn tc_dec(rq: u64, tag: u64, n: u64, w: u64) -> u64 {
    tc_tag = tag;
    tc_n = n;
    tc_bad = 0;
    let s = tc_slot(rq);
    if s == 3 {
        if tag == TC_DELTA {
            tc_bad = 1;
        }
        return 0;
    }
    let p = tc_dw + s * TC_FW * 32;
    if tag == 0 {
        tc_copy(p, w, n);
        tc_dn[s] = n;
        return 0;
    }
    if tag != TC_DELTA {
        return 0;
    }
    let m = tc_dn[s];
    if n % 2 != 0 || m == 0 {
        tc_bad = 1;
        return 0;
    }
    let i = 0;
    while i < n fuel TC_FW {
        let x = w + i * 32;
        let idx = load64(x);
        if load64(x + 8) != 0 || load64(x + 16) != 0 || load64(x + 24) != 0 || idx >= m {
            tc_bad = 1;
            return 0;
        }
        i = i + 2;
    }
    i = 0;
    while i < n fuel TC_FW {
        tc_copy(p + load64(w + i * 32) * 32, w + (i + 1) * 32, 1);
        i = i + 2;
    }
    tc_copy(w, p, m);
    tc_tag = 0;
    tc_n = m;
    return 0;
}

// The frame to write for the reply (tag, n words at w) to request rq: sets
// tc_tag, tc_n and tc_w (w itself, or tc_ow holding a DELTA's pairs when
// fewer than half the words changed since the previous OK reply).
fn tc_enc(rq: u64, tag: u64, n: u64, w: u64) -> u64 {
    tc_tag = tag;
    tc_n = n;
    tc_w = w;
    let s = tc_slot(rq);
    if s == 3 || tag != 0 {
        return 0;
    }
    let p = tc_ew + s * TC_FW * 32;
    if tc_en[s] != n || n == 0 {
        tc_copy(p, w, n);
        tc_en[s] = n;
        return 0;
    }
    let d = 0;
    let i = 0;
    while i < n fuel TC_FW {
        if !tc_same(p + i * 32, w + i * 32) {
            d = d + 1;
        }
        i = i + 1;
    }
    if d * 2 >= n {
        tc_copy(p, w, n);
        return 0;
    }
    let k = 0;
    i = 0;
    while i < n fuel TC_FW {
        if !tc_same(p + i * 32, w + i * 32) {
            let o = tc_ow + k * 64;
            store64(o, i);
            store64(o + 8, 0);
            store64(o + 16, 0);
            store64(o + 24, 0);
            tc_copy(o + 32, w + i * 32, 1);
            tc_copy(p + i * 32, w + i * 32, 1);
            k = k + 1;
        }
        i = i + 1;
    }
    tc_tag = TC_DELTA;
    tc_n = 2 * d;
    tc_w = tc_ow;
    return 0;
}
@legacy;
