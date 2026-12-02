// v3_r3p.tl: the r3 root engine's provider (store/r3.tl's seam, docs/engine/r3.md
// "The provider seam") over datadir v2, prefix v3p_. STATE_FILES=disk3 links it
// with r3 (node/state_disk3_r3.tl starts r3 over it).
//
// It runs in r3's workers, forked when r3 starts (node/state_disk3_r3.tl
// d3r_start), and answers from what each inherited: v2's tries (the summaries
// of every prefix down to each trie's bucket depth D), its page index and its
// delta layers as of the fork, and the datadir's fd. That view is exactly r3's
// base (the store's finalized state when r3 started), so summaries and leaves
// always agree. The pages it names stay valid because each worker holds a
// reader epoch the node reserved for it before the fork (store/v2_merge.tl
// v2e_reserve / v2e_hold): the merger reuses no page and the delta ring no
// byte that a pinned view still names (docs/DISK_NODE.md 6.1, 9.3, 9.6). An
// inline engine (r3_start inline 1: the parent is worker 0) reads the node's
// live view instead, a finalized state at or after the base, which r3's
// consistency rule allows (every block the store finalized was streamed to
// r3 first).
//
// Answers, for the first d nibbles of key (st 0: the account trie, st 1: the
// storage trie of owner):
//   - d <= D: the level-d summary (EMPTY, LEAF with its value, or NODE: the
//     branch at depth lcp and its hash); a level-D summary whose key or value
//     v2 has not loaded yet (store/v2.tl v2_lazy: a LEAF's value, a NODE above
//     an extension) is answered from the bucket's leaves instead, so the
//     provider never rewrites a summary;
//   - d > D (or a trie without buckets): the leaves under the prefix (one:
//     LEAF; more: their NODE built here, the branch at their lcp and its
//     hash, so r3 keeps one node for them instead of every leaf).
// Below a trie's bucket depth (d > D) a forked worker keeps the leaves it
// read (v3p_cread: every leaf under the questions' parent prefix, the whole
// bucket for a reveal at D) and their references once made, until a
// question names another prefix, so a reveal's 16 questions, and the next
// level's, read and decode the pages once instead of once each. Its view is
// its fork's and moves only at an eviction (r3p_advance), which drops the
// kept bucket, so the leaves it keeps are the ones it would read again. A
// first write into a bucket of ~390 leaves (a 100 GiB state's
// 420M leaves per token at D = 5) then costs one read and the bucket's
// hashes in the worker, while the block executes, and leaves r3 a branch and
// 15 lazy children, rather than every leaf inserted into r3 and hashed at
// the close (docs/engine/r3.md "Cold buckets").
// v3p_pmode (tests and A/B; the node's TL_D3_R3_PROV): bit 0 no bucket kept,
// bit 1 LEAVES answers again (r3 inserts and hashes every leaf).

use std::bytes;

@deterministic;

const V3P_LVB = 917504;           // R3_LVCAP * R3_LE

var v3p_slot: [u64; 16];          // the workers' reader slots (v2e_reserve's id + 1)
// This worker's reader slot: not held yet, or held (v3p_hold, once).
machine V3pSlot {
    Free, Held;
    Free -> Held;
}
var v3p_held: V3pSlot;
var v3p_n: u64;                   // the leaves of the last LEAVES answer (in v2's leaf array 0)
// The last LEAVES answer's leaves: stale, or fresh (they answer v3p_qst /
// v3p_qown / v3p_qkey / v3p_qd; a read for another query replaces them).
machine V3pAns {
    Stale, Fresh;
    Stale -> Fresh;
    Fresh -> Fresh;
    * -> Stale;
}
var v3p_ok: V3pAns;
var v3p_qst: u64;
var v3p_qd: u64;
var v3p_qown: [u8; 32];
var v3p_qkey: [u8; 32];
var v3p_sum: [u8; 80];            // a summary built from leaves (V2_SE)
var v3p_canary: u64;              // tests: 1 a NODE answer's hash is off by a bit, 2 no reader epoch held, 3 the layers read under given roots, 4 (node/state_disk3_r3.tl) no layer streamed at a restart, 5 the read-ahead caches each page under the next page's tag (and src-tl/tests/d3_canary.tl's bucket record off by one), 6 a kept leaf's hashed reference off by a bit, 7 a view advance (r3p_advance) keeps the kept bucket of the old view
// counters (this process): summaries, leaf reads, leaves listed, builds
var v3p_n_sum: u64;
var v3p_n_lv: u64;
var v3p_n_leaves: u64;
var v3p_n_build: u64;
// the bucket this worker keeps (below its trie's depth: v3p_cread)
const V3P_CCAP = 8192;            // leaves kept at most (a bucket of more is read as before)
const V3P_CB = 1572864;           // V3P_CCAP * V2_LR
const V3P_MISS = 18446744073709551615;
var v3p_cbuf: [u8; 1572864];
var v3p_cn: u64;                  // its leaves
// In: kept leaf i's reference is in v3p_lref.
enum V3pRef {
    Out,
    In,
}
var v3p_rok: [V3pRef; 8192];
// Held: v3p_cbuf holds every leaf under prefix v3p_cpre of v3p_cl nibbles of trie (v3p_cst, v3p_cown).
enum V3pCache {
    Stale,
    Held,
}
var v3p_cv: V3pCache;
var v3p_cst: u64;
var v3p_cl: u64;
var v3p_cpre: u64;
var v3p_cown: [u8; 32];
var v3p_pmode: u64;
var v3p_n_fill: u64;              // buckets read into it
var v3p_n_hit: u64;               // questions it answered without a read
var v3p_clo: u64;                 // v3p_cread's answer: the kept leaves [v3p_clo, v3p_chi)
var v3p_chi: u64;
// The kept leaves' references (v3p_crefs), each at the depth it hangs in
// the base trie: len @0 | ref 33 @1, made for the leaves a question names
// (their nodes hashed in one keccak256_many call) and kept with them.
const V3P_RE = 40;
const V3P_RB = 327680;            // V3P_CCAP * V3P_RE
const V3P_MS = 256;               // a leaf node to hash
const V3P_HMB = 2097152;           // V3P_CCAP * V3P_MS
const V3P_HKB = 65536;             // V3P_CCAP words
var v3p_lref: [u8; 327680];
var v3p_msg: [u8; 2097152];
var v3p_ks: [u8; 65536];
var v3p_kl: [u8; 65536];
var v3p_kd: [u8; 65536];

