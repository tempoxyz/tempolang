// mc_v2e: datadir v2's reader pins (store/v2_merge.tl v2e_*: the shared
// epoch table, slot i at 64 + 16 i: its generation + 1 | its state) under
// the model checker (src-tl/tests/mc.tl). The real v2e_reserve, v2e_hold,
// v2e_take, v2e_advance, v2e_release, v2e_reserve_gen and v2e_min run at
// their own lines (tests/conc/v2e.files keeps only them); the store is a
// model with one root page per generation:
//
//   PG[p]    page p's contents: 100 + the generation that wrote it
//   GMAP[g]  generation g's root page
//
// An adoption of generation g (the stager, as store/v2_merge.tl v2m_adopt
// orders it): the merge's write of g's root into a page from the free list
// (else a fresh one), then emin = v2e_min(g), then v2m_free's rule (a page
// retired with tag t is freed once t < emin; the page generation g - 1
// named, no longer named by g, is freed at once when g - 1 < emin, else
// retired with tag g - 1), then the view published under its seqlock
// (v2l_publish), then the adoptions counter (v2e_tab word 0).
//
// Participants:
//   p0  S, the stager: adoptions 2..K (the setup made the first, so L
//       starts one behind) (MODE 1: first releases the r3 worker's
//       slot, at once when TO 1, as d3x_r3_fork goes on after its reap
//       timed out, else once the worker is done)
//   p1  L, the validator: a reader over its own slot (sd2r_begin: when the
//       adoptions counter moved, v2e_advance), it reads its view's root;
//       then v2e_reserve and the fork of a reader (its slot and L's
//       generation handed over), then one more read
//   p2  C, the forked reader: KEEP 1 keeps L's view (sd2r_keep: v2e_hold),
//       KEEP 0 takes the newest (sd2r_start: v2e_hold, v2e_advance); then
//       a read of its view's root
//   p3  W (MODE 1), an r3 worker over a slot from v2e_reserve_gen at
//       generation 0: two reads
//
// HOLE 1: a slot below L's is free when L reserves (the slots r3's restart
// released: d3x_r3_fork's v2e_release of the old workers'), so the
// reader's slot is scanned before L's.
//
// Checks:
//   1  a read of generation g's root that holds another generation's write:
//      a page freed and written again while a pin named g
//   2  v2e_hold refused the reader's slot
// Not modelled: the delta layers and their pins (v2l_pin_set and the view's
// layer words are stubs), the shared index banks, the readers' freed-page
// retry (sd2r_retry: a read of a freed page that the store detects).

var vx_view: u64;                   // the view: 0 seq | 8 generation (shared)
var vx_pg: u64;                     // PG at 0, GMAP at 1024 (shared)
var vx_mb: u64;                     // the fork's hand-over: 0 flag | 8 slot | 16 generation; 64 W done
var vx_mode: u64;
var vx_hole: u64;
var vx_keep: u64;
var vx_k: u64;
var vx_to: u64;
var vx_ls: u64;                     // L's slot
var vx_ws: u64;                     // W's slot
var vx_arg: [u8; 16];
// S's private store state
var ms_root: [u64; 16];             // each generation's root page
var ms_free: [u64; 16];
var ms_nfree: u64;
var ms_ret: [u64; 16];              // retired: page | tag << 32
var ms_nret: u64;
var ms_fresh: u64;

// what the extracted store/v2_merge.tl names from the files not linked
const V2_HALT = 99;
const V2_NONE = 18446744073709551615;
enum V2On {
    Off,
    On,
}
var v2_gen: u64;
var v2l_rd_dummy: u64;

