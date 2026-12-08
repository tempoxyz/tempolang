// ndb.tl: the Nonce precompile's storage as a database of its own
// (TL_D3_NDB, docs/engine/ndb.md), prefix ndb_: its finalized slots (the
// expiring-nonce ring, its pointer, the seen set and the 2D nonces) in one
// resident table by hashed slot, with versions for readers at older epochs,
// its own write-ahead log and its checkpoint (store/ndb_log.tl). Never in
// v2's staging, layers, pages or merges.
//
// The table: MAP_SHARED mappings made before any fork (ndb_init), so every
// process the node forks reads them; one writer at a time (the store's
// owner at open, the stager after it forks: node/state_disk3_ndb.tl).
//   cells (NDB_NC of NDB_CE bytes, open addressing with linear probing by
//   hashed slot): 0 word ((stamp + 1) << 1 | busy; 0 an empty cell), 8
//   prev (the sequence + 1 of the version it replaced, 0: the key was
//   absent before its stamp), 16 hashed slot, 48 value (32 bytes
//   big-endian; zero is a value like any other)
//   versions (a ring of NDB_NV of NDB_VE bytes, appended in order): 0 seq
//   + 1, 8 stamp + 1 of the value it holds, 16 prev, 32 value
//   header (NDB_HB): 0 magic, 8 epoch applied + 1, 16 block applied, 24
//   versions appended, 32 live cells, 40 cells with a nonzero value, 48
//   the storage root at that block, 80 the table's generation (odd while a
//   reap moves cells), 88 scan since (a checkpoint's scan began then, in
//   CLOCK_MONOTONIC ns; 0 none), 96 the reap queue's head and 104 its tail
//   (entries pushed and popped), 112 cells removed, 120 reaps deferred by a
//   scan, 128 queue entries lost to a full queue, 136 the sweep's epoch + 1
//   (the latest zero written without a queue entry: a wipe's, or one a full
//   queue lost; 0 none)
//   reap queue (after the header in the same mapping: a ring of NDB_NQ
//   entries of NDB_QE bytes): 0 hashed slot, 32 the epoch it was zeroed
// A write of hs := v at epoch e (ndb_put): the cell's current (value,
// stamp, prev) appended as a version, then under the busy bit the value,
// stamp e and prev that version; a new key's cell takes busy, its key,
// value and prev 0, then its word. Every write of a zero value queues (hs,
// e). A reader (ndb_get_at) copies a cell between two reads of its word
// (a change between them, or busy, reads it again), takes the value when
// the stamp is at or before its epoch, else walks prev through the
// versions to the newest at or before it: a version whose seq is not the
// one named was reused (the reader is too far behind: 2, it pins newer);
// absent is zero. The newest value (ndb_get) is the store owner's miss
// answer: every key the record table misses was last changed at or before
// the stager's last applied block (the record table's eviction limit), so
// no write to it is in flight.
//
// Removal (ndb_reap(e), the writer's, after each publish): every queued
// (hs, z) with z + NDB_R <= e whose cell still holds zero stamped z (not
// written since) is deleted by linear probing's backward shift (the cells
// after it on its cluster move up; no tombstone). A key removed was zero at
// every epoch a reader may still ask for (one more than NDB_R behind is
// refused), so absent answers it. Moves change where a key is found, so
// they run under the generation word: odd while a pass moves cells (at
// most NDB_RC removals a step), even otherwise. Probing readers read it
// before (waiting while it is odd) and after their probe and probe again
// when it changed; a scan of every cell (the checkpoint, store/ndb_log.tl
// ndbc_write) fails when it changed over the scan. While a scan runs (scan
// since set and younger than NDB_SCAN_NS) reaps wait, unless the queue is
// past NDB_QHI (then the scan fails and is retried at a later
// generation). Zeros without a queue entry (a wipe writes none: every
// nonzero value at once; a full queue loses one) are removed by a sweep of
// every cell once the latest of them is NDB_R epochs old (ndb_sweep, in
// the reap: each cell holding a zero stamped NDB_R or more epochs back).
//
// No halts: errors return (NDB_E_*) and the caller stops the store.

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless ndb_hw "off: a header word's byte offset, one of the NDB_H_* constants";
unitless ndb_hwset "off: a header word's byte offset, one of the NDB_H_* constants";
unitless ndb_epoch "the table's own epoch counter (the writer's, published with each block), neither a block nor a record-table epoch";
unitless ndb_publish.root32 "the address of the 32-byte storage root, not the root";