// In a forked worker: its reader slot held (once), so the pages and layers
// of its view stay. The inline engine reads the node's own view.
fn v3p_hold() -> u64 {
    if v3p_held == V3pSlot.Held || r3_inline == 1 || r3_isw == R3Side.Producer || v3p_canary == 2 {
        return 0;
    }
    v3p_held = V3pSlot.Held;
    let w = r3_w;
    if w < 16 && v3p_slot[w] != 0 {
        v2e_hold(v3p_slot[w]);
    }
    return 0;
}

// The first d nibbles of key as a number (d <= 15).
@span(key, 32) fn v3p_pre(key: u64, d: u64) -> u64 {
    if d == 0 || d > 15 {
        return 0;
    }
    return v2_k8(key) >> (64 - 4 * d);
}

// 1 when the first d nibbles of a and b are equal.
@span(a, 32, b, 32) fn v3p_same(a: u64, b: u64, d: u64) -> u64 {
    if pf_lcpn(a, b) >= d {
        return 1;
    }
    return 0;
}

// Kept leaf i (masked: callers keep i below V3P_CCAP).
@span(return, V2_LR) fn v3p_cp(i: u64) -> u64 {
    return mpt_sl(bufaddr(v3p_cbuf), V3P_CB, (i & (V3P_CCAP - 1)) * V2_LR, V2_LR);
}

// Leaf l's key against key's, on their first d nibbles: 0 below, 1 equal,
// 2 above.
@span(l, 32, key, 32) fn v3p_pcmp(l: u64, key: u64, d: u64) -> u64 {
    let c = pf_lcpn(l, key);
    if c >= d || c >= 64 {
        return 1;
    }
    if pf_nib(l, c) < pf_nib(key, c) {
        return 0;
    }
    return 2;
}

