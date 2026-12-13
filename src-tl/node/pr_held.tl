// The transactions of the unfinalized blocks a build stands on, skipped by
// the selection without a state read (W4, from the AWS always-gossip runs
// 46123986949 / 46123955563).
//
// Why: a leader builds on its parent as soon as the parent is notarized,
// before it is finalized (P n+1 comes before F n in every validator's log,
// and in a lone validator's), and a block's transactions leave the pool
// only at its finalization (mempool.tl mp_seen: a block only verified may
// still be nullified). With every transaction gossiped to every validator
// (TL_GOSSIP_DEEP=0) each pool holds all of the parent's, which arrived
// first, so each selection walked them all and propose.tl pr_seen read
// each one's replay hash in the parent state (an overlay sload on disk3)
// only to skip it: 10-13k a build, select 28 -> 47-50 ms a block,
// build_expired 250-395k a phase.
//
// How: when a block is kept as a candidate its transactions' pool slots are
// marked with it, in the loops that already find them: a peer's block in
// voter.tl vt_mempool_hints (its verification looks every hash up with
// mp_find for the sender hints), our own in pr_hx.tl pr_hx_seal (slot
// pr_sel[k] holds transaction k). A mark is the block's number and digest
// key and the entry's hash key, so a slot reused by another transaction
// carries no mark. The selection (propose.tl pr_seen, one line) asks
// mh_held first: once per selection mh_anc walks from the parent
// (imp_p_hash, what pr_at_parent applied) to the finalized tip through
// vt_par and keeps each unfinalized ancestor's digest key by height; an
// entry marked with one of them is in the parent's chain, so its replay
// hash is seen there (pr_try already dropped it when expired) and pr_seen
// answers 1 without reading state. Nothing else changes: it is still
// skipped and kept (the parent may be nullified), and leaves the pool at
// the finalization as before. A mark of a block not on the chain (a
// sibling, a nullified proposal) never matches, so the state read decides
// as before.
//
// Serial cost: one store per transaction already looked up, and one walk
// of the unfinalized chain per selection. TL_PURGE=0 turns it off (the
// tests' canary: every such entry read again). Names mh_.

@deterministic;

const MH_D = 64;                   // unfinalized ancestors tracked (deeper ones read state)
var mh_k: [u8; 16] = "TL_PURGE=";
// TL_MH: Unread yet, then Off or On (read once).
machine MhOn {
    Unread, Off = 1, On = 2;
    Unread -> Off;
    Off -> On;
    Off -> Off;
    On -> On;
    On -> Off;                     // the disk3 build worker turns the marks off (L's)
}
var mh_on: MhOn;                    // 0 not read yet, 1 off, 2 on
var mh_num: [u64; MP_N];           // per pool slot: the last kept block holding it (0 none),
var mh_dk: [u64; MP_N];            // that block's digest key (first 8 bytes)
var mh_hk: [u64; MP_N];            // and the slot's hash key (mp_h64) when marked
var mh_cnum: u64;                  // the block mh_mark marks with (0 none)
var mh_cdk: u64;
var mh_bid: u64;                   // pr_bid + 1 of the selection mh_adk was walked for
var mh_base: u64;                  // the finalized tip's number then
var mh_n: u64;                     // ancestors in mh_adk (0 none, or the walk failed)
var mh_adk: [u64; MH_D];           // the digest key of the ancestor at height mh_base + 1 + i
var mh_wd: [u8; 32];               // the walk's digest
var vt_n_mh_blk: u64;              // blocks whose transactions were marked
var vt_n_mh_mark: u64;             // pool entries marked
var vt_n_mh_skip: u64;             // selection: entries skipped as an ancestor's, no state read

fn mh_enabled() -> u64 {
    if mh_on == MhOn.Unread {
        mh_on = MhOn.Off;
        if mp_env_flag(bufaddr(mh_k), 9) != 0 {
            mh_on = MhOn.On;
        }
    }
    if mh_on == MhOn.On {
        return 1;
    }
    return 0;
}