const NDB_MAGIC = 0x3142444E4F4E4C54;
// cells, a power of two: room at 85% for the expiring-nonce ring and its
// seen set (3M keys each) plus NDB_R epochs of zeros not yet removed
const NDB_NC = 16777216;
const NDB_CE = 80;
const NDB_TB = 1342177280;          // NDB_NC * NDB_CE
const NDB_MAX = 14260633;           // 85% of the cells
const NDB_NV = 2097152;             // versions, a power of two
const NDB_VE = 64;
const NDB_VB = 134217728;           // NDB_NV * NDB_VE
const NDB_HB = 4096;
const NDB_NQ = 2097152;             // reap queue entries, a power of two
const NDB_QE = 40;
const NDB_HQ = 83890176;            // the header's mapping: NDB_HB + NDB_NQ * NDB_QE
const NDB_QHI = 1835008;            // 7/8 of the queue: reap even while a scan runs
const NDB_RC = 256;                 // removals per generation step
const NDB_SCAN_NS = 30000000000;    // a scan older than this is taken as dead
const NDB_NOW = 18446744073709551614;   // ndb_get_at's epoch for the newest
const NDB_GONE = 18446744073709551615;
// header words
const NDB_H_GEN = 80;
const NDB_H_SCAN = 88;
const NDB_H_QH = 96;
const NDB_H_QT = 104;
const NDB_H_RM = 112;
const NDB_H_DEF = 120;
const NDB_H_LOST = 128;
const NDB_H_SWEEP = 136;
const NDB_H_MIG = 144;
const NDB_H_TOK = 152;
const NDB_SWN = 33554432;           // a sweep's steps at most: each cell once, again after a deletion
// A cell whose value went to zero at epoch z is removed from epoch z +
// NDB_R on (one new seen key and one zeroed per expiring-nonce
// transaction: without removal the table fills); a reader more than NDB_R
// epochs behind the epoch applied is refused (2: pin newer), as a removed
// key's versions are no longer reachable.
const NDB_R = 16;
// ndb_put's errors (the caller stops the store: node/state_disk3_ndb.tl)
const NDB_E_MAP = 1;                // used before ndb_init
const NDB_E_FULL = 2;               // past NDB_MAX live keys

// The cells in use: the first NDB_NC >> ndb_sh of the mapping (TL_NDB_KCELLS,
// node/state_disk3_ndb.tl d3n_env, for a test's network of small nodes; 0
// every cell). Set before ndb_init only: every index, probe and scan goes
// through ndb_mask and ndb_nc, and only the cells in use are ever touched,
// so the rest of the mapping takes no memory.
const NDB_SH_MAX = 8;
var ndb_sh: u64;
var ndb_t: u64;                     // the cells (a span global of NDB_TB)
var ndb_v: u64;                     // the versions (NDB_VB)
var ndb_h: u64;                     // the header and reap queue (NDB_HQ)
var ndb_zero: [u8; 32];
var ndb_hs: [u8; 32];
// tests (src-tl/tests/ndb_dst.tl): 2 readers take the newest value
// whatever their epoch (versions ignored), 4 readers and scans ignore the
// generation; the model must catch each
var ndb_canary: u64;

// The cells in use, a power of two; their index mask; the live keys at most
// (85% of them).
@total fn ndb_nc() -> u64 {
    return NDB_NC >> (ndb_sh & 15);
}
@total fn ndb_mask() -> u64 {
    return (NDB_NC - 1) >> (ndb_sh & 15);
}
@total fn ndb_max() -> u64 {
    return NDB_MAX >> (ndb_sh & 15);
}

// The cells in use set to NDB_NC >> sh (sh at most NDB_SH_MAX): 0, or 1
// once the table is mapped or for a larger sh (nothing changed).
fn ndb_cells(sh: u64) -> u64 {
    if ndb_t != 0 || sh > NDB_SH_MAX {
        return 1;
    }
    ndb_sh = sh;
    return 0;
}

// Cell i's bytes, of the cells at t.
@span(t, NDB_TB, return, NDB_CE) fn ndb_cellp(t: u64, i: u64) -> u64 {
    return mpt_sl(t, NDB_TB, (i & ndb_mask() & (NDB_NC - 1)) * NDB_CE, NDB_CE);
}

// Version slot j's bytes (j a sequence number, modulo the ring), at v.
@span(v, NDB_VB, return, NDB_VE) fn ndb_verp(v: u64, j: u64) -> u64 {
    return mpt_sl(v, NDB_VB, (j & (NDB_NV - 1)) * NDB_VE, NDB_VE);
}

