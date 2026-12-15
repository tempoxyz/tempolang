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
//   xe_src_raw(ref, n)       its raw bytes (n <= its raw_len; over the source's
//                            cell, in the big store's cell its raw_ref names)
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
// bytes (the v0 cells hold the transfer shape) keeps its bytes in a cell
// of the big store below; only one the store cannot hold (none: it takes
// what the mempool takes, MP_MAXTX) is left to the mempool, counted
// (xsv_n_big: never proposed, an alert on the XP line).

@deterministic;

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
enum XsvSt {
    Free,
    Ready,
    Out,
}
const XSV_NONE = 18446744073709551615;

machine XsvReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var xsv_ready_once: XsvReady;
var xsv_slab: u64;                   // XSV_SLAB bytes: the records
var xsv_rawa: u64;                   // XSV_RAWB bytes: the raw cells
var xsv_rawsh: u64;                  // xsv_rawa when the slabs are shared (TL_XE=4, TL_XE_TXRH), else 0
var xsv_k_th: [u8; 16] = "TL_XE_TXRH=";
var xsv_k_sh: [u8; 16] = "TL_XE_SEALH=";      // both roots on that helper (xe_pipe.tl)
var xsv_st: [XsvSt; XSV_N];           // XsvSt.Free / XsvSt.Ready / XsvSt.Out
var xsv_try: [u64; XSV_N];            // retries so far
var xsv_free: [u64; XSV_N];           // the free refs (a stack)
var xsv_nfree: u64;
// the stack's low-water depth: entries below it were never popped, so they
// still hold their first value XSV_N - 1 - j, which is not written out
// (the stack's pages are touched only as deep as refs go out)
var xsv_lo: u64;
var xsv_q: [u64; XSV_N];              // the ready queue (a ring of refs)
var xsv_qh: u64;                     // its head and tail positions (mod XSV_N)
var xsv_qt: u64;
var xsv_n_in: u64;                   // refs queued by the feed
var xsv_n_fin: u64;                  // freed by finalization
var xsv_n_drop: u64;                 // dropped (failed XSV_TRIES blocks)
var xsv_n_big: u64;                  // v0: left to the mempool, never proposed (empty, or over XBG_MAX bytes)
var xsv_n_full: u64;                 // v0: feeds that stopped with no free ref
var xsv_n_snd: u64;                  // v0: senders the feed found

// ---- raw bytes over a cell: the big store (prefix xbg_) ----
// A transaction whose raw bytes do not fit its source's cell (the v0
// feed's XSV_RAWC, admission's XAD_RAWC: room for the hot shape) keeps
// them in a cell of this store, up to XBG_MAX bytes (the mempool's
// MP_MAXTX, the most it takes): contract deployments, big calldata, 0x76
// transactions with P256 or WebAuthn signatures. Cells come in three
// classes (2 KiB, 16 KiB, 128 KiB), a bytes count taking the smallest with
// a free cell that holds it, all in one shared mapping made and
// prefaulted once (xbg_init: xe_in.tl xin_init before the workers fork,
// or the v0 feed's xsv_init), so storing one maps and faults nothing. Its
// record's raw_ref (XR_RAW) is XR_RAW_BIG + the cell's index, which
// xe_src_raw follows. A cell is taken for a record (xbg_take, then
// xbg_own with its ref) and comes back once that ref no longer holds it
// (xbg_reclaim: the ref not pooled, or pooled again with another
// transaction), which runs only when a class has no free cell: nothing on
// the pipeline's per-transaction path reads the store but xe_src_raw for
// a record that names a cell. A feed that finds no free cell stops there
// and takes the same transaction at its next pass (xbg_n_full).
const XBG_MAX = 131072;              // MP_MAXTX
const XBG_C1 = 2048;                 // class 1: XBG_N1 cells of 2 KiB at 0
const XBG_N1 = 4096;
const XBG_C2 = 16384;                // class 2: XBG_N2 of 16 KiB at XBG_O2
const XBG_N2 = 512;
const XBG_O2 = 8388608;
const XBG_C3 = 131072;               // class 3: XBG_N3 of 128 KiB at XBG_O3
const XBG_N3 = 64;
const XBG_O3 = 16777216;
const XBG_N12 = 4608;                // XBG_N1 + XBG_N2
const XBG_N = 4672;                  // cells
const XBG_B = 25165824;              // bytes: XBG_O3 + XBG_N3 * XBG_C3
const XBG_NONE = 18446744073709551615;

machine XbgReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var xbg_once: XbgReady;                   // 1 once xbg_init ran
var xbg_base: u64;                   // the mapping (0: not made yet)
var xbg_f1: [u64; 4096];             // free cells, a stack per class
var xbg_f2: [u64; 512];
var xbg_f3: [u64; 64];
var xbg_n1: u64;
var xbg_n2: u64;
var xbg_n3: u64;
enum XbgCell {
    Free, // on its class's free list
    Taken, // a raw's bytes, owned by a ref (or about to be)
}
var xbg_tk: [XbgCell; 4672];         // per cell
var xbg_or: [u64; 4672];             // per cell: its record's ref + 1 (0: none yet)
var xbg_live: u64;                   // cells taken
var xbg_n_put: u64;                  // raws stored, cells taken back, feeds stopped for want of a cell
var xbg_n_back: u64;
var xbg_n_full: u64;

