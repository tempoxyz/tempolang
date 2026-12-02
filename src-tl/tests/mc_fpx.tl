// mc_fpx: the follower's persistent TL_PAR workers (src-tl/node/fpx.tl) and
// the mirror ring they replay (src-tl/node/state_full.tl sf_ml_put1,
// sf_ring_put), fpx.tl, state_full.tl and import.tl all run instrumented
// by tests/conc/inst.pl inside the follower build (see tests/conc/fpx.files),
// under the model checker (src-tl/tests/mc.tl).
//
// Participant 0 is the committer: for each of NB blocks it runs the real
// fpx_hand (fpx_lag, fpx_idle's wait for the block handed before with its
// dead checks, the op 4 entry through ovl_mirror_op, fpx_wake), then logs NC
// commits (op 5 through the real ovl_mirror_op, as state_full.tl's
// sf_ml_commit does after the block's state commit); after the last block
// it waits for the last hand (fpx_idle) and ends the workers (fpx_stop).
// Participants 1..NW run the real fpx_worker: its ring wait (a futex on the
// ring's length), its reads of each entry, its done word and replayed
// length. What the protocol does not own is the harness's (fpx.files'
// edits): a worker's replay of a commit (mch_commit) and its run of a
// handed block (mch_exec), which check what the entry carried; the run
// root's fpx_start forks no process (each worker's pid is its
// participant's).
//
//   mc_fpx NW NB NC DIE AT FULL PB RUNS TOUT
//
// Every commit's write set is one word holding its sequence number; a
// hand's raw block one word holding the number of commits logged before it.
// Worker DIE (1..NW, 0 none) dies in its run of generation AT. FULL 1: the
// ring may fill (NC commits between hands outrun a sleeping worker), so a
// hand may restart the workers (fpx_r_bad) and the result is not compared.
// Checks (mc_fail):
//   1  a hand gave up (restarted the workers) with every worker live, in a
//      case whose ring cannot fill (with the backstop off: never, since
//      fpx_idle's give-up is mch_late's, which passes only when no worker
//      can move)
//   2  a dead worker not noticed: a hand after its death went to the
//      workers, or the last wait found every worker done
//   3  a commit not logged while the workers are on (the ring full) in a
//      case that does not allow it
//   4  the last wait gave up with every worker live
//   5  a commit replayed out of order, or its write set not the one logged
//   6  a hand's generation not the one after the last a worker ran
//   7  a hand's payload not the one logged (its length or hint count)
//   8  a worker ran a hand before replaying every commit logged before it
// One writer per shared word (the ring's length the committer's; each
// worker's replayed length and done word its own); the ring's bytes are
// race-checked data.

var fq_nw: u64;
var fq_nb: u64;
var fq_nc: u64;
var fq_die: u64;
var fq_at: u64;
var fq_full: u64;
var fq_pg: u64;                  // a word nobody wakes (mch_late's sleep)
var fq_seen: u64;                // worker: commits replayed
var fq_g: u64;                   // worker: the last generation it ran
var fq_raw: [u8; 16];            // committer: a hand's raw block
var fq_ws: [u8; 16];             // committer: a commit's write set
var fq_d: [u8; 32];              // committer: an entry's digests
const FQ_FPID = 2147418112;      // past any pid_max: a worker's pid is FQ_FPID + its participant
const FQ_WN = 8;                 // a commit's write set bytes

// ---- what fpx.tl's edits call ----

@trusted("mc harness: fpx_worker's state prefault, not modelled") fn mch_prefault() -> u64 {
    return 0;
}

// The block's transaction count (pool_l of its transactions): 2, at least
// imp_px_min.
@trusted("mc harness: the handed block's transaction count") fn mch_txn() -> u64 {
    return 2;
}

// imp_px_hot: never hot.
@trusted("mc harness: imp_px_hot of the handed block") fn mch_hot() -> u64 {
    return 0;
}

// fpx_start in a participant (a restart after the workers were stopped):
// not modelled (no process can join a run), so it starts none.
@trusted("mc harness: a restart's fork is not modelled") fn mch_restart() -> u64 {
    if mc_me != 0 {
        return 1;
    }
    return 0;
}

// fork(2) in fpx_start: in the run root, worker w's participant pid without
// a fork (the run root forks the participants after the setup).
@trusted("mc harness: fpx_start's fork: worker w's participant pid; never in a participant") fn mch_fork(w: u64) -> u64 {
    if mc_me != 0 {
        return wsub(0, 11);
    }
    return FQ_FPID + w + 1;
}