// Reap queue entry j's bytes (j a count, modulo the ring), at h.
@span(h, NDB_HQ, return, NDB_QE) fn ndb_qp(h: u64, j: u64) -> u64 {
    return mpt_sl(h, NDB_HQ, NDB_HB + (j & (NDB_NQ - 1)) * NDB_QE, NDB_QE);
}

// 1 once ndb_init mapped the table.
@total fn ndb_mapped() -> u64 {
    if ndb_t != 0 && ndb_v != 0 && ndb_h != 0 {
        return 1;
    }
    return 0;
}

enum NdbTouched { Clean = 0, Dirty = 1 }
var ndb_touched: NdbTouched;

// The mappings, once, before any fork (every child reads them).
fn ndb_init() -> u64 {
    if ndb_t != 0 {
        return 0;
    }
    ndb_t = os_shm(NDB_TB, 2097152, R3S_HALT);
    ndb_v = os_shm(NDB_VB, 0, R3S_HALT);
    ndb_h = os_shm(NDB_HQ, 0, R3S_HALT);
    if ndb_h == 0 {
        return NDB_E_MAP;
    }
    ndb_touched = NdbTouched.Clean;
    store64(ndb_h, NDB_MAGIC);
    return 0;
}

// Every cell, version and header word zeroed (the reap queue emptied): the
// writer only, with no reader running (a load from the checkpoint starts
// here).
fn ndb_clear() -> u64 {
    if ndb_t == 0 || ndb_v == 0 || ndb_h == 0 {
        return NDB_E_MAP;
    }
    if ndb_touched != NdbTouched.Clean {
        // freed rather than written (MADV_REMOVE: the pages read back as zeros
        // and take no memory until touched again), else zeroed
        if os_punch(ndb_t, NDB_TB) != 0 {
            pf_zero(ndb_t, NDB_TB);
        }
        if os_punch(ndb_v, NDB_VB) != 0 {
            pf_zero(ndb_v, NDB_VB);
        }
    }
    pf_zero(ndb_h, NDB_HB);
    store64(ndb_h, NDB_MAGIC);
    ndb_touched = NdbTouched.Clean;
    return 0;
}

// Lock-free bulk checkpoint insert into a worker's disjoint cell partition
// [lo, hi) with no per-entry fence (no readers exist during ndbc_load).
// Returns 0 inserted, 1 boundary overflow (caller stashes for sequential
// parent insert), 2 duplicate/error.
@span(hs, 32, v32, 32) fn ndb_bulk_put_part(hs: u64, v32: u64, e: u64, lo: u64, hi: u64) -> u64 {
    if ndb_t == 0 {
        return 2;
    }
    let i = ndb_home(hs);
    if i < lo || i >= hi {
        return 2;
    }
    let st = wadd(e, 1) << 1;
    let it = 0;
    while i < hi && it < NDB_NC fuel 16777216 {
        let c = ndb_cellp(ndb_t, i);
        let w = load64(c);
        if w == 0 {
            std_bytes_cp32(mpt_sl(c, NDB_CE, 16, 32), hs);
            std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
            store64(c + 8, 0);
            store64(c, st);
            return 0;
        }
        if pf_cmp(mpt_sl(c, NDB_CE, 16, 32), hs) == 1 {
            return 2;
        }
        i = i + 1;
        it = it + 1;
    }
    return 1;
}

fn ndb_bulk_finish(live: u64, nz: u64) -> u64 {
    ndb_hset(3, live);
    ndb_hset(4, nz);
    ndb_touched = NdbTouched.Dirty;
    xo_fence();
    return 0;
}

@total fn ndb_hget(k: u64) -> u64 {
    if ndb_h == 0 || k >= 5 {
        return 0;
    }
    return load64(ndb_h + 8 + 8 * k);
}

@total fn ndb_hset(k: u64, x: u64) -> u64 {
    if ndb_h == 0 || k >= 5 {
        return 0;
    }
    store64(ndb_h + 8 + 8 * k, x);
    return 0;
}

// Header word at byte off (NDB_H_*).
@total fn ndb_hw(off: u64) -> u64 {
    if ndb_h == 0 || off > NDB_HB - 8 {
        return 0;
    }
    return load64(ndb_h + off);
}

@total fn ndb_hwset(off: u64, x: u64) -> u64 {
    if ndb_h == 0 || off > NDB_HB - 8 {
        return 0;
    }
    store64(ndb_h + off, x);
    return 0;
}

