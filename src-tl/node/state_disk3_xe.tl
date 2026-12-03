// state_disk3_xe.tl: disk3's cold tier for the in-memory execution engine
// xe (docs/engine/xe_state_iface.md "The cold tier", docs/engine/disk3.md
// section 13): xe's xc_ seam over the record table and datadir v2, and the
// d3_* calls xe's leader L makes around it. Linked only into xe's builds
// (D3_XE=1 in node/sources.sh, with src-tl/xe/xe_st.tl); without it the
// stager's xe call is node/state_disk3_xestub.tl's.
//
// L is the record table's one owner (V3Own), r3's one producer (R3Prod) and
// the stager's one publisher; xe's shards touch none of them. xe's key table
// and write-set ring (xe_st.tl, mapped by xs_open before anything forks) are
// read through xe_st.tl's accessors by kid and ring index, here and in the
// forked stager.
//
//   keys      xc_fill / d3_fill_ahead: a key's committed value, its entry made
//             resident (admission's batch, or the miss path) and marked
//             xe-owned (store/v3_rt.tl v3t_xo_*: never evicted while marked,
//             a forked reader's miss); d3_release / d3_release_acct: the final
//             committed value back into the entry, the mark cleared, once the
//             key's last write is finalized. d3_read: the committed value at a
//             pinned epoch, never inserting.
//   r3        d3_r3_range streams entries as they become final (a slice),
//             xc_block the rest of a block's range, xc_undo a range's old
//             values last first (a fork switch; re-apply with xc_block): slots
//             as r3_slot by the key table's hashed keys, an account group
//             (ABAL, ANONCE, ACH, then ACC whenever its commitment is nonzero
//             or changed) as one r3_acct (ACH zero: r3_delacct), DEL as
//             r3_delacct. A group without ACC has commitment zero
//             (docs/engine/xe_state_iface.md "Kinds"), in r3 and in the
//             stager alike. An undone DEL rebuilds the account
//             (its storage from the store and the path). d3_xe_close /
//             d3_xe_root close r3's block and take its root, storage roots
//             and bucket records (kept for the commit).
//   blocks    d3_block_ws(d32, parent32, off, n): the block's range, digest,
//             parent and last close; bookkeeping only. d3_ws_of, d3_xe_drop,
//             d3_commit: the block's entry (its range with r3's root, storage
//             roots and records) to the stager, which stages the range from
//             xe's ring and key table itself (d3e_stx_stage); the table's
//             epoch moves; a destroy zeroes the account's resident slot
//             entries.
//   fv        d3_fv_open, d3_fv_post, d3_fv_take (L) and d3_fv_serve /
//             d3_fv_loop (a forked reader): the committed values of keys
//             L will fill read ahead in a forked process holding a reader
//             slot and handed to L in shared memory, so L only probes,
//             checks the epoch rule and inserts (no device read on L);
//             d3_fill_ahead takes them first, the old paths stay behind.
//   watermark d3_xe_committed: the newest block the stager finalized (each
//             was closed by r3 before its commit), for xs_set_committed. xe
//             keeps a committed block's ring range and its kids until then.
//
// Exits: 77 a call outside the contract (site in the message), 74 r3.
//
// Checked.

use std::bytes;

@deterministic;

const D3E_FE = 128;                // d3_fill_ahead's answer per key: v3t_rd_a's layout (exists @0 | nonce @8 | balance @16 | code hash @48 | cc @80) or a slot's value @0
const D3E_OV = 1040;               // pending blocks
const D3E_NONE = 18446744073709551615;
const D3E_E = 77;
const D3E_RR = 1024;               // roots taken (a ring by close)
const D3E_XA = 1073741824;         // their storage roots and records (a ring of bytes)
const D3E_DL = 65536;              // destroys noted (ring indexes)
const D3E_WMAX = 268435456;        // XS_CAPMAX
// v3t_own sites: D3Site.Fill..D3Site.Evall (node/state_disk3.tl)
const D3E_P_RANGE = 9;             // r3_prod sites
// Commit records (d3_commit -> d3_fin_publish): a shared ring L writes at
// each commit and the stager's publisher (D3XPub: L, or xe's finalize
// stage once handed off) turns into the stager's entries in order. Header:
// records written @0 (L), records published @8 (the publisher), r3's roots
// ring head d3e_xh @16 (L). A record (D3E_CE bytes): block @0 | ws off @8 |
// ws n @16 | storage roots at @24, bytes @32 | records at @40, bytes @48 |
// epoch @56 | root @64.
const D3E_CN = 128;
const D3E_CE = 128;
const D3E_CH = 64;
const D3E_CB = 16448;              // D3E_CH + D3E_CN * D3E_CE

var d3e_on: u64;
var d3e_ready: u64;
// pending blocks (L)
var d3e_st: [u64; 1040];
var d3e_par: [u64; 1040];          // D3E_NONE: the committed head
// pending blocks by digest: node/state_disk3_dix.tl (d3d_*), O(1) both ways
var d3e_fs: [u64; 1040];           // free pending slots (a stack)
var d3e_fsn: u64;
var d3e_off: [Off; 1040];
var d3e_n: [Len; 1040];
var d3e_num: [BlockNum; 1040];
var d3e_bn: [R3Close; 1040];
var d3e_mk: [u64; 1040];
var d3e_pp: [u64; 1040];
var d3e_head: [u8; 32];
// where r3 stands below any range not registered yet: a pending block, or
// D3E_NONE - 1 the committed head (D3E_NONE: a block freed under it); the
// parent of a block L rejects (xc_undo of a range no pending block holds)
var d3e_r3pos: u64;
var d3e_rmax: u64;                 // the end of the newest registered range: a range at or past it is new
var d3e_hnum: BlockNum;
var d3e_lnum: BlockNum;                 // the last close's block number and close
var d3e_lbn: R3Close;
// The last close until its block is registered or undone (docs/engine/disk3_states.md
// machine 6): d3_xe_close makes it, d3_xe_root parks it once r3 rooted the
// close, and d3_block_ws (registered) or xc_undo (a rejected block) ends it.
// A block registered without a close, or a rejected close left for the next
// block, stops at d3_block_ws's run-time check (77, site 9); a close never
// rooted does not compile (124). A newer close supersedes a rooted one.
session XeClose {
    -> XcClosed by d3_xe_close;
    XcClosed -> by d3_xe_root;
    -> XcRooted by d3e_unpark;
    XcRooted -> by d3e_registered;
    XcRooted -> by d3e_unclose;
    XcRooted -> by d3e_superseded;
    parks d3e_tok;
}
var d3e_tok: [u64; 1];
// roots taken, by close % D3E_RR
var d3e_rbn: [R3Close; 1024];
var d3e_rroot: [u8; 32768];
var d3e_rso: [u64; 1024];
var d3e_rsn: [u64; 1024];
var d3e_rbo: [u64; 1024];
var d3e_rbk: [u64; 1024];
var d3e_xa: u64;                   // D3E_XA, shared with the processes forked after d3_xe_attach (xe's finalize stage reads a commit's storage roots and records from it)
var d3e_xh: u64;
var d3e_cq: u64;                   // the commit records (D3E_CB, shared, mapped at d3_xe_attach)
// destroys the r3 stream met (ring indexes), for the commits
var d3e_dl: [u64; 65536];           // ring indexes past the last commit's range
var d3e_dln: u64;
var d3e_r3hw: u64;                 // the ring streamed up to (this block)
var d3e_r3part: u64;               // 1: d3_r3_range streamed part of the open block
var d3e_r3lo: u64;                 // where that block starts
var d3e_r3x: u64;                  // 1: r3 holds a range no pending block holds (streamed, not registered or undone yet)
var d3e_xrbn: u64;                 // r3's next close at the last restart (d3e_xrs)
var d3e_xp: [u64; 1040];           // d3e_xpath: the pending blocks from r3's position up
var d3e_rb: [u64; 4096];           // xc_undo: accounts to rebuild
var d3e_rbn2: u64;
// scratch
var d3e_b: [u8; 112];
var d3e_v: [u8; 32];
var d3e_k: [u8; 32];
var d3e_hs: [u8; 32];
var d3e_c32: [u8; 32];
var d3e_kempty: [u8; 32];
var d3e_z: [u8; 32];
var d3e_cput: [u64; 524288];       // the stager: codes it put (by the code cache's entry)
var d3e_sdel: [u64; 4096];         // the stager: kids a range destroyed
var d3e_sdn: u64;
// The seam's canaries live in the test builds only (tests/d3xe_canary.tl
// d3t_e_*; node/state_disk3_xe_canary_none.tl here).
var d3e_evall: u64;                // TL_D3E_EVALL=1 (tests): d3_xe_idle evicts every entry eviction may drop
var d3e_k_evall: [u8; 16] = "TL_D3E_EVALL=";
// counters
var d3e_n_fill: u64;
var d3e_n_filled: u64;
var d3e_n_rel: u64;
var d3e_n_read: u64;
var d3e_n_ws: u64;
var d3e_n_r3: u64;
var d3e_n_commit: u64;
var d3e_n_drop: u64;
var d3e_n_wipe: u64;
var d3e_n_rebuild: u64;
var d3e_n_undo: u64;
var d3e_m_bad: [u8; 48] = "\nstate_disk3: xe seam: a call outside it, site ";
var d3e_m_reuse: [u8; 64] = "\nstate_disk3: xe stager: a kid freed before its block, kid ";
var d3e_m_rblk: [u8; 8] = " block ";

@halts("halt primitive: stops the process") fn d3e_bad(site: u64) -> ! {
    flush();
    d3_say(bufaddr(d3e_m_bad), 48);
    put_num(site);
    put(10);
    flush();
    exit(D3E_E);
    return 0;
}

// --- attach ---------------------------------------------------------------------------

// L, after xs_open and before the store opens (its stager and r3's
// workers fork there and read xe's regions).
fn d3_xe_attach() -> u64 {
    if xs_isown() != 1 {
        return d3e_bad(1);
    }
    d3e_on = 1;
    d3e_init();
    let i = 0;
    while i < D3E_OV fuel D3E_OV {
        d3e_par[i] = D3E_NONE;
        d3e_st[i] = 0;
        // popped lowest first
        d3e_fs[i] = D3E_OV - 1 - i;
        i = i + 1;
    }
    d3e_fsn = D3E_OV;
    d3e_r3pos = D3E_NONE - 1;
    // the digest index's seed: this process's own, so no block's digest
    // picks its cell
    d3d_init(xo_now() ^ wmul(xo_getpid(), 0x9E3779B97F4A7C15), 0, 0);
    return 0;
}

@once fn d3e_init() -> u64 {
    if d3e_ready == 1 {
        return 0;
    }
    d3e_xa = os_shm(D3E_XA, 0, R3S_HALT);
    d3e_cq = os_shm(D3E_CB, 0, R3S_HALT);
    st_keccak256(bufaddr(d3e_z), 0, bufaddr(d3e_kempty));
    d3t_e_env();
    d3e_evall = d3s_env(bufaddr(d3e_k_evall), 13, d3_env_read(), 0);
    d3e_fvchk = d3s_env(bufaddr(d3e_k_fvchk), 13, d3_env_read(), 0);
    d3e_ready = 1;
    return 0;
}

@total fn d3_xe_on() -> u64 {
    return d3e_on;
}

// L only: xe's owner handle and the record table's (one load each of their
// MADV_WIPEONFORK pages, zero in any forked child), in place of
// node/state_disk3.tl's d3_owner, whose getpid would be a system call on
// every fill and hand-back. Both, because a process can own xe's state
// interface without owning the table (xs_adopt, xs_open_as).
fn d3e_owner(site: u64) -> u64 {
    if d3e_on != 1 || xs_isown() != 1 || v3t_isown() != 1 {
        return d3e_bad(site);
    }
    return 0;
}

// The same for the calls that take the table's token (V3Own: v3t_own halts
// a process that does not own the table, 92) or r3's (R3Prod, 100) before
// they write either (what they read first, the index probes and xe's ring
// and key table, changes only this process's own globals), and for
// d3_block_ws, which writes only this process's own bookkeeping (which
// d3_commit, with the full check, reads): xe's handle only, one load.
fn d3e_owner_x(site: u64) -> u64 {
    if d3e_on != 1 || xs_isown() != 1 {
        return d3e_bad(site);
    }
    return 0;
}

// --- priced calls (@cost: tl0c's cost.tl takes N on trust for callers' @insns) ---------
// The record-table and r3 calls on L's per-key and per-entry paths. Each wraps
// one call so the price holds only here. "est." marks a figure not measured yet.
// d3e_rt_acct / d3e_rt_slot price a resident hit: a miss that reads the store
// is counted (d3_xe_stat 0, 1), not priced.

@cost(300, "record-table probe of a key admission prefetched: 265 instructions a hit, 274 a miss (disk3.md section 2); a fill that reads the store is a counted miss")
@span(a, 20) fn d3e_rt_acct(a: u64) -> u64 {
    return d3_acct(a);
}

@cost(300, "record-table probe of a key admission prefetched: 265 instructions a hit, 274 a miss (disk3.md section 2); a fill that reads the store is a counted miss")
@span(a, 20, s, 32) fn d3e_rt_slot(a: u64, s: u64) -> u64 {
    return d3_slot(a, s);
}

// est.: the entry's seqlock taken, its xe flag set, the seqlock put back
// (v3t_xo_set; v3t_spin is the DST's delay, off outside tests)
fn d3e_rt_mark(o: V3Own, kid: u64, e: u64) -> u64 {
    if d3e_isacct(kid) == 1 {
        return v3t_xo_mark_a(o, e);
    }
    return v3t_xo_mark_s(o, e);
}

// est.: the owner's handle is one load (v3t_own); its other path halts (92)
@cost(12, "one load of the record table's owner handle (est.); a child halts")
fn d3e_rt_own(site: D3Site) -> V3Own {
    return v3t_own(site);
}

// est.: one 72-byte record into r3's SPSC ring (~10 ns a record,
// docs/engine/xe_state_iface.md); a full ring waits for r3's workers
@span(h, 32, s, 32, v, 32) fn d3e_r3_slot(p: R3Prod, h: u64, s: u64, v: u64) -> u64 {
    return d3s_r3slot(p, h, s, v);
}

@span(h, 32, bal, 32, ch, 32, cc, 32) fn d3e_r3_acct(p: R3Prod, h: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64) -> u64 {
    return r3_acct(p, h, nonce, bal, ch, cc);
}

@span(h, 32) fn d3e_r3_del(p: R3Prod, h: u64) -> u64 {
    return r3_delacct(p, h);
}

// est.: the owner reads its own table, so no writer races the copy (the
// seqlock's retry loop never runs on L)
@cost(150, "the owner's copy of a resident account entry (est.)")
@span(out, 112) fn d3e_rt_aget(e: u64, out: u64) -> u64 {
    return v3t_aget(e, out);
}

@cost(150, "the owner's copy of a resident slot entry (est.)")
@span(out32, 32) fn d3e_rt_sget(e: u64, out32: u64) -> u64 {
    return v3t_sget(e, out32);
}

@cost(300, "record-table index probe: 265 instructions a hit, 274 a miss (disk3.md section 2)")
@span(a, 20) fn d3e_rt_afind(a: u64) -> u64 {
    return v3t_afind(a);
}

@cost(300, "record-table index probe: 265 instructions a hit, 274 a miss (disk3.md section 2)")
@span(a, 20, s, 32) fn d3e_rt_sfind(a: u64, s: u64) -> u64 {
    return v3t_sfind(a, s);
}

// est.: seqlock on, the final committed fields written, the mark cleared and
// the epoch stamped, seqlock off
@span(bal, 32, ch, 32, cc, 32) fn d3e_rt_rel_a(o: V3Own, e: u64, exists: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64) -> u64 {
    return v3t_xo_rel_a(o, e, exists, nonce, bal, ch, cc);
}

@span(val, 32) fn d3e_rt_rel_s(o: V3Own, e: u64, val: u64) -> u64 {
    return v3t_xo_rel_s(o, e, val);
}

// --- keys -------------------------------------------------------------------------------

// 1 when kid is an account (interned as XsKind.ABal), 0 a slot.
fn d3e_isacct(kid: u64) -> u64 {
    if xk_kind(kid) == XsKind.Slot {
        return 0;
    }
    return 1;
}

// A code hash as disk3 keeps it: keccak("") for zero (of an existing account).
@span(ch, 32, return, 32) fn d3e_ch(ch: u64) -> u64 {
    if v3t_zero(ch) == 1 {
        return bufaddr(d3e_kempty);
    }
    return ch;
}

@span(v, 32) fn d3e_nonce(v: u64) -> Nonce {
    return bswap(load64(v + 24));
}

@span(v, 32) fn d3e_word(v: u64, x: u64) -> u64 {
    std_bytes_cp32(v, bufaddr(d3e_z));
    store64(v + 24, bswap(x));
    return 0;
}

// Key kid's entry, resident after this (the miss path fills it).
fn d3e_entry(kid: u64) -> u64 {
    if d3e_isacct(kid) == 1 {
        return d3e_rt_acct(xk_addr(kid));
    }
    return d3e_rt_slot(xk_addr(kid), xk_slot(kid));
}

// Key kid's entry, resident and marked xe-owned (already marked: xe asks
// for another field of a key it loads).
fn d3e_hold(o: V3Own, kid: u64) -> u64 {
    let e = d3e_entry(kid);
    d3e_rt_mark(o, kid, e);
    return e;
}

// d3e_hold by kind, for callers that already know it (xc_fill): a slot's
// mark is the dearer one, so a caller's bound takes one path, not the sum
// of both kinds' worst steps.
fn d3e_hold_s(o: V3Own, kid: u64) -> u64 {
    let e = d3e_rt_slot(xk_addr(kid), xk_slot(kid));
    v3t_xo_mark_s(o, e);
    return e;
}

