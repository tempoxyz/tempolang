// xe_aix.tl: xe's account index (prefix xai_): a 20-byte address -> its
// u32 account index (the column offset of every per-account SoA column in
// xe_kern.tl), in region XM_R_AIX of xe_mem's plan.
//
// One 32-byte cell per slot, half a line, so a lookup reads one line:
//   address 20 @0 | zero 4 @20 | idx + 1 u64 @24 (0: empty)
// Open addressing with linear probing at load <= 0.5, no deletion (an
// account keeps its index for the life of the process; the cold tier
// owns eviction). The home is a keyed hash of the whole address (keys
// drawn at startup, before any fork), so addresses ground to share bytes
// don't share homes. Measured on the bench box (xe_sys.sh probe, 1M
// accounts, hugetlb, prefetch 16 ahead): 19.0 ns per lookup with 32-byte
// cells vs 56.0 with a 16-byte fingerprint cell and the address in a
// second column (docs/EXEC_ENGINE.md, "Allocation and layout").
//
// One writer (admission) assigns indexes in order 0, 1, ...; any process
// forked after xm_open reads. A cell is published by its idx word, stored
// after the address (x86 keeps stores in order), so a reader that sees
// idx + 1 != 0 sees the whole address.
//
//   xai_plan(cap)        before xm_open: cap cells (a power of two)
//   xai_init(maxa, seed) after xm_open: at most maxa accounts (<= cap / 2)
//   xai_find(a)          idx, or XAI_NONE
//   xai_insert(a)        idx (assigned when new), or XAI_NONE when full
//   xai_find_many / xai_insert_many   n <= XAI_B addresses, the home
//                        lines prefetched XAI_PF ahead
//   xai_pf(a)            prefetch a's home line (one stage ahead)

const XAI_CE = 32;
const XAI_NONE = 4294967295;
const XAI_HALT = 85;
const XAI_CAPMAX = 67108864;      // 2^26 cells, 2 GiB
const XAI_B = 256;                // addresses a batch
const XAI_BA = 5120;              // XAI_B * 20
const XAI_BO = 2048;              // XAI_B * 8
const XAI_PF = 8;                 // lookups prefetched ahead in a batch
const XAI_PMAX = 4096;            // a probe longer than this halts (load <= 0.5 makes it astronomically rare)

var xai_t: u64;                   // the cells: XM_R_AIX, XAI_CE * xai_cap bytes
@range(67108864) var xai_cap: u64;
@range(4294967295) var xai_maxa: u64;
@range(4294967295) var xai_n: u64;          // accounts assigned (the writer's)
var xai_k0: u64;                  // hash keys
var xai_k1: u64;
var xai_k2: u64;
var xai_probes: u64;              // cells read past the home (the writer's, for the bench and test)

// Plan cap cells (a power of two, 16 .. XAI_CAPMAX) as region XM_R_AIX.
// 0, or 1.
fn xai_plan(cap: u64) -> u64 {
    if cap < 16 || cap > XAI_CAPMAX || (cap & (cap - 1)) != 0 || xai_cap != 0 {
        return 1;
    }
    if xm_plan(XM_R_AIX, XAI_CE * cap, 2097152) != 0 {
        return 1;
    }
    xai_cap = cap;
    return 0;
}

