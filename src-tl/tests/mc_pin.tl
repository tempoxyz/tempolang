// mc_pin: v2's reader pins (store/v2_merge.tl v2e_reserve, v2e_hold,
// v2e_advance, v2e_release, v2e_min; v2m_free; store/v2_delta.tl
// v2l_pin_set, v2l_oldest, v2l_minpin, v2l_publish, v2l_reclaim,
// v2l_drop, v2l_view_set; node/state_disk2_rd.tl sd2r_start, sd2r_keep,
// sd2r_advance, sd2r_begin), the real functions at their own lines
// (tests/conc/pin.files), under the model checker (src-tl/tests/mc.tl).
// Three participants:
//
//   p0  the validator L, a reader of the stager's store over its own slot
//       (slot 1, held, at the view it took last): LOPS, digits read left
//       to right: 1 its view moved on (node/state_disk3_stx.tl
//       d3x_advance: sd2r_advance); 2 a forked reader as
//       tests/d3xe_seam.tl dz_rdfork makes one (d3_xe_reserve's
//       v2e_reserve, the fork, wait4 of the child, v2e_release); 3 the
//       same fork with L going on (a build child's: d3c_arm ... d3c_park);
//       4 the wait4 and release of 3's child; 5 the child's slot released
//       without the wait4, once the child holds it (node/state_disk3_stx.tl
//       d3x_r3_fork's release of an old worker's slot after its reap gave
//       up: R3UNR).
//   p1  the forked readers, one per fork, each started at L's fork with
//       L's private state (its view: generation, index, layers, v2l_next)
//       as the fork copies it, its pid a new one (a reaped reader's pin is
//       one v2l_minpin clears): node/state_disk3_rd.tl d3r_start's steps
//       (v2e_finonly 1, d3r_scan's v2l_rd_scan, then sd2r_start, or with KEEP 1
//       sd2r_keep: the inherited view), then NRD reads (sd2r_begin, then
//       every layer of its view and every page of its generation).
//   p2  the stager S, the owner of the shared regions: SOPS, digits read
//       left to right: 1 a block finalized (store/v2_delta.tl v2l_write's
//       steps: v2l_reclaim, the layer's bytes at the ring's head, its
//       table entry, the id appended, v2l_publish); 2 a merge of every
//       finalized layer and its adoption (store/v2_merge.tl v2m_adopt's
//       steps: its pages written from the free list, v2e_min, v2m_free,
//       v2_gen, v2l_drop, the adoptions' count).
//
// The store is a model. Pages 3..11 (0..2 are the superblocks' and never
// freed: v2m_free); each generation names two pages, a merge writes both
// from the free list's end and tags each with its generation (data words,
// race-checked). Generation 1 names pages 3 and 4; 5..11 are free.
// A layer's bytes are one data word (its tag) at ring offset
// 4096 (id + 1), a page of its own, so a punch (os_punch) zeroes the
// layers whose page lies inside it. At the start the stager holds layer 2
// (finalized, published: layers 0 and 1 were merged into generation 1),
// and L's view is generation 1 with LV layers (LV 0: taken before layer 2
// was published, as after a restart's settle).
//
// Checks (mc: error assert, code):
//   1  a reader read a layer of its view whose bytes the ring freed
//      (punched: zeros) or reused
//   2  a reader read a page of its view's generation that a merge freed
//      and wrote again
//   3  v2_rd_load (the index of a generation a view advance takes) read
//      such a page
//   4  the stager merged a layer whose bytes were freed (disk3's
//      v2_merge 115 / 116: a merged layer that is not the one finalized)
//   5  v2m_free failed
//   6  a reader's slot was refused (v2e_hold), or sd2r_keep kept nothing
//   12 past the model's pages or layers
//   6xx v2_halt
//
// NXL is L's own v2l_next: a process that is not the shared regions'
// owner never moves it (store/v2_delta.tl v2l_write runs in the owner
// only), so in the validator it stays where it was at the stager's fork
// (0 here: before any layer); NXL 3 is the stager's current one (a pin
// at the view's oldest layer, as v2e_advance takes from the control page).
//
// CAN: 3 v2l_canary 3 (v2l_minpin sees no pin: the ring frees layers a
// reader holds), 5 v2w_canary 5 (v2m_free frees every page the new
// superblock does not name, pinned or not). Both are the real code's own
// canaries.
//
// The stores go through x86-TSO store buffers (a slot's or a pin's words
// reach memory when the schedule flushes them; the fork, like the
// madvise of a punch, drains its caller's), and every load of a slot, a
// pin or the published view is a scheduling point.
//
// Not modelled: the merge child as a process of its own (S writes the
// merge's pages in line, at its own steps, between the readers' steps:
// what the readers see is the same), the delta's pending layer and kept
// unfinalized layers, the layer union (v2lu_*: R reads the layers one by
// one, as with v2l_rd_scan), the index's own pages (a generation's two
// pages stand for its index, meta chain and tries), v2_rd_bad's retry of a
// read that met a freed page (any such read fails the run), and
// v2l_alive's kill(pid, 0) (R is alive until L reaped it: the REAPED
// word). The single-writer check is off: the slot and pin words change
// hands by design (L reserves, R holds and advances, L releases; S clears
// a dead process's pin).

