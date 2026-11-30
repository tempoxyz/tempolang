// xe_src.tl: the block pipeline's ready source (docs/engine/xe_intake.md
// section 2.2, stage 3): the decoded records (XR, xe_rec.tl) of the
// transactions waiting for a block, in a pool slab of XSV_N records, each
// record's raw EIP-2718 bytes in a fixed XSV_RAWC-byte cell of a parallel
// arena (raw = raw base + XSV_RAWC * ref), and a ready queue of refs into
// them in arrival order. The leader (xe_pipe.tl) selects by popping refs;
// it never reads the mempool.
//
// The interface the leader uses, which admission (src-tl/xe/xe_adm.tl, the
// ADMIT lane) implements in place of the v0 feed below (a ref list is u32
// little-endian, 4 bytes a ref: xe_ld32 / xe_st32):
//   xe_src_pop(max, out)     up to max refs from the queue's head into out: n
//   xe_src_requeue(ref)      a popped ref back to the queue's head (a tx
//                            the kernel deferred, or the deadline cut)
//   xe_src_retry(ref)        a popped ref back to the queue's tail (a tx
//                            that failed this block and may run in a later
//                            one); after XSV_TRIES of them it is dropped
//   xe_src_drop(ref)         a popped ref freed without inclusion
//   xe_src_fin(refs, n)      the refs of a finalized block freed: O(n),
//                            nothing hashed or decoded
//   xe_src_rec(ref)          its record (XR_SZ bytes)
//   xe_src_raw(ref, n)       its raw bytes (n <= XSV_RAWC)
// A ref is FREE, READY (in the queue) or OUT (popped: in a block being
// built, or in a sealed block waiting for its finalization).
//
// The v0 feed (xe_src_v0_*, temporary): the consensus process's mempool
// (node/mempool.tl, filled by node/spv.tl's spv_take from the mempool
// process's ready ring) is read from a cursor over its ring positions at
// each proposal: each new entry's hash (mp_add's), its sender when the
// node has it already (xsv_v0_sender: the idle classification's, the sender
// cache's, a recovery worker's), its gas limit
// (one RLP walk) and its bytes are copied into a record and its ref
// queued. The entry stays in the mempool, which the finalization of the
// block that includes it empties by the hashes the seal kept (xe_pipe.tl
// xe_seal_keep); a dropped one leaves it too. A transaction over XSV_RAWC
// bytes is left to the mempool (xsv_n_big): the v0 cells hold the transfer
// shape.

// 1 in a STATE_FILES=xe validator (scripts/node-devnet/build-validator.sh
// links a copy of this file with it set, after src-tl/xe/xe_src_adm.tl):
// while xe's intake feeds the pipeline (xin_src_on, src-tl/xe/xe_in.tl)
// every xe_src_* below forwards to xe_src_adm.tl's xsa_* (admission's pool
// and ready ring), so the v0 feed never runs; 0 elsewhere (the offline
// builder), where the branches compile to nothing.
const XSV_ADM = 0;
const XSV_N = 131072;                // refs (a power of two): the mempool's MP_N
const XSV_RAWC = 512;                // raw bytes a cell
const XSV_SLAB = 33554432;           // XSV_N * XR_SZ
const XSV_RAWB = 67108864;           // XSV_N * XSV_RAWC
const XSV_TRIES = 3;                 // retries before a failing tx is dropped
const XSV_FREE = 0;
const XSV_READY = 1;
const XSV_OUT = 2;
const XSV_NONE = 18446744073709551615;

var xsv_ready_once: u64;
var xsv_slab: u64;                   // XSV_SLAB bytes: the records
var xsv_rawa: u64;                   // XSV_RAWB bytes: the raw cells
var xsv_st: [u64; XSV_N];             // XSV_FREE / XSV_READY / XSV_OUT
var xsv_try: [u64; XSV_N];            // retries so far
var xsv_free: [u64; XSV_N];           // the free refs (a stack)
var xsv_nfree: u64;
var xsv_q: [u64; XSV_N];              // the ready queue (a ring of refs)
var xsv_qh: u64;                     // its head and tail positions (mod XSV_N)
var xsv_qt: u64;
var xsv_n_in: u64;                   // refs queued by the feed
var xsv_n_fin: u64;                  // freed by finalization
var xsv_n_drop: u64;                 // dropped (failed XSV_TRIES blocks)
var xsv_n_big: u64;                  // v0: left to the mempool (over XSV_RAWC bytes)
var xsv_n_full: u64;                 // v0: feeds that stopped with no free ref
var xsv_n_snd: u64;                  // v0: senders the feed found

