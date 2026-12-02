// mc_r3: r3's rings, close session and root handoff (src-tl/store/r3.tl,
// r3_sys.tl, pages.tl and rlp.tl, run instrumented by tests/conc/inst.pl)
// under the model checker (src-tl/tests/mc.tl). Every schedule up to PB
// preemptions of:
//
//   mc_r3 MODE R NA NS B SPIN PB RUNS TOUT SW SHOW NOORACLE
//
// Participant 0 is r3's producer, participants 1..R its workers (r3_wmain,
// as r3_fork_workers' children run it: the workers belong to another
// process, the run root, as under disk3's stager). Before the runs, main
// starts r3 for real and stops it (r3_start, r3_stop: the JIT keccak and
// the shared mapping), and computes the oracle: the same writes rooted by
// an inline r3 (r3_start(1, 1, 0): no workers) in a forked child. Each run
// root resets the rings for R workers another process runs
// (r3_rings_reset: a restart's own path) and registers the regions.
//
// The producer writes B blocks: NA accounts (r3_acct, so ACCT and ACCT2
// records) with NS storage slots each (r3_slot), r3_close(b), r3_root(b),
// then r3_stop. Every root must be the inline root of the same writes
// (check 1) and r3_root must return 0 (check 2). The rings' records, the
// exports, account summaries, storage roots, bucket records and roots are
// data (races: each read ordered after its write by head, p1, p2 or p3);
// with SW 1 every shared word has one writer. SPIN: r3_spin, the idle polls
// before a futex sleep (1: sleep at once, the most futex traffic).
//
// MODE 0: as above. MODE 1: participant R + 1 is a forked copy of the
// producer (a build child, a parallel worker: docs/BUGS.md r3fork): it
// asks r3_isprod, the check r3_prod makes before every publish, and
// publishes a slot into the rings with the producer state it inherited
// only if that says it is the producer (check 3: it must not be). MODE 2:
// as 1, but the copy calls r3_prod itself, so the real code halts it
// (exit 100): a crash, the planted case that shows the guard fires.
// MODE 3: before block 1 the producer posts a warm-up (r3_warm) of
// account 0's storage trie and waits for it (r3_warm_wait: check 4, it
// must say done); the workers run it in their idle time (r3_warm_step).
// MODE 4: after the last block's root the producer posts a proof batch
// (r3_pf_add, r3_pf_run: a PROOF record in every ring, each worker's
// answer area published by its R3_C_PFD word) of account 0's path, and
// reads it (r3_pf_get, check 5: it answers, its root node hashes to the
// root r3_root gave, and the account is in it).
//
// MODE 5: regions (r3_config_split(2): a split or a move at every close,
// every write sampled, a plan from 2 samples, over the run root's
// workers): the producer writes through r3_slot_sp, and after each close
// posts a MOVE whose giver ships the unit's content and whose receivers
// wait for it (r3_apply_move), so block 2 on runs under the new table and
// the next close builds the split slots from every worker's items. Blocks
// after the first leave slot 1 (the unit block 1's plan moves) as it was,
// so its content reaches its new worker only through the ship. The oracle
// writes the same slots with r3_slot inline (no regions). Check 6: the run
// made a split or a move (r3_split_stat 2, 3).
//
// NOORACLE 1: no inline oracle (check 1 off; nondet still compares the
// runs' roots), for a planted bug the inline engine trips on too.
// SHOW: events a failure prints (0: the last 64; mc_set_show). Only loads
// of synchronization words count as a spin here (mc_spin_sync_only): a
// worker copying records and exports is not a spinner.
//
// TOUT 0 lets no futex wait time out: a wake that is lost deadlocks
// (r3_stop's wait for a worker's C_GONE, which the worker wakes,
// r3_wait_all's and r3_wait_p3's, which sleep on the value their check
// read, and r3_warm_wait's, on a worker's warm-ups-done word, which the
// worker wakes, need no timeout: r3_stop_gone, r3_bar_wake, r3_p3_wake,
// r3_warm_wake). The workers' sleeps on an empty ring (r3_idle_sleep: the
// announcement, xo_fence, the head read again) and the producer's on a
// full one (r3_slot_wait) have their wakes (r3_wake_w after a publish,
// r3_wake_all after a broadcast, r3_tail_set after a tail store), and
// inst.pl makes xo_fence the model's fence, so the cases over the real code (TOUT 0) check that no wake is lost with no timeout; mutants
// (tests/conc/r3m_wake*.files, r3m_tailfence) show each fence and the
// announcement's number matter. A ring that fills is only modelled in
// r3ring (rings of 4 records: r3_ring).

