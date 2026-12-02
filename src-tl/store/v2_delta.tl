// v2_delta.tl: datadir v2's delta layers (docs/DISK_NODE.md 5, 7; M2),
// prefix v2l_. A finalized block's writes, once rooted, become one layer:
// its accounts as post-state records (sorted by haddr), its slots (sorted
// by owner, hslot), its new codes and its meta. Every read of the
// committed state in store/v2.tl (v2_account, v2_slot, v2_code, the bucket
// leaves a root rebuilds from, the iterators) goes through the layers
// newest first, then the pages, until the merger (store/v2_merge.tl) folds
// them into pages and drops them. A layer's wipe (v2_del_account) hides
// every older slot of its owner, in older layers and on pages.
//
// Layer data, in one arena (V2L_ARB, mapped NORESERVE):
//   accounts  V2L_AE each: the PF_AR record (208: haddr, nonce, balance,
//             flags, code hash, storage root, cc, address) | op u64
//             (V2_OP_PUT 1, V2_OP_WIPE 2) | exists u64
//   slots     V2_SSE each: owner haddr | hslot | value | raw
//   codes     V2L_CE each: hash | len u64 | arena offset of the bytes
//   meta      256 bytes
// The table (V2L_TE per layer): 0 block | 8 na | 16 ns | 24 nc | 32
// accounts off | 40 slots off | 48 codes off | 56 meta off | 64 metan |
// 72 end off | 80 id | 88 first byte (ring) | 96 root.
//
// v2l_off 1 turns the overlay off (the merger stages the layers as one
// batch over the pages). Checked: the arena, the table and the scratch
// lists are span globals read through accessors that halt outside them.
//
// Shared with forked readers (docs/DISK_NODE.md 9.6, M2 stage 2): the
// arena, the table and a control page are MAP_SHARED, mapped before any
// fork, and only the process that mapped them (v2l_pid) writes them. Every
// layer gets an id (v2l_next, never reused) and lives in table slot id %
// V2L_LCAP; layer l of this process's view is id v2l_ids[l] (private). The
// arena is a ring: a layer's bytes are never moved (a drop does not compact),
// and bytes are reused, and their pages freed (madvise MADV_REMOVE), only
// below the oldest retained id: the oldest live layer, or the oldest layer a
// reader pins (store/v2_merge.tl v2e_advance), whichever is older, as of the
// reclaim before the last one (a reader's pin may still sit in its store
// buffer). The control page holds the node's view under a seqlock: 0 seq
// (odd while it changes) | 8 gen | 16 n | 24 fin | 32 pending id + 1 | 40
// pending block | 48 oldest live id | 56 next id | 1024 + 16 i: reader slot
// i's layer pin (id + 1) | its pid | 8192 + 8 l: layer l's id.

use std::bytes;

@deterministic;

const V2L_LCAP = 4096;            // layers
const V2L_TE = 128;
const V2L_TB = 524288;            // V2L_LCAP * V2L_TE
const V2L_ARB = 17179869184;      // the layer arena (NORESERVE)
const V2L_AE = 224;
const V2L_CE = 48;
const V2L_OVCAP = 4194304;        // an iterator's overlay records
const V2L_OVE = 224;
const V2L_OVB = 939524096;        // V2L_OVCAP * V2L_OVE
const V2L_HALT = 89;
const V2L_CB = 65536;             // the control page (shared)
const V2L_PINS = 1024;
const V2L_NPIN = 64;              // store/v2_merge.tl's V2E_SLOTS
const V2L_IDS = 8192;

var v2l_ready: u64;
var v2l_ar: u64;                  // V2L_ARB
var v2l_tab: u64;                 // V2L_TB
@range(4097) var v2l_n: u64;      // live layers, oldest first
@range(4097) var v2l_fin: u64;    // the finalized ones: layers [0, v2l_fin)
                                  // (above them: store/v2_wal.tl's kept,
                                  // unfinalized rooted batches)
var v2l_hw: u64;                  // the ring's write position
var v2l_lo: u64;                  // its oldest retained byte (v2l_lo == v2l_hw: empty)
var v2l_ctl: u64;                 // V2L_CB, shared
var v2l_pid: u64;                 // the process that writes the shared regions
var v2l_ids: [u64; 4096];         // layer l's id (private)
var v2l_next: u64;                // the next layer's id
var v2l_r0p: u64;                 // the oldest retained id at the reclaim before
var v2l_pz: u64;                  // the ring is freed up to here
var v2l_pzid: u64;                // the id whose start v2l_pz is (ids below it are freed)
var v2l_nback: u64;               // reclaims whose bound was below v2l_pzid: nothing freed
var v2l_zero: [u8; 32];
var v2l_pend: u64;                // the pending layer's id + 1 (0: none)
var v2l_pendb: u64;
var v2l_punched: u64;             // bytes freed
var v2l_rewinds: u64;             // pops that gave their bytes back
var v2l_off: u64;                 // 1: reads see the pages only
var v2l_wipe: u64;                // v2l_leaves: a wipe hides the pages
var v2l_ov: u64;                  // V2L_OVB: an iterator's overlay
var v2l_ov2: u64;                 // V2L_OVB: its merge scratch
var v2l_nov: u64;
var v2l_it_on: u64;               // the slot iterator merges the overlay
var v2l_it_i: u64;
var v2l_it_wiped: u64;
var v2l_it_ph: u64;               // 1: a page record is held in v2l_it_pr
var v2l_it_pend: u64;             // 1: the page stream ended
var v2l_it_pr: [u8; 96];          // hslot | value | raw of the held record
var v2l_ai_on: u64;
var v2l_ai_i: u64;
var v2l_ai_ph: u64;
var v2l_ai_pend: u64;
var v2l_ai_addr: [u8; 32];
var v2l_ai_rec: [u8; 136];
var v2l_ai_hk: [u8; 32];
// counters
var v2l_appends: u64;
var v2l_canary: u64;              // 1: v2l_leaves merges the layers one by one;
                                  // 2: the union forgets wipes (must be caught);
                                  // 4: a non-owner's empty view pins its own stale
                                  // next id; 5: a reclaim bound below the freed
                                  // id is taken (4 and 5 must be caught); 6: a
                                  // kept union (TL_V2LU_KEEP) keeps the dropped
                                  // layers' wipes (must be caught); 7: the key
                                  // prefixes (TL_V2LU_PFX) take an owner prefix
                                  // as its owner past a collision (must be caught
                                  // with TL_V2LU_PFX=3)
var v2l_hits: u64;
var v2l_veiled: u64;              // 1: the top layer is hidden (v2l_veil)
var v2l_rscan: u64;               // 1: a reader that keeps no union (v2l_rd_scan)
var v2l_nscan: u64;               // the layer searches its reads made (v2l_acct_scan, v2l_slot_scan), in all
var v2l_scan_at: u64;             // v2l_nscan at its last view
var v2l_scan_max: u64;            // v2l_rd_scan_auto's limit (0: none)
var v2l_scan_back: u64;           // 1 once a view took the union back (v2l_rd_scan_auto)
var v2l_scan_avg: u64;            // the searches a view, averaged (each view's weight 1/8)

@halts("halt primitive: stops the process") fn v2l_halt(code: u64) -> ! {
    exit(code);
    return 0;
}

@once fn v2l_init() -> u64 {
    if v2l_ready == 1 {
        return 0;
    }
    v2l_ar = os_shm(V2L_ARB, 2097152, 78);
    v2l_tab = os_shm(V2L_TB, 2097152, 78);
    v2l_ctl = os_shm(V2L_CB, 2097152, 78);
    v2l_pid = v2l_getpid();
    v2l_ov = mpt_block(V2L_OVB, 1);
    v2l_ov2 = mpt_block(V2L_OVB, 1);
    v2lu_init();
    v2l_ready = 1;
    return 0;
}

// --- the shared regions ----------------------------------------------------------

// The layer index's process ids (its shared regions and page release are
// lib/os.tl os_shm and os_punch).
world v2_delta_os { spawn: v2l_getpid, v2l_alive; }

@total fn v2l_getpid() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

@total fn v2l_alive(pid: u64) -> u64 {
    if pid == 0 || pid > 4194304 {
        return 0;
    }
    if syscall6(62, pid, 0, 0, 0, 0, 0) == 0 {
        return 1;
    }
    return 0;
}

// The process that writes the shared regions from now on (disk3's stager,
// node/state_disk3_stx.tl: the node forks it and hands it the store; in
// the stager its own pid, in the node the stager's).
fn v2l_set_owner(pid: u64) -> u64 {
    v2l_pid = pid;
    return 0;
}

// 1 in the process that writes the shared regions.
fn v2l_mine() -> u64 {
    if v2l_pid != 0 && v2l_getpid() == v2l_pid {
        return 1;
    }
    return 0;
}

fn v2l_cr(off: u64) -> u64 {
    if v2l_ctl == 0 {
        return 0;
    }
    return pf_r64(v2l_ctl, V2L_CB, off);
}

fn v2l_cw(off: Off, v: u64) -> u64 {
    if v2l_ctl == 0 {
        return 0;
    }
    pf_w64(v2l_ctl, V2L_CB, off, v);
    return 0;
}

// Layer l's id.
fn v2l_id(l: u64) -> u64 {
    if l >= V2L_LCAP {
        exit(V2L_HALT);
    }
    return v2l_ids[l];
}

fn v2l_set_id(l: u64, id: u64) -> u64 {
    if l >= V2L_LCAP {
        exit(V2L_HALT);
    }
    v2l_ids[l] = id;
    return 0;
}

@span(return, V2L_TE) fn v2l_tpid(id: u64) -> u64 {
    if v2l_tab == 0 {
        exit(V2L_HALT);
    }
    return mpt_sl(v2l_tab, V2L_TB, (id % V2L_LCAP) * V2L_TE, V2L_TE);
}

// The first byte of layer id's data in the ring.
fn v2l_start(id: u64) -> u64 {
    return pf_r64(v2l_tpid(id), V2L_TE, 88);
}

// Reader slot i's pinned layer id + 1 (0: none) and its pid.
fn v2l_pin(i: u64) -> u64 {
    if i >= V2L_NPIN {
        return 0;
    }
    return v2l_cr(V2L_PINS + 16 * i);
}

fn v2l_pin_pid(i: u64) -> u64 {
    if i >= V2L_NPIN {
        return 0;
    }
    return v2l_cr(V2L_PINS + 16 * i + 8);
}

// Slot i pinned at id (id + 1 stored; 0 clears it) by process pid.
fn v2l_pin_set(i: u64, idp1: u64, pid: u64) -> u64 {
    if i >= V2L_NPIN {
        return 0;
    }
    v2l_cw(V2L_PINS + 16 * i + 8, pid);
    v2l_cw(V2L_PINS + 16 * i, idp1);
    return 0;
}

// The node's oldest live id (the next id when no layer lives). v2l_next
// moves only in the process that writes the layers (v2l_write), so in any
// other (a reader, or the validator once the stager owns the layers) an
// empty view takes the published next id: its own v2l_next is the one it
// had when it last wrote, and a pin at it (v2e_reserve) would name bytes
// the owner freed long ago. Canary 4 (tests): the private one.
fn v2l_oldest() -> u64 {
    if v2l_n == 0 {
        if v2l_mine() == 0 && v2l_ctl != 0 && v2l_canary != 4 {
            return v2l_cr(56);
        }
        return v2l_next;
    }
    return v2l_id(0);
}

// The oldest id a live reader pins, else none (V2_NONE); a pin whose
// process is gone is cleared (the node writes it then).
fn v2l_minpin() -> u64 {
    let m = V2_NONE;
    if v2l_canary == 3 {
        return m;
    }
    let i = 0;
    while i < V2L_NPIN fuel V2L_NPIN {
        let p = v2l_pin(i);
        if p != 0 {
            let pid = v2l_pin_pid(i);
            if pid != 0 && v2l_alive(pid) == 0 {
                v2l_pin_set(i, 0, 0);
            } else if p - 1 < m {
                m = p - 1;
            }
        }
        i = i + 1;
    }
    return m;
}