// The next mh_mark calls mark entries with the block of digest d32 and
// number num.
@span(d32, 32) fn mh_begin(d32: u64, num: u64) -> u64 {
    mh_cnum = 0;
    if mh_enabled() == 0 {
        return 0;
    }
    mh_cnum = num;
    mh_cdk = mp_key(d32);
    vt_n_mh_blk = wadd(vt_n_mh_blk, 1);
    return 0;
}

// Pool slot s (MP_NONE: not pooled) holds a transaction of mh_begin's block.
fn mh_mark(s: u64) -> u64 {
    if mh_cnum == 0 || s >= MP_N {
        return 0;
    }
    if mp_st[s] == MpState.Free {
        return 0;
    }
    mh_num[s] = mh_cnum;
    mh_dk[s] = mh_cdk;
    mh_hk[s] = mp_h64[s];
    vt_n_mh_mark = wadd(vt_n_mh_mark, 1);
    return 0;
}

// Our own block, sealed from pr_sel (pr_hx.tl pr_hx_seal, its digest at
// d32, the block decoded in slot 0): its entries marked. Not a deferred
// seal's provisional digest (no chain ever holds it).
@span(d32, 32) fn mh_seal(d32: u64) -> u64 {
    if imp_b_defer == 1 || mp_on == MpWatch.Off {
        return 0;
    }
    mh_begin(d32, imp_u(fld(0, 0), I_NUMBER));
    let n = pr_nsel;
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        mh_mark(pr_sel[k]);
        k = k + 1;
    }
    return 0;
}

// The unfinalized chain under this selection's parent: mh_adk by height,
// mh_n its length, 0 unless the walk from imp_p_hash reaches the tip
// through consecutive heights.
fn mh_anc() -> u64 {
    mh_bid = wadd(pr_bid, 1);
    mh_n = 0;
    if vt_have_tip == 0 || imp_p_on == 0 {
        return 0;
    }
    let base = vt_tip_num;
    mh_base = base;
    mem_copy(bufaddr(mh_wd), imp_p_hash, 32);
    let top = 0;
    let i = 0;
    while i < MH_D fuel MH_D {
        if mem_eq(bufaddr(mh_wd), bufaddr(vt_tip), 32) == 1 {
            if i > 0 && top >= i && top - i == base {
                mh_n = i;
            }
            return 0;
        }
        let s = vt_find(bufaddr(mh_wd));
        if s >= VT_N {
            return 0;
        }
        let h = vt_num[s];
        if i == 0 {
            top = h;
        }
        if h <= base || i > top || h != top - i {
            return 0;
        }
        let d = h - base;
        if d == 0 || d > MH_D {
            return 0;
        }
        mh_adk[d - 1] = mp_key(bufaddr(mh_wd));
        mem_copy(bufaddr(mh_wd), bufaddr(vt_par) + s * 32, 32);
        i = i + 1;
    }
    return 0;
}

// propose.tl pr_seen: 1 when entry s is a transaction of an unfinalized
// ancestor of the parent (so its replay hash is seen there), without
// reading state; 0 to read it.
fn mh_held(s: u64) -> u64 {
    if mh_on != MhOn.On || s >= MP_N {
        return 0;
    }
    let n = mh_num[s];
    if n == 0 {
        return 0;
    }
    if mh_bid != wadd(pr_bid, 1) {
        mh_anc();
    }
    let base = mh_base;
    if n <= base {
        return 0;
    }
    let d = n - base;
    if d == 0 || d > mh_n || d > MH_D {
        return 0;
    }
    if mh_adk[d - 1] != mh_dk[s] || mh_hk[s] != mp_h64[s] {
        return 0;
    }
    vt_n_mh_skip = wadd(vt_n_mh_skip, 1);
    return 1;
}

