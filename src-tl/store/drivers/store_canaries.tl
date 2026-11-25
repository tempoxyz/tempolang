// Store canaries: properties that past state-root and decoding bugs broke,
// each checked by two independent constructions or a strict reject.
//
//   store_canaries root
//     Fixed slot set: storage slots 596, 1823, 9385, 750253, 4830880,
//     30005212, 53278 written and rooted (so the trie caches its child
//     references), then slot 5144 inserted in a second commit. The
//     incremental root (mpt_mem.tl with cached references, and the state
//     seam's state_root over it) must equal a full rebuild (mpt.tl's batch
//     builder, state_root_full) after each commit, and must change on the
//     second insert. Guards against an incremental walk that treats a
//     stored node whose path merely starts with the new key's path as a
//     match and skips the new leaf, leaving the pre-insert root. Then a
//     5,000-slot account, a rebuild (st_compact, which inserts a trie that
//     large grouped by key prefix) and a block after it: the rebuilt root
//     must equal the incremental one and state_root_full.
//   store_canaries root_dst [seeds] [rounds]
//     The same property randomized: rounds of inserts, overwrites and
//     deletes of hashed-length keys, half of them derived from an existing
//     key's first bytes (and nibble) so new leaves land beside and between
//     stored extension paths; after every round the cached incremental root
//     must equal the batch rebuild over the model. Odd seeds mark the
//     pool shared after the first round (mm_cow_mark), so the later rounds
//     copy each stored node they change (path copying) instead.
//   store_canaries rlp
//     The RLP decoder bounds every declared length by the bytes actually
//     present before anything uses it: headers claiming 2^32 or 2^64-1
//     bytes on a few bytes of input, oversized items nested inside short
//     lists, and nesting past the depth bound must all be rejected; their
//     well-formed neighbours must be accepted.
// Prints one summary line per mode ("<mode> ok ..." or "<mode> FAIL ...")
// and exits 0 iff every check passed.

const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_rec: u64;          // node/iface.tl's, which store/state.tl writes
var if_code: u64;
var if_code_len: u64;

var sc_words: [u8; 256] = "root|root_dst|rlp|ok|FAIL|checks|mismatches|seed|round|step|seeds|rounds|keys|case|";
var sc_arg: [u8; 64];
var sc_checks: u64;
var sc_bad: u64;
var sc_rng: u64;
var sc_buf: u64;

fn sc_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 256 fuel 256 {
        let c = sc_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn sc_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    sc_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn sc_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, sc_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (sc_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

// One check: ok == 1 passes; a failure prints its label (word, a, b).
fn sc_check(ok: u64, what: u64, a: u64, b: u64) -> u64 {
    sc_checks = sc_checks + 1;
    if ok == 1 {
        return 0;
    }
    if sc_bad < 10 {
        sc_word(4);
        mv_put(' ');
        sc_word(what);
        mv_put(' ');
        mv_num(a);
        mv_put(' ');
        mv_num(b);
        mv_put('\n');
    }
    sc_bad = sc_bad + 1;
    return 0;
}

fn sc_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn sc_summary(mode: u64) -> u64 {
    sc_word(mode);
    mv_put(' ');
    if sc_bad == 0 {
        sc_word(3);
    } else {
        sc_word(4);
    }
    sc_kv(5, sc_checks);
    sc_kv(6, sc_bad);
    mv_put('\n');
    mv_flush();
    if sc_bad == 0 {
        return 0;
    }
    return 1;
}

// 32 bytes at p as 64 nibbles at out.
fn sc_nibbles(p: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(p + i);
        store8(out + 2 * i, b >> 4);
        store8(out + 2 * i + 1, b & 15);
        i = i + 1;
    }
    return out;
}

// v as a big-endian 32-byte word at p.
fn sc_word32(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(p + i, 0);
        i = i + 1;
    }
    let j = 0;
    while j < 8 fuel 8 {
        store8(p + 31 - j, (v >> (8 * j)) & 255);
        j = j + 1;
    }
    return 0;
}