enum V2On {
    Off,
    On,
}
enum Sd2rHold {
    Free,
    Held,
}
const V2_HALT = 93;
const V2_NONE = 18446744073709551615;
const V2_FLCAP = 67108864;
const V2_PSET = 8388608;
var v2_gen: u64;
var v2_np: u64;
@range(67108865) var v2_nfl: u64;
var v2_pset: u64;
var v2w_canary: u64;
@range(67108865) var v2m_nrt: u64;
@range(4097) var v2l_n: u64;
@range(4097) var v2l_fin: u64;
var v2lu_na: u64;
var v2lu_ns: u64;

const MD_NP = 12;                   // pages (0..2 never freed)
const MD_NG = 8;                    // generations
const MD_NL = 16;                   // layer ids
const SY_FORK = 0;                  // forks L made
const SY_DONE = 8;                  // forked readers that read everything
const SY_REAPED = 16;               // forked readers L reaped
const SY_HELD = 24;                 // forked readers that hold their slot
const LPID = 100;
const RPID = 101;
const SPID = 102;

var md_pid: u64;                    // this participant's pid (v2l_getpid)
var md_sy: u64;                     // the fork, done and reaped words (shared)
var md_pg: u64;                     // the pages' words (data)
var md_gp: u64;                     // per generation its two pages, then their tags (data)
var md_ar: u64;                     // per layer id its bytes' word (data)
var md_hd: u64;                     // L's private state as R's fork copies it (raw)
var md_fl: [u64; 16];               // the stager's free list
var md_sops: u64;
var md_lops: u64;
var md_lv: u64;
var md_nxl: u64;
var md_keep: u64;
var md_nrd: u64;
var md_rslot: u64;                  // L: its forked reader's slot
var md_nfk: u64;                    // L: forks so far; R: forks it has taken
var md_clk: u64;

@trusted("mc harness: a layer's tag") fn md_lt(id: u64) -> u64 {
    return wadd(5000, id);
}

@trusted("mc harness: a merge's page tag") fn md_pt(g: u64, j: u64) -> u64 {
    return wadd(wmul(g, 100), j + 1);
}

// ---- the store's helpers the kept code calls ----