// ---- admission's records by hash (prefix mh_x) ----
// With xe's intake taking the node input's mempool file (xe_in.tl
// xin_mf_take: every line to every validator), a transaction a peer's block
// holds is also in each other validator's admission pool, as a record with
// no mempool slot, so neither the marks above nor the mempool's included
// set see it in time: a leader whose parent was that unfinalized block
// selected it again (the kernel refused it, the block came out empty: 205
// of 385 in the n4 run of Dec 11 2026), and a validator that leads one
// height in four kept the others' transactions until they expired. Here
// each verified block's transaction hashes (voter.tl vt_sv_held and
// vt_vs_hints, as they are kept for its finalization) are marked by hash,
// and final once the block is finalized (mh_xfinal, before xe_fin_note:
// by its height's entry, else each marked again), in a table of MH_XN cells probed MH_XP from the hash's
// first 8 bytes (wrapping). xe's selection asks (xe_src.tl xe_src_gone) for an
// admission record: final (mh_xgone): freed; else an unfinalized ancestor
// of the parent's (mh_xheld, as mh_held for a pool slot): held, back to
// the queue's head after the selection (proposed again if that block is
// nullified). A final mark is kept MH_XKEEP blocks past its finalization
// (the queue's sweep after each finalization frees what it covers,
// xe_src.tl xe_src_sweep); an unfinalized one until its height is
// finalized. A probe with no reusable cell overwrites its home (counted:
// that transaction is selected as before, and the kernel refuses it).
const MH_XN = 2097152;             // cells (a power of two)
const MH_XP = 16;                  // a probe's cells
const MH_XKEEP = 8;                // blocks a final mark outlives its finalization
const MH_XPFD = 8;                 // hashes ahead whose probe cells mh_xblock and mh_xfinal prefetch (mh_xpf)
// On once xe_in.tl xin_mf_take took the mempool file (for the life of the
// process).
machine MhX {
    Off, On;
    Off -> On;
    On -> On;
}
var mh_xon: MhX;
var mh_xk: [u64; 2097152];         // the hash's first 8 bytes (0 free)
// Each cell's mark as one 16-byte pair, one line (it was three tables, a
// miss each): word 2c the block's number, | MH_XFZ when marked final one
// by one (mh_xfinal's slow path), word 2c + 1 its digest key.
const MH_XFZ = 9223372036854775808;   // 1 << 63
const MH_XMM = 4194303;            // 2 * MH_XN - 1
var mh_xm: [u64; 4194304];
// Finalized blocks by height (mh_xfinal): a mark of block num, digest key
// dk, is final when mh_fnum[num % MH_FR] == num and mh_fdk[..] == dk. A
// block every hash of which mh_xblock marked (mh_bnum, mh_bdk, mh_bcnt by
// height), none of those marks overwritten by another block's since
// (mh_dirty[num % MH_FR] != num), finalizes by that one entry instead of
// each of its ~32k hashes probed and marked again (1.7% of the consensus
// thread, perf n4 at 270k, Dec 13 2026).
const MH_FR = 256;                 // heights kept (a power of two)
var mh_fnum: [u64; 256];
var mh_fdk: [u64; 256];
var mh_bnum: [u64; 256];
var mh_bdk: [u64; 256];
var mh_bcnt: [u64; 256];
var mh_dirty: [u64; 256];
var vt_n_mhx_mark: u64;            // hashes marked (verified blocks)
var vt_n_mhx_fin: u64;             // and marked final one by one
var vt_n_mhx_fast: u64;            // blocks finalized by their entry alone
var vt_n_mhx_over: u64;            // marks that overwrote a live cell
var vt_n_mhx_skip: u64;            // selection: admission records held

@total @span(h32, 32) fn mh_xkey(h32: u64) -> u64 {
    let k = load64(h32);
    if k == 0 {
        k = 1;
    }
    return k;
}

// Cell c's block number and digest key.
@total fn mh_xnum_at(c: u64) -> u64 {
    return mh_xm[((c & (MH_XN - 1)) * 2) & MH_XMM] & (MH_XFZ - 1);
}
@total fn mh_xdk_at(c: u64) -> u64 {
    return mh_xm[((c & (MH_XN - 1)) * 2 + 1) & MH_XMM];
}

// 1 when cell c's mark is of a finalized block.
@total fn mh_xfin_at(c: u64) -> u64 {
    let w = mh_xm[((c & (MH_XN - 1)) * 2) & MH_XMM];
    if (w & MH_XFZ) != 0 {
        return 1;
    }
    if w == 0 {
        return 0;
    }
    let f = w & (MH_FR - 1);
    if mh_fnum[f] == w && mh_fdk[f] == mh_xdk_at(c) {
        return 1;
    }
    return 0;
}