// Once, before anything forks from this process: the mapping (shared:
// TL_XE=4's sealer process, forked later, reads it too; every page
// prefaulted) and the free cells.
@once fn xbg_init() -> u64 {
    if xbg_once == XbgReady.Ready {
        return 0;
    }
    xbg_once = XbgReady.Ready;
    if xbg_base != 0 {
        return 0;                    // xsv_init made it
    }
    xbg_base = xo_map(XBG_B, XO_POP);
    return xbg_fill();
}

// The free cells, once the mapping is made (xbg_init, xsv_init).
fn xbg_fill() -> u64 {
    let i = 0;
    while i < XBG_N1 fuel 4096 {
        xbg_f1[i] = XBG_N1 - 1 - i;
        i = i + 1;
    }
    i = 0;
    while i < XBG_N2 fuel 512 {
        xbg_f2[i] = XBG_N12 - 1 - i;
        i = i + 1;
    }
    i = 0;
    while i < XBG_N3 fuel 64 {
        xbg_f3[i] = XBG_N - 1 - i;
        i = i + 1;
    }
    xbg_n1 = XBG_N1;
    xbg_n2 = XBG_N2;
    xbg_n3 = XBG_N3;
    return 0;
}

// Cell c's bytes.
@total fn xbg_cap(c: u64) -> u64 {
    if c < XBG_N1 {
        return XBG_C1;
    }
    if c < XBG_N12 {
        return XBG_C2;
    }
    if c < XBG_N {
        return XBG_C3;
    }
    return 0;
}

// Taken cell c's first n bytes (halts unless c is taken and holds n).
@span(return, n) fn xbg_at(c: u64, n: u64) -> u64 {
    if xbg_base == 0 || c >= XBG_N || n > xbg_cap(c) || xbg_tk[c] != XbgCell.Taken {
        exit(70);
    }
    if c < XBG_N1 {
        return xbg_base + c * XBG_C1;
    }
    if c < XBG_N12 {
        return xbg_base + XBG_O2 + (c - XBG_N1) * XBG_C2;
    }
    return xbg_base + XBG_O3 + (c - XBG_N12) * XBG_C3;
}

fn xbg_got(c: u64) -> u64 {
    if c >= XBG_N || xbg_tk[c] != XbgCell.Free {
        return XBG_NONE;
    }
    xbg_tk[c] = XbgCell.Taken;
    xbg_or[c] = 0;
    xbg_live = wadd(xbg_live, 1);
    return c;
}

// A free cell of the smallest class that holds n bytes and has one, taken,
// or XBG_NONE.
fn xbg_take1(n: u64) -> u64 {
    if n == 0 || n > XBG_MAX {
        return XBG_NONE;
    }
    if n <= XBG_C1 {
        let k1 = xbg_n1;
        if k1 > 0 && k1 <= XBG_N1 {
            xbg_n1 = k1 - 1;
            return xbg_got(xbg_f1[k1 - 1]);
        }
    }
    if n <= XBG_C2 {
        let k2 = xbg_n2;
        if k2 > 0 && k2 <= XBG_N2 {
            xbg_n2 = k2 - 1;
            return xbg_got(xbg_f2[k2 - 1]);
        }
    }
    let k3 = xbg_n3;
    if k3 > 0 && k3 <= XBG_N3 {
        xbg_n3 = k3 - 1;
        return xbg_got(xbg_f3[k3 - 1]);
    }
    return XBG_NONE;
}

// Cell c back to its class (0 when it was not taken).
fn xbg_free(c: u64) -> u64 {
    if c >= XBG_N || xbg_tk[c] != XbgCell.Taken {
        return 0;
    }
    xbg_tk[c] = XbgCell.Free;
    xbg_or[c] = 0;
    xbg_live = wsub(xbg_live, 1);
    if c < XBG_N1 {
        let k1 = xbg_n1;
        if k1 < XBG_N1 {
            xbg_f1[k1] = c;
            xbg_n1 = k1 + 1;
        }
    } else if c < XBG_N12 {
        let k2 = xbg_n2;
        if k2 < XBG_N2 {
            xbg_f2[k2] = c;
            xbg_n2 = k2 + 1;
        }
    } else {
        let k3 = xbg_n3;
        if k3 < XBG_N3 {
            xbg_f3[k3] = c;
            xbg_n3 = k3 + 1;
        }
    }
    return 1;
}

// Taken cell c is ref r's record's from now on (its raw_ref names it).
fn xbg_own(c: u64, r: u64) -> u64 {
    if c < XBG_N && xbg_tk[c] == XbgCell.Taken {
        xbg_or[c] = wadd(r, 1);
        xbg_n_put = wadd(xbg_n_put, 1);
    }
    return 0;
}