@trusted("mc harness: store/mpt.tl mpt_sl: base + off, the range checked against n") @span(base, n, return, k) fn mpt_sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off {
        exit(96);
    }
    return base + off;
}
@trusted("mc harness: store/pages.tl's pf_w64 on private buffers (the shared words' calls are loads and stores in the copies)") fn pf_w64(p: u64, n: u64, i: u64, v: u64) -> u64 {
    if i > n || n - i < 8 {
        exit(96);
    }
    store64(p + i, v);
    return 0;
}
@trusted("mc harness: store/pages.tl's pf_r64 on private buffers") fn pf_r64(p: u64, n: u64, i: u64) -> u64 {
    if i > n || n - i < 8 {
        exit(96);
    }
    return load64(p + i);
}
@trusted("mc harness: the epoch table is mapped by the setup") @span(return, n) fn v2wd_shm(n: u64) -> u64 { return xo_map(n, XO_POP); }
// store/v2_delta.tl v2l_at: the ring is not mapped (a punch is the
// model's, md_punch), so its addresses are only v2l_ar + off
@trusted("mc harness: the ring's address of off, never dereferenced (md_punch takes it back to an offset)") fn v2l_at(off: u64, n: u64) -> u64 {
    if off > V2L_ARB || n > V2L_ARB - off {
        exit(V2L_HALT);
    }
    return v2l_ar + off;
}
@trusted("mc harness: a torn view's nap") fn v2wd_nap(us: u64) -> u64 { return mc_yield(0); }
@trusted("mc harness: the participant's pid") fn v2l_getpid() -> u64 { return md_pid; }
// kill(pid, 0): the k-th forked reader (pid RPID + k) is gone once L
// reaped it
@trusted("mc harness: model of store/v2_delta.tl v2l_alive") fn v2l_alive(pid: u64) -> u64 {
    if pid > RPID && pid <= RPID + 16 && mc_hld(md_sy + SY_REAPED) >= pid - RPID {
        return 0;
    }
    return 1;
}
@trusted("mc harness: stub (the union)") fn v2lu_add(a: u64) -> u64 { return 0; }
@trusted("mc harness: stub (the union)") fn v2lu_rebuild() -> u64 { return 0; }
@trusted("mc harness: stub (the union is fresh)") fn v2lu_is_fresh() -> u64 { return 1; }
@trusted("mc harness: stub (no iterator is open)") fn v2l_it_drop() -> u64 { return 0; }
@trusted("mc harness: stub") fn v2_rd_on() -> u64 { return 0; }
@trusted("mc harness: stub") fn v2_rd_index_only() -> u64 { return 0; }
@trusted("mc harness: stub") fn v2_rd_clear() -> u64 { return 0; }
@trusted("mc harness: stub (no read met a freed page: such a read fails the run)") fn v2_rd_bad() -> u64 { return 0; }
@trusted("mc harness: stub (the shared index is off)") fn v2sx_view_ready() -> u64 { return 1; }
@trusted("mc harness: stub (TL_V2_RDCH is off: whether the pin held is never asked)") fn v2rc_pin_was(w: u64, rg: u64) -> u64 { return 0; }
@trusted("mc harness: a clock") fn r3s_now() -> u64 {
    md_clk = md_clk + 1;
    return md_clk;
}
@trusted("mc harness: model") fn v2_halt(code: u64) -> ! { mc_fail(600 + code % 100, code, 0); mc_exit_now(96); return 0; }
@trusted("mc harness: the stager's free list") fn v2_pl(t: u64, i: u64) -> u64 {
    if i >= 16 {
        mc_fail(12, i, 0);
        return 0;
    }
    return md_fl[i];
}
@trusted("mc harness: the stager's free list") fn v2_plw(t: u64, i: u64, p: u64) -> u64 {
    if i >= 16 {
        mc_fail(12, i, 0);
        return 0;
    }
    md_fl[i] = p;
    return 0;
}

// os_punch over the ring: the layers whose page lies inside it lose their
// bytes (MADV_REMOVE: zeros).
@trusted("mc harness: model of lib/os.tl os_punch on the layer ring") fn md_punch(q: u64, len: u64) -> u64 {
    // madvise: a syscall, the stager's stores drained first
    mc_fence(0);
    let off = q - v2l_ar;
    let id = 0;
    while id < MD_NL fuel 16 {
        let s = wmul(id + 1, 4096);
        if s >= off && wadd(s, 4096) <= wadd(off, len) {
            mc_hst(md_ar + 8 * id, 0);
        }
        id = id + 1;
    }
    return 0;
}

