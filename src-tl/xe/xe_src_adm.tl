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

// With xe's intake on the mempool file (node/pr_held.tl mh_xon) each ref
// admission's step queues (xsa_pump1) is indexed by its hash's first 8
// bytes (node/pr_held.tl mh_xkey) until it goes back (xsa_give), so a
// finalized block's hashes find their refs (xsa_fmark) and mark them dead,
// and the queue's sweep after each finalization
// (xe_src.tl xe_src_sweep) frees a dead ref and drops an expired one from
// two per-ref arrays (xsa_hk, xsa_vb), instead of reading each walked
// ref's record and probing its final mark (a miss each, for the ~33-53k
// refs a sweep kept at 270k offered, Dec 12 2026). An index of XSA_IXN
// cells probed XSA_IXP from the key (linear, deleted by backward shift);
// a ref with no free cell is not indexed: the selection's xe_src_gone
// still asks for it. Two hashes sharing their first 8 bytes: the earlier
// ref stays indexed, the later one is not.
const XSA_IXN = 1048576;       // cells (a power of two, twice XSA_N)
const XSA_IXP = 32;            // a probe's cells
const XSA_PPF = 16;            // refs ahead whose records xsa_pump1 prefetches
const XSA_IXSH = 64;           // cells a delete's shift looks at, at most
const XSA_IXPF = 8;            // hashes ahead whose home cells xsa_fmark prefetches
var xsa_ixk: [u64; XSA_IXN];   // key (0 free)
var xsa_ixr: [u64; XSA_IXN];   // its ref
var xsa_hk: [u64; XSA_N];      // ref's indexed key, 0 none
const XSA_VDEAD = 1;           // xsa_vb of a ref a finalized block holds (xsa_fmark)
var xsa_vb: [u64; XSA_N];      // ref's valid_before (s), 0 none, or XSA_VDEAD
var xsa_n_ixmiss: u64;         // refs queued with no free cell
var xsa_n_dead: u64;           // refs marked dead

// 1 when ref r's sweep verdict is in the arrays: indexed, or marked dead
// (xe_src.tl xe_src_pf: its record not read).
@total fn xsa_ixed(r: u64) -> u64 {
    if xsa_hk[r & XSA_NM] != 0 || xsa_vb[r & XSA_NM] == XSA_VDEAD {
        return 1;
    }
    return 0;
}

// The cell holding key k, else XSA_IXN.
fn xsa_ixfind(k: u64) -> u64 {
    let j = 0;
    while j < XSA_IXP fuel XSA_IXP {
        let c = wadd(k, j) & (XSA_IXN - 1);
        let v = xsa_ixk[c];
        if v == k {
            return c;
        }
        if v == 0 {
            return XSA_IXN;
        }
        j = j + 1;
    }
    return XSA_IXN;
}

// Ref r (queued by admission's step, its record x) indexed by its hash
// and its valid_before kept. Its final mark is not read here: one a
// finalized block marked before it was queued (admission read its line
// late) leaves it live for the sweep, and the selection's xe_src_gone,
// which asks every ref it pops, frees it (the mark outlives its block by
// MH_XKEEP heights, a validator of four leads every fourth). Reading it
// here cost ~2.5% of the consensus thread (perf, n4 at 270k, Dec 12 2026).
@span(x, XR_SZ) fn xsa_ixput(r: u64, x: u64) -> u64 {
    let ri = r & XSA_NM;
    xsa_hk[ri] = 0;
    xsa_vb[ri] = load64(x + XR_VB);
    let k = mh_xkey(x + XR_HASH);
    let j = 0;
    while j < XSA_IXP fuel XSA_IXP {
        let c = wadd(k, j) & (XSA_IXN - 1);
        let v = xsa_ixk[c];
        if v == k {
            break;                  // the earlier ref keeps it
        }
        if v == 0 {
            xsa_ixk[c] = k;
            xsa_ixr[c] = ri;
            xsa_hk[ri] = k;
            return 1;
        }
        j = j + 1;
    }
    xsa_n_ixmiss = wadd(xsa_n_ixmiss, 1);
    return 0;
}

// Ref r out of the index (going back to admission): its cell freed, the
// probe run after it shifted back so every key stays within XSA_IXP of
// its home and no free cell splits a run.
fn xsa_ixdel(r: u64) -> u64 {
    let ri = r & XSA_NM;
    let k = xsa_hk[ri];
    xsa_vb[ri] = 0;
    if k == 0 {
        return 0;
    }
    xsa_hk[ri] = 0;
    let c = xsa_ixfind(k);
    if c >= XSA_IXN || xsa_ixr[c] != ri {
        return 0;
    }
    return xsa_ixdrop(c);
}