fn d3e_hold_a(o: V3Own, kid: u64) -> u64 {
    let e = d3e_rt_acct(xk_addr(kid));
    v3t_xo_mark_a(o, e);
    return e;
}

// The n u32 kids at kids (kn bytes) read ahead into the record table, each
// entry marked xe-owned, each committed value into out (on bytes, D3E_FE a
// key). The keys the table lacks go through admission's batch
// (node/state_disk3_pfb.tl d3_prefetch: one v3p run) when it is set up,
// else the miss path one by one.
@span(kids, kn, out, on) fn d3_fill_ahead(kids: u64, kn: u64, out: u64, on: u64) -> u64 {
    d3e_owner_x(2);
    let n = kn / 4;
    if on / D3E_FE < n {
        return d3e_bad(2);
    }
    d3e_n_fill = wadd(d3e_n_fill, 1);
    // the forked reader's answers first (d3_fv_take: probes and inserts,
    // no device read here), then admission's batch or the miss path for
    // the keys still missing
    d3_fv_take();
    if d3pf_on != 0 && d3pf_on != 3 {
        let i0 = 0;
        while i0 < n fuel 18446744073709551615 {
            v3k_reset();
            let i = i0;
            let m = 0;
            while i < n && m < D3PF_FLUSH fuel D3PF_FLUSH {
                let kid = pf_r32(kids, kn, wmul(i, 4));
                if d3e_isacct(kid) == 1 {
                    v3k_add(1, xk_addr(kid), bufaddr(d3e_z));
                } else {
                    v3k_add(2, xk_addr(kid), xk_slot(kid));
                }
                i = i + 1;
                m = m + 1;
            }
            d3_prefetch();
            i0 = i;
        }
    }
    let o = v3t_own(D3Site.Fill);
    let k = 0;
    while k < n fuel 18446744073709551615 {
        let kid = pf_r32(kids, kn, wmul(k, 4));
        let q = mpt_sl(out, on, wmul(k, D3E_FE), D3E_FE);
        d3e_fill1(o, kid, q);
        if d3e_isacct(kid) == 1 && v3t_r(q, D3E_FE, 0) == 1 && v3t_r(q, D3E_FE, 112) == 0 {
            // its stored storage unknown here: asked of the reader, whose
            // answer d3_fv_take keeps in the entry (d3e_fv_srne), so a
            // later fill answers it without a store read on L
            d3e_srne_post(kid);
        }
        k = k + 1;
    }
    return 0;
}

// Key kid's committed value into out (D3E_FE bytes) when its record-table
// entry is resident: the entry marked xe-owned, as d3_fill_ahead does, with
// no admission batch (a one-key batch costs ~1.9 us even for a resident key,
// the general tier's first touch, xe/xe_gw_d3.tl xg_filled). 1 filled from
// a resident entry; else with miss 1 the entry filled through the record
// table's miss path one key at a time (d3_slot / d3_acct: the nonce tables,
// admission's side answers, then the store: what d3_fill_ahead does with
// its batch off), 2; with miss 0, nothing, 0. The forked reader's answers
// are taken first, as d3_fill_ahead takes them.
@span(out, on) fn d3_fill_res(kid: u64, out: u64, on: u64, miss: u64) -> u64 {
    d3e_owner_x(2);
    if on < D3E_FE {
        return 0;
    }
    d3_fv_take();
    let e = 0;
    if d3e_isacct(kid) == 1 {
        e = v3t_afind(xk_addr(kid));
    } else {
        e = v3t_sfind(xk_addr(kid), xk_slot(kid));
    }
    if e == 0 && miss == 0 {
        return 0;
    }
    let o = v3t_own(D3Site.Fill);
    let q = mpt_sl(out, on, 0, D3E_FE);
    d3e_fill1(o, kid, q);
    if d3e_isacct(kid) == 1 && v3t_r(q, D3E_FE, 0) == 1 && v3t_r(q, D3E_FE, 112) == 0 {
        d3e_srne_post(kid);
    }
    if e == 0 {
        return 2;
    }
    return 1;
}

// One key of d3_fill_ahead (budget: today's static bound, ratchets down): its entry resident and xe-owned, its committed
// value into q (D3E_FE bytes). The per-key cost of a fill once admission's
// batch made the keys resident (target ~400 est.: a probe 265, the mark, the
// copies).
@insns(1795)
@span(q, 128) fn d3e_fill1(o: V3Own, kid: u64, q: u64) -> u64 {
    let e = d3e_hold(o, kid);
    std_bytes_cp32(q, bufaddr(d3e_z));
    std_bytes_cp32(mpt_sl(q, 128, 32, 32), bufaddr(d3e_z));
    std_bytes_cp32(mpt_sl(q, 128, 64, 32), bufaddr(d3e_z));
    std_bytes_cp32(mpt_sl(q, 128, 96, 32), bufaddr(d3e_z));
    if d3e_isacct(kid) == 1 {
        let b = bufaddr(d3e_b);
        d3e_rt_aget(e, b);
        std_bytes_cp32(q, b);
        std_bytes_cp32(mpt_sl(q, 128, 32, 32), mpt_sl(b, 112, 32, 32));
        std_bytes_cp32(mpt_sl(q, 128, 64, 32), mpt_sl(b, 112, 64, 32));
        pf_w64(q, 128, 96, v3t_r(b, 112, 96));
        pf_w64(q, 128, 104, v3t_r(b, 112, 104));
        v3t_w(q, 128, 112, v3t_asrne(e));
    } else {
        d3e_rt_sget(e, mpt_sl(q, 128, 0, 32));
    }
    d3e_n_filled = wadd(d3e_n_filled, 1);
    return 0;
}

// xe's cold-tier fill: key kid's committed value, a slot's word or account
// field k (ABAL, ANONCE as a word, ACH, ACC; all zero for an absent
// account, its code hash too), the entry resident and xe-owned.
// Budget: today's static bound, ratchets down; target ~450 (est.: the probe
// 265 of a resident key, the mark, one 32-byte copy).
@insns(1461)
@span(out32, 32) fn xc_fill(o: XsOwn, kid: u64, k: XsKind, out32: u64) -> u64 {
    d3e_owner_x(3);
    std_bytes_cp32(out32, bufaddr(d3e_z));
    if (k == XsKind.Slot) != (d3e_isacct(kid) == 0) || k > XsKind.Acc {
        return IfRes.Invalid;
    }
    let o = d3e_rt_own(D3Site.Fill);
    d3e_n_filled = wadd(d3e_n_filled, 1);
    // the kind checked above: a slot iff k is XsKind.Slot
    if k == XsKind.Slot {
        return d3e_rt_sget(d3e_hold_s(o, kid), out32);
    }
    let e = d3e_hold_a(o, kid);
    let b = bufaddr(d3e_b);
    d3e_rt_aget(e, b);
    if v3t_r(b, 112, 0) == 0 {
        return IfRes.Ok;
    }
    if k == XsKind.ABal {
        std_bytes_cp32(out32, mpt_sl(b, 112, 16, 32));
    } else if k == XsKind.ANonce {
        d3e_word(out32, v3t_r(b, 112, 8));
    } else if k == XsKind.ACh {
        std_bytes_cp32(out32, mpt_sl(b, 112, 48, 32));
    } else {
        std_bytes_cp32(out32, mpt_sl(b, 112, 80, 32));
    }
    return IfRes.Ok;
}

// Account key kid handed back with its final committed state (exists 0:
// absent): into the entry, the mark cleared. Its last write must be
// finalized (the watermark past it).
// Budget: today's static bound; target ~500 (est.: a probe and the hand-back).
@insns(982)
@span(bal, 32, ch, 32, cc, 32) fn d3_release_acct(kid: u64, exists: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64) -> u64 {
    d3e_owner_x(4);
    if d3e_isacct(kid) != 1 {
        return d3e_bad(4);
    }
    let e = d3e_rt_afind(xk_addr(kid));
    if e == 0 || d3e_rt_rel_a(d3e_rt_own(D3Site.Rel), e, exists, nonce, bal, d3e_ch(ch), cc) != 0 {
        return d3e_bad(4);
    }
    d3e_n_rel = wadd(d3e_n_rel, 1);
    return 0;
}

// Slot key kid handed back with its final committed value.
// Budget: today's static bound; target ~400 (est.).
@insns(752)
@span(val, 32) fn d3_release(kid: u64, val: u64) -> u64 {
    d3e_owner_x(5);
    if d3e_isacct(kid) != 0 {
        return d3e_bad(5);
    }
    let e = d3e_rt_sfind(xk_addr(kid), xk_slot(kid));
    if e == 0 || d3e_rt_rel_s(d3e_rt_own(D3Site.Rel), e, val) != 0 {
        return d3e_bad(5);
    }
    d3e_n_rel = wadd(d3e_n_rel, 1);
    return 0;
}

// Key kid's committed value into out (D3E_FE bytes), never inserting. L: the
// entry's when resident and not xe-owned, else the store (a key xe holds:
// at the committed head, the stager drained first). A forked process
// holding a reader slot (d3_xe_reader): node/state_disk3_rd.tl's committed
// reads at its pinned epoch (an xe-owned entry is a miss there).
@span(out, on) fn d3_read(kid: u64, out: u64, on: u64) -> u64 {
    if on < D3E_FE {
        return d3e_bad(6);
    }
    d3e_n_read = wadd(d3e_n_read, 1);
    let q = mpt_sl(out, on, 0, D3E_FE);
    pf_zero(q, D3E_FE);
    let acct = d3e_isacct(kid);
    if v3t_isown() == 0 {
        if v3t_rdheld() == 0 {
            return d3_nord();
        }
        // the test builds' canary: a resident entry trusted (its answer + 1)
        let c3 = d3t_e_read(kid, q, acct);
        if c3 != 0 {
            return wsub(c3, 1);
        }
        if acct == 1 {
            return d3r_cacct(xk_addr(kid), mpt_sl(q, D3E_FE, 0, 128));
        }
        return d3r_cslot(xk_addr(kid), xk_slot(kid), mpt_sl(q, D3E_FE, 0, 32));
    }
    if acct == 1 {
        let e = v3t_afind(xk_addr(kid));
        if e != 0 && v3t_xo_a(e) == 0 {
            let b = bufaddr(d3e_b);
            v3t_aget(e, b);
            rlp_copy_from(q, D3E_FE, 0, b, 112, 0, 112);
            return v3t_w(q, D3E_FE, 112, v3t_asrne(e));
        }
        if e != 0 {
            d3x_sync();
        }
        let r = d3_v2rec();
        let f = d3_v2_account(xk_addr(kid), r);
        return d3r_arec(f, r, mpt_sl(q, D3E_FE, 0, 128));
    }
    let s = v3t_sfind(xk_addr(kid), xk_slot(kid));
    if s != 0 && v3t_xo_s(s) == 0 {
        return v3t_sget(s, mpt_sl(q, D3E_FE, 0, 32));
    }
    if s != 0 {
        d3x_sync();
    }
    return d3_v2_slot(xk_addr(kid), xk_slot(kid), mpt_sl(q, D3E_FE, 0, 32));
}

// L, before it forks a process that reads through d3_read: a v2 reader slot
// for it (0 when none is left).
fn d3_xe_reserve() -> u64 {
    d3e_owner(7);
    return v2e_reserve();
}

// In that forked process: it reads as a forked reader over the slot.
fn d3_xe_reader(slot: u64) -> u64 {
    if v3t_isown() == 1 || slot == 0 {
        return d3e_bad(7);
    }
    d3r_start(slot);
    v3t_rdhold_set();
    return 0;
}

// --- r3 (L) -------------------------------------------------------------------------------

// 1 when ring entries i .. i + 2 are one account's group (ABAL, ANONCE,
// ACH) inside [i, end).
fn d3e_group(i: u64, end: u64) -> u64 {
    if wadd(i, 3) > end {
        return 0;
    }
    let kid = xw_kid(i);
    if xw_kind(i) != XsKind.ABal || xw_kid(wadd(i, 1)) != kid || xw_kind(wadd(i, 1)) != XsKind.ANonce || xw_kid(wadd(i, 2)) != kid || xw_kind(wadd(i, 2)) != XsKind.ACh {
        return 0;
    }
    return 1;
}

// 1 when the group at i (inside [i, end)) is followed by its ACC.
fn d3e_gacc(i: u64, end: u64) -> u64 {
    if wadd(i, 3) < end && xw_kid(wadd(i, 3)) == xw_kid(i) && xw_kind(wadd(i, 3)) == XsKind.Acc {
        return 1;
    }
    return 0;
}

// Ring entry i's value (old 0) or old value (old 1).
@span(return, 32) fn d3e_vp(i: u64, old: u64) -> u64 {
    if old == 1 {
        return xw_oldp(i);
    }
    return xw_val(i);
}

// A destroy at ring index i noted for the commit of its block (d3e_wipes
// keeps only the notes past each commit's range; more notes than the list
// holds between two commits stop that commit, 77, rather than lose a wipe).
fn d3e_dl_note(i: u64) -> u64 {
    d3e_dl[d3e_dln % D3E_DL] = i;
    d3e_dln = wadd(d3e_dln, 1);
    return 0;
}

// The entry or account group at ring index i (inside [i, end)) streamed into
// r3 at its value (old 0) or old value (old 1), or at its value with its
// destroys not noted again (old 2: a restart's catch-up, d3e_xcatch): the
// entries it took.
// The per-entry cost of d3_r3_range, xc_block and xc_undo (each n times
// this, plus its own loop: unbounded until linear budgets; xc_undo's rebuilds
// of destroyed accounts read the store). Budget: today's static bound;
// target ~150 a slot entry (est.: two key-table loads and one r3 record).
@insns(3854)
fn d3e_r3_one(p: R3Prod, i: u64, end: u64, old: u64) -> u64 {
    let kid = xw_kid(i);
    let k = xw_kind(i);
    if k == XsKind.Slot {
        d3e_r3_slot(p, xk_hown(kid), xk_hslot(kid), d3e_vp(i, old));
        return 1;
    }
    if k == XsKind.Del {
        if old != 1 {
            d3e_r3_del(p, xk_hown(kid));
            if old == 0 {
                d3e_dl_note(i);
            }
        } else if d3e_rbn2 < 4096 {
            // undone: rebuilt once the range's old values are in
            d3e_rb[d3e_rbn2] = kid;
            d3e_rbn2 = d3e_rbn2 + 1;
        } else {
            // more destroys in one undone range than xc_undo rebuilds
            return d3e_bad(20);
        }
        return 1;
    }
    if d3e_group(i, end) == 0 {
        return d3e_bad(16);
    }
    let t = 3;
    // the commitment: the group's ACC, else zero (an account whose
    // commitment is nonzero always carries ACC)
    let c = bufaddr(d3e_c32);
    std_bytes_cp32(c, bufaddr(d3e_z));
    if d3e_gacc(i, end) == 1 {
        std_bytes_cp32(c, d3e_vp(wadd(i, 3), old));
        t = 4;
    }
    let ch = d3e_vp(wadd(i, 2), old);
    if v3t_zero(ch) == 1 {
        // absent (an undone creation, or a removal beside its DEL)
        d3e_r3_del(p, xk_hown(kid));
        if old == 0 {
            d3e_dl_note(i);
        }
        return t;
    }
    d3e_r3_acct(p, xk_hown(kid), d3e_nonce(d3e_vp(wadd(i, 1), old)), d3e_vp(i, old), ch, c);
    return t;
}

// L: ring entries [off, off + n) streamed into r3 at their values, as they
// become final (a slice, or L's own entries) while the block runs.
fn d3_r3_range(off: Off, n: Len) -> u64 {
    d3e_r3_begin(off, n);
    return d3e_r3_stream(off, n);
}

// d3_r3_range's checks, and the block's start marked at its first range.
fn d3e_r3_begin(off: Off, n: Len) -> u64 {
    d3e_owner_x(18);
    if n > xs_wcap {
        return d3e_bad(18);
    }
    // a block's slices stream in order from its start, with no gap: the
    // first one marks where the block starts, each next one starts where
    // the last ended (xc_block checks the start)
    if d3e_r3part == 1 && off != d3e_r3hw {
        return d3e_bad(18);
    }
    if d3e_r3part == 0 {
        d3e_r3part = 1;
        d3e_r3lo = off;
        d3e_r3x = 1;
    }
    return 0;
}

// TL_XE_P2W's d3_r3_range (the early stream's batches): ring entries
// [off, off + n) handed to r3's workers as one XRANGE (store/r3.tl
// r3_xrange), each worker reading the writes of its partition where they
// lie (r3x_range) instead of L making a record a write. L still walks the
// range for what stays its own: the groups' shape (d3e_bad 16), the
// destroys noted for the commit (d3e_dl_note) and the external owner's
// writes (r3_xr_pslot, r3_xr_pdel). Same writes, same order in each
// worker, so the same roots.
fn d3e_r3_wrange(off: Off, n: Len) -> u64 {
    d3e_r3_begin(off, n);
    let p = r3_prod(D3E_P_RANGE);
    let end = wadd(off, n);
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        let t = d3e_xr_note(i, end);
        if t == 0 {
            // a bad group: the per-write stream halts at it (d3e_r3_one's
            // d3e_bad 16) before anything reaches r3's workers
            return d3e_r3_stream(off, n);
        }
        i = wadd(i, t);
        g = g + 1;
    }
    r3_xrange(p, off, n);
    d3e_n_r3 = wadd(d3e_n_r3, n);
    if end > d3e_r3hw {
        d3e_r3hw = end;
    }
    return 0;
}