// v2_rd_load(g): the index of generation g read from its pages.
@trusted("mc harness: model of store/v2.tl v2_rd_load") fn v2_rd_load(g: u64) -> u64 {
    if g >= MD_NG {
        mc_fail(12, g, 0);
        return 1;
    }
    md_rpages(g, 3);
    v2_gen = g;
    return 0;
}

// Generation g's pages, each holding what its merge wrote (else check c).
@trusted("mc harness: a reader's page reads") fn md_rpages(g: u64, c: u64) -> u64 {
    let j = 0;
    while j < 2 fuel 2 {
        let p = mc_hld(md_gp + 8 * (2 * g + j));
        let t = mc_hld(md_gp + 8 * (2 * MD_NG + 2 * g + j));
        if p >= MD_NP {
            mc_fail(12, p, g);
            return 0;
        }
        let v = mc_hld(md_pg + 8 * p);
        if v != t {
            mc_fail(c, p, v);
        }
        j = j + 1;
    }
    return 0;
}

// ---- the stager ----

// A block finalized: store/v2_delta.tl v2l_write's steps as the stager
// runs them (v2_finalize_given).
@trusted("mc harness: model of store/v2_delta.tl v2l_write") fn md_write() -> u64 {
    v2l_reclaim();
    let id = v2l_next;
    if id >= MD_NL {
        mc_fail(12, id, 0);
        return 0;
    }
    mc_hst(md_ar + 8 * id, md_lt(id));
    let t = v2l_tpid(id);
    pf_w64(t, V2L_TE, 80, id);
    pf_w64(t, V2L_TE, 88, wmul(id + 1, 4096));
    v2l_hw = wmul(id + 2, 4096);
    v2l_next = id + 1;
    if v2l_n >= MD_NL || v2l_fin >= MD_NL {
        mc_fail(12, v2l_n, 0);
        return 0;
    }
    v2l_set_id(v2l_n, id);
    v2l_n = v2l_n + 1;
    v2l_fin = v2l_fin + 1;
    v2l_publish();
    return 0;
}

// A merge of every finalized layer and its adoption (store/v2_merge.tl
// v2m_merge in the child, v2m_adopt in the stager).
@trusted("mc harness: model of store/v2_merge.tl's merge and v2m_adopt") fn md_merge() -> u64 {
    let k = v2l_fin;
    if k == 0 {
        return 0;
    }
    // the merge reads its layers
    let l = 0;
    while l < k && l < MD_NL fuel 16 {
        let id = v2l_id(l);
        let v = mc_hld(md_ar + 8 * id);
        if v != md_lt(id) {
            mc_fail(4, id, v);
        }
        l = l + 1;
    }
    let gold = v2_gen;
    let g = gold + 1;
    if g >= MD_NG || v2_nfl < 2 {
        mc_fail(12, g, v2_nfl);
        return 0;
    }
    // its pages, from the free list's end
    let j = 0;
    while j < 2 fuel 2 {
        v2_nfl = v2_nfl - 1;
        let p = v2_pl(0, v2_nfl);
        if p < 3 || p >= MD_NP {
            mc_fail(12, p, g);
            return 0;
        }
        mc_hst(md_pg + 8 * p, md_pt(g, j));
        mc_hst(md_gp + 8 * (2 * g + j), p);
        mc_hst(md_gp + 8 * (2 * MD_NG + 2 * g + j), md_pt(g, j));
        j = j + 1;
    }
    // the adoption: the pages the new superblock names, the free list
    let emin = v2e_min(g);
    store8(v2_pset, 0);
    j = 0;
    while j < 2 fuel 2 {
        let p = mc_hld(md_gp + 8 * (2 * g + j));
        store8(v2_pset, load8(v2_pset) | (1 << (p % 8)));
        j = j + 1;
    }
    if v2m_free(gold, emin) != 0 {
        mc_fail(5, g, emin);
    }
    v2_gen = g;
    v2l_drop(k);
    v2l_publish();
    mc_hst(v2e_tab, wadd(mc_hld(v2e_tab), 1));
    return 0;
}