@total fn ndb_mig() -> u64 {
    return ndb_hw(NDB_H_MIG);
}

@total fn ndb_mig_set(x: u64) -> u64 {
    return ndb_hwset(NDB_H_MIG, x);
}

@total fn ndb_tok() -> u64 {
    return ndb_hw(NDB_H_TOK);
}

@total fn ndb_tok_set(x: u64) -> u64 {
    return ndb_hwset(NDB_H_TOK, x);
}

// The table's generation (odd while a reap moves cells).
@total fn ndb_gen() -> u64 {
    return ndb_hw(NDB_H_GEN);
}

// The generation once it is even (no reap moving cells), or NDB_GONE when
// it stays odd for about seconds (a writer died mid-pass).
fn ndb_gen_wait() -> u64 {
    let n = 0;
    while n < 268435456 fuel 268435456 {
        let g = ndb_hw(NDB_H_GEN);
        if (g & 1) == 0 || ndb_canary == 4 {
            xo_fence();
            return g;
        }
        xo_pause();
        n = n + 1;
    }
    return NDB_GONE;
}

// A scan of every cell begins (ns: CLOCK_MONOTONIC now) or ends (0): reaps
// wait while it runs (store/ndb_log.tl ndbc_write's caller).
fn ndb_scan_set(ns: u64) -> u64 {
    ndb_hwset(NDB_H_SCAN, ns);
    xo_fence();
    return 0;
}

// The reap's counters: 0 cells removed, 1 reaps deferred by a scan, 2
// queue entries lost (a full queue), 3 entries queued now.
@total fn ndb_rstat(k: u64) -> u64 {
    if k == 0 {
        return ndb_hw(NDB_H_RM);
    }
    if k == 1 {
        return ndb_hw(NDB_H_DEF);
    }
    if k == 2 {
        return ndb_hw(NDB_H_LOST);
    }
    if k == 3 {
        return wsub(ndb_hw(NDB_H_QH), ndb_hw(NDB_H_QT));
    }
    return 0;
}

// The epoch applied (0 before the first), the block, the live keys, the
// keys with a nonzero value (the owner's has_storage).
@total fn ndb_epoch() -> u64 {
    let e = ndb_hget(0);
    if e == 0 {
        return 0;
    }
    return e - 1;
}

@total fn ndb_block() -> u64 {
    return ndb_hget(1);
}

@total fn ndb_live() -> u64 {
    return ndb_hget(3);
}

@total fn ndb_nonzero() -> u64 {
    return ndb_hget(4);
}

// The storage root at the block applied (as the block's record named it).
@span(out32, 32) fn ndb_root_of(out32: u64) -> u64 {
    if ndb_h == 0 {
        v3t_z32(out32, 32, 0);
        return NDB_E_MAP;
    }
    std_bytes_cp32(out32, mpt_sl(ndb_h, NDB_HB, 48, 32));
    return 0;
}

@total @span(hs, 32) fn ndb_home(hs: u64) -> u64 {
    return load64(hs + 8) & ndb_mask();
}

// The cell of hs among the cells at t: its index when live, or the empty
// cell where it would go, or NDB_NC when every cell in use was probed
// (full).
@span(t, NDB_TB, hs, 32) fn ndb_find(t: u64, hs: u64) -> u64 {
    let i = ndb_home(hs);
    let n = 0;
    let nc = ndb_nc();
    let m = ndb_mask();
    while n < nc && n < NDB_NC fuel 16777216 {
        let c = ndb_cellp(t, i);
        if load64(c) == 0 {
            return i;
        }
        if pf_cmp(mpt_sl(c, NDB_CE, 16, 32), hs) == 1 {
            return i;
        }
        i = (i + 1) & m;
        n = n + 1;
    }
    return NDB_NC;
}

// The nonzero count after a value went from old (1 nonzero) to v32.
@span(v32, 32) fn ndb_nz(old: u64, v32: u64) -> u64 {
    let nz = ndb_hget(4);
    let now = 1 - v3t_zero(v32);
    if old == 0 && now == 1 {
        ndb_hset(4, wadd(nz, 1));
    } else if old == 1 && now == 0 {
        ndb_hset(4, wsub(nz, 1));
    }
    return 0;
}

// --- the writer --------------------------------------------------------------------

// A zero written at epoch e without a queue entry: the sweep (ndb_sweep)
// runs once e is NDB_R epochs old.
@total fn ndb_sweep_at(e: u64) -> u64 {
    if wadd(e, 1) > ndb_hw(NDB_H_SWEEP) {
        ndb_hwset(NDB_H_SWEEP, wadd(e, 1));
    }
    return 0;
}