// The node's view, published under the seqlock.
fn v2l_publish() -> u64 {
    if v2l_ctl == 0 || v2l_mine() == 0 || v2l_veiled == 1 {
        return 0;
    }
    let sq = v2l_cr(0);
    v2l_cw(0, wadd(sq | 1, 0));
    v2l_cw(8, v2_gen);
    v2l_cw(16, v2l_n);
    v2l_cw(24, v2l_fin);
    v2l_cw(32, v2l_pend);
    v2l_cw(40, v2l_pendb);
    v2l_cw(48, v2l_oldest());
    v2l_cw(56, v2l_next);
    let l = 0;
    while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
        v2l_cw(V2L_IDS + 8 * l, v2l_id(l));
        l = l + 1;
    }
    v2l_cw(0, wadd(sq | 1, 1));
    return 0;
}

// Bytes [a, b) of the ring freed, whole pages inside it only.
fn v2l_punch(a: u64, b: u64) -> u64 {
    let x = wadd(a, 4095) / 4096 * 4096;
    let y = b / 4096 * 4096;
    if y > x && y <= V2L_ARB {
        let len = y - x;
        let q = v2l_at(x, len);
        os_punch(q, len);
        v2l_punched = wadd(v2l_punched, len);
    }
    return 0;
}

// The ring's oldest retained byte moved up to what the node and its
// readers still need; the bytes below freed.
fn v2l_reclaim() -> u64 {
    if v2l_ar == 0 || v2l_mine() == 0 {
        return 0;
    }
    let r0 = v2l_oldest();
    // the view this process published visible before it reads the pins: a
    // reader stores its pin, fences, then rechecks the view (store/v2_merge.tl
    // v2e_advance_lim), so either this sees its pin or it sees the publish
    mfence();
    let mp = v2l_minpin();
    if mp < r0 {
        r0 = mp;
    }
    let use = r0;
    if v2l_r0p < use {
        use = v2l_r0p;
    }
    v2l_r0p = r0;
    // ids only rise, so a bound below the id already freed up to frees
    // nothing and leaves v2l_pz where it is: such a bound's bytes are gone,
    // and taking its start (below v2l_pz) for the ring's wrap would free
    // every live layer above v2l_pz. Canary 5 (tests): taken as before.
    if use < v2l_pzid && v2l_canary != 5 {
        v2l_nback = wadd(v2l_nback, 1);
        return 0;
    }
    let lo = v2l_hw;
    if use < v2l_next {
        lo = v2l_start(use);
    }
    if lo > V2L_ARB {
        return v2l_halt(V2L_HALT + 2);
    }
    let old = v2l_pz;
    if lo >= old {
        v2l_punch(old, lo);
    } else {
        v2l_punch(old, V2L_ARB);
        v2l_punch(0, lo);
    }
    v2l_pz = lo;
    v2l_pzid = use;
    v2l_lo = lo;
    return 0;
}

// The overlay iterators dropped: the layers in view move (a reset, a view
// set, a veil). A slot iteration still open (store/v2.tl SlotIter) would
// go on over the pages alone and miss the layers' entries, or read pages
// an adoption replaced, so a move while one is open halts (exit 111)
// instead. No node path moves the view inside an iteration (each opens
// it after d3x_sync and closes it before anything that reads or advances).
fn v2l_it_drop() -> u64 {
    if v2_sit == V2SlotIt.Open {
        v2l_halt(V2L_HALT + 22);
    }
    v2l_it_on = 0;
    v2l_ai_on = 0;
    return 0;
}

// Every layer dropped (open, close, and after a merge of all of them). In
// a process that does not own the shared regions, only its own view.
fn v2l_reset() -> u64 {
    v2l_n = 0;
    v2l_fin = 0;
    v2lu_na = 0;
    v2lu_ns = 0;
    v2lu_stale = 0;
    v2l_off = 0;
    v2l_it_drop();
    if v2l_mine() == 1 {
        v2l_pend = 0;
        v2l_publish();
        v2l_reclaim();
    }
    return 0;
}

// In a reader: the layers of a published view (n ids from the control page,
// fin finalized) as this process's own. When the view only appends layers
// to the ones it holds (the same ids first, its union current), the new
// layers are merged into its union one by one, as the node's appends are
// (v2lu_add); otherwise the union is rebuilt from every layer. A reader
// advances at every kept block (a sealer twice), and a rebuild over a few
// dozen layers of a busy chain took tens of ms each time.
fn v2l_view_set(n: u64, fin: u64) -> u64 {
    if n > V2L_LCAP || fin > n {
        return 1;
    }
    if v2l_rscan == 1 && v2l_scan_max != 0 {
        let a = v2l_scan_avg;
        v2l_scan_avg = wadd(wsub(a, a / 8), wsub(v2l_nscan, v2l_scan_at) / 8);
        if v2l_scan_avg > v2l_scan_max {
            // v2l_rd_scan_auto: the reads miss too often for a search per
            // layer: the union from here on (rebuilt below)
            v2l_rscan = 0;
            v2lu_stale = 1;
            v2l_scan_back = 1;
        }
    }
    v2l_scan_at = v2l_nscan;
    if v2l_rscan == 1 {
        // no union: its reads search the layers one by one (v2l_rd_scan)
        let i = 0;
        while i < n && i < V2L_LCAP fuel V2L_LCAP {
            v2l_set_id(i, v2l_cr(V2L_IDS + 8 * i));
            i = i + 1;
        }
        v2l_n = n;
        v2l_fin = fin;
        v2l_off = 0;
        v2l_it_drop();
        v2lu_stale = 1;
        return 0;
    }
    // a reader that just loaded the adopted generation (v2_rd_load): the
    // union it held, less the layers now on its pages (TL_V2LU_KEEP)
    let took = 0;
    if v2l_n == 0 && v2lu_cn != 0 && v2lu_take(n) == 0 {
        took = 1;
    }
    let ext = 0;
    if n >= v2l_n && v2l_n <= V2L_LCAP && v2lu_stale == 0 {
        ext = 1;
        let k = 0;
        while k < v2l_n && k < V2L_LCAP fuel V2L_LCAP {
            if v2l_id(k) != v2l_cr(V2L_IDS + 8 * k) {
                ext = 0;
                break;
            }
            k = k + 1;
        }
    }
    v2l_off = 0;
    v2l_it_drop();
    v2l_fin = fin;
    if ext == 1 {
        let a = v2l_n;
        while a < n && a < V2L_LCAP fuel V2L_LCAP {
            v2l_set_id(a, v2l_cr(V2L_IDS + 8 * a));
            v2l_n = a + 1;
            v2lu_add(a);
            a = a + 1;
        }
        v2l_vadds = wadd(v2l_vadds, 1);
        if took == 1 && v2lu_keep() == 2 {
            v2lu_kcheck();
        }
        return 0;
    }
    let l = 0;
    while l < n && l < V2L_LCAP fuel V2L_LCAP {
        v2l_set_id(l, v2l_cr(V2L_IDS + 8 * l));
        l = l + 1;
    }
    v2l_n = n;
    v2lu_rebuild();
    return 0;
}
var v2l_vadds: u64;               // views a reader took by merging only the appended layers

// A reader whose reads of the layers are few (node/state_disk3_rd.tl: the
// split mempool process misses the record table a few dozen times a block)
// keeps no union from here on: a view only takes the layers' ids, and
// v2l_acct, v2l_slot and v2l_leaves search every layer, newest first
// (their *_scan forms, the union's references, which the DSTs hold equal
// to it), instead of merging every new layer into the union at every
// advance (v2lu_add: a layer's every entry, once a block). Anything else
// that reads the union rebuilds it at its use (v2lu_stale). Never in the
// process that owns the shared regions (0 there). 1 on.
fn v2l_rd_scan() -> u64 {
    if v2l_mine() == 1 {
        return 0;
    }
    v2l_rscan = 1;
    v2lu_stale = 1;
    return 1;
}

// v2l_rd_scan, until the reads miss often: once the layer searches a view
// (v2l_nscan between two views), averaged with each view's weight 1/8,
// pass max, the reader keeps a union from then on, as one that never
// scanned (v2l_view_set rebuilds it, and the reads after use it). A burst
// of misses in a block or two does not move the average far: on bloat1gf
// at 40k offered a hot-heavy load (tip20) peaked at 705 with a median of
// 3 searches a view, a load that mostly runs xe's general segment
// (public-mix) at 12,000-13,100, past 2,048 at its first busy blocks. A reader whose misses are rare keeps the
// scan's cheap view advances; one whose every read misses (xe over disk3
// on a load that mostly runs the general segment: each miss then searched
// every live layer) stops paying a search per layer per read. 1 on.
fn v2l_rd_scan_auto(max: u64) -> u64 {
    let r = v2l_rd_scan();
    if r == 1 {
        v2l_scan_max = max;
        v2l_scan_at = v2l_nscan;
        v2l_scan_avg = 0;
    }
    return r;
}

// 0 the layer searches made, 1 whether a view took the union back.
@total fn v2l_scan_stat(i: u64) -> u64 {
    if i == 0 {
        return v2l_nscan;
    }
    return v2l_scan_back;
}

// Of the published view's first n layers, how many have ids below lim
// (ids rise with the position).
fn v2l_view_below(n: u64, lim: u64) -> u64 {
    if lim == V2_NONE {
        return n;
    }
    let k = n;
    if k > V2L_LCAP {
        k = V2L_LCAP;
    }
    while k > 0 && v2l_cr(V2L_IDS + 8 * (k - 1)) >= lim fuel V2L_LCAP {
        k = k - 1;
    }
    return k;
}

// The published view's words (a reader copies them under the seqlock).
fn v2l_view_seq() -> u64 {
    return v2l_cr(0);
}

fn v2l_view_word(i: u64) -> u64 {
    if i > 7 {
        return 0;
    }
    return v2l_cr(8 * i);
}

// 1 when reads go through the layers.
@total fn v2l_on() -> u64 {
    if v2l_n > 0 && v2l_off == 0 {
        return 1;
    }
    return 0;
}

@span(return, V2L_TE) fn v2l_tp(l: u64) -> u64 {
    if v2l_tab == 0 || l >= V2L_LCAP {
        exit(V2L_HALT);
    }
    return v2l_tpid(v2l_id(l));
}

@span(return, n) fn v2l_at(off: Off, n: u64) -> u64 {
    if v2l_ar == 0 || off > V2L_ARB || n > V2L_ARB - off {
        exit(V2L_HALT);
    }
    return mpt_sl(v2l_ar, V2L_ARB, off, n);
}

fn v2l_na(l: u64) -> u64 {
    return pf_r64(v2l_tp(l), V2L_TE, 8);
}

fn v2l_ns(l: u64) -> u64 {
    return pf_r64(v2l_tp(l), V2L_TE, 16);
}

fn v2l_nc(l: u64) -> u64 {
    return pf_r64(v2l_tp(l), V2L_TE, 24);
}

// Account entry i of layer l.
@span(return, V2L_AE) fn v2l_ae(l: u64, i: u64) -> u64 {
    if i >= 268435456 {
        exit(V2L_HALT);
    }
    return v2l_at(wadd(pf_r64(v2l_tp(l), V2L_TE, 32), wmul(i, V2L_AE)), V2L_AE);
}

// Slot entry i of layer l.
@span(return, V2_SSE) fn v2l_se(l: u64, i: u64) -> u64 {
    if i >= 268435456 {
        exit(V2L_HALT);
    }
    return v2l_at(wadd(pf_r64(v2l_tp(l), V2L_TE, 40), wmul(i, V2_SSE)), V2_SSE);
}

@span(return, V2L_CE) fn v2l_ce(l: u64, i: u64) -> u64 {
    if i >= 268435456 {
        exit(V2L_HALT);
    }
    return v2l_at(wadd(pf_r64(v2l_tp(l), V2L_TE, 48), wmul(i, V2L_CE)), V2L_CE);
}

// Layer id's counts and entries (a reader's pending layer: v2e_view).
fn v2l_id_na(id: u64) -> u64 {
    return pf_r64(v2l_tpid(id), V2L_TE, 8);
}

fn v2l_id_ns(id: u64) -> u64 {
    return pf_r64(v2l_tpid(id), V2L_TE, 16);
}

fn v2l_id_block(id: u64) -> u64 {
    return pf_r64(v2l_tpid(id), V2L_TE, 0);
}

@span(return, V2L_AE) fn v2l_id_ae(id: u64, i: u64) -> u64 {
    if i >= v2l_id_na(id) {
        exit(V2L_HALT);
    }
    return v2l_at(wadd(pf_r64(v2l_tpid(id), V2L_TE, 32), wmul(i, V2L_AE)), V2L_AE);
}

