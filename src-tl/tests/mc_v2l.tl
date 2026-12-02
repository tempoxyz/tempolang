// mc_v2l: model checker for datadir v2's delta-layer reclaim and reader
// pin/advance x86-TSO Dekker fence pairs (real store/v2_delta.tl +
// store/v2_merge.tl functions). Settle-to-0 / stale-pin coverage lives in
// mc_pin (src-tl/tests/mc_pin.tl).
//
//   mc_v2l MODE PB RUNS TOUT SW SHOW
//
//   MODE 0 (v2e_advance_lim vs v2l_reclaim fence pair):
//     Starts with layer 0 live (0..8192) and an unpinned fresh reader slot for p1.
//     p0 (owner S): settles layer 0 (v2l_reset), writes live layers 1, 2.
//     p1 (reader L): calls v2e_advance(mv_slot), then verifies none of the
//     layers in its taken view were punched (check 2).
//     Checks: mch_punch never overlaps any live layer (check 1) or any layer
//     currently held by reader p1 (check 2).
//
//   MODE 1 (v2e_advance_gen vs v2l_publish + v2e_min fence pair):
//     Starts at generation 1 with an unpinned fresh reader slot for p1.
//     p0 (owner S): adopts gen 2 (v2_gen = 2; v2l_publish), then adopts gen 3
//     (syscall/fence + v2e_min(3)) and frees gen 1 if emin > 1 (check 4).
//     p1 (reader L): calls v2e_advance_gen(mv_slot); if it takes gen 1, marks
//     gen 1 held and verifies gen 1 was not freed (check 4).

const V2_NONE = 18446744073709551615;
const V2_HALT = 93;
enum V2SlotIt {
    Closed,
    Open,
}
var v2_sit: V2SlotIt;
var v2_gen: u64;

var mv_mode: u64;
var mv_slot: u64;
var mv_sh: u64; // shared bookkeeping: 0..127 punched/freed[id], 128..255 held[id]

@trusted("mc harness: participant pid") fn v2l_getpid() -> u64 {
    return mc_me + 100;
}

@trusted("mc harness: participant liveness") fn v2l_alive(pid: u64) -> u64 {
    if pid < 101 || pid > 104 {
        return 0;
    }
    return mc_alive(pid - 101);
}