// The cell holding hash key k, else MH_XN.
fn mh_xfind(k: u64) -> u64 {
    let i = k & (MH_XN - 1);
    let j = 0;
    while j < MH_XP fuel MH_XP {
        let c = (i + j) & (MH_XN - 1);
        if mh_xk[c] == k {
            return c;
        }
        j = j + 1;
    }
    return MH_XN;
}

// Cell c (in use) free to take with the finalized tip at fin: a final mark
// MH_XKEEP blocks old, or an unfinalized one at a height already finalized.
fn mh_xreuse(c: u64, fin: u64) -> u64 {
    let n = mh_xnum_at(c);
    if mh_xfin_at(c) == 1 {
        if wadd(n, MH_XKEEP) < fin {
            return 1;
        }
        return 0;
    }
    if n <= fin {
        return 1;
    }
    return 0;
}

// Hash h32 is a transaction of block num (digest key dk), finalized when
// fz is 1.
@span(h32, 32) fn mh_xput(h32: u64, num: u64, dk: u64, fz: u64) -> u64 {
    let k = mh_xkey(h32);
    let i = k & (MH_XN - 1);
    let fin = vt_tip_num;
    let at = MH_XN;
    let j = 0;
    while j < MH_XP fuel MH_XP {
        let c = (i + j) & (MH_XN - 1);
        if mh_xk[c] == k {
            at = c;
            break;
        }
        if at >= MH_XN {
            if mh_xk[c] == 0 {
                at = c;
            } else if mh_xreuse(c, fin) == 1 {
                at = c;
            }
        }
        j = j + 1;
    }
    if at >= MH_XN {
        // none reusable: the oldest final mark of the probe, else its
        // oldest mark
        at = i;
        let atf = MH_XN;
        let bf = 18446744073709551615;
        let ba = 18446744073709551615;
        let q = 0;
        while q < MH_XP fuel MH_XP {
            let c = (i + q) & (MH_XN - 1);
            let cn = mh_xnum_at(c);
            if mh_xfin_at(c) == 1 {
                if cn < bf {
                    bf = cn;
                    atf = c;
                }
            } else if cn < ba {
                ba = cn;
                at = c;
            }
            q = q + 1;
        }
        if atf < MH_XN {
            at = atf;
        }
        vt_n_mhx_over = wadd(vt_n_mhx_over, 1);
    }
    let af = mh_xfin_at(at);
    if mh_xk[at] == k && af == 1 && fz == 0 {
        return 0;                    // finalized already: a later block holding it is refused
    }
    // another block's live mark overwritten: that block, finalized,
    // marks its hashes one by one (mh_xfinal)
    let vn = mh_xnum_at(at);
    if mh_xk[at] != 0 && af == 0 && vn > fin && (vn != num || mh_xdk_at(at) != dk) {
        mh_dirty[vn & (MH_FR - 1)] = vn;
    }
    let mi = ((at & (MH_XN - 1)) * 2) & MH_XMM;
    mh_xk[at] = k;
    if fz == 1 {
        mh_xm[mi] = num | MH_XFZ;
    } else {
        mh_xm[mi] = num & (MH_XFZ - 1);
    }
    mh_xm[(mi + 1) & MH_XMM] = dk;
    return 0;
}

// Hash h32's probe cells on their way (a hint: nothing read or faulted):
// mh_xput reads its key cells and the marks of those in use and writes
// one cell of each table, each a miss in tables of 16 and 32 MiB, ~32k
// hashes a block (its marks after the vote).
@span(h32, 32) fn mh_xpf(h32: u64) -> u64 {
    let i = mh_xkey(h32) & (MH_XN - 1);
    mh_pf(mh_xk, i);
    mh_pf(mh_xk, wadd(i, 8));
    mh_pf(mh_xm, wmul(i, 2));
    return 0;
}