// The first kept leaf whose first d nibbles are at least key's (sel 0), or
// above them (sel 1).
@span(key, 32) fn v3p_cbound(key: u64, d: u64, sel: u64) -> u64 {
    let lo = 0;
    let hi = v3p_cn;
    let it = 0;
    while lo < hi && hi <= V3P_CCAP && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let c = v3p_pcmp(v3p_cp(mid), key, d);
        if c == 0 || (c == 1 && sel == 1) {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return lo;
}

// Below a trie's bucket depth D (0: a trie without buckets), in a forked
// worker: the leaves under the first d nibbles of key, as the range
// [v3p_clo, v3p_chi) of the kept leaves (read first when the kept ones are
// not every leaf under a prefix of key's of at most d nibbles), their count;
// V3P_MISS when the question is not below D, this process keeps none
// (inline, v3p_pmode bit 0) or the leaves to keep are more than V3P_CCAP.
// What is read is every leaf under key's first max(D, d - 1) nibbles (at
// most 15): a reveal's 16 questions at depth d share those, so the first
// write under a bucket reads the bucket once, and a later one elsewhere in
// it reads only its part.
@span(owner, 32, key, 32) fn v3p_cread(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    if (v3p_pmode & 1) != 0 || r3_isw != R3Side.Working || r3_inline == 1 {
        return V3P_MISS;
    }
    let t = 0;
    if st == 1 {
        t = v2_trie_find(owner);
    }
    let dt = 0;
    if t != V2_NONE {
        dt = v2_tr_d(v2_trp(t));
    }
    if dt > V2_DMAX || d <= dt || d > 64 {
        return V3P_MISS;
    }
    let hit = 0;
    if v3p_cv == V3pCache.Held && v3p_cst == st && v3p_cl <= d && v3p_cl <= 15 && v3p_cpre == v3p_pre(key, v3p_cl) && v2_eq32(bufaddr(v3p_cown), owner) == 1 {
        hit = 1;
    }
    if hit == 0 {
        v3p_cv = V3pCache.Stale;
        let cl = d - 1;
        if cl < dt {
            cl = dt;
        }
        if cl > 15 {
            cl = 15;
        }
        let b = v3p_pre(key, cl);
        if t != V2_NONE && dt >= 1 && v2_s_cnt(v2_sp(t, dt, v3p_pre(key, dt))) > 16 * V3P_CCAP {
            return V3P_MISS;
        }
        let x = V2Idx.Fs;
        if st == 0 {
            x = V2Idx.Fa;
        }
        let n = v2_read_leaves(x, owner, v2_lo8(b, cl), v2_hi8(b, cl), 0);
        v3p_n_lv = wadd(v3p_n_lv, 1);
        if n > V3P_CCAP {
            return V3P_MISS;
        }
        let i = 0;
        while i < n && i < V3P_CCAP fuel V3P_CCAP {
            rlp_copy_from(v3p_cp(i), V2_LR, 0, v2_lrp(0, i), V2_LR, 0, V2_LR);
            v3p_rok[i] = V3pRef.Out;
            i = i + 1;
        }
        v3p_cn = n;
        v3p_cst = st;
        v3p_cl = cl;
        v3p_cpre = b;
        std_bytes_cp32(bufaddr(v3p_cown), owner);
        v3p_cv = V3pCache.Held;
        v3p_n_fill = wadd(v3p_n_fill, 1);
    } else {
        v3p_n_hit = wadd(v3p_n_hit, 1);
    }
    let lo = v3p_cbound(key, d, 0);
    let hi = v3p_cbound(key, d, 1);
    if hi < lo {
        return V3P_MISS;
    }
    v3p_clo = lo;
    v3p_chi = hi;
    return hi - lo;
}

// v3p_cread's leaves into v2's leaf array 0: their count.
fn v3p_ccopy() -> u64 {
    let m = 0;
    let j = v3p_clo;
    while j < v3p_chi && j < V3P_CCAP && m < V3P_CCAP fuel V3P_CCAP {
        rlp_copy_from(v2_lrp(0, m), V2_LR, 0, v3p_cp(j), V2_LR, 0, V2_LR);
        m = m + 1;
        j = j + 1;
    }
    return m;
}

@span(return, V3P_RE) fn v3p_rp(i: u64) -> u64 {
    return mpt_sl(bufaddr(v3p_lref), V3P_RB, (i & (V3P_CCAP - 1)) * V3P_RE, V3P_RE);
}

// keccak256_many over v3p_ks, v3p_kl and v3p_kd (V3P_CCAP words each),
// whose first cnt <= V3P_CCAP words v3p_crefs set: messages inside v3p_msg,
// 32-byte digests inside v3p_lref.
fn v3p_khash(cnt: u64) -> u64 {
    if cnt > V3P_CCAP {
        return 1;
    }
    keccak256_many(cnt, bufaddr(v3p_ks), bufaddr(v3p_kl), bufaddr(v3p_kd));
    return 0;
}

// Leaf lr's node at depth d (< 64), as store/v2_root.tl's v2r_leaf_msg
// writes it, into message slot i: its offset in the slot in the low 32
// bits and its length above (0 when it cannot: the caller answers as
// before).
@span(lr, V2_LR) fn v3p_leaf_msg(lr: u64, d: u64, i: u64) -> u64 {
    if d > 63 || i >= V3P_CCAP {
        return 0;
    }
    let vl = pf_r64(lr, V2_LR, 32);
    if vl > V2_VMAX {
        return 0;
    }
    let m = mpt_sl(bufaddr(v3p_msg), V3P_HMB, i * V3P_MS, V3P_MS);
    let n = 64 - d;
    let hl = n / 2 + 1;
    let o = 3;
    if hl > 1 {
        store8(m + o, 0x80 + hl);
        o = o + 1;
    }
    let kb = d / 2;
    if d % 2 == 1 {
        store8(m + o, 0x30 | (load8(lr + kb) & 15));
        kb = kb + 1;
    } else {
        store8(m + o, 0x20);
    }
    o = o + 1;
    while kb < 32 && o < 40 fuel 32 {
        store8(m + o, load8(lr + kb));
        o = o + 1;
        kb = kb + 1;
    }
    if vl == 1 && load8(lr + 40) < 0x80 {
        store8(m + o, load8(lr + 40));
        o = o + 1;
    } else {
        if vl < 56 {
            store8(m + o, 0x80 + vl);
            o = o + 1;
        } else {
            store8(m + o, 0xb8);
            store8(m + o + 1, vl);
            o = o + 2;
        }
        let q = 0;
        while q < vl && o < 250 fuel 152 {
            store8(m + o, load8(lr + 40 + q));
            o = o + 1;
            q = q + 1;
        }
    }
    if o > 255 || o < 4 {
        return 0;
    }
    let pl = o - 3;
    let s = 2;
    if pl < 56 {
        store8(m + 2, 0xc0 + pl);
    } else {
        store8(m + 1, 0xf8);
        store8(m + 2, pl);
        s = 1;
    }
    return s | ((o - s) << 32);
}

// The references of kept leaves [lo, hi) that have none yet: leaf i hangs
// at depth 1 + its longest common prefix with a neighbour (the kept leaves
// are every leaf under their prefix, and a leaf outside it shares fewer
// nibbles with any of them), its node inline under 32 bytes, else hashed
// with the others at once. 0, or 1 when one cannot be made here (the
// caller answers as before).
fn v3p_crefs(lo: u64, hi: u64) -> u64 {
    let n = v3p_cn;
    if n < 2 || n > V3P_CCAP || hi > n {
        return 1;
    }
    let k = 0;
    let q0 = V3P_CCAP;
    let i = lo;
    while i < hi && i < V3P_CCAP fuel V3P_CCAP {
        if v3p_rok[i] == V3pRef.Out {
            let l = v3p_cp(i);
            let c = 0;
            if i > 0 {
                c = pf_lcpn(v3p_cp(i - 1), l);
            }
            if i + 1 < n {
                let c2 = pf_lcpn(l, v3p_cp(i + 1));
                if c2 > c {
                    c = c2;
                }
            }
            if c >= 63 {
                return 1;
            }
            let e = v3p_leaf_msg(l, c + 1, i);
            let at = e & 0xFFFFFFFF;
            let ln = e >> 32;
            if at > 2 || ln > 253 || ln < 2 {
                return 1;
            }
            let msg = mpt_sl(bufaddr(v3p_msg), V3P_HMB, i * V3P_MS + at, ln);
            let rp = v3p_rp(i);
            if ln < 32 {
                store8(rp, ln);
                rlp_copy_from(rp, V3P_RE, 1, msg, ln, 0, ln);
            } else {
                store8(rp, 33);
                store8(rp + 1, 0xa0);
                if k >= V3P_CCAP {
                    return 1;
                }
                if q0 == V3P_CCAP {
                    q0 = i;
                }
                store64(mpt_sl(bufaddr(v3p_ks), V3P_HKB, 8 * k, 8), msg);
                store64(mpt_sl(bufaddr(v3p_kl), V3P_HKB, 8 * k, 8), ln);
                store64(mpt_sl(bufaddr(v3p_kd), V3P_HKB, 8 * k, 8), rp + 2);
                k = k + 1;
            }
            v3p_rok[i] = V3pRef.In;
        }
        i = i + 1;
    }
    if k > 0 {
        if v3p_khash(k) != 0 {
            return 1;
        }
        if v3p_canary == 6 && q0 < V3P_CCAP {
            // tests: a hashed leaf reference off by a bit
            let rq = v3p_rp(q0);
            pf_w8(rq, V3P_RE, 5, pf_r8(rq, V3P_RE, 5) ^ 1);
        }
    }
    return 0;
}

// The summary of kept leaves [lo, hi) (two or more, every leaf under their
// first d nibbles) at depth d, as store/v2.tl's v2_build makes it from the
// same leaves, with each single leaf's reference from v3p_crefs: 0, or 1
// when the leaves are not such (the caller answers as before).
@rec(66) @span(out, V2_SE) fn v3p_build(r: u64, lo: u64, hi: u64, d: u64, out: u64) -> u64 {
    pf_zero(out, V2_SE);
    if r == 0 || hi <= lo || hi - lo < 2 || hi > v3p_cn {
        return 1;
    }
    let l0 = v3p_cp(lo);
    let lcp = pf_lcpn(l0, v3p_cp(hi - 1));
    if lcp >= 63 || lcp < d {
        return 1;
    }
    let pn = 0;
    let i = lo;
    let c = 0;
    while c < 16 fuel 16 {
        let j = i;
        while j < hi && pf_nib(v3p_cp(j), lcp) == c fuel V3P_CCAP {
            j = j + 1;
        }
        let cr = v2_cr(lcp);
        if j == i {
            store8(cr, 0x80);
            pn = v2_pay_add(lcp, pn, cr, 1);
        } else if wsub(j, i) == 1 {
            let rp = v3p_rp(i);
            let rl = load8(rp);
            if rl > 33 || rl == 0 {
                return 1;
            }
            rlp_copy_from(cr, 33, 0, rp, V3P_RE, 1, rl);
            pn = v2_pay_add(lcp, pn, cr, rl);
        } else {
            let cs = v2_bs(lcp + 1);
            if v3p_build(r - 1, i, j, lcp + 1, cs) != 0 {
                return 1;
            }
            let rl2 = v2_sref(cs, lcp + 1, cr, 0);
            pn = v2_pay_add(lcp, pn, cr, rl2);
        }
        i = j;
        c = c + 1;
    }
    let cr2 = v2_cr(lcp);
    store8(cr2, 0x80);
    pn = v2_pay_add(lcp, pn, cr2, 1);
    v2_branch_hash(lcp, pn, out);
    std_bytes_cp32(mpt_sl(out, V2_SE, 32, 32), l0);
    store8(out + 64, V2Kind.Node);
    store8(out + 65, lcp);
    store8(out + 66, 1);
    pf_w32(out, V2_SE, 68, wsub(hi, lo) & 0xFFFFFFFF);
    return 0;
}

// The leaves under the first d nibbles of key into v2's leaf array 0: their
// count (also v3p_n, remembered for r3p_leaves).
@span(owner, 32, key, 32) fn v3p_read(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    let nc0 = v3p_cread(st, owner, key, d);
    if nc0 != V3P_MISS {
        let nc = v3p_ccopy();
        v3p_n = nc;
        v3p_ok = V3pAns.Fresh;
        v3p_qst = st;
        v3p_qd = d;
        std_bytes_cp32(bufaddr(v3p_qown), owner);
        std_bytes_cp32(bufaddr(v3p_qkey), key);
        return nc;
    }
    let x = V2Idx.Fs;
    if st == 0 {
        x = V2Idx.Fa;
    }
    let dd = d;
    if dd > 15 {
        dd = 15;
    }
    let p = v3p_pre(key, dd);
    let n = v2_read_leaves(x, owner, v2_lo8(p, dd), v2_hi8(p, dd), 0);
    if d > 15 {
        // a deeper prefix: keep only the leaves under it
        let m = 0;
        let i = 0;
        while i < n && i < V2_LRCAP fuel V2_LRCAP {
            let l = v2_lrp(0, i);
            if v3p_same(l, key, d) == 1 {
                if m != i {
                    rlp_copy_from(v2_lrp(0, m), V2_LR, 0, l, V2_LR, 0, V2_LR);
                }
                m = wadd(m, 1);
            }
            i = i + 1;
        }
        n = m;
    }
    v3p_n = n;
    v3p_ok = V3pAns.Fresh;
    v3p_qst = st;
    v3p_qd = d;
    std_bytes_cp32(bufaddr(v3p_qown), owner);
    std_bytes_cp32(bufaddr(v3p_qkey), key);
    v3p_n_lv = wadd(v3p_n_lv, 1);
    return n;
}

// One leaf (v2's leaf record l) as a LEAF answer.
@span(l, V2_LR, out, R3_SB) fn v3p_leaf_out(l: u64, out: u64) -> u64 {
    let vl = pf_r64(l, V2_LR, 32);
    if vl > V2_VMAX || vl > R3_VMAX {
        return v2_halt(V2_HALT + 7);
    }
    std_bytes_cp32(out, l);
    pf_w64(out, R3_SB, 88, vl);
    rlp_copy_from(out, R3_SB, 96, l, V2_LR, 40, vl);
    return R3Sum.Leaf;
}

// A NODE answer: a sample key under the prefix, the branch depth b and the
// branch's hash (its reference is 0xa0 || hash: a branch of two or more
// keccak-keyed leaves is never inline).
@span(sample, 32, h, 32, out, R3_SB) fn v3p_node_out(sample: u64, b: u64, h: u64, out: u64) -> u64 {
    if b >= 64 {
        return v2_halt(V2_HALT + 8);
    }
    std_bytes_cp32(out, sample);
    pf_w64(out, R3_SB, 32, b);
    pf_w64(out, R3_SB, 40, 33);
    pf_w8(out, R3_SB, 48, 0xa0);
    rlp_copy_from(out, R3_SB, 49, h, 32, 0, 32);
    if v3p_canary == 1 {
        pf_w8(out, R3_SB, 49, pf_r8(out, R3_SB, 49) ^ 1);
    }
    return R3Sum.Node;
}

// The answer from the leaves under the prefix.
@span(owner, 32, key, 32, out, R3_SB) fn v3p_from_leaves(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    if (v3p_pmode & 2) == 0 {
        // below a bucket this worker keeps: the answer from its leaves and
        // their references, nothing copied
        let nc = v3p_cread(st, owner, key, d);
        if nc != V3P_MISS {
            v3p_ok = V3pAns.Stale;
            if nc == 0 {
                return R3Sum.Empty;
            }
            if nc == 1 {
                return v3p_leaf_out(v3p_cp(v3p_clo), out);
            }
            if v3p_crefs(v3p_clo, v3p_chi) == 0 {
                let sb = bufaddr(v3p_sum);
                if v3p_build(66, v3p_clo, v3p_chi, d, sb) == 0 {
                    v3p_n_build = wadd(v3p_n_build, 1);
                    return v3p_node_out(mpt_sl(sb, V2_SE, 32, 32), v2_s_lcp(sb), mpt_sl(sb, V2_SE, 0, 32), out);
                }
            }
        }
    }
    let n = v3p_read(st, owner, key, d);
    if n == 0 {
        return R3Sum.Empty;
    }
    if n == 1 {
        return v3p_leaf_out(v2_lrp(0, 0), out);
    }
    if n <= R3_LVCAP && (v3p_pmode & 2) != 0 {
        return R3Sum.Leaves;
    }
    // their branch, built here (r3 keeps one node for them: a stub, or no
    // node at all when it is a lazy child)
    v3p_ok = V3pAns.Stale;
    let s = bufaddr(v3p_sum);
    v2_build(66, 0, 0, n, d, s);
    v3p_n_build = wadd(v3p_n_build, 1);
    if v2_s_kind(s) != V2Kind.Node {
        return v2_halt(V2_HALT + 8);
    }
    return v3p_node_out(mpt_sl(s, V2_SE, 32, 32), v2_s_lcp(s), mpt_sl(s, V2_SE, 0, 32), out);
}

// Under given roots (store/v2_wal.tl v2_given_begin) v2's summaries are the
// pages' state, not the delta layers': every answer then reads the pages
// alone (v2l_off), a state at or after r3's base whose summaries and leaves
// agree. r3 is told every write of the layers above them (at its start:
// node/state_disk3_r3.tl d3s_catchup), so it never asks about a prefix the
// layers changed.
// The NDB root engine's process (store/ndb_r3.tl): every answer empty, the
// store never read (its engine's trie is built from first writes).
machine V3pEmpty {
    Off, On;
    * -> On;
}
var v3p_empty: V3pEmpty;

@total fn r3p_empty_on() -> u64 {
    v3p_empty = V3pEmpty.On;
    return 0;
}

@span(owner, 32, key, 32, out, R3_SB) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    if v3p_empty == V3pEmpty.On {
        return 0;
    }
    let t0 = r3s_now();
    let m0 = v2_pc_miss;
    let off0 = v2l_off;
    if v2g_on == V2gOn.Given && v3p_canary != 3 {
        v2l_off = 1;
    }
    let k = v3p_sum1(st, owner, key, d, out);
    v2l_off = off0;
    v3p_pv_add(t0, m0);
    return k;
}