// 1 while ref r holds cell c: pooled (admission's slot live, or a v0 ref
// not free) with c in its record's raw_ref.
fn xbg_holds(r: u64, c: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            if xe_adm_live(r) == 0 {
                return 0;
            }
            if load64(xe_src_rec(r) + XR_RAW) == wadd(XR_RAW_BIG, c) {
                return 1;
            }
            return 0;
        }
    }
    if r >= XSV_N || xsv_st[r] == XsvSt.Free || xsv_slab == 0 {
        return 0;
    }
    if load64(xe_src_rec(r) + XR_RAW) == wadd(XR_RAW_BIG, c) {
        return 1;
    }
    return 0;
}

// The owned cells whose refs no longer hold them, back to their classes:
// the number.
fn xbg_reclaim() -> u64 {
    let k = 0;
    let c = 0;
    while c < XBG_N fuel 4672 {
        let o = xbg_or[c];
        if xbg_tk[c] == XbgCell.Taken && o != 0 {
            if xbg_holds(o - 1, c) == 0 {
                k = wadd(k, xbg_free(c));
            }
        }
        c = c + 1;
    }
    xbg_n_back = wadd(xbg_n_back, k);
    return k;
}

// A cell for n raw bytes (1 .. XBG_MAX), taken, after taking back the cells
// no ref holds when no class that holds n has a free one: its index, or
// XBG_NONE (counted; also before the store is made: xe_in.tl xin_init or
// xsv_init make it).
fn xbg_take(n: u64) -> u64 {
    let c = xbg_take1(n);
    if c == XBG_NONE && n > 0 && n <= XBG_MAX {
        xbg_reclaim();
        c = xbg_take1(n);
        if c == XBG_NONE {
            xbg_n_full = wadd(xbg_n_full, 1);
        }
    }
    return c;
}

// Ref r's first n raw bytes in the big store (its record's raw_ref names
// the cell; n at most its raw_len, and at most the cell's size).
@span(return, n) fn xsv_big(r: u64, n: u64) -> u64 {
    return xsv_bigx(xe_src_rec(r), n);
}

// The same from the record x itself.
@span(x, XR_SZ, return, n) fn xsv_bigx(x: u64, n: u64) -> u64 {
    // a raw_ref under XR_RAW_BIG wraps to no cell, and n past the cell's
    // size: xbg_at halts on both
    return xbg_at(wsub(load64(x + XR_RAW), XR_RAW_BIG), n);
}

// The big store's counters (k: 0 raws stored, 1 cells taken now, 2 cells
// taken back, 3 feeds stopped for want of a cell) and 4: transactions never
// proposed (left in the mempool: the v0 feed's and admission's general
// tier's, xe_in.tl xin_n_big).
@total fn xe_src_big(k: u64) -> u64 {
    if k == 0 {
        return xbg_n_put;
    }
    if k == 1 {
        return xbg_live;
    }
    if k == 2 {
        return xbg_n_back;
    }
    if k == 3 {
        return xbg_n_full;
    }
    if XSV_ADM == 1 {
        return wadd(xsv_n_big, xin_unprop());
    }
    return xsv_n_big;
}

// TL_XE_SEALH's value when it is unset: 1 (both seal roots on the
// helper) for xe's hot segment, TL_XE=3, which the 300k A/B measured;
// 0 for every other mode and for a node without TL_XE (a replay's
// validator), which runs the seal's roots on L as before.
fn xsv_sh_def() -> u64 {
    let m = imp_env(bufaddr(xe_k1), 6, 0);
    if m == 3 || m == 4 {
        return 1;
    }
    return 0;
}

@once fn xsv_init() -> u64 {
    if xsv_ready_once == XsvReady.Ready {
        return 0;
    }
    xsv_ready_once = XsvReady.Ready;
    if xsv_xf != 0 || xe_getenv(bufaddr(xe_k1), 6) == 4 || xe_getenv(bufaddr(xsv_k_th), 11) != 0 || imp_env(bufaddr(xsv_k_sh), 12, xsv_sh_def()) != 0 {
        // TL_XE=4: shared, so the sealer process forked later (src-tl/xe/xe_x4.tl)
        // reads the records and raw bytes the feed writes after its fork;
        // TL_XE_TXRH and TL_XE_SEALH: so does the transactions root's helper (xe_pipe.tl
        // xpp_th_start)
        xsv_slab = xo_map(XSV_SLAB, 0);
        xsv_rawa = xo_map(XSV_RAWB, 0);
        xsv_rawsh = xsv_rawa;
    } else {
        xsv_slab = nd_mmap(XSV_SLAB);
        xsv_rawa = nd_mmap(XSV_RAWB);
    }
    nd_pool_note(xsv_rawa, XSV_RAWB, ND_P_XSV_RAWA);
    // the big store (made already with xe's intake: xe_in.tl xin_init)
    if xbg_once == XbgReady.Unset && xbg_base == 0 {
        xbg_base = xo_map(XBG_B, XO_POP);
        xbg_fill();
    }
    xsv_lo = XSV_N;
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
            // admission's pool slab (xe_adm.tl xad_rec)
            return xe_adm_rec(r);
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
            // admission's raw cells (xe_adm.tl xad_raw's layout); over a
            // cell, the big store's (xe_in.tl xin_mfeed)
            if n > XAD_RAWC {
                return xsv_big(r, n);
            }
            return xe_src_rawc(r, n);
        }
    }
    if n > XSV_RAWC {
        return xsv_big(r, n);
    }
    return xe_src_rawc(r, n);
}

