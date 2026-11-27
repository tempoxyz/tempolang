// node sel_seen.tl: the validator's resident set of expiring-nonce marks,
// so the builder's replay check (node/propose.tl pr_seen: NonceManager
// expiring_nonce_seen[replay hash] at the parent, a store read of ~9 us
// that for a new hash almost always finds nothing) answers most
// candidates without reading the store. Names xm_ (expiring marks).
//
// Why a candidate with a stamp needs no read. The split mempool process
// (node/spv.tl, TL_SPLITVAL) admits an expiring 0x76 transaction only when
// the nonce precompile's check passes on its committed head (node/adm_fast.tl
// af_admit, else node/rpc_pool.tl pl_exec): seen[R] fits a u64 and is at most
// the head's timestamp, while valid_before is later than that timestamp.
// R binds valid_before (the signing payload holds it; before T1B R is the
// transaction hash), so a seen[R] that some block set holds this very
// valid_before, later than the head's timestamp: the check passes only
// when seen[R] is 0 on that head. Its head A is a block the consensus
// process finalized and posted (op 6 comes after the commit), so every
// block numbered <= A is on every chain the builder builds on, and
// seen[R] nonzero at a parent means a block numbered > A on the parent's
// chain marked R (a write of 0, the ring's eviction, only clears). The
// ready record carries A (node/val_rpc.tl spv_sink; node/mempool.tl
// mp_adm_blk[s], 0: no stamp). This file keeps, for every block this
// process executes (built, verified, imported), each replay hash its
// expiring nonces marked with the block's number (xm_mark, from
// node/handler.tl hd_aa where check_and_mark_expiring_nonce succeeded, and
// hd_xm_rep for a TL_PAR record the committer replayed instead),
// and xm_free(R, A) answers 1 (not seen, no read) only when no mark of R
// in a block numbered > A is held and every mark of a block numbered
// above A would be (A >= xm_floor). A superset is always safe: it only
// sends the candidate to the read.
//
// The floor: every mark of a block numbered above xm_floor is held. It
// starts at the highest block the voter held when the set started
// (xm_start, node/spv.tl spv_start: blocks before that were executed
// with the set off) and only rises: a block whose state this process got
// without running each transaction's handler here (xm_gap: a TL_PAR
// record replayed with no replay hash at hand, node/handler.tl hd_xm_rep;
// a forked child's build loaded, node/propose.tl pr_fx_load), a
// generation recycled for a later epoch,
// a generation full, or a mark for an epoch already recycled. A forked
// process (the speculative builder, TL_PAR workers) keeps its copy as of
// the fork, which holds the marks of every block it inherited; what it
// marks itself stays its own.
//
// The table: XM_NG generations, one per epoch of XM_EP block numbers
// (generation epoch % XM_NG), each XM_CAP slots of linear probing, at most
// half full. A slot is the replay hash's first word with its low 6 bits
// replaced by the block's offset in the epoch, bit 6 set (0: empty); the
// probe starts at the hash's second word. A different hash with the same
// 58 bits looks marked: a read, never a wrong answer.
//
// xm_on: 0 off (the follower, replay and test builds, and the mempool
// process: xm_mark and xm_free do nothing), 1 on, 2 the canary
// (TL_SEL_SEEN=2: answers without consulting the marks, which
// tests/node/build_bench must catch). Off unless TL_SEL_SEEN=1 (or 2):
// on the bench box (disk3, cold) skipping pr_seen's read lost ~10%, the
// absent seen slot's miss moving into execution's hd_ftn_mark, dearer
// there.

const XM_NG = 4;                 // generations (a power of two)
const XM_EP = 64;                // block numbers an epoch covers
const XM_EPB = 6;                // log2(XM_EP)
const XM_CAP = 1048576;          // slots a generation (a power of two)
const XM_MAX = 524288;           // entries a generation holds
const XM_TN = 4194304;           // XM_NG * XM_CAP
const XM_HI = 18446744073709551552;   // ~(XM_EP - 1)
var xm_t: [u64; XM_TN];
var xm_ep: [u64; XM_NG];         // the epoch a generation holds + 1 (0: none)
var xm_n: [u64; XM_NG];          // its entries
var xm_on: u64;
var xm_floor: u64;
var xm_n_fast: u64;              // pr_seen answered here (no read)
var xm_n_read: u64;              // pr_seen read: a mark above the stamp, or the stamp below the floor
var xm_n_nost: u64;              // pr_seen read: no stamp
var xm_n_mark: u64;              // marks recorded
var xm_n_lift: u64;              // floor raises (gaps, full or recycled generations)