@once fn xsv_init() -> u64 {
    if xsv_ready_once == 1 {
        return 0;
    }
    xsv_ready_once = 1;
    if xe_getenv(bufaddr(xe_k1), 6) == 4 {
        // TL_XE=4: shared, so the sealer process forked later (src-tl/xe/xe_x4.tl)
        // reads the records and raw bytes the feed writes after its fork
        xsv_slab = xo_map(XSV_SLAB, 0);
        xsv_rawa = xo_map(XSV_RAWB, 0);
    } else {
        xsv_slab = nd_mmap(XSV_SLAB);
        xsv_rawa = nd_mmap(XSV_RAWB);
    }
    nd_pool_note(xsv_rawa, XSV_RAWB, ND_P_XSV_RAWA);
    let i = 0;
    while i < XSV_N fuel XSV_N {
        xsv_free[i] = XSV_N - 1 - i;
        i = i + 1;
    }
    xsv_nfree = XSV_N;
    return 0;
}

// A u32 of a ref list (little-endian).
@span(p, 4) fn xe_ld32(p: u64) -> u64 {
    return load8(p) | (load8(p + 1) << 8) | (load8(p + 2) << 16) | (load8(p + 3) << 24);
}

@span(p, 4) fn xe_st32(p: u64, v: u64) -> u64 {
    store8(p, v & 255);
    store8(p + 1, (v >> 8) & 255);
    store8(p + 2, (v >> 16) & 255);
    store8(p + 3, (v >> 24) & 255);
    return 0;
}

// Ref r's record.
@span(return, XR_SZ) fn xe_src_rec(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            // admission's pool slab (xe_adm.tl xad_rec's layout)
            return mem_sl(xm_at(XM_R_RECS, XAD_MEMB), XAD_MEMB, XR_SZ * (r & XAD_PMK), XR_SZ);
        }
    }
    if xsv_slab == 0 || r >= XSV_N {
        exit(70);
    }
    return xsv_slab + r * XR_SZ;
}

// Ref r's raw cell, its first n bytes.
@span(return, n) fn xe_src_raw(r: u64, n: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            // admission's raw cells (xe_adm.tl xad_raw's layout)
            if n > XAD_RAWC {
                exit(70);
            }
            return mem_sl(xm_at(XM_R_RECS, XAD_MEMB), XAD_MEMB, XAD_SLABB + XAD_RAWC * (r & XAD_PMK), n);
        }
    }
    if xsv_rawa == 0 || r >= XSV_N || n > XSV_RAWC {
        exit(70);
    }
    return xsv_rawa + r * XSV_RAWC;
}

// Refs in the ready queue.
@total fn xe_src_ready() -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_ready();
        }
    }
    return wsub(xsv_qt, xsv_qh);
}

// Refs not free (queued, or out in blocks).
@total fn xe_src_live() -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_live();
        }
    }
    if xsv_nfree > XSV_N {
        return 0;
    }
    return XSV_N - xsv_nfree;
}

// A free ref (XSV_OUT), or XSV_NONE when none is.
fn xsv_alloc() -> u64 {
    let n = xsv_nfree;
    if n == 0 || n > XSV_N {
        return XSV_NONE;
    }
    let r = xsv_free[n - 1];
    if r >= XSV_N {
        rt_fatal(70);
        return XSV_NONE;
    }
    xsv_nfree = n - 1;
    xsv_st[r] = XSV_OUT;
    xsv_try[r] = 0;
    return r;
}

fn xsv_release(r: u64) -> u64 {
    if r >= XSV_N || xsv_st[r] != XSV_OUT {
        return 0;
    }
    let n = xsv_nfree;
    if n >= XSV_N {
        rt_fatal(70);
        return 0;
    }
    xsv_st[r] = XSV_FREE;
    xsv_free[n] = r;
    xsv_nfree = n + 1;
    return 1;
}