// ---- read-ahead (store/r3.tl r3_pf_scan) ----
// r3p_pf_open, in a forked worker before its loop: its page batch's buffers
// and this process's io_uring (store/v2_file_batch.tl v2d_batch_open; pread
// when the kernel refuses). r3p_prefetch(h, n): every hint (r3's walk of a
// record's key ended at a stub at depth d, or a slot to load) names the
// pages the reveal will read: the leaves under the key's first max(d, D)
// nibbles (D the trie's bucket depth; a reveal above D reads summaries,
// which are in memory, and its reveals below go down to the bucket), at
// most V3P_PFP pages a hint. Every one not in v2's page cache is read in
// one batch (v2d_read_batch) and put in the cache only when it is the page
// its index entry names (pf_page_ok, its checksum): the reveal's v2_pget
// then hits. Nothing else changes, so an early read cannot change an
// answer. Canary 5 (TL tests): each page put in the cache under the next
// page's tag, unchecked (a stale page served).
const V3P_PFN = 1024;             // pages a batch
const V3P_PFP = 8;                // pages a hint
@span(4194304) var v3p_pfb: u64;  // 0, or V3P_PFN pages (r3p_pf_open's, with the read-ahead on)
var v3p_pfoff: [u8; 8192];        // their file offsets (8 bytes each)
var v3p_pfpid: [u64; 1024];
var v3p_pfcs: [u64; 1024];
var v3p_pfkd: [u64; 1024];
var v3p_n_pfr: u64;               // pages the read-ahead read
var v3p_n_pfx: u64;               // of them not put in the cache (checksum)

