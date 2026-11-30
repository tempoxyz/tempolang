// xe_src_adm.tl: the block pipeline's ready source over xe admission
// (prefix xsa_), in a STATE_FILES=xe validator whose intake is xe's
// (src-tl/xe/xe_in.tl, TL_XE_SRC=1): src-tl/xe/xe_src.tl's
// interface (xe_src_pop, requeue, retry, drop, fin, rec, raw, ready, live)
// forwards here while xin_src_on() says admission feeds the pipeline
// (scripts/node-devnet/build-validator.sh links this file and xe_src.tl
// with XSV_ADM = 1; elsewhere, and without TL_XE_SRC=1, the v0 feed runs).
//
// A ref is admission's pool slot: its record and raw bytes (at most
// XAD_RAWC) lie in admission's pool slab (xe_mem's region XM_R_RECS,
// shared, mapped before the workers fork), read in place by xe_src_rec and
// xe_src_raw, nothing copied on the way to a block. Admitted refs arrive on the ready ring (u32 refs,
// xin_rqid); xsa_feed, which the pipeline calls before each selection
// (xe_src_v0_feed), finds what admission's step (xsa_pump, from the
// intake step) moved onto the leader's own queue. Requeues and retries stay on that queue (a
// requeue at its head, a retry at its tail; after XSV_TRIES retries the
// ref is dropped). A finalized or dropped ref goes back to admission on
// the fin ring (u32 refs, xin_fqid), which frees its slot, pending cell
// and debit (xe_adm_fin). Admission and the leader run in one process
// today; the two rings are the seam an admission process of its own would
// take, each side writing only its own words of each.
//
// Transactions that reach the consensus process's mempool another way (the
// node input's M file, peers' gossip, today's RPC path for shapes xe does
// not take) are pooled as general records by admission's step (xe_in.tl
// xin_mfeed) and proposed from here too.
//
// With admission in a process of its own (TL_XE_ADM_PROC=1, xe_in.tl) the
// general records are the consensus process's own refs (xin_lown: the top
// XIN_GEN slots): they skip the ready ring (xsa_lpush onto the queue) and are
// freed here when xsa_flush meets them (xin_lfree), while admission's refs
// take both rings as above, each one's sender's balance refreshed for
// admission before it goes back (xin_lref); a sealed block's admitted
// transactions publish their seen values (xsa_sealed), taken back when the
// block's refs return to the queue (xsa_back). xsa_live counts admission's
// refs only then.

const XSA_N = 131072;          // refs: admission's pool slots (XAD_POOL)
const XSA_NM = 131071;
const XSA_OUT = 2;             // popped (in a block being built or sealed)
const XSA_READY = 1;           // on the leader's queue

var xsa_st: [u8; 131072];      // 0 admission's, XSA_READY, XSA_OUT
var xsa_try: [u8; 131072];     // retries so far
var xsa_q: [u64; 131072];      // the leader's queue (a ring of refs)
var xsa_qh: u64;
var xsa_qt: u64;
var xsa_pr: [u64; 131072];     // refs for the fin ring not yet sent (a ring)
var xsa_ph: u64;
var xsa_pt: u64;
var xsa_mp: [u64; 131072];     // a general record's mempool ring position + 1 (xe_in.tl xin_mfeed), 0 none
var xsa_n_in: u64;             // refs taken from the ready ring, sent back
var xsa_n_out: u64;
var xsa_n_lin: u64;            // the consensus process's own refs queued, freed (TL_XE_ADM_PROC=1)
var xsa_n_lout: u64;
var xsa_tb: [u64; 131072];     // a flush's refs for the fin rings (u32 ref | shard << 32), in queue order
var xsa_rr: u64;               // the ready ring the next step drains first (round robin over the shards)

// A held ref onto the queue's tail (XSA_READY).
@insns(31)
fn xsa_push(r: u64) -> u64 {
    if r >= XSA_N || wsub(xsa_qt, xsa_qh) >= XSA_N {
        return 0;
    }
    xsa_q[xsa_qt & XSA_NM] = r;
    xsa_qt = wadd(xsa_qt, 1);
    xsa_st[r] = XSA_READY;
    return 1;
}

