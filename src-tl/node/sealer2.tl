// sealer2.tl: STATE_FILES=disk2's sealer (prefix sl2_), docs/DISK_NODE.md
// 9.7. With TL_V2_SEAL2=1 the node roots no batch itself: a sealer process,
// forked from it, roots each block's staged batch (published as the pending
// layer, store/v2_delta.tl v2_pub_pending) with root workers of its own and
// exports the root and the summary changes it made (store/v2_wal.tl
// v2_seg_export into the shared halves v2_seg_buf); the node keeps the
// block with them (v2_keep_import). The sealer keeps its own kept chain as
// the node's: every keep, pop and finalization of a kept layer the node
// makes reaches it on a shared ring, in order. A finalization from staging
// or an adoption changes the trie table and the pages the tries name, so
// the node forks a new sealer then (and after any keep it rooted itself):
// a fresh fork's tries, kept chain and view are exactly the node's.
// Step 1 (this file): the node waits for each root (no overlap yet), and
// roots a block itself whenever the sealer cannot (lost, refused, no room).
//
// Checked.

const SL2_RING = 256;             // ring entries
const SL2_E = 32;                 // entry: kind @0 | block @8 | half @16 | count @24
const SL2_CB = 8256;              // control 64 | ring SL2_RING * SL2_E
// control: put @0 | taken @8 | root done (entry index + 1) @16 | its export bytes @24
const SL2_WAIT = 2000000000;      // ns the node waits for a root before the sealer is lost

var sl2_on: u64;                  // 0 unset, 1 off, 2 on
var sl2_c: u64;                   // the control page and ring (shared)
var sl2_pid: u64;                 // the sealer (0: none)
var sl2_slot: u64;                // its reader slot (v2e_reserve's id + 1)
var sl2_stale: u64;               // 1: the node's tries moved without it: fork another
var sl2_fgen: u64;                // the node's adoptions at its fork
var sl2_fcom: u64;                // the node's finalizations from staging at its fork
var sl2_k: u64;                   // the node's keeps, finalizations and pops it was told of
var sl2_f: u64;
var sl2_p: u64;
var sl2_h: u64;                   // the half of the last export
var sl2_arm: u64;                 // 1: block sl2_blk's export waits for its keep
var sl2_blk: u64;
var sl2_out: [u8; 32];
// counters
var sl2_roots: u64;
var sl2_imports: u64;
var sl2_falls: u64;
var sl2_forks: u64;
var sl2_waitns: u64;
var sl2_xbytes: u64;
var sl2_timp: u64;                // ns the node spent importing exports
var sl2_eforks: u64;              // sealers forked right after a finalization (sl2_after_final)
var sl2_why: u64;                 // the last refusal's reason (store/v2_wal.tl v2_seg_check)
// The sealer: the blocks of its kept chain, bottom first (its root-ahead
// plans the notes of the block over the top one: v2r_sl_drain), and the
// block of the committed state below them.
var sl2_kbs: [u64; 64];
var sl2_kn: u64;
var sl2_kbase: u64;
var sl2_rw: [u8; 16] = "TL_V2_SEALW=";
var sl2_rwn: u64;
var sl2_sroots: u64;              // the sealer: roots it made
var sl2_ph: [u64; 4];             // the sealer: ns in its roots' phases (v2r_sl_last 12..15)
var sl2_jobs: u64;                // ... and ahead jobs planned (v2r_sl_last 11)
var sl2_bk: [u8; 16] = "TL_V2_SEALB=";
var sl2_batch: u64;               // TL_V2_SEALB: notes the sealer plans at once (0: every drain)
var sl2_slbl: [u8; 128] = "sealer slow root: block us drain/advance+restage/root/export last 0..11 ";