// (hs, e) queued for removal (a zero written at epoch e); a full queue
// drops it (counted, and the sweep removes that cell: ndb_sweep_at).
@span(hs, 32) fn ndb_qpush(hs: u64, e: u64) -> u64 {
    if ndb_h == 0 {
        return 0;
    }
    let hd = ndb_hw(NDB_H_QH);
    if wsub(hd, ndb_hw(NDB_H_QT)) >= NDB_NQ {
        ndb_hwset(NDB_H_LOST, wadd(ndb_hw(NDB_H_LOST), 1));
        ndb_sweep_at(e);
        return 0;
    }
    let q = ndb_qp(ndb_h, hd);
    std_bytes_cp32(mpt_sl(q, NDB_QE, 0, 32), hs);
    pf_w64(q, NDB_QE, 32, e);
    ndb_hwset(NDB_H_QH, wadd(hd, 1));
    return 0;
}

// hs := v32 at epoch e (the writer's; epochs never go back): 0, or
// NDB_E_MAP, or NDB_E_FULL past NDB_MAX live keys (nothing written).
@must @span(hs, 32, v32, 32) fn ndb_put(hs: u64, v32: u64, e: u64) -> u64 {
    return ndb_putq(hs, v32, e, 1);
}

// ndb_put, a zero queued for removal when q is 1 (ndb_wipe's are not:
// the sweep removes them).
@must @span(hs, 32, v32, 32) fn ndb_putq(hs: u64, v32: u64, e: u64, q: u64) -> u64 {
    if ndb_t == 0 || ndb_v == 0 || ndb_h == 0 {
        return NDB_E_MAP;
    }
    ndb_touched = NdbTouched.Dirty;
    let i = ndb_find(ndb_t, hs);
    if i >= NDB_NC {
        return NDB_E_FULL;
    }
    let c = ndb_cellp(ndb_t, i);
    let w = load64(c);
    let st = wadd(e, 1) << 1;
    let z = v3t_zero(v32);
    if w == 0 {
        let live = ndb_hget(3);
        if live >= ndb_max() {
            return NDB_E_FULL;
        }
        store64(c, st | 1);
        xo_fence();
        std_bytes_cp32(mpt_sl(c, NDB_CE, 16, 32), hs);
        std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
        store64(c + 8, 0);
        xo_fence();
        store64(c, st);
        ndb_hset(3, wadd(live, 1));
        ndb_nz(0, v32);
        if z == 1 && q == 1 {
            ndb_qpush(hs, e);
        }
        return 0;
    }
    let old = 1 - v3t_zero(mpt_sl(c, NDB_CE, 48, 32));
    ndb_nz(old, v32);
    if (w >> 1) == wadd(e, 1) {
        // a second write of hs in one epoch: the value changes in place
        store64(c, w | 1);
        xo_fence();
        std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
        xo_fence();
        store64(c, st);
        if z == 1 && old == 1 && q == 1 {
            ndb_qpush(hs, e);
        }
        return 0;
    }
    // the version it replaces, appended first
    let seq = ndb_hget(2);
    let vr = ndb_verp(ndb_v, seq);
    store64(vr, 0);
    xo_fence();
    store64(vr + 8, w >> 1);
    store64(vr + 16, load64(c + 8));
    std_bytes_cp32(mpt_sl(vr, NDB_VE, 32, 32), mpt_sl(c, NDB_CE, 48, 32));
    xo_fence();
    store64(vr, wadd(seq, 1));
    ndb_hset(2, wadd(seq, 1));
    store64(c, w | 1);
    xo_fence();
    std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
    store64(c + 8, wadd(seq, 1));
    xo_fence();
    store64(c, st);
    if z == 1 && q == 1 {
        ndb_qpush(hs, e);
    }
    return 0;
}