// L's part of the entry or account group at ring index i (inside
// [i, end)) under TL_XE_P2W, as d3e_r3_one does it at old 0: the entries it
// took, or 0 at a bad group.
fn d3e_xr_note(i: u64, end: u64) -> u64 {
    let kid = xw_kid(i);
    let k = xw_kind(i);
    if k == XsKind.Slot {
        r3_xr_pslot(xk_hown(kid), xk_hslot(kid), xw_val(i));
        return 1;
    }
    if k == XsKind.Del {
        r3_xr_pdel(xk_hown(kid));
        d3e_dl_note(i);
        return 1;
    }
    if d3e_group(i, end) == 0 {
        return 0;
    }
    let t = wadd(3, d3e_gacc(i, end));
    if v3t_zero(xw_val(wadd(i, 2))) == 1 {
        r3_xr_pdel(xk_hown(kid));
        d3e_dl_note(i);
    }
    return t;
}

// r3's worker, at an XRANGE (store/r3.tl r3_xrange): ring entries
// [off, off + n) read where they lie, the provider told of their paths
// first (r3_xr_hint), then each write of this worker's partition applied
// (r3_xr_slot, r3_xr_acct, r3_xr_del) as d3e_r3_one's records at old 0
// would be. The ring and key table are xs_open's shared mappings (made
// before r3 forked); L keeps the range at least until the block's CLOSE,
// which follows this record in every worker's ring, and its entries and
// hashed keys are final (sealed) before L publishes it.
fn r3x_range(off: u64, n: u64) -> u64 {
    if n > xs_wcap {
        return r3_xfail(10);
    }
    let end = wadd(off, n);
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        i = wadd(i, d3e_xr_hint(i, end));
        g = g + 1;
    }
    r3_xr_hflush();
    i = off;
    g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        i = wadd(i, d3e_xr_one(i, end));
        g = g + 1;
    }
    return 0;
}
unitless r3x_range.off "a ring index of the seam's write ring as r3 carries it (an XRANGE record's word), not an offset r3 adds to";

// The worker's hint of the entry or group at ring index i: the entries it
// took.
fn d3e_xr_hint(i: u64, end: u64) -> u64 {
    let kid = xw_kid(i);
    let k = xw_kind(i);
    if k == XsKind.Slot {
        r3_xr_hint(1, xk_hown(kid), xk_hslot(kid));
        return 1;
    }
    if k == XsKind.Del || d3e_group(i, end) == 0 {
        return 1;
    }
    r3_xr_hint(0, xk_hown(kid), xk_hown(kid));
    return wadd(3, d3e_gacc(i, end));
}

// The worker's apply of the entry or group at ring index i (L checked the
// groups' shape before publishing: a bad one here is r3_xfail's): the
// entries it took.
fn d3e_xr_one(i: u64, end: u64) -> u64 {
    let kid = xw_kid(i);
    let k = xw_kind(i);
    if k == XsKind.Slot {
        r3_xr_slot(xk_hown(kid), xk_hslot(kid), xw_val(i));
        return 1;
    }
    if k == XsKind.Del {
        r3_xr_del(xk_hown(kid));
        return 1;
    }
    if d3e_group(i, end) == 0 {
        r3_xfail(11);
        return 1;
    }
    let t = 3;
    let c = bufaddr(d3e_c32);
    std_bytes_cp32(c, bufaddr(d3e_z));
    if d3e_gacc(i, end) == 1 {
        std_bytes_cp32(c, xw_val(wadd(i, 3)));
        t = 4;
    }
    let ch = xw_val(wadd(i, 2));
    if v3t_zero(ch) == 1 {
        r3_xr_del(xk_hown(kid));
        return t;
    }
    r3_xr_acct(xk_hown(kid), d3e_nonce(xw_val(wadd(i, 1))), xw_val(i), ch, c);
    return t;
}

// Ring entries [off, off + n) into r3 at their values; the streamed mark
// moves to the range's end.
fn d3e_r3_stream(off: Off, n: Len) -> u64 {
    let p = r3_prod(D3E_P_RANGE);
    let end = wadd(off, n);
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        i = wadd(i, d3e_r3_one(p, i, end, 0));
        g = g + 1;
    }
    d3e_n_r3 = wadd(d3e_n_r3, n);
    if end > d3e_r3hw {
        d3e_r3hw = end;
    }
    return 0;
}

// xe's cold tier: block range [off, off + n) handed over (a new block, or one
// re-applied after a fork switch): what d3_r3_range did not stream of it goes
// to r3. The block is registered by d3_block_ws once rooted, or L rejects
// it (its root, or a transaction, was wrong) and undoes it with xc_undo
// without registering it.
@refines(xsk_ref_do, xsk_abs) fn xc_block(o: XsOwn, off: Off, n: Len) -> u64 {
    d3e_owner_x(19);
    if n > xs_wcap {
        return d3e_bad(19);
    }
    // a new range until it is registered (d3_block_ws) or undone
    let x = D3E_NONE;
    if off < d3e_rmax {
        // a pending block's range re-applied (a fork switch, off the hot
        // path): r3 stands on that block after it
        x = d3e_of_range(off);
        if x < D3E_OV {
            d3e_r3pos = x;
        }
    }
    if x >= D3E_OV {
        d3e_r3x = 1;
    }
    // what d3_r3_range streamed of this block: a prefix from its start
    let from = off;
    if d3e_r3part == 1 {
        if d3e_r3lo != off || d3e_r3hw < off || d3e_r3hw > wadd(off, n) {
            return d3e_bad(19);
        }
        from = d3e_r3hw;
    }
    let rest = wsub(wadd(off, n), from);
    if rest > 0 {
        d3e_r3_stream(from, rest);
    }
    d3e_r3part = 0;
    d3e_r3hw = wadd(off, n);
    return IfRes.Ok;
}

// The ring index of account kid's group in [off, end), or D3E_NONE.
fn d3e_gfind(kid: u64, off: Off, end: Off) -> u64 {
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        if xw_kid(i) == kid && xw_kind(i) == XsKind.ABal {
            return i;
        }
        i = wadd(i, 1);
        g = g + 1;
    }
    return D3E_NONE;
}

// The pending block whose range starts at off, or D3E_NONE.
fn d3e_of_range(off: Off) -> u64 {
    let x = 0;
    while x < D3E_OV fuel D3E_OV {
        if d3e_st[x] == 1 && d3e_off[x] == off {
            return x;
        }
        x = x + 1;
    }
    return D3E_NONE;
}

// xe's cold tier: a fork switch undoes range [off, off + n) (a pending
// block's; the blocks above it undone first), or L undoes a block it closed,
// rooted and rejected without registering it (on the block r3 stood on
// before it): its old values into r3, last entry first (an account group
// whole), then every account it destroyed rebuilt at its parent from the
// group's old fields (its storage from the store and the path). A range whose DEL has no group of its account (xe
// emits one beside every DEL, ACH zero when it stays absent) is refused with
// nothing streamed: the fields before it are not in the write set.
@refines(xsk_ref_do, xsk_abs) fn xc_undo(o: XsOwn, off: Off, n: Len) -> u64 {
    d3e_owner_x(20);
    if n > xs_wcap {
        return d3e_bad(20);
    }
    let end = wadd(off, n);
    let k = 0;
    while k < n fuel D3E_WMAX {
        let i = wadd(off, k);
        if xw_kind(i) == XsKind.Del && d3e_gfind(xw_kid(i), off, end) == D3E_NONE {
            return IfRes.Invalid;
        }
        k = k + 1;
    }
    d3e_n_undo = wadd(d3e_n_undo, 1);
    let p = r3_prod(D3E_P_RANGE);
    d3e_rbn2 = 0;
    // a pending block's range, or one never registered (a block L closed,
    // rooted and rejected)
    let x = d3e_of_range(off);
    if x >= D3E_OV {
        // a rejected block: its close ends here
        let t = d3e_unpark();
        if t != 0 {
            d3e_unclose(t);
        }
    }
    let j = n;
    j = d3t_e_undo(j, x);
    let g = 0;
    while j > 0 && g < D3E_WMAX fuel D3E_WMAX {
        let i = j - 1;
        // a group's last entry (ACH, or its ACC): the group from its ABAL
        let at = wadd(off, i);
        let kind = xw_kind(at);
        if kind == XsKind.Acc && i >= 3 && d3e_group(wadd(off, i - 3), end) == 1 && xw_kid(wadd(off, i - 3)) == xw_kid(at) {
            i = i - 3;
        } else if kind == XsKind.ACh && i >= 2 {
            i = i - 2;
        }
        d3e_r3_one(p, wadd(off, i), end, 1);
        j = i;
        g = g + 1;
    }
    // its parent: where the rebuilt accounts stand, and r3 after this
    let tip = d3e_tipof(x);
    if tip == D3E_NONE {
        return d3e_bad(20);
    }
    d3e_r3pos = tip;
    if x >= D3E_OV {
        d3e_r3x = 0;
    }
    let r = 0;
    while r < d3e_rbn2 && r < 4096 fuel 4096 {
        let kid = d3e_rb[r];
        let gi = d3e_gfind(kid, off, end);
        if gi != D3E_NONE {
            let c = bufaddr(d3e_c32);
            std_bytes_cp32(c, bufaddr(d3e_z));
            if d3e_gacc(gi, end) == 1 {
                std_bytes_cp32(c, xw_oldp(wadd(gi, 3)));
            }
            let ex = 1;
            if v3t_zero(xw_oldp(wadd(gi, 2))) == 1 {
                ex = 0;
            }
            d3e_rebuild(kid, ex, d3e_nonce(xw_oldp(wadd(gi, 1))), xw_oldp(gi), xw_oldp(wadd(gi, 2)), c, tip);
        }
        r = r + 1;
    }
    // nothing of any block is streamed in part now: a block re-applied next
    // (xc_block) streams whole, even one that ends where this range began
    // (canary 2: the mark left at the range's start, so a sibling ending
    // there is re-applied with nothing streamed)
    d3e_r3hw = 0;
    d3e_r3part = 0;
    // the test builds' canary: the range's start left as a part mark
    d3t_e_mark(off);
    return IfRes.Ok;
}

// The parent of range x (a pending block's, or D3E_NONE: a range never
// registered, whose parent is where r3 stood before it): a pending block,
// D3E_NONE - 1 the committed head, or D3E_NONE unknown.
fn d3e_tipof(x: u64) -> u64 {
    if x >= D3E_OV {
        return d3e_r3pos;
    }
    if d3e_par[x] < D3E_OV {
        return d3e_par[x];
    }
    return D3E_NONE - 1;
}

// L, on a fork switch that undid a destroy of account kid outside xc_undo:
// r3's account rebuilt at tip32 (a pending block, or the committed head)
// with its fields there (exists 0: absent): gone, made again, then its
// storage: the store's slots unless the path destroys it, and every slot of
// it the path wrote after its last destroy, oldest first.
@span(bal, 32, ch, 32, cc, 32, tip32, 32) fn d3_r3_rebuild(kid: u64, exists: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64, tip32: u64) -> u64 {
    d3e_owner(21);
    return d3e_rebuild(kid, exists, nonce, bal, ch, cc, d3e_find(tip32));
}

// d3_r3_rebuild at t: a pending block, or D3E_NONE - 1 the committed head.
@span(bal, 32, ch, 32, cc, 32) fn d3e_rebuild(kid: u64, exists: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64, t: u64) -> u64 {
    if d3e_isacct(kid) != 1 {
        return d3e_bad(21);
    }
    if t == D3E_NONE {
        return d3e_bad(21);
    }
    d3e_n_rebuild = wadd(d3e_n_rebuild, 1);
    let p = r3_prod(D3E_P_RANGE);
    let hk = xk_hown(kid);
    r3_delacct(p, hk);
    if exists == 0 {
        return 0;
    }
    r3_acct(p, hk, nonce, bal, d3e_ch(ch), cc);
    // the path, newest first
    let np = 0;
    let c = t;
    while c < D3E_OV && np < D3E_OV fuel D3E_OV {
        d3e_pp[np] = c;
        np = np + 1;
        c = d3e_par[c];
    }
    // its last destroy on the path (block index from the oldest, + 1; entry)
    let lb = 0;
    let le = 0;
    let j = np;
    while j > 0 fuel D3E_OV {
        j = j - 1;
        let x = d3e_pp[j];
        let cnt = d3e_n[x];
        if cnt > D3E_WMAX {
            return d3e_bad(21);
        }
        let k = 0;
        while k < cnt fuel D3E_WMAX {
            let i = wadd(d3e_off[x], k);
            if xw_kid(i) == kid && (xw_kind(i) == XsKind.Del || (xw_kind(i) == XsKind.ACh && v3t_zero(xw_val(i)) == 1)) {
                lb = wsub(np, j);
                le = i;
            }
            k = k + 1;
        }
    }
    if lb == 0 {
        // the stager's store at the committed head (node/state_disk3_stx.tl)
        d3x_sync();
        if d3n_is(xk_addr(kid)) == 1 {
            // the Nonce precompile's slots are its own database's (TL_D3_NDB)
            d3n_rebuild(p, hk);
        } else {
            let t = v2_slots_iter(xk_addr(kid));
            let kb = bufaddr(d3e_k);
            let v = bufaddr(d3e_v);
            let hs = bufaddr(d3e_hs);
            let it = 0;
            while it < 4294967296 && v2_next(t, kb, v) == 1 fuel 4294967296 {
                v2_next_hs(hs);
                d3s_r3slot(p, hk, hs, v);
                it = it + 1;
            }
            v2_slots_end(t);
        }
    }
    j = np;
    while j > 0 fuel D3E_OV {
        j = j - 1;
        let x = d3e_pp[j];
        let cnt = d3e_n[x];
        if wsub(np, j) >= lb && cnt <= D3E_WMAX {
            let k = 0;
            while k < cnt fuel D3E_WMAX {
                let i = wadd(d3e_off[x], k);
                if xw_kind(i) == XsKind.Slot && (lb == 0 || wsub(np, j) > lb || i > le) {
                    let sk = xw_kid(i);
                    if v3t_eq32(xk_hown(sk), 32, 0, hk, 32, 0) == 1 {
                        d3s_r3slot(p, hk, xk_hslot(sk), xw_val(i));
                    }
                }
                k = k + 1;
            }
        }
    }
    return 0;
}

// L: the entries streamed so far end block num in r3: r3's close.
fn d3_xe_close(num: BlockNum) -> XcClosed {
    d3e_owner(22);
    let bn = d3s_bn;
    r3_close(r3_prod(D3sProd.Close), bn);
    d3s_bn = wadd(bn, 1);
    d3s_pv_close(num);
    d3e_lnum = num;
    d3e_lbn = bn;
    return 1;
}

@span(return, n) fn d3e_xat(pos: u64, n: u64) -> u64 {
    if d3e_xa == 0 {
        exit(D3E_E);
    }
    let p = pos % D3E_XA;
    if n > D3E_XA - p {
        exit(D3E_E);
    }
    return mpt_sl(d3e_xa, D3E_XA, p, n);
}

fn d3e_xalloc(n: u64) -> u64 {
    if n > D3E_XA {
        exit(D3E_E);
    }
    let p = d3e_xh % D3E_XA;
    if n > D3E_XA - p {
        d3e_xh = wadd(d3e_xh, D3E_XA - p);
    }
    let at = d3e_xh;
    d3e_xh = wadd(d3e_xh, n);
    return at;
}

// L: the last close's root into out32 (waiting while r3's workers root it),
// its storage roots and bucket records kept for the block's commit (r3 keeps
// them only until block bn + 2 closes); the close parked for d3_block_ws or
// xc_undo.
@span(out32, 32) fn d3_xe_root(c: XcClosed, out32: u64) -> u64 {
    d3e_owner(23);
    // a newer close supersedes one neither registered nor undone (a close
    // that only read r3's root): d3_block_ws takes the last one
    let old = d3e_unpark();
    if old != 0 {
        d3e_superseded(old);
    }
    d3e_tok[0] = c;
    let bn = d3e_lbn;
    let e = r3_root(bn, out32);
    if e != 0 {
        return d3s_fail(e);
    }
    let r = bn % D3E_RR;
    d3e_rbn[r] = wadd(bn, 1);
    v3t_cp32(mpt_sl(bufaddr(d3e_rroot), 32768, r * 32, 32), 32, 0, out32, 32, 0);
    let srn = d3s_give(bn);
    d3e_rbo[r] = 0;
    d3e_rbk[r] = 0;
    if srn > 75497472 {
        d3e_rso[r] = 0;
        d3e_rsn[r] = D3E_NONE;
        return 0;
    }
    let so = d3e_xalloc(srn);
    if srn > 0 {
        rlp_copy_from(d3e_xat(so, srn), srn, 0, bufaddr(d3s_srs), 75497472, 0, srn);
    }
    d3e_rso[r] = so;
    d3e_rsn[r] = srn;
    let nb = r3_bk_n(bn);
    if nb != R3_SR_NONE && nb <= V2F_PCAP && d3x_norec == 0 {
        let bytes = wmul(nb, D3S_BKE);
        if bytes < D3E_XA / 4 {
            let bo = d3e_xalloc(bytes);
            let k = 0;
            while k < nb && k < V2F_PCAP fuel V2F_PCAP {
                r3_bk_get(bn, k, d3e_xat(wadd(bo, wmul(k, D3S_BKE)), D3S_BKE));
                k = k + 1;
            }
            d3e_rbo[r] = bo;
            d3e_rbk[r] = bytes;
        }
    }
    return 0;
}

@total fn d3e_unpark() -> XcRooted {
    let c = d3e_tok[0];
    d3e_tok[0] = 0;
    return c;
}

@total fn d3e_registered(t: XcRooted) -> u64 {
    return 0;
}

@total fn d3e_unclose(t: XcRooted) -> u64 {
    return 0;
}

@total fn d3e_superseded(t: XcRooted) -> u64 {
    return 0;
}

// --- pending blocks (L) --------------------------------------------------------------------

// The pending block of digest d32: D3E_NONE - 1 the committed head's,
// D3E_NONE none (node/state_disk3_dix.tl's index: O(1)).
@span(d32, 32) fn d3e_find(d32: u64) -> u64 {
    if d3e_ishead(d32) == 1 {
        return D3E_NONE - 1;
    }
    let x = d3d_find(d32);
    if x >= D3E_OV {
        return D3E_NONE;
    }
    return x;
}