// A sealer root over 300 ms: its split (us) and store/v2_root.tl's record
// of it (v2r_sl_last 0..11: notes, hits, misses by reason, ahead wait ns,
// v2r_roots ns, planning ns, roots this sealer made, no reuse, jobs).
fn sl2_slow(block: u64, t0: u64, t1: u64, t2: u64, t3: u64, t4: u64) -> u64 {
    let i = 0;
    while i < 128 && sl2_slbl[i] != 0 fuel 128 {
        put(sl2_slbl[i]);
        i = i + 1;
    }
    put_num(block);
    put(32);
    put_num(wsub(t1, t0) / 1000);
    put(47);
    put_num(wsub(t2, t1) / 1000);
    put(47);
    put_num(wsub(t3, t2) / 1000);
    put(47);
    put_num(wsub(t4, t3) / 1000);
    let k = 0;
    while k < 12 fuel 12 {
        if k == 0 {
            put(32);
        } else {
            put(47);
        }
        put_num(v2r_sl_last(k));
        k = k + 1;
    }
    put(10);
    flush();
    return 0;
}

// TL_V2_SEALCPU=c (with TL_V2_SEALCPUN=n, default 1): the sealer and the
// root workers it forks are pinned to CPUs c .. c + n - 1 (0: unpinned).
var sl2_cpu0: u64;
var sl2_cpun: u64;
var sl2_ck: [u8; 16] = "TL_V2_SEALCPU=";
var sl2_ck2: [u8; 16] = "TL_V2_SEALCPUN=";
var sl2_mask: [u8; 128];

@trusted("sched_setaffinity(2) of this process to the 128-byte mask sl2_mask") fn sl2_affine() -> u64 {
    return syscall6(203, 0, 128, bufaddr(sl2_mask), 0, 0, 0);
}

fn sl2_pin() -> u64 {
    if sl2_cpu0 == 0 || sl2_cpun == 0 {
        return 0;
    }
    let i = 0;
    while i < 128 fuel 128 {
        sl2_mask[i] = 0;
        i = i + 1;
    }
    let c = 0;
    while c < 1024 fuel 1024 {
        if c >= sl2_cpu0 && wsub(c, sl2_cpu0) < sl2_cpun {
            sl2_mask[c / 8] = sl2_mask[c / 8] | (1 << (c % 8));
        }
        c = c + 1;
    }
    return sl2_affine();
}
var sl2_rdn: u64;                 // the sealer: ring entries read at a root's drain
var sl2_tdrain: u64;              // the sealer: ns in a root's drain, restage, root, export
var sl2_tstage: u64;
var sl2_troot: u64;
var sl2_texp: u64;
var sl2_idn: u64;                 // ... and by the drains while idle

fn sl2_idrain() -> u64 {
    let n = v2r_sl_drain(sl2_upto());
    sl2_idn = wadd(sl2_idn, n);
    if v2r_sl_bad() == 1 {
        // not attached to the node's rings (store/v2_root.tl v2r_sl_attach):
        // a sealer forked from the wrong process; the node forks another
        v2r_exit(97);
    }
    return n;
}
var sl2_lbl: [u8; 128] = "sealer: roots drains/backlog/notes/dropped entries at-root/idle ahead hits/misses epoch-moved 24..29 misses 30..33 ";

