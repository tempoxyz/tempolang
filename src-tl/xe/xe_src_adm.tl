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
// xe_src_raw, nothing copied on the way to a block; a general record's
// bytes over XAD_RAWC lie in the cell of xe_src.tl's big store its raw_ref
// names (xe_in.tl xin_mfeed). Admitted refs arrive on the ready ring (u32 refs,
// xin_rqid, one per admission shard); xsa_feed, which the pipeline calls before each selection
// (xe_src_v0_feed), finds what admission's step (xsa_pump, from the
// intake step) moved onto the leader's own queue. Requeues and retries stay on that queue (a
// requeue at its head, a retry at its tail; after XSV_TRIES retries the
// ref is dropped). A finalized or dropped ref goes back to admission on
// the fin ring of the shard that holds it (u32 refs, xin_fqid, xin_rsh), which frees its slot, pending cell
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
// admission before it goes back (xin_lref). A finalized ref goes back with
// XIN_FINC set in its fin ring word (a dropped one without): admission's
// process then puts its transaction's seen value in its own seen table as
// it frees the ref (xe_in.tl xin_fins), so the leader writes no seen value
// and takes none back. xsa_live counts admission's refs only then.

@deterministic;

const XSA_N = XAD_PMAX;        // refs: admission's pool slots, at most (xe_adm_cap() of them in use)
const XSA_NM = XAD_PMK;
const XSA_OUT = 2;             // popped (in a block being built or sealed)
const XSA_READY = 1;           // on the leader's queue

var xsa_st: [u8; XSA_N];       // 0 admission's, XSA_READY, XSA_OUT
var xsa_try: [u8; XSA_N];      // retries so far
var xsa_q: [u64; XSA_N];       // the leader's queue (a ring of refs, xe_adm_qmk() its mask)
var xsa_qh: u64;
var xsa_qt: u64;
var xsa_pr: [u64; XSA_N];      // fin ring words not yet sent (a ring, xe_adm_qmk() its mask): a ref, | XIN_FINC when finalized
var xsa_ph: u64;
var xsa_pt: u64;
var xsa_mp: [u64; XSA_N];      // a general record's mempool ring position + 1 (xe_in.tl xin_mfeed), 0 none
var xsa_n_in: u64;             // refs taken from the ready ring, sent back
var xsa_n_out: u64;
var xsa_n_lin: u64;            // the consensus process's own refs queued, freed (TL_XE_ADM_PROC=1)
var xsa_n_lout: u64;
var xsa_tb: [u64; XSA_N];      // a flush's fin ring words (u32: ref | XIN_FINC) | shard << 32, in queue order
var xsa_rr: u64;               // the ready ring the next step drains first (round robin over the shards)
var xsa_held: u64;             // 1: a proposal's step left the flush to the next (xe_in.tl xin_pdefer)
var xsa_n_held: u64;           // flushes a proposal's step left

// A held ref onto the queue's tail (XSA_READY).
@insns(31)
fn xsa_push(r: u64) -> u64 {
    if r >= XSA_N || wsub(xsa_qt, xsa_qh) > xad_qmk {
        return 0;
    }
    xsa_q[xsa_qt & xad_qmk & XSA_NM] = r;
    xsa_qt = wadd(xsa_qt, 1);
    xsa_st[r] = XSA_READY;
    return 1;
}

// xsa_flush's senders to read again (xe_in.tl xin_lpick's index, and the
// ref whose record names it), at most XSA_U a flush; past it read at once.
const XSA_U = 32768;
const XSA_PF = 8;              // refs ahead whose records xsa_flush prefetches
var xsa_us: [u64; XSA_U];
var xsa_ur: [u64; XSA_U];