// Cell i of the cells at t deleted by backward shift: every later cell of
// its cluster whose home is not cyclically in (hole, its index] moves into
// the hole (under its busy bit), and the last hole is emptied. The writer
// only, inside a reap step (the generation odd).
@span(t, NDB_TB) fn ndb_del(t: u64, i: u64) -> u64 {
    let m = ndb_mask();
    let nc = ndb_nc();
    let hole = i & m;
    let k = (hole + 1) & m;
    let n = 0;
    while n < nc && n < NDB_NC fuel 16777216 {
        let ck = ndb_cellp(t, k);
        let wk = load64(ck);
        if wk == 0 {
            break;
        }
        let h = ndb_home(mpt_sl(ck, NDB_CE, 16, 32));
        let stay = 0;
        if hole <= k {
            if hole < h && h <= k {
                stay = 1;
            }
        } else if hole < h || h <= k {
            stay = 1;
        }
        if stay == 0 {
            let ch = ndb_cellp(t, hole);
            store64(ch, wk | 1);
            xo_fence();
            store64(ch + 8, load64(ck + 8));
            std_bytes_cp32(mpt_sl(ch, NDB_CE, 16, 32), mpt_sl(ck, NDB_CE, 16, 32));
            std_bytes_cp32(mpt_sl(ch, NDB_CE, 48, 32), mpt_sl(ck, NDB_CE, 48, 32));
            xo_fence();
            store64(ch, wk);
            hole = k;
        }
        k = (k + 1) & m;
        n = n + 1;
    }
    let cz = ndb_cellp(t, hole);
    store64(cz, 0);
    ndb_hset(3, wsub(ndb_hget(3), 1));
    return 0;
}

// 1 when a scan of every cell runs (scan since set, younger than
// NDB_SCAN_NS) and the queue (hd - tl entries) is not past NDB_QHI.
fn ndb_scanning(hd: u64, tl: u64) -> u64 {
    let s = ndb_hw(NDB_H_SCAN);
    if s == 0 || wsub(hd, tl) >= NDB_QHI {
        return 0;
    }
    let now = r3s_now();
    if now < s || wsub(now, s) < NDB_SCAN_NS {
        return 1;
    }
    return 0;
}

// The removals due at epoch e (the writer's, after ndb_publish of e):
// every queued (hs, z) with z + NDB_R <= e popped, and hs's cell deleted
// when it still holds zero stamped z (ndb_del), in steps of at most NDB_RC
// removals under an odd generation. Waits (nothing popped) while a scan
// runs (ndb_scanning). 0, or NDB_E_MAP.
@must fn ndb_reap(e: u64) -> u64 {
    if ndb_t == 0 || ndb_h == 0 {
        return NDB_E_MAP;
    }
    let tl = ndb_hw(NDB_H_QT);
    let hd = ndb_hw(NDB_H_QH);
    if tl == hd {
        return ndb_sweep(e);
    }
    if wadd(pf_r64(ndb_qp(ndb_h, tl), NDB_QE, 32), NDB_R) > e {
        return ndb_sweep(e);
    }
    let gen = ndb_hw(NDB_H_GEN);
    let open = gen & 1;
    let rm = 0;
    let n = 0;
    while tl != hd && n < NDB_NQ fuel 2097152 {
        let q = ndb_qp(ndb_h, tl);
        let z = pf_r64(q, NDB_QE, 32);
        if wadd(z, NDB_R) > e {
            break;
        }
        let i = ndb_find(ndb_t, mpt_sl(q, NDB_QE, 0, 32));
        if i < NDB_NC {
            let c = ndb_cellp(ndb_t, i);
            if load64(c) == (wadd(z, 1) << 1) && v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 1 {
                if open == 0 {
                    if ndb_scanning(hd, tl) == 1 {
                        ndb_hwset(NDB_H_DEF, wadd(ndb_hw(NDB_H_DEF), 1));
                        break;
                    }
                    gen = wadd(gen, 1);
                    ndb_hwset(NDB_H_GEN, gen);
                    xo_fence();
                    open = 1;
                }
                ndb_del(ndb_t, i);
                rm = wadd(rm, 1);
                if (rm % NDB_RC) == 0 {
                    xo_fence();
                    gen = wadd(gen, 1);
                    ndb_hwset(NDB_H_GEN, gen);
                    xo_fence();
                    open = 0;
                }
            }
        }
        tl = wadd(tl, 1);
        n = n + 1;
    }
    if open == 1 {
        xo_fence();
        ndb_hwset(NDB_H_GEN, wadd(gen, 1));
        xo_fence();
    }
    ndb_hwset(NDB_H_QT, tl);
    ndb_hwset(NDB_H_RM, wadd(ndb_hw(NDB_H_RM), rm));
    return ndb_sweep(e);
}