// The sealer's line, every 64 roots: its root-ahead's drains, ring backlog,
// notes read and entries the node dropped, and its root's ahead hits and
// misses (store/v2_root.tl v2r_sl_stat, v2r_stat).
fn sl2_report() -> u64 {
    let i = 0;
    while i < 128 && sl2_lbl[i] != 0 fuel 128 {
        put(sl2_lbl[i]);
        i = i + 1;
    }
    put_num(sl2_sroots);
    put(32);
    put_num(v2r_sl_stat(1));
    put(47);
    put_num(v2r_sl_stat(4));
    put(47);
    put_num(v2r_sl_stat(2));
    put(47);
    put_num(v2r_sl_stat(0));
    put(32);
    put_num(sl2_rdn);
    put(47);
    put_num(sl2_idn);
    put(32);
    put_num(v2r_stat(14));
    put(47);
    put_num(v2r_stat(15));
    let k = 24;
    while k < 34 fuel 10 {
        if k == 24 || k == 30 {
            put(32);
        } else {
            put(47);
        }
        put_num(v2r_stat(k));
        k = k + 1;
    }
    // diagnostics: ahead enabled / ok / ready / mapped / mine / workers
    put(32);
    put_num(v2r_ahen);
    put(47);
    put_num(v2r_ah_ok());
    put(47);
    put_num(v2r_ahready);
    put(47);
    put_num(v2r_ahj != 0);
    put(47);
    put_num(v2r_getpid() == v2r_ahpid);
    put(47);
    put_num(v2r_workers());
    // the ring's head as this process sees it, and its mapping's address
    put(32);
    put_num(v2r_rg_head());
    put(47);
    put_num(v2r_rgh0);
    // per root: us in its drain, advance and restage, root, export
    let d = wmul(sl2_sroots, 1000);
    if d == 0 {
        d = 1000;
    }
    put(32);
    put_num(sl2_tdrain / d);
    put(47);
    put_num(sl2_tstage / d);
    put(47);
    put_num(sl2_troot / d);
    put(47);
    put_num(sl2_texp / d);
    // store/v2_root.tl's per root: us waiting for ahead rounds, in
    // v2r_roots, planning (v2r_stat 34, 35, 36)
    put(32);
    put_num(v2r_stat(34) / d);
    put(47);
    put_num(v2r_stat(35) / d);
    put(47);
    put_num(v2r_stat(36) / d);
    // per root: us in plan / round / apply / account (v2r_sl_last 12..15),
    // ahead jobs
    let q = 0;
    while q < 4 fuel 4 {
        if q == 0 {
            put(32);
        } else {
            put(47);
        }
        put_num(sl2_ph[q] / d);
        q = q + 1;
    }
    put(47);
    put_num(wmul(sl2_jobs, 1000) / d);
    // its tail, the highest block it read, its upto, its pid
    put(32);
    put_num(wsub(v2r_rg_head(), v2r_sl_stat(4)));
    put(47);
    put_num(v2r_sl_stat(3));
    put(47);
    put_num(sl2_upto());
    put(47);
    put_num(v2r_getpid());
    put(10);
    flush();
    return 0;
}                 // the sealer's root workers (TL_V2_SEALW, default 3; read at open)

// The sealer: the block whose notes it may plan now (the one built over
// its top kept layer, else over the committed state).
fn sl2_upto() -> u64 {
    if sl2_kn > 0 && sl2_kn <= 64 {
        return wadd(sl2_kbs[sl2_kn - 1], 1);
    }
    return wadd(sl2_kbase, 1);
}

fn sl2_cg(off: u64) -> u64 {
    if sl2_c == 0 || off > SL2_CB - 8 {
        exit(V2R_HALT);
    }
    return pf_r64(sl2_c, SL2_CB, off);
}

fn sl2_cw(off: u64, v: u64) -> u64 {
    if sl2_c == 0 || off > SL2_CB - 8 {
        exit(V2R_HALT);
    }
    return pf_w64(sl2_c, SL2_CB, off, v);
}

// Ring entry i's word w.
fn sl2_eg(i: u64, w: u64) -> u64 {
    return sl2_cg(64 + (i % SL2_RING) * SL2_E + 8 * (w % 4));
}

fn sl2_ew(i: u64, w: u64, v: u64) -> u64 {
    return sl2_cw(64 + (i % SL2_RING) * SL2_E + 8 * (w % 4), v);
}

// At the store's open (state_disk2.tl sb_store_load), before anything
// forks: whether the node roots through a sealer (TL_V2_SEAL2=1), and its
// shared control page. Returns 0 (the split reader's slot, reserved after).
fn sl2_open() -> u64 {
    if sl2_on == 0 {
        sl2_on = 1;
        if v2r_envv(2, 0, 0, 1) == 1 {
            sl2_on = 2;
            sl2_c = v2r_shm(SL2_CB);
            // the node plans no root-ahead: it roots nothing itself, and
            // posts its listed slots to the sealer's ring instead (store/
            // v2_root.tl v2r_rg_post), mapped now, before the sealer forks
            v2r_ah_config(0);
            v2r_rg_init();
        }
    }
    return 0;
}

// 1 when this process is the node and roots through a sealer.
fn sl2_active() -> u64 {
    if sl2_on == 2 && sl2_c != 0 && v2r_getpid() == sd2_pid {
        return 1;
    }
    return 0;
}

// --- the sealer ---