@trusted("mc harness: store/pages.tl's slice: the epoch table's bytes [off, off + n)") @span(return, n) fn mpt_sl(a: u64, len: u64, off: u64, n: u64) -> u64 {
    if off > len || n > len - off {
        exit(97);
    }
    return a + off;
}
@trusted("mc harness: stub (the table is mapped in the setup)") fn v2wd_shm(n: u64) -> u64 { return xo_map(n, XO_POP); }
@trusted("mc harness: a nap the scheduler sees") fn v2wd_nap(us: u64) -> u64 { return mc_yield(0); }
// store/v2_delta.tl: the layer pins and the view's layer words, out of scope
@trusted("mc harness: stub") fn v2l_pin_set(i: u64, idp1: u64, pid: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v2l_pin(i: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v2l_pin_pid(i: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v2l_oldest() -> u64 { return 0; }
@trusted("mc harness: stub") fn v2l_getpid() -> u64 { return mc_me; }
@trusted("mc harness: stub") fn v2l_view_below(n: u64, lim: u64) -> u64 { return n; }
@trusted("mc harness: stub") fn v2l_view_set(n: u64, fin: u64) -> u64 { return 0; }
@trusted("mc harness: stub (TL_V2_RDCH is off: whether the pin held is never asked)") fn v2rc_pin_was(w: u64, rg: u64) -> u64 { return 0; }
// the view under its seqlock: its sequence and its generation (word 1)
@trusted("mc harness: the view's seqlock word") fn v2l_view_seq() -> u64 { return mc_hld(vx_view); }
@trusted("mc harness: the view's words") fn v2l_view_word(i: u64) -> u64 {
    if i == 1 {
        return mc_hld(vx_view + 8);
    }
    return 0;
}
// store/v2.tl v2_rd_load: the generation's index loaded (its pages read)
@trusted("mc harness: model") fn v2_rd_load(g: u64) -> u64 {
    v2_gen = g;
    return 0;
}

// A read of generation g's root (check 1).
@trusted("mc harness: a read of the view's root page") fn vx_read(g: u64) -> u64 {
    if g >= 16 {
        return mc_fail(9, g, 0);
    }
    let p = mc_hld(vx_pg + 1024 + 8 * g);
    let v = mc_hld(vx_pg + 8 * (p & 127));
    if v != 100 + g {
        mc_fail(1, g, v);
    }
    return 0;
}

@trusted("mc harness: the store model's adoption of generation g (v2m_adopt's order)") fn ms_adopt(g: u64) -> u64 {
    // the merge child's write of g's root
    let p = 0;
    if ms_nfree > 0 {
        ms_nfree = ms_nfree - 1;
        p = ms_free[ms_nfree & 15];
    } else {
        p = ms_fresh;
        ms_fresh = ms_fresh + 1;
    }
    mc_hst(vx_pg + 8 * (p & 127), 100 + g);
    mc_hst(vx_pg + 1024 + 8 * (g & 15), p);
    ms_root[g & 15] = p;
    // v2m_adopt: the oldest pinned generation, then v2m_free
    let emin = v2e_min(g);
    let nr = 0;
    let j = 0;
    while j < ms_nret && j < 16 fuel 16 {
        let w = ms_ret[j];
        if (w >> 32) < emin {
            ms_free[ms_nfree & 15] = w & 4294967295;
            ms_nfree = ms_nfree + 1;
        } else {
            ms_ret[nr & 15] = w;
            nr = nr + 1;
        }
        j = j + 1;
    }
    let gold = g - 1;
    let po = ms_root[gold & 15];
    if gold < emin {
        ms_free[ms_nfree & 15] = po;
        ms_nfree = ms_nfree + 1;
    } else {
        ms_ret[nr & 15] = po | (gold << 32);
        nr = nr + 1;
    }
    ms_nret = nr;
    // v2l_publish, then the adoptions counter
    mc_hst(vx_view, 2 * g - 1);
    mc_hst(vx_view + 8, g);
    mc_hst(vx_view, 2 * g);
    mc_hst(v2e_tab, mc_hld(v2e_tab) + 1);
    return 0;
}

@trusted("mc harness: the run root's setup with the real v2e_* code") fn mch_setup() -> u64 {
    v2e_tab = xo_map(4096, XO_POP);
    vx_view = xo_map(4096, XO_POP);
    vx_pg = xo_map(4096, XO_POP);
    vx_mb = xo_map(4096, XO_POP);
    mc_shared(v2e_tab, 4096);
    mc_shared(vx_view, 64);
    mc_shared(vx_pg, 2048);
    mc_shared(vx_mb, 128);
    v2_gen = 0;
    store64(vx_pg, 100);
    store64(vx_pg + 1024, 0);
    ms_root[0] = 0;
    ms_fresh = 1;
    if vx_hole == 1 {
        // an old r3 worker's slot below L's, released by r3's restart
        let d = v2e_reserve();
        vx_ls = v2e_reserve();
        v2e_release(d);
    } else {
        vx_ls = v2e_reserve();
    }
    if vx_mode == 1 {
        vx_ws = v2e_reserve_gen();
    }
    // the stager's first adoption, before the participants run: L starts
    // one adoption behind, as it reads between adoptions (so the race
    // takes one preemption, into the next adoption's scan)
    ms_adopt(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    if vx_mode == 1 {
        return 4;
    }
    return 3;
}

// sd2r_begin: the view moves on once the adoptions counter moved
@trusted("mc harness: L's read") fn ml_begin(seen: u64) -> u64 {
    let a = v2e_adoptions();
    if a != seen {
        v2e_advance(vx_ls);
    }
    vx_read(v2_gen);
    return a;
}

@trusted("mc harness: L, the validator") fn ml_run() -> u64 {
    v2e_rgen = 0;
    // a read of the view it has, from before the setup's adoption of
    // generation 1 (no sd2r_begin between it and the reserve, as
    // d3_xe_reserve has none)
    vx_read(v2_gen);
    let seen = 0;
    // d3_xe_reserve, then the fork: the child inherits L's view
    let cs = v2e_reserve();
    mc_hst(vx_mb + 8, cs);
    mc_hst(vx_mb + 16, v2_gen);
    mc_hst(vx_mb, 1);
    seen = ml_begin(seen);
    return 0;
}

@trusted("mc harness: C, the forked reader (d3_xe_reader, d3r_start)") fn mc_child() -> u64 {
    let it = 0;
    while mc_hld(vx_mb) == 0 && it < 4096 fuel 4096 {
        mc_yield(0);
        it = it + 1;
    }
    let slot = mc_hld(vx_mb + 8);
    v2_gen = mc_hld(vx_mb + 16);
    v2e_rgen = v2_gen;
    if v2e_hold(slot) == 0 {
        return mc_fail(2, slot, 0);
    }
    if vx_keep == 0 {
        v2e_advance(slot);
    }
    vx_read(v2_gen);
    return 0;
}

@trusted("mc harness: W, an r3 worker over its generation slot") fn mw_run() -> u64 {
    v2_gen = 0;
    vx_read(0);
    vx_read(0);
    mc_hst(vx_mb + 64, 1);
    return 0;
}

@trusted("mc harness: S, the stager") fn ms_run() -> u64 {
    if vx_mode == 1 {
        if vx_to == 0 {
            let it = 0;
            while mc_hld(vx_mb + 64) == 0 && it < 4096 fuel 4096 {
                mc_yield(0);
                it = it + 1;
            }
        }
        // d3x_r3_fork: the old workers' slots released
        v2e_release(vx_ws);
    }
    let g = 2;
    while g <= vx_k && g < 8 fuel 8 {
        ms_adopt(g);
        g = g + 1;
    }
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return ms_run();
    }
    if p == 1 {
        return ml_run();
    }
    if p == 2 {
        return mc_child();
    }
    return mw_run();
}

@trusted("the argv intrinsic: at most 12 bytes of argument 1 into the 16-byte vx_arg; its length") fn vx_argv1() -> u64 {
    return argv(1, vx_arg, 0, 12);
}

// mc_v2e pin HOLE KEEP K PB RUNS TOUT        (MODE 0)
// mc_v2e gen TO K PB RUNS TOUT               (MODE 1: W's slot released)
fn main() -> u64 {
    if argc() < 2 || vx_argv1() == 0 {
        return 2;
    }
    let pb = 2;
    let runs = 0;
    let tout = 0;
    if vx_arg[0] == 'p' {
        vx_mode = 0;
        vx_hole = mv_argnum(2, 1);
        vx_keep = mv_argnum(3, 1);
        vx_k = mv_argnum(4, 3);
        pb = mv_argnum(5, 2);
        runs = mv_argnum(6, 0);
        tout = mv_argnum(7, 0);
    } else if vx_arg[0] == 'g' {
        vx_mode = 1;
        vx_to = mv_argnum(2, 1);
        vx_k = mv_argnum(3, 2);
        pb = mv_argnum(4, 2);
        runs = mv_argnum(5, 0);
        tout = mv_argnum(6, 0);
    } else {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    if vx_k < 1 || vx_k > 6 {
        return 2;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    // no single-writer check: a slot changes hands (L reserves it, its reader moves it on)
    let r = mc_explore(pb, runs, tout, 0);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(2);
    }
    return r;
}
