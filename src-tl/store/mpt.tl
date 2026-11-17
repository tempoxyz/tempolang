// Merkle Patricia Trie root (Ethereum's, as reth computes it with
// alloy-trie's HashBuilder: sorted keys, nodes built bottom-up, a child
// embedded when its RLP is under 32 bytes, else referenced by keccak) in tl0.
// Prefix mpt_. Needs crypto/keccak.tl, crypto/keccak_f.tl and rlp.tl before it.
//
// Usage: mpt_init() once at startup (it allocates; run paths never call it); m = mpt_mark(); mpt_put(k, kl, v, vl) any number of
// times (vl == 0 deletes; later puts of a key win); mpt_root(m, out) writes
// the 32-byte root of the entries added since m; mpt_truncate(m) drops them.
// Marks nest, so a storage trie can be rooted in the middle of collecting
// the account trie.

// st_keccak256(src, n, dst): keccak256 of n bytes at arena address src, the
// 32-byte digest stored at dst (src may equal dst). The store's hash entry:
// crypto/keccak.tl's state (kst) and unrolled permutation (ct_keccak_f) with
// a word-wise absorb, pad and squeeze. crypto's keccak256(src, n, dst) gives
// the same digest but pads and squeezes byte by byte (1.7x slower on the
// 20..64-byte inputs the trie hashes); once crypto takes this tail, this
// becomes a one-line wrapper. drivers/keccak_test.tl checks it against
// crypto's keccak256 with the reference permutation on 601 lengths.
fn st_keccak256(src: u64, n: u64, dst: u64) -> u64 {
    if k_ready == 0 {
        keccak_init();
    }
    if k_jit_fn != 0 && k_use_ref == 0 {
        // crypto/keccak_jit.tl's code takes every block in one call
        return keccak256_jit(src, n, dst);
    }
    let i = 0;
    while i < 25 fuel 25 {
        kst[i] = 0;
        i = i + 1;
    }
    let off = 0;
    while n - off >= 136 fuel 1099511627776 {
        let p = src + off;
        kst[0] = load64(p) ^ kst[0];
        kst[1] = load64(p + 8) ^ kst[1];
        kst[2] = load64(p + 16) ^ kst[2];
        kst[3] = load64(p + 24) ^ kst[3];
        kst[4] = load64(p + 32) ^ kst[4];
        kst[5] = load64(p + 40) ^ kst[5];
        kst[6] = load64(p + 48) ^ kst[6];
        kst[7] = load64(p + 56) ^ kst[7];
        kst[8] = load64(p + 64) ^ kst[8];
        kst[9] = load64(p + 72) ^ kst[9];
        kst[10] = load64(p + 80) ^ kst[10];
        kst[11] = load64(p + 88) ^ kst[11];
        kst[12] = load64(p + 96) ^ kst[12];
        kst[13] = load64(p + 104) ^ kst[13];
        kst[14] = load64(p + 112) ^ kst[14];
        kst[15] = load64(p + 120) ^ kst[15];
        kst[16] = load64(p + 128) ^ kst[16];
        keccak_permute();
        off = off + 136;
    }
    // the last partial block: whole words, the bytes of word w little-endian,
    // then the 0x01 .. 0x80 padding xored in as words
    let rem = n - off;
    let w = rem / 8;
    i = 0;
    while i < w fuel 17 {
        kst[i] = kst[i] ^ load64(src + off + 8 * i);
        i = i + 1;
    }
    let t = 0;
    let j = rem;
    while j > 8 * w fuel 8 {
        j = j - 1;
        t = (t << 8) | load8(src + off + j);
    }
    kst[w] = kst[w] ^ t ^ (1 << (8 * (rem - 8 * w)));
    kst[16] = kst[16] ^ 0x8000000000000000;
    keccak_permute();
    store64(dst, kst[0]);
    store64(dst + 8, kst[1]);
    store64(dst + 16, kst[2]);
    store64(dst + 24, kst[3]);
    return 0;
}

const MPT_CAP = 2097152;
const MPT_DATA = 134217728;
const MPT_SCRATCH = 134217728;

var mpt_ready: u64;
@capacity(MPT_CAP, fatal) var mpt_n: u64;
var mpt_key: u64;
var mpt_klen: u64;
var mpt_val: u64;
var mpt_vlen: u64;
var mpt_dmark: u64;
var mpt_data: u64;
var mpt_dp: u64;
var mpt_scr: u64;
var mpt_sp: u64;
var mpt_srt: u64;
var mpt_node_max: u64;
var mpt_eroot: u64;
// mpt_root's leaf references, hashed together (mpt_leaves): per sorted
// entry its leaf's depth (0: none) and its reference (length, then up to
// 33 bytes); 0 when the trie is too small or the scratch too full.
var mpt_lc: u64;
var mpt_ld: u64;