// Ref r's raw cell, its first n bytes, n at most a cell (XSV_RAWC,
// XAD_RAWC): halts on more (xe_pipe.tl xpp_item's budget; a big raw is
// xe_src_raw's or xe_src_rawx's).
@span(return, n) fn xe_src_rawc(r: u64, n: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return mem_sl(xe_adm_raw(r), XAD_RAWC, 0, n);   // halts past a slot (mem_sl)
        }
    }
    if xsv_rawa == 0 || r >= XSV_N || n > XSV_RAWC {
        exit(70);
    }
    return xsv_rawa + r * XSV_RAWC;
}

// Ref r's seen trie key (keccak256 of its record x's XR_SEEN) into out
// while admission's raw cell keeps it beside that key, marked with x's raw
// length + 1 (xe_adm.tl xad_tkput): 1, else 0 (out untouched).
@span(x, XR_SZ, out, 32) fn xe_src_tk(r: u64, x: u64, out: u64) -> u64 {
    if XSV_ADM == 1 {
        let n = xr_raw_len(x);
        if xin_src_on() == 1 && n <= XAD_TKT {
            let c = xe_src_rawc(r, XAD_RAWC);
            if load64(c + XAD_TKT) == n + 1 && mem_eq(mem_sl(c, XAD_RAWC, XAD_TKO, 32), mem_sl(x, XR_SZ, XR_SEEN, 32), 32) == 1 {
                hd_copy(out, mem_sl(c, XAD_RAWC, XAD_TKO + 32, 32), 32);
                return 1;
            }
        }
    }
    return 0;
}

// Prefetches the lines of ref r's raw cell xe_src_tk reads.
fn xe_src_tkpf(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            let c = xe_src_rawc(r, XAD_RAWC);
            prefetch(c + XAD_TKT);
            prefetch(c + XAD_TKO);
        }
    }
    return 0;
}

// Ref r's raw cell, its first n bytes, as xe_src_raw, with r's record x
// (xe_src_rec(r)) at hand: a big raw's cell from x's raw_ref, the record
// not looked up again (xe_pipe.tl xpp_item_len's budget).
@span(x, XR_SZ, return, n) fn xe_src_rawx(r: u64, x: u64, n: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            if n > XAD_RAWC {
                return xsv_bigx(x, n);
            }
            return xe_src_rawc(r, n);
        }
    }
    if n > XSV_RAWC {
        return xsv_bigx(x, n);
    }
    return xe_src_rawc(r, n);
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

// A free ref (XsvSt.Out), or XSV_NONE when none is.
fn xsv_alloc() -> u64 {
    let n = xsv_nfree;
    if n == 0 || n > XSV_N {
        return XSV_NONE;
    }
    let j = n - 1;
    let r = XSV_N - 1 - j;
    if j < xsv_lo {
        xsv_lo = j;
    } else {
        r = xsv_free[j];
    }
    if r >= XSV_N {
        rt_fatal(70);
        return XSV_NONE;
    }
    xsv_nfree = n - 1;
    xsv_st[r] = XsvSt.Out;
    xsv_try[r] = 0;
    return r;
}

fn xsv_release(r: u64) -> u64 {
    if r >= XSV_N || xsv_st[r] != XsvSt.Out {
        return 0;
    }
    if xsv_xf == 1 {
        // TL_NB_XFEED=1: back to the feeder, on the fin ring (xsv_xf_pub)
        xsv_st[r] = XsvSt.Free;
        xe_st32(mem_sl(xsv_xf_shm(), XSV_XF_SH, XSV_XF_FQ + (xsv_xfp & (XSV_N - 1)) * 4, 4), r);
        xsv_xfp = wadd(xsv_xfp, 1);
        return 1;
    }
    let n = xsv_nfree;
    if n >= XSV_N {
        rt_fatal(70);
        return 0;
    }
    xsv_st[r] = XsvSt.Free;
    xsv_free[n] = r;
    xsv_nfree = n + 1;
    return 1;
}