// An OUT ref onto the queue's tail.
fn xsv_push(r: u64) -> u64 {
    if r >= XSV_N || xsv_st[r] != XSV_OUT || wsub(xsv_qt, xsv_qh) >= XSV_N {
        return 0;
    }
    xsv_q[xsv_qt & (XSV_N - 1)] = r;
    xsv_qt = wadd(xsv_qt, 1);
    xsv_st[r] = XSV_READY;
    return 1;
}

@span(out, max * 4) fn xe_src_pop(max: u64, out: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_pop(max, out);
        }
    }
    let n = 0;
    let c = 0;
    while c < XSV_N && n < max && xsv_qh != xsv_qt fuel XSV_N {
        c = c + 1;
        let r = xsv_q[xsv_qh & (XSV_N - 1)];
        xsv_qh = wadd(xsv_qh, 1);
        if r < XSV_N && xsv_st[r] == XSV_READY {
            xsv_st[r] = XSV_OUT;
            xe_st32(out + n * 4, r);
            n = n + 1;
        }
    }
    return n;
}

fn xe_src_requeue(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            xsa_back(r);
            return xsa_requeue(r);
        }
    }
    if r >= XSV_N || xsv_st[r] != XSV_OUT || wsub(xsv_qt, xsv_qh) >= XSV_N {
        return 0;
    }
    xsv_qh = wsub(xsv_qh, 1);
    xsv_q[xsv_qh & (XSV_N - 1)] = r;
    xsv_st[r] = XSV_READY;
    return 1;
}

fn xe_src_drop(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_drop(r);
        }
    }
    if r >= XSV_N || xsv_st[r] != XSV_OUT {
        return 0;
    }
    xsv_n_drop = wadd(xsv_n_drop, 1);
    xsv_v0_unpool(r);
    return xsv_release(r);
}

// 1 queued again (tail), 0 dropped.
fn xe_src_retry(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_retry(r);
        }
    }
    if r >= XSV_N || xsv_st[r] != XSV_OUT {
        return 0;
    }
    let t = wadd(xsv_try[r], 1);
    xsv_try[r] = t;
    if t >= XSV_TRIES {
        xe_src_drop(r);
        return 0;
    }
    return xsv_push(r);
}

// A sealed block's refs (xe_pipe.tl xe_fin_keep): with xe's intake,
// admission learns its transactions' seen values (xe_src_adm.tl
// xsa_sealed); nothing in the v0 feed.
@span(refs, n * 4) fn xe_src_sealed(refs: u64, n: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_sealed(refs, n);
        }
    }
    return 0;
}

@span(refs, n * 4) fn xe_src_fin(refs: u64, n: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_fin(refs, n);
        }
    }
    let i = 0;
    let k = 0;
    while i < n fuel XSV_N {
        k = wadd(k, xsv_release(xe_ld32(refs + i * 4)));
        i = i + 1;
    }
    xsv_n_fin = wadd(xsv_n_fin, k);
    return k;
}

// ---- the v0 feed (temporary: admission replaces it) ----

var xsv_v0_q: u64;                   // the mempool ring position fed up to

// The RLP item at p (n bytes there): 1 with its header and payload lengths
// in xsv_v0_hl and xsv_v0_pl when it lies inside the n bytes, else 0.
var xsv_v0_hl: u64;
var xsv_v0_pl: u64;
@span(p, n) fn xsv_v0_item(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let b = load8(p);
    let h = 1;
    let l = 0;
    if b < 0x80 {
        h = 0;
        l = 1;
    } else if b < 0xb8 {
        l = b - 0x80;
    } else if b < 0xc0 || b >= 0xf8 {
        let k = b - 0xb7;
        if b >= 0xf8 {
            k = b - 0xf7;
        }
        if k > 8 || k >= n {
            return 0;
        }
        let i = 1;
        while i <= k && i < n fuel 8 {
            l = (l << 8) | load8(p + i);
            i = i + 1;
        }
        h = k + 1;
    } else {
        l = b - 0xc0;
    }
    if h > n || l > n - h {
        return 0;
    }
    xsv_v0_hl = h;
    xsv_v0_pl = l;
    return 1;
}