@total fn xai_mix(x: u64) -> u64 {
    let z = wmul(x ^ (x >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

// After xm_open, before any fork: at most maxa accounts (at most cap / 2),
// hash keys from seed. 0, or 1.
fn xai_init(maxa: u64, seed: u64) -> u64 {
    let cap = xai_cap;
    if cap == 0 || xai_t != 0 || maxa == 0 || maxa > cap / 2 {
        return 1;
    }
    xai_t = xm_at(XM_R_AIX, XAI_CE * cap);
    xai_maxa = maxa;
    xai_n = 0;
    xai_k0 = xai_mix(wadd(seed, 0x9e3779b97f4a7c15));
    xai_k1 = xai_mix(wadd(seed, 0x3c6ef372fe94f82a));
    xai_k2 = xai_mix(wadd(seed, 0xdaa66d2c7ddf743f));
    return 0;
}

// Cell i (masked by the capacity).
@insns(31) @trusted("xai_t is 0 or xm_at(XM_R_AIX, XAI_CE * xai_cap) (set once in xai_init, xai_cap a power of two set once in xai_plan); i is masked by xai_cap - 1, so the 32-byte cell lies inside the region; halts on 0") @span(return, XAI_CE) fn xai_cell(i: u64) -> u64 {
    if xai_t == 0 || xai_cap == 0 {
        exit(XAI_HALT);
    }
    return xai_t + XAI_CE * (i & (xai_cap - 1));
}

// The home cell of the address at a: a keyed hash of its three words
// (bytes 0..8, 8..16, 12..20).
@insns(68) @total @span(a, 20) fn xai_home(a: u64) -> u64 {
    let h = xai_mix(load64(a) ^ xai_k0);
    h = xai_mix(h ^ load64(a + 8) ^ xai_k1);
    h = xai_mix(h ^ load64(a + 12) ^ xai_k2);
    return h;
}

@insns(46) @total @span(a, 20, c, XAI_CE) fn xai_eq(a: u64, c: u64) -> u64 {
    if load64(c) != load64(a) || load64(c + 8) != load64(a + 8) || load64(c + 12) != load64(a + 12) {
        return 0;
    }
    return 1;
}

// Prefetch the home line of the address at a.
@insns(110) @total @span(a, 20) fn xai_pf(a: u64) -> u64 {
    if xai_t != 0 {
        prefetch(xai_cell(xai_home(a)));
    }
    return 0;
}

// The cell holding the address at a, or the empty cell ending its probe:
// the cell's number (unmasked count from the home is not kept).
// Priced per call (its static bound is the XAI_PMAX-cell stop, 319,590):
// the keyed home (68) plus ~78 per cell read; at load <= 0.5 a lookup reads
// 1.44 cells on average (tests/xe_aix, ground addresses included), ~180.
// Cost-model target for a probe: 80-100 (an unkeyed home and the cell
// checks folded would get there).
@cost(200, "keyed home 68 + 78 per cell; linear probing at load <= 0.5 reads 1.44 cells per lookup on average (tests/xe_aix, ground addresses included); a probe past XAI_PMAX cells halts") @total @span(a, 20) fn xai_slot(a: u64) -> u64 {
    let i = xai_home(a);
    let n = 0;
    while n < XAI_PMAX fuel XAI_PMAX {
        let c = xai_cell(i);
        if load64(c + 24) == 0 {
            return i;
        }
        if xai_eq(a, c) == 1 {
            return i;
        }
        i = wadd(i, 1);
        n = n + 1;
        xai_probes = wadd(xai_probes, 1);
    }
    rt_fatal(XAI_HALT);
    return i;
}

// The index of the address at a, or XAI_NONE.
// Budget: today's static bound; target ~120 with a probe at 100.
@insns(247) @total @span(a, 20) fn xai_find(a: u64) -> u64 {
    let c = xai_cell(xai_slot(a));
    let v = load64(c + 24);
    if v == 0 {
        return XAI_NONE;
    }
    return (v - 1) & 4294967295;
}

// The index of the address at a, assigned (the next free) when new; or
// XAI_NONE when it is new and maxa accounts are assigned. The writer only.
@insns(299) @total @span(a, 20) fn xai_insert(a: u64) -> u64 {
    let c = xai_cell(xai_slot(a));
    let v = load64(c + 24);
    if v != 0 {
        return (v - 1) & 4294967295;
    }
    let k = xai_n;
    if k >= xai_maxa || k >= 4294967294 {
        return XAI_NONE;
    }
    store64(c, load64(a));
    store64(c + 8, load64(a + 8));
    store64(c + 12, load64(a + 12));
    store64(c + 24, k + 1);
    xai_n = k + 1;
    return k;
}

// The n addresses at as (20 bytes each, n <= XAI_B): their indexes (or
// XAI_NONE) into out (8 bytes each), the home lines prefetched XAI_PF
// lookups ahead.
// Budget: ~347 per address today (the prefetch hashes the home, the
// lookup hashes it again: 68 twice); target ~150 per address with the home
// computed once per batch and a probe at 100.
@insns(88850) @total @span(as, XAI_BA, out, XAI_BO) @pre(n <= XAI_B) fn xai_find_many(as: u64, n: u64, out: u64) -> u64 {
    let j = 0;
    while j < XAI_PF && j < n fuel XAI_PF {
        xai_pf(as + 20 * j);
        j = j + 1;
    }
    j = 0;
    while j < n fuel XAI_B {
        if j + XAI_PF < n {
            xai_pf(as + 20 * (j + XAI_PF));
        }
        store64(out + 8 * j, xai_find(as + 20 * j));
        j = j + 1;
    }
    return 0;
}

// As xai_find_many, assigning new addresses their indexes in order. The
// writer only. How many were XAI_NONE (the index full).
@insns(102163) @total @span(as, XAI_BA, out, XAI_BO) @pre(n <= XAI_B) fn xai_insert_many(as: u64, n: u64, out: u64) -> u64 {
    let j = 0;
    while j < XAI_PF && j < n fuel XAI_PF {
        xai_pf(as + 20 * j);
        j = j + 1;
    }
    j = 0;
    let full = 0;
    while j < n fuel XAI_B {
        if j + XAI_PF < n {
            xai_pf(as + 20 * (j + XAI_PF));
        }
        let k = xai_insert(as + 20 * j);
        if k == XAI_NONE {
            full = wadd(full, 1);
        }
        store64(out + 8 * j, k);
        j = j + 1;
    }
    return full;
}

@total fn xai_count() -> u64 {
    return xai_n;
}
