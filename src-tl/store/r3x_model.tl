// r3x_model.tl: a model of store/r3.tl's external owner (r3_config_xown
// mode Ext, docs/engine/ndb.md (b)) for tests: the seam r3 calls in its
// producer (r3x_put, r3x_wipe, r3x_close) keeps the owner's slots in a
// table of its own here, and at each close after a change makes the
// owner's storage root with store/mpt_mem.tl from those slots (mpt_mem's
// one pool is the test driver's reference too, which empties it for every
// root, so the model's trie is made again at each close it changed rather
// than kept between closes). Every close posts (bn + 1, root) to slot
// bn % 63 of a MAP_SHARED page mapped before r3_start (r3xm_open), so
// forked workers read it in r3x_root, which spins on the slot's tag until
// it is bn + 1. Canary (r3xm_canary(93), tests/store/r3_dst.sh canary 93):
// every posted root has its last bit flipped, which the DST's root
// comparison must catch. Needs mm_init done (the driver's) before the
// first close.

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless r3xm_nroots "a count of roots read, not a root";
unitless r3xm_r "off: a byte offset into the model's shared page";
unitless r3xm_w "off: a byte offset into the model's shared page";
unitless r3x_close "bn: store/r3.tl's close number as its seam passes it, a plain count";
unitless r3x_root "bn: store/r3.tl's close number as its seam passes it, a plain count";

const R3XM_CAP = 524288;          // slots (a power of two)
const R3XM_KB = 16777216;         // R3XM_CAP * 32
var r3xm_kb: [u8; 16777216];      // cell i's hashed slot at 32 i
var r3xm_vb: [u8; 16777216];      // its 32-byte value at 32 i (zero: deleted)
var r3xm_at: [u64; 524288];       // cell i's place in r3xm_list + 1 (0: free)
var r3xm_list: [u64; 524288];     // the cells in use
@range(524289) var r3xm_n: u64;
// the slots changed since the last root
machine R3XmD {
    Clean, Dirty;
    * -> Clean;
    * -> Dirty;
}
var r3xm_dirty: R3XmD;
var r3xm_root: [u8; 32];          // the root at the last close
@span(4096) var r3xm_pg: u64;     // the shared page (0: not mapped): slot k < 63 at 64 k: tag (block + 1) @0 | root @8; @4088 the provider's questions about the owner's trie (r3xm_ask)
var r3xm_can: u64;                // the canary: 93 (above; r3xm_canary)
var r3xm_nroots: u64;             // roots made (closes after a change)
var r3xm_nputs: u64;              // r3x_put calls
var r3xm_nwipes: u64;             // r3x_wipe calls
var r3xm_nib: [u8; 64];
var r3xm_tmp: [u8; 64];
var r3xm_eb: [u8; 4];

// The test's canary number (93: every posted root a bit off).
@total fn r3xm_canary(c: u64) -> u64 {
    r3xm_can = c;
    return 0;
}

// A provider question about the owner's storage trie (in any worker),
// counted in the shared page; r3xm_asks() reads the count.
@total fn r3xm_ask() -> u64 {
    return r3xm_w(4088, wadd(r3xm_r(4088), 1));
}

@total fn r3xm_asks() -> u64 {
    return r3xm_r(4088);
}

// The shared page's word at off (0 when not mapped).
@total fn r3xm_r(off: u64) -> u64 {
    if r3xm_pg == 0 || off > 4088 {
        return 0;
    }
    return pf_r64(r3xm_pg, 4096, off);
}

@total fn r3xm_w(off: u64, v: u64) -> u64 {
    if r3xm_pg == 0 || off > 4088 {
        return 0;
    }
    return pf_w64(r3xm_pg, 4096, off, v);
}

// The shared page, once, before r3_start (forked workers inherit it); the
// root of the empty trie until the first close.
@span(p, 4096) fn r3xm_set_pg(p: u64) -> u64 {
    r3xm_pg = p;
    return 0;
}

fn r3xm_open() -> u64 {
    if r3xm_pg == 0 {
        r3xm_set_pg(os_shm(4096, 0, R3S_HALT));
    }
    r3xm_eb[0] = 0x80;
    st_keccak256(bufaddr(r3xm_eb), 1, bufaddr(r3xm_root));
    r3xm_dirty = R3XmD.Dirty;
    return 0;
}

@span(return, 32) fn r3xm_kp(i: u64) -> u64 {
    return mpt_sl(bufaddr(r3xm_kb), R3XM_KB, 32 * (i % R3XM_CAP), 32);
}

@span(return, 32) fn r3xm_vp(i: u64) -> u64 {
    return mpt_sl(bufaddr(r3xm_vb), R3XM_KB, 32 * (i % R3XM_CAP), 32);
}

// The cell of slot32, or the free cell where it goes; R3XM_CAP when the
// table is full.
@span(slot32, 32) fn r3xm_find(slot32: u64) -> u64 {
    let h = bswap(load64(slot32)) & (R3XM_CAP - 1);
    let it = 0;
    while it < R3XM_CAP fuel 524288 {
        let i = (h + it) & (R3XM_CAP - 1);
        if r3xm_at[i] == 0 {
            return i;
        }
        if pf_cmp(r3xm_kp(i), slot32) == 1 {
            return i;
        }
        it = it + 1;
    }
    return R3XM_CAP;
}