// Cell c freed, the probe run after it shifted back so every key stays
// within XSA_IXP of its home and no free cell splits a run.
fn xsa_ixdrop(c: u64) -> u64 {
    if c >= XSA_IXN {
        return 0;
    }
    // (a key XSA_IXP or more past the hole lies past its own home's
    // window start, the hole: none from there on moves; at most XSA_IXSH
    // cells looked at: past them a key may sit beyond a free cell, its
    // lookup missing it, and xsa_fmark checks a found ref's own key)
    let hole = c;
    let c2 = wadd(c, 1) & (XSA_IXN - 1);
    let t = 0;
    while t < XSA_IXSH fuel XSA_IXSH {
        t = t + 1;
        let dc = wsub(c2, hole) & (XSA_IXN - 1);       // c2's distance from the hole
        let v = xsa_ixk[c2];
        if v == 0 || dc >= XSA_IXP {
            break;
        }
        // v movable to the hole when the hole lies in [v's home, c2)
        let dh = wsub(c2, v) & (XSA_IXN - 1);          // c2's distance from v's home
        if dc <= dh {
            xsa_ixk[hole] = v;
            xsa_ixr[hole] = xsa_ixr[c2];
            hole = c2;
        }
        c2 = wadd(c2, 1) & (XSA_IXN - 1);
    }
    xsa_ixk[hole] = 0;
    xsa_ixr[hole] = 0;
    return 1;
}

// The finalized block of digest d32, its hashes still kept (mempool.tl
// mp_hx): each one's queued ref marked dead and taken out of the index
// here, where its cell is in cache, not when it goes back (xsa_give's
// xsa_ixdel, a miss each: 1.7% of the consensus thread, perf n4 at 270k,
// Dec 13 2026); a no-op off mh_xon. Cells XSA_IXPF hashes ahead, then (half
// as far) their refs' per-ref words, on their way. The refs marked.
@span(d32, 32) fn xsa_fmark(d32: u64) -> u64 {
    if xin_src_on() == 0 || mh_xon != MhX.On {
        return 0;
    }
    let s = mp_hx_find(d32);
    if s >= MP_HXR {
        return 0;
    }
    mp_hx_c = s;
    let n = mp_hx_n[s & 7];
    let m = 0;
    let k = 0;
    while k < n && k < MP_HXN fuel MP_HXN {
        let ka = wadd(k, XSA_IXPF);
        if ka < n && ka < MP_HXN {
            let ha = mh_xkey(mp_hxp(ka)) & (XSA_IXN - 1);
            mh_pf(xsa_ixk, ha);        // node/pr_held.tl
            mh_pf(xsa_ixr, ha);
        }
        let kb = wadd(k, XSA_IXPF / 2);
        if kb < n && kb < MP_HXN {
            let kk = mh_xkey(mp_hxp(kb));
            let hb = kk & (XSA_IXN - 1);
            if xsa_ixk[hb] == kk {
                let rb = xsa_ixr[hb] & XSA_NM;
                mh_pf(xsa_hk, rb);
                mh_pf(xsa_vb, rb);
                mh_pf(xsa_mp, rb);
            }
        }
        let hk = mh_xkey(mp_hxp(k));
        let c = xsa_ixfind(hk);
        if c < XSA_IXN {
            let r = xsa_ixr[c] & XSA_NM;
            if xsa_hk[r] == hk && xsa_st[r] == XSA_READY && xsa_mp[r] == 0 && xsa_vb[r] != XSA_VDEAD {
                xsa_vb[r] = XSA_VDEAD;
                xsa_hk[r] = 0;
                xsa_ixdrop(c);
                m = m + 1;
            }
        }
        k = k + 1;
    }
    xsa_n_dead = wadd(xsa_n_dead, m);
    return m;
}

// Ref r's sweep verdict from the arrays above: 1 dead, 2 its valid_before
// is past (before now_s), else 0; 3 when not indexed (the caller asks the
// record).
fn xsa_fgone(r: u64, now_s: u64) -> u64 {
    let ri = r & XSA_NM;
    let vb = xsa_vb[ri];
    if vb == XSA_VDEAD {
        return 1;
    }
    if xsa_hk[ri] == 0 {
        return 3;
    }
    if vb != 0 && vb < now_s {
        return 2;
    }
    return 0;
}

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