var mr_mode: u64;
var mr_r: u64;
var mr_na: u64;
var mr_ns: u64;
var mr_b: u64;
var mr_spin: u64;
var mr_exp: u64;                    // the oracle's roots, 32 bytes a block (a shared page); 0: none (NOORACLE)
var mr_root: u64;                   // the run root's pid (the workers' forker)
var mr_a: [u8; 32];
var mr_s: [u8; 32];
var mr_v: [u8; 32];
var mr_z: [u8; 32];
var mr_out: [u8; 32];
var mr_inl: u64;                    // 1 in the oracle's child (MODE 5: r3_slot, no regions)
var mr_pf: [u8; 4096];              // MODE 4: the proof r3_pf_get returns

// First bytes of the keys: account i's picks its account worker, slot j's
// its storage worker (nibble n goes to worker (n * R) >> 4).
@trusted("mc harness") fn mr_nib(k: u64) -> u64 {
    if k == 0 { return 0x12; }
    if k == 1 { return 0x9a; }
    if k == 2 { return 0x45; }
    if k == 3 { return 0xd3; }
    if k == 4 { return 0x67; }
    if k == 5 { return 0xec; }
    if k == 6 { return 0x08; }
    if k == 7 { return 0xb1; }
    if k == 8 { return 0x23; }
    if k == 9 { return 0xb4; }
    if k == 10 { return 0x71; }
    return 0xc5;
}

// Account i's hashed key.
@trusted("mc harness: writes the 32-byte mr_a") fn mr_akey(i: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        mr_a[k] = (i * 7 + k * 13 + 1) & 255;
        k = k + 1;
    }
    mr_a[0] = mr_nib(i & 7);
    return 0;
}

// Slot j's hashed key.
@trusted("mc harness: writes the 32-byte mr_s") fn mr_skey(j: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        mr_s[k] = (j * 11 + k * 5 + 3) & 255;
        k = k + 1;
    }
    mr_s[0] = mr_nib(8 + (j & 3));
    return 0;
}

@trusted("mc harness: writes the 32-byte mr_v") fn mr_val(b: u64, i: u64, j: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        mr_v[k] = 0;
        k = k + 1;
    }
    mr_v[31] = (b * 16 + i + 1) & 255;
    mr_v[30] = j & 255;
    return 0;
}

// Block b's writes and close, on the real producer API.
@trusted("mc harness: the producer's writes of block b") fn mr_block(p: R3Prod, b: u64) -> u64 {
    let i = 0;
    while i < mr_na && i < 8 fuel 8 {
        mr_akey(i);
        mr_val(b, i, 0);
        r3_acct(p, bufaddr(mr_a), b + i, bufaddr(mr_v), bufaddr(mr_z), bufaddr(mr_z));
        let j = 0;
        while j < mr_ns && j < 4 fuel 4 {
            mr_skey(j);
            mr_val(b, i, j + 1);
            if mr_mode == 5 && b > 1 && j == 1 {
                // after block 1, slot 1 (the one block 1's plan moves)
                // keeps its value: block 2 on reads it from the ship
            } else if mr_mode == 5 && mr_inl == 0 {
                r3_slot_sp(p, bufaddr(mr_a), bufaddr(mr_s), bufaddr(mr_v));
            } else {
                r3_slot(p, bufaddr(mr_a), bufaddr(mr_s), bufaddr(mr_v));
            }
            j = j + 1;
        }
        i = i + 1;
    }
    r3_close(p, b);
    return 0;
}

// The oracle: block b's root, as the inline engine makes it (no workers),
// in a forked child that writes every root to the shared page at mr_exp.
@trusted("mc harness: an inline r3 in a forked child; its roots into the shared page mr_exp (32 bytes a block, at most 64 blocks)") fn mr_oracle() -> u64 {
    mr_exp = os_shm(4096, 0, R3S_HALT);
    let pid = r3s_fork();
    if pid == 0 {
        mr_inl = 1;
        if r3_start(1, 1, 0) != 0 {
            exit(96);
        }
        let p = r3_prod(1);
        let b = 1;
        while b <= mr_b && b < 64 fuel 64 {
            mr_block(p, b);
            if r3_root(b, mr_exp + 32 * b) != 0 {
                exit(96);
            }
            b = b + 1;
        }
        exit(0);
    }
    r3s_reap(pid, 0);
    if r3s_wstatus() != 0 {
        exit(96);
    }
    return 0;
}

