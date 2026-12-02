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
//   cells (NDB_NC of NDB_CE bytes, open addressing by hashed slot; a key
//   never moves and never leaves): 0 word ((stamp + 1) << 1 | busy; 0 an
//   empty cell), 8 prev (the sequence + 1 of the version it replaced, 0:
//   the key was absent before its stamp), 16 hashed slot, 48 value (32
//   bytes big-endian; zero is a value like any other)
//   versions (a ring of NDB_NV of NDB_VE bytes, appended in order): 0 seq
//   + 1, 8 stamp + 1 of the value it holds, 16 prev, 32 value
//   header (NDB_HB): 0 magic, 8 epoch applied + 1, 16 block applied, 24
//   versions appended, 32 live cells, 40 cells with a nonzero value, 48
//   the storage root at that block
// A write of hs := v at epoch e (ndb_put): the cell's current (value,
// stamp, prev) appended as a version, then under the busy bit the value,
// stamp e and prev that version; a new key's cell takes busy, its key,
// value and prev 0, then its word. A reader (ndb_get_at) copies a cell
// between two reads of its word (a change between them, or busy, reads it
// again), takes the value when the stamp is at or before its epoch, else
// walks prev through the versions to the newest at or before it: a
// version whose seq is not the one named was reused (the reader is too
// far behind: 2, it pins newer); absent is zero. The newest value
// (ndb_get) is the store owner's miss answer: every key the record table
// misses was last changed at or before the stager's last applied block
// (the record table's eviction limit), so no write to it is in flight.
//
// No halts: errors return (NDB_E_*) and the caller stops the store.

@deterministic;

const NDB_MAGIC = 0x3142444E4F4E4C54;
const NDB_NC = 8388608;             // cells, a power of two
const NDB_CE = 80;
const NDB_TB = 671088640;           // NDB_NC * NDB_CE
const NDB_MAX = 7130317;            // 85% of the cells
const NDB_NV = 2097152;             // versions, a power of two
const NDB_VE = 64;
const NDB_VB = 134217728;           // NDB_NV * NDB_VE
const NDB_HB = 4096;
const NDB_NOW = 18446744073709551614;   // ndb_get_at's epoch for the newest
// A cell whose value went to zero at epoch z is reused for a new key from
// epoch z + NDB_R on (one new seen key and one zeroed per expiring-nonce
// transaction: without reuse the table fills); a reader more than NDB_R
// epochs behind the epoch applied is refused (2: pin newer), as a reused
// cell no longer names the key it read.
const NDB_R = 16;
// ndb_put's errors (the caller stops the store: node/state_disk3_ndb.tl)
const NDB_E_MAP = 1;                // used before ndb_init
const NDB_E_FULL = 2;               // past NDB_MAX live keys

var ndb_t: u64;                     // the cells (a span global of NDB_TB)
var ndb_v: u64;                     // the versions (NDB_VB)
var ndb_h: u64;                     // the header (NDB_HB)
var ndb_zero: [u8; 32];
var ndb_hs: [u8; 32];
// tests (src-tl/tests/ndb_dst.tl): 2 readers take the newest value
// whatever their epoch (versions ignored), which the model must catch
var ndb_canary: u64;

// Cell i's bytes, of the cells at t.
@span(t, NDB_TB, return, NDB_CE) fn ndb_cellp(t: u64, i: u64) -> u64 {
    return mpt_sl(t, NDB_TB, (i & (NDB_NC - 1)) * NDB_CE, NDB_CE);
}

// Version slot j's bytes (j a sequence number, modulo the ring), at v.
@span(v, NDB_VB, return, NDB_VE) fn ndb_verp(v: u64, j: u64) -> u64 {
    return mpt_sl(v, NDB_VB, (j & (NDB_NV - 1)) * NDB_VE, NDB_VE);
}

// 1 once ndb_init mapped the table.
@total fn ndb_mapped() -> u64 {
    if ndb_t != 0 && ndb_v != 0 && ndb_h != 0 {
        return 1;
    }
    return 0;
}

// The mappings, once, before any fork (every child reads them).
fn ndb_init() -> u64 {
    if ndb_t != 0 {
        return 0;
    }
    ndb_t = r3s_shm(NDB_TB);
    ndb_v = r3s_shm(NDB_VB);
    ndb_h = r3s_shm(NDB_HB);
    if ndb_h == 0 {
        return NDB_E_MAP;
    }
    store64(ndb_h, NDB_MAGIC);
    return 0;
}

// Every cell, version and header word zeroed: the writer only, with no
// reader running (a load from the checkpoint starts here).
fn ndb_clear() -> u64 {
    if ndb_t == 0 || ndb_v == 0 || ndb_h == 0 {
        return NDB_E_MAP;
    }
    pf_zero(ndb_t, NDB_TB);
    pf_zero(ndb_v, NDB_VB);
    pf_zero(ndb_h, NDB_HB);
    store64(ndb_h, NDB_MAGIC);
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
    return load64(hs + 8) & (NDB_NC - 1);
}