// This process's batched reads set up (a forked worker's own ring, made in
// it: rings do not survive a fork; v2d_batch_open is idempotent within a
// process) and its page area: r3p_prefetch reads nothing before it.
@once fn r3p_pf_open() -> u64 {
    if v3p_pfb != 0 {
        return 0;
    }
    v3p_pfb = mmap(4194304);
    v2d_batch_open();
    return 0;
}

// The pages of hint e (owner, key, depth) not in the cache added to the
// batch from m: the new count.
@span(e, 80) fn v3p_pf_hint(e: u64, m: u64) -> u64 {
    let st = pf_r64(e, 80, 0);
    let d = pf_r64(e, 80, 8);
    let owner = mpt_sl(e, 80, 16, 32);
    let key = mpt_sl(e, 80, 48, 32);
    let t = 0;
    if st == 1 {
        t = v2_trie_find(owner);
    }
    let dt = 0;
    if t != V2_NONE {
        dt = v2_tr_d(v2_trp(t));
    }
    let dd = d;
    if dd < dt {
        dd = dt;
    }
    if dd == 0 {
        dd = 1;
    }
    if dd > 15 {
        dd = 15;
    }
    let x = V2Idx.Fs;
    let kind = PageKind.Fs;
    let k1 = v2_k8(owner);
    if st == 0 {
        x = V2Idx.Fa;
        kind = PageKind.Fa;
        k1 = 0;
    }
    let pr = v3p_pre(key, dd);
    let lo8 = v2_lo8(pr, dd);
    let hi8 = v2_hi8(pr, dd);
    let pos = v2x_find(x, k1, lo8);
    if pos == V2X_NONE {
        pos = v2x_next(x, V2X_NONE);
    } else if v2x_k1(v2x_at(x, pos)) != k1 {
        pos = v2x_next(x, pos);
    }
    let got = 0;
    let mm = m;
    while pos != V2X_NONE && got < V3P_PFP && mm < V3P_PFN fuel 8 {
        let ie = v2x_at(x, pos);
        if v2x_k1(ie) != k1 || v2x_k2(ie) > hi8 {
            break;
        }
        let pid = v2x_pid(ie);
        let cs = v2x_cs(ie);
        got = got + 1;
        if pid >= 2 && pid < v2_np && pid <= 4294967295 && cs <= 4294967295 && v2_pc_hit(pid, cs, kind) == V2_NONE {
            let dup = 0;
            let q = 0;
            while q < mm && q < V3P_PFN fuel 1024 {
                if v3p_pfpid[q] == pid {
                    dup = 1;
                    break;
                }
                q = q + 1;
            }
            if dup == 0 {
                v3p_pfpid[mm] = pid;
                v3p_pfcs[mm] = cs;
                v3p_pfkd[mm] = kind;
                mm = mm + 1;
            }
        }
        pos = v2x_next(x, pos);
    }
    return mm;
}