// A worker that leaves on a STOP exits through r3s_exit(0) (r3_wmain): in a
// run that is the participant's end (tests/conc/r3.files routes r3s_exit
// here); any other code is a crash.
@trusted("mc harness: a participant's exit(0) as its end, as mc_part ends one") fn mch_exit(code: u64) -> u64 {
    if mc_me != 0 && code == 0 {
        let p = mc_me - 1;
        mc_ev(p, ME_EXIT, 0, 0, 0);
        pws(p, PS_STATE, MCP_DONE);
        mc_sched(p);
        mc_me = 0;
        mc_exit_now(0);
    }
    return 0;
}

@trusted("mc harness: the run root's setup with the real r3 code: the rings reset for R workers another process runs, then the regions") fn mch_setup() -> u64 {
    // the run root is a fork of the process that started r3: it plays it
    r3_ppid = r3s_getpid();
    mr_root = r3_ppid;
    if r3_rings_reset(mr_r, 0) != 0 {
        exit(96);
    }
    let sh = r3_sh();
    mc_shared(sh, R3_CTLB);
    let w = 0;
    while w < mr_r && w < 8 fuel 8 {
        // stats and live-node counts nobody synchronizes on
        mc_quiet(sh + 1024 * w + 448, 184);
        mc_quiet(sh + 1024 * w + 712, 8);
        mc_data(sh + R3_ROFF + R3_RB * w, 128 * 64);
        let q = 0;
        while q < 2 fuel 2 {
            mc_data(sh + R3_XOFF + (2 * w + q) * R3_XB, 64 + R3_XE * 32);
            mc_data(sh + R3_SOFF + (2 * w + q) * R3_SRB, 64 + R3_SRE * 32);
            mc_data(sh + R3_BOFF + (2 * w + q) * R3_BKB, 64 + R3_BKE * 8);
            q = q + 1;
        }
        w = w + 1;
    }
    mc_data(sh + R3_AOFF, 4096);
    // the proof answer areas (MODE 4): each worker's, published by its
    // R3_C_PFD word
    let w2 = 0;
    while w2 < mr_r && w2 < 8 fuel 8 {
        mc_data(sh + R3_POFF + R3_PAB * w2, 8192);
        w2 = w2 + 1;
    }
    mc_data(sh + R3_OOFF, 4096);
    if mr_mode == 5 {
        // the split mapping: both table slots, the region items and the
        // ships' entries data; the move's version and giver, and each
        // giver's ship count and done word, synchronization
        let sp = r3_sp();
        mc_data(sp, R3_SPT * 2);
        mc_shared(sp + R3_SP_MV, 64);
        mc_shared(sp + R3_SP_SH, R3_SHE0);
        let g = 0;
        while g < mr_r && g < 8 fuel 8 {
            mc_data(sp + R3_SP_SH + R3_SHE0 + g * R3_SHGB, R3_SHE * 256);
            g = g + 1;
        }
        let w3 = 0;
        while w3 < mr_r && w3 < 8 fuel 8 {
            mc_shared(sh + 1024 * w3 + R3_C_MV, 8);
            mc_quiet(sh + 1024 * w3 + R3_C_SPT, 24);
            let q2 = 0;
            while q2 < 2 fuel 2 {
                mc_data(sp + R3_SP_RI + (2 * w3 + q2) * R3_RIB, 64 + R3_RIE * 64);
                q2 = q2 + 1;
            }
            w3 = w3 + 1;
        }
    }
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    if mr_mode == 1 || mr_mode == 2 {
        return mr_r + 2;
    }
    return mr_r + 1;
}