// The cell of hs among the cells at t: its index when live, or the empty
// cell where it would go, or NDB_NC when every cell was probed (full).
@span(t, NDB_TB, hs, 32) fn ndb_find(t: u64, hs: u64) -> u64 {
    let i = ndb_home(hs);
    let n = 0;
    while n < NDB_NC fuel 8388608 {
        let c = ndb_cellp(t, i);
        if load64(c) == 0 {
            return i;
        }
        if pf_cmp(mpt_sl(c, NDB_CE, 16, 32), hs) == 1 {
            return i;
        }
        i = (i + 1) & (NDB_NC - 1);
        n = n + 1;
    }
    return NDB_NC;
}

// The cell for a write of hs at epoch e among the cells at t: hs's own
// when live (ndb_fk 1), else the first dead cell on its probe that may be
// reused at e (ndb_fk 2: zero since an epoch at least NDB_R before e),
// else the empty cell that ends the probe (ndb_fk 0); NDB_NC when full.
var ndb_fk: u64;
@span(t, NDB_TB, hs, 32) fn ndb_find_w(t: u64, hs: u64, e: u64) -> u64 {
    let i = ndb_home(hs);
    let reuse = NDB_NC;
    let n = 0;
    while n < NDB_NC fuel 8388608 {
        let c = ndb_cellp(t, i);
        let w = load64(c);
        if w == 0 {
            if reuse != NDB_NC {
                ndb_fk = 2;
                return reuse;
            }
            ndb_fk = 0;
            return i;
        }
        if pf_cmp(mpt_sl(c, NDB_CE, 16, 32), hs) == 1 {
            ndb_fk = 1;
            return i;
        }
        if reuse == NDB_NC && (w & 1) == 0 && wadd(w >> 1, NDB_R) <= wadd(e, 1) && v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 1 {
            reuse = i;
        }
        i = (i + 1) & (NDB_NC - 1);
        n = n + 1;
    }
    if reuse != NDB_NC {
        ndb_fk = 2;
        return reuse;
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

// hs := v32 at epoch e (the writer's; epochs never go back): 0, or
// NDB_E_MAP, or NDB_E_FULL past NDB_MAX live keys (nothing written).
@must @span(hs, 32, v32, 32) fn ndb_put(hs: u64, v32: u64, e: u64) -> u64 {
    if ndb_t == 0 || ndb_v == 0 || ndb_h == 0 {
        return NDB_E_MAP;
    }
    let i = ndb_find_w(ndb_t, hs, e);
    if i >= NDB_NC {
        return NDB_E_FULL;
    }
    let c = ndb_cellp(ndb_t, i);
    let w = load64(c);
    let st = wadd(e, 1) << 1;
    if ndb_fk == 2 {
        // a dead cell taken over: the new key absent before e
        store64(c, w | 1);
        xo_fence();
        std_bytes_cp32(mpt_sl(c, NDB_CE, 16, 32), hs);
        std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
        store64(c + 8, 0);
        xo_fence();
        store64(c, st);
        ndb_nz(0, v32);
        return 0;
    }
    if w == 0 {
        let live = ndb_hget(3);
        if live >= NDB_MAX {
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
    return 0;
}

// A destroy of the precompile at epoch e: every nonzero value zero, a
// version each (readers behind it read theirs while the ring holds them).
@must fn ndb_wipe(e: u64) -> u64 {
    if ndb_t == 0 {
        return NDB_E_MAP;
    }
    let hs = bufaddr(ndb_hs);
    let i = 0;
    while i < NDB_NC fuel 8388608 {
        let c = ndb_cellp(ndb_t, i);
        if load64(c) != 0 && v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 0 {
            std_bytes_cp32(hs, mpt_sl(c, NDB_CE, 16, 32));
            let rc = ndb_put(hs, bufaddr(ndb_zero), e);
            if rc != 0 {
                return rc;
            }
        }
        i = i + 1;
    }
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
// is gone (pin newer), 3 the table is not mapped.
@span(hs, 32, out32, 32) fn ndb_get_at(hs: u64, e: u64, out32: u64) -> u64 {
    v3t_z32(out32, 32, 0);
    if ndb_t == 0 || ndb_v == 0 {
        return 3;
    }
    let it = 0;
    while it < 1048576 fuel 1048576 {
        it = it + 1;
        if e != NDB_NOW && wadd(e, NDB_R) < ndb_epoch() {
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
        xo_pause();
    }
    return 2;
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
// the version it needs is gone (or the table is not mapped).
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