// 1 when d32 is the committed head's digest.
@span(d32, 32) fn d3e_ishead(d32: u64) -> u64 {
    let h = bufaddr(d3e_head);
    if (load64(h) ^ load64(d32)) | (load64(h + 8) ^ load64(d32 + 8)) | (load64(h + 16) ^ load64(d32 + 16)) | (load64(h + 24) ^ load64(d32 + 24)) == 0 {
        return 1;
    }
    return 0;
}

// Pending slot x freed: out of the digest index, onto the free stack.
fn d3e_free(x: u64) -> u64 {
    if x >= D3E_OV || d3e_st[x] != 1 {
        return 0;
    }
    if d3d_del(x) != 0 || d3e_fsn >= D3E_OV {
        return d3e_bad(15);
    }
    d3e_st[x] = 0;
    d3e_par[x] = D3E_NONE;
    d3e_vx1[x] = 0;
    if d3e_r3pos == x {
        d3e_r3pos = D3E_NONE;
    }
    d3e_fs[d3e_fsn] = x;
    d3e_fsn = wadd(d3e_fsn, 1);
    return 0;
}

// The committed head's digest and number (L, once the store is open).
@span(d32, 32) fn d3_xe_head(d32: u64, num: u64) -> u64 {
    d3e_owner(8);
    v3t_cp32(bufaddr(d3e_head), 32, 0, d32, 32, 0);
    d3e_hnum = num;
    d3e_r3pos = D3E_NONE - 1;
    return 0;
}

// Block d32 on parent32 (a pending block or the committed head), its range
// [off, off + n) of xe's ring, rooted by the last d3_xe_close (its number
// and close): bookkeeping only, no probe and no copy.
// Budget: today's static bound (the parent's lookup in the digest index,
// a free slot popped and one put, which refuses a digest already pending;
// it ratchets down).
@insns(725)
@refines(xsk_ref_do, xsk_abs) @span(d32, 32, parent32, 32) fn d3_block_ws(d32: u64, parent32: u64, off: Off, n: Len) -> u64 {
    d3e_owner_x(9);
    if n > xs_wcap || d3e_tok[0] == 0 || d3e_ishead(d32) == 1 {
        return d3e_bad(9);
    }
    let p = d3e_find(parent32);
    if p == D3E_NONE {
        return d3e_bad(9);
    }
    if p == D3E_NONE - 1 {
        p = D3E_NONE;
    }
    let bn = d3e_lbn;
    if d3e_rbn[bn % D3E_RR] != wadd(bn, 1) {
        return d3e_bad(10);
    }
    if d3e_fsn == 0 || d3e_fsn > D3E_OV {
        return d3e_bad(11);
    }
    let x = d3e_fs[d3e_fsn - 1];
    if x >= D3E_OV || d3e_st[x] != 0 {
        return d3e_bad(11);
    }
    let pr = d3d_put(x, d32);
    if pr == 2 {
        // a block of that digest is pending
        return d3e_bad(9);
    }
    if pr != 0 {
        return d3e_bad(11);
    }
    d3e_fsn = wsub(d3e_fsn, 1);
    d3e_st[x] = 1;
    d3e_par[x] = p;
    d3e_off[x] = off;
    d3e_n[x] = n;
    d3e_num[x] = d3e_lnum;
    d3e_bn[x] = bn;
    let t = d3e_unpark();
    if t != 0 {
        d3e_registered(t);
    }
    d3e_r3pos = x;
    d3e_r3x = 0;
    if wadd(off, n) > d3e_rmax {
        d3e_rmax = wadd(off, n);
    }
    d3e_n_ws = wadd(d3e_n_ws, 1);
    return 0;
}

// Block d32's range into out (first entry @0, count @8): 0, or 1 when no
// pending block has that digest (xe's fork switch re-applies these).
@span(d32, 32, out, 16) fn d3_ws_of(d32: u64, out: u64) -> u64 {
    let x = d3e_find(d32);
    if x >= D3E_OV {
        return 1;
    }
    pf_w64(out, 16, 0, d3e_off[x]);
    pf_w64(out, 16, 8, d3e_n[x]);
    return 0;
}

fn d3e_under(i: u64, x: u64) -> u64 {
    let c = i;
    let n = 0;
    while c < D3E_OV && n < D3E_OV fuel D3E_OV {
        if c == x {
            return 1;
        }
        c = d3e_par[c];
        n = n + 1;
    }
    return 0;
}

fn d3e_free_marked() -> u64 {
    let i = 0;
    while i < D3E_OV fuel D3E_OV {
        if d3e_mk[i] == 1 {
            d3e_free(i);
            d3e_mk[i] = 0;
        }
        i = i + 1;
    }
    return 0;
}

// ovl_drop in xe mode: pending block d32 and its descendants forgotten (xe
// undoes them in r3 first when r3 stands on them).
@span(d32, 32) fn d3_xe_drop(d32: u64) -> u64 {
    d3e_owner(12);
    let x = d3e_find(d32);
    if x >= D3E_OV {
        return d3e_bad(12);
    }
    let dv = d3e_vx1[x];
    if d3_xe_nm_on() == 1 && dv != 0 {
        // its table block and theirs dropped (an open one aborted first)
        if v3t_open_slot() != V3T_NONE {
            d3_xe_p2_reject();
        }
        d3s_drop(dv - 1);
    }
    let i = 0;
    while i < D3E_OV fuel D3E_OV {
        d3e_mk[i] = 0;
        if d3e_st[i] == 1 && d3e_under(i, x) == 1 {
            d3e_mk[i] = 1;
        }
        i = i + 1;
    }
    d3e_free_marked();
    d3e_n_drop = wadd(d3e_n_drop, 1);
    return 0;
}

// The destroys the r3 stream noted inside ring range [off, off + n) (the
// committed block's): each account's resident slot entries zeroed with the
// commit that follows (store/v3_rt.tl v3t_xe_wipe). How many. Ring entries
// are read only inside that range (xe keeps it until the watermark passes
// the block). Notes at or below the range's end are dropped: every block
// still pending is under the committed one, so its range starts past it;
// the notes past it (pending blocks, or dropped siblings) stay.
fn d3e_wipes(o: V3Own, off: Off, n: Len) -> u64 {
    if d3e_dln > D3E_DL {
        // the list wrapped: a note was overwritten
        return d3e_bad(26);
    }
    let w = 0;
    let end = wadd(off, n);
    let k = 0;
    let j = 0;
    while j < d3e_dln && j < D3E_DL fuel D3E_DL {
        let i = d3e_dl[j];
        if i >= off && i < end {
            let kd = xw_kind(i);
            if kd == XsKind.Del || kd == XsKind.ABal {
                let a = v3t_afind(xk_addr(xw_kid(i)));
                if a != 0 {
                    v3t_xe_wipe(o, a);
                }
                w = wadd(w, 1);
            }
        } else if i >= end && k < D3E_DL {
            d3e_dl[k] = i;
            k = k + 1;
        }
        j = j + 1;
    }
    d3e_dln = k;
    d3e_n_wipe = wadd(d3e_n_wipe, w);
    return w;
}

// ovl_commit in xe mode: pending block d32, a child of the committed head,
// committed: its destroys zero their accounts' resident slot entries, its
// entry (the ring range, r3's root, storage roots and bucket records) goes
// to the stager, the table's epoch moves, every pending block not under it
// is dropped and its children become the head's.
@span(d32, 32) fn d3_commit(d32: u64) -> u64 {
    d3e_owner(13);
    let x = d3e_find(d32);
    if x >= D3E_OV || d3e_par[x] != D3E_NONE || d3x_on != D3xRole.Leader {
        return d3e_bad(13);
    }
    let o = v3t_own(D3Site.XeCommit);
    let wipes = d3e_wipes(o, d3e_off[x], d3e_n[x]);
    let bn = d3e_bn[x];
    let r = bn % D3E_RR;
    let ok = 1;
    if d3e_rbn[r] != wadd(bn, 1) || d3e_rsn[r] == D3E_NONE || wadd(d3e_rso[r], D3E_XA) < d3e_xh {
        ok = 0;
    }
    let root = mpt_sl(bufaddr(d3e_rroot), 32768, r * 32, 32);
    v3t_store_ahead(v3t_own(D3Site.Store));
    // the block's commit record, for the stager's publisher (O(1) on L)
    let seq = d3e_cq_r(0);
    if wsub(seq, d3e_cq_r(8)) >= D3E_CN {
        // the publisher is D3E_CN commits behind: wait for it
        d3e_cq_room(seq);
    }
    let c = d3e_cq_at(seq);
    pf_w64(c, D3E_CE, 0, d3e_num[x]);
    pf_w64(c, D3E_CE, 8, d3e_off[x]);
    pf_w64(c, D3E_CE, 16, d3e_n[x]);
    pf_w64(c, D3E_CE, 24, d3e_rso[r]);
    pf_w64(c, D3E_CE, 32, d3e_rsn[r]);
    pf_w64(c, D3E_CE, 40, d3e_rbo[r]);
    pf_w64(c, D3E_CE, 48, d3e_rbk[r]);
    pf_w64(c, D3E_CE, 56, wadd(v3t_epoch, 1));
    v3t_cp32(c, D3E_CE, 64, root, 32, 0);
    let vx = V3T_NONE;
    if d3_xe_nm_on() == 1 {
        let cv = d3e_vx1[x];
        if cv == 0 {
            ok = 0;
        } else {
            vx = cv - 1;
        }
    }
    d3e_nm_ops(c, vx);
    d3e_cq_w(16, d3e_xh);
    // the record before the count that names it
    if ok == 1 {
        d3e_cq_w(0, wadd(seq, 1));
        d3x_head_note(d3e_num[x], root);
        if d3x_ispub() == 1 && d3_fin_publish(d3x_pub(5)) == D3E_NONE {
            // no finalize stage: this process publishes it now
            ok = 0;
        }
    }
    if ok == 1 {
        if vx != V3T_NONE {
            if d3e_nm_commit(vx) != 0 {
                ok = 0;
            }
        } else {
            v3t_xe_commit(o);
        }
    }
    if ok == 0 {
        return d3e_bad(14);
    }
    let i = 0;
    while i < D3E_OV fuel D3E_OV {
        d3e_mk[i] = 0;
        if d3e_st[i] == 1 && d3e_under(i, x) == 0 {
            d3e_mk[i] = 1;
        }
        i = i + 1;
    }
    d3e_free_marked();
    i = 0;
    while i < D3E_OV fuel D3E_OV {
        if d3e_st[i] == 1 && d3e_par[i] == x {
            d3e_par[i] = D3E_NONE;
        }
        i = i + 1;
    }
    d3e_hnum = d3e_num[x];
    if d3e_r3pos == x {
        d3e_r3pos = D3E_NONE - 1;
    }
    d3e_free(x);
    v3t_cp32(bufaddr(d3e_head), 32, 0, d32, 32, 0);
    d3e_n_commit = wadd(d3e_n_commit, 1);
    if wipes != 0 {
        // a destroy changes slots the table never read: the view at the
        // committed head before any read after it, once its entry is
        // published (by the finalize stage, when it publishes)
        d3e_cq_wait(wadd(seq, 1));
        d3x_sync();
    }
    return 0;
}

// The stager's publisher (L, or xe's finalize stage F after d3x_pub_claim):
// every commit record written and not published yet, oldest first, built
// into the stager's ring and published (d3x_build_xe, d3x_publish, the
// bell's publisher half). Records exist only for committed blocks (L writes
// one at d3_commit, in chain order, never for a dropped block), so nothing
// dropped is published. The count published, or D3E_NONE when r3's roots
// ring came round over a record's bytes (the caller stops the node).
fn d3_fin_publish(p: D3XPub) -> u64 {
    let k = 0;
    while d3e_cq_r(8) < d3e_cq_r(0) && k < D3E_CN fuel D3E_CN {
        let seq = d3e_cq_r(8);
        let c = d3e_cq_at(seq);
        let srn = pf_r64(c, D3E_CE, 32);
        let bkn = pf_r64(c, D3E_CE, 48);
        // r3's roots ring has not come round over this record's bytes
        if wadd(pf_r64(c, D3E_CE, 24), D3E_XA) < d3e_cq_r(16) || wadd(pf_r64(c, D3E_CE, 40), D3E_XA) < d3e_cq_r(16) {
            return D3E_NONE;
        }
        // the channel's ops (d3e_nm_ops), when it wrote any
        let opb = pf_r64(c, D3E_CE, 104);
        if opb > 0 && wadd(pf_r64(c, D3E_CE, 96), D3E_XA) < d3e_cq_r(16) {
            return D3E_NONE;
        }
        let ops = d3e_xat(pf_r64(c, D3E_CE, 96), opb);
        let srs = d3e_xat(pf_r64(c, D3E_CE, 24), srn);
        let bk = d3e_xat(pf_r64(c, D3E_CE, 40), bkn);
        let root = mpt_sl(c, D3E_CE, 64, 32);
        let q = d3x_build_xe(p, pf_r64(c, D3E_CE, 0), pf_r64(c, D3E_CE, 8), pf_r64(c, D3E_CE, 16), ops, opb, pf_r64(c, D3E_CE, 112), srs, srn, bk, bkn, root);
        d3x_publish(p, q, pf_r64(c, D3E_CE, 56), root);
        d3e_cq_w(8, wadd(seq, 1));
        r3s_wake(d3e_cq_wp());
        k = k + 1;
    }
    return k;
}

// The commit records' words and records (mapped once, at d3e_init).
@span(return, D3E_CB) fn d3e_cqb() -> u64 {
    d3e_init();
    return d3e_cq;
}

fn d3e_cq_r(off: u64) -> u64 {
    return pf_r64(d3e_cqb(), D3E_CB, off);
}

fn d3e_cq_w(off: u64, v: u64) -> u64 {
    return pf_w64(d3e_cqb(), D3E_CB, off, v);
}

@span(return, 8) fn d3e_cq_wp() -> u64 {
    return mpt_sl(d3e_cqb(), D3E_CB, 8, 8);
}

@span(return, D3E_CE) fn d3e_cq_at(seq: u64) -> u64 {
    return mpt_sl(d3e_cqb(), D3E_CB, wadd(D3E_CH, wmul(seq % D3E_CN, D3E_CE)), D3E_CE);
}

// L: until the publisher has published records below n (the stager alive).
fn d3e_cq_wait(n: u64) -> u64 {
    let it = 0;
    while d3e_cq_r(8) < n && it < 1000000000 fuel 1000000000 {
        d3x_check();
        r3s_wait(d3e_cq_wp(), d3e_cq_r(8), 1000000);
        it = it + 1;
    }
    return 0;
}

// L: room for record seq (the publisher D3E_CN behind).
fn d3e_cq_room(seq: u64) -> u64 {
    return d3e_cq_wait(wadd(wsub(seq, D3E_CN), 1));
}

// The watermark xe publishes (xs_set_committed): the newest block the
// stager finalized; r3 closed each block before its commit.
fn d3_xe_committed() -> BlockNum {
    if d3x_on != D3xRole.Leader {
        return d3e_hnum;
    }
    return d3x_cr(D3X_DBLK);
}

// L, between blocks: the stager's view, the table's pages ahead, eviction
// (node/state_disk3.tl d3_idle; with TL_D3E_EVALL=1, tests, every entry
// eviction may drop).
fn d3_xe_idle() -> u64 {
    d3e_owner(24);
    d3e_xrs();
    d3_idle();
    if d3e_evall == 1 {
        d3_xe_evict_all();
    }
    return 0;
}

// L, between blocks: r3 restarted under the stager once a worker's resident
// tries pass the budget (node/state_disk3_r3.tl d3s_over, d3s_xrestart),
// when r3 stands on the committed head or a pending block (d3e_r3pos) with
// nothing else streamed, and every close rooted (a restart forgets r3's
// roots); else the restart waits for the next idle (counted). The workers'
// sizes are as of their last close, so none since the last restart: none.
fn d3e_xrs() -> u64 {
    if d3x_on != D3xRole.Leader || d3s_up != 1 || d3s_bn == d3e_xrbn || d3s_pv_rs() == 0 {
        return 0;
    }
    let ok = 1;
    if d3e_r3part != 0 || d3e_r3x != 0 || d3e_r3pos == D3E_NONE {
        ok = 0;
    }
    if d3s_bn > 0 && d3e_rbn[wsub(d3s_bn, 1) % D3E_RR] != d3s_bn {
        ok = 0;
    }
    if ok == 0 {
        d3s_n_xdefer = wadd(d3s_n_xdefer, 1);
        return 0;
    }
    d3s_xrestart();
    d3e_xrbn = d3s_bn;
    return 1;
}

// A restart's catch-up (d3s_xcatch): xe block entry [off, off + n) of the
// ring, which the new workers' pages lack, streamed in at its values (its
// destroys were noted when it ran): the entries, or D3E_NONE (nothing
// streamed) for a range wider than the ring, which the caller fails on.
fn d3e_xcatch(p: R3Prod, off: Off, n: Len) -> u64 {
    if n > xs_wcap {
        return D3E_NONE;
    }
    let end = wadd(off, n);
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        i = wadd(i, d3e_r3_one(p, i, end, 2));
        g = g + 1;
    }
    return n;
}