// An OUT ref onto the queue's tail.
fn xsv_push(r: u64) -> u64 {
    if r >= XSV_N || xsv_st[r] != XsvSt.Out || wsub(xsv_qt, xsv_qh) >= XSV_N {
        return 0;
    }
    xsv_q[xsv_qt & (XSV_N - 1)] = r;
    xsv_qt = wadd(xsv_qt, 1);
    xsv_st[r] = XsvSt.Ready;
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
        if r < XSV_N && xsv_st[r] == XsvSt.Ready {
            xsv_st[r] = XsvSt.Out;
            xe_st32(out + n * 4, r);
            n = n + 1;
        }
    }
    return n;
}

fn xe_src_requeue(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_requeue(r);
        }
    }
    if r >= XSV_N || xsv_st[r] != XsvSt.Out || wsub(xsv_qt, xsv_qh) >= XSV_N {
        return 0;
    }
    xsv_qh = wsub(xsv_qh, 1);
    xsv_q[xsv_qh & (XSV_N - 1)] = r;
    xsv_st[r] = XsvSt.Ready;
    return 1;
}

fn xe_src_drop(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            return xsa_drop(r);
        }
    }
    if r >= XSV_N || xsv_st[r] != XsvSt.Out {
        return 0;
    }
    xsv_n_drop = wadd(xsv_n_drop, 1);
    if xsv_xf == 1 {
        let k = xsv_release(r);
        xsv_xf_pub();
        return k;
    }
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
    if r >= XSV_N || xsv_st[r] != XsvSt.Out {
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
    if xsv_xf == 1 {
        xsv_xf_pub();
    }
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
@span(p, n) fn xsv_v0_gas(p: u64, n: u64) -> Gas {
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
    if pr_hs[s] == 1 && mp_st[s] == MpState.Ok && pr_from != 0 {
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
        if load64(bufaddr(xsv_v0_w)) == IfRes.Ok {
            mem_copy(r + XR_SENDER, bufaddr(xsv_v0_w) + 8, 20);
            return 1;
        }
    }
    return 0;
}

// Mempool slot s (ring position q) into a new ref: 1 queued, 0 not taken
// (empty or over XBG_MAX bytes: counted, never proposed), 2 no free ref
// (or, over XSV_RAWC bytes, no free cell of the big store).
fn xsv_v0_take(q: u64, s: u64) -> u64 {
    let n = mp_len[s & (MP_N - 1)];
    if n == 0 || n > XBG_MAX {
        xsv_n_big = wadd(xsv_n_big, 1);
        return 0;
    }
    let c = XBG_NONE;
    if n > XSV_RAWC {
        c = xbg_take(n);
        if c == XBG_NONE {
            return 2;
        }
    }
    let r = xsv_alloc();
    if r == XSV_NONE {
        xbg_free(c);
        return 2;
    }
    let x = xe_src_rec(r);
    let i = 0;
    while i < 32 fuel 32 {
        store64(x + i * 8, 0);
        i = i + 1;
    }
    xr_set_len(x, n, 0);
    if c == XBG_NONE {
        store64(x + XR_RAW, (r & (XSV_N - 1)) * XSV_RAWC);
    } else {
        store64(x + XR_RAW, wadd(XR_RAW_BIG, c));
        xbg_own(c, r);
    }
    let raw = xe_src_raw(r, n);
    mem_copy(raw, mp_raw_of(s, n), n);
    let h = mp_hash_of(s);
    mem_copy(x + XR_HASH, h, 32);
    store64(x + XR_GAS, xsv_v0_gas(raw, n));
    store64(x + XR_VB, mp_vb_of(raw, n));        // its valid_before (0: none), for xe_pipe.tl xpp_expired
    store64(x + XR_POS, q);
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
    if xsv_xf == 1 {
        return xsv_xf_feed();
    }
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
        if mp_st[s] != MpState.Free {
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
                // admission's own record: with TL_XE_GOSSIP=1 a peer's
                // finalized block may hold its transaction (xe_src_adm.tl
                // xsa_gossip)
                if mh_xgone(x + XR_HASH) == 1 {
                    return 1;
                }
                if (xsa_gos == XsaGos.On || mh_xon == MhX.On) && mp_was_included(x + XR_HASH) == 1 {
                    return 1;
                }
                // with every mempool-file line at every validator (xe_in.tl
                // xin_mf_take) a peer's unfinalized block under the parent
                // may hold it (node/pr_held.tl mh_xheld)
                if mh_xheld(x + XR_HASH) == 1 {
                    return 2;
                }
                return 0;
            }
            q = m - 1;
        }
    }
    let s = mp_slot(q);
    if mp_st[s] == MpState.Free || mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 0 {
        return 1;
    }
    mh_enabled();
    if mh_held(s) == 1 {
        return 2;
    }
    return 0;
}

// The sweep's test (xe_src_sweep) for popped ref r: 1 when it is an
// admission record a finalized block included (with xe_in.tl xin_mf_take
// every validator pools every line, so most of a pool's records go in the
// others' blocks), 2 when its valid_before is past (before now_s: no block
// can include it), else 0.
// xe_src_sweep's prefetch for ref r (a hint, nothing read past what
// xe_src_fgone reads): k 0 its record's line, 1 its held mark (the record's
// hash read: the line k 0 asked for).
fn xe_src_pf(r: u64, k: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 && mh_xon == MhX.On && xsa_mpos(r) == 0 && xsa_ixed(r) == 0 {
            let x = xe_src_rec(r);
            if k == 0 {
                prefetch(x + XR_HASH);
            } else {
                mh_xpf(x + XR_HASH);
            }
        }
    }
    return 0;
}