@trusted("mc harness: the stager") fn md_stager() -> u64 {
    md_pid = SPID;
    let o = md_sops;
    let it = 0;
    while it < 12 fuel 12 {
        let d = md_digit(o, it);
        if d == 99 {
            break;
        }
        if d == 1 {
            md_write();
        } else if d == 2 {
            md_merge();
        }
        it = it + 1;
    }
    return 0;
}

// The i-th digit of x from the left (99 past the last).
@trusted("mc harness: arguments") fn md_digit(x: u64, i: u64) -> u64 {
    let n = 0;
    let y = x;
    while y > 0 fuel 20 {
        n = n + 1;
        y = y / 10;
    }
    if i >= n {
        return 99;
    }
    let k = n - 1 - i;
    y = x;
    while k > 0 fuel 20 {
        y = y / 10;
        k = k - 1;
    }
    return y % 10;
}

// ---- the validator ----

// The fork: what R's copy of L's memory holds (its view), then the fork's
// full barrier.
@trusted("mc harness: the fork of node/d3xe_seam.tl dz_rdfork (r3s_fork)") fn md_fork(slot: u64) -> u64 {
    store64(md_hd, v2_gen);
    store64(md_hd + 8, v2e_rgen);
    store64(md_hd + 16, v2l_n);
    store64(md_hd + 24, v2l_fin);
    store64(md_hd + 32, v2l_next);
    store64(md_hd + 40, slot);
    store64(md_hd + 48, sd2r_adopt);
    let l = 0;
    while l < v2l_n && l < MD_NL fuel 16 {
        store64(md_hd + 64 + 8 * l, v2l_id(l));
        l = l + 1;
    }
    md_nfk = md_nfk + 1;
    mc_fence(0);
    mc_hst(md_sy + SY_FORK, md_nfk);
    mc_wake(0, md_sy + SY_FORK, 1);
    return 0;
}

// wait4 of the child, then its slot released (dz_rdfork; d3c_reaped).
@trusted("mc harness: dz_wait and the release after it") fn md_reap() -> u64 {
    let it = 0;
    while it < 1000 fuel 1000 {
        let d = mc_hld(md_sy + SY_DONE);
        if d >= md_nfk {
            break;
        }
        mc_wait(0, md_sy + SY_DONE, d, 0);
        it = it + 1;
    }
    v2e_release(md_rslot);
    mc_hst(md_sy + SY_REAPED, md_nfk);
    return 0;
}

@trusted("mc harness: the validator") fn md_val() -> u64 {
    md_pid = LPID;
    v2l_pid = SPID;
    v2_gen = 1;
    v2e_rgen = 1;
    v2l_n = 0;
    v2l_fin = 0;
    if md_lv == 1 {
        v2l_n = 1;
        v2l_fin = 1;
        v2l_set_id(0, 2);
    }
    v2l_next = md_nxl;
    v2l_rscan = V2lRscan.Scan;
    sd2r_on = Sd2rRole.Reader;
    sd2r_slot_id = 1;
    sd2r_adopt = 1;
    let it = 0;
    while it < 12 fuel 12 {
        let d = md_digit(md_lops, it);
        if d == 99 {
            break;
        }
        if d == 1 {
            sd2r_advance();
        } else if d == 2 || d == 3 {
            // tests/d3xe_seam.tl dz_rdfork: d3_xe_reserve, the fork
            let s = v2e_reserve();
            if s == 0 {
                mc_fail(6, 0, 0);
                return 0;
            }
            md_rslot = s;
            md_fork(s);
            if d == 2 {
                md_reap();
            }
        } else if d == 4 {
            md_reap();
        } else if d == 5 {
            // the reader's slot released while it still reads (node/
            // state_disk3_stx.tl d3x_r3_fork after its reap's 10 s: R3UNR):
            // once it holds the slot
            let h = 0;
            let w = 0;
            while w < 1000 fuel 1000 {
                h = mc_hld(md_sy + SY_HELD);
                if h >= md_nfk {
                    break;
                }
                mc_wait(0, md_sy + SY_HELD, h, 0);
                w = w + 1;
            }
            v2e_release(md_rslot);
        }
        it = it + 1;
    }
    return 0;
}