// Sender j of u's state prefetched (xe_in.tl xin_lpf's stage).
fn xsa_upf(j: u64, u: u64, stage: u64) -> u64 {
    if j >= u || j >= XSA_U {
        return 0;
    }
    return xin_lpf(xsa_us[j], xsa_ur[j], stage);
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
    // (the senders picked first, then read with their records and state
    // prefetched XSA_PF ahead: one by one each read waited on DRAM)
    let k = 0;
    let u = 0;
    let i = 0;
    while i < n && i < XSA_N fuel XSA_N {
        let w = xsa_pr[wadd(ph, i) & xad_qmk & XSA_NM];
        let r = w & XSA_NM;
        if wadd(i, XSA_PF) < n {
            let r2 = xsa_pr[wadd(ph, wadd(i, XSA_PF)) & xad_qmk & XSA_NM] & XSA_NM;
            if xin_lown(r2) == 0 {
                prefetch(xe_src_rec(r2) + XR_IDX);
                prefetch(xe_src_rec(r2) + XR_SENDER);
            }
        }
        i = i + 1;
        if xin_lown(r) == 1 {
            xin_lfree(r);
            xsa_n_lout = wadd(xsa_n_lout, 1);
        } else {
            let p = xin_lpick(r);
            if p != 0 {
                if u < XSA_U {
                    xsa_us[u] = wsub(p, 1);
                    xsa_ur[u] = r;
                    u = u + 1;
                } else {
                    xin_lread(wsub(p, 1), r);
                }
            }
            xsa_tb[k & XSA_NM] = (w & 4294967295) | (xin_rsh(r) << 32);
            k = wadd(k, 1);
        }
    }
    let j = 0;
    while j < u && j < XSA_U fuel XSA_U {
        xsa_upf(j + 16, u, 0);
        xsa_upf(j + 12, u, 1);
        xsa_upf(j + 8, u, 2);
        xsa_upf(j + 4, u, 3);
        xin_lread(xsa_us[j], xsa_ur[j]);
        j = j + 1;
    }
    xsa_ph = wadd(ph, n);
    let t = 0;
    let ns = xin_nshard();
    let sh = 0;
    while sh < ns && sh < 8 fuel 8 {
        t = wadd(t, xsa_flush1(sh, k));
        sh = sh + 1;
    }
    xsa_n_out = wadd(xsa_n_out, t);
    return t;
}

// Shard sh's words of the k in xsa_tb onto its fin ring. A word its ring
// has no room for goes back on the pending queue (never: a ring holds
// every ref of the pool). How many were sent.
fn xsa_flush1(sh: u64, k: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < k && i < XSA_N fuel XSA_N {
        if (xsa_tb[i] >> 32) == sh {
            c = wadd(c, 1);
        }
        i = i + 1;
    }
    if c == 0 {
        return 0;
    }
    let p = xq_prod(xin_fqid(sh), 7);
    let f = xq_reserve(p, c);
    if f == 0 {
        xsa_back_all(sh, k, 0);
        return 0;
    }
    let m = xq_free_n(f);
    let j = 0;
    i = 0;
    while i < k && j < m && i < XSA_N fuel XSA_N {
        let w = xsa_tb[i];
        if (w >> 32) == sh {
            xe_st32(xq_slot(p, f, j, 4), w & 4294967295);
            j = wadd(j, 1);
        }
        i = i + 1;
    }
    xq_pub(p, f, j);
    if j < c {
        xsa_back_all(sh, k, i);
    }
    return j;
}

// Shard sh's words of the k in xsa_tb from i0 on back on the pending
// queue (its fin ring had no room for them).
fn xsa_back_all(sh: u64, k: u64, i0: u64) -> u64 {
    let i = i0;
    while i < k && i < XSA_N fuel XSA_N {
        let w = xsa_tb[i];
        if (w >> 32) == sh && wsub(xsa_pt, xsa_ph) <= xad_qmk {
            xsa_pr[xsa_pt & xad_qmk & XSA_NM] = w & 4294967295;
            xsa_pt = wadd(xsa_pt, 1);
        }
        i = i + 1;
    }
    return 0;
}