// The gas limit of the n raw bytes at p (a legacy transaction's RLP list,
// or a typed one's type byte and list), XSV_GAS_UNKNOWN when it does not
// read: field 2 of a legacy transaction, 3 of a 0x01 or a Tempo 0x76, 4 of
// a 0x02, 0x03 or 0x04.
const XSV_GAS_UNKNOWN = 30000000;
@span(p, n) fn xsv_v0_gas(p: u64, n: u64) -> u64 {
    if n < 2 {
        return XSV_GAS_UNKNOWN;
    }
    let t = load8(p);
    let o = 0;
    let f = 2;
    if t < 0xc0 {
        o = 1;
        if t == 0x01 || t == 0x76 {
            f = 3;
        } else if t == 0x02 || t == 0x03 || t == 0x04 {
            f = 4;
        } else {
            return XSV_GAS_UNKNOWN;
        }
    }
    if xsv_v0_item(p + o, n - o) == 0 || load8(p + o) < 0xc0 {
        return XSV_GAS_UNKNOWN;
    }
    o = o + xsv_v0_hl;
    let i = 0;
    while i < f fuel 4 {
        if o >= n || xsv_v0_item(p + o, n - o) == 0 {
            return XSV_GAS_UNKNOWN;
        }
        o = o + xsv_v0_hl + xsv_v0_pl;
        i = i + 1;
    }
    if o >= n || xsv_v0_item(p + o, n - o) == 0 {
        return XSV_GAS_UNKNOWN;
    }
    let h = xsv_v0_hl;
    let l = xsv_v0_pl;
    if l > 8 || load8(p + o) >= 0xc0 {
        return XSV_GAS_UNKNOWN;
    }
    if h == 0 {
        return load8(p + o);
    }
    let m = n - o;
    if h > m || l > m - h {
        return XSV_GAS_UNKNOWN;
    }
    let q = o + h;
    let v = 0;
    let j = 0;
    while j < l && q < n fuel 8 {
        v = (v << 8) | load8(p + q);
        q = q + 1;
        j = j + 1;
    }
    return v;
}

// Mempool slot s's sender (its hash h32) into the record at r: 1, else 0
// (the execution recovers it). In order: the idle classification's
// (node/propose.tl pr_classify: pr_hs, pr_from, for the entry the slot
// holds now), the sender cache's (mempool.tl sc_*: spv_take puts the
// mempool process's there), a recovery worker's (propose.tl rcw_*).
var xsv_v0_w: [u8; 32];
@span(h32, 32, r, XR_SZ) fn xsv_v0_sender(h32: u64, r: u64, s: u64) -> u64 {
    if s >= MP_N {
        return 0;
    }
    if pr_hs[s] == 1 && mp_st[s] == MP_OK && pr_from != 0 {
        mem_copy(r + XR_SENDER, wadd(pr_from, s * 32), 20);
        return 1;
    }
    if sc_enabled() == 1 {
        let e = sc_slot(h32);
        if mem_eq(e, h32, 32) == 1 {
            mem_copy(r + XR_SENDER, e + 32, 20);
            return 1;
        }
    }
    if rcw_state(s) == 1 && rcw_res != 0 {
        // the job's status (u64) and sender at rcw_res + 24 and + 32
        mem_copy(bufaddr(xsv_v0_w), wadd(rcw_res, 24), 28);
        if load64(bufaddr(xsv_v0_w)) == IF_OK {
            mem_copy(r + XR_SENDER, bufaddr(xsv_v0_w) + 8, 20);
            return 1;
        }
    }
    return 0;
}

// The replay hash and seen key of record x (fed from the mempool by the v0
// feed: XR_POS its ring position) from the recovery worker's job of that
// entry (node/propose.tl rcw_cls: an expiring nonce's replay hash at
// RCW_A_H, its seen slot keccak256(replay || HD_SEEN) at RCW_A_XS), when
// the job classified exactly this transaction (its hash and sender) under
// fork hf: 1 copied into XR_REPLAY and XR_SEEN, else 0 (x3_prep hashes
// them itself).
var xsv_n_rs: u64;           // records whose replay hash and seen key came from a job
@span(x, XR_SZ) fn xsv_v0_rs(x: u64, hf: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return 0;
        }
    }
    let q = load64(x + XR_POS);
    if q < mp_head || q >= mp_tail {
        return 0;
    }
    let s = mp_slot(q);
    if rcw_state(s) != 1 || rcw_res == 0 {
        return 0;
    }
    let j = rcw_job(rcw_rp);
    if load64(j + RCW_C_HF) != wadd(hf, 1) || load64(j + RCW_A_ON) != 1 || load64(j + 168) != PR_N_EXP {
        return 0;
    }
    if mem_eq(j + 96, x + XR_HASH, 32) == 0 || mem_eq(j + 32, x + XR_SENDER, 20) == 0 {
        return 0;
    }
    mem_copy(x + XR_REPLAY, j + RCW_A_H, 32);
    mem_copy(x + XR_SEEN, j + RCW_A_XS, 32);
    xsv_n_rs = wadd(xsv_n_rs, 1);
    return 1;
}