// The pending refs sent back, each on the fin ring of the admission shard
// whose pool slots hold it (xe_in.tl xin_rsh; one shard: all on its ring),
// in queue order on each.
fn xsa_flush() -> u64 {
    let ph = xsa_ph;
    let n = wsub(xsa_pt, ph);
    if n == 0 || n > XSA_N {
        return 0;
    }
    // admission in its own process (xe_in.tl, TL_XE_ADM_PROC=1): the
    // consensus process's own general refs freed here, not sent; each of
    // admission's refs' senders read again first, so admission frees a
    // pending debit only once its balance cell shows the block (xin_lref)
    let k = 0;
    let i = 0;
    while i < n && i < XSA_N fuel XSA_N {
        let r = xsa_pr[wadd(ph, i) & XSA_NM];
        i = i + 1;
        if xin_lown(r) == 1 {
            xin_lfree(r);
            xsa_n_lout = wadd(xsa_n_lout, 1);
        } else {
            xin_lref(r);
            xsa_tb[k & XSA_NM] = (r & 4294967295) | (xin_rsh(r) << 32);
            k = wadd(k, 1);
        }
    }
    xsa_ph = wadd(ph, n);
    let t = 0;
    let ns = xin_nshard();
    let s = 0;
    while s < ns && s < 8 fuel 8 {
        t = wadd(t, xsa_flush1(s, k));
        s = s + 1;
    }
    xsa_n_out = wadd(xsa_n_out, t);
    return t;
}

// Shard s's refs of the k in xsa_tb onto its fin ring, then a wake if it
// sleeps. A ref its ring has no room for goes back on the pending queue
// (never: a ring holds every ref of the pool). How many were sent.
fn xsa_flush1(s: u64, k: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < k && i < XSA_N fuel XSA_N {
        if (xsa_tb[i] >> 32) == s {
            c = wadd(c, 1);
        }
        i = i + 1;
    }
    if c == 0 {
        return 0;
    }
    let p = xq_prod(xin_fqid(s), 7);
    let f = xq_reserve(p, c);
    if f == 0 {
        xsa_back_all(s, k, 0);
        return 0;
    }
    let m = xq_free_n(f);
    let j = 0;
    i = 0;
    while i < k && j < m && i < XSA_N fuel XSA_N {
        let w = xsa_tb[i];
        if (w >> 32) == s {
            xe_st32(xq_slot(p, f, j, 4), w & 4294967295);
            j = wadd(j, 1);
        }
        i = i + 1;
    }
    xq_pub(p, f, j);
    if j < c {
        xsa_back_all(s, k, i);
    }
    if j > 0 {
        xin_kick(s, XIN_W_LEAD);    // the shard's process, if it sleeps
    }
    return j;
}

// A popped ref back to admission (finalized or dropped).
@insns(37)
fn xsa_give(r: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != XSA_OUT {
        return 0;
    }
    if wsub(xsa_pt, xsa_ph) >= XSA_N {
        return 0;                   // never: at most XSA_N refs exist
    }
    xsa_st[r] = 0;
    xsa_try[r] = 0;
    xsa_mp[r] = 0;
    xsa_pr[xsa_pt & XSA_NM] = r;
    xsa_pt = wadd(xsa_pt, 1);
    return 1;
}

// One of the consensus process's own general refs onto the queue
// (xe_in.tl xin_lready, TL_XE_ADM_PROC=1).
fn xsa_lpush(r: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != 0 {
        return 0;
    }
    if xsa_push(r) == 1 {
        xsa_n_lin = wadd(xsa_n_lin, 1);
        return 1;
    }
    return 0;
}

// A ref going back to the queue (xe_src.tl xe_src_requeue): with
// admission in its own process, its seen value taken back (xe_in.tl
// xin_lback; its block was not finalized).
fn xsa_back(r: u64) -> u64 {
    return xin_lback(r);
}

// A sealed block's refs (xe_src.tl xe_src_sealed, from xe_pipe.tl
// xe_fin_keep): admission's own process reads their seen values
// (xe_in.tl xin_lsealed).
@span(refs, n * 4) fn xsa_sealed(refs: u64, n: u64) -> u64 {
    return xin_lsealed(refs, n);
}

// Admission's step (xe_in.tl xin_drain, from node/val_glue.tl node_intake):
// the pending fin refs sent, the ready ring's refs onto the queue. The
// refs taken. The pipeline's own calls (xe_src_*, under the voter's
// handlers, which allocate nothing) never touch the rings.
fn xsa_pump() -> u64 {
    if xin_src_on() == 0 {
        return 0;
    }
    xsa_flush();
    // every shard's ready ring, the first one in turn
    let k = xin_nshard();
    if k == 0 {
        return 0;
    }
    let t = 0;
    let i = 0;
    while i < k && i < 8 fuel 8 {
        t = wadd(t, xsa_pump1(wadd(xsa_rr, i) % k));
        i = i + 1;
    }
    xsa_rr = wadd(xsa_rr, 1);
    return t;
}