@trusted("mc harness: stub") fn v2lu_add(a: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v2lu_rebuild() -> u64 { return 0; }
@trusted("mc harness: stub") fn v2_rd_load(g: u64) -> u64 { return 0; }
@trusted("mc harness: stub (TL_V2_RDCH is off: whether the pin held is never asked)") fn v2rc_pin_was(w: u64, rg: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v2wd_nap(us: u64) -> u64 { mc_pause(0); return 0; }
@trusted("mc harness: stub") fn v2e_init() -> u64 { return 0; }
@trusted("mc harness: halt hook") fn mch_halt(code: u64) -> u64 {
    mc_fail(9, code, 0);
    return 0;
}

// Verify os_punch([x, y)) never overlaps any live layer of S (check 1) or any
// layer currently held by reader L (check 2), and mark punched layers.
@trusted("mc harness: verify os_punch range does not overlap live or held layers") fn mch_punch(x: u64, y: u64) -> u64 {
    mc_fence(0);
    let l = 0;
    while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
        let id = v2l_id(l);
        let t = v2l_tpid(id);
        let s = load64(wadd(t, 88));
        let e = load64(wadd(t, 72));
        if e > s && x < e && y > s {
            mc_fail(1, id, x);
        }
        l = l + 1;
    }
    let id2 = 0;
    while id2 < v2l_next && id2 < 16 fuel 16 {
        let t2 = v2l_tpid(id2);
        let s2 = load64(wadd(t2, 88));
        let e2 = load64(wadd(t2, 72));
        if e2 > s2 && x < e2 && y > s2 {
            store64(wadd(mv_sh, 8 * id2), 1);
            if load64(wadd(mv_sh, 128 + 8 * id2)) != 0 {
                mc_fail(2, id2, x);
            }
        }
        id2 = id2 + 1;
    }
    return 0;
}

@trusted("mc harness: owner writes one 8192B layer") fn mv_write_layer() -> u64 {
    v2l_reclaim();
    let off = v2l_bump(8192);
    if off == V2_NONE {
        mc_fail(3, v2l_next, v2l_hw);
    }
    let id = v2l_next;
    let t = v2l_tpid(id);
    store64(wadd(t, 88), off);
    store64(wadd(t, 72), v2l_hw);
    store64(wadd(t, 80), id);
    v2l_next = wadd(id, 1);
    v2l_set_id(v2l_n, id);
    v2l_n = wadd(v2l_n, 1);
    v2l_fin = v2l_n;
    v2l_publish();
    return id;
}

@trusted("mc harness: setup shared arena, table, control, and epoch table") fn mch_setup() -> u64 {
    let i = 0;
    while i < V2L_CB fuel V2L_CB {
        store64(wadd(v2l_ctl, i), 0);
        i = i + 8;
    }
    i = 0;
    while i < V2L_TB fuel V2L_TB {
        store64(wadd(v2l_tab, i), 0);
        i = i + 8;
    }
    i = 0;
    while i < V2E_TB fuel V2E_TB {
        store64(wadd(v2e_tab, i), 0);
        i = i + 8;
    }
    i = 0;
    while i < 256 fuel 256 {
        store64(wadd(mv_sh, i), 0);
        i = i + 8;
    }
    v2l_pid = 101;
    v2l_pend = 0;
    v2l_pendb = 0;
    v2l_punched = 0;
    v2l_off = 0;
    if v2l_veiled == V2lTop.Veiled {
        v2l_veiled = V2lTop.Shown;
    }
    v2l_rscan = V2lRscan.Scan;
    v2l_canary = 0;
    v2e_finonly = V2eView.All;
    v2e_canary = 0;
    mv_slot = 1;

    if mv_mode == 0 {
        store64(wadd(v2l_tpid(0), 88), 0);
        store64(wadd(v2l_tpid(0), 72), 8192);
        v2_gen = 1;
        v2e_rgen = 1;
        v2l_n = 1;
        v2l_fin = 1;
        v2l_ids[0] = 0;
        v2l_hw = 8192;
        v2l_lo = 0;
        v2l_pz = 0;
        v2l_next = 1;
        v2l_r0p = 0;
        store64(wadd(v2e_tab, 64), 2);
        store64(wadd(v2e_tab, 72), 1);
        store64(wadd(v2l_ctl, V2L_PINS), 0);
        store64(wadd(v2l_ctl, V2L_PINS + 8), 102);
        store64(wadd(v2l_ctl, 8), 1);
        store64(wadd(v2l_ctl, 16), 1);
        store64(wadd(v2l_ctl, 24), 1);
        store64(wadd(v2l_ctl, 48), 0);
        store64(wadd(v2l_ctl, 56), 1);
        store64(wadd(v2l_ctl, V2L_IDS), 0);
    } else {
        v2_gen = 1;
        v2e_rgen = 0;
        v2l_n = 0;
        v2l_fin = 0;
        v2l_hw = 0;
        v2l_lo = 0;
        v2l_pz = 0;
        v2l_next = 0;
        v2l_r0p = 0;
        store64(wadd(v2e_tab, 64), 0);
        store64(wadd(v2e_tab, 72), 1);
        store64(wadd(v2l_ctl, 0), 0);
        store64(wadd(v2l_ctl, 8), 1);
        store64(wadd(v2l_ctl, 16), 0);
        store64(wadd(v2l_ctl, 48), 0);
        store64(wadd(v2l_ctl, 56), 0);
    }

    mc_shared(v2l_ctl, 64);
    mc_shared(wadd(v2l_ctl, V2L_PINS), 64);
    mc_shared(wadd(v2l_ctl, V2L_IDS), 128);
    mc_shared(v2e_tab, 128);
    mc_quiet(v2l_tab, V2L_TB);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

@trusted("mc harness: owner S (p0)") fn mv_owner() -> u64 {
    if mv_mode == 0 {
        v2_gen = wadd(v2_gen, 1);
        v2l_reset();      // settles layer 0: v2l_r0p -> 1
        mv_write_layer(); // id 1 at 8192..16384: v2l_reclaim advances v2l_pz -> 8192
        mv_write_layer(); // id 2 at 16384..24576: v2l_reclaim with id 1 live
        mc_result(v2l_next);
    } else {
        // Adoption of gen 2: publish new view (v2l_ctl+8 = 2, seq bumped)
        v2_gen = 2;
        v2l_publish();
        // Adoption of gen 3: superblock read/syscall drains store buffer,
        // then v2e_min(3) decides whether gen 1's retired pages can be freed.
        mc_fence(0);
        let emin = v2e_min(3);
        if emin > 1 {
            store64(wadd(mv_sh, 8), 1);
            if load64(wadd(mv_sh, 128 + 8)) != 0 {
                mc_fail(4, emin, 0);
            }
        }
        mc_result(v2_gen);
    }
    return 0;
}

@trusted("mc harness: reader L (p1)") fn mv_reader() -> u64 {
    if mv_mode == 0 {
        v2l_next = 0;
        if v2e_advance(mv_slot) == 0 {
            // While L is alive and reading its taken view: mark held, verify not punched,
            // read a layer slot (synchronization point), verify again, then release held.
            let l = 0;
            while l < v2l_n && l < V2L_LCAP fuel V2L_LCAP {
                let id = v2l_id(l);
                if id < 16 {
                    store64(wadd(mv_sh, 128 + 8 * id), 1);
                    if load64(wadd(mv_sh, 8 * id)) != 0 {
                        mc_fail(2, id, 0);
                    }
                    // Simulate reading from the held layer while alive
                    let dummy = v2l_view_seq();
                    if load64(wadd(mv_sh, 8 * id)) != 0 {
                        mc_fail(2, id, 1);
                    }
                    store64(wadd(mv_sh, 128 + 8 * id), 0);
                }
                l = l + 1;
            }
        }
    } else {
        if v2e_advance_gen(mv_slot) == 0 && v2e_rgen == 1 {
            store64(wadd(mv_sh, 128 + 8), 1);
            if load64(wadd(mv_sh, 8)) != 0 {
                mc_fail(4, 1, 0);
            }
            let dummy = v2l_view_seq();
            if load64(wadd(mv_sh, 8)) != 0 {
                mc_fail(4, 1, 1);
            }
            store64(wadd(mv_sh, 128 + 8), 0);
        }
    }
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mv_owner();
    }
    return mv_reader();
}

fn main() -> u64 {
    mv_mode = mv_argnum(1, 0);
    let pb = mv_argnum(2, 1);
    let runs = mv_argnum(3, 10000);
    let tout = mv_argnum(4, 0);
    let sw = mv_argnum(5, 0);
    mc_set_show(mv_argnum(6, 0));
    mc_spin_sync_only(1);
    if runs == 0 {
        runs = 10000;
    }
    v2l_ar = os_shm(V2L_ARB, 4096, 78);
    v2l_tab = os_shm(V2L_TB, 4096, 78);
    v2l_ctl = os_shm(V2L_CB, 4096, 78);
    v2e_tab = os_shm(V2E_TB, 4096, 78);
    mv_sh = os_shm(4096, 4096, 78);
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    return mc_explore(pb, runs, tout, sw);
}