@once fn mpt_init() -> u64 {
    if mpt_ready == 1 {
        return 0;
    }
    mpt_key = arena_alloc(8 * MPT_CAP);
    mpt_klen = arena_alloc(8 * MPT_CAP);
    mpt_val = arena_alloc(8 * MPT_CAP);
    mpt_vlen = arena_alloc(8 * MPT_CAP);
    mpt_dmark = arena_alloc(8 * (MPT_CAP + 1));
    mpt_data = mmap(MPT_DATA);
    mpt_scr = mmap(MPT_SCRATCH);
    mpt_dp = mpt_data;
    mpt_sp = mpt_scr;
    mpt_n = 0;
    store64(mpt_dmark, mpt_dp);
    // the empty trie's root, keccak(0x80), hashed once
    mpt_eroot = arena_alloc(32);
    store8(mpt_eroot, 0x80);
    st_keccak256(mpt_eroot, 1, mpt_eroot);
    mpt_ready = 1;
    return 0;
}

fn mpt_mark() -> u64 {
    store64(mpt_dmark + 8 * mpt_n, mpt_dp);
    return mpt_n;
}

fn mpt_truncate(m: u64) -> u64 {
    if m > MPT_CAP {
        exit(70);
    }
    mpt_dp = load64(mpt_dmark + 8 * m);
    mpt_n = m;
    return 0;
}

fn mpt_put(k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    if mpt_n == MPT_CAP {
        exit(70);
    }
    if mpt_dp + kl + vl > mpt_data + MPT_DATA {
        exit(71);
    }
    store64(mpt_dmark + 8 * mpt_n, mpt_dp);
    store64(mpt_key + 8 * mpt_n, mpt_dp);
    store64(mpt_klen + 8 * mpt_n, kl);
    rlp_copy(mpt_dp, k, kl);
    mpt_dp = mpt_dp + kl;
    store64(mpt_val + 8 * mpt_n, mpt_dp);
    store64(mpt_vlen + 8 * mpt_n, vl);
    rlp_copy(mpt_dp, v, vl);
    mpt_dp = mpt_dp + vl;
    mpt_n = mpt_n + 1;
    store64(mpt_dmark + 8 * mpt_n, mpt_dp);
    return 0;
}

// Scratch: a stack in mpt_scr; callers restore mpt_sp after use.
@total fn mpt_alloc(n: u64) -> u64 {
    let p = mpt_sp;
    if n > MPT_SCRATCH || p < mpt_scr {
        exit(72);
    }
    let n8 = (n + 7) / 8 * 8;
    if p - mpt_scr > MPT_SCRATCH - n8 {
        exit(72);
    }
    mpt_sp = wadd(p, n8);
    return p;
}