// wait4 of a worker (imp_px_pdone's WNOHANG and fpx_stop's reap): pid once
// that participant died or finished and its stores reached memory, its
// status in imp_px_st (9: killed); 0 while it runs; -ECHILD for a pid that
// is no participant. Outside a run, the real wait4(pid, WNOHANG).
@trusted("mc harness: wait4 of a participant: reads the MC page's process blocks; outside a run the real wait4(pid, imp_px_st, WNOHANG)") fn mch_reap(pid: u64) -> u64 {
    if mc_me == 0 {
        return syscall6(61, pid, bufaddr(imp_px_st), 1, 0, 0, 0);
    }
    if pid <= FQ_FPID || pid - FQ_FPID >= mc_np() {
        return 18446744073709551606;
    }
    let q = pid - FQ_FPID;
    let s = pw(q, PS_STATE);
    if (s == MCP_DONE || s == MCP_DEAD) && pw(q, PS_BH) == pw(q, PS_BT) {
        // an exit or a reaped death is ordered after everything q did
        mc_join(mc_me - 1, MC_PB0 + q * MC_PBW + PS_VC);
        if s == MCP_DEAD {
            store64(bufaddr(imp_px_st), 9);
        } else {
            store64(bufaddr(imp_px_st), 0);
        }
        return pid;
    }
    return 0;
}

// kill(pid, SIGKILL) in fpx_stop: the participant never runs again (the
// stores already in its buffer still reach memory).
@trusted("mc harness: marks a participant dead in the MC page's process blocks; outside a run the real kill(2)") fn mch_kill9(pid: u64) -> u64 {
    if mc_me == 0 {
        return syscall6(62, pid, 9, 0, 0, 0, 0);
    }
    if pid <= FQ_FPID || pid - FQ_FPID >= mc_np() {
        return 18446744073709551613;
    }
    let q = pid - FQ_FPID;
    if mc_alive(q) == 1 {
        pws(q, PS_STATE, MCP_DEAD);
        mc_ev(mc_me - 1, ME_EXIT, 2, q, 0);
    }
    return 0;
}

// fpx_idle's give-up (FPX_WAIT_MS since t0): while a worker can move it
// polls on, as a worker that is on the block finishes it well within the
// 400 ms live; when none can, the wake was lost or the death unnoticed:
// with the backstop on (TOUT) it gives up, as live; off, the committer
// sleeps for good (a deadlock, reported at line 257, fpx.tl's give-up).
@trusted("mc harness: fpx_idle's timeout: reads the MC page's process blocks; outside a run the real clock") fn mch_late(t0: u64) -> u64 {
    if mc_me == 0 {
        if wsub(imp_now_ms(), t0) > FPX_WAIT_MS {
            return 1;
        }
        return 0;
    }
    let n = mc_np();
    let q = 1;
    while q < n && q < MC_MAXP fuel MC_MAXP {
        if pw(q, PS_STATE) == MCP_READY {
            return 0;
        }
        q = q + 1;
    }
    if mw(MCH_TOUT) != 0 {
        return 1;
    }
    mc_wait(257, fq_pg, 0, 0);
    return 1;
}

// A worker's replay of a commit (fpx_w_commit): its write set (wn bytes
// at fpx_bufm, read from the ring) must be the next commit's.
@trusted("mc harness: a worker's replay of a commit: checks the write set it read into its own buffer") fn mch_commit(wn: u64) -> u64 {
    fq_seen = fq_seen + 1;
    if wn != FQ_WN {
        mc_fail(5, fq_seen, wn);
        return 1;
    }
    let p = fpx_bufm();
    if load64(p) != fq_seen {
        mc_fail(5, fq_seen, load64(p));
    }
    return 0;
}

// A worker's run of a handed block (fpx_w_exec): the next generation, the
// payload fpx_hand logged, every commit before it replayed. Worker DIE dies
// here in its run of generation AT.
@trusted("mc harness: a worker's run of a handed block: checks the payload it read into its own buffer") fn mch_exec(w: u64) -> u64 {
    let p = fpx_bufm();
    let g = load64(p);
    if g != fq_g + 1 {
        mc_fail(6, g, fq_g);
    }
    fq_g = g;
    if load64(p + 8) != 8 || load64(p + 16) != 0 {
        mc_fail(7, load64(p + 8), load64(p + 16));
    }
    if load64(p + 24) != fq_seen {
        mc_fail(8, load64(p + 24), fq_seen);
    }
    if fq_die == w + 1 && fq_at == g {
        mc_die();
    }
    return 0;
}

// ---- the participants ----