// Shard s's refs of the k in xsa_tb from i on back on the pending queue
// (its fin ring had no room for them).
fn xsa_back_all(s: u64, k: u64, i0: u64) -> u64 {
    let i = i0;
    while i < k && i < XSA_N fuel XSA_N {
        let w = xsa_tb[i];
        if (w >> 32) == s && wsub(xsa_pt, xsa_ph) < XSA_N {
            xsa_pr[xsa_pt & XSA_NM] = w & 4294967295;
            xsa_pt = wadd(xsa_pt, 1);
        }
        i = i + 1;
    }
    return 0;
}

// Shard s's ready ring's refs onto the queue.
fn xsa_pump1(s: u64) -> u64 {
    let c = xq_cons(xin_rqid(s), 8);
    let f = xq_peek(c, XSA_N);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let i = 0;
    while i < n && i < XSA_N fuel XSA_N {
        let r = xe_ld32(xq_at(c, f, i, 4)) & XSA_NM;
        if xsa_st[r] == 0 {
            xsa_push(r);
        }
        i = i + 1;
    }
    xq_rel(c, f, n);
    xsa_n_in = wadd(xsa_n_in, n);
    return n;
}

// Before each selection (xe_src_v0_feed): what admission's last step
// queued is there already; the refs waiting.
@insns(15)
@total fn xsa_feed() -> u64 {
    return wsub(xsa_qt, xsa_qh);
}

@span(out, max * 4) fn xsa_pop(max: u64, out: u64) -> u64 {
    let n = 0;
    let c = 0;
    while c < XSA_N && n < max && xsa_qh != xsa_qt fuel XSA_N {
        c = c + 1;
        let r = xsa_q[xsa_qh & XSA_NM];
        xsa_qh = wadd(xsa_qh, 1);
        if r < XSA_N && xsa_st[r] == XSA_READY {
            xsa_st[r] = XSA_OUT;
            xe_st32(out + n * 4, r);
            n = n + 1;
        }
    }
    return n;
}

@insns(33)
fn xsa_requeue(r: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != XSA_OUT || wsub(xsa_qt, xsa_qh) >= XSA_N {
        return 0;
    }
    xsa_qh = wsub(xsa_qh, 1);
    xsa_q[xsa_qh & XSA_NM] = r;
    xsa_st[r] = XSA_READY;
    return 1;
}

fn xsa_drop(r: u64) -> u64 {
    xsa_unpool(r);
    return xsa_give(r);
}

// A general record xin_mfeed took from the mempool at ring position q.
@insns(21)
@total fn xsa_note(r: u64, q: u64) -> u64 {
    if r < XSA_N {
        xsa_mp[r] = wadd(q, 1);
    }
    return 0;
}

// A dropped general record's mempool entry, when its slot still holds it,
// dropped from the mempool too (it failed in XSV_TRIES of xe's blocks), as
// xe_src.tl's xsv_v0_unpool does.
fn xsa_unpool(r: u64) -> u64 {
    if r >= XSA_N || xsa_mp[r] == 0 {
        return 0;
    }
    let s = mp_slot(wsub(xsa_mp[r], 1));
    let x = xe_src_rec(r);
    if mp_st[s] != MP_FREE && mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 1 {
        mp_drop(s);
    }
    return 0;
}

// 1 queued again (tail), 0 dropped.
fn xsa_retry(r: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != XSA_OUT {
        return 0;
    }
    let t = xsa_try[r] + 1;
    if t >= XSV_TRIES {
        xsa_drop(r);
        return 0;
    }
    xsa_try[r] = t;
    return xsa_push(r);
}

@insns(26 + 82 * n)
@span(refs, n * 4) fn xsa_fin(refs: u64, n: u64) -> u64 {
    let i = 0;
    let k = 0;
    while i < n fuel XSA_N {
        k = wadd(k, xsa_give(xe_ld32(refs + i * 4)));
        i = i + 1;
    }
    return k;
}

// Refs on the queue, and those still on the ready rings.
@insns(585)
@total fn xsa_ready() -> u64 {
    let t = wsub(xsa_qt, xsa_qh);
    let k = xin_nshard();
    let s = 0;
    while s < k && s < 8 fuel 8 {
        let q = xin_rqid(s);
        t = wadd(t, wsub(xq_stat(q, 6), xq_stat(q, 7)));
        s = s + 1;
    }
    return t;
}

// Refs not back with admission: every ref it published, less those sent
// back on the fin rings.
@insns(384)
@total fn xsa_live() -> u64 {
    let t = 0;
    let k = xin_nshard();
    let s = 0;
    while s < k && s < 8 fuel 8 {
        t = wadd(t, xq_stat(xin_rqid(s), 6));
        s = s + 1;
    }
    return wsub(t, xsa_n_out);
}