@span(return, V2_SSE) fn v2l_id_se(id: u64, i: u64) -> u64 {
    if i >= v2l_id_ns(id) {
        exit(V2L_HALT);
    }
    return v2l_at(wadd(pf_r64(v2l_tpid(id), V2L_TE, 40), wmul(i, V2_SSE)), V2_SSE);
}

@total fn v2l_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// Bytes the live layers hold (from the oldest live layer's first byte to
// the ring's write position).
fn v2l_bytes() -> u64 {
    if v2l_n == 0 {
        return 0;
    }
    let s0 = v2l_start(v2l_id(0));
    if v2l_hw >= s0 {
        return v2l_hw - s0;
    }
    return wadd(wsub(V2L_ARB, s0), v2l_hw);
}

@total fn v2l_count() -> u64 {
    return v2l_n;
}

// Finalized layers (the ones the WAL holds and merges write).
@total fn v2l_fcount() -> u64 {
    return v2l_fin;
}

// Layer l's block and root (at out).
fn v2l_block(l: u64) -> u64 {
    return pf_r64(v2l_tp(l), V2L_TE, 0);
}

@span(out, 32) fn v2l_root(l: u64, out: u64) -> u64 {
    rlp_copy_from(out, 32, 0, v2l_tp(l), V2L_TE, 96, 32);
    return 0;
}

// The top layer dropped (an unfinalized one only).
fn v2l_pop_top() -> u64 {
    if v2l_n == 0 || v2l_n <= v2l_fin {
        return v2l_halt(V2L_HALT);
    }
    let l = v2l_n - 1;
    let id = v2l_id(l);
    v2l_n = l;
    // its bytes are given back only while no reader pins a view (one may
    // hold this layer) and it is the newest thing in the ring
    if v2l_mine() == 1 && v2l_minpin() == V2_NONE && v2l_pend == 0 && wadd(id, 1) == v2l_next {
        v2l_hw = v2l_start(id);
        v2l_rewinds = wadd(v2l_rewinds, 1);
    }
    // the union is rebuilt at its next use: a binding that drops every
    // kept layer pops several in a row (node/state_disk2.tl sd2_kdrop)
    v2lu_stale = 1;
    v2l_publish();
    return 0;
}

// The bottom unfinalized layer becomes a finalized one.
fn v2l_promote() -> u64 {
    if v2l_fin >= v2l_n {
        return v2l_halt(V2L_HALT);
    }
    v2l_fin = v2l_fin + 1;
    v2l_publish();
    return 0;
}

// --- a veiled top layer -----------------------------------------------------------

// The top layer hidden from this process's reads and shown again
// (store/v2_wal.tl v2_root_waiting: a batch kept before its root, rooted
// here over the layers below it, as a sealer's view takes them). Nothing
// is published while it is hidden, so readers keep the node's view; the
// union is rebuilt at its next use, and the layer merged back into it
// when that happened while it was hidden.

fn v2l_veil() -> u64 {
    if v2l_veiled == 1 || v2l_n == 0 || v2l_n <= v2l_fin {
        return v2l_halt(V2L_HALT + 3);
    }
    v2l_n = v2l_n - 1;
    v2lu_stale = 1;
    v2l_it_drop();
    v2l_veiled = 1;
    return 0;
}

fn v2l_unveil() -> u64 {
    if v2l_veiled == 0 || v2l_n >= V2L_LCAP {
        return v2l_halt(V2L_HALT + 3);
    }
    v2l_veiled = 0;
    v2l_n = v2l_n + 1;
    v2l_it_drop();
    if v2lu_stale == 0 {
        return v2lu_add(v2l_n - 1);
    }
    return 0;
}

// --- append ---------------------------------------------------------------------

// The ring's write position (a layer's end offset).
@total fn v2l_hw_now() -> u64 {
    return v2l_hw;
}

// A bump of n bytes (8-aligned) in the arena: its offset, or V2_NONE when
// the arena is full.
fn v2l_bump(n: u64) -> u64 {
    if n > V2L_ARB {
        return V2_NONE;
    }
    let m = (n + 7) / 8 * 8;
    if v2l_hw > V2L_ARB || v2l_lo > V2L_ARB {
        return V2_NONE;
    }
    if v2l_hw >= v2l_lo {
        if m <= V2L_ARB - v2l_hw {
            let o = v2l_hw;
            v2l_hw = o + m;
            return o;
        }
        // wrap: the ring's start, below its oldest retained byte
        if m < v2l_lo {
            v2l_hw = m;
            return 0;
        }
        return V2_NONE;
    }
    if m < v2l_lo - v2l_hw {
        let o = v2l_hw;
        v2l_hw = o + m;
        return o;
    }
    return V2_NONE;
}

// The staged batch (store/v2.tl, after v2_root_pending: sorted, every
// account's post-state fields and storage root set) as the newest layer,
// for block with root: 0, or 9 when the table or the arena is full.
@span(root, 32) fn v2l_append(block: u64, root: StateRoot) -> u64 {
    v2l_init();
    if v2l_n >= V2L_LCAP {
        return 9;
    }
    if v2l_write(block, root, 0) != 0 {
        return 9;
    }
    v2l_n = v2l_n + 1;
    v2l_pend = 0;
    v2l_appends = wadd(v2l_appends, 1);
    v2l_publish();
    v2lu_fresh();
    return v2lu_add(v2l_n - 1);
}

// Block's staged batch published as the pending layer (not one of the
// node's layers: a reader's view names it beside them, store/v2_merge.tl
// v2e_view). Sorted as a root sorts it; its slot entries and every PUT
// account's fields are final, while a non-PUT account's fields and every
// storage root are not set until the batch is rooted. 0, or 9 when the
// table or the arena is full, or 12 in a process that does not own them.
fn v2_pub_pending(block: u64) -> u64 {
    v2l_init();
    if v2l_mine() == 0 {
        return 12;
    }
    v2_sort_staged();
    let z = bufaddr(v2l_zero);
    if v2l_write(block, z, 1) != 0 {
        return 9;
    }
    v2l_publish();
    return 0;
}

// The staged batch written as layer id v2l_next (pend 0: layer v2l_n of
// the node's view; 1: the pending layer): 0, or 9 when full.
@span(root, 32) fn v2l_write(block: u64, root: StateRoot, pend: u64) -> u64 {
    if v2l_mine() == 0 {
        return 9;
    }
    v2l_reclaim();
    if wsub(v2l_next, v2l_r0p) >= V2L_LCAP - 1 || v2l_next > 18446744073709551000 {
        return 9;
    }
    let na = v2_nsa;
    let ns = v2_nso;
    let nc = v2_ncs;
    let hw0 = v2l_hw;
    let aoff = v2l_bump(wmul(na, V2L_AE));
    let soff = v2l_bump(wmul(ns, V2_SSE));
    let coff = v2l_bump(wmul(nc, V2L_CE));
    let moff = v2l_bump(256);
    if aoff == V2_NONE || soff == V2_NONE || coff == V2_NONE || moff == V2_NONE {
        v2l_hw = hw0;
        return 9;
    }
    let id = v2l_next;
    let t = v2l_tpid(id);
    pf_zero(t, V2L_TE);
    pf_w64(t, V2L_TE, 0, block);
    pf_w64(t, V2L_TE, 8, na);
    pf_w64(t, V2L_TE, 16, ns);
    pf_w64(t, V2L_TE, 24, nc);
    pf_w64(t, V2L_TE, 32, aoff);
    pf_w64(t, V2L_TE, 40, soff);
    pf_w64(t, V2L_TE, 48, coff);
    pf_w64(t, V2L_TE, 56, moff);
    pf_w64(t, V2L_TE, 64, v2_metan);
    rlp_copy_from(t, V2L_TE, 96, root, 32, 0, 32);
    let q = 0;
    while q < na && q < V2_SACAP fuel V2_SACAP {
        let a = v2_sap(v2_u32(0, V2_SSCAP + q));
        let e = v2l_at(wadd(aoff, wmul(q, V2L_AE)), V2L_AE);
        v2_sa_ar(a, mpt_sl(e, V2L_AE, 0, PF_AR));
        pf_w64(e, V2L_AE, 208, pf_r64(a, V2_SAE, 64));
        pf_w64(e, V2L_AE, 216, pf_r64(a, V2_SAE, 216));
        q = q + 1;
    }
    let i = 0;
    while i < ns && i < V2_SSCAP fuel V2_SSCAP {
        let r = v2_ssp(v2_u32(0, i));
        rlp_copy_from(v2l_at(wadd(soff, wmul(i, V2_SSE)), V2_SSE), V2_SSE, 0, r, V2_SSE, 0, V2_SSE);
        i = i + 1;
    }
    let c = 0;
    while c < nc && c < V2_CSCAP fuel V2_CSCAP {
        let cs = v2_csp(c);
        let len = pf_r64(cs, 48, 40);
        let bo = v2l_bump(len);
        if bo == V2_NONE || v2_cbuf == 0 || len > V2_CBUF {
            v2l_hw = hw0;
            return 9;
        }
        let ce = v2l_at(wadd(coff, wmul(c, V2L_CE)), V2L_CE);
        std_bytes_cp32(ce, cs);
        pf_w64(ce, V2L_CE, 32, len);
        pf_w64(ce, V2L_CE, 40, bo);
        rlp_copy_from(v2l_at(bo, len), len, 0, v2_cbuf, V2_CBUF, pf_r64(cs, 48, 32), len);
        c = c + 1;
    }
    rlp_copy_from(v2l_at(moff, 256), 256, 0, bufaddr(v2_metab), 256, 0, 256);
    pf_w64(t, V2L_TE, 72, v2l_hw);
    pf_w64(t, V2L_TE, 80, id);
    pf_w64(t, V2L_TE, 88, aoff);
    v2l_next = wadd(id, 1);
    if pend == 1 {
        v2l_pend = wadd(id, 1);
        v2l_pendb = block;
    } else {
        v2l_set_id(v2l_n, id);
    }
    return 0;
}

// The oldest k layers dropped (they are on pages now): the rest move to
// the front of this process's view. Their bytes stay where they are; the
// ring frees them once no reader pins them (v2l_reclaim).
fn v2l_drop(k: u64) -> u64 {
    if k >= v2l_n {
        return v2l_reset();
    }
    if k == 0 {
        return 0;
    }
    if k > v2l_fin {
        return v2l_halt(V2L_HALT);
    }
    let l = k;
    while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
        v2l_set_id(wsub(l, k), v2l_id(l));
        l = l + 1;
    }
    v2l_n = v2l_n - k;
    v2l_fin = v2l_fin - k;
    v2l_publish();
    v2l_reclaim();
    if v2lu_keep() != 0 && v2lu_ready == 1 && v2lu_stale == 0 && v2l_veiled == 0 {
        v2lu_drop(k);
        if v2lu_keep() == 2 {
            v2lu_kcheck();
        }
        return 0;
    }
    return v2lu_rebuild();
}

// --- lookups --------------------------------------------------------------------