// xe_pipe.tl xe_sel_take's prefetch, ahead of its pops (a hint, as the
// sweep's xe_src_pf): the record line of the ref d past the queue's head,
// the final mark of the one d / 2 past it, whose line came d / 2 pops ago.
// The selection's xe_src_gone asks mh_xgone for each ref it pops, a miss
// in mh_xk for nearly every one (~2.5% of the leader's thread at n4 RATE
// 300000) when nothing asked for it before.
fn xe_src_ahead(d: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 && mh_xon == MhX.On {
            let a = xsa_peek(d);
            if a < XSA_N {
                prefetch(xe_src_rec(a) + XR_HASH);
                xsa_pf(a);
            }
            let b = xsa_peek(d / 2);
            if b < XSA_N && xsa_mpos(b) == 0 {
                mh_xpf(xe_src_rec(b) + XR_HASH);
            }
        }
    }
    return 0;
}

fn xe_src_fgone(r: u64, now_s: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 && mh_xon == MhX.On && xsa_mpos(r) == 0 {
            // an indexed ref from xe_src_adm.tl's per-ref arrays (its
            // record and mark not read)
            let g = xsa_fgone(r, now_s);
            if g != 3 {
                return g;
            }
            let x = xe_src_rec(r);
            // the final mark alone (its probe the one xe_src_pf
            // prefetched): every finalized block's hashes are marked
            // (voter.tl's mh_xfinal) and kept MH_XKEEP blocks, where the
            // mempool's included ring (MP_INC) holds about two of xe's
            // blocks, so its lookup (a miss, for each of the ~45k refs a
            // sweep keeps) found nothing more; a ref a mark missed stays
            // queued and the selection's xe_src_gone asks both
            if mh_xgone(x + XR_HASH) == 1 {
                return 1;
            }
            let vb = load64(x + XR_VB);
            if vb != 0 && vb < now_s {
                return 2;
            }
        }
    }
    return 0;
}

// After each finalization (xe_pipe.tl xe_fin_note) with xe_in.tl
// xin_mf_take: the ready queue walked from its head, its refs a finalized
// block included freed and the expired ones dropped, the others back at
// the head in their order, until XSV_SWK refs in a row stayed (the
// included ones are the oldest: a block takes its leader's oldest) or
// XSV_SWN were walked. So a validator that leads one height in four does
// not carry the others' three blocks of transactions to its next
// selection (whose walk is XSV_N refs at most) or let them expire there.
// The refs freed or dropped.
// The finalized block of digest d32: its queued refs marked dead for the
// sweep (xe_src_adm.tl xsa_fmark), from xe_pipe.tl xe_fin_note.
@span(d32, 32) fn xe_src_fmark(d32: u64) -> u64 {
    if XSV_ADM == 1 {
        return xsa_fmark(d32);
    }
    return 0;
}