// Mempool slot s (ring position q) into a new ref: 1 queued, 0 not taken
// (over XSV_RAWC bytes), 2 no free ref.
fn xsv_v0_take(q: u64, s: u64) -> u64 {
    let n = mp_len[s & (MP_N - 1)];
    if n == 0 || n > XSV_RAWC {
        xsv_n_big = wadd(xsv_n_big, 1);
        return 0;
    }
    let r = xsv_alloc();
    if r == XSV_NONE {
        return 2;
    }
    let x = xe_src_rec(r);
    let i = 0;
    while i < 32 fuel 32 {
        store64(x + i * 8, 0);
        i = i + 1;
    }
    let raw = xe_src_raw(r, n);
    mem_copy(raw, mp_raw_of(s, n), n);
    let h = mp_hash_of(s);
    mem_copy(x + XR_HASH, h, 32);
    xr_set_len(x, n, 0);
    store64(x + XR_GAS, xsv_v0_gas(raw, n));
    store64(x + XR_POS, q);
    store64(x + XR_RAW, (r & (XSV_N - 1)) * XSV_RAWC);
    let f = 0;
    if xsv_v0_sender(h, x, s & (MP_N - 1)) == 1 {
        f = XR_F_SENDER;
        xsv_n_snd = wadd(xsv_n_snd, 1);
    }
    xr_set_colf(x, XR_NOCOL, XR_NOCOL, f);
    xr_set_idx(x, XR_NOIDX, XR_NOIDX);
    xsv_push(r);
    xsv_n_in = wadd(xsv_n_in, 1);
    return 1;
}

// The mempool's arrivals since the last feed into the queue, for at most
// max_us (0: no limit): the entries taken.
fn xe_src_v0_feed(max_us: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_feed();
        }
    }
    xsv_init();
    let q = xsv_v0_q;
    if q < mp_head {
        q = mp_head;
    }
    let t0 = imp_now_us();
    let k = 0;
    let c = 0;
    while c < MP_N && q < mp_tail fuel MP_N {
        c = c + 1;
        let s = mp_slot(q);
        if mp_st[s] != MP_FREE {
            let t = xsv_v0_take(q, s);
            if t == 2 {
                xsv_n_full = wadd(xsv_n_full, 1);
                break;
            }
            k = wadd(k, t);
        }
        q = q + 1;
        if (k & 255) == 255 && max_us > 0 && imp_now_us() >= wadd(t0, max_us) {
            break;
        }
    }
    xsv_v0_q = q;
    return k;
}

// TL_XE_MULTI=1 (xe_pipe.tl xe_sel_take): popped ref r against the
// consensus process's mempool entry it was taken from (the v0 feed's
// XR_POS, admission's general records' xsa_mp): 1 when the entry left the
// mempool (a finalized block included it, mempool.tl mp_include, or the
// mempool dropped it: the slot free or another transaction's), 2 when an
// unfinalized ancestor of the parent holds it (node/pr_held.tl mh_held,
// the selection's walk), else 0; 0 for a record with no entry (admission's
// hot records, which no other validator is given).
fn xe_src_gone(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let q = load64(x + XR_POS);
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            let m = xsa_mpos(r);
            if m == 0 {
                return 0;
            }
            q = m - 1;
        }
    }
    let s = mp_slot(q);
    if mp_st[s] == MP_FREE || mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 0 {
        return 1;
    }
    mh_enabled();
    if mh_held(s) == 1 {
        return 2;
    }
    return 0;
}

// A dropped ref's mempool entry, when its slot still holds it, dropped
// from the mempool too (it failed in XSV_TRIES of xe's blocks).
fn xsv_v0_unpool(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let s = mp_slot(load64(x + XR_POS));
    if mp_st[s] != MP_FREE && mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 1 {
        mp_drop(s);
    }
    return 0;
}