// The sweep due at epoch e (ndb_reap's last step): once the sweep's epoch
// (NDB_H_SWEEP) is NDB_R epochs old, every cell holding a zero stamped
// NDB_R or more epochs back deleted (ndb_del; a cell a deletion moved into
// i is looked at again), in steps of at most NDB_RC under an odd
// generation, then the sweep's epoch cleared. Waits while a scan runs, as
// the reap does. 0.
fn ndb_sweep(e: u64) -> u64 {
    let sw = ndb_hw(NDB_H_SWEEP);
    if ndb_t == 0 || sw == 0 || wadd(wsub(sw, 1), NDB_R) > e {
        return 0;
    }
    if ndb_scanning(ndb_hw(NDB_H_QH), ndb_hw(NDB_H_QT)) == 1 {
        ndb_hwset(NDB_H_DEF, wadd(ndb_hw(NDB_H_DEF), 1));
        return 0;
    }
    let gen = ndb_hw(NDB_H_GEN);
    let open = 0;
    let rm = 0;
    let i = 0;
    let n = 0;
    let nc = ndb_nc();
    while i < nc && i < NDB_NC && n < NDB_SWN fuel 33554432 {
        n = n + 1;
        let c = ndb_cellp(ndb_t, i);
        let w = load64(c);
        let due = 0;
        if w != 0 && (w & 1) == 0 && wadd(w >> 1, NDB_R) <= wadd(e, 1) {
            if v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 1 {
                due = 1;
            }
        }
        if due == 1 {
            if open == 0 {
                gen = wadd(gen, 1);
                ndb_hwset(NDB_H_GEN, gen);
                xo_fence();
                open = 1;
            }
            ndb_del(ndb_t, i);
            rm = wadd(rm, 1);
            if (rm % NDB_RC) == 0 {
                xo_fence();
                gen = wadd(gen, 1);
                ndb_hwset(NDB_H_GEN, gen);
                xo_fence();
                open = 0;
            }
        } else {
            i = i + 1;
        }
    }
    if open == 1 {
        xo_fence();
        ndb_hwset(NDB_H_GEN, wadd(gen, 1));
        xo_fence();
    }
    ndb_hwset(NDB_H_SWEEP, 0);
    ndb_hwset(NDB_H_RM, wadd(ndb_hw(NDB_H_RM), rm));
    return 0;
}

// The block and epoch applied, and the storage root after it, published
// after every op of the block (ndb_put).
@span(root32, 32) fn ndb_publish(e: u64, block: u64, root32: u64) -> u64 {
    if ndb_h == 0 {
        return NDB_E_MAP;
    }
    std_bytes_cp32(mpt_sl(ndb_h, NDB_HB, 48, 32), root32);
    ndb_hset(1, block);
    xo_fence();
    ndb_hset(0, wadd(e, 1));
    xo_fence();
    return 0;
}

// A destroy of the precompile at epoch e: every nonzero value zero, a
// version each (readers behind it read theirs while the ring holds them),
// none queued: the sweep removes them NDB_R epochs on (ndb_sweep).
@must fn ndb_wipe(e: u64) -> u64 {
    if ndb_t == 0 {
        return NDB_E_MAP;
    }
    let hs = bufaddr(ndb_hs);
    let i = 0;
    let nc = ndb_nc();
    while i < nc && i < NDB_NC fuel 16777216 {
        let c = ndb_cellp(ndb_t, i);
        if load64(c) != 0 && v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 0 {
            std_bytes_cp32(hs, mpt_sl(c, NDB_CE, 16, 32));
            let rc = ndb_putq(hs, bufaddr(ndb_zero), e, 0);
            if rc != 0 {
                return rc;
            }
        }
        i = i + 1;
    }
    ndb_sweep_at(e);
    return 0;
}

// --- readers -----------------------------------------------------------------------

// The newest value of hs into out32 (the owner's miss answer): 1 when the
// table names hs, 0 when not (zero written).
@span(hs, 32, out32, 32) fn ndb_get(hs: u64, out32: u64) -> u64 {
    return ndb_get_at(hs, NDB_NOW, out32);
}

// The value of hs at epoch e (a forked reader pinned there) into out32: 1
// named (its value, perhaps zero), 0 absent (zero), 2 the version it needs
// is gone (pin newer), 3 the table is not mapped. The probe runs between
// two reads of the generation (the first once it is even) and again when
// they differ.
@span(hs, 32, out32, 32) fn ndb_get_at(hs: u64, e: u64, out32: u64) -> u64 {
    v3t_z32(out32, 32, 0);
    if ndb_t == 0 || ndb_v == 0 || ndb_h == 0 {
        return 3;
    }
    let it = 0;
    while it < 1048576 fuel 1048576 {
        it = it + 1;
        let g0 = ndb_gen_wait();
        if g0 == NDB_GONE {
            v3t_z32(out32, 32, 0);
            return 2;
        }
        if e != NDB_NOW && wadd(e, NDB_R) < ndb_epoch() {
            v3t_z32(out32, 32, 0);
            return 2;
        }
        let r = ndb_get1(hs, e, out32);
        if r == 2 {
            v3t_z32(out32, 32, 0);
            return 2;
        }
        xo_fence();
        if r != 4 && (ndb_hw(NDB_H_GEN) == g0 || ndb_canary == 4) {
            return r;
        }
        xo_pause();
    }
    v3t_z32(out32, 32, 0);
    return 2;
}