// The senders xsa_flush picked (xsa_us / xsa_ur, u of them) whose
// balance the committed head's build wrote last (xe_pipe.tl xsb_head: the
// leader's own block, the kernel's alone, xsb_cell's stamp): admission's cell set from
// the kernel's (xe_seam_node.tl xsn_bal_set), not read again from the
// state, which holds the same value; the rest kept, in order, for
// xin_lread. How many are kept. TL_XSA_SBOFF=1: every one kept.
var xsa_n_sb: u64;
var xsa_sbk: [u8; 16] = "TL_XSA_SBOFF=";
enum XsaSbOn {
    Unread,
    On,
    Off,
}
var xsa_sbo: XsaSbOn;
fn xsa_sbal(u: u64) -> u64 {
    if xsa_sbo == XsaSbOn.Unread {
        xsa_sbo = XsaSbOn.On;
        if xe_getenv(bufaddr(xsa_sbk), 13) == 1 {
            xsa_sbo = XsaSbOn.Off;
        }
    }
    if xsa_sbo != XsaSbOn.On || xi_ax != 1 {
        return u;
    }
    let t = xin_lptid();
    if t >= XE_NTOK {
        return u;
    }
    xsb_tid1 = wadd(t, 1);
    let hr = xsb_head();
    if hr == 0 || u == 0 {
        return u;
    }
    let o = 0;
    let j = 0;
    while j < u && j < XSA_U fuel XSA_U {
        let ja = wadd(j, 8);
        if ja < u && ja < XSA_U {
            let sa = xsa_us[ja];
            if sa < XE_MAXA {
                prefetch(xi_rec(sa) + XA_SBR);
                prefetch(xsb_cell(hr, sa));
                xsn_bal_pf(sa);
            }
        }
        let si = xsa_us[j];
        let ok = 0;
        if si < XE_MAXA {
            let c = xsb_cell(hr, si);
            let f = load64(xi_rec(si) + XA_SBR);
            if load64(c + 16) == hr && f != 0 && f <= hr {
                ok = xsn_bal_set(si, xin_lhd, load64(c), load64(c + 8));
            }
        }
        if ok == 1 {
            xsa_n_sb = wadd(xsa_n_sb, 1);
        } else if o < XSA_U {
            xsa_us[o] = si;
            xsa_ur[o] = xsa_ur[j];
            o = o + 1;
        }
        j = j + 1;
    }
    return o;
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
    u = xsa_sbal(u);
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
@insns(2222)
fn xsa_give(r: u64, fin: u64) -> u64 {
    if r >= XSA_N || xsa_st[r] != XSA_OUT {
        return 0;
    }
    if wsub(xsa_pt, xsa_ph) > xad_qmk {
        return 0;                   // never: at most xe_adm_cap() refs exist
    }
    xsa_ixdel(r);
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
    sc_put_w(x + XR_HASH, x + XR_SENDER);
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
        // with the index on: records XSA_PPF refs ahead (the lines of
        // their valid_before, hash and sender), then (half as far) their
        // hashes' index homes and sender-cache entries on their way
        // (xsa_ixput and xsa_sc read each: a miss apiece)
        if mh_xon == MhX.On {
            let ia = wadd(i, XSA_PPF);
            if ia < n && ia < XSA_N {
                let xa = xe_src_rec(xe_ld32(xq_at(c, f, ia, 4)) & XSA_NM);
                prefetch(xa + XR_VB);
                prefetch(xa + XR_HASH);
                prefetch(xa + XR_SENDER);   // xsa_sc's copy (its line was the miss in sc_put)
            }
            let ib = wadd(i, XSA_PPF / 2);
            if ib < n && ib < XSA_N {
                let xb = xe_src_rec(xe_ld32(xq_at(c, f, ib, 4)) & XSA_NM);
                mh_pf(xsa_ixk, mh_xkey(xb + XR_HASH) & (XSA_IXN - 1));
                sc_pf(xb + XR_HASH);    // xsa_sc's entry (a miss apiece, 2% of the thread)
            }
        }
        let r = xe_ld32(xq_at(c, f, i, 4)) & XSA_NM;
        if xsa_st[r] == 0 {
            if xsa_push(r) == 1 && mh_xon == MhX.On {
                xsa_ixput(r, xe_src_rec(r));
            }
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

// Ref r's mempool position (xe_src.tl xe_src_gone reads it first) on its
// way (a hint).
fn xsa_pf(r: u64) -> u64 {
    return mh_pf(xsa_mp, r & XSA_NM);
}

// The ref d places past the queue's head, XSA_N when the queue holds no
// more than d (xe_src.tl xe_src_ahead's hint: nothing changes).
fn xsa_peek(d: u64) -> u64 {
    if wsub(xsa_qt, xsa_qh) <= d {
        return XSA_N;
    }
    return xsa_q[wadd(xsa_qh, d) & xad_qmk & XSA_NM];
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

@insns(27 + 2400 * n)
@span(refs, n * 4) fn xsa_fin(refs: u64, n: u64) -> u64 {
    let i = 0;
    let k = 0;
    while i < n fuel XSA_N {
        // the index cell of a ref XSA_IXPF ahead on its way (xsa_ixdel)
        let ia = wadd(i, XSA_IXPF);
        if ia < n {
            let ka = xsa_hk[xe_ld32(refs + ia * 4) & XSA_NM];
            if ka != 0 {
                mh_pf(xsa_ixk, ka & (XSA_IXN - 1));
            }
        }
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
