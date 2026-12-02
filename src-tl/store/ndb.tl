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
// Exits: NDB_HALT a table past NDB_MAX live keys or an accessor before
// ndb_init.

@deterministic;

const NDB_MAGIC = 0x3142444E4F4E4C54;
const NDB_HALT = 76;
const NDB_NC = 8388608;             // cells, a power of two
const NDB_CE = 80;
const NDB_TB = 671088640;           // NDB_NC * NDB_CE
const NDB_MAX = 7130317;            // 85% of the cells
const NDB_NV = 2097152;             // versions, a power of two
const NDB_VE = 64;
const NDB_VB = 134217728;           // NDB_NV * NDB_VE
const NDB_HB = 4096;
const NDB_NOW = 18446744073709551614;   // ndb_get_at's epoch for the newest

var ndb_t: u64;                     // the cells
var ndb_v: u64;                     // the versions
var ndb_h: u64;                     // the header
var ndb_zero: [u8; 32];
var ndb_hs: [u8; 32];
// tests (store/drivers/ndb_dst.tl): 2 readers take the newest value
// whatever their epoch (versions ignored), which the model must catch
var ndb_canary: u64;

@span(return, NDB_TB) fn ndb_tab() -> u64 {
    if ndb_t == 0 {
        exit(NDB_HALT);
    }
    return ndb_t;
}

@span(return, NDB_VB) fn ndb_vers() -> u64 {
    if ndb_v == 0 {
        exit(NDB_HALT);
    }
    return ndb_v;
}

@span(return, NDB_HB) fn ndb_hdr() -> u64 {
    if ndb_h == 0 {
        exit(NDB_HALT);
    }
    return ndb_h;
}

// Cell i's bytes.
@span(return, NDB_CE) fn ndb_cell(i: u64) -> u64 {
    return mpt_sl(ndb_tab(), NDB_TB, (i & (NDB_NC - 1)) * NDB_CE, NDB_CE);
}

// Version slot j's bytes (j a sequence number, taken modulo the ring).
@span(return, NDB_VE) fn ndb_ver(j: u64) -> u64 {
    return mpt_sl(ndb_vers(), NDB_VB, (j & (NDB_NV - 1)) * NDB_VE, NDB_VE);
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
    if ndb_mapped() == 1 {
        return 0;
    }
    ndb_t = r3s_shm(NDB_TB);
    ndb_v = r3s_shm(NDB_VB);
    ndb_h = r3s_shm(NDB_HB);
    pf_w64(ndb_hdr(), NDB_HB, 0, NDB_MAGIC);
    return 0;
}

// Every cell, version and header word zeroed: the writer only, with no
// reader running (a load from the checkpoint starts here).
fn ndb_clear() -> u64 {
    pf_zero(ndb_tab(), NDB_TB);
    pf_zero(ndb_vers(), NDB_VB);
    pf_zero(ndb_hdr(), NDB_HB);
    pf_w64(ndb_hdr(), NDB_HB, 0, NDB_MAGIC);
    return 0;
}

@total fn ndb_hget(k: u64) -> u64 {
    if ndb_h == 0 || k >= 5 {
        return 0;
    }
    return load64(ndb_h + 8 + 8 * k);
}

// The epoch applied (0 before the first), the block, the live keys.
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

// Keys with a nonzero value (the owner's has_storage).
@total fn ndb_nonzero() -> u64 {
    return ndb_hget(4);
}

// The nonzero count after a value of hs went from old (1 nonzero) to v32.
@span(v32, 32) fn ndb_nz(old: u64, v32: u64) -> u64 {
    let nz = ndb_hget(4);
    let now = 1 - v3t_zero(v32);
    if old == 0 && now == 1 {
        pf_w64(ndb_hdr(), NDB_HB, 40, wadd(nz, 1));
    } else if old == 1 && now == 0 {
        pf_w64(ndb_hdr(), NDB_HB, 40, wsub(nz, 1));
    }
    return 0;
}

// The storage root at the block applied (as the block's record named it).
@span(out32, 32) fn ndb_root_of(out32: u64) -> u64 {
    std_bytes_cp32(out32, mpt_sl(ndb_hdr(), NDB_HB, 48, 32));
    return 0;
}

@total @span(hs, 32) fn ndb_home(hs: u64) -> u64 {
    return load64(hs + 8) & (NDB_NC - 1);
}