// One probe of ndb_get_at: 1, 0 or 2 as it says, or 4 when the cell
// changed under it (probe again).
@span(hs, 32, out32, 32) fn ndb_get1(hs: u64, e: u64, out32: u64) -> u64 {
    if ndb_t == 0 || ndb_v == 0 {
        v3t_z32(out32, 32, 0);
        return 2;
    }
    let i = ndb_find(ndb_t, hs);
    if i >= NDB_NC {
        v3t_z32(out32, 32, 0);
        return 0;
    }
    let c = ndb_cellp(ndb_t, i);
    let w0 = load64(c);
    if w0 == 0 {
        v3t_z32(out32, 32, 0);
        return 0;
    }
    if (w0 & 1) == 0 {
        xo_fence();
        std_bytes_cp32(out32, mpt_sl(c, NDB_CE, 48, 32));
        let pv = load64(c + 8);
        let same = pf_cmp(mpt_sl(c, NDB_CE, 16, 32), hs);
        xo_fence();
        if load64(c) == w0 && same == 1 {
            if (w0 >> 1) <= wadd(e, 1) || ndb_canary == 2 {
                return 1;
            }
            return ndb_walk(ndb_v, pv, e, out32);
        }
    }
    return 4;
}

// From version pv (seq + 1; 0 absent) back to the newest at or before
// epoch e, among the versions at v: 1 its value in out32, 0 absent
// (zero), 2 gone.
@span(v, NDB_VB, out32, 32) fn ndb_walk(v: u64, pv0: u64, e: u64, out32: u64) -> u64 {
    let pv = pv0;
    let n = 0;
    while n < NDB_NV fuel 2097152 {
        if pv == 0 {
            v3t_z32(out32, 32, 0);
            return 0;
        }
        let vr = ndb_verp(v, pv - 1);
        let s0 = load64(vr);
        xo_fence();
        let st = load64(vr + 8);
        let nx = load64(vr + 16);
        std_bytes_cp32(out32, mpt_sl(vr, NDB_VE, 32, 32));
        xo_fence();
        if s0 != pv || load64(vr) != pv {
            return 2;
        }
        if st <= wadd(e, 1) {
            return 1;
        }
        pv = nx;
        n = n + 1;
    }
    return 2;
}

// Cell i as of epoch e (the checkpoint's walk, the root worker's base): 1
// live with a nonzero value (hs32, v32 written), 0 empty or zero at e, 2
// the version it needs is gone (or the table is not mapped). One cell by
// index: a scan of every cell holds while the generation does not move
// (store/ndb_log.tl ndbc_write checks it; at open no reap runs).
@span(hs32, 32, v32, 32) fn ndb_cell_at(i: u64, e: u64, hs32: u64, v32: u64) -> u64 {
    if ndb_t == 0 || ndb_v == 0 {
        return 2;
    }
    let it = 0;
    while it < 1048576 fuel 1048576 {
        it = it + 1;
        if e != NDB_NOW && wadd(e, NDB_R) < ndb_epoch() {
            return 2;
        }
        let c = ndb_cellp(ndb_t, i);
        let w0 = load64(c);
        if w0 == 0 {
            return 0;
        }
        if (w0 & 1) == 0 {
            xo_fence();
            std_bytes_cp32(hs32, mpt_sl(c, NDB_CE, 16, 32));
            std_bytes_cp32(v32, mpt_sl(c, NDB_CE, 48, 32));
            let pv = load64(c + 8);
            xo_fence();
            if load64(c) == w0 {
                let r = 1;
                if (w0 >> 1) > wadd(e, 1) {
                    r = ndb_walk(ndb_v, pv, e, v32);
                }
                if r == 2 {
                    return 2;
                }
                if r == 0 || v3t_zero(v32) == 1 {
                    return 0;
                }
                return 1;
            }
        }
        xo_pause();
    }
    return 2;
}