// After a restart's catch-up (r3 at the committed head): the pending blocks
// from the head up to where r3 stood (d3e_r3pos) streamed in, oldest first:
// the entries, or D3E_NONE when their parents do not lead to the head or a
// range is wider than the ring (the caller fails on it).
fn d3e_xpath(p: R3Prod) -> u64 {
    if d3e_on != 1 || d3e_r3pos >= D3E_OV || d3t_e_xpath() == 1 {
        return 0;
    }
    let k = 0;
    let x = d3e_r3pos;
    while x < D3E_OV && k < D3E_OV fuel D3E_OV {
        d3e_xp[k] = x;
        k = k + 1;
        x = d3e_par[x];
    }
    if x != D3E_NONE {
        return D3E_NONE;
    }
    let m = 0;
    while k > 0 fuel D3E_OV {
        k = k - 1;
        let y = d3e_xp[k];
        if y < D3E_OV {
            let c = d3e_xcatch(p, d3e_off[y], d3e_n[y]);
            if c == D3E_NONE {
                return D3E_NONE;
            }
            m = wadd(m, c);
        }
    }
    return m;
}

// L (tests and the fill bench): every entry eviction may drop evicted now
// (not xe-owned, clean, stamped below eviction's limit): the entries
// evicted.
fn d3_xe_evict_all() -> u64 {
    d3e_owner(24);
    return v3t_evict(v3t_own(D3Site.Evall), 0, 0);
}

// --- fills fed by a forked reader (fv) ----------------------------------------------------
// L posts the kids it will fill (d3_fv_post: a request ring, L the one
// writer of it and of its head); a forked process holding a reader slot
// (d3_fv_reader: one L reserved before forking it, as d3_xe_reserve's)
// reads each key's committed value through node/state_disk3_rd.tl's reader
// protocol (d3r_cacct / d3r_cslot: the table under its seqlock rule, xe-owned
// entries and misses from the store at the pinned epoch exactly) and writes
// an answer (the kid, the key as it read it from xe's key table, the value,
// the epoch it holds at; a slot's owner account too) into the answer ring,
// the reader the one writer of it and of its head. L takes the answers
// (d3_fv_take, which d3_fill_ahead calls first): a kid whose key changed
// since, or a key resident now, is skipped; else the answer is inserted as
// the key's committed entry when the epoch rule holds, which is
// store/v3_rt.tl's lag rule (v3t_rd_lag_need) at L: every key a commit
// changes is resident while it changes (xe holds what it writes, and an
// xe-owned entry is never evicted), so a key not resident now last changed
// below eviction's limit, and the answer at ev still holds when ev is at
// least that limit - 1 (the table's epoch with no limit) and, for a slot, no
// wipe committed after ev (a destroy changes slots that were never
// resident). The fill then probes, finds the entry and marks it xe-owned
// as before; keys without a usable answer take the old paths.
const D3E_FVN = 16384;             // requests (and answers) in flight
const D3E_FVQB = 131072;           // the request ring: a kid a word
const D3E_FVE = 384;               // an answer: 0 kid | 8 ev | 16 the owner's ev | 24 flags (1 answered, 2 owner, 4 a slot) | 32 addr 20 | 56 slot 32 | 96 value (D3E_FE: an account in v3t_rd_a's layout, a slot's word) | 224 the owner account (128)
const D3E_FVB = 6291456;           // D3E_FVN * D3E_FVE
const D3E_FVC = 4096;              // control: 0 requests posted (L) | 64 answered (the reader) | 128 stop (L) | 192 posts and stops (L; the reader's futex word: every post and the stop change it)
const D3E_FVH = 2147483648;            // a request word's flag (bit 31, above every kid: XS_CAPMAX): the history slot (D3E_FVHM its index)
const D3E_FVHM = 8191;                 // ... below 8191
// The history read-ahead (TL_D3E_FVH=1): Off, or On once d3_xe_open forked
// its reader (the fv rings up for the history slot alone, no seam attached).
machine D3Fvh {
    Off, On;
    Off -> On;
    On -> Off;
}
var d3e_fvh: D3Fvh;
var d3e_fvhpid: u64;                   // the reader's pid
var d3e_fvhb: u64;                     // the blocks closed since the open
var d3e_n_hpost: u64;                  // history keys asked
var d3e_n_hsync: u64;                  // first closes that waited for the reader
var d3e_k_fvh: [u8; 16] = "TL_D3E_FVH=";
var d3e_hka: [u8; 20];                  // the history contract 0x0000F90827F1C53a10cb7A02335B175320002935
var d3e_hks: [u8; 32];                  // its slot, big-endian
var d3e_hkq: [u8; 8];                  // a history request (d3e_hpost)
var d3e_fvq: u64;                  // D3E_FVQB (shared)
var d3e_fva: u64;                  // D3E_FVB (shared)
var d3e_fvc: u64;                  // D3E_FVC (shared)
var d3e_fvp: u64;                  // L: requests posted
var d3e_fvt: u64;                  // L: answers taken
var d3e_fvr: u64;                  // 1: this process is the forked reader
var d3e_n_fvpost: u64;             // L: kids posted
var d3e_n_fvfull: u64;             //    not posted (the ring full of answers not taken)
var d3e_n_fvtake: u64;             //    answers inserted
var d3e_n_fvres: u64;              //    skipped: resident already
var d3e_n_fvstale: u64;            //    refused by the epoch rule
var d3e_n_fvkey: u64;              //    skipped: the kid's key changed since
var d3e_n_fvown: u64;              //    a slot skipped: its owner not resident and its answer refused
var d3e_n_fvsrnek: u64;            // L: a resident account's stored-storage word taken from an answer
var d3e_n_srpost: u64;             // L: accounts posted for it (d3e_srne_post)
var d3e_n_fvsrne: u64;             // the reader: answers whose stored-storage word it made exact (d3e_fv_srne)
var d3e_n_fvserve: u64;            // the reader: answers written
var d3e_fvchk: u64;                // TL_D3E_FVCHK=1 (tests, L): every answer inserted is compared with the store at the committed head; a difference halts (75)
var d3e_k_fvchk: [u8; 16] = "TL_D3E_FVCHK=";
var d3e_fvo: [u8; 128];
var d3e_fvs: [u8; 32];
var d3e_m_fvchk: [u8; 48] = "\nstate_disk3: xe fv answer differs, kind ";

@span(return, D3E_FVC) fn d3e_fvcp() -> u64 {
    if d3e_fvc == 0 {
        exit(D3E_E);
    }
    return mpt_sl(d3e_fvc, D3E_FVC, 0, D3E_FVC);
}

@span(return, D3E_FVE) fn d3e_fvap(i: u64) -> u64 {
    if d3e_fva == 0 {
        exit(D3E_E);
    }
    return mpt_sl(d3e_fva, D3E_FVB, (i % D3E_FVN) * D3E_FVE, D3E_FVE);
}

fn d3e_fvq_at(i: u64) -> u64 {
    if d3e_fvq == 0 {
        exit(D3E_E);
    }
    return pf_r64(d3e_fvq, D3E_FVQB, (i % D3E_FVN) * 8);
}

// The fv rings' owner on L: the attached seam (d3e_owner), or, before any
// attach, the history read-ahead alone (d3e_fvh: the record table's owner).
fn d3e_fvown(site: u64) -> u64 {
    if d3e_on != 1 && d3e_fvh == D3Fvh.On && v3t_isown() == 1 {
        return 0;
    }
    return d3e_owner(site);
}

// L, before it forks the reader: the rings and the control page, shared.
fn d3_fv_open() -> u64 {
    d3e_fvown(26);
    if d3e_fvc != 0 {
        return 0;
    }
    d3e_fvq = os_shm(D3E_FVQB, 1, V3T_HALT);
    d3e_fva = os_shm(D3E_FVB, 1, V3T_HALT);
    d3e_fvc = os_shm(D3E_FVC, 1, V3T_HALT);
    return 0;
}

// L: the n u32 kids at kids (kn bytes) asked of the reader: how many were
// posted (the rest would overwrite answers not taken yet: counted, and
// their fills take the old paths). Wakes the reader.
@span(kids, kn) fn d3_fv_post(kids: u64, kn: u64) -> u64 {
    d3e_fvown(27);
    if d3e_fvc == 0 {
        return 0;
    }
    let n = kn / 4;
    let m = 0;
    let i = 0;
    while i < n fuel 18446744073709551615 {
        if wsub(d3e_fvp, d3e_fvt) >= D3E_FVN {
            d3e_n_fvfull = wadd(d3e_n_fvfull, wsub(n, i));
            break;
        }
        if d3e_fvq == 0 {
            exit(D3E_E);
        }
        pf_w64(d3e_fvq, D3E_FVQB, (d3e_fvp % D3E_FVN) * 8, pf_r32(kids, kn, wmul(i, 4)));
        d3e_fvp = wadd(d3e_fvp, 1);
        m = wadd(m, 1);
        i = i + 1;
    }
    if m > 0 {
        // the requests before the head (one writer, stores in order)
        let c = d3e_fvcp();
        pf_w64(c, D3E_FVC, 0, d3e_fvp);
        // then the reader's futex word, which the head's store precedes
        pf_w64(c, D3E_FVC, 192, wadd(pf_r64(c, D3E_FVC, 192), 1));
        xo_wake(mpt_sl(c, D3E_FVC, 192, 8), 1);
    }
    d3e_n_fvpost = wadd(d3e_n_fvpost, m);
    return m;
}

// The epoch rule: 1 when a committed value read at table epoch ev (a key's
// answer, slot 1 a slot's) is the key's committed value now, the key not
// being resident (see above).
fn d3e_fv_ok(ev: u64, slot: u64) -> u64 {
    if d3t_e_fv() == 1 {
        return 1;
    }
    let need = v3t_epoch;
    if ev > need {
        return 0;
    }
    if v3t_evlim != 0 && wsub(v3t_evlim, 1) < need {
        need = wsub(v3t_evlim, 1);
    }
    if slot == 1 && v3t_wep > need {
        need = v3t_wep;
    }
    if ev < need {
        return 0;
    }
    return 1;
}

// The epoch rule for a slot answer read at ev: d3e_fv_ok's, except for the
// history slot (a D3E_FVH request). Only the block that writes index k,
// (b - 1) % 8191 == k, changes that slot, and d3_xe_hist asks for the index
// of the block after next, so no commit between the read and the take
// changes it: the answer holds unless a wipe committed after ev (the
// contract cannot be destroyed; checked anyway) or ev is past the table's
// epoch.
fn d3e_fv_okk(kid: u64, ev: u64) -> u64 {
    if (kid & D3E_FVH) == 0 {
        return d3e_fv_ok(ev, 1);
    }
    if d3t_e_fv() == 1 {
        return 1;
    }
    if ev > v3t_epoch || v3t_wep > ev {
        return 0;
    }
    return 1;
}

// Account addr20's entry from an answer r (v3t_rd_a's layout), as the miss
// path fills one (node/state_disk3.tl d3_afill_rec: an unknown stored
// storage, the store's zero root, taken as not empty).
@span(a20, 20, r, 128) fn d3e_fv_afill(o: V3Own, a20: u64, r: u64) -> u64 {
    if pf_r64(r, 128, 0) == 1 {
        let m = pf_r64(r, 128, 112);
        if m > 2 {
            m = 2;
        }
        return v3t_afill(o, a20, 1, pf_r64(r, 128, 8), mpt_sl(r, 128, 16, 32), mpt_sl(r, 128, 48, 32), mpt_sl(r, 128, 80, 32), m);
    }
    let z = bufaddr(d3e_z);
    return v3t_afill(o, a20, 0, 0, z, bufaddr(d3e_kempty), z, 1);
}

// L: every answer the reader wrote since the last take, inserted when it
// holds (see above): the entries inserted.
fn d3_fv_take() -> u64 {
    d3e_fvown(29);
    if d3e_fvc == 0 {
        return 0;
    }
    let ah = pf_r64(d3e_fvcp(), D3E_FVC, 64);
    if ah > d3e_fvp {
        return d3e_bad(29);
    }
    let o = v3t_own(D3Site.Fv);
    let m = 0;
    let g = 0;
    while d3e_fvt < ah && g < D3E_FVN fuel D3E_FVN {
        m = wadd(m, d3e_fv_take1(o, d3e_fvap(d3e_fvt)));
        d3e_fvt = wadd(d3e_fvt, 1);
        g = g + 1;
    }
    return m;
}

@span(e, D3E_FVE) fn d3e_fv_take1(o: V3Own, e: u64) -> u64 {
    let kid = pf_r64(e, D3E_FVE, 0);
    let fl = pf_r64(e, D3E_FVE, 24);
    let slot = (fl >> 2) & 1;
    let a20 = mpt_sl(e, D3E_FVE, 32, 20);
    let s32 = mpt_sl(e, D3E_FVE, 56, 32);
    if (kid & D3E_FVH) != 0 {
        // the history slot's answer: its key is the request's, not an xe kid's
        if (fl & 1) == 0 || slot != 1 || d3e_hkey(kid & D3E_FVHM) == 0 || v3t_aeq(e, D3E_FVE, 32, bufaddr(d3e_hka)) == 0 || v3t_eq32(s32, 32, 0, bufaddr(d3e_hks), 32, 0) == 0 {
            d3e_n_fvkey = wadd(d3e_n_fvkey, 1);
            return 0;
        }
    } else {
        if (fl & 1) == 0 || kid == 0 || kid >= xs_kcap {
            return 0;
        }
        if slot + d3e_isacct(kid) != 1 || v3t_aeq(e, D3E_FVE, 32, xk_addr(kid)) == 0 || (slot == 1 && v3t_eq32(s32, 32, 0, xk_slot(kid), 32, 0) == 0) {
            d3e_n_fvkey = wadd(d3e_n_fvkey, 1);
            return 0;
        }
    }
    if slot == 0 {
        let ea = v3t_afind(a20);
        if ea != 0 {
            // resident: only its stored-storage word, when the entry lacks it
            // and the answer holds (the same committed value)
            let st = pf_r64(e, D3E_FVE, 208);
            if st > 2 {
                st = 2;
            }
            if v3t_asrne(ea) == 0 && st != 0 && pf_r64(e, D3E_FVE, 96) == 1 && d3e_fv_ok(pf_r64(e, D3E_FVE, 8), 0) == 1 {
                v3t_aset_srne(o, ea, st);
                d3e_n_fvsrnek = wadd(d3e_n_fvsrnek, 1);
                return 0;
            }
            d3e_n_fvres = wadd(d3e_n_fvres, 1);
            return 0;
        }
        if d3e_fv_ok(pf_r64(e, D3E_FVE, 8), 0) == 0 {
            d3e_n_fvstale = wadd(d3e_n_fvstale, 1);
            return 0;
        }
        d3e_fv_afill(o, a20, mpt_sl(e, D3E_FVE, 96, 128));
        d3e_n_fvtake = wadd(d3e_n_fvtake, 1);
        if d3e_fvchk == 1 {
            d3e_fv_chka(a20, mpt_sl(e, D3E_FVE, 96, 128));
        }
        return 1;
    }
    if d3n_is(a20) == 1 {
        // the Nonce precompile's slots are its own database's (TL_D3_NDB)
        return 0;
    }
    if v3t_sfind(a20, s32) != 0 {
        d3e_n_fvres = wadd(d3e_n_fvres, 1);
        return 0;
    }
    if d3e_fv_okk(kid, pf_r64(e, D3E_FVE, 8)) == 0 {
        d3e_n_fvstale = wadd(d3e_n_fvstale, 1);
        return 0;
    }
    let a = v3t_afind(a20);
    if a == 0 {
        if (fl & 2) == 0 || d3e_fv_ok(pf_r64(e, D3E_FVE, 16), 0) == 0 {
            d3e_n_fvown = wadd(d3e_n_fvown, 1);
            return 0;
        }
        a = d3e_fv_afill(o, a20, mpt_sl(e, D3E_FVE, 224, 128));
        if d3e_fvchk == 1 {
            d3e_fv_chka(a20, mpt_sl(e, D3E_FVE, 224, 128));
        }
    }
    v3t_sfill(o, a, a20, s32, mpt_sl(e, D3E_FVE, 96, 32));
    d3e_n_fvtake = wadd(d3e_n_fvtake, 1);
    if d3e_fvchk == 1 {
        d3x_sync();
        let v = bufaddr(d3e_fvs);
        pf_zero(v, 32);
        d3_v2_slot(a20, s32, v);
        if v3t_eq32(v, 32, 0, e, D3E_FVE, 96) == 0 {
            d3e_fv_chkbad(2);
        }
    }
    return 1;
}

// TL_D3E_FVCHK: account a20's inserted answer r against the store at the
// committed head (exists, nonce, balance, code hash and commitment).
@span(a20, 20, r, 128) fn d3e_fv_chka(a20: u64, r: u64) -> u64 {
    d3x_sync();
    let b = d3_v2rec();
    let q = bufaddr(d3e_fvo);
    d3r_arec(d3_v2_account(a20, b), b, q);
    if pf_r64(q, 128, 0) != pf_r64(r, 128, 0) {
        return d3e_fv_chkbad(1);
    }
    if pf_r64(q, 128, 0) == 1 && (pf_r64(q, 128, 8) != pf_r64(r, 128, 8) || v3t_eq32(q, 128, 16, r, 128, 16) == 0 || v3t_eq32(q, 128, 48, r, 128, 48) == 0 || v3t_eq32(q, 128, 80, r, 128, 80) == 0) {
        return d3e_fv_chkbad(1);
    }
    return 0;
}

fn d3e_fv_chkbad(kind: u64) -> ! {
    flush();
    d3_say(bufaddr(d3e_m_fvchk), 41);
    put_num(kind);
    put(10);
    flush();
    exit(75);
    return 0;
}

// L: the reader asked to stop (d3_fv_loop returns): the flag, then the
// reader's futex word changed, so a reader that read the flag 0 and is
// about to wait does not sleep out its timeout (tests/conc fv_stop).
fn d3_fv_stop() -> u64 {
    d3e_owner(30);
    if d3e_fvc == 0 {
        return 0;
    }
    let c = d3e_fvcp();
    pf_w64(c, D3E_FVC, 128, 1);
    pf_w64(c, D3E_FVC, 192, wadd(pf_r64(c, D3E_FVC, 192), 1));
    xo_wake(mpt_sl(c, D3E_FVC, 192, 8), 1);
    return 0;
}