// One ring entry, in the sealer.
fn sl2_do(i: u64) -> u64 {
    let kind = sl2_eg(i, 0);
    let block = sl2_eg(i, 1);
    if kind == 1 {
        let h = sl2_eg(i, 2) % 2;
        let n = 0;
        // the block's every note (the node marked its end before asking)
        let t0 = v2r_ns();
        // noted without planning: the root waits for no round of its own
        // (store/v2_root.tl v2r_sl_drain_np), and builds those few buckets
        sl2_rdn = wadd(sl2_rdn, v2r_sl_drain_np(block));
        let t1 = v2r_ns();
        let t2 = t1;
        let t3 = t1;
        if v2e_advance(sl2_slot) == 0 {
            if v2_stage_pending() == 0 {
                t2 = v2r_ns();
                t3 = t2;
                if v2_root_pending(bufaddr(sl2_out)) == 0 {
                    t3 = v2r_ns();
                    n = v2_seg_export(block, h);
                }
            }
        }
        let t4 = v2r_ns();
        let q = 0;
        while q < 4 fuel 4 {
            sl2_ph[q] = wadd(sl2_ph[q], v2r_sl_last(12 + q));
            q = q + 1;
        }
        sl2_jobs = wadd(sl2_jobs, v2r_sl_last(11));
        if wsub(t4, t0) > 300000000 {
            sl2_slow(block, t0, t1, t2, t3, t4);
        }
        sl2_tdrain = wadd(sl2_tdrain, wsub(t1, t0));
        sl2_tstage = wadd(sl2_tstage, wsub(t2, t1));
        sl2_troot = wadd(sl2_troot, wsub(t3, t2));
        sl2_texp = wadd(sl2_texp, wsub(t4, t3));
        sl2_cw(24, n);
        sl2_cw(16, wadd(i, 1));
        sl2_sroots = wadd(sl2_sroots, 1);
        if (sl2_sroots & 15) == 0 {
            sl2_report();
        }
    } else if kind == 2 {
        v2_keep_mirror(block);
        if sl2_kn < 64 {
            sl2_kbs[sl2_kn] = block;
            sl2_kn = sl2_kn + 1;
        }
        // its view takes the layer the node just kept, so the next block's
        // notes plan over it
        v2e_advance(sl2_slot);
    } else if kind == 3 {
        let k = 0;
        while k < sl2_eg(i, 3) && k < V2U_MAX fuel V2U_MAX {
            v2_pop_mirror();
            if sl2_kn > 0 {
                sl2_kn = sl2_kn - 1;
            }
            k = k + 1;
        }
        v2r_sl_reset();
        v2e_advance(sl2_slot);
    } else if kind == 4 {
        let f = 0;
        while f < sl2_eg(i, 3) && f < V2U_MAX fuel V2U_MAX {
            v2_final_kept_mirror();
            if sl2_kn > 0 {
                sl2_kbase = sl2_kbs[0];
                let j = 1;
                while j < sl2_kn && j < 64 fuel 64 {
                    sl2_kbs[j - 1] = sl2_kbs[j];
                    j = j + 1;
                }
                sl2_kn = sl2_kn - 1;
            }
            f = f + 1;
        }
    }
    return 0;
}

// The sealer process (never returns): it dies with the node.
fn sl2_serve(ppid: u64) -> u64 {
    v2r_pdeath(ppid);
    if v2e_hold(sl2_slot) == 0 {
        v2r_exit(98);
    }
    // the node's root workers are its own: this process starts its own
    v2r_stop();
    // its kept chain is the node's at the fork (store/v2_wal.tl's mirrors)
    let u = v2_unfin();
    if u <= 64 {
        v2k_mk = u;
    } else {
        v2r_exit(98);
    }
    // its kept blocks, and root-ahead on its own root workers (the node's
    // is off: sl2_open)
    sl2_kbase = v2_block();
    let q = 0;
    while q < u && q < 64 fuel 64 {
        sl2_kbs[q] = v2_unfin_block(q);
        q = q + 1;
    }
    sl2_kn = q;
    // pinned before its workers fork (they inherit the mask)
    sl2_pin();
    v2r_sl_config(sl2_rwn);
    v2r_sl_batch(sl2_batch);
    v2r_ahen = 2;
    let idle = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let t = sl2_cg(8);
        if t < sl2_cg(0) {
            sl2_do(t);
            sl2_cw(8, wadd(t, 1));
            idle = 0;
        } else if sl2_idrain() > 0 {
            // the executing block's notes, planned while it executes
            idle = 0;
        } else {
            if idle < 1024 {
                idle = idle + 1;
            }
            if idle > 64 {
                if v2l_alive(ppid) == 0 {
                    v2r_exit(0);
                }
                v2wd_nap(20);
            }
        }
    }
    v2r_exit(0);
    return 0;
}