@span(h, 81920) fn r3p_prefetch(h: u64, n: u64) -> u64 {
    if v3p_pfb == 0 || n > 1024 {
        return 0;
    }
    v3p_hold();
    let t0 = r3s_now();
    let off0 = v2l_off;
    if v2g_on == V2gOn.Given {
        v2l_off = 1;
    }
    let m = 0;
    let j = 0;
    while j < n && j < 1024 && m < V3P_PFN fuel 1024 {
        m = v3p_pf_hint(mpt_sl(h, 81920, j * 80, 80), m);
        j = j + 1;
    }
    v2l_off = off0;
    if m == 0 || m > V3P_PFN {
        return 0;
    }
    let i = 0;
    while i < m fuel 1024 {
        let pid0 = v3p_pfpid[i & 1023];
        pf_w64(bufaddr(v3p_pfoff), 8192, (i & 1023) << 3, wmul(pid0, 4096));
        i = i + 1;
    }
    v2d_read_batch(bufaddr(v3p_pfoff), v3p_pfb, 4194304, m);
    i = 0;
    while i < m && i < V3P_PFN fuel 1024 {
        let pg = mpt_sl(v3p_pfb, 4194304, i * 4096, 4096);
        let pid = v3p_pfpid[i];
        if v3p_canary == 5 {
            let i2 = (i + 1) % m;
            v2_pc_fill(v3p_pfpid[i2], v3p_pfcs[i2], pg);
        } else if pf_page_ok(pg, 4096, PageKind(v3p_pfkd[i])) == 1 && pf_r32(pg, 4096, 12) == v3p_pfcs[i] {
            v2_pc_fill(pid, v3p_pfcs[i], pg);
        } else {
            v3p_n_pfx = wadd(v3p_n_pfx, 1);
        }
        i = i + 1;
    }
    v3p_n_pfr = wadd(v3p_n_pfr, m);
    if r3_sh0 != 0 {
        let b = 1024 * (r3_w & 15);
        r3_shw(b + R3_C_PFR, wadd(r3_shr(b + R3_C_PFR), m));
        r3_shw(b + R3_C_PFNS, wadd(r3_shr(b + R3_C_PFNS), wsub(r3s_now(), t0)));
    }
    return m;
}