// L (tests and the bench): until the reader answered every request posted
// (at most about tries x 20 us): 1, or 0 when it did not in time.
fn d3_fv_sync(tries: u64) -> u64 {
    d3e_fvown(31);
    if d3e_fvc == 0 {
        return 0;
    }
    let t = 0;
    while t < tries fuel 18446744073709551615 {
        if pf_r64(d3e_fvcp(), D3E_FVC, 64) >= d3e_fvp {
            return 1;
        }
        v3t_rd_nap();
        t = t + 1;
    }
    return 0;
}

// In the forked reader, over the reader slot L reserved before forking it.
fn d3_fv_reader(slot: u64) -> u64 {
    if d3e_fvc == 0 {
        return d3e_bad(28);
    }
    d3_xe_reader(slot);
    d3e_fvr = 1;
    return 0;
}

// The reader: up to max requests answered: how many.
fn d3_fv_serve(max: u64) -> u64 {
    if d3e_fvr != 1 || v3t_isown() == 1 {
        return d3e_bad(28);
    }
    let c = d3e_fvcp();
    let h = pf_r64(c, D3E_FVC, 0);
    let a = pf_r64(c, D3E_FVC, 64);
    let m = 0;
    while a < h && m < max fuel 18446744073709551615 {
        d3e_fv_answer(d3e_fvq_at(a), d3e_fvap(a));
        a = wadd(a, 1);
        m = m + 1;
        if (m & 63) == 0 {
            // the answers before the head (one writer, stores in order)
            pf_w64(c, D3E_FVC, 64, a);
        }
    }
    pf_w64(c, D3E_FVC, 64, a);
    d3e_n_fvserve = wadd(d3e_n_fvserve, m);
    return m;
}

// An account answer's stored-storage word (@112: 1 empty, 2 not, 3 a zero
// root a given finalization left unknown, which has_storage takes as not
// empty) made exact in the reader, off L, when the table did not know it
// (0): the store's storage root at the pinned epoch exactly, as
// node/state_disk3_rd.tl d3r_has_storage reads it. The leader's has_storage
// for a key xe holds then needs no store read (docs/engine/state_iface.md
// 7.1). The answer is read again when the view moved to make it exact.
@span(a20, 20, out, 128) fn d3e_fv_srne(a20: u64, out: u64) -> u64 {
    if v3t_r(out, 128, 0) == 0 || v3t_r(out, 128, 112) != 0 {
        return 0;
    }
    let ev0 = d3r_ev;
    d3r_exact();
    if d3r_ev != ev0 {
        d3r_cacct(a20, out);
        if v3t_r(out, 128, 0) == 0 || v3t_r(out, 128, 112) != 0 {
            return 0;
        }
    }
    let st = 1;
    let b = bufaddr(d3r_v2a);
    if sd2r_account(a20, b) == 1 && v3t_eq32(b, 136, 72, bufaddr(d3_eroot), 32, 0) == 0 {
        st = 2;
        if v3t_zero(mpt_sl(b, 136, 72, 32)) == 1 {
            st = 3;
        }
    }
    d3e_n_fvsrne = wadd(d3e_n_fvsrne, 1);
    return v3t_w(out, 128, 112, st);
}

// d3e_fill1's request for an account whose stored storage the table does
// not know: posted to the forked reader, when one runs (d3_fv_post).
var d3e_srk: [u8; 8];
fn d3e_srne_post(kid: u64) -> u64 {
    if d3e_fvc == 0 {
        return 0;
    }
    pf_w32(bufaddr(d3e_srk), 8, 0, kid);
    d3e_n_srpost = wadd(d3e_n_srpost, 1);
    return d3_fv_post(bufaddr(d3e_srk), 4);
}

// The reader's answer for kid into e: its key as xe's key table holds it
// now, and the committed value of that key with the epoch it holds at
// (d3r_ev after the read: the reader protocol may move its view on).
@span(e, D3E_FVE) fn d3e_fv_answer(kid: u64, e: u64) -> u64 {
    pf_zero(e, D3E_FVE);
    pf_w64(e, D3E_FVE, 0, kid);
    if (kid & D3E_FVH) != 0 {
        // the history slot asked by d3_xe_hist: the contract's slot
        if d3e_hkey(kid & D3E_FVHM) == 0 {
            return 0;
        }
        rlp_copy_from(e, D3E_FVE, 32, bufaddr(d3e_hka), 20, 0, 20);
        rlp_copy_from(e, D3E_FVE, 56, bufaddr(d3e_hks), 32, 0, 32);
        return d3e_fv_aslot(e);
    }
    if kid == 0 || kid >= xs_kcap {
        return 0;
    }
    rlp_copy_from(e, D3E_FVE, 32, xk_addr(kid), 20, 0, 20);
    let a20 = mpt_sl(e, D3E_FVE, 32, 20);
    if d3e_isacct(kid) == 1 {
        d3r_cacct(a20, mpt_sl(e, D3E_FVE, 96, 128));
        d3e_fv_srne(a20, mpt_sl(e, D3E_FVE, 96, 128));
        pf_w64(e, D3E_FVE, 8, d3r_ev);
        pf_w64(e, D3E_FVE, 24, 1);
        return 1;
    }
    rlp_copy_from(e, D3E_FVE, 56, xk_slot(kid), 32, 0, 32);
    return d3e_fv_aslot(e);
}

// A slot answer into e, whose key (@32 the address, @56 the slot) is set:
// its committed value and its owner account, each with its epoch.
@span(e, D3E_FVE) fn d3e_fv_aslot(e: u64) -> u64 {
    let a20 = mpt_sl(e, D3E_FVE, 32, 20);
    d3r_cslot(a20, mpt_sl(e, D3E_FVE, 56, 32), mpt_sl(e, D3E_FVE, 96, 32));
    pf_w64(e, D3E_FVE, 8, d3r_ev);
    d3r_cacct(a20, mpt_sl(e, D3E_FVE, 224, 128));
    d3e_fv_srne(a20, mpt_sl(e, D3E_FVE, 224, 128));
    pf_w64(e, D3E_FVE, 16, d3r_ev);
    pf_w64(e, D3E_FVE, 24, 7);
    return 1;
}

// --- the EIP-2935 history slot read ahead (fvh) --------------------------------------------
// Block N's system call writes slot (N - 1) % 8191 of the history contract
// (node/import.tl, exec/node_adapter.tl na_hist_key): a key no transaction
// names, so admission never reads it ahead, and its miss would read the
// store on L in every block. With TL_D3E_FVH=1 the store's open forks the
// fv reader (d3_xe_open, before any attach) and each block's close asks it
// for the key two blocks on (d3_xe_hist), taking the answers already
// written first, so the key is resident when its block writes it (the epoch
// rule above, as every fv answer). The process's first close asks for the
// next block's key too and waits for the reader (d3_fv_sync: the reader
// reads, L only waits), so only the first block after a start misses.

// The history key of index i (< 8191) into d3e_hka / d3e_hks: 1, or 0 for an
// index out of range.
fn d3e_hkey(i: u64) -> u64 {
    if i >= 8191 {
        return 0;
    }
    let a = bufaddr(d3e_hka);
    pf_zero(a, 20);
    pf_w8(a, 20, 2, 0xf9); pf_w8(a, 20, 3, 0x08); pf_w8(a, 20, 4, 0x27); pf_w8(a, 20, 5, 0xf1);
    pf_w8(a, 20, 6, 0xc5); pf_w8(a, 20, 7, 0x3a); pf_w8(a, 20, 8, 0x10); pf_w8(a, 20, 9, 0xcb);
    pf_w8(a, 20, 10, 0x7a); pf_w8(a, 20, 11, 0x02); pf_w8(a, 20, 12, 0x33); pf_w8(a, 20, 13, 0x5b);
    pf_w8(a, 20, 14, 0x17); pf_w8(a, 20, 15, 0x53); pf_w8(a, 20, 16, 0x20); pf_w8(a, 20, 17, 0x00);
    pf_w8(a, 20, 18, 0x29); pf_w8(a, 20, 19, 0x35);
    let s = bufaddr(d3e_hks);
    pf_zero(s, 32);
    pf_w8(s, 32, 30, (i >> 8) & 255);
    pf_w8(s, 32, 31, i & 255);
    return 1;
}

// L, at the end of the store's open (node/state_disk3.tl d3_open's last
// step, the stager running): with TL_D3E_FVH=1 the fv rings mapped, a
// reader slot reserved and the reader forked. Off by default.
fn d3_xe_open() -> u64 {
    if d3e_on == 1 || d3e_fvh == D3Fvh.On || v3t_isown() != 1 {
        return 0;
    }
    if d3s_env(bufaddr(d3e_k_fvh), 11, d3_env_read(), 0) != 1 {
        return 0;
    }
    d3e_fvchk = d3s_env(bufaddr(d3e_k_fvchk), 13, d3_env_read(), 0);
    // no reader slot left, or the fork failed: the read-ahead stays off
    // (the history key's miss reads the store, as without the knob)
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    d3e_fvh = D3Fvh.On;
    d3_fv_open();
    flush();
    let me = xo_getpid();
    let pid = xo_fork();
    if pid == 0 {
        xo_pdeath(me);
        d3_fv_reader(slot);
        d3_fv_loop();
        flush();
        xo_exit(0);
    }
    if pid >= 9223372036854775808 {
        d3e_fvh = D3Fvh.Off;
        return 0;
    }
    d3e_fvhpid = pid;
    return 0;
}

// L, at block num's close (xe/xe_nst_d3.tl xn_block_close): the answers
// written so far taken, then the history key block num + 2 writes asked
// (num + 1's too at the first close, waited for).
fn d3_xe_hist(num: BlockNum) -> u64 {
    if d3e_fvh != D3Fvh.On || d3e_on == 1 {
        return 0;
    }
    d3_fv_take();
    if d3e_fvhb == 0 {
        d3e_hpost(num % 8191);
        d3e_hpost(wadd(num, 1) % 8191);
        d3e_n_hsync = wadd(d3e_n_hsync, 1);
        if d3_fv_sync(500) == 1 {
            d3_fv_take();
        }
    } else {
        d3e_hpost(wadd(num, 1) % 8191);
    }
    d3e_fvhb = wadd(d3e_fvhb, 1);
    if (d3e_fvhb & 255) == 2 {
        d3e_fvh_line();
    }
    return 0;
}

// "state_disk3: xe fvh closes N asked N taken N stale N full N" at the
// second close and every 256th after it (stdout, as the backend's other
// lines): taken counts every fv answer inserted, here the history slots.
var d3e_m_fvh: [u8; 32] = "state_disk3: xe fvh closes ";
var d3e_m_fva: [u8; 8] = " asked ";
var d3e_m_fvt: [u8; 8] = " taken ";
var d3e_m_fvs: [u8; 8] = " stale ";
var d3e_m_fvf: [u8; 8] = " full ";
fn d3e_fvh_line() -> u64 {
    d3_say(bufaddr(d3e_m_fvh), 27);
    put_num(d3e_fvhb);
    d3_say(bufaddr(d3e_m_fva), 7);
    put_num(d3e_n_hpost);
    d3_say(bufaddr(d3e_m_fvt), 7);
    put_num(d3e_n_fvtake);
    d3_say(bufaddr(d3e_m_fvs), 7);
    put_num(d3e_n_fvstale);
    d3_say(bufaddr(d3e_m_fvf), 6);
    put_num(d3e_n_fvfull);
    put(10);
    return 0;
}

// The history key of index i asked of the reader.
fn d3e_hpost(i: u64) -> u64 {
    let q = bufaddr(d3e_hkq);
    pf_w32(q, 8, 0, D3E_FVH | i);
    let m = d3_fv_post(q, 4);
    d3e_n_hpost = wadd(d3e_n_hpost, m);
    return m;
}

// The reader's loop: answers until L asks it to stop, sleeping on word 192
// (read before the stop flag and the head, so a post or the stop after
// those reads changes it and the wait returns) when it has none, 2 ms at a
// time.
fn d3_fv_loop() -> u64 {
    let it = 0;
    while it < 4611686018427387904 fuel 4611686018427387904 {
        let c = d3e_fvcp();
        let g = pf_r64(c, D3E_FVC, 192);
        if pf_r64(c, D3E_FVC, 128) == 1 {
            return 0;
        }
        let h = pf_r64(c, D3E_FVC, 0);
        if pf_r64(c, D3E_FVC, 64) >= h {
            xo_wait(mpt_sl(c, D3E_FVC, 192, 8), g, 2000000);
        } else {
            d3_fv_serve(256);
        }
        it = it + 1;
    }
    return 0;
}

// L: a code xe's general tier set (hash, len bytes at p) into the shared
// code cache, where the stager finds it when a committed block names it.
@span(hash, 32, p, len) fn d3_xe_code(hash: CodeHash, p: u64, len: Len) -> u64 {
    d3e_owner(25);
    return d3_cadd(v3t_own(D3Site.Setcode), hash, p, len, 0);
}

// --- the stager ---------------------------------------------------------------------------