// Starts the set (mode: TL_SEL_SEEN, 0 off, 1 on, 2 canary) with every
// block numbered above floor yet to be executed.
@total fn xm_start(mode: u64, floor: u64) -> u64 {
    xm_on = 0;
    if mode == 1 || mode == 2 {
        xm_on = mode;
    }
    xm_floor = floor;
    return 0;
}

@total fn xm_lift(num: u64) -> u64 {
    if num > xm_floor {
        xm_floor = num;
        xm_n_lift = wadd(xm_n_lift, 1);
    }
    return 0;
}

// Block num's state was made here without each transaction's handler.
@total fn xm_gap(num: u64) -> u64 {
    if xm_on == 0 {
        return 0;
    }
    return xm_lift(num);
}

// Generation g emptied for epoch e: the marks of the epoch it held are
// gone, so the floor rises to that epoch's last block.
fn xm_clear(g: u64, e: u64) -> u64 {
    if g >= XM_NG {
        return 0;
    }
    let old = xm_ep[g];
    if old != 0 {
        xm_lift(wadd(wmul(old - 1, XM_EP), XM_EP - 1));
    }
    let base = g * XM_CAP;
    let i = 0;
    while i < XM_CAP fuel XM_CAP {
        xm_t[(base + i) & (XM_TN - 1)] = 0;
        i = i + 1;
    }
    xm_n[g] = 0;
    xm_ep[g] = wadd(e, 1);
    return 0;
}

// Replay hash r32 marked by an expiring nonce in block num.
@span(r32, 32) fn xm_mark(r32: u64, num: u64) -> u64 {
    if xm_on == 0 || num == 0 {
        return 0;
    }
    let e = num >> XM_EPB;
    let g = e & (XM_NG - 1);
    if xm_ep[g] != e + 1 {
        if xm_ep[g] > e + 1 {
            // its epoch's generation already holds a later one
            return xm_lift(num);
        }
        xm_clear(g, e);
    }
    if xm_n[g] >= XM_MAX {
        return xm_lift(num);
    }
    let fp = (load64(r32) | XM_EP) & XM_HI;
    let off = num & (XM_EP - 1);
    let base = g * XM_CAP;
    let i = load64(r32 + 8) & (XM_CAP - 1);
    let k = 0;
    while k < XM_CAP fuel XM_CAP {
        let p = (base + i) & (XM_TN - 1);
        let v = xm_t[p];
        if v == 0 {
            xm_t[p] = fp | off;
            xm_n[g] = wadd(xm_n[g], 1);
            xm_n_mark = wadd(xm_n_mark, 1);
            return 1;
        }
        if (v & XM_HI) == fp {
            if (v & (XM_EP - 1)) < off {
                xm_t[p] = fp | off;
            }
            xm_n_mark = wadd(xm_n_mark, 1);
            return 1;
        }
        i = (i + 1) & (XM_CAP - 1);
        k = k + 1;
    }
    return xm_lift(num);
}

// 1 when replay hash r32 is not marked at any parent the builder builds on,
// given that the mempool process found it free on its committed head
// numbered a (0: no stamp): no mark of it held in a block numbered > a, and
// every such mark would be. 0: read the store (pr_seen as before).
@span(r32, 32) fn xm_free(r32: u64, a: u64) -> u64 {
    if xm_on == 0 {
        return 0;
    }
    if a == 0 {
        xm_n_nost = wadd(xm_n_nost, 1);
        return 0;
    }
    if a < xm_floor {
        xm_n_read = wadd(xm_n_read, 1);
        return 0;
    }
    if xm_on == 2 {
        xm_n_fast = wadd(xm_n_fast, 1);
        return 1;
    }
    let fp = (load64(r32) | XM_EP) & XM_HI;
    let i0 = load64(r32 + 8) & (XM_CAP - 1);
    let g = 0;
    while g < XM_NG fuel XM_NG {
        let ep = xm_ep[g];
        // the generation's epoch holds blocks numbered > a
        if ep != 0 && wadd(wmul(ep - 1, XM_EP), XM_EP - 1) > a {
            let b0 = wmul(ep - 1, XM_EP);
            let base = g * XM_CAP;
            let i = i0;
            let k = 0;
            while k < XM_CAP fuel XM_CAP {
                let v = xm_t[(base + i) & (XM_TN - 1)];
                if v == 0 {
                    break;
                }
                if (v & XM_HI) == fp && wadd(b0, v & (XM_EP - 1)) > a {
                    xm_n_read = wadd(xm_n_read, 1);
                    return 0;
                }
                i = (i + 1) & (XM_CAP - 1);
                k = k + 1;
            }
        }
        g = g + 1;
    }
    xm_n_fast = wadd(xm_n_fast, 1);
    return 1;
}