// Word i of the table at a on its way (a passes a global array's address).
@total fn mh_pf(a: u64, i: u64) -> u64 {
    prefetch(wadd(a, wmul(8, i)));
    return 0;
}

// The first n hashes of mempool.tl's current kept slot (mp_hxp) are block
// num's, of digest d32: marked (a no-op unless mh_xon), and the block
// kept by height as marked whole (mh_xfinal's fast path).
@span(d32, 32) fn mh_xblock(d32: u64, num: u64, n: u64) -> u64 {
    if mh_xon != MhX.On || mh_enabled() == 0 || num == 0 {
        return 0;
    }
    let dk = mp_key(d32);
    let b = num & (MH_FR - 1);
    if mh_bnum[b] == num && mh_bdk[b] != dk {
        mh_dirty[b] = num;           // a sibling's marks over the other's
    }
    let k = 0;
    while k < n && k < MP_HXN fuel MP_HXN {
        let ka = wadd(k, MH_XPFD);
        if ka < n && ka < MP_HXN {
            mh_xpf(mp_hxp(ka));
        }
        mh_xput(mp_hxp(k), num, dk, 0);
        k = k + 1;
    }
    mh_bnum[b] = num;
    mh_bdk[b] = dk;
    mh_bcnt[b] = k;
    vt_n_mhx_mark = wadd(vt_n_mhx_mark, k);
    return 0;
}

// node/voter.tl: block num of digest d32 finalized, its hashes still kept
// (mempool.tl mp_hx, its finalization's): kept by height as finalized,
// and, unless mh_xblock marked them all and none was overwritten since,
// each marked final.
@span(d32, 32) fn mh_xfinal(d32: u64, num: u64) -> u64 {
    if mh_xon != MhX.On || num == 0 {
        return 0;
    }
    let dk = mp_key(d32);
    let b = num & (MH_FR - 1);
    mh_fnum[b] = num;
    mh_fdk[b] = dk;
    let s = mp_hx_find(d32);
    if s >= MP_HXR {
        return 0;
    }
    mp_hx_c = s;
    let n = mp_hx_n[s & 7];
    if mh_bnum[b] == num && mh_bdk[b] == dk && mh_bcnt[b] == n && mh_dirty[b] != num {
        vt_n_mhx_fast = wadd(vt_n_mhx_fast, 1);
        return 0;
    }
    let k = 0;
    while k < n && k < MP_HXN fuel MP_HXN {
        let ka = wadd(k, MH_XPFD);
        if ka < n && ka < MP_HXN {
            mh_xpf(mp_hxp(ka));
        }
        mh_xput(mp_hxp(k), num, dk, 1);
        k = k + 1;
    }
    vt_n_mhx_fin = wadd(vt_n_mhx_fin, k);
    return 0;
}

// xe_src.tl: 1 when a finalized block holds the transaction of hash h32.
@span(h32, 32) fn mh_xgone(h32: u64) -> u64 {
    if mh_xon != MhX.On {
        return 0;
    }
    let at = mh_xfind(mh_xkey(h32));
    if at < MH_XN && mh_xfin_at(at) == 1 {
        return 1;
    }
    return 0;
}

// xe_src.tl xe_src_gone: 1 when the transaction of hash h32 (an admission
// record's) is one of an unfinalized ancestor of this selection's parent,
// as mh_held answers for a pool slot.
@span(h32, 32) fn mh_xheld(h32: u64) -> u64 {
    if mh_xon != MhX.On || mh_on != MhOn.On {
        return 0;
    }
    let at = mh_xfind(mh_xkey(h32));
    if at >= MH_XN || mh_xfin_at(at) == 1 {
        return 0;
    }
    if mh_bid != wadd(pr_bid, 1) {
        mh_anc();
    }
    let n = mh_xnum_at(at);
    let base = mh_base;
    if n <= base {
        return 0;
    }
    let d = n - base;
    if d == 0 || d > mh_n || d > MH_D {
        return 0;
    }
    if mh_adk[d - 1] != mh_xdk_at(at) {
        return 0;
    }
    vt_n_mhx_skip = wadd(vt_n_mhx_skip, 1);
    return 1;
}