// --- root: the fixed two-commit slot set -------------------------------------

const SC_NFIX = 8;
// Fixed slot i: seven written in the first commit, the eighth after.
fn sc_fixslot(i: u64) -> u64 {
    if i == 0 { return 596; }
    if i == 1 { return 1823; }
    if i == 2 { return 9385; }
    if i == 3 { return 750253; }
    if i == 4 { return 4830880; }
    if i == 5 { return 30005212; }
    if i == 6 { return 53278; }
    return 5144;
}

// Batch root over the first n fixed slots (value i + 1), mpt.tl.
fn sc_fix_batch(n: u64, out: u64) -> u64 {
    let slot = sc_buf;
    let h = sc_buf + 64;
    let val = sc_buf + 128;
    let enc = sc_buf + 192;
    let m = mpt_mark();
    let i = 0;
    while i < n fuel SC_NFIX {
        sc_word32(slot, sc_fixslot(i));
        st_keccak256(slot, 32, h);
        sc_word32(val, i + 1);
        let w = rlp_put_uint_be_s(enc, 8000, 0, val, 32);
        mpt_put(h, 32, enc, w);
        i = i + 1;
    }
    mpt_root(m, out);
    mpt_truncate(m);
    return 0;
}

// Insert fixed slot i into the in-memory trie (mm_root_node).
fn sc_fix_mm(i: u64) -> u64 {
    let slot = sc_buf;
    let h = sc_buf + 64;
    let val = sc_buf + 128;
    let enc = sc_buf + 192;
    let nib = sc_buf + 256;
    sc_word32(slot, sc_fixslot(i));
    st_keccak256(slot, 32, h);
    sc_word32(val, i + 1);
    let w = rlp_put_uint_be_s(enc, 8000, 0, val, 32);
    mm_put(sc_nibbles(h, nib), 64, enc, w);
    return 0;
}