@trusted("mc harness: the producer, on the real r3 API") fn mr_produce() -> u64 {
    // participant 0 is the process that started r3 (the run root's fork is
    // mc's, not the protocol's): its handle page, wiped by that fork, set
    r3_config(0, mr_spin);
    r3_prod_set(1);
    let p = r3_prod(1);
    if mr_mode == 3 {
        // a warm-up of account 0's storage trie, done in the workers' idle
        // time before block 1's writes (check 4: r3_warm_wait says done)
        mr_akey(0);
        r3_warm(p, bufaddr(mr_a));
        if r3_warm_wait(1000) != 1 {
            mc_fail(4, 0, 0);
        }
    }
    let h = 0;
    let b = 1;
    while b <= mr_b && b < 64 fuel 64 {
        mr_block(p, b);
        let e = r3_root(b, bufaddr(mr_out));
        if e != 0 {
            mc_fail(2, b, e);
        }
        let k = 0;
        while k < 4 fuel 4 {
            let x = load64(bufaddr(mr_out) + 8 * k);
            if mr_exp != 0 && x != load64(mr_exp + 32 * b + 8 * k) {
                mc_fail(1, b, k);
            }
            h = wadd(wmul(h, 31), x);
            k = k + 1;
        }
        b = b + 1;
    }
    if mr_mode == 4 {
        // a proof of account 0 at the last close (check 5)
        r3_pf_reset();
        mr_akey(0);
        r3_pf_add(0, bufaddr(mr_z), bufaddr(mr_a));
        let pe = r3_pf_run(p);
        if pe != 0 {
            mc_fail(5, 0, pe);
        }
        let pg = r3_pf_get(0, bufaddr(mr_pf), 4096);
        if pg != 0 {
            mc_fail(5, 1, pg);
        }
        let q = 0;
        while q < 4 fuel 4 {
            if load64(bufaddr(r3_pf_rh) + 8 * q) != load64(bufaddr(mr_out) + 8 * q) {
                mc_fail(5, 2, q);
            }
            q = q + 1;
        }
        if r3_pf_vl == 0 {
            mc_fail(5, 3, 0);
        }
        h = wadd(wmul(h, 31), r3_pf_vl);
    }
    if mr_mode == 5 && wadd(r3_split_stat(2), r3_split_stat(3)) == 0 {
        mc_fail(6, 0, 0);
    }
    r3_stop(p);
    mc_result(h);
    return 0;
}

// A forked copy of the producer (MODE 1, 2): the producer's state as the
// run root had it (r3_head, r3_sh0, r3_started), its handle page wiped by
// the fork, as every fork of the producer has.
@trusted("mc harness: a forked copy of the producer that publishes only when r3 says it is the producer") fn mr_copy() -> u64 {
    mr_akey(1);
    mr_skey(0);
    mr_val(9, 9, 9);
    if mr_mode == 2 {
        let t = r3_prod(2);
        r3_slot(t, bufaddr(mr_a), bufaddr(mr_s), bufaddr(mr_v));
        return 0;
    }
    if r3_isprod() == 1 {
        let t2 = r3_prod(2);
        r3_slot(t2, bufaddr(mr_a), bufaddr(mr_s), bufaddr(mr_v));
        mc_fail(3, 0, 0);
    }
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mr_produce();
    }
    if p <= mr_r {
        r3_config(0, mr_spin);
        return r3_wmain(p - 1, mr_root);
    }
    return mr_copy();
}

fn main() -> u64 {
    mr_mode = mv_argnum(1, 0);
    mr_r = mv_argnum(2, 2);
    mr_na = mv_argnum(3, 2);
    mr_ns = mv_argnum(4, 1);
    mr_b = mv_argnum(5, 1);
    mr_spin = mv_argnum(6, 1);
    let pb = mv_argnum(7, 2);
    let runs = mv_argnum(8, 1000000);
    let tout = mv_argnum(9, 1);
    let sw = mv_argnum(10, 1);
    mc_set_show(mv_argnum(11, 0));
    mc_spin_sync_only(1);
    if runs == 0 {
        runs = 1000000;
    }
    if mr_r < 1 || mr_r > 6 || mr_b < 1 || mr_b > 8 || mr_spin == 0 || mr_mode > 5 {
        return 2;
    }
    if mv_argnum(12, 0) == 0 {
        mr_oracle();
    }
    if mr_mode == 5 {
        // before the first r3_start (it maps the split table): every write
        // sampled, a plan from 2 samples, over the run root's workers
        r3_config_split(2, 1);
        r3_config_split_test(0, 2, 1);
    }
    // r3 started and stopped for real (the JIT keccak, the shared mapping)
    if r3_start(mr_r, 0, 0) != 0 {
        return 96;
    }
    r3_stop(r3_prod(3));
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, sw);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(5);
    }
    return r;
}