// ---- the forked reader ----

// Every layer of the view, newest first, and every page of its generation.
@trusted("mc harness: a reader's reads (node/state_disk3_rd.tl d3_read's misses through the store)") fn md_read() -> u64 {
    sd2r_begin();
    let l = v2l_n;
    while l > 0 fuel 16 {
        l = l - 1;
        let id = v2l_id(l);
        if id >= MD_NL {
            mc_fail(12, id, 0);
            return 0;
        }
        let v = mc_hld(md_ar + 8 * id);
        if v != md_lt(id) {
            mc_fail(1, id, v);
        }
    }
    return md_rpages(v2_gen, 2);
}

// The k-th forked reader (k from 1), a process of its own: it starts at
// L's k-th fork with L's memory, reads, and is done.
@trusted("mc harness: the forked readers, one after the other") fn md_readers(n: u64) -> u64 {
    let k = 1;
    while k <= n && k < 8 fuel 8 {
        md_reader(k);
        k = k + 1;
    }
    return 0;
}

@trusted("mc harness: the forked reader") fn md_reader(k: u64) -> u64 {
    let f = 0;
    let it = 0;
    while it < 1000 fuel 1000 {
        f = mc_hld(md_sy + SY_FORK);
        if f >= k {
            break;
        }
        mc_wait(0, md_sy + SY_FORK, f, 0);
        it = it + 1;
    }
    // the fork's copy of L's memory
    md_pid = RPID + k;
    sd2r_held = Sd2rHeld.Moved;
    sd2r_hold = Sd2rHold.Free;
    sd2r_sxt0 = 0;
    v2e_finonly = V2eView.All;
    v2l_pid = SPID;
    v2_gen = load64(md_hd);
    v2e_rgen = load64(md_hd + 8);
    let hn = load64(md_hd + 16);
    let hf = load64(md_hd + 24);
    v2l_n = 0;
    v2l_fin = 0;
    if hn <= MD_NL && hf <= hn {
        v2l_n = hn;
        v2l_fin = hf;
    }
    v2l_next = load64(md_hd + 32);
    let slot = load64(md_hd + 40);
    sd2r_adopt = load64(md_hd + 48);
    let l = 0;
    while l < v2l_n && l < MD_NL fuel 16 {
        v2l_set_id(l, load64(md_hd + 64 + 8 * l));
        l = l + 1;
    }
    sd2r_on = Sd2rRole.Reader;
    sd2r_slot_id = 1;
    // node/state_disk3_rd.tl d3r_start
    v2e_finonly = V2eView.FinOnly;
    if md_keep == 1 {
        if sd2r_keep(slot) != 1 {
            mc_fail(6, slot, 1);
            return 0;
        }
    } else {
        sd2r_on = Sd2rRole.Owner;
        v2l_rscan = V2lRscan.Scan;
        sd2r_start(slot);
    }
    mc_hst(md_sy + SY_HELD, k);
    mc_wake(0, md_sy + SY_HELD, 1);
    let r = 0;
    while r < md_nrd && r < 4 fuel 4 {
        md_read();
        r = r + 1;
    }
    mc_hst(md_sy + SY_DONE, k);
    mc_wake(0, md_sy + SY_DONE, 1);
    return 0;
}

// ---- the run ----