// The committer: NB blocks of fpx_hand and NC commits each, the last
// hand's wait, fpx_stop.
@trusted("mc harness: the follower's committer over the real fpx_hand, ovl_mirror_op, fpx_idle and fpx_stop") fn fq_commit() -> u64 {
    fpx_pid = nd_getpid();
    let w = 0;
    while w < fq_nw fuel 8 {
        px_set(w, FQ_FPID + w + 1);
        w = w + 1;
    }
    let nc = 0;
    let hands = 0;
    let b = 1;
    while b <= fq_nb fuel 16 {
        let died = 0;
        if fq_die != 0 && fq_at < b {
            died = 1;
        }
        store64(bufaddr(fq_raw), nc);
        let h = fpx_hand(bufaddr(fq_raw), 8);
        if h == 0 && died == 0 && fq_full == 0 {
            mc_fail(1, b, fpx_restarts);
        }
        if h == 1 && died == 1 {
            mc_fail(2, b, 0);
        }
        hands = hands + h;
        let j = 0;
        while j < fq_nc fuel 16 {
            nc = nc + 1;
            store64(bufaddr(fq_ws), nc);
            let on = 0;
            if fpx_on == FpxRun.On {
                on = 1;
            }
            let ok = ovl_mirror_op(5, bufaddr(fq_d), bufaddr(fq_d), b, bufaddr(fq_ws), FQ_WN);
            if on == 1 && ok == 0 && fq_full == 0 {
                mc_fail(3, b, nc);
            }
            j = j + 1;
        }
        b = b + 1;
    }
    if fpx_on == FpxRun.On {
        let died = 0;
        if fq_die != 0 && fq_at <= fq_nb {
            died = 1;
        }
        let i = fpx_idle();
        if i == 0 && died == 0 {
            mc_fail(4, fpx_n, 0);
        }
        if i == 1 && died == 1 {
            mc_fail(2, fq_nb + 1, 0);
        }
        fpx_stop();
    }
    if fq_full == 0 {
        mc_result(wadd(wmul(hands, 256), fpx_restarts));
    }
    // every worker slot emptied (the PxWorker session's emptier)
    let u = 0;
    while u < PX_MAXK fuel PX_MAXK {
        let c = px_unpark(u);
        if c != 0 {
            px_reaped(c);
        }
        u = u + 1;
    }
    return 0;
}

// ---- the harness ----

// The run root: TL_PAR's mapping, the committer's globals, the real
// fpx_init and fpx_start (no fork: mch_fork), the shared words registered.
@trusted("mc harness: the run root's setup of the follower's persistent workers") fn mch_setup() -> u64 {
    imp_px_mem = nd_mmap_shared(PX_MEMSZ);
    imp_px_on = 1;
    imp_px_w = fq_nw;
    imp_px_vpx = 1;
    imp_px_min = 1;
    imp_px_pool = 0;
    imp_px_bad = 0;
    imp_hint_n = 0;
    fpx_ctl = 0;
    fpx_on = FpxRun.Off;
    fpx_cool = 0;
    fpx_gen = 0;
    fpx_restarts = 0;
    fq_seen = 0;
    fq_g = 0;
    fpx_init();
    // not exit(): fpx_start parks the workers' pids (the PxWorker session),
    // and the run root ends through mc.tl's mc_exit_now
    if fpx_ctl == 0 {
        mc_exit_now(96);
    }
    if fpx_start() != 1 {
        mc_exit_now(96);
    }
    // the committer parks its workers' pids itself (fq_commit)
    let u = 0;
    while u < PX_MAXK fuel PX_MAXK {
        let c = px_unpark(u);
        if c != 0 {
            px_reaped(c);
        }
        u = u + 1;
    }
    let c = fpx_ctlm();
    mc_shared(c, 8);                                     // the ring's length (the committer's)
    mc_shared(c + 64, 8 * fq_nw);                        // each worker's replayed length
    mc_shared(imp_px_slots() + PX_DONE_OFF, 8 * fq_nw);  // each worker's done word
    mc_data(fpx_logm(), FPX_LOG);                        // the ring's bytes
    mc_data_sc(1);
    fq_pg = nd_mmap_shared(4096);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return fq_nw + 1;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return fq_commit();
    }
    fpx_worker(p - 1, imp_pdeath_lfd(fpx_ppid));
    return 0;
}

fn main() -> u64 {
    fq_nw = mv_argnum(1, 1);
    fq_nb = mv_argnum(2, 2);
    fq_nc = mv_argnum(3, 1);
    fq_die = mv_argnum(4, 0);
    fq_at = mv_argnum(5, 1);
    fq_full = mv_argnum(6, 0);
    let pb = mv_argnum(7, 2);
    let runs = mv_argnum(8, 1000000);
    let tout = mv_argnum(9, 0);
    if fq_nw == 0 || fq_nw > 4 || fq_nb > 8 || fq_nc > 8 || fq_die > fq_nw {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    ovl_mirror_init();               // the state tables and the write set scratch, once (each run's fork has them copy-on-write)
    nd_shm_sparse = 1;               // no huge pages: each run's mappings are fresh, touched a few words
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(4);              // the harness and its three instrumented files
    }
    return r;
}

// the follower build's generated sf_exec.tl (node/sources.sh)
fn sf_exec_full() -> u64 { return 0; }

@kinds("a test harness: compares the model checker's MCP_ kinds as numbers");