// --- the node ---

fn sl2_stop() -> u64 {
    if sl2_pid != 0 {
        v2r_reap(sl2_pid);
        sl2_pid = 0;
    }
    if sl2_slot != 0 {
        v2e_release(sl2_slot);
        sl2_slot = 0;
    }
    sl2_arm = 0;
    return 0;
}

// A sealer forked over the node as it stands: 1, or 0 when none could be.
fn sl2_fork() -> u64 {
    sl2_stop();
    sl2_cw(0, 0);
    sl2_cw(8, 0);
    sl2_cw(16, 0);
    sl2_cw(24, 0);
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    sl2_slot = slot;
    let me = v2r_getpid();
    // the output written so far goes out now: a child that prints (its
    // report) would otherwise print the node's buffered lines again
    flush();
    let pid = v2r_fork();
    if pid == 0 && v2r_ms[0] == 0 {
        sl2_serve(me);
    }
    if pid == 0 {
        sl2_stop();
        return 0;
    }
    sl2_pid = pid;
    sl2_stale = 0;
    sl2_fgen = v2e_adoptions();
    sl2_fcom = wsub(sd2_commits, sd2_kfast);   // finalizations from staging (a kept one is mirrored)
    sl2_k = v2u_stat(0);
    sl2_f = v2u_stat(1);
    sl2_p = v2u_stat(2);
    sl2_forks = wadd(sl2_forks, 1);
    return 1;
}

// The ring's next entry put: kind, block, half, count.
fn sl2_put(kind: u64, block: u64, h: u64, n: u64) -> u64 {
    let put = sl2_cg(0);
    if wsub(put, sl2_cg(8)) >= SL2_RING {
        // a full ring: this sealer is behind, fork another at the next root
        sl2_stale = 1;
        return 0;
    }
    sl2_ew(put, 0, kind);
    sl2_ew(put, 1, block);
    sl2_ew(put, 2, h);
    sl2_ew(put, 3, n);
    sl2_cw(0, wadd(put, 1));
    return 1;
}

// The node's pops and finalizations of kept layers since the last entry,
// to the sealer (a pop takes the top layer, a finalization the bottom one:
// they commute between two keeps).
fn sl2_sync() -> u64 {
    let p = v2u_stat(2);
    if p != sl2_p {
        sl2_put(3, 0, 0, wsub(p, sl2_p));
        sl2_p = p;
    }
    let f = v2u_stat(1);
    if f != sl2_f {
        sl2_put(4, 0, 0, wsub(f, sl2_f));
        sl2_f = f;
    }
    return 0;
}

// The node, after a finalization: when it adopted a merge or finalized
// from staging (the sealer's tries no longer the node's), the next sealer
// is forked now, between blocks, rather than at the next block's root, so
// it starts its root workers and plans that block's notes while it
// executes (a sealer forked at the root has planned nothing: its root was
// the 400-500 ms tail every 32 blocks).
fn sl2_after_final() -> u64 {
    if sl2_active() == 0 || sl2_pid == 0 {
        return 0;
    }
    if sl2_fgen != v2e_adoptions() || sl2_fcom != wsub(sd2_commits, sd2_kfast) || sl2_stale == 1 {
        sl2_fork();
        sl2_eforks = wadd(sl2_eforks, 1);
    }
    return 0;
}