// The account entry of haddr hk in layer l, or V2_NONE.
@span(hk, 32) fn v2l_afind(l: u64, hk: u64) -> u64 {
    let lo = 0;
    let hi = v2l_na(l);
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let c = pf_cmp(v2l_ae(l, mid), hk);
        if c == 1 {
            return mid;
        }
        if c == 0 {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return V2_NONE;
}

// 1 when layer l wiped owner hk.
@span(hk, 32) fn v2l_wiped(l: u64, hk: u64) -> u64 {
    let i = v2l_afind(l, hk);
    if i != V2_NONE && (pf_r64(v2l_ae(l, i), V2L_AE, 208) & V2_OP_WIPE) != 0 {
        return 1;
    }
    return 0;
}

// 0 if slot entry r's (owner, hslot) < (hk, hs), 1 equal, 2 greater.
@span(r, V2_SSE, hk, 32, hs, 32) fn v2l_scmp(r: u64, hk: u64, hs: u64) -> u64 {
    let c = pf_cmp(r, hk);
    if c != 1 {
        return c;
    }
    return pf_cmp(mpt_sl(r, V2_SSE, 32, 32), hs);
}

// The first slot entry of layer l at or above (hk, first 8 bytes lo8).
@span(hk, 32) fn v2l_slo(l: u64, hk: u64, lo8: u64) -> u64 {
    let lo = 0;
    let hi = v2l_ns(l);
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let r = v2l_se(l, mid);
        let c = pf_cmp(r, hk);
        if c == 1 {
            if v2_k8(mpt_sl(r, V2_SSE, 32, 32)) < lo8 {
                c = 0;
            } else {
                c = 2;
            }
        }
        if c == 0 {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return lo;
}

// Haddr hk in the layers: 0 not there (the pages answer), 1 it exists
// (its PF_AR record in store/v2.tl's v2_rec), 2 deleted.
@span(hk, 32) fn v2l_acct(hk: u64) -> u64 {
    if v2l_rscan == 1 {
        return v2l_acct_scan(hk);
    }
    let p = v2lu_afind(hk);
    if p == V2_NONE {
        return 0;
    }
    v2l_hits = wadd(v2l_hits, 1);
    let e = v2lu_ae(v2lu_rd(v2lu_ac, p));
    if pf_r64(e, V2L_AE, 216) == 0 {
        return 2;
    }
    rlp_copy_from(bufaddr(v2_rec), 256, 0, e, V2L_AE, 0, PF_AR);
    return 1;
}

// v2l_acct by a search of every layer (the union's reference).
@span(hk, 32) fn v2l_acct_scan(hk: u64) -> u64 {
    v2l_nscan = wadd(v2l_nscan, 1);
    let l = v2l_n;
    while l > 0 fuel V2L_LCAP {
        l = l - 1;
        let i = v2l_afind(l, hk);
        if i != V2_NONE {
            v2l_hits = wadd(v2l_hits, 1);
            let e = v2l_ae(l, i);
            if pf_r64(e, V2L_AE, 216) == 0 {
                return 2;
            }
            rlp_copy_from(bufaddr(v2_rec), 256, 0, e, V2L_AE, 0, PF_AR);
            return 1;
        }
    }
    return 0;
}

// Slot (hk, hs) in the layers: 0 not there, else 1 with its value at out
// (zero: absent, deleted or wiped).
@span(hk, 32, hs, 32, out, 32) fn v2l_slot(hk: u64, hs: u64, out: u64) -> u64 {
    if v2l_rscan == 1 {
        return v2l_slot_scan(hk, hs, out);
    }
    let p = v2lu_slo(hk, v2_k8(hs));
    let it = 0;
    while p < v2lu_ns && it < V2LU_CAP fuel V2LU_CAP {
        it = it + 1;
        let r = v2lu_se(v2lu_rd(2 + v2lu_sc, p));
        let c = v2l_scmp(r, hk, hs);
        if c == 1 {
            std_bytes_cp32(out, mpt_sl(r, V2_SSE, 64, 32));
            v2l_hits = wadd(v2l_hits, 1);
            return 1;
        }
        if c == 2 {
            break;
        }
        p = p + 1;
    }
    if v2lu_wiped(hk) == 1 {
        std_bytes_zero32(out);
        return 1;
    }
    return 0;
}

// v2l_slot by a search of every layer (the union's reference).
@span(hk, 32, hs, 32, out, 32) fn v2l_slot_scan(hk: u64, hs: u64, out: u64) -> u64 {
    v2l_nscan = wadd(v2l_nscan, 1);
    let l = v2l_n;
    while l > 0 fuel V2L_LCAP {
        l = l - 1;
        let p = v2l_slo(l, hk, v2_k8(hs));
        let it = 0;
        while p < v2l_ns(l) && it < 1048576 fuel 1048576 {
            it = it + 1;
            let r = v2l_se(l, p);
            let c = v2l_scmp(r, hk, hs);
            if c == 1 {
                std_bytes_cp32(out, mpt_sl(r, V2_SSE, 64, 32));
                v2l_hits = wadd(v2l_hits, 1);
                return 1;
            }
            if c == 2 {
                break;
            }
            p = p + 1;
        }
        if v2l_wiped(l, hk) == 1 {
            std_bytes_zero32(out);
            return 1;
        }
    }
    return 0;
}

// The code with hash in the layers into dst[0..cap): len + 1 (nothing
// copied when len > cap), or 0 when no layer has it.
@span(hash, 32, dst, cap) fn v2l_code(hash: CodeHash, dst: u64, cap: u64) -> u64 {
    let l = v2l_n;
    while l > 0 fuel V2L_LCAP {
        l = l - 1;
        let c = 0;
        let nc = v2l_nc(l);
        while c < nc && c < V2_CSCAP fuel V2_CSCAP {
            let ce = v2l_ce(l, c);
            if v2_eq32(ce, hash) == 1 {
                let len = pf_r64(ce, V2L_CE, 32);
                if len <= cap {
                    rlp_copy_from(dst, cap, 0, v2l_at(pf_r64(ce, V2L_CE, 40), len), len, 0, len);
                }
                return wadd(len, 1);
            }
            c = c + 1;
        }
    }
    return 0;
}

// --- bucket leaves ---------------------------------------------------------------

// Slot entry r as a leaf at lr (vlen 0: a delete).
@span(r, V2_SSE, lr, V2_LR) fn v2l_slr(r: u64, lr: u64) -> u64 {
    std_bytes_cp32(lr, mpt_sl(r, V2_SSE, 32, 32));
    let v = mpt_sl(r, V2_SSE, 64, 32);
    if v2_z32(v) == 1 {
        pf_w64(lr, V2_LR, 32, 0);
    } else {
        let vl = rlp_put_uint_be_s(lr, V2_LR, 40, v, 32);
        pf_w64(lr, V2_LR, 32, vl);
    }
    return 0;
}

// Account entry e as a leaf at lr (vlen 0: deleted).
@span(e, V2L_AE, lr, V2_LR) fn v2l_alr(e: u64, lr: u64) -> u64 {
    if pf_r64(e, V2L_AE, 216) == 0 {
        std_bytes_cp32(lr, e);
        pf_w64(lr, V2_LR, 32, 0);
        return 0;
    }
    return v2_ar_lr(mpt_sl(e, V2L_AE, 0, PF_AR), lr);
}

// Leaves [0, n) of array 2 (the overlay so far, newer) merged with an
// older layer's run of m leaves at array 1 [0, m): the newer wins a key;
// the result back in array 2 (array 0 is the scratch: v2_read_leaves reads
// the pages after). Its count.
fn v2l_merge_older(n: u64, m: u64) -> u64 {
    let i = 0;
    let j = 0;
    let k = 0;
    let it = 0;
    while (i < n || j < m) && it < 8388608 fuel 8388608 {
        it = it + 1;
        let c = 0;
        if j >= m {
            c = 0;
        } else if i >= n {
            c = 2;
        } else {
            c = pf_cmp(v2_lrp(2, i), v2_lrp(1, j));
        }
        if k >= V2_LRCAP {
            return v2_halt(V2_HALT + 11);
        }
        if c == 0 || c == 1 {
            rlp_copy_from(v2_lrp(0, k), V2_LR, 0, v2_lrp(2, i), V2_LR, 0, V2_LR);
            i = wadd(i, 1);
            if c == 1 {
                j = wadd(j, 1);
            }
        } else {
            rlp_copy_from(v2_lrp(0, k), V2_LR, 0, v2_lrp(1, j), V2_LR, 0, V2_LR);
            j = wadd(j, 1);
        }
        k = wadd(k, 1);
    }
    let q = 0;
    while q < k && q < V2_LRCAP fuel V2_LRCAP {
        rlp_copy_from(v2_lrp(2, q), V2_LR, 0, v2_lrp(0, q), V2_LR, 0, V2_LR);
        q = q + 1;
    }
    return k;
}

// The layers' leaves of index x (FS: owner's slots; FA: accounts) whose
// keys' first 8 bytes lie in [lo8, hi8], newest first, as one sorted list
// in leaf array 2 (vlen 0: deleted): its count. v2l_wipe is 1 when a layer
// wiped the owner, so the pages hold none of its leaves. Arrays 0 and 1
// are scratch.
@span(owner, 32) fn v2l_leaves(x: V2Idx, owner: u64, lo8: u64, hi8: u64) -> u64 {
    if v2l_canary == 1 || v2l_rscan == 1 {
        return v2l_leaves_scan(x, owner, lo8, hi8);
    }
    v2l_wipe = 0;
    // the union as the live layers make it: the account branch below reads
    // it directly (a pop leaves it stale until its next use, v2lu_fresh)
    v2lu_fresh();
    let n = 0;
    if x == V2Idx.Fs {
        v2l_wipe = v2lu_wiped(owner);
        let p = v2lu_slo(owner, lo8);
        let it = 0;
        while p < v2lu_ns && it < V2_LRCAP fuel V2_LRCAP {
            it = it + 1;
            let r = v2lu_se(v2lu_rd(2 + v2lu_sc, p));
            if pf_cmp(r, owner) != 1 || v2_k8(mpt_sl(r, V2_SSE, 32, 32)) > hi8 {
                break;
            }
            v2l_slr(r, v2_lrp(2, n));
            n = n + 1;
            p = p + 1;
        }
        return n;
    }
    let lo = 0;
    let hi = v2lu_na;
    let it2 = 0;
    while lo < hi && it2 < 64 fuel 64 {
        it2 = it2 + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        if v2_k8(v2lu_ae(v2lu_rd(v2lu_ac, mid))) < lo8 {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    let a = lo;
    let it3 = 0;
    while a < v2lu_na && it3 < V2_LRCAP fuel V2_LRCAP {
        it3 = it3 + 1;
        let e = v2lu_ae(v2lu_rd(v2lu_ac, a));
        if v2_k8(e) > hi8 {
            break;
        }
        v2l_alr(e, v2_lrp(2, n));
        n = n + 1;
        a = a + 1;
    }
    return n;
}

// v2l_leaves by a merge of every layer's run (the union's reference, and
// canary 1: the DSTs must agree either way).
@span(owner, 32) fn v2l_leaves_scan(x: V2Idx, owner: u64, lo8: u64, hi8: u64) -> u64 {
    v2l_wipe = 0;
    let lo = 0;
    if x == V2Idx.Fs {
        let l = v2l_n;
        while l > 0 fuel V2L_LCAP {
            l = l - 1;
            if v2l_wiped(l, owner) == 1 {
                v2l_wipe = 1;
                lo = l;
                break;
            }
        }
    }
    let n = 0;
    let l2 = v2l_n;
    while l2 > lo fuel V2L_LCAP {
        l2 = l2 - 1;
        let m = 0;
        if x == V2Idx.Fs {
            let p = v2l_slo(l2, owner, lo8);
            let it = 0;
            while p < v2l_ns(l2) && it < V2_LRCAP fuel V2_LRCAP {
                it = it + 1;
                let r = v2l_se(l2, p);
                if pf_cmp(r, owner) != 1 || v2_k8(mpt_sl(r, V2_SSE, 32, 32)) > hi8 {
                    break;
                }
                v2l_slr(r, v2_lrp(1, m));
                m = m + 1;
                p = p + 1;
            }
        } else {
            let na = v2l_na(l2);
            let lo2 = 0;
            let hi2 = na;
            let it2 = 0;
            while lo2 < hi2 && it2 < 64 fuel 64 {
                it2 = it2 + 1;
                let mid = wadd(lo2, wsub(hi2, lo2) / 2);
                if v2_k8(v2l_ae(l2, mid)) < lo8 {
                    lo2 = wadd(mid, 1);
                } else {
                    hi2 = mid;
                }
            }
            let a = lo2;
            let it3 = 0;
            while a < na && it3 < V2_LRCAP fuel V2_LRCAP {
                it3 = it3 + 1;
                let e = v2l_ae(l2, a);
                if v2_k8(e) > hi8 {
                    break;
                }
                v2l_alr(e, v2_lrp(1, m));
                m = m + 1;
                a = a + 1;
            }
        }
        if m > 0 {
            if n == 0 {
                let q = 0;
                while q < m && q < V2_LRCAP fuel V2_LRCAP {
                    rlp_copy_from(v2_lrp(2, q), V2_LR, 0, v2_lrp(1, q), V2_LR, 0, V2_LR);
                    q = q + 1;
                }
                n = m;
            } else {
                n = v2l_merge_older(n, m);
            }
        }
    }
    return n;
}

// The page leaves (array 1, na) under the overlay (array 2, nc; vlen 0
// deletes) into array 0: its count.
fn v2l_apply(na: u64, nc: u64) -> u64 {
    let i = 0;
    let j = 0;
    let k = 0;
    let it = 0;
    while (i < na || j < nc) && it < 8388608 fuel 8388608 {
        it = it + 1;
        let c = 0;
        if j >= nc {
            c = 0;
        } else if i >= na {
            c = 2;
        } else {
            c = pf_cmp(v2_lrp(1, i), v2_lrp(2, j));
        }
        if c == 0 {
            if k >= V2_LRCAP {
                return v2_halt(V2_HALT + 11);
            }
            rlp_copy_from(v2_lrp(0, k), V2_LR, 0, v2_lrp(1, i), V2_LR, 0, V2_LR);
            k = k + 1;
            i = wadd(i, 1);
        } else {
            let cl = v2_lrp(2, j);
            if pf_r64(cl, V2_LR, 32) != 0 {
                if k >= V2_LRCAP {
                    return v2_halt(V2_HALT + 11);
                }
                rlp_copy_from(v2_lrp(0, k), V2_LR, 0, cl, V2_LR, 0, V2_LR);
                k = k + 1;
            }
            j = wadd(j, 1);
            if c == 1 {
                i = wadd(i, 1);
            }
        }
    }
    return k;
}

// --- iterators ------------------------------------------------------------------

@span(return, V2L_OVE) fn v2l_ovp(b: u64, i: u64) -> u64 {
    if i >= V2L_OVCAP {
        exit(V2L_HALT);
    }
    if b == 0 {
        if v2l_ov == 0 {
            exit(V2L_HALT);
        }
        return mpt_sl(v2l_ov, V2L_OVB, i * V2L_OVE, V2L_OVE);
    }
    if v2l_ov2 == 0 {
        exit(V2L_HALT);
    }
    return mpt_sl(v2l_ov2, V2L_OVB, i * V2L_OVE, V2L_OVE);
}

// The overlay so far (n records in v2l_ov, newer) merged with m records of
// an older layer in v2l_ov2 from V2L_OVCAP / 2: keys at byte koff (32
// bytes); the newer wins. The result in v2l_ov: its count.
fn v2l_ov_merge(n: u64, m: u64, koff: u64) -> u64 {
    let h = V2L_OVCAP / 2;
    if n > h || m > h || koff > V2L_OVE - 32 {
        return v2l_halt(V2L_HALT);
    }
    let i = 0;
    let j = 0;
    let k = 0;
    let it = 0;
    while (i < n || j < m) && it < V2L_OVCAP fuel V2L_OVCAP {
        it = it + 1;
        let c = 0;
        if j >= m {
            c = 0;
        } else if i >= n {
            c = 2;
        } else {
            c = pf_cmp(mpt_sl(v2l_ovp(0, i), V2L_OVE, koff, 32), mpt_sl(v2l_ovp(1, wadd(h, j)), V2L_OVE, koff, 32));
        }
        if k >= h {
            return v2l_halt(V2L_HALT);
        }
        if c == 0 || c == 1 {
            rlp_copy_from(v2l_ovp(1, k), V2L_OVE, 0, v2l_ovp(0, i), V2L_OVE, 0, V2L_OVE);
            i = wadd(i, 1);
            if c == 1 {
                j = wadd(j, 1);
            }
        } else {
            rlp_copy_from(v2l_ovp(1, k), V2L_OVE, 0, v2l_ovp(1, wadd(h, j)), V2L_OVE, 0, V2L_OVE);
            j = wadd(j, 1);
        }
        k = wadd(k, 1);
    }
    let q = 0;
    while q < k && q < V2L_OVCAP fuel V2L_OVCAP {
        rlp_copy_from(v2l_ovp(0, q), V2L_OVE, 0, v2l_ovp(1, q), V2L_OVE, 0, V2L_OVE);
        q = q + 1;
    }
    return k;
}

// Owner hk's slots in the layers (newest wins), as V2_SSE records in
// v2l_ov sorted by hslot; v2l_it_wiped 1 when a layer wiped it. 1 when
// the layers touch the owner at all, else 0 (the pages answer alone).
@span(hk, 32) fn v2l_it_slots(hk: u64) -> u64 {
    v2l_it_on = 0;
    if v2l_on() == 0 {
        return 0;
    }
    v2l_init();
    v2l_it_wiped = 0;
    let lo = 0;
    let touched = 0;
    let l = v2l_n;
    while l > 0 fuel V2L_LCAP {
        l = l - 1;
        if v2l_wiped(l, hk) == 1 {
            v2l_it_wiped = 1;
            touched = 1;
            lo = l;
            break;
        }
    }
    let n = 0;
    let l2 = v2l_n;
    let h = V2L_OVCAP / 2;
    while l2 > lo fuel V2L_LCAP {
        l2 = l2 - 1;
        let p = v2l_slo(l2, hk, 0);
        let m = 0;
        let it = 0;
        while p < v2l_ns(l2) && it < h fuel V2L_OVCAP {
            it = it + 1;
            let r = v2l_se(l2, p);
            if pf_cmp(r, hk) != 1 {
                break;
            }
            let ob = 1;
            let oi = wadd(h, m);
            if n == 0 {
                ob = 0;
                oi = m;
            }
            rlp_copy_from(v2l_ovp(ob, oi), V2L_OVE, 0, r, V2_SSE, 0, V2_SSE);
            m = wadd(m, 1);
            p = p + 1;
        }
        if m > 0 {
            touched = 1;
            if n == 0 {
                n = m;
            } else {
                n = v2l_ov_merge(n, m, 32);
            }
        }
    }
    if touched == 0 {
        return 0;
    }
    if n > V2L_OVCAP {
        return v2l_halt(V2L_HALT);
    }
    v2l_nov = n;
    v2l_it_i = 0;
    v2l_it_ph = 0;
    v2l_it_pend = 0;
    v2l_it_on = 1;
    return 1;
}

// The hslot of the slot v2l_it_next returned last (v2_next_hs).
var v2l_it_lhs: [u8; 32];

// The next slot of the merged view (pages through store/v2.tl's
// v2_next_page, under the overlay): raw key and value; 1, or 0 at the end.
@span(kout, 32, vout, 32) fn v2l_it_next(kout: u64, vout: u64) -> u64 {
    let pr = bufaddr(v2l_it_pr);
    let it = 0;
    while v2l_it_on == 1 && it < 4294967296 fuel 4294967296 {
        it = it + 1;
        if v2l_it_ph == 0 && v2l_it_pend == 0 && v2l_it_wiped == 0 {
            if v2_next_page(mpt_sl(pr, 96, 64, 32), mpt_sl(pr, 96, 32, 32)) == 1 {
                std_bytes_cp32(pr, bufaddr(v2_it_hs));
                v2l_it_ph = 1;
            } else {
                v2l_it_pend = 1;
            }
        }
        let ov = 0;
        if v2l_it_i < v2l_nov {
            ov = 1;
        }
        if v2l_it_ph == 0 && ov == 0 {
            v2l_it_on = 0;
            return 0;
        }
        let c = 2;
        if v2l_it_ph == 1 && ov == 1 {
            c = pf_cmp(pr, mpt_sl(v2l_ovp(0, v2l_it_i), V2L_OVE, 32, 32));
        } else if v2l_it_ph == 1 {
            c = 0;
        }
        if c == 0 {
            v2l_it_ph = 0;
            std_bytes_cp32(kout, mpt_sl(pr, 96, 64, 32));
            std_bytes_cp32(vout, mpt_sl(pr, 96, 32, 32));
            std_bytes_cp32(bufaddr(v2l_it_lhs), pr);
            return 1;
        }
        if c == 1 {
            v2l_it_ph = 0;
        }
        let r = v2l_ovp(0, v2l_it_i);
        v2l_it_i = wadd(v2l_it_i, 1);
        if v2_z32(mpt_sl(r, V2L_OVE, 64, 32)) == 0 {
            std_bytes_cp32(kout, mpt_sl(r, V2L_OVE, 96, 32));
            std_bytes_cp32(vout, mpt_sl(r, V2L_OVE, 64, 32));
            std_bytes_cp32(bufaddr(v2l_it_lhs), mpt_sl(r, V2L_OVE, 32, 32));
            return 1;
        }
    }
    return 0;
}

// Every account in the layers (newest wins) as V2L_AE entries in v2l_ov
// sorted by haddr. 1 when there are any, else 0.
fn v2l_it_accts() -> u64 {
    v2l_ai_on = 0;
    if v2l_on() == 0 {
        return 0;
    }
    v2l_init();
    let h = V2L_OVCAP / 2;
    let n = 0;
    let l = v2l_n;
    while l > 0 fuel V2L_LCAP {
        l = l - 1;
        let na = v2l_na(l);
        if na > h {
            return v2l_halt(V2L_HALT);
        }
        let a = 0;
        while a < na && a < h fuel V2L_OVCAP {
            let ob = 1;
            let oi = wadd(h, a);
            if n == 0 {
                ob = 0;
                oi = a;
            }
            rlp_copy_from(v2l_ovp(ob, oi), V2L_OVE, 0, v2l_ae(l, a), V2L_AE, 0, V2L_AE);
            a = a + 1;
        }
        if na > 0 {
            if n == 0 {
                n = na;
            } else {
                n = v2l_ov_merge(n, na, 0);
            }
        }
    }
    if n > V2L_OVCAP {
        return v2l_halt(V2L_HALT);
    }
    v2l_nov = n;
    v2l_ai_i = 0;
    v2l_ai_ph = 0;
    v2l_ai_pend = 0;
    v2l_ai_on = 1;
    return 1;
}

// The next account of the merged view: address and record (eng_account's
// layout); 1, or 0 at the end.
@span(aout, 20, dst, 136) fn v2l_ai_next(aout: u64, dst: u64) -> u64 {
    let pa = bufaddr(v2l_ai_addr);
    let pd = bufaddr(v2l_ai_rec);
    let ph = bufaddr(v2l_ai_hk);
    let it = 0;
    while v2l_ai_on == 1 && it < 4294967296 fuel 4294967296 {
        it = it + 1;
        if v2l_ai_ph == 0 && v2l_ai_pend == 0 {
            if v2_next_account_page(mpt_sl(pa, 32, 0, 20), pd) == 1 {
                std_bytes_cp32(ph, bufaddr(v2_ai_hk));
                v2l_ai_ph = 1;
            } else {
                v2l_ai_pend = 1;
            }
        }
        let ov = 0;
        if v2l_ai_i < v2l_nov {
            ov = 1;
        }
        if v2l_ai_ph == 0 && ov == 0 {
            v2l_ai_on = 0;
            return 0;
        }
        let c = 2;
        if v2l_ai_ph == 1 && ov == 1 {
            c = pf_cmp(ph, mpt_sl(v2l_ovp(0, v2l_ai_i), V2L_OVE, 0, 32));
        } else if v2l_ai_ph == 1 {
            c = 0;
        }
        if c == 0 {
            v2l_ai_ph = 0;
            rlp_copy_from(aout, 20, 0, pa, 32, 0, 20);
            rlp_copy_from(dst, 136, 0, pd, 136, 0, 136);
            return 1;
        }
        if c == 1 {
            v2l_ai_ph = 0;
        }
        let e = v2l_ovp(0, v2l_ai_i);
        v2l_ai_i = wadd(v2l_ai_i, 1);
        if pf_r64(e, V2L_OVE, 216) == 1 {
            rlp_copy_from(aout, 20, 0, e, V2L_OVE, 176, 20);
            v2_ar_out(mpt_sl(e, V2L_OVE, 0, PF_AR), dst);
            return 1;
        }
    }
    return 0;
}

// Counters: 0 layers, 1 bytes, 2 appends, 3 reads the layers answered.
@total fn v2l_stat(i: u64) -> u64 {
    if i == 0 {
        return v2l_n;
    }
    if i == 1 {
        return v2l_hw;
    }
    if i == 2 {
        return v2l_appends;
    }
    return v2l_hits;
}


// --- the union of the live layers (every lookup in one search) ------------------
// Two sorted arrays of references to layer entries, the newest entry of each
// key: accounts by haddr, slots by (owner, hslot). A reference is l << 32 | i
// (entry i of layer l); an account reference's bit 63 is set when a layer
// wiped the owner since the pages (its older slots, in older layers and on
// pages, are hidden: a wipe drops them from the slot union). Each append
// merges its layer in (v2lu_add: a gallop per layer entry, the union's runs
// between them copied in bulk); a
// drop (an adoption) or a pop rebuilds it from the layers that are left. A
// lookup (v2l_acct, v2l_slot, v2l_leaves) is then one binary search, not one
// per layer.

const V2LU_CAP = 8388608;
const V2LU_B = 67108864;          // V2LU_CAP * 8
const V2LU_W = 9223372036854775808;
const V2LU_EV = 16777218;         // v2lu_add's slot events: 2 V2LU_CAP + 2

var v2lu_a: u64;                  // V2LU_B: account references
var v2lu_a2: u64;                 // V2LU_B: the next one being merged
var v2lu_s: u64;                  // V2LU_B: slot references
var v2lu_s2: u64;
@range(8388609) var v2lu_na: u64;
@range(8388609) var v2lu_ns: u64;
var v2lu_ready: u64;
@range(2) var v2lu_ac: u64;       // which account array is the union (0 a, 1 a2)
@range(2) var v2lu_sc: u64;       // which slot array (0 s, 1 s2)
var v2lu_adds: u64;
var v2lu_rebuilds: u64;
var v2lu_stale: u64;              // 1: layers were popped since the union was built

// The union as the live layers make it (rebuilt when a pop left it stale).
fn v2lu_fresh() -> u64 {
    if v2lu_stale == 1 {
        v2lu_rebuild();
    }
    return 0;
}

@once fn v2lu_init() -> u64 {
    if v2lu_ready == 1 {
        return 0;
    }
    v2lu_a = mpt_block(V2LU_B, 1);
    v2lu_a2 = mpt_block(V2LU_B, 1);
    v2lu_s = mpt_block(V2LU_B, 1);
    v2lu_s2 = mpt_block(V2LU_B, 1);
    if v2lu_pmode() != 0 {
        v2lu_pa = mpt_block(V2LU_PB, 1);
        v2lu_pa2 = mpt_block(V2LU_PB, 1);
        v2lu_ps = mpt_block(V2LU_PB, 1);
        v2lu_ps2 = mpt_block(V2LU_PB, 1);
    }
    v2lu_ready = 1;
    return 0;
}

// --- key prefixes beside the union (TL_V2LU_PFX, default 0) --------------------
// A union lookup or merge compares 32-byte keys reached through each
// reference (v2lu_ae, v2lu_se: the layer table, then the ring), a cache
// miss a probe: a reader's view that appends ~40 layers after an adoption
// spent ~80% of its 600-1,000 ms there (v2lu_before, v2l_scmp). With
// TL_V2LU_PFX=1 each reference carries two words beside it, in arrays
// parallel to the union's: an account's haddr's first 8 bytes, a slot's
// owner's and hslot's, as big-endian numbers (pf_cmp's order). A compare
// reads them first and goes to the entry only when they tie. A slot's owner
// prefix stands for its owner (so the hslot prefix decides) only while no
// two distinct accounts merged into the union share a prefix (v2lu_pcoll,
// set as they merge and kept: in a sorted set two keys share a prefix only
// if every key between them does, so a collision is always between
// neighbours and a drop never makes one); every slot's owner is an account
// of its layer (a staged slot hangs off its staged account), and a
// haddr prefix can be ground for (2^32 work), so after one the slots compare
// in full. TL_V2LU_PFX=2 also compares each decision the prefixes made with
// the full one and halts (exit 75) on a difference; 3 keeps only each
// prefix's top byte (collisions everywhere, the fallback's test).
const V2LU_PB = 134217728;        // V2LU_CAP * 16: two words a reference
var v2lu_pm: u64;                 // TL_V2LU_PFX + 1 once read (0: not read)
var v2lu_pa: u64;                 // V2LU_PB: the prefixes of v2lu_a's references
var v2lu_pa2: u64;
var v2lu_ps: u64;
var v2lu_ps2: u64;
var v2lu_pcoll: u64;              // 1: two distinct accounts in the union share a prefix
var v2lu_pdec: u64;               // compares the prefixes decided
var v2lu_pfall: u64;              // compares that went to the entries

// TL_V2LU_PFX (0, 1, 2 or 3; read once, inherited by forks).
fn v2lu_pmode() -> u64 {
    if v2lu_pm == 0 {
        v2lu_pm = wadd(v2r_envv(10, 0, 0, 3), 1);
    }
    return wsub(v2lu_pm, 1);
}

// 1 when the prefix arrays are kept (TL_V2LU_PFX on and mapped).
@total fn v2lu_pon() -> u64 {
    if v2lu_pa != 0 && v2lu_pa2 != 0 && v2lu_ps != 0 && v2lu_ps2 != 0 {
        return 1;
    }
    return 0;
}

// The prefix of the 32-byte key at k (TL_V2LU_PFX=3: its top byte only).
@span(k, 32) fn v2lu_p8(k: u64) -> u64 {
    let v = bswap(load64(k));
    if v2lu_pm == 4 {
        return v & 0xF000000000000000;
    }
    return v;
}

@span(return, V2LU_PB) fn v2lu_pbase(b: u64) -> u64 {
    if b == 0 && v2lu_pa != 0 {
        return mpt_sl(v2lu_pa, V2LU_PB, 0, V2LU_PB);
    }
    if b == 1 && v2lu_pa2 != 0 {
        return mpt_sl(v2lu_pa2, V2LU_PB, 0, V2LU_PB);
    }
    if b == 2 && v2lu_ps != 0 {
        return mpt_sl(v2lu_ps, V2LU_PB, 0, V2LU_PB);
    }
    if b != 3 || v2lu_ps2 == 0 {
        exit(V2L_HALT);
    }
    return mpt_sl(v2lu_ps2, V2LU_PB, 0, V2LU_PB);
}

// Word w (0 the haddr's or owner's, 1 the hslot's) of reference i's prefix.
fn v2lu_prd(b: u64, i: u64, w: u64) -> u64 {
    if i >= V2LU_CAP || w > 1 {
        exit(V2L_HALT);
    }
    return pf_r64(v2lu_pbase(b), V2LU_PB, 16 * i + 8 * w);
}

fn v2lu_pwr(b: u64, i: u64, p1: u64, p2: u64) -> u64 {
    if i >= V2LU_CAP {
        exit(V2L_HALT);
    }
    let q = v2lu_pbase(b);
    pf_w64(q, V2LU_PB, 16 * i, p1);
    pf_w64(q, V2LU_PB, 16 * i + 8, p2);
    return 0;
}

// Reference v at i of array b with its prefixes (when they are kept).
fn v2lu_wrp(b: u64, i: u64, v: u64, p1: u64, p2: u64) -> u64 {
    v2lu_wr(b, i, v);
    if v2lu_pon() == 1 {
        v2lu_pwr(b, i, p1, p2);
    }
    return 0;
}

// Reference x's prefixes moved to y (a filter in place, y <= x).
fn v2lu_pmv(b: u64, x: u64, y: u64) -> u64 {
    if v2lu_pon() == 1 && x != y {
        v2lu_pwr(b, y, v2lu_prd(b, x, 0), v2lu_prd(b, x, 1));
    }
    return 0;
}

// 1 when a slot's owner prefix stands for its owner (no collision seen).
@total fn v2lu_powner() -> u64 {
    if v2lu_pcoll == 0 || v2l_canary == 7 {
        return 1;
    }
    return 0;
}

// v2lu_before from the prefixes: 0 or 1 when they decide, 2 when the
// entry must (a tie).
@span(k, 32, hs, 32) fn v2lu_pbefore(kind: u64, b: u64, x: u64, k: u64, hs: u64) -> u64 {
    let o = v2lu_prd(b, x, 0);
    let kp = v2lu_p8(k);
    if o < kp {
        return 1;
    }
    if o > kp {
        return 0;
    }
    if kind == 0 || v2lu_powner() == 0 {
        return 2;
    }
    // the same owner
    if kind == 2 {
        return 0;
    }
    if kind == 3 {
        return 1;
    }
    let h = v2lu_prd(b, x, 1);
    let hp = v2lu_p8(hs);
    if h < hp {
        return 1;
    }
    if h > hp {
        return 0;
    }
    return 2;
}

// Reference i of array b (0 v2lu_a, 1 v2lu_a2, 2 v2lu_s, 3 v2lu_s2).
fn v2lu_rd(b: u64, i: u64) -> u64 {
    if i >= V2LU_CAP {
        exit(V2L_HALT);
    }
    if b == 0 {
        if v2lu_a == 0 {
            exit(V2L_HALT);
        }
        return pf_r64(v2lu_a, V2LU_B, 8 * i);
    }
    if b == 1 {
        if v2lu_a2 == 0 {
            exit(V2L_HALT);
        }
        return pf_r64(v2lu_a2, V2LU_B, 8 * i);
    }
    if b == 2 {
        if v2lu_s == 0 {
            exit(V2L_HALT);
        }
        return pf_r64(v2lu_s, V2LU_B, 8 * i);
    }
    if v2lu_s2 == 0 {
        exit(V2L_HALT);
    }
    return pf_r64(v2lu_s2, V2LU_B, 8 * i);
}

fn v2lu_wr(b: u64, i: u64, v: u64) -> u64 {
    if i >= V2LU_CAP {
        exit(V2L_HALT);
    }
    if b == 0 {
        if v2lu_a == 0 {
            exit(V2L_HALT);
        }
        return pf_w64(v2lu_a, V2LU_B, 8 * i, v);
    }
    if b == 1 {
        if v2lu_a2 == 0 {
            exit(V2L_HALT);
        }
        return pf_w64(v2lu_a2, V2LU_B, 8 * i, v);
    }
    if b == 2 {
        if v2lu_s == 0 {
            exit(V2L_HALT);
        }
        return pf_w64(v2lu_s, V2LU_B, 8 * i, v);
    }
    if v2lu_s2 == 0 {
        exit(V2L_HALT);
    }
    return pf_w64(v2lu_s2, V2LU_B, 8 * i, v);
}

@span(return, V2L_AE) fn v2lu_ae(r: u64) -> u64 {
    return v2l_ae((r >> 32) & 0xFFFF, r & 0xFFFFFFFF);
}

@span(return, V2_SSE) fn v2lu_se(r: u64) -> u64 {
    return v2l_se((r >> 32) & 0xFFFF, r & 0xFFFFFFFF);
}

// The base of array b (0 v2lu_a, 1 v2lu_a2, 2 v2lu_s, 3 v2lu_s2).
@span(return, V2LU_B) fn v2lu_base(b: u64) -> u64 {
    if b == 0 && v2lu_a != 0 {
        return mpt_sl(v2lu_a, V2LU_B, 0, V2LU_B);
    }
    if b == 1 && v2lu_a2 != 0 {
        return mpt_sl(v2lu_a2, V2LU_B, 0, V2LU_B);
    }
    if b == 2 && v2lu_s != 0 {
        return mpt_sl(v2lu_s, V2LU_B, 0, V2LU_B);
    }
    if b != 3 || v2lu_s2 == 0 {
        exit(V2L_HALT);
    }
    return mpt_sl(v2lu_s2, V2LU_B, 0, V2LU_B);
}

// References [si, si + n) of array sb copied to [di, di + n) of array db.
fn v2lu_cp(sb: u64, si: u64, db: u64, di: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    if si > V2LU_CAP || di > V2LU_CAP || n > V2LU_CAP - si || n > V2LU_CAP - di {
        return v2l_halt(V2L_HALT + 1);
    }
    let d = v2lu_base(db);
    let s = v2lu_base(sb);
    rlp_copy_from(d, V2LU_B, wmul(di, 8), s, V2LU_B, wmul(si, 8), wmul(n, 8));
    if v2lu_pon() == 1 {
        rlp_copy_from(v2lu_pbase(db), V2LU_PB, wmul(di, 16), v2lu_pbase(sb), V2LU_PB, wmul(si, 16), wmul(n, 16));
    }
    return 0;
}

// 1 when union reference x of array b sorts before the key: kind 0, the
// account with haddr k; kind 1, the slot (k, hs); kind 2, any slot of owner
// k (before the owner's first slot); kind 3, the owner's slots too (before
// the next owner's).
@span(k, 32, hs, 32) fn v2lu_before(kind: u64, b: u64, x: u64, k: u64, hs: u64) -> u64 {
    if v2lu_pon() == 1 {
        let q = v2lu_pbefore(kind, b, x, k, hs);
        if q != 2 {
            v2lu_pdec = wadd(v2lu_pdec, 1);
            if v2lu_pm == 3 && v2lu_fbefore(kind, b, x, k, hs) != q {
                return v2l_halt(75);
            }
            return q;
        }
        v2lu_pfall = wadd(v2lu_pfall, 1);
    }
    return v2lu_fbefore(kind, b, x, k, hs);
}

// v2lu_before from the entry itself.
@span(k, 32, hs, 32) fn v2lu_fbefore(kind: u64, b: u64, x: u64, k: u64, hs: u64) -> u64 {
    let r = v2lu_rd(b, x);
    if kind == 0 {
        if pf_cmp(v2lu_ae(r), k) == 0 {
            return 1;
        }
        return 0;
    }
    let e = v2lu_se(r);
    if kind == 1 {
        if v2l_scmp(e, k, hs) == 0 {
            return 1;
        }
        return 0;
    }
    let c = pf_cmp(e, k);
    if c == 0 || (kind == 3 && c == 1) {
        return 1;
    }
    return 0;
}

// The first position in [lo, n) of array b whose reference does not sort
// before the key (v2lu_before), found by galloping from lo: a key that
// lands close to the last one costs a few comparisons, and the references
// passed over are copied in bulk by the caller.
@span(k, 32, hs, 32) fn v2lu_gallop(kind: u64, b: u64, lo: u64, n: u64, k: u64, hs: u64) -> u64 {
    if lo >= n || v2lu_before(kind, b, lo, k, hs) == 0 {
        return lo;
    }
    // lo sorts before; find hi that does not (or n)
    let prev = lo;
    let step = 1;
    let hi = n;
    let t = 0;
    while t < 64 fuel 64 {
        t = t + 1;
        let x = wadd(lo, step);
        if x >= n {
            hi = n;
            break;
        }
        if v2lu_before(kind, b, x, k, hs) == 0 {
            hi = x;
            break;
        }
        prev = x;
        step = wmul(step, 2);
    }
    // prev sorts before, hi does not (or is n)
    let a = wadd(prev, 1);
    let it = 0;
    while a < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(a, wsub(hi, a) / 2);
        if v2lu_before(kind, b, mid, k, hs) == 1 {
            a = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return a;
}

// 1 when union account reference i of array b is haddr key (pk its prefix,
// when kept): unequal prefixes answer without the entry.
@span(key, 32) fn v2lu_aeq(b: u64, i: u64, key: u64, pk: u64) -> u64 {
    if v2lu_pon() == 1 && v2lu_prd(b, i, 0) != pk {
        return 0;
    }
    if pf_cmp(v2lu_ae(v2lu_rd(b, i)), key) == 1 {
        return 1;
    }
    return 0;
}

// 1 when union slot reference i of array b is (o, h) (po, ph their prefixes).
@span(o, 32, h, 32) fn v2lu_seq(b: u64, i: u64, o: u64, h: u64, po: u64, ph: u64) -> u64 {
    if v2lu_pon() == 1 && (v2lu_prd(b, i, 0) != po || v2lu_prd(b, i, 1) != ph) {
        return 0;
    }
    if v2l_scmp(v2lu_se(v2lu_rd(b, i)), o, h) == 1 {
        return 1;
    }
    return 0;
}

// Layer l merged into the union: each of its entries found in the union by
// galloping from the last one, the union's references between them copied
// in bulk (an append costs the layer's entries times a few comparisons,
// not one comparison per union entry, as the old two-way merge did).
fn v2lu_add(l: u64) -> u64 {
    v2lu_init();
    v2lu_cn = 0;
    if l >= V2L_LCAP {
        return v2l_halt(V2L_HALT);
    }
    let na = v2l_na(l);
    let ns = v2l_ns(l);
    if na > V2LU_CAP || ns > V2LU_CAP || v2lu_na > V2LU_CAP - na || v2lu_ns > V2LU_CAP - ns {
        return v2l_halt(V2L_HALT + 1);
    }
    let z = bufaddr(v2l_ai_addr);
    // accounts: the layer's entry replaces the union's; a wipe sticks
    let sb = v2lu_ac;
    let db = 1 - sb;
    let n = v2lu_na;
    let i = 0;
    let k = 0;
    let j = 0;
    while j < na && j < V2LU_CAP fuel V2LU_CAP {
        let e = v2l_ae(l, j);
        let key = mpt_sl(e, V2L_AE, 0, 32);
        let p = v2lu_gallop(0, sb, i, n, key, z);
        v2lu_cp(sb, i, db, k, wsub(p, i));
        k = wadd(k, wsub(p, i));
        i = p;
        let w = 0;
        if (pf_r64(e, V2L_AE, 208) & V2_OP_WIPE) != 0 && v2l_canary != 2 {
            w = V2LU_W;
        }
        let pk = 0;
        if v2lu_pon() == 1 {
            pk = v2lu_p8(key);
            // a collision is between neighbours: the one before
            if k > 0 && v2lu_prd(db, k - 1, 0) == pk {
                v2lu_pcoll = 1;
            }
        }
        if i < n && v2lu_aeq(sb, i, key, pk) == 1 {
            w = w | (v2lu_rd(sb, i) & V2LU_W);
            i = wadd(i, 1);
        }
        // and the one after (the union's next, past any it replaced)
        if v2lu_pon() == 1 && i < n && v2lu_prd(sb, i, 0) == pk {
            v2lu_pcoll = 1;
        }
        v2lu_wrp(db, k, (l << 32) | j | w, pk, 0);
        k = wadd(k, 1);
        j = j + 1;
    }
    v2lu_cp(sb, i, db, k, wsub(n, i));
    k = wadd(k, wsub(n, i));
    if k > V2LU_CAP {
        return v2l_halt(V2L_HALT + 1);
    }
    v2lu_ac = db;
    v2lu_na = k;
    // slots: an owner the layer wipes loses its older slots (a wipe sorts
    // before the owner's slots, so the layer's own slots of it stay)
    let ssb = 2 + v2lu_sc;
    let sdb = 3 - v2lu_sc;
    n = v2lu_ns;
    i = 0;
    k = 0;
    let ja = 0;
    let js = 0;
    let it = 0;
    while it < V2LU_EV fuel V2LU_EV {
        it = it + 1;
        // the next account of the layer that wipes its owner
        let t = 0;
        while ja < na && (pf_r64(v2l_ae(l, ja), V2L_AE, 208) & V2_OP_WIPE) == 0 && t < V2LU_CAP fuel V2LU_CAP {
            ja = wadd(ja, 1);
            t = t + 1;
        }
        let wipe = 0;
        if ja < na {
            if js >= ns {
                wipe = 1;
            } else if pf_cmp(mpt_sl(v2l_ae(l, ja), V2L_AE, 0, 32), mpt_sl(v2l_se(l, js), V2_SSE, 0, 32)) != 2 {
                wipe = 1;
            }
        }
        if wipe == 1 {
            let ow = mpt_sl(v2l_ae(l, ja), V2L_AE, 0, 32);
            let p0 = v2lu_gallop(2, ssb, i, n, ow, z);
            v2lu_cp(ssb, i, sdb, k, wsub(p0, i));
            k = wadd(k, wsub(p0, i));
            i = v2lu_gallop(3, ssb, p0, n, ow, z);
            ja = wadd(ja, 1);
        } else if js < ns {
            let s = v2l_se(l, js);
            let o = mpt_sl(s, V2_SSE, 0, 32);
            let h = mpt_sl(s, V2_SSE, 32, 32);
            let p1 = v2lu_gallop(1, ssb, i, n, o, h);
            v2lu_cp(ssb, i, sdb, k, wsub(p1, i));
            k = wadd(k, wsub(p1, i));
            i = p1;
            let po = 0;
            let ph = 0;
            if v2lu_pon() == 1 {
                po = v2lu_p8(o);
                ph = v2lu_p8(h);
            }
            if i < n && v2lu_seq(ssb, i, o, h, po, ph) == 1 {
                i = wadd(i, 1);
            }
            v2lu_wrp(sdb, k, (l << 32) | js, po, ph);
            k = wadd(k, 1);
            js = wadd(js, 1);
        } else {
            break;
        }
    }
    v2lu_cp(ssb, i, sdb, k, wsub(n, i));
    k = wadd(k, wsub(n, i));
    if k > V2LU_CAP {
        return v2l_halt(V2L_HALT + 1);
    }
    v2lu_sc = 1 - v2lu_sc;
    v2lu_ns = k;
    v2lu_adds = wadd(v2lu_adds, 1);
    return 0;
}

// The union rebuilt from the live layers.
fn v2lu_rebuild() -> u64 {
    v2lu_stale = 0;
    v2lu_pcoll = 0;
    v2lu_na = 0;
    v2lu_ns = 0;
    let l = 0;
    while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
        v2lu_add(l);
        l = l + 1;
    }
    v2lu_rebuilds = wadd(v2lu_rebuilds, 1);
    return 0;
}

// --- the union kept across a drop (TL_V2LU_KEEP, default 0) --------------------
// A drop of the oldest k layers (an adoption put them on the pages: the
// owner's v2l_drop, and a reader's view of the adopted generation) rebuilt
// the union from every layer left, which on a busy chain's few dozen
// layers took 600-1,050 ms in a reader at each adoption. The union over
// the layers left is the one held less the dropped layers' references: a
// key whose newest entry is in a dropped layer has none in a kept one (the
// dropped are the oldest), a kept entry's wipe bit is set by a wipe in its
// own layer or a kept one below it (a dropped layer's wipe is on the pages
// now), and a slot kept is kept the same (a wipe that hid one is in a layer
// above it). So with TL_V2LU_KEEP=1 the drop filters the union in place,
// renumbering the kept layers' references; a reader carries its union
// across v2_rd_load's reset (v2lu_carry) and takes it at its next view
// when that view's layers are the ones it held less the oldest k, then
// appended ones (v2lu_take; anything else rebuilds, as before).
// TL_V2LU_KEEP=2 also compares each kept union with one rebuilt from every
// layer and halts (75) on a difference.

var v2lu_kmode: u64;              // TL_V2LU_KEEP + 1 once read (0: not read)
var v2lu_cn: u64;                 // the carry: 1 + the layers its union was over (0: none)
var v2lu_cids: [u64; 4096];       // their ids
var v2lu_cna: u64;
var v2lu_cns: u64;
@range(2) var v2lu_cac: u64;
@range(2) var v2lu_csc: u64;
var v2lu_cka: u64;                // TL_V2LU_KEEP=2: the kept union's copy (V2LU_B)
var v2lu_cks: u64;
var v2lu_kdrops: u64;
var v2lu_kmiss: u64;
var v2lu_kns: u64;
var v2lu_kws: u64;
var v2lu_kchecks: u64;

// TL_V2LU_KEEP (0, 1 or 2; read once, inherited by forks).
fn v2lu_keep() -> u64 {
    if v2lu_kmode == 0 {
        v2lu_kmode = wadd(v2r_envv(9, 0, 0, 2), 1);
    }
    return wsub(v2lu_kmode, 1);
}

// In a reader about to load the generation the node adopted (store/v2.tl
// v2_rd_load, before its reset): the union and the layers it is over,
// kept for its next view. A reader with no layers by now (a load that
// failed) keeps the carry it made before.
fn v2lu_carry() -> u64 {
    if v2l_mine() == 1 || v2l_rscan == 1 || v2l_n == 0 || v2lu_keep() == 0 {
        return 0;
    }
    v2lu_cn = 0;
    if v2lu_ready == 0 || v2lu_stale == 1 || v2l_veiled == 1 || v2l_n > V2L_LCAP {
        return 0;
    }
    let l = 0;
    while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
        v2lu_cids[l] = v2l_id(l);
        l = l + 1;
    }
    v2lu_cna = v2lu_na;
    v2lu_cns = v2lu_ns;
    v2lu_cac = 0;
    if v2lu_ac == 1 {
        v2lu_cac = 1;
    }
    v2lu_csc = 0;
    if v2lu_sc == 1 {
        v2lu_csc = 1;
    }
    v2lu_cn = wadd(v2l_n, 1);
    return 0;
}

// A reader's view of n layers (the control page's ids) right after its
// reset: when they start with the carry's layers less its oldest k, those
// are this process's layers again (v2l_n of them) with the carried union
// less the k (v2lu_drop); the caller appends the rest. 0, or 1 (nothing
// taken: the union is built again from every layer).
fn v2lu_take(n: u64) -> u64 {
    let cn = wsub(v2lu_cn, 1);
    if v2lu_cn == 0 {
        return 1;
    }
    v2lu_cn = 0;
    if cn == 0 || cn > V2L_LCAP || n == 0 || n > V2L_LCAP || v2l_n != 0 {
        return 1;
    }
    let f = v2l_cr(V2L_IDS);
    let k = 0;
    while k < cn && k < V2L_LCAP && v2lu_cids[k] != f fuel V2L_LCAP {
        k = k + 1;
    }
    if k >= cn || wsub(cn, k) > n {
        v2lu_kmiss = wadd(v2lu_kmiss, 1);
        return 1;
    }
    let m = wsub(cn, k);
    if m > V2L_LCAP {
        return 1;
    }
    let i = 0;
    while i < m && i < V2L_LCAP fuel V2L_LCAP {
        let q = wadd(k, i);
        if q >= V2L_LCAP {
            return 1;
        }
        if v2lu_cids[q] != v2l_cr(V2L_IDS + 8 * i) {
            v2lu_kmiss = wadd(v2lu_kmiss, 1);
            return 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < m && i < V2L_LCAP fuel V2L_LCAP {
        v2l_set_id(i, v2l_cr(V2L_IDS + 8 * i));
        i = i + 1;
    }
    v2l_n = m;
    if v2lu_cna > V2LU_CAP || v2lu_cns > V2LU_CAP {
        return v2l_halt(V2L_HALT + 1);
    }
    v2lu_na = v2lu_cna;
    v2lu_ns = v2lu_cns;
    v2lu_ac = 0;
    if v2lu_cac == 1 {
        v2lu_ac = 1;
    }
    v2lu_sc = 0;
    if v2lu_csc == 1 {
        v2lu_sc = 1;
    }
    v2lu_stale = 0;
    v2lu_drop(k);
    return 0;
}

// The union, over the layers it was built from, less the oldest k of them
// (this process's layers are the rest by now, moved down by k): their
// references filtered out in place, the rest renumbered, and each kept
// account's wipe bit worked out again (v2lu_wbit).
fn v2lu_drop(k: u64) -> u64 {
    let t0 = v2r_ns();
    let a = v2lu_ac;
    let x = 0;
    let y = 0;
    while x < v2lu_na && x < V2LU_CAP fuel V2LU_CAP {
        let r = v2lu_rd(a, x);
        let l = (r >> 32) & 0xFFFF;
        if l >= k {
            let nl = l - k;
            let j = r & 0xFFFFFFFF;
            let w = r & V2LU_W;
            if w != 0 && v2l_canary != 6 {
                w = v2lu_wbit(nl, j);
            }
            v2lu_wr(a, y, (nl << 32) | j | w);
            v2lu_pmv(a, x, y);
            y = wadd(y, 1);
        }
        x = x + 1;
    }
    if y > V2LU_CAP {
        return v2l_halt(V2L_HALT + 1);
    }
    v2lu_na = y;
    let sb = 2 + v2lu_sc;
    x = 0;
    y = 0;
    while x < v2lu_ns && x < V2LU_CAP fuel V2LU_CAP {
        let r = v2lu_rd(sb, x);
        let l = (r >> 32) & 0xFFFF;
        if l >= k {
            v2lu_wr(sb, y, ((l - k) << 32) | (r & 0xFFFFFFFF));
            v2lu_pmv(sb, x, y);
            y = wadd(y, 1);
        }
        x = x + 1;
    }
    if y > V2LU_CAP {
        return v2l_halt(V2L_HALT + 1);
    }
    v2lu_ns = y;
    v2lu_kdrops = wadd(v2lu_kdrops, 1);
    v2lu_kns = wadd(v2lu_kns, wsub(v2r_ns(), t0));
    return 0;
}

// The wipe bit of account entry j of layer l: set when it, or the same
// account in a layer below it, wiped the owner (v2lu_add's, over the
// layers this process holds).
fn v2lu_wbit(l: u64, j: u64) -> u64 {
    if l >= V2L_LCAP {
        return v2l_halt(V2L_HALT);
    }
    if v2l_canary == 2 {
        return 0;
    }
    let e = v2l_ae(l, j);
    if (pf_r64(e, V2L_AE, 208) & V2_OP_WIPE) != 0 {
        return V2LU_W;
    }
    v2lu_kws = wadd(v2lu_kws, 1);
    let key = mpt_sl(e, V2L_AE, 0, 32);
    let m = l;
    while m > 0 fuel V2L_LCAP {
        m = m - 1;
        let q = v2l_afind(m, key);
        if q != V2_NONE && (pf_r64(v2l_ae(m, q), V2L_AE, 208) & V2_OP_WIPE) != 0 {
            return V2LU_W;
        }
    }
    return 0;
}

// Every kept prefix against its entry (TL_V2LU_KEEP=2 and TL_V2LU_PFX=2):
// a difference halts (75).
fn v2lu_pcheck() -> u64 {
    if v2lu_pon() == 0 {
        return 0;
    }
    let i = 0;
    while i < v2lu_na && i < V2LU_CAP fuel V2LU_CAP {
        let e = v2lu_ae(v2lu_rd(v2lu_ac, i));
        if v2lu_prd(v2lu_ac, i, 0) != v2lu_p8(mpt_sl(e, V2L_AE, 0, 32)) {
            return v2l_halt(75);
        }
        i = i + 1;
    }
    i = 0;
    while i < v2lu_ns && i < V2LU_CAP fuel V2LU_CAP {
        let r = v2lu_se(v2lu_rd(2 + v2lu_sc, i));
        if v2lu_prd(2 + v2lu_sc, i, 0) != v2lu_p8(mpt_sl(r, V2_SSE, 0, 32)) || v2lu_prd(2 + v2lu_sc, i, 1) != v2lu_p8(mpt_sl(r, V2_SSE, 32, 32)) {
            return v2l_halt(75);
        }
        i = i + 1;
    }
    return 0;
}

// TL_V2LU_KEEP=2's copy of the kept union (two V2LU_B arrays), mapped once.
var v2lu_kready: u64;
@once fn v2lu_kinit() -> u64 {
    if v2lu_kready == 1 {
        return 0;
    }
    v2lu_cka = mpt_block(V2LU_B, 1);
    v2lu_cks = mpt_block(V2LU_B, 1);
    v2lu_kready = 1;
    return 0;
}

// TL_V2LU_KEEP=2: the kept union against one built again from every
// layer, reference for reference; a difference halts (75). The rebuilt
// one is the union after.
fn v2lu_kcheck() -> u64 {
    v2lu_init();
    v2lu_kinit();
    v2lu_pcheck();
    let na = v2lu_na;
    let ns = v2lu_ns;
    if na > V2LU_CAP || ns > V2LU_CAP || v2lu_cka == 0 || v2lu_cks == 0 {
        return v2l_halt(V2L_HALT + 1);
    }
    rlp_copy_from(mpt_sl(v2lu_cka, V2LU_B, 0, V2LU_B), V2LU_B, 0, v2lu_base(v2lu_ac), V2LU_B, 0, wmul(na, 8));
    rlp_copy_from(mpt_sl(v2lu_cks, V2LU_B, 0, V2LU_B), V2LU_B, 0, v2lu_base(2 + v2lu_sc), V2LU_B, 0, wmul(ns, 8));
    v2lu_rebuild();
    if v2lu_na != na || v2lu_ns != ns {
        return v2l_halt(75);
    }
    let i = 0;
    while i < na && i < V2LU_CAP fuel V2LU_CAP {
        if pf_r64(v2lu_cka, V2LU_B, 8 * i) != v2lu_rd(v2lu_ac, i) {
            return v2l_halt(75);
        }
        i = i + 1;
    }
    i = 0;
    while i < ns && i < V2LU_CAP fuel V2LU_CAP {
        if pf_r64(v2lu_cks, V2LU_B, 8 * i) != v2lu_rd(2 + v2lu_sc, i) {
            return v2l_halt(75);
        }
        i = i + 1;
    }
    v2lu_kchecks = wadd(v2lu_kchecks, 1);
    return 0;
}

// The union's account position of haddr hk, or V2_NONE.
@span(hk, 32) fn v2lu_afind(hk: u64) -> u64 {
    v2lu_fresh();
    let lo = 0;
    let hi = v2lu_na;
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let c = 1;
        if v2lu_pon() == 1 {
            let o = v2lu_prd(v2lu_ac, mid, 0);
            let kp = v2lu_p8(hk);
            if o < kp {
                c = 0;
            } else if o > kp {
                c = 2;
            }
        }
        if c == 1 {
            c = pf_cmp(v2lu_ae(v2lu_rd(v2lu_ac, mid)), hk);
        }
        if c == 1 {
            return mid;
        }
        if c == 0 {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return V2_NONE;
}

// v2lu_slo's compare from the prefixes: 0 the reference sorts below
// (hk, lo8), 2 at or above, 3 when the entry must tell.
@span(hk, 32) fn v2lu_pslo(b: u64, x: u64, hk: u64, lo8: u64) -> u64 {
    if v2lu_pon() == 0 {
        return 3;
    }
    let o = v2lu_prd(b, x, 0);
    let kp = v2lu_p8(hk);
    if o < kp {
        return 0;
    }
    if o > kp {
        return 2;
    }
    if v2lu_powner() == 0 || v2lu_pm == 4 {
        return 3;
    }
    if v2lu_prd(b, x, 1) < lo8 {
        return 0;
    }
    return 2;
}

// The first union slot position at or above (hk, hslot first 8 bytes lo8).
@span(hk, 32) fn v2lu_slo(hk: u64, lo8: u64) -> u64 {
    v2lu_fresh();
    let lo = 0;
    let hi = v2lu_ns;
    let it = 0;
    while lo < hi && it < 64 fuel 64 {
        it = it + 1;
        let mid = wadd(lo, wsub(hi, lo) / 2);
        let c = v2lu_pslo(2 + v2lu_sc, mid, hk, lo8);
        if c == 3 {
            let r = v2lu_se(v2lu_rd(2 + v2lu_sc, mid));
            c = pf_cmp(r, hk);
            if c == 1 {
                if v2_k8(mpt_sl(r, V2_SSE, 32, 32)) < lo8 {
                    c = 0;
                } else {
                    c = 2;
                }
            }
        }
        if c == 0 {
            lo = wadd(mid, 1);
        } else {
            hi = mid;
        }
    }
    return lo;
}

// 1 when a layer wiped owner hk since the pages.
@span(hk, 32) fn v2lu_wiped(hk: u64) -> u64 {
    let p = v2lu_afind(hk);
    if p != V2_NONE && (v2lu_rd(v2lu_ac, p) & V2LU_W) != 0 {
        return 1;
    }
    return 0;
}

// 1 when the union answers this process's view as it stands (no layer
// popped or hidden since it was built, and the process keeps one): a
// process forked now may search its copy (node/state_disk2_rd.tl
// sd2r_keep) without rebuilding it.
@total fn v2lu_is_fresh() -> u64 {
    if v2lu_ready == 1 && v2lu_stale == 0 && v2l_rscan == 0 && v2l_veiled == 0 && v2l_off == 0 {
        return 1;
    }
    return 0;
}

// Counters: 0 merges into the union, 1 rebuilds, 2 accounts, 3 slots;
// TL_V2LU_KEEP's 4 drops it took in place, 5 carries a view did not match,
// 6 their time (us), 7 wipe bits searched for in the layers, 8 compares
// with a rebuild (TL_V2LU_KEEP=2), 9 1 when on; TL_V2LU_PFX's 10 compares
// the prefixes decided, 11 those that went to the entries, 12 1 after a
// prefix collision.
@total fn v2lu_stat(i: u64) -> u64 {
    if i == 0 {
        return v2lu_adds;
    }
    if i == 1 {
        return v2lu_rebuilds;
    }
    if i == 2 {
        return v2lu_na;
    }
    if i == 3 {
        return v2lu_ns;
    }
    if i == 4 {
        return v2lu_kdrops;
    }
    if i == 5 {
        return v2lu_kmiss;
    }
    if i == 6 {
        return v2lu_kns / 1000;
    }
    if i == 7 {
        return v2lu_kws;
    }
    if i == 8 {
        return v2lu_kchecks;
    }
    if i == 10 {
        return v2lu_pdec;
    }
    if i == 11 {
        return v2lu_pfall;
    }
    if i == 12 {
        return v2lu_pcoll;
    }
    if v2lu_kmode >= 2 {
        return 1;
    }
    return 0;
}

unitless v2l_off "a switch (1: reads see the pages only), not an offset";
unitless v2l_cr.off "an offset, kept u64: callers pass it constants, which the inliner binds only to a parameter spelled u64 (gen.tl il_pu64), so a unit would change the node code";