fn sc_root() -> u64 {
    let r1 = sc_buf + 1024;
    let r2 = sc_buf + 1056;
    let b1 = sc_buf + 1088;
    let b2 = sc_buf + 1120;
    let f2 = sc_buf + 1152;
    // 1. The trie layer: in-memory trie with cached references vs batch.
    mpt_init();
    mm_init();
    let i = 0;
    while i < SC_NFIX - 1 fuel SC_NFIX {
        sc_fix_mm(i);
        i = i + 1;
    }
    mm_root(r1);
    sc_fix_batch(SC_NFIX - 1, b1);
    sc_check(sc_eq(r1, b1, 32), 9, 1, 1);
    sc_fix_mm(SC_NFIX - 1);
    mm_root(r2);
    sc_fix_batch(SC_NFIX, b2);
    sc_check(sc_eq(r2, b2, 32), 9, 1, 2);
    sc_check(1 - sc_eq(r2, r1, 32), 9, 1, 3);
    // 2. The state seam: two blocks, incremental state_root vs a full
    //    recompute from the tables.
    st_init();
    let addr = sc_buf + 1536;
    let bal = sc_buf + 1600;
    let slot = sc_buf + 1664;
    let val = sc_buf + 1728;
    let j = 0;
    while j < 20 fuel 20 {
        store8(addr + j, 0x50 + j);
        j = j + 1;
    }
    sc_word32(bal, 1000);
    st_begin_one(1, 0);
    bk_state_set_account(addr, 1, bal, st_kempty);
    i = 0;
    while i < SC_NFIX - 1 fuel SC_NFIX {
        sc_word32(slot, sc_fixslot(i));
        sc_word32(val, i + 1);
        bk_state_sstore(addr, slot, val);
        i = i + 1;
    }
    state_root(r1);
    state_root_full(f2);
    sc_check(sc_eq(r1, f2, 32), 9, 2, 1);
    st_commit_one();
    sc_check(st_begin_one(2, r1) == IF_OK, 9, 2, 2);
    sc_word32(slot, sc_fixslot(SC_NFIX - 1));
    sc_word32(val, SC_NFIX);
    bk_state_sstore(addr, slot, val);
    state_root(r2);
    state_root_full(f2);
    sc_check(sc_eq(r2, f2, 32), 9, 2, 3);
    sc_check(1 - sc_eq(r2, r1, 32), 9, 2, 4);
    st_commit_one();
    // 3. A rebuild (st_compact, as a snapshot load does) of a storage trie
    //    past ST_SORT_MIN slots, which it inserts grouped by key prefix:
    //    the same root as the incremental one and the full recompute, and
    //    blocks after it (splits of the rebuilt nodes) still agree.
    store8(addr, 0x70);
    sc_check(st_begin_one(3, r2) == IF_OK, 9, 3, 1);
    bk_state_set_account(addr, 1, bal, st_kempty);
    i = 0;
    while i < 5000 fuel 5000 {
        sc_word32(slot, i * 7919 + 3);
        sc_word32(val, i + 1);
        bk_state_sstore(addr, slot, val);
        i = i + 1;
    }
    state_root(r1);
    st_commit_one();
    st_compact();
    state_root(r2);
    state_root_full(f2);
    sc_check(sc_eq(r2, r1, 32), 9, 3, 2);
    sc_check(sc_eq(r2, f2, 32), 9, 3, 3);
    sc_check(st_begin_one(4, r2) == IF_OK, 9, 3, 4);
    i = 0;
    while i < 64 fuel 64 {
        sc_word32(slot, i * 104729 + 11);
        sc_word32(val, i + 9);
        bk_state_sstore(addr, slot, val);
        i = i + 1;
    }
    state_root(r1);
    state_root_full(f2);
    sc_check(sc_eq(r1, f2, 32), 9, 3, 5);
    st_commit_one();
    // 4. The same rebuild in 3 forked workers (st_compact_par, a snapshot
    //    load's), the 5,064-slot trie split into 16 subtries (split 1000):
    //    the same root, and blocks after it (writes into the pages the
    //    workers built, private again) still agree.
    i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        let n = 0;
        let s = load64(a + ST_A_SLOTS);
        while s != 0 fuel 1099511627776 {
            n = n + 1;
            s = load64(s + ST_S_NEXT);
        }
        st_load_count(a, n);
        i = i + 1;
    }
    st_par_w = 3;
    st_par_split = 1000;
    st_compact();
    st_par_w = 0;
    sc_check(mm_gap > 0, 9, 4, 1);
    state_root(r2);
    sc_check(sc_eq(r2, r1, 32), 9, 4, 2);
    sc_check(st_begin_one(5, r2) == IF_OK, 9, 4, 3);
    i = 0;
    while i < 64 fuel 64 {
        sc_word32(slot, i * 7919 + 3);
        sc_word32(val, i + 77);
        bk_state_sstore(addr, slot, val);
        i = i + 1;
    }
    state_root(r1);
    state_root_full(f2);
    sc_check(sc_eq(r1, f2, 32), 9, 4, 4);
    sc_check(1 - sc_eq(r1, r2, 32), 9, 4, 5);
    st_commit_one();
    return sc_summary(0);
}

// --- root_dst: randomized incremental vs rebuild ------------------------------

const SC_MAXK = 256;
const SC_VMAX = 48;
var sc_keys: u64;     // SC_MAXK x 32
var sc_vals: u64;     // SC_MAXK x SC_VMAX
var sc_vlen: u64;     // SC_MAXK words, 0 = deleted
@capacity(SC_MAXK, drop) var sc_nk: u64;

fn sc_below(n: u64) -> u64 {
    return kvr_below(sc_rng, n);
}