// The cell of hs: its index when live, or the empty cell where it would go,
// or NDB_NC when every cell was probed (full).
@span(hs, 32) fn ndb_find(hs: u64) -> u64 {
    let i = ndb_home(hs);
    let n = 0;
    while n < NDB_NC fuel 8388608 {
        let c = ndb_cell(i);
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

// --- the writer --------------------------------------------------------------------

// hs := v32 at epoch e (the writer's; epochs never go back): halts
// (NDB_HALT) past NDB_MAX live keys.
@span(hs, 32, v32, 32) fn ndb_put(hs: u64, v32: u64, e: u64) -> u64 {
    let i = ndb_find(hs);
    if i >= NDB_NC {
        exit(NDB_HALT);
    }
    let c = ndb_cell(i);
    let w = load64(c);
    let st = wadd(e, 1) << 1;
    if w == 0 {
        let live = ndb_hget(3);
        if live >= NDB_MAX {
            exit(NDB_HALT);
        }
        store64(c, st | 1);
        xo_fence();
        std_bytes_cp32(mpt_sl(c, NDB_CE, 16, 32), hs);
        std_bytes_cp32(mpt_sl(c, NDB_CE, 48, 32), v32);
        store64(c + 8, 0);
        xo_fence();
        store64(c, st);
        pf_w64(ndb_hdr(), NDB_HB, 32, wadd(live, 1));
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
    let vr = ndb_ver(seq);
    store64(vr, 0);
    xo_fence();
    store64(vr + 8, w >> 1);
    store64(vr + 16, load64(c + 8));
    std_bytes_cp32(mpt_sl(vr, NDB_VE, 32, 32), mpt_sl(c, NDB_CE, 48, 32));
    xo_fence();
    store64(vr, wadd(seq, 1));
    pf_w64(ndb_hdr(), NDB_HB, 24, wadd(seq, 1));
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
    let h = ndb_hdr();
    std_bytes_cp32(mpt_sl(h, NDB_HB, 48, 32), root32);
    pf_w64(h, NDB_HB, 16, block);
    xo_fence();
    pf_w64(h, NDB_HB, 8, wadd(e, 1));
    return 0;
}

// A destroy of the precompile at epoch e: every nonzero value zero, a
// version each (readers behind it read theirs while the ring holds them).
fn ndb_wipe(e: u64) -> u64 {
    let hs = bufaddr(ndb_hs);
    let i = 0;
    while i < NDB_NC fuel 8388608 {
        let c = ndb_cell(i);
        if load64(c) != 0 && v3t_zero(mpt_sl(c, NDB_CE, 48, 32)) == 0 {
            std_bytes_cp32(hs, mpt_sl(c, NDB_CE, 16, 32));
            ndb_put(hs, bufaddr(ndb_zero), e);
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
// is gone (pin newer).
@span(hs, 32, out32, 32) fn ndb_get_at(hs: u64, e: u64, out32: u64) -> u64 {
    let it = 0;
    while it < 1048576 fuel 1048576 {
        it = it + 1;
        let i = ndb_find(hs);
        if i >= NDB_NC {
            v3t_z32(out32, 32, 0);
            return 0;
        }
        let c = ndb_cell(i);
        let w0 = load64(c);
        if w0 == 0 {
            v3t_z32(out32, 32, 0);
            return 0;
        }
        if (w0 & 1) == 0 {
            xo_fence();
            std_bytes_cp32(out32, mpt_sl(c, NDB_CE, 48, 32));
            let pv = load64(c + 8);
            xo_fence();
            if load64(c) == w0 {
                if (w0 >> 1) <= wadd(e, 1) || ndb_canary == 2 {
                    return 1;
                }
                return ndb_walk(pv, e, out32);
            }
        }
        xo_pause();
    }
    return 2;
}

// From version pv (seq + 1; 0 absent) back to the newest at or before
// epoch e: 1 its value in out32, 0 absent (zero), 2 gone.
@span(out32, 32) fn ndb_walk(pv0: u64, e: u64, out32: u64) -> u64 {
    let pv = pv0;
    let n = 0;
    while n < NDB_NV fuel 2097152 {
        if pv == 0 {
            v3t_z32(out32, 32, 0);
            return 0;
        }
        let vr = ndb_ver(pv - 1);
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
// the version it needs is gone.
@span(hs32, 32, v32, 32) fn ndb_cell_at(i: u64, e: u64, hs32: u64, v32: u64) -> u64 {
    let it = 0;
    while it < 1048576 fuel 1048576 {
        it = it + 1;
        let c = ndb_cell(i);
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
                    r = ndb_walk(pv, e, v32);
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