// One answer's time and page reads added to this worker's provider words
// (store/r3.tl R3_C_PNS, R3_C_PRD, R3_C_PCL; the r3: line's pv=).
fn v3p_pv_add(t0: u64, m0: u64) -> u64 {
    if r3_sh0 == 0 {
        return 0;
    }
    let b = 1024 * (r3_w & 15);
    r3_shw(b + R3_C_PNS, wadd(r3_shr(b + R3_C_PNS), wsub(r3s_now(), t0)));
    r3_shw(b + R3_C_PRD, wadd(r3_shr(b + R3_C_PRD), wsub(v2_pc_miss, m0)));
    r3_shw(b + R3_C_PCL, wadd(r3_shr(b + R3_C_PCL), 1));
    return 0;
}

@span(owner, 32, key, 32, buf, V3P_LVB) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    if v3p_empty == V3pEmpty.On {
        return 0;
    }
    let off0 = v2l_off;
    if v2g_on == V2gOn.Given && v3p_canary != 3 {
        v2l_off = 1;
    }
    let t0 = r3s_now();
    let m0 = v2_pc_miss;
    let n = v3p_leaves1(st, owner, key, d, buf, cap);
    v2l_off = off0;
    v3p_pv_add(t0, m0);
    return n;
}

// v2's bucket depth of a trie (r3's bucket records, store/r3.tl r3_bk_*;
// store/v2_merge.tl v2g_buckets): only under given roots, where v2's
// summaries are the pages' state, r3's base exactly, in a forked worker's
// view (an inline engine reads the node's live view, whose summaries can be
// later than r3's base: no records there).
@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    if v2g_on == V2gOn.Off || r3_inline == 1 || v3p_empty == V3pEmpty.On {
        return 0;
    }
    v3p_hold();
    let t = 0;
    if st == 1 {
        t = v2_trie_find(owner);
        if t == V2_NONE {
            return 0;
        }
    }
    let d = v2_tr_d(v2_trp(t));
    if d > 6 {
        return 0;
    }
    return d;
}

// The leaf count of the level-d bucket of key in that trie at the base.
@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    if v3p_empty == V3pEmpty.On {
        return 0;
    }
    if r3p_depth(st, owner) != d || d == 0 {
        return 0;
    }
    let t = 0;
    if st == 1 {
        t = v2_trie_find(owner);
        if t == V2_NONE {
            return 0;
        }
    }
    let b = bswap(pf_r64(key, 32, 0)) >> (64 - 4 * d);
    return v2_s_cnt(v2_sp(t, d, b));
}

@span(owner, 32, key, 32, out, R3_SB) fn v3p_sum1(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    v3p_hold();
    v3p_ok = V3pAns.Stale;
    if d == 0 || d > 64 {
        return v2_halt(V2_HALT + 8);
    }
    let t = 0;
    if st == 1 {
        t = v2_trie_find(owner);
    }
    let dt = 0;
    if t != V2_NONE {
        dt = v2_tr_d(v2_trp(t));
    }
    if t == V2_NONE || dt == 0 || d > dt || dt > V2_DMAX {
        return v3p_from_leaves(st, owner, key, d, out);
    }
    v3p_n_sum = wadd(v3p_n_sum, 1);
    let s = v2_sp(t, d, v3p_pre(key, d));
    let kind = v2_s_kind(s);
    if kind == V2Kind.Empty {
        return R3Sum.Empty;
    }
    let known = load8(s + 66);
    if kind == V2Kind.Leaf {
        if known != 1 {
            return v3p_from_leaves(st, owner, key, d, out);
        }
        let vp = v2_vp(pf_r64(s, V2_SE, 72));
        let vl = pf_r64(vp, V2_VE, 0);
        if vl > V2_VMAX || vl > R3_VMAX {
            return v2_halt(V2_HALT + 7);
        }
        std_bytes_cp32(out, mpt_sl(s, V2_SE, 32, 32));
        pf_w64(out, R3_SB, 88, vl);
        rlp_copy_from(out, R3_SB, 96, vp, V2_VE, 8, vl);
        return R3Sum.Leaf;
    }
    let lcp = v2_s_lcp(s);
    if lcp < d {
        return v2_halt(V2_HALT + 8);
    }
    if lcp == d {
        // a branch right here: any key under the prefix names it
        return v3p_node_out(key, lcp, mpt_sl(s, V2_SE, 0, 32), out);
    }
    if known != 1 {
        return v3p_from_leaves(st, owner, key, d, out);
    }
    return v3p_node_out(mpt_sl(s, V2_SE, 32, 32), lcp, mpt_sl(s, V2_SE, 0, 32), out);
}

@span(owner, 32, key, 32, buf, V3P_LVB) fn v3p_leaves1(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    v3p_hold();
    let n = v3p_n;
    if v3p_ok == V3pAns.Stale || v3p_qst != st || v3p_qd != d || v2_eq32(bufaddr(v3p_qown), owner) == 0 || v2_eq32(bufaddr(v3p_qkey), key) == 0 {
        n = v3p_read(st, owner, key, d);
    }
    v3p_ok = V3pAns.Stale;
    if n > cap || n > R3_LVCAP {
        return v2_halt(V2_HALT + 11);
    }
    let i = 0;
    while i < n && i < R3_LVCAP fuel 4096 {
        let l = v2_lrp(0, i);
        let vl = pf_r64(l, V2_LR, 32);
        if vl > V2_VMAX || vl > R3_VMAX {
            return v2_halt(V2_HALT + 7);
        }
        let e = i * R3_LE;
        rlp_copy_from(buf, V3P_LVB, e, l, V2_LR, 0, 32);
        pf_w64(buf, V3P_LVB, e + 32, vl);
        rlp_copy_from(buf, V3P_LVB, e + 40, l, V2_LR, 40, vl);
        i = i + 1;
    }
    v3p_n_leaves = wadd(v3p_n_leaves, n);
    return n;
}