@trusted("mc harness: the run root's setup: the store after generation 1's adoption, layer 2 finalized and published") fn mch_setup() -> u64 {
    md_sy = xo_map(4096, XO_POP);
    md_pg = xo_map(4096, XO_POP);
    md_gp = xo_map(4096, XO_POP);
    md_ar = xo_map(4096, XO_POP);
    md_hd = xo_map(4096, XO_POP);
    v2e_tab = xo_map(V2E_TB, XO_POP);
    v2l_ctl = xo_map(V2L_CB, XO_POP);
    v2l_tab = xo_map(V2L_TB, XO_POP);
    v2l_ar = 1099511627776;
    // generation 1: pages 3 and 4; 5..11 free
    store64(md_pg + 8 * 3, md_pt(1, 0));
    store64(md_pg + 8 * 4, md_pt(1, 1));
    store64(md_gp + 8 * 2, 3);
    store64(md_gp + 8 * 3, 4);
    store64(md_gp + 8 * (2 * MD_NG + 2), md_pt(1, 0));
    store64(md_gp + 8 * (2 * MD_NG + 3), md_pt(1, 1));
    let f = 0;
    while f < 7 fuel 7 {
        md_fl[f] = 5 + f;
        f = f + 1;
    }
    v2_nfl = 7;
    v2_np = MD_NP;
    v2_pset = xo_map(V2_PSET, 0);
    v2m_b = xo_map(V2M_BMB, 0);
    v2m_rt = xo_map(V2M_RTB, 0);
    v2m_nrt = 0;
    v2_gen = 1;
    // the ring: layers 0 and 1 merged (their table entries stay), layer 2
    // finalized and published
    let id = 0;
    while id < 3 fuel 3 {
        let t = v2l_tpid(id);
        pf_w64(t, V2L_TE, 80, id);
        pf_w64(t, V2L_TE, 88, wmul(id + 1, 4096));
        id = id + 1;
    }
    store64(md_ar + 8 * 2, md_lt(2));
    v2l_pid = SPID;
    md_pid = SPID;
    v2l_n = 1;
    v2l_fin = 1;
    v2l_set_id(0, 2);
    v2l_next = 3;
    v2l_hw = wmul(4, 4096);
    v2l_pz = wmul(3, 4096);
    v2l_lo = v2l_pz;
    v2l_r0p = 2;
    v2l_ready = V2lReady.Ready;
    v2l_publish();
    // one adoption so far; L's slot (1) held at generation 1, its layers
    // pinned from id 2 (the oldest its view's publish named)
    store64(v2e_tab, 1);
    store64(v2e_tab + 64, 2);
    store64(v2e_tab + 72, 1);
    store64(v2l_ctl + V2L_PINS, 3);
    store64(v2l_ctl + V2L_PINS + 8, LPID);
    mc_shared(md_sy, 64);
    mc_shared(v2e_tab, V2E_TB);
    mc_shared(v2l_ctl, V2L_CB);
    mc_data(md_pg, 8 * MD_NP);
    mc_data(md_gp, 8 * 4 * MD_NG);
    mc_data(md_ar, 8 * MD_NL);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 3;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return md_val();
    }
    if p == 1 {
        // a reader for each fork L makes
        let nf = 0;
        let i = 0;
        while i < 12 fuel 12 {
            let d = md_digit(md_lops, i);
            if d == 2 || d == 3 {
                nf = nf + 1;
            }
            i = i + 1;
        }
        return md_readers(nf);
    }
    return md_stager();
}

// mc_pin SOPS LOPS LV NXL KEEP NRD PB RUNS CAN SHOW
@trusted("mc harness: the arguments, the exploration") fn md_main() -> u64 {
    md_sops = mv_argnum(1, 1);
    md_lops = mv_argnum(2, 2);
    md_lv = mv_argnum(3, 0);
    md_nxl = mv_argnum(4, 0);
    md_keep = mv_argnum(5, 0);
    md_nrd = mv_argnum(6, 1);
    let pb = mv_argnum(7, 1);
    let runs = mv_argnum(8, 1000000);
    let can = mv_argnum(9, 0);
    mc_set_show(mv_argnum(10, 0));
    if md_lv > 1 || md_keep > 1 || md_nrd > 4 {
        return 2;
    }
    if can == 3 {
        v2l_canary = 3;
    }
    if can == 5 {
        v2w_canary = 5;
    }
    if can == 14 || can == 15 {
        // 14: v2l_canary 4 (an empty view pins the private v2l_next), 15:
        // v2l_canary 5 (a reclaim frees backwards)
        v2l_canary = can - 10;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, 0, 0);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(5);
    }
    return r;
}

fn main() -> u64 {
    return md_main();
}