// A write of the owner's storage (zero deletes): 0, or 1 when full.
@span(slot32, 32, val32, 32) fn r3x_put(slot32: u64, val32: u64) -> u64 {
    r3xm_nputs = wadd(r3xm_nputs, 1);
    let i = r3xm_find(slot32);
    if i >= R3XM_CAP {
        return 1;
    }
    if r3xm_at[i] == 0 {
        let n = r3xm_n;
        if n >= R3XM_CAP - 1 {
            return 1;
        }
        r3xm_list[n] = i;
        r3xm_n = n + 1;
        r3xm_at[i] = n + 1;
        rlp_copy_from(r3xm_kp(i), 32, 0, slot32, 32, 0, 32);
    }
    rlp_copy_from(r3xm_vp(i), 32, 0, val32, 32, 0, 32);
    r3xm_dirty = R3XmD.Dirty;
    return 0;
}

// The owner's storage emptied.
fn r3x_wipe() -> u64 {
    r3xm_nwipes = wadd(r3xm_nwipes, 1);
    let k = 0;
    while k < r3xm_n && k < R3XM_CAP fuel 524288 {
        r3xm_at[r3xm_list[k] % R3XM_CAP] = 0;
        k = k + 1;
    }
    r3xm_n = 0;
    r3xm_dirty = R3XmD.Dirty;
    return 0;
}

// The root of the table's live slots into r3xm_root (mpt_mem from
// scratch): 0, or 1 when a value's RLP does not fit.
fn r3xm_make() -> u64 {
    mm_reset();
    let cnt = 0;
    let k = 0;
    while k < r3xm_n && k < R3XM_CAP fuel 524288 {
        let i = r3xm_list[k] % R3XM_CAP;
        if pf_lz(r3xm_vp(i)) < 32 {
            let w = rlp_put_uint_be_s(bufaddr(r3xm_tmp), 64, 0, r3xm_vp(i), 32);
            if w > 64 {
                return 1;
            }
            let j = 0;
            while j < 64 fuel 64 {
                r3xm_nib[j] = pf_nib(r3xm_kp(i), j);
                j = j + 1;
            }
            mm_put(bufaddr(r3xm_nib), 64, mpt_sl(bufaddr(r3xm_tmp), 64, 0, w), w);
            cnt = cnt + 1;
        }
        k = k + 1;
    }
    r3xm_nroots = wadd(r3xm_nroots, 1);
    if cnt == 0 {
        r3xm_eb[0] = 0x80;
        st_keccak256(bufaddr(r3xm_eb), 1, bufaddr(r3xm_root));
        return 0;
    }
    mm_root(bufaddr(r3xm_root));
    return 0;
}

// The model lives in the producer itself: it never dies on its own.
@total fn r3x_dead() -> u64 {
    return 0;
}

// Block bn closed: its root (made again after a change) posted at slot
// bn % 63, its tag cleared first and set last: 0, or 1 (no page, or the
// root could not be made).
fn r3x_close(bn: u64) -> u64 {
    if r3xm_pg == 0 {
        return 1;
    }
    if r3xm_dirty == R3XmD.Dirty {
        if r3xm_make() != 0 {
            return 1;
        }
        r3xm_dirty = R3XmD.Clean;
    }
    if r3xm_can == 93 {
        r3xm_root[31] = r3xm_root[31] ^ 1;
    }
    let off = 64 * (bn % 63);
    r3xm_w(off, 0);
    let j = 0;
    while j < 4 fuel 4 {
        r3xm_w(off + 8 + (j << 3), load64(bufaddr(r3xm_root) + (j << 3)));
        j = j + 1;
    }
    if r3xm_can == 93 {
        r3xm_root[31] = r3xm_root[31] ^ 1;
    }
    r3xm_w(off, wadd(bn, 1));
    return 0;
}

// The owner's storage root after block bn into out32, once posted (spins
// on the tag): 0; 1 no page, 2 the slot already holds a later block, 3 not
// posted within 10 s.
@span(out32, 32) fn r3x_root(bn: u64, out32: u64) -> u64 {
    if r3xm_pg == 0 {
        return 1;
    }
    let off = 64 * (bn % 63);
    let want = wadd(bn, 1);
    let t0 = r3s_now();
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        let t = r3xm_r(off);
        if t == want {
            let j = 0;
            while j < 4 fuel 4 {
                pf_w64(out32, 32, j << 3, r3xm_r(off + 8 + (j << 3)));
                j = j + 1;
            }
            if r3xm_r(off) == want {
                return 0;
            }
            return 2;
        }
        if t > want {
            return 2;
        }
        xo_pause();
        it = it + 1;
        if (it & 1023) == 0 && wsub(r3s_now(), t0) > 10000000000 {
            return 3;
        }
    }
    return 3;
}

// An XRANGE (r3_xrange): only disk3's seam publishes one, so here it is a
// wiring error, r3's R3Err.Ext rather than a root without its writes.
@total fn r3x_range(off: u64, n: u64) -> u64 {
    return r3_xfail(10);
}
unitless r3x_range.off "a ring index of the seam's write ring as r3 carries it (an XRANGE record's word), not an offset r3 adds to";