// Counters of this process: 0 summaries answered, 1 leaf reads, 2 leaves
// listed, 3 branches built from leaves, 4 buckets kept (v3p_cread), 5
// questions the kept bucket answered.
@total fn v3p_stat(i: u64) -> u64 {
    if i == 0 {
        return v3p_n_sum;
    }
    if i == 1 {
        return v3p_n_lv;
    }
    if i == 2 {
        return v3p_n_leaves;
    }
    if i == 4 {
        return v3p_n_fill;
    }
    if i == 5 {
        return v3p_n_hit;
    }
    return v3p_n_build;
}


// --- r3 over the pages under given roots: the layers streamed ------------------

var v3p_cb: [u8; 136];

// Under given roots r3 (re)starts over the pages alone (the provider reads
// nothing else): the first n layers of this process's view (finalized ones
// first, oldest first) streamed into r3 so its state is the pages' plus
// those layers: per layer its accounts (a wipe as r3_delacct, a put as
// r3_acct of its fields; an account listed for its slots alone sends
// nothing), then its slots by hashed key (zero deletes). Each layer is a
// block's post-state over the one before, so streaming them in order makes
// their state. The records streamed.
fn v3p_catchup(n: u64) -> u64 {
    // r3's producer only (store/r3.tl r3_prod; site 7: this catch-up)
    let p = r3_prod(7);
    let m = 0;
    let l = 0;
    let b = bufaddr(v3p_cb);
    while l < n && l < v2l_count() && l < V2L_LCAP fuel V2L_LCAP {
        let na = v2l_na(l);
        let q = 0;
        while q < na && q < V2_SACAP fuel V2_SACAP {
            let e = v2l_ae(l, q);
            let op = pf_r64(e, V2L_AE, 208);
            let hk = mpt_sl(e, V2L_AE, 0, 32);
            if (op & V2_OP_WIPE) != 0 {
                // a committed destroy: an external owner's store already
                // holds it (r3_delacct_kept: no second wipe of it)
                r3_delacct_kept(p, hk);
                m = wadd(m, 1);
            }
            if (op & V2_OP_PUT) != 0 {
                v2_ar_out(mpt_sl(e, V2L_AE, 0, PF_AR), b);
                r3_acct(p, hk, load64(b), mpt_sl(b, 136, 8, 32), mpt_sl(b, 136, 40, 32), mpt_sl(b, 136, 104, 32));
                m = wadd(m, 1);
            }
            q = q + 1;
        }
        let ns = v2l_ns(l);
        let i = 0;
        while i < ns && i < V2_SSCAP fuel V2_SSCAP {
            let r = v2l_se(l, i);
            r3_slot(p, mpt_sl(r, V2_SSE, 0, 32), mpt_sl(r, V2_SSE, 32, 32), mpt_sl(r, V2_SSE, 64, 32));
            m = wadd(m, 1);
            i = i + 1;
        }
        l = l + 1;
    }
    // an external owner's leaf takes the store's storage root at the next
    // close, whatever the layers did to its account
    r3_xmark();
    return m;
}

// r3's eviction (store/r3.tl r3_evict), in a forked worker: its view moved
// to the store's newest generation (pages alone, as at its fork: under given
// roots every layer is merged before the workers fork), which must be at
// least view, the generation the producer names (one whose pages hold every
// block up to the eviction's close). 0, or 1 when it cannot be: an inline
// engine (it reads the node's live view), no reader slot, or no generation
// that new. Counted (v3p_n_adv).
var v3p_n_adv: u64;

fn r3p_advance(view: u64) -> u64 {
    if r3_inline == 1 || r3_isw == R3Side.Producer || v3p_empty == V3pEmpty.On {
        return 1;
    }
    v3p_hold();
    let w = r3_w;
    if w >= 16 || v3p_slot[w] == 0 || v3p_canary == 2 {
        return 1;
    }
    if v2_gen < view && v2e_advance_gen(v3p_slot[w]) != 0 {
        return 1;
    }
    if v2_gen < view {
        return 1;
    }
    // the leaves of the last answer are of the old view, and so is the
    // kept bucket (v3p_cread): an eviction's reload must read the new view,
    // not the leaves the old one held. Canary 7 keeps the bucket.
    v3p_ok = V3pAns.Stale;
    if v3p_canary != 7 {
        v3p_cv = V3pCache.Stale;
    }
    v3p_n_adv = wadd(v3p_n_adv, 1);
    return 0;
}
unitless r3p_advance.view "the provider's own view token (disk3: a store generation; the test driver: a slot index), not a quantity";

// r3's provider mode (store/r3.tl r3_pmode), in a worker at a point of its
// stream (disk3's TL_D3_R3_PROV=4 or 5: 3 to 0 at a close): v3p_pmode from
// here on. Nothing kept is of another mode: under bit 0 no bucket was kept
// (v3p_cread refuses before it reads), and the bucket it keeps from here on
// is read from the same view the leaves answers were; the last answer's
// leaves and the kept bucket are dropped all the same, so the first
// question after it reads afresh. Counted (v3p_n_mode).
var v3p_n_mode: u64;

fn r3p_mode(m: u64) -> u64 {
    v3p_pmode = m & 3;
    v3p_ok = V3pAns.Stale;
    v3p_cv = V3pCache.Stale;
    v3p_n_mode = wadd(v3p_n_mode, 1);
    return 0;
}