// -1, 0, 1 as 0, 1, 2: keys by bytes (a prefix sorts first), then by entry
// index (insertion order).
fn mpt_cmp(a: u64, b: u64) -> u64 {
    let ka = load64(mpt_key + 8 * a);
    let kb = load64(mpt_key + 8 * b);
    let la = load64(mpt_klen + 8 * a);
    let lb = load64(mpt_klen + 8 * b);
    let i = 0;
    while i < la && i < lb fuel 1099511627776 {
        let x = load8(ka + i);
        let y = load8(kb + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    if la < lb {
        return 0;
    }
    if la > lb {
        return 2;
    }
    if a < b {
        return 0;
    }
    if a > b {
        return 2;
    }
    return 1;
}

fn mpt_same_key(a: u64, b: u64) -> u64 {
    let la = load64(mpt_klen + 8 * a);
    if la != load64(mpt_klen + 8 * b) {
        return 0;
    }
    let ka = load64(mpt_key + 8 * a);
    let kb = load64(mpt_key + 8 * b);
    let i = 0;
    while i < la fuel 1099511627776 {
        if load8(ka + i) != load8(kb + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Stable merge sort of the u64 array a[0..n) with tmp space t: the
// ascending runs already in a are found first and merged pairwise, pass by
// pass, so sorted input costs one comparison an entry (a block's receipts
// and transactions: keys rlp(1), rlp(2), ... are in order, only rlp(0) is
// not). Run ends go in scratch (mpt_alloc, freed on return).
fn mpt_sort(a: u64, t: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let save = mpt_sp;
    let b = mpt_alloc(8 * n);
    let r = 0;
    let i = 1;
    while i < n fuel 1099511627776 {
        if mpt_cmp(load64(a + 8 * (i - 1)), load64(a + 8 * i)) > 1 {
            store64(b + 8 * r, i);
            r = r + 1;
        }
        i = i + 1;
    }
    store64(b + 8 * r, n);
    r = r + 1;
    let src = a;
    let dst = t;
    while r > 1 fuel 64 {
        let k = 0;
        let lo = 0;
        while k < r fuel 1099511627776 {
            let mid = load64(b + 8 * k);
            let hi = mid;
            if k + 1 < r {
                hi = load64(b + 8 * (k + 1));
            }
            let i2 = lo;
            let j = mid;
            let o = lo;
            while o < hi fuel 1099511627776 {
                let take_i = 0;
                if i2 < mid {
                    if j >= hi {
                        take_i = 1;
                    } else if mpt_cmp(load64(src + 8 * i2), load64(src + 8 * j)) <= 1 {
                        take_i = 1;
                    }
                }
                if take_i == 1 {
                    store64(dst + 8 * o, load64(src + 8 * i2));
                    i2 = i2 + 1;
                } else {
                    store64(dst + 8 * o, load64(src + 8 * j));
                    j = j + 1;
                }
                o = o + 1;
            }
            store64(b + 8 * (k / 2), hi);
            lo = hi;
            k = k + 2;
        }
        r = (r + 1) / 2;
        let s = src;
        src = dst;
        dst = s;
    }
    if src != a {
        rlp_copy(a, src, 8 * n);
    }
    mpt_sp = save;
    return 0;
}

// Sorted entry i (after dedupe) and its key nibbles.
fn mpt_e(i: u64) -> u64 {
    return load64(mpt_srt + 8 * i);
}

fn mpt_kn(e: u64) -> u64 {
    return 2 * load64(mpt_klen + 8 * e);
}

fn mpt_nib(e: u64, i: u64) -> u64 {
    let b = load8(load64(mpt_key + 8 * e) + i / 2);
    if i % 2 == 0 {
        return b >> 4;
    }
    return b & 15;
}

// RLP string of the hex-prefix encoding of e's nibbles [s, t), at
// buf[off..] of the span buf[0..cap).
fn mpt_hp(buf: u64, cap: u64, off: u64, e: u64, s: u64, t: u64, leaf: u64) -> u64 {
    let save = mpt_sp;
    let n = t - s;
    let hp = mpt_alloc(n / 2 + 1);
    let flag = 0;
    if leaf == 1 {
        flag = 2;
    }
    let i = s;
    let o = 1;
    if n % 2 == 1 {
        store8(hp, ((flag + 1) << 4) | mpt_nib(e, s));
        i = s + 1;
    } else {
        store8(hp, flag << 4);
    }
    while i < t fuel 1099511627776 {
        store8(hp + o, (mpt_nib(e, i) << 4) | mpt_nib(e, i + 1));
        o = o + 1;
        i = i + 2;
    }
    let w = rlp_put_bytes_s(buf, cap, off, hp, o);
    mpt_sp = save;
    return w;
}

// Reference to a child node encoded at c (cl bytes): itself under 32 bytes,
// else the RLP string of its keccak.
fn mpt_ref(out: u64, c: u64, cl: u64) -> u64 {
    if cl < 32 {
        return rlp_copy(out, c, cl);
    }
    store8(out, 0xa0);
    st_keccak256(c, cl, out + 1);
    return 33;
}

// Wrap payload p[0..pl) as an RLP list at buf[off..] of the span
// buf[0..cap).
fn mpt_wrap_s(buf: u64, cap: u64, off: u64, p: u64, pl: u64) -> u64 {
    let h = rlp_put_hdr_s(buf, cap, off, 0xc0, pl);
    rlp_copy(buf + off + h, p, pl);
    return h + pl;
}

// mpt_wrap_s for callers that pass a bare out: out holds the list (its
// header and pl bytes), so that is its span.
fn mpt_wrap(out: u64, p: u64, pl: u64) -> u64 {
    return mpt_wrap_s(out, rlp_hlen(pl) + pl, 0, p, pl);
}

// The node for sorted entries [lo, hi), which share their first d nibbles,
// encoded at out[0..cap); returns its length.
fn mpt_build(lo: u64, hi: u64, d: u64, out: u64, cap: u64) -> u64 {
    let save = mpt_sp;
    let pay = mpt_alloc(mpt_node_max);
    let p = pay;
    let first = mpt_e(lo);
    if hi - lo == 1 {
        // a leaf: its path and the value's header at pay, then the list
        // header, those and the value written once at out
        let v = load64(mpt_val + 8 * first);
        let vl = load64(mpt_vlen + 8 * first);
        let hw = mpt_hp(pay, mpt_node_max, 0, first, d, mpt_kn(first), 1);
        let vh = 0;
        if vl != 1 || load8(v) >= 0x80 {
            vh = rlp_put_hdr_s(pay, mpt_node_max, hw, 0x80, vl);
        }
        let h = rlp_put_hdr_s(out, cap, 0, 0xc0, hw + vh + vl);
        rlp_copy(out + h, pay, hw + vh);
        rlp_copy(out + h + hw + vh, v, vl);
        mpt_sp = save;
        return h + hw + vh + vl;
    }
    let last = mpt_e(hi - 1);
    let c = d;
    let kf = mpt_kn(first);
    let kl = mpt_kn(last);
    while c < kf && c < kl fuel 1099511627776 {
        if mpt_nib(first, c) != mpt_nib(last, c) {
            break;
        }
        c = c + 1;
    }
    if c > d {
        let child = mpt_alloc(mpt_node_max);
        let cl = mpt_build(lo, hi, c, child, mpt_node_max);
        p = p + mpt_hp(pay, mpt_node_max, p - pay, first, d, c, 0);
        p = p + mpt_ref(p, child, cl);
        let w = mpt_wrap_s(out, cap, 0, pay, p - pay);
        mpt_sp = save;
        return w;
    }
    // branch at depth d
    let value = 0;
    let has_value = 0;
    let i = lo;
    if kf == d {
        value = first;
        has_value = 1;
        i = lo + 1;
    }
    // the children built here are hashed together (keccak256_many) once
    // all are encoded, each into its own buffer
    let qs = mpt_alloc(8 * 16);
    let ql = mpt_alloc(8 * 16);
    let qd = mpt_alloc(8 * 16);
    let nq = 0;
    let nb = 0;
    while nb < 16 fuel 16 {
        let j = i;
        while j < hi fuel 1099511627776 {
            if mpt_nib(mpt_e(j), d) != nb {
                break;
            }
            j = j + 1;
        }
        if j == i {
            store8(p, 0x80);
            p = p + 1;
        } else if j - i == 1 && mpt_lc != 0 && load64(mpt_ld + 8 * i) == d + 1 {
            // its reference from mpt_leaves
            let r = mpt_lc + 40 * i;
            p = p + rlp_copy(p, r + 1, load8(r));
        } else {
            let child = mpt_alloc(mpt_node_max);
            let cl = mpt_build(i, j, d + 1, child, mpt_node_max);
            mpt_sp = child + (cl + 7) / 8 * 8;
            if cl < 32 {
                p = p + rlp_copy(p, child, cl);
            } else {
                store8(p, 0xa0);
                store64(qs + 8 * nq, child);
                store64(ql + 8 * nq, cl);
                store64(qd + 8 * nq, p + 1);
                nq = nq + 1;
                p = p + 33;
            }
        }
        i = j;
        nb = nb + 1;
    }
    if nq == 1 {
        st_keccak256(load64(qs), load64(ql), load64(qd));
    } else if nq > 1 {
        keccak256_many(nq, qs, ql, qd);
    }
    if i != hi {
        exit(73);
    }
    if has_value == 1 {
        p = p + rlp_put_bytes_s(pay, mpt_node_max, p - pay, load64(mpt_val + 8 * value), load64(mpt_vlen + 8 * value));
    } else {
        store8(p, 0x80);
        p = p + 1;
    }
    let w = mpt_wrap_s(out, cap, 0, pay, p - pay);
    mpt_sp = save;
    return w;
}

// The nibbles sorted entries i and j have in common.
fn mpt_lcp(i: u64, j: u64) -> u64 {
    let a = mpt_e(i);
    let b = mpt_e(j);
    let ka = load64(mpt_key + 8 * a);
    let kb = load64(mpt_key + 8 * b);
    let la = load64(mpt_klen + 8 * a);
    let lb = load64(mpt_klen + 8 * b);
    let c = 0;
    while c < la && c < lb fuel 1099511627776 {
        let x = load8(ka + c);
        let y = load8(kb + c);
        if x != y {
            if (x >> 4) == (y >> 4) {
                return 2 * c + 1;
            }
            return 2 * c;
        }
        c = c + 1;
    }
    return 2 * c;
}

// mpt_root of k >= MPT_LEAVES_MIN sorted entries: every leaf (an entry
// whose key is no prefix of a neighbour's, one below its branch at the
// longest prefix it shares with a neighbour) is encoded as mpt_build would
// and the long ones hashed together (keccak256_many: 8 at a time on
// AVX-512), so mpt_build copies their references. Sets mpt_lc / mpt_ld in
// scratch the caller frees; leaves them 0 without room.
const MPT_LEAVES_MIN = 64;
fn mpt_leaves(k: u64) -> u64 {
    mpt_lc = 0;
    let need = 64 * k + 64;
    let i = 0;
    while i < k fuel 1099511627776 {
        let e = mpt_e(i);
        need = need + load64(mpt_vlen + 8 * e) + load64(mpt_klen + 8 * e) + 48;
        i = i + 1;
    }
    if mpt_sp + need + 2 * mpt_node_max + 65536 > mpt_scr + MPT_SCRATCH {
        return 0;
    }
    let ld = mpt_alloc(8 * k);
    let lc = mpt_alloc(40 * k);
    let src = mpt_alloc(8 * k);
    let len = mpt_alloc(8 * k);
    let dst = mpt_alloc(8 * k);
    let q = 0;
    let prev = 0;
    i = 0;
    while i < k fuel 1099511627776 {
        let e = mpt_e(i);
        let next = 0;
        if i + 1 < k {
            next = mpt_lcp(i, i + 1);
        }
        let c = prev;
        if next > c {
            c = next;
        }
        prev = next;
        store64(ld + 8 * i, 0);
        if c < mpt_kn(e) {
            let d = c + 1;
            let ecap = load64(mpt_vlen + 8 * e) + load64(mpt_klen + 8 * e) + 48;
            let enc = mpt_alloc(ecap);
            let w = mpt_build(i, i + 1, d, enc, ecap);
            let r = lc + 40 * i;
            if w < 32 {
                store8(r, w);
                rlp_copy(r + 1, enc, w);
            } else {
                store8(r, 33);
                store8(r + 1, 0xa0);
                store64(src + 8 * q, enc);
                store64(len + 8 * q, w);
                store64(dst + 8 * q, r + 2);
                q = q + 1;
            }
            store64(ld + 8 * i, d);
        }
        i = i + 1;
    }
    if q > 0 {
        keccak256_many(q, src, len, dst);
    }
    mpt_ld = ld;
    mpt_lc = lc;
    return 0;
}

// Root of the entries [m, mpt_n) into out[0..32).
fn mpt_root(m: u64, out: u64) -> u64 {
    let save = mpt_sp;
    let n = mpt_n - m;
    let idx = mpt_alloc(8 * n + 8);
    let tmp = mpt_alloc(8 * n + 8);
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(idx + 8 * i, m + i);
        i = i + 1;
    }
    mpt_sort(idx, tmp, n);
    // keep the last op per key, then drop deletes
    let k = 0;
    let vmax = 0;
    let kmax = 0;
    i = 0;
    while i < n fuel 1099511627776 {
        let e = load64(idx + 8 * i);
        let is_last = 1;
        if i + 1 < n {
            if mpt_same_key(e, load64(idx + 8 * (i + 1))) == 1 {
                is_last = 0;
            }
        }
        let vl = load64(mpt_vlen + 8 * e);
        if is_last == 1 && vl > 0 {
            store64(tmp + 8 * k, e);
            k = k + 1;
            if vl > vmax {
                vmax = vl;
            }
            let kl = load64(mpt_klen + 8 * e);
            if kl > kmax {
                kmax = kl;
            }
        }
        i = i + 1;
    }
    let saved_srt = mpt_srt;
    let saved_max = mpt_node_max;
    mpt_srt = tmp;
    if k == 0 {
        rlp_copy(out, mpt_eroot, 32);
        mpt_srt = saved_srt;
        mpt_sp = save;
        return 0;
    }
    mpt_node_max = 640 + vmax + kmax + 64;
    let saved_lc = mpt_lc;
    let saved_ld = mpt_ld;
    mpt_lc = 0;
    if k >= MPT_LEAVES_MIN {
        mpt_leaves(k);
    }
    let node = mpt_alloc(mpt_node_max);
    let nl = mpt_build(0, k, 0, node, mpt_node_max);
    st_keccak256(node, nl, out);
    mpt_lc = saved_lc;
    mpt_ld = saved_ld;
    mpt_srt = saved_srt;
    mpt_node_max = saved_max;
    mpt_sp = save;
    return 0;
}

@legacy;