// The node: a sealer that holds what the node holds, forked when needed.
fn sl2_ready() -> u64 {
    let ok = 0;
    if sl2_pid != 0 && sl2_stale == 0 && sl2_fgen == v2e_adoptions() && sl2_fcom == wsub(sd2_commits, sd2_kfast) && sl2_k == v2u_stat(0) {
        if v2l_alive(sl2_pid) == 1 {
            ok = 1;
        }
    }
    if ok == 1 {
        sl2_sync();
        return 1;
    }
    return sl2_fork();
}

// The node's wait for the root of entry i: its export's bytes, or 0 when
// the sealer is lost (it is forked again at the next root).
fn sl2_wait(i: u64) -> u64 {
    let t0 = v2r_ns();
    let it = 0;
    while sl2_cg(16) != wadd(i, 1) && it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        if it % 4096 == 0 {
            if v2l_alive(sl2_pid) == 0 || wsub(v2r_ns(), t0) > SL2_WAIT {
                sl2_stale = 1;
                return 0;
            }
        }
    }
    sl2_waitns = wadd(sl2_waitns, wsub(v2r_ns(), t0));
    return sl2_cg(24);
}

// state_disk2.tl's root of the staged batch of block: through the sealer
// when one runs (the batch published as the pending layer), else here.
@span(out32, 32) fn sl2_root(out32: u64, block: u64) -> u64 {
    sl2_arm = 0;
    if sl2_active() == 0 {
        return v2_root_pending(out32);
    }
    if sl2_ready() == 0 {
        return v2_root_pending(out32);
    }
    if v2_pub_pending(block) != 0 {
        return v2_root_pending(out32);
    }
    let h = 1 - (sl2_h % 2);
    let i = sl2_cg(0);
    if sl2_put(1, block, h, 0) == 0 {
        return v2_root_pending(out32);
    }
    let n = sl2_wait(i);
    if n == 0 || v2_seg_root(h, out32) != 0 {
        sl2_falls = wadd(sl2_falls, 1);
        return v2_root_pending(out32);
    }
    // the import's checks now, where the node may still root it itself
    let why = v2_seg_check(block, h);
    if why != 0 {
        sl2_falls = wadd(sl2_falls, 1);
        sl2_why = why;
        sl2_stale = 1;
        return v2_root_pending(out32);
    }
    sl2_h = h;
    sl2_blk = block;
    sl2_arm = 1;
    sl2_roots = wadd(sl2_roots, 1);
    sl2_xbytes = wadd(sl2_xbytes, n);
    return 0;
}

// state_disk2_kept.tl's keep of block's rooted batch: with the sealer's
// export when the last root was its, else v2_keep_root.
fn sl2_keep(block: u64) -> u64 {
    if sl2_arm == 1 && sl2_blk == block {
        sl2_arm = 0;
        let ti = v2r_ns();
        let rc = v2_keep_import(block, sl2_h);
        sl2_timp = wadd(sl2_timp, wsub(v2r_ns(), ti));
        if rc == 0 {
            sl2_imports = wadd(sl2_imports, 1);
            sl2_sync();
            sl2_put(2, block, 0, 0);
            sl2_k = v2u_stat(0);
            return 0;
        }
        if rc != 9 {
            return rc;
        }
        // refused (the sealer's tries or staging differ): not kept, so the
        // records stay listed and its finalization roots it from staging,
        // checking it against the root the block carries; fork another
        sl2_falls = wadd(sl2_falls, 1);
        sl2_stale = 1;
        return 9;
    }
    if sl2_on == 2 {
        // a keep rooted here: the sealer's tries are behind
        sl2_stale = 1;
    }
    return v2_keep_root(block);
}

// Counters: roots through the sealer (0), imports (1), roots made here
// instead (2), sealers forked (3), ns the node waited (4), export bytes (5).
fn sl2_stat(i: u64) -> u64 {
    if i == 0 {
        return sl2_roots;
    }
    if i == 1 {
        return sl2_imports;
    }
    if i == 2 {
        return sl2_falls;
    }
    if i == 3 {
        return sl2_forks;
    }
    if i == 4 {
        return sl2_waitns;
    }
    if i == 6 {
        return sl2_why;
    }
    if i == 7 {
        return sl2_timp;
    }
    return sl2_xbytes;
}