const XSV_SWN = 131072;              // refs a sweep walks at most (XSV_N)
const XSV_SWK = 4096;                // refs in a row kept that end it
const XSV_SWB = 524288;              // XSV_SWN * 4
const XSV_SWP = 32;                  // refs a sweep pops at a time (their lookups prefetched)
const XSV_SWPB = 128;                // XSV_SWP * 4
var xsv_one: [u8; 8];
var xsv_swp: [u8; XSV_SWPB];         // the popped refs (u32)
var xsv_sw: [u8; XSV_SWB];           // the kept refs (u32), back to the head
var xsv_n_sweep: u64;                // refs the sweeps freed
var xsv_n_swx: u64;                  // and dropped as expired
fn xe_src_sweep() -> u64 {
    if XSV_ADM == 0 || mh_xon != MhX.On {
        return 0;
    }
    let now_s = imp_now_ms() / 1000;
    let n = 0;
    let kept = 0;
    let run = 0;
    let c = 0;
    let it = 0;
    while it < XSV_SWN && c < XSV_SWN && run < XSV_SWK fuel XSV_SWN {
        it = it + 1;
        // XSV_SWP refs at a time: their records, then their held marks, on
        // their way before each is asked (records of admission's slab and
        // marks of node/pr_held.tl's 16 MiB tables: a miss each)
        let m = xe_src_pop(XSV_SWP, bufaddr(xsv_swp));
        if m == 0 || m > XSV_SWP {
            break;
        }
        c = wadd(c, m);
        let i = 0;
        while i < m && i < XSV_SWP fuel XSV_SWP {
            xe_src_pf(xe_ld32(mem_sl(bufaddr(xsv_swp), XSV_SWPB, wmul(i, 4), 4)), 0);
            i = i + 1;
        }
        let i1 = 0;
        while i1 < m && i1 < XSV_SWP fuel XSV_SWP {
            xe_src_pf(xe_ld32(mem_sl(bufaddr(xsv_swp), XSV_SWPB, wmul(i1, 4), 4)), 1);
            i1 = i1 + 1;
        }
        let i2 = 0;
        while i2 < m && i2 < XSV_SWP fuel XSV_SWP {
            let rp = mem_sl(bufaddr(xsv_swp), XSV_SWPB, wmul(i2, 4), 4);
            let r = xe_ld32(rp);
            let g = 0;
            if run < XSV_SWK {
                g = xe_src_fgone(r, now_s);    // (past the end: kept, back in order)
            }
            if g == 1 {
                xe_st32(bufaddr(xsv_one), r);
                xe_src_fin(bufaddr(xsv_one), 1);
                n = wadd(n, 1);
                run = 0;
            } else if g == 2 {
                xe_src_drop(r);
                xsv_n_swx = wadd(xsv_n_swx, 1);
                n = wadd(n, 1);
                run = 0;
            } else if kept < XSV_SWN {
                xe_st32(mem_sl(bufaddr(xsv_sw), XSV_SWB, wmul(kept, 4), 4), r);
                kept = kept + 1;
                run = wadd(run, 1);
            }
            i2 = i2 + 1;
        }
    }
    let k = kept;
    if k > XSV_SWN {
        k = XSV_SWN;
    }
    while k > 0 fuel XSV_SWN {
        k = k - 1;
        xe_src_requeue(xe_ld32(mem_sl(bufaddr(xsv_sw), XSV_SWB, wmul(k, 4), 4)));
    }
    xsv_n_sweep = wadd(xsv_n_sweep, n);
    return n;
}

// A dropped ref's mempool entry, when its slot still holds it, dropped
// from the mempool too (it failed in XSV_TRIES of xe's blocks).
fn xsv_v0_unpool(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let s = mp_slot(load64(x + XR_POS));
    if mp_st[s] != MpState.Free && mem_eq(mp_hash_of(s), x + XR_HASH, 32) == 1 {
        mp_drop(s);
    }
    return 0;
}

// ---- TL_NB_XFEED=1: the offline builder's admission off L (prefix xsv_xf) ----
// drivers/node_build_xe.tl's feeder process (nb_xf_start, forked before the
// clock) does what the v0 feed and the mempool's add did on L for each input
// transaction, as the node's front workers and admission process do (xe_in.tl):
// a free ref, its record (as xsv_v0_take: length, raw bytes copied to its cell,
// keccak256 hash, gas, valid_before, XR_POS its input index, no sender), then
// the ref on the ready ring; L's feed (xe_src_v0_feed) takes the ready ring
// onto its queue and L's releases (finalized, dropped) go back on the fin ring,
// which the feeder reaps into its own free stack. The slabs are shared
// (xsv_init). Raws over a cell are skipped (counted @8), so are empty ones;
// no dedupe (the bench's inputs are distinct). Shared words: @0 ready refs
// published, @8 skipped, @16 done, @24 inputs seen (both the feeder's), @128
// fin refs published, @32 ready refs taken (L's); the ready ring u32[XSV_N] at XSV_XF_RQ, the fin
// ring at XSV_XF_FQ. Each word has one writer; x86 TSO, payload stored before
// the index word (src-tl/xe/xe_ring.tl).
const XSV_XF_SH = 1052672;           // 4096 + 8 * XSV_N
const XSV_XF_RQ = 4096;
const XSV_XF_FQ = 528384;            // XSV_XF_RQ + 4 * XSV_N
var xsv_xf: u64;                     // 0 off, 1 L's side, 2 the feeder's
var xsv_xsh: u64;                    // the shared words and rings
var xsv_xlt: u64;                    // L: ready refs taken
var xsv_xfp: u64;                    // L: fin refs written (published by xsv_xf_pub)
var xsv_xfc: u64;                    // feeder: fin refs reaped
var xsv_xfr: u64;                    // feeder: ready refs written (published by xsv_xf_pubr)
var xsv_xf_lim: u64;                 // L: ready refs it may have taken so far (the bench's arrivals, FEED a block; 0 no limit)
var xsv_xf_ahd: u64;                 // feeder: ready refs it keeps written past L's taken (@32), so they are still in cache when L takes them

@span(return, XSV_XF_SH) fn xsv_xf_shm() -> u64 {
    if xsv_xsh == 0 {
        exit(70);
    }
    return xsv_xsh;
}

// L, before the feeder's fork: the shared slabs and words; 1 when a mapping
// failed (the driver halts).
fn xsv_xf_init() -> u64 {
    xsv_xf = 1;
    xsv_init();
    xsv_xsh = xo_map(XSV_XF_SH, 0);
    if xsv_xsh == 0 || xsv_rawsh == 0 {
        return 1;
    }
    return 0;
}