// 1 when the range being staged destroyed account kid (its DEL, or a group
// with ACH zero, before).
fn d3e_sdelp(kid: u64) -> u64 {
    let i = 0;
    while i < d3e_sdn && i < 4096 fuel 4096 {
        if d3e_sdel[i] == kid {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn d3e_sdeladd(kid: u64) -> u64 {
    if d3e_sdn >= 4096 {
        return 1;
    }
    d3e_sdel[d3e_sdn] = kid;
    d3e_sdn = d3e_sdn + 1;
    return 0;
}

// In the stager: ring range [off, off + n) staged into v2 as d3_stage_path
// stages a block: accounts first (DEL as a delete; a group as a put of its
// fields, or a delete when ACH is zero; its commitment the ACC after it,
// else zero), then slots with both hashed keys from xe's key table, which
// xe keeps until the watermark passes the block (num). 0, or a store call's
// code (95: entries outside the contract, a slot, delete or wipe of the
// Nonce precompile under TL_XE_D3P2_NM (its one writer is L's table,
// d3_xe_nm_wguard), or a kid xe freed in a block
// before num: the owner may give it to another key once the watermark
// reaches that block, which can happen before this block is staged; a kid
// freed in num itself keeps its keys until num is finalized).
fn d3e_stx_stage(off: Off, n: Len, num: BlockNum) -> u64 {
    if n > xs_wcap {
        return 95;
    }
    // the range is still xe's: L releases a block's range only past the
    // watermark (phase 2's retention, d3e_p2_release)
    if off < xw_tail() {
        return d3e_stx_released(off, num);
    }
    let end = wadd(off, n);
    d3e_sdn = 0;
    let i = off;
    let g = 0;
    while i < end && g < D3E_WMAX fuel D3E_WMAX {
        g = g + 1;
        let kid = xw_kid(i);
        let k = xw_kind(i);
        if num > 0 && xk_reusable(kid, num - 1) != 0 {
            return d3e_stx_reused(kid, num);
        }
        if k == XsKind.Slot {
            if d3e_isacct(kid) != 0 || d3e_nm_kid(kid) == 1 {
                return 95;
            }
            i = wadd(i, 1);
        } else if k == XsKind.Del {
            if d3e_nm_kid(kid) == 1 {
                return 95;
            }
            let rc = d3n_del(xk_addr(kid), xk_hown(kid));
            if rc != 0 {
                return rc;
            }
            if d3e_sdeladd(kid) != 0 {
                return 95;
            }
            i = wadd(i, 1);
        } else if k == XsKind.ABal && d3e_group(i, end) == 1 {
            let rc2 = d3e_stx_acct(i, end, kid);
            if rc2 != 0 {
                return rc2;
            }
            i = wadd(i, 3);
            if d3e_gacc(wsub(i, 3), end) == 1 {
                i = wadd(i, 1);
            }
        } else {
            return 95;
        }
    }
    let k2 = 0;
    while k2 < n fuel D3E_WMAX {
        let j = wadd(off, k2);
        if xw_kind(j) == XsKind.Slot {
            let sk = xw_kid(j);
            // the test builds' canary: the next kid's key
            sk = d3t_e_sk(sk, k2);
            let rc3 = d3n_slot(xk_addr(sk), xk_hown(sk), xk_slot(sk), xk_hslot(sk), xw_val(j));
            if rc3 != 0 {
                return rc3;
            }
        }
        k2 = k2 + 1;
    }
    return 0;
}

// The stager met kid, freed before block num: named, then 95.
fn d3e_stx_reused(kid: u64, num: u64) -> u64 {
    flush();
    d3_say(bufaddr(d3e_m_reuse), 64);
    put_num(kid);
    d3_say(bufaddr(d3e_m_rblk), 8);
    put_num(num);
    put(' ');
    put('f');
    put(' ');
    put_num(xk_freed(kid));
    put(10);
    flush();
    return 95;
}

// The account group at ring index i (inside [i, end)) of kid staged.
fn d3e_stx_acct(i: u64, end: u64, kid: u64) -> u64 {
    let ch = xw_val(wadd(i, 2));
    if v3t_zero(ch) == 1 {
        if d3e_nm_kid(kid) == 1 {
            return 95;
        }
        if d3e_sdelp(kid) == 1 {
            return 0;
        }
        if d3e_sdeladd(kid) != 0 {
            return 95;
        }
        // the Nonce precompile's storage wiped with it (TL_D3_NDB)
        return d3n_del(xk_addr(kid), xk_hown(kid));
    }
    // the commitment: the group's ACC, else zero
    let c = bufaddr(d3e_c32);
    pf_zero(c, 32);
    if d3e_gacc(i, end) == 1 {
        rlp_copy_from(c, 32, 0, xw_val(wadd(i, 3)), 32, 0, 32);
    }
    let rc = v2_put_account_h(xk_addr(kid), xk_hown(kid), d3e_nonce(xw_val(wadd(i, 1))), xw_val(i), ch, c);
    if rc != 0 {
        return rc;
    }
    return d3e_stx_code(ch);
}

// A code hash ch: its bytes put into v2 once, when the shared code cache
// holds a code the store does not (d3_xe_code).
@span(ch, 32) fn d3e_stx_code(ch: u64) -> u64 {
    if v3t_eq32(ch, 32, 0, bufaddr(d3e_kempty), 32, 0) == 1 {
        return 0;
    }
    let c = d3_cfind(ch);
    if c == 0 || c >= 524288 {
        return 0;
    }
    let ce = d3_ce(c);
    if (v3t_r(ce, D3_CE, 48) & 1) != 0 || d3e_cput[c] == 1 {
        return 0;
    }
    d3e_cput[c] = 1;
    let len = v3t_r(ce, D3_CE, 40);
    return v2_put_code(ch, d3_cbytes(v3t_r(ce, D3_CE, 32), len), len);
}

// Counters: 0 fills, 1 keys filled, 2 hand-backs, 3 reads, 4 blocks, 5
// entries streamed, 6 commits, 7 drops, 8 destroys, 9 rebuilds, 10 xe-owned
// entries now, 11 undos; the forked reader's fills: 12 kids posted, 13 not
// posted (full), 14 answers inserted, 15 skipped resident, 16 refused by the
// epoch rule, 17 skipped (key changed), 18 slots skipped (owner), 19
// answers written (in the reader).
@total fn d3_xe_stat(i: u64) -> u64 {
    if i == 0 { return d3e_n_fill; }
    if i == 1 { return d3e_n_filled; }
    if i == 2 { return d3e_n_rel; }
    if i == 3 { return d3e_n_read; }
    if i == 4 { return d3e_n_ws; }
    if i == 5 { return d3e_n_r3; }
    if i == 6 { return d3e_n_commit; }
    if i == 7 { return d3e_n_drop; }
    if i == 8 { return d3e_n_wipe; }
    if i == 9 { return d3e_n_rebuild; }
    if i == 11 { return d3e_n_undo; }
    if i == 12 { return d3e_n_fvpost; }
    if i == 13 { return d3e_n_fvfull; }
    if i == 14 { return d3e_n_fvtake; }
    if i == 15 { return d3e_n_fvres; }
    if i == 16 { return d3e_n_fvstale; }
    if i == 17 { return d3e_n_fvkey; }
    if i == 18 { return d3e_n_fvown; }
    if i == 19 { return d3e_n_fvserve; }
    return v3t_xo_n();
}
unitless d3e_cq_r.off "an offset in the commit records' header, kept u64: callers pass constants, as d3x_cr's";
unitless d3e_cq_w.off "an offset in the commit records' header, kept u64: callers pass constants, as d3x_cw's";

// --- phase 2's start (TL_XE_D3P2, docs/engine/state_iface.md 7.1) -------------------------
// Phase 2 attaches the seam before the store opens, and the store's stager
// and r3's workers fork over xe's regions: so with TL_XE_D3P2=1 they are
// mapped and owned here, before the open (xe/xe_nst_d3.tl xn_p2_regions,
// xe/xe_in.tl xin_premap), instead of at xe intake's start. Without the
// knob nothing changes. 1 when mapped.
var d3e_k_p2: [u8; 16] = "TL_XE_D3P2=";
var d3e_m_p2rg: [u8; 48] = "state_disk3: TL_XE_D3P2 regions before the open ";
fn d3_xe_p2_regions() -> u64 {
    if d3s_env(bufaddr(d3e_k_p2), 11, d3_env_read(), 0) != 1 {
        return 0;
    }
    let r = xn_p2_regions();
    d3_say(bufaddr(d3e_m_p2rg), 48);
    put_num(r);
    put(10);
    return r;
}

var d3e_m_rel: [u8; 64] = "\nstate_disk3: xe stager: a range released before its stage, at ";
fn d3e_stx_released(off: Off, num: BlockNum) -> u64 {
    flush();
    d3_say(bufaddr(d3e_m_rel), 64);
    put_num(off);
    d3_say(bufaddr(d3e_m_rblk), 8);
    put_num(num);
    put(10);
    flush();
    return 95;
}

// --- phase 2 (TL_XE_D3P2, docs/engine/state_iface.md 7.1) ---------------------------------
// The node's block lifecycle over the seam, L only. TL_XE_D3P2=1 (off by
// default until its box A/B wins) turns it on at the store's open when xe's
// write front is linked (xe/xe_nst_d3.tl xn_wfront_on: the general tier's
// tip store live, so no key has two writers) and xe's state regions are
// this process's (xs_isown); else it says why and phase 1 stays (bk_state
// on L). Under it node/state_disk3.tl's block calls take these paths:
//   bk_state_begin_block -> d3_xe_p2_open: the block's write-set range
//     opened (xw_begin) and parked (xw_park) for xn_wr's writes;
//   state_root / bk_state_commit -> d3_xe_p2_root: the range closed (the
//     kids sealed, xn_wf_close; xw_unpark, xw_end), streamed into r3
//     (xc_block), r3 closed and rooted (d3_xe_close, d3_xe_root): the root;
//   ovl_open -> the parent's digest kept; ovl_seal -> d3_xe_p2_seal: the
//     block registered on it (d3_block_ws);
//   bk_state_abort, ovl_drop of the open block, xn_block_close with ok 0 ->
//     d3_xe_p2_reject: a closed block undone (xc_undo), never registered;
//     an open one closed first, so its entries are undone the same way;
//   ovl_commit -> d3_xe_p2_commit: a registered block, the head's child,
//     committed (d3_commit: its commit record for the stager), its ring range
//     kept until the stager and r3 are past it (d3_xe_committed), then
//     released (xw_release) with the watermark (xs_set_committed);
//   ovl_drop -> d3_xe_drop: a pending block and its descendants forgotten,
//     no commit record ever.
// A block is registered only once rooted (d3_block_ws takes the parked
// close), and only a registered block commits (d3_commit halts on any
// other digest), in chain order (its parent must be the head).
machine D3P2 {
    Off, On;
    Off -> On;
}
var d3e_p2: D3P2;
// TL_XE_D3P2_NM: the NonceManager channel under phase 2 (owner slots in v3t).
machine D3P2Nm {
    Off, On;
    Off -> On;
}
var d3e_nm: D3P2Nm;
// The block L has: none (Idle), its range open (Open), closed and rooted
// (Shut, until it is registered or undone).
machine D3P2Blk {
    Idle, Open, Shut;
    Idle -> Open;
    Open -> Shut;
    Shut -> Idle;
    * -> Idle;
}
var d3e_p2b: D3P2Blk;
var d3e_p2num: BlockNum;           // the block's number
var d3e_p2off: u64;                // its closed range [off, off + n)
var d3e_p2n: u64;
var d3e_p2root: [u8; 32];          // its root (d3_xe_root)
var d3e_p2par: [u8; 32];           // the digest the next block is built on (ovl_open)
// committed blocks whose ring range waits for the watermark: number, range end
const D3E_P2Q = 64;
var d3e_p2qn: [u64; 64];
var d3e_p2qe: [u64; 64];
var d3e_p2qh: u64;                 // pushed
var d3e_p2qt: u64;                 // released
var d3e_n_p2blk: u64;              // blocks registered
var d3e_n_p2rej: u64;              // blocks undone
var d3e_n_p2com: u64;              // blocks committed
var d3e_n_p2rel: u64;              // ranges released
var d3e_m_p2no: [u8; 64] = "state_disk3: TL_XE_D3P2=1 refused, phase 1 kept: ";
var d3e_m_p2wf: [u8; 48] = "xe's write front is not linked";
var d3e_m_p2xs: [u8; 48] = "xe's state regions are not open";
var d3e_m_p2sx: [u8; 48] = "the stager is off (TL_D3_STX=1, TL_D3_R3=1)";
var d3e_k_p2sx: [u8; 16] = "TL_D3_STX=";
var d3e_k_p2r3: [u8; 16] = "TL_D3_R3=";

@total fn d3_xe_p2_on() -> u64 {
    if d3e_p2 == D3P2.On {
        return 1;
    }
    return 0;
}

// ovl_has under phase 2: 1 when d32 is a block the seam holds (registered
// by d3_xe_p2_seal, pending) or its committed head. disk3's own sealed
// slots (d3_find) hold none of phase 2's blocks, so without this every
// sealed block read as absent and the voter re-executed it from the tip
// (ImpErr.StateRoot, propose code 27).
@span(d32, 32) fn d3_xe_p2_has(d32: u64) -> u64 {
    if d3e_find(d32) == D3E_NONE {
        return 0;
    }
    return 1;
}

// L, before the store opens (node/state_disk3.tl sb_store_load): phase 2
// on when asked and possible. 1 when on.
fn d3_xe_p2_start() -> u64 {
    if d3e_p2 == D3P2.On || d3s_env(bufaddr(d3e_k_p2), 11, d3_env_read(), 0) != 1 {
        return 0;
    }
    xn_p2_set(1);
    // a phase-2 block commits through the stager (d3_commit: the leader's
    // role), whose ring r3 roots: without both its first commit would halt
    if d3s_env(bufaddr(d3e_k_p2sx), 10, d3_env_read(), 0) != 1 || d3s_env(bufaddr(d3e_k_p2r3), 9, d3_env_read(), 1) != 1 {
        return d3e_p2_refuse(bufaddr(d3e_m_p2sx));
    }
    if xn_wfront_on() != 1 {
        return d3e_p2_refuse(bufaddr(d3e_m_p2wf));
    }
    if xs_isown() != 1 {
        return d3e_p2_refuse(bufaddr(d3e_m_p2xs));
    }
    d3_xe_attach();
    d3e_p2s = d3s_env(bufaddr(d3e_k_p2s), 10, d3_env_read(), 0);
    if d3e_p2s == 1 {
        d3e_p2s = D3E_P2SB;
    }
    d3e_p2h = 0;
    d3e_p2w = 0;
    if d3e_p2s != 0 {
        d3e_p2h = d3s_env(bufaddr(d3e_k_p2h), 10, d3_env_read(), 0);
        d3e_p2w = d3s_env(bufaddr(d3e_k_p2w), 10, d3_env_read(), 0) & 1;
    }
    d3_xe_nm_env();
    if d3e_nm == D3P2Nm.On {
        d3_say(bufaddr(d3e_m_nmon), 64);
        put(10);
    }
    d3e_p2 = D3P2.On;
    return 1;
}

// --- phase 2's early stream (TL_XE_P2S, off by default until its box A/B
// wins) ---
// TL_XE_P2S=1 (or a batch size in entries, 2 and up): while block L's range
// is open, each batch of entries xn_wr_p2 put (the hot segment's slot
// writes, append-only, so final once put) goes to r3 as soon as it fills:
// the kids sealed first (xk_hseal, one keccak256_many batch), then
// d3_r3_range from where the last batch ended, so r3's workers apply and
// hash them while the block runs rather than after its close. The close
// (xc_block) streams only the rest: the last part batch and the general
// tier's entries (xg_emit, emitted at the close). Off: nothing streams
// before the close, as before.
const D3E_P2SB = 512;
var d3e_k_p2s: [u8; 16] = "TL_XE_P2S=";
var d3e_p2s: u64;                  // entries per early batch (0: off)
// TL_XE_P2H=K (with TL_XE_P2S; off by default until its box A/B wins):
// after every K early batches, r3's workers hash what they hold so far
// (store/r3.tl r3_pass, the hot leaves too), so each batch's subtrees are
// hashed while the block runs and the close's root joins only the top
// branches and the close's own entries. 0: no pass asked, as before.
var d3e_k_p2h: [u8; 16] = "TL_XE_P2H=";
var d3e_p2h: u64;                  // early batches between passes (0: off)
var d3e_p2hn: u64;                 // early batches since the last pass
// TL_XE_P2W=1 (with TL_XE_P2S; off by default until its box A/B wins):
// each early batch goes to r3's workers as one XRANGE (d3e_r3_wrange)
// rather than a record a write; under r3's regions (TL_D3_R3_SPLIT, whose
// routing is L's) the batches stream as before.
var d3e_k_p2w: [u8; 16] = "TL_XE_P2W=";
var d3e_p2w: u64;                  // 1: early batches as XRANGEs

// xn_wr_p2, after each put: a full batch streamed. 1 when one was.
fn d3_xe_p2_stream(o: XsOwn) -> u64 {
    if d3e_p2s == 0 || d3e_p2b != D3P2Blk.Open {
        return 0;
    }
    let from = xw_off();
    if d3e_r3part == 1 {
        from = d3e_r3hw;
    }
    let n = wsub(xw_head(), from);
    if n < d3e_p2s || n > xs_wcap {
        return 0;
    }
    let t0 = r3s_now();
    xk_hseal(o);
    d3e_p2t[9] = wadd(d3e_p2t[9], wsub(r3s_now(), t0));
    if d3e_p2w == 1 && d3s_spl == 0 {
        d3e_r3_wrange(from, n);
    } else {
        d3_r3_range(from, n);
    }
    if d3e_p2h != 0 {
        d3e_p2hn = wadd(d3e_p2hn, 1);
        if d3e_p2hn >= d3e_p2h {
            d3e_p2hn = 0;
            r3_pass(r3_prod(D3E_P_RANGE), 1);
        }
    }
    d3e_p2t[7] = wadd(d3e_p2t[7], wsub(r3s_now(), t0));
    d3e_p2t[8] = wadd(d3e_p2t[8], n);
    return 1;
}

// TL_XE_D3P2_NM=1 read once phase 2 is on (d3_xe_p2_start; the seam's
// driver, src-tl/tests/d3xe_seam.tl, under TL_DZ_P2=1).
fn d3_xe_nm_env() -> u64 {
    if d3e_nm == D3P2Nm.Off && d3s_env(bufaddr(d3e_k_nm), 14, d3_env_read(), 0) == 1 {
        d3e_nm = D3P2Nm.On;
    }
    return 0;
}

@span(why, 48) fn d3e_p2_refuse(why: u64) -> u64 {
    xn_p2_set(0);
    d3_say(bufaddr(d3e_m_p2no), 50);
    d3_say(why, 48);
    put(10);
    return 0;
}

// --- the Nonce precompile's channel under phase 2 (TL_XE_D3P2_NM) -------------------------
// TL_XE_D3P2_NM=1 with phase 2 (off by default until its box A/B wins):
// the Nonce precompile's storage (node/state_disk3_hot.tl d3h_naddr) has
// one writer, L's record table, never xe's write front. Each phase-2 block
// opens a table block on its parent's (d3e_nm_open: d3e_vx1, the pending
// block's table slot), whose writes (node/state_disk3.tl d3_nm_sput) stream
// live into r3 before the block's close, so its root holds them; its seal
// seals the table block (d3_xe_p2_seal), its reject aborts it
// (d3e_nm_end), its drop drops it (d3_xe_drop), and its commit writes its
// slots as ops of the block's commit record (d3e_nm_ops, applied by the
// stager before the ring range: node/state_disk3_stx.tl d3x_apply) and
// commits the table block (d3e_nm_commit). xe's write front routes the
// precompile's slots here (xe/xe_nst_d3.tl xn_wr). One that reaches xe's
// write set anyway (xn_wr_p2, the general tier's d3g_sstore) and a delete
// or wipe of the account (d3g_destroy, d3g_set_account with a zero code
// hash) halt (95, d3_xe_nm_wguard); the stager refuses (95) a range that
// holds a slot, a delete or a wipe of it (d3e_stx_stage). The account's
// fields stay xe's.
var d3e_k_nm: [u8; 16] = "TL_XE_D3P2_NM=";
var d3e_m_nmon: [u8; 64] = "state_disk3: TL_XE_D3P2_NM=1: Nonce slots go through L's table";
const D3E_M_NMW = 65;
var d3e_m_nmw: [u8; 65] = "\nstate_disk3: TL_XE_D3P2_NM: xe wrote the Nonce precompile, site ";
var d3e_vx1: [u64; 1040];          // pending block x's table slot + 1 (0: none)
const D3E_NMCP = 4096;             // xe_gw_d3.tl XG_CPMAX
var d3e_nmcp: [u64; 4096];         // checkpoint id's table journal length
var d3e_n_nmops: u64;              // slots committed through the channel

// d3_xe_nm_env runs only once phase 2 is on: d3_xe_p2_start after its
// refusals (the node), or the seam's driver under TL_DZ_P2=1, which drives
// phase 2's calls without d3_xe_p2_start.
@total fn d3_xe_nm_on() -> u64 {
    if d3e_nm == D3P2Nm.On {
        return 1;
    }
    return 0;
}

// 1 when a20 is the Nonce precompile under the channel.
@span(a20, 20) fn d3_xe_nm_own(a20: u64) -> u64 {
    if d3_xe_nm_on() == 1 && pf_cmp20(a20, bufaddr(d3h_naddr)) == 1 {
        return 1;
    }
    return 0;
}

// xe's write set meets the Nonce precompile under the channel at site (1
// xn_wr_p2, 2 d3g_sstore, 3 d3g_destroy, 4 d3g_set_account's wipe): its
// storage has one writer, L's table, so a write or a delete reaching xe is
// a routing fault, and the node halts (95) rather than seal a block whose
// storage two writers wrote. One site for every write front. 0 otherwise.
@span(a20, 20) fn d3_xe_nm_wguard(a20: u64, site: u64) -> u64 {
    if d3_xe_nm_own(a20) == 1 {
        flush();
        d3_say(bufaddr(d3e_m_nmw), D3E_M_NMW);
        put_num(site);
        put(10);
        // exit 95 through d3_rc's one halt site (no new site: halts_input
        // stays at its ratchet)
        return d3_rc(5, site);
    }
    return 0;
}

// The stager's check of a range's kid: 1 when it is the Nonce precompile's
// under the channel (the test builds' canary 11: every kid).
fn d3e_nm_kid(kid: u64) -> u64 {
    if d3_xe_nm_own(xk_addr(kid)) == 1 || d3t_e_p2(11) == 1 {
        return 1;
    }
    return 0;
}

// The table positioned at parent d32's sealed block (its base when d32 is
// the head), so the next block's reads before d3_xe_p2_open (xe's hot
// segment's) see the parent's slots, as phase 2's tip gives xe its own.
// 0, or 1 when d32 has none. No block may be open.
@span(d32, 32) fn d3e_nm_at(d32: u64) -> u64 {
    let vx = V3T_NONE;
    let p = d3e_find(d32);
    if p == D3E_NONE {
        return 1;
    }
    if p < D3E_OV {
        let pv = d3e_vx1[p];
        if pv == 0 {
            return 1;
        }
        vx = pv - 1;
    }
    v3t_position(vx);
    return 0;
}

// d3_xe_p2_open: the table block opened on the parent's (the table's base
// when the parent is the head). 0, or 1 when it cannot be.
fn d3e_nm_open() -> u64 {
    if d3_xe_nm_on() == 0 {
        return 0;
    }
    if d3e_nm_at(bufaddr(d3e_p2par)) != 0 {
        return 1;
    }
    if v3t_begin() == V3T_NONE {
        return 1;
    }
    // r3 at the open block, so its writes stream live (d3s_sput)
    d3s_sync();
    // the test builds' canary 10: an xe write of the precompile's slot
    if d3t_e_p2(10) == 1 {
        d3_xe_nm_wguard(bufaddr(d3h_naddr), 1);
    }
    return 0;
}

// The open table block aborted (a block L will not register).
fn d3e_nm_end() -> u64 {
    if d3_xe_nm_on() == 1 && v3t_open_slot() != V3T_NONE {
        d3s_abort();
    }
    return 0;
}

// state_checkpoint: the table's journal length at checkpoint id.
fn d3_xe_nm_cp(id: u64) -> u64 {
    if d3_xe_nm_on() == 0 || id == 0 || id > D3E_NMCP {
        return id;
    }
    d3e_nmcp[id - 1] = v3t_checkpoint();
    return id;
}

// state_revert: the table block's writes since checkpoint id undone.
// IfRes.Ok, or IfRes.Invalid when they cannot be.
fn d3_xe_nm_rv(id: u64) -> u64 {
    if d3_xe_nm_on() == 0 {
        return IfRes.Ok;
    }
    if id == 0 || id > D3E_NMCP || v3t_open_slot() == V3T_NONE {
        return IfRes.Invalid;
    }
    if d3s_revert(d3e_nmcp[id - 1]) != 0 {
        return IfRes.Invalid;
    }
    return IfRes.Ok;
}

// d3_commit: table slot vx's slot writes as Slot ops (node/state_disk3_stx.tl
// D3xOp, 168 bytes each) in xe's byte ring; the ring offset, bytes and
// count in commit record c (@96, @104, @112). How many.
@span(c, 128) fn d3e_nm_ops(c: u64, vx: u64) -> u64 {
    pf_w64(c, D3E_CE, 96, 0);
    pf_w64(c, D3E_CE, 104, 0);
    pf_w64(c, D3E_CE, 112, 0);
    let n = 0;
    let u = v3t_ov_slist(vx);
    while u != 0 && n < V3T_SVMAX fuel V3T_SVMAX {
        n = n + 1;
        u = v3t_sv_next(u);
    }
    if n == 0 {
        return 0;
    }
    // one contiguous run of n ops in the ring (d3e_xalloc), each written
    // through its own 168-byte view
    let bytes = wmul(n, 168);
    let off = d3e_xalloc(bytes);
    let k = 0;
    let at = 0;
    let it = 0;
    u = v3t_ov_slist(vx);
    while u != 0 && k < n && it < V3T_SVMAX fuel V3T_SVMAX {
        it = it + 1;
        let e = v3t_sv_ent(u);
        let a = v3t_sacct(e);
        if v3t_aexists(a) == 1 || d3_xe_nm_own(v3t_aaddr(a)) == 1 {
            let w = d3e_xat(wadd(off, at), 168);
            pf_zero(w, 168);
            pf_w64(w, 168, 0, D3xOp.Slot);
            pf_w64(w, 168, 8, 168);
            rlp_copy_from(w, 168, 16, v3t_aaddr(a), 20, 0, 20);
            v3t_cp32(w, 168, 40, v3t_ahk(a), 32, 0);
            v3t_cp32(w, 168, 72, v3t_sslot32(e), 32, 0);
            v3t_cp32(w, 168, 104, v3t_shs(e), 32, 0);
            v3t_cp32(w, 168, 136, v3t_sv(u), V3T_SV, 40);
            at = wadd(at, 168);
            k = k + 1;
        }
        u = v3t_sv_next(u);
    }
    pf_w64(c, D3E_CE, 96, off);
    pf_w64(c, D3E_CE, 104, at);
    pf_w64(c, D3E_CE, 112, k);
    d3e_n_nmops = wadd(d3e_n_nmops, k);
    return k;
}

// d3_commit: table slot vx (the committed block's) committed, the table at
// it first. 0, or 1 when it cannot be.
fn d3e_nm_commit(vx: u64) -> u64 {
    d3h_commit0(vx);
    if vx >= 1040 {
        return 1;
    }
    if v3t_on[vx] == 0 {
        v3t_position(vx);
    }
    if d3s_commit10(vx) != 0 {
        return 1;
    }
    return 0;
}

// L, once the store is open: the seam's head is the store's.
@span(d32, 32) fn d3_xe_p2_ready(d32: u64, num: BlockNum) -> u64 {
    if d3e_p2 != D3P2.On {
        return 0;
    }
    d3_xe_head(d32, num);
    v3t_cp32(bufaddr(d3e_p2par), 32, 0, d32, 32, 0);
    return 0;
}

// ovl_open: the next block is built on d32 (0: the head).
@span(d32, 32) fn d3_xe_p2_parent(d32: u64) -> u64 {
    d3_xe_p2_reject();
    v3t_cp32(bufaddr(d3e_p2par), 32, 0, d32, 32, 0);
    if d3_xe_nm_on() == 1 {
        d3e_nm_at(bufaddr(d3e_p2par));
    }
    return 0;
}

fn d3_xe_p2_parent_head() -> u64 {
    d3_xe_p2_reject();
    v3t_cp32(bufaddr(d3e_p2par), 32, 0, bufaddr(d3e_head), 32, 0);
    if d3_xe_nm_on() == 1 {
        d3e_nm_at(bufaddr(d3e_p2par));
    }
    return 0;
}

// bk_state_begin_block: block num's range opened and parked.
fn d3_xe_p2_open(num: BlockNum) -> u64 {
    d3_xe_p2_reject();
    if d3e_nm_open() != 0 {
        d3e_nm_end();
        d3e_p2b = D3P2Blk.Idle;
        return IfRes.Invalid;
    }
    d3e_p2b = D3P2Blk.Idle;
    let o = xs_own(31);
    let b = xw_begin(o, num);
    if b == 0 {
        d3e_nm_end();
        return IfRes.Invalid;
    }
    if xw_park(b) != 0 {
        d3e_nm_end();
        return IfRes.Invalid;
    }
    d3e_p2num = num;
    d3e_p2t[7] = 0;
    d3e_p2t[8] = 0;
    d3e_p2t[9] = 0;
    d3e_p2hn = 0;
    d3e_p2b = D3P2Blk.Open;
    return IfRes.Ok;
}

// The open range closed, streamed, closed in r3 and rooted (L).
fn d3e_p2_close() -> u64 {
    let t0 = r3s_now();
    xn_wf_close();
    let t1 = r3s_now();
    let o = xs_own(32);
    let b = xw_unpark(o);
    if b == 0 {
        // the caller resets the block (no range: nothing to undo)
        return IfRes.Invalid;
    }
    let n = xw_end(b);
    let off = xw_off();
    let t2 = r3s_now();
    d3e_p2_free(o, off, n);
    let t3 = r3s_now();
    if d3t_e_p2(8) == 1 && n > 0 {
        // canary 8: the last write never reaches r3
        xc_block(o, off, n - 1);
    } else {
        xc_block(o, off, n);
    }
    let t4 = r3s_now();
    let c = d3_xe_close(d3e_p2num);
    let t5 = r3s_now();
    d3_xe_root(c, bufaddr(d3e_p2root));
    let t6 = r3s_now();
    d3e_p2t[0] = wsub(t1, t0);
    d3e_p2t[1] = wsub(t2, t1);
    d3e_p2t[2] = wsub(t3, t2);
    d3e_p2t[3] = wsub(t4, t3);
    d3e_p2t[4] = wsub(t5, t4);
    d3e_p2t[5] = wsub(t6, t5);
    d3e_p2t[6] = n;
    d3e_p2off = off;
    d3e_p2n = n;
    if d3e_p2b == D3P2Blk.Open {
        d3e_p2b = D3P2Blk.Shut;
    }
    return IfRes.Ok;
}

// The last close's stages (XP line, phase 2 only; d3e_p2_close runs only
// under TL_XE_D3P2=1, so nothing is timed or printed without it): the
// kids sealed (xn_wf_close), the range ended (xw_unpark, xw_end), its kids
// freed (d3e_p2_free), streamed into r3 (xc_block), r3 closed
// (d3_xe_close) and rooted (d3_xe_root, its wait), in us, and the
// range's writes; then the early stream's time (p2_st), its entries
// (p2_sn) and the part of p2_st its seals took (p2_ss, xk_hseal).
var d3e_p2t: [u64; 10];
fn d3_xe_p2_tprint() -> u64 {
    if d3_xe_p2_on() != 1 {
        return 0;
    }
    put(' '); put('p'); put('2'); put('_'); put('w'); put('f'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[0] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('e'); put('n'); put('d'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[1] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('f'); put('r'); put('e'); put('e'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[2] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('x'); put('c'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[3] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('c'); put('l'); put('s'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[4] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('r'); put('t'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[5] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('w'); put('n'); put('=');
    put_num(d3e_p2t[6]);
    put(' '); put('p'); put('2'); put('_'); put('s'); put('t'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[7] / 1000);
    put(' '); put('p'); put('2'); put('_'); put('s'); put('n'); put('=');
    put_num(d3e_p2t[8]);
    put(' '); put('p'); put('2'); put('_'); put('s'); put('s'); put('_'); put('u'); put('s'); put('=');
    put_num(d3e_p2t[9] / 1000);
    return 0;
}

// state_root, bk_state_commit: the block's root into out32 (its range
// closed first when open).
@span(out32, 32) fn d3_xe_p2_root(out32: u64) -> u64 {
    if d3e_p2b == D3P2Blk.Open {
        if d3e_p2_close() != IfRes.Ok {
            d3e_p2b = D3P2Blk.Idle;
            v3t_z32(out32, 32, 0);
            return IfRes.Invalid;
        }
    }
    if d3e_p2b != D3P2Blk.Shut {
        v3t_z32(out32, 32, 0);
        return IfRes.Invalid;
    }
    if xn_wf_refused() == 1 {
        // the general tier refused the block (xe_gw_d3.tl xg_refuse): undone
        d3_xe_p2_reject();
        v3t_z32(out32, 32, 0);
        return IfRes.Invalid;
    }
    return v3t_cp32(out32, 32, 0, bufaddr(d3e_p2root), 32, 0);
}

// The last closed range (tests): its first index (which 0) or count (1).
fn d3_xe_p2_range(which: u64) -> u64 {
    if which == 0 {
        return d3e_p2off;
    }
    return d3e_p2n;
}

// ovl_seal: the closed block registered as d32 on the parent ovl_open named.
@span(d32, 32) fn d3_xe_p2_seal(d32: u64) -> u64 {
    if d3e_p2b == D3P2Blk.Open {
        if d3e_p2_close() != IfRes.Ok {
            d3e_p2b = D3P2Blk.Idle;
            return IfRes.Invalid;
        }
    }
    if d3e_p2b != D3P2Blk.Shut {
        return IfRes.Invalid;
    }
    if xn_wf_refused() == 1 || d3e_find(d32) != D3E_NONE {
        // a digest L already holds (the head, or pending: the node builds
        // its own proposal again when it verifies it): refused as disk3's
        // ovl_seal refuses one, with this copy's range undone, rather than
        // d3_block_ws's halt (site 9)
        d3_xe_p2_reject();
        return IfRes.Invalid;
    }
    if d3_xe_nm_on() == 1 && v3t_open_slot() >= V3T_OV {
        // no table block under it: refused here, before d3_block_ws
        // registers it, so v3t_seal below (none exactly when the open slot
        // is >= V3T_OV) always seals one and its table slot is never 0
        d3_xe_p2_reject();
        return IfRes.Invalid;
    }
    d3_block_ws(d32, bufaddr(d3e_p2par), d3e_p2off, d3e_p2n);
    if d3_xe_nm_on() == 1 {
        let nx = d3e_find(d32);
        let vs = v3t_seal();
        if nx < D3E_OV {
            if vs != V3T_NONE {
                d3e_vx1[nx] = wadd(vs, 1);
            }
        }
    }
    d3e_p2b = D3P2Blk.Idle;
    d3e_n_p2blk = wadd(d3e_n_p2blk, 1);
    return IfRes.Ok;
}

// A block L will not register: undone in r3 (closed first when open).
// Nothing when L has none.
fn d3_xe_p2_reject() -> u64 {
    d3e_nm_end();
    if d3e_p2b == D3P2Blk.Open {
        if d3e_p2_close() != IfRes.Ok {
            d3e_p2b = D3P2Blk.Idle;
            return 0;
        }
    }
    if d3e_p2b != D3P2Blk.Shut {
        return 0;
    }
    // xe's tips back to the block's start (node/state_disk3_gw.tl)
    d3g_reject(d3e_p2off, d3e_p2n);
    xc_undo(xs_own(33), d3e_p2off, d3e_p2n);
    d3e_p2b = D3P2Blk.Idle;
    d3e_n_p2rej = wadd(d3e_n_p2rej, 1);
    return 1;
}

// ovl_commit: registered block d32 committed (the head's child), then the
// ring released up to every committed block the stager and r3 are past.
@span(d32, 32) fn d3_xe_p2_commit(d32: u64) -> u64 {
    let g = bufaddr(d3e_p2rg);
    let x = d3e_find(d32);
    // only a registered block, the head's child (chain order): else refused
    if x >= D3E_OV || d3e_par[x] != D3E_NONE || d3_ws_of(d32, g) != 0 {
        return IfRes.Invalid;
    }
    if d3_xe_nm_on() == 1 && (d3e_vx1[x] == 0 || v3t_open_slot() != V3T_NONE) {
        // the table commits with no block open (as phase 1's ovl_commit)
        return IfRes.Invalid;
    }
    let num = d3e_num[x];
    let end = wadd(pf_r64(g, 16, 0), pf_r64(g, 16, 8));
    d3_commit(d32);
    d3e_n_p2com = wadd(d3e_n_p2com, 1);
    if wsub(d3e_p2qh, d3e_p2qt) >= D3E_P2Q {
        // the watermark is 64 blocks behind: the oldest released when it
        // passes, else the ring keeps it (counted by the next release)
        d3e_p2_release();
    }
    if wsub(d3e_p2qh, d3e_p2qt) < D3E_P2Q {
        let q = d3e_p2qh % D3E_P2Q;
        d3e_p2qn[q] = num;
        d3e_p2qe[q] = end;
        d3e_p2qh = wadd(d3e_p2qh, 1);
    }
    d3e_p2_release();
    return IfRes.Ok;
}
var d3e_p2rg: [u8; 16];

// The committed ranges at or below the watermark released, oldest first.
// With the write front linked, the closed block's kids freed with its number (xe_st.tl xk_free; a kid
// the range names twice is freed once): a later block that writes the key
// interns it again (revived), so a kid is reclaimed only once no block above
// the watermark names it. A refused free (an older number after a fork
// switch, the free queue full) keeps the kid live.
fn d3e_p2_free(o: XsOwn, off: Off, n: Len) -> u64 {
    // only with the write front linked: its every write interns its kid
    // (xe_nst_d3.tl xn_wr_p2, xe_gw_d3.tl xg_kid), which revives a freed one;
    // a driver that names kids across blocks without interning keeps them
    if xn_wfront_on() != 1 || n > xs_wcap {
        return 0;
    }
    let i = 0;
    while i < n fuel D3E_WMAX {
        let kid = xw_kid(wadd(off, i));
        if kid != 0 && kid < xs_kcap {
            xk_free(o, kid, d3e_p2num);
        }
        i = i + 1;
    }
    return 0;
}

fn d3e_p2_release() -> u64 {
    let w = d3_xe_committed();
    let o = xs_own(34);
    if w > xs_committed() {
        xs_set_committed(o, w);
    }
    // the kids freed in blocks at or below the watermark and not interned
    // since go back to the free stack; each one's tip cell is dropped, so a
    // kid reused for another key fills afresh (node/state_disk3_gw.tl)
    let f0 = xs_fsn;
    if xn_wfront_on() == 1 {
        xk_reclaim(o, w);
    }
    let fi = f0;
    while fi < xs_fsn && fi < xs_kcap fuel D3E_WMAX {
        d3g_drop(load64(xs_fse(fi)));
        fi = fi + 1;
    }
    let k = 0;
    while d3e_p2qt < d3e_p2qh && k < D3E_P2Q fuel 64 {
        let q = d3e_p2qt % D3E_P2Q;
        if d3e_p2qn[q] > w && d3t_e_p2(9) == 0 {
            break;
        }
        xw_release(o, d3e_p2qe[q]);
        d3e_p2qt = wadd(d3e_p2qt, 1);
        d3e_n_p2rel = wadd(d3e_n_p2rel, 1);
        k = k + 1;
    }
    return k;
}