fn sc_find(k: u64) -> u64 {
    let i = 0;
    while i < sc_nk fuel SC_MAXK {
        if sc_eq(sc_keys + 32 * i, k, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return SC_MAXK;
}

// A fresh key at k: random, or (half the time) an existing key's first r
// bytes, sometimes its next high nibble too, then random bytes.
fn sc_genkey(k: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(k + i, kvr_next(sc_rng) & 255);
        i = i + 1;
    }
    if sc_nk > 0 && sc_below(2) == 0 {
        let src = sc_keys + 32 * sc_below(sc_nk);
        let r = sc_below(4);
        if sc_below(2) == 0 {
            r = sc_below(33);
        }
        rlp_copy(k, src, r);
        if r < 32 && sc_below(2) == 0 {
            store8(k + r, (load8(src + r) & 0xF0) | (load8(k + r) & 15));
        }
    }
    return 0;
}

// Apply one random op to the model and to the in-memory trie.
fn sc_op() -> u64 {
    let k = sc_buf;
    let nib = sc_buf + 64;
    let ix = SC_MAXK;
    if sc_nk > 0 && sc_below(5) == 0 {
        ix = sc_below(sc_nk);
        rlp_copy(k, sc_keys + 32 * ix, 32);
        if sc_below(2) == 0 {
            store64(sc_vlen + 8 * ix, 0);
            mm_put(sc_nibbles(k, nib), 64, sc_vals, 0);
            return 0;
        }
    } else {
        sc_genkey(k);
        ix = sc_find(k);
        if ix == SC_MAXK {
            if sc_nk == SC_MAXK {
                return 0;
            }
            ix = sc_nk;
            rlp_copy(sc_keys + 32 * ix, k, 32);
            sc_nk = sc_nk + 1;
        }
    }
    let vl = 1 + sc_below(SC_VMAX);
    let v = sc_vals + SC_VMAX * ix;
    let i = 0;
    while i < vl fuel SC_VMAX {
        store8(v + i, kvr_next(sc_rng) & 255);
        i = i + 1;
    }
    store64(sc_vlen + 8 * ix, vl);
    mm_put(sc_nibbles(k, nib), 64, v, vl);
    return 0;
}

fn sc_batch(out: u64) -> u64 {
    let m = mpt_mark();
    let i = 0;
    let live = 0;
    while i < sc_nk fuel SC_MAXK {
        let vl = load64(sc_vlen + 8 * i);
        if vl > 0 {
            mpt_put(sc_keys + 32 * i, 32, sc_vals + SC_VMAX * i, vl);
            live = live + 1;
        }
        i = i + 1;
    }
    if live == 0 {
        store8(out, 0x80);
        st_keccak256(out, 1, out);
    } else {
        mpt_root(m, out);
    }
    mpt_truncate(m);
    return 0;
}

fn sc_root_dst() -> u64 {
    let seeds = sc_argnum(2, 200);
    let rounds = sc_argnum(3, 12);
    sc_keys = arena_alloc(SC_MAXK * 32);
    sc_vals = arena_alloc(SC_MAXK * SC_VMAX);
    sc_vlen = arena_alloc(SC_MAXK * 8);
    let ri = sc_buf + 1024;
    let rb = sc_buf + 1056;
    let s = 1;
    while s <= seeds fuel 1099511627776 {
        kvr_seed(sc_rng, s);
        mpt_init();
        mpt_truncate(0);
        mm_init();
        sc_nk = 0;
        let r = 0;
        while r < rounds fuel 1099511627776 {
            // A first commit of many keys, then small commits on top of the
            // cached trie.
            let n = 1 + sc_below(8);
            if r == 0 {
                n = 4 + sc_below(60);
            }
            let i = 0;
            while i < n fuel 1099511627776 {
                sc_op();
                i = i + 1;
            }
            mm_root(ri);
            sc_batch(rb);
            sc_check(sc_eq(ri, rb, 32), 7, s, r);
            if r == 0 && s % 2 == 1 {
                // odd seeds: the later rounds path-copy the first commit's
                // nodes, as a root process forked after it does
                // (mpt_mem.tl mm_cow_mark, store/trie_async.tl)
                mm_cow_mark();
            }
            r = r + 1;
        }
        s = s + 1;
    }
    return sc_summary(1);
}

// --- rlp: declared lengths bounded by the input -------------------------------

// Bytes from a hex string literal table: case k of sc_hex.
var sc_hex: [u8; 512] = "bc0100000000aabbccdd|fc0100000000aabbccdd|c6bbffffffff00|bfffffffffffffffff00|ffffffffffffffffff00|c3c50102|c8b9010000aabbccdd|f838b9ffff|b9ffffaa|c2c1|8201|f9ffffc0|";
var sc_hexok: [u8; 256] = "c0|c3c20102|8180|c58301020300|";

fn sc_hv(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

// Case k of table t (0 must reject, 1 must accept) as bytes at sc_buf;
// returns its length.
fn sc_load(t: u64, k: u64) -> u64 {
    let i = 0;
    let w = 0;
    let n = 0;
    let hi = 0;
    while i < 512 fuel 512 {
        let c = 0;
        if t == 0 {
            c = sc_hex[i];
        } else if i < 256 {
            c = sc_hexok[i];
        }
        if c == '|' || c == 0 {
            if w == k {
                return n;
            }
            if c == 0 {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            if hi == 0 {
                hi = 1;
                store8(sc_buf + n, sc_hv(c) << 4);
            } else {
                hi = 0;
                store8(sc_buf + n, load8(sc_buf + n) | sc_hv(c));
                n = n + 1;
            }
        }
        i = i + 1;
    }
    return n;
}

// d nested lists around an empty list, encoded at out; returns its length.
fn sc_nest(out: u64, d: u64) -> u64 {
    let tmp = out + 65536;
    store8(out, 0xc0);
    let l = 1;
    let i = 0;
    while i < d fuel 1099511627776 {
        let h = rlp_put_hdr_s(tmp, 196608, 0, 0xc0, l);
        rlp_copy(tmp + h, out, l);
        rlp_copy(out, tmp, h + l);
        l = h + l;
        i = i + 1;
    }
    return l;
}

fn sc_rlp() -> u64 {
    let k = 0;
    while k < 12 fuel 12 {
        let n = sc_load(0, k);
        sc_check(1 - (rlp_check(sc_buf, 0, n) == 0), 13, 0, k);
        k = k + 1;
    }
    k = 0;
    while k < 4 fuel 4 {
        let n = sc_load(1, k);
        sc_check(rlp_check(sc_buf, 0, n) == 0, 13, 1, k);
        k = k + 1;
    }
    // A 1 MiB string header with only 64 KiB present.
    let big = arena_alloc(1048576 + 16);
    let h = rlp_put_hdr_s(big, 1048576 + 16, 0, 0x80, 1048576);
    sc_check(1 - (rlp_check(big, 0, h + 65536) == 0), 13, 2, 0);
    sc_check(rlp_check(big, 0, h + 1048576) == 0, 13, 2, 1);
    // Nesting: within the bound accepted, past it rejected.
    let nb = arena_alloc(262144);
    let l = sc_nest(nb, 1000);
    sc_check(rlp_check(nb, 0, l) == 0, 13, 3, 0);
    l = sc_nest(nb, 1100);
    sc_check(1 - (rlp_check(nb, 0, l) == 0), 13, 3, 1);
    return sc_summary(2);
}

fn main() -> u64 {
    sc_rng = arena_alloc(8);
    sc_buf = arena_alloc(8192);
    let mode = 'r';
    let l = 0;
    if argc() > 1 {
        l = argv(1, sc_arg, 0, 64);
        mode = sc_arg[0];
    }
    if mode == 'r' && l == 3 && sc_arg[1] == 'l' {
        return sc_rlp();
    }
    if mode == 'r' && l > 4 {
        return sc_root_dst();
    }
    return sc_root();
}
@legacy;