// Shared word at off (one of the header's).
fn xsv_xf_w(off: u64) -> u64 {
    return load64(mem_sl(xsv_xf_shm(), XSV_XF_SH, off & 4088, 8));
}

fn xsv_xf_set(off: u64, v: u64) -> u64 {
    store64(mem_sl(xsv_xf_shm(), XSV_XF_SH, off & 4088, 8), v);
    return 0;
}
unitless xsv_xf_w.off "a byte offset into the shared header page (one of its words), not a quantity";
unitless xsv_xf_set.off "a byte offset into the shared header page (one of its words), not a quantity";

// L: the fin refs written so far, published.
fn xsv_xf_pub() -> u64 {
    return xsv_xf_set(128, xsv_xfp);
}

// L: the published ready refs onto the queue: the number.
fn xsv_xf_feed() -> u64 {
    let sh = xsv_xf_shm();
    let p = xsv_xf_w(0);
    if xsv_xf_lim != 0 && p > xsv_xf_lim {
        p = xsv_xf_lim;
    }
    let k = 0;
    let c = 0;
    while xsv_xlt < p && c < XSV_N fuel XSV_N {
        c = c + 1;
        let r = xe_ld32(mem_sl(sh, XSV_XF_SH, XSV_XF_RQ + (xsv_xlt & (XSV_N - 1)) * 4, 4)) & (XSV_N - 1);
        xsv_xlt = wadd(xsv_xlt, 1);
        if xsv_st[r] == XsvSt.Free {
            xsv_st[r] = XsvSt.Out;
            xsv_try[r] = 0;
            k = wadd(k, xsv_push(r));
        }
    }
    xsv_n_in = wadd(xsv_n_in, k);
    xsv_xf_set(32, xsv_xlt);
    return k;
}

// L: 1 when a ready ref L may take is published, or one is queued.
fn xsv_xf_any() -> u64 {
    if xsv_qh != xsv_qt {
        return 1;
    }
    let p = xsv_xf_w(0);
    if xsv_xf_lim != 0 && p > xsv_xf_lim {
        p = xsv_xf_lim;
    }
    if p > xsv_xlt {
        return 1;
    }
    return 0;
}

// L: input transactions no block has taken yet (published and not taken,
// or queued; 1 at least while the feeder runs): 0 ends the bench's loop as
// an empty mempool ends the default node's (the last block's refs, still
// out until a next proposal's finalization poll, need no block of their own).
fn xsv_xf_todo() -> u64 {
    if xsv_xf != 1 {
        return 0;
    }
    let n = wadd(wsub(xsv_xf_w(0), xsv_xlt), wsub(xsv_qt, xsv_qh));
    if xsv_xf_w(16) == 0 && n == 0 {
        return 1;
    }
    return n;
}

// Feeder: the ready refs written so far, published.
fn xsv_xf_pubr() -> u64 {
    return xsv_xf_set(0, xsv_xfr);
}

// Feeder: L's published fin refs back on the free stack: the number.
fn xsv_xf_reap() -> u64 {
    let sh = xsv_xf_shm();
    let p = xsv_xf_w(128);
    let k = 0;
    let c = 0;
    while xsv_xfc < p && c < XSV_N fuel XSV_N {
        c = c + 1;
        let r = xe_ld32(mem_sl(sh, XSV_XF_SH, XSV_XF_FQ + (xsv_xfc & (XSV_N - 1)) * 4, 4)) & (XSV_N - 1);
        xsv_xfc = wadd(xsv_xfc, 1);
        k = wadd(k, xsv_release(r));
    }
    return k;
}

// Feeder: the n raw bytes at p (input index pos) into a new ref on the ready
// ring (unpublished): 1, 0 skipped (empty or over a cell), 2 no free ref
// (or xsv_xf_ahd written past L's taken).
@span(p, n) fn xsv_xf_take(p: u64, n: u64, pos: u64) -> u64 {
    if n == 0 || n > XSV_RAWC {
        return 0;
    }
    if xsv_xf_ahd != 0 && wsub(xsv_xfr, xsv_xf_w(32)) >= xsv_xf_ahd {
        return 2;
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
    xr_set_len(x, n, 0);
    store64(x + XR_RAW, (r & (XSV_N - 1)) * XSV_RAWC);
    let raw = xe_src_rawc(r, n);
    mem_copy(raw, p, n);
    keccak256(raw, n, x + XR_HASH);
    store64(x + XR_GAS, xsv_v0_gas(raw, n));
    store64(x + XR_VB, mp_vb_of(raw, n));
    store64(x + XR_POS, pos);
    xr_set_colf(x, XR_NOCOL, XR_NOCOL, 0);
    xr_set_idx(x, XR_NOIDX, XR_NOIDX);
    xe_st32(mem_sl(xsv_xf_shm(), XSV_XF_SH, XSV_XF_RQ + (xsv_xfr & (XSV_N - 1)) * 4, 4), r);
    xsv_xfr = wadd(xsv_xfr, 1);
    return 1;
}