// A popped ref back to admission: finalized (fin 1) or dropped (0).
@insns(41)
fn xsa_give(r: u64, fin: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != XSA_OUT {
        return 0;
    }
    if wsub(xsa_pt, xsa_ph) > xad_qmk {
        return 0;                   // never: at most xe_adm_cap() refs exist
    }
    xsa_st[r] = 0;
    xsa_try[r] = 0;
    xsa_mp[r] = 0;
    xsa_pr[xsa_pt & xad_qmk & XSA_NM] = r | (fin << 31);   // XIN_FINC (fin is 0 or 1)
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

// Admission's step (xe_in.tl xin_drain, from node/val_glue.tl node_intake):
// the pending fin refs sent, the ready ring's refs onto the queue. The
// refs taken. The pipeline's own calls (xe_src_*, under the voter's
// handlers, which allocate nothing) never touch the rings.
fn xsa_pump() -> u64 {
    if xin_src_on() == 0 {
        return 0;
    }
    // a proposal's step (xe_in.tl xin_pdefer) leaves the flush to the next
    // step, once: the one after flushes whatever it held
    if xin_pdefer() == 1 && xsa_held == 0 {
        if xsa_pt != xsa_ph {
            xsa_held = 1;
            xsa_n_held = wadd(xsa_n_held, 1);
        }
    } else {
        xsa_flush();
        xsa_held = 0;
    }
    // every shard's ready ring, the first one in turn
    let k = xin_nshard();
    let t = 0;
    let i = 0;
    while i < k && i < 8 fuel 8 {
        t = wadd(t, xsa_pump1(wadd(xsa_rr, i) % k));
        i = i + 1;
    }
    xsa_rr = wadd(xsa_rr, 1);
    return t;
}

// With xe's intake on the mempool file (node/pr_held.tl mh_xon: every
// validator pools every line) admitted ref r's sender, which its front
// worker recovered, into the sender cache (node/mempool.tl sc_put) by its
// hash: a peer's block holding it takes it as a hint (node/val_glue.tl
// vg_sv_pool) instead of the sender workers recovering it again. A hot
// record's only (a primitive signature: no keychain fields).
fn xsa_sc(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let f = xr_flags(x);
    if (f & XR_F_HOT) == 0 || (f & XR_F_SENDER) == 0 {
        return 0;
    }
    sc_put(x + XR_HASH, x + XR_SENDER, 0, 0, 0);
    return 1;
}

// Shard sh's ready ring's refs onto the queue.
fn xsa_pump1(sh: u64) -> u64 {
    let c = xq_cons(xin_rqid(sh), 8);
    let f = xq_peek(c, XSA_N);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let g = xsa_gos_on();
    let i = 0;
    while i < n && i < XSA_N fuel XSA_N {
        let r = xe_ld32(xq_at(c, f, i, 4)) & XSA_NM;
        if xsa_st[r] == 0 {
            xsa_push(r);
            if g == 1 {
                xsa_gossip(r);
            }
            if mh_xon == MhX.On {
                xsa_sc(r);
            }
        }
        i = i + 1;
    }
    xq_rel(c, f, n);
    xsa_n_in = wadd(xsa_n_in, n);
    return n;
}

// TL_XE_GOSSIP=1 (default off): each hot transaction admission admitted
// (flags hot, sender and admitted; transfer or transferWithMemo) goes to
// the gossip peers as it reaches the leader's queue (xsa_pump), its raw
// bytes and the sender its front worker recovered in node/val_glue.tl's
// gossip batch (node_gossip_tx, version 2: a peer admits it with that
// sender while its own recovery job runs). Without it a hot transaction
// sent to one validator waits in that validator's pool until it leads
// (TL_XE_MULTI=1). A peer pools it from its mempool as a general record,
// whose walk finds it hot (xe_x3.tl x3_prep); once a peer's finalized
// block included it, our own admitted copy is freed when the selection
// meets it (xe_src.tl xe_src_gone: mp_was_included), not proposed again.
// What admission refused, the general tier and peers' copies are not
// gossiped from here (the general tier reached the mempool another way).
var xsa_kgos: [u8; 16] = "TL_XE_GOSSIP=";
// Read once (xsa_gos_on): Unread until the first read, then Off or On for
// the life of the process.
machine XsaGos {
    Unread, Off = 1, On = 2;
    Unread -> Off;
    Off -> On;
}
var xsa_gos: XsaGos;
var xsa_n_gos: u64;            // hot transactions gossiped

// 1 when TL_XE_GOSSIP=1 (read once).
fn xsa_gos_on() -> u64 {
    if xsa_gos == XsaGos.Unread {
        xsa_gos = XsaGos.Off;
        if imp_env(bufaddr(xsa_kgos), 13, 0) == 1 {
            xsa_gos = XsaGos.On;
        }
    }
    if xsa_gos == XsaGos.On {
        return 1;
    }
    return 0;
}

// Admitted ref r to the gossip peers when it is a hot transaction: 1 sent.
fn xsa_gossip(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let f = xr_flags(x);
    let kind = (f >> XR_K_SHIFT) & 15;
    if (f & 7) != 7 || (kind != XR_K_TRANSFER && kind != XR_K_MEMO) {
        return 0;
    }
    let n = xr_raw_len(x);
    if n < 2 || n > XAD_RAWC {
        return 0;
    }
    pl_sink_from = x + XR_SENDER;
    let q = node_gossip_tx(xe_src_raw(r, n), n);
    pl_sink_from = 0;
    xsa_n_gos = wadd(xsa_n_gos, q);
    return q;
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
        let r = xsa_q[xsa_qh & xad_qmk & XSA_NM];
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
    if r >= XSA_N || xsa_st[r] != XSA_OUT || wsub(xsa_qt, xsa_qh) > xad_qmk {
        return 0;
    }
    xsa_qh = wsub(xsa_qh, 1);
    xsa_q[xsa_qh & xad_qmk & XSA_NM] = r;
    xsa_st[r] = XSA_READY;
    return 1;
}

fn xsa_drop(r: u64) -> u64 {
    xsa_unpool(r);
    return xsa_give(r, 0);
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
    if mp_st[s] != MpState.Free && mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 1 {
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

@insns(26 + 86 * n)
@span(refs, n * 4) fn xsa_fin(refs: u64, n: u64) -> u64 {
    let i = 0;
    let k = 0;
    while i < n fuel XSA_N {
        k = wadd(k, xsa_give(xe_ld32(refs + i * 4), 1));
        i = i + 1;
    }
    return k;
}

// Refs on the queue, and those still on the ready rings.
@insns(585)
@total fn xsa_ready() -> u64 {
    let t = wsub(xsa_qt, xsa_qh);
    let k = xin_nshard();
    let sh = 0;
    while sh < k && sh < 8 fuel 8 {
        let q = xin_rqid(sh);
        t = wadd(t, wsub(xq_stat(q, 6), xq_stat(q, 7)));
        sh = sh + 1;
    }
    return t;
}

// Refs not back with admission: every ref it published, less those sent
// back on the fin rings.
@insns(384)
@total fn xsa_live() -> u64 {
    let t = 0;
    let k = xin_nshard();
    let sh = 0;
    while sh < k && sh < 8 fuel 8 {
        t = wadd(t, xq_stat(xin_rqid(sh), 6));
        sh = sh + 1;
    }
    return wsub(t, xsa_n_out);
}

// Ref r's mempool ring position + 1 (a general record's, xe_in.tl
// xin_mfeed), 0 none (xe_src.tl xe_src_gone).
@total fn xsa_mpos(r: u64) -> u64 {
    return xsa_mp[r & XSA_NM];
}
