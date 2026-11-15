// Cross-block optimistic execution for a replay of a block file (the
// follower's Y lines): TL_PARX=<n> workers (1 to 64) run the transactions of
// the next TL_PARX_WIN blocks (default 1024) ahead of the in-order importer,
// Block-STM style, partitioned by sender.
//
// The importer (the committer) forks the n workers once, at its first
// window, over its state after that window's parent block; they live until
// the Y line ends. For each window the committer copies the window's blocks
// into a staging buffer and publishes the window's generation. Each worker
// decodes every block of the window in place. Phase 1: worker w recovers
// the senders of the window's transactions g with g % n == w and names each
// one's owner, 1 + (the sender's first 8 bytes mod n), in its header. Phase
// 2 (after every worker finished phase 1): worker w opens each block over
// its own state (state_begin_block without a root, stacked on the window's
// first, exec_block_begin with that block's env) and runs the transactions
// it owns in order, recording every node read with the value it saw and
// every write (exec_par_run), then applies the record to its own state
// (exec_par_commit), so a sender's later transactions see its earlier ones.
// What the worker never sees (other senders' writes, system transactions, a
// block's end) shows up as a read that no longer matches.
//
// Keeping a worker on the committer's state without forking again: every
// node write the committer makes while workers live (node/rpc_trace_state.tl
// calls pax_lg_*) is appended to the window's write log, a shared buffer,
// and published block by block as the committer commits (an aborted block's
// writes are cut off again). A worker that ran its part of window g drops
// its own writes (state_abort: they were journaled since the window's first
// block) and replays the committer's log of window g as it grows, until the
// committer publishes window g + 1 (the log of g is then final), so its
// state is the committer's after g's last block, its tries left behind
// (state_par_settle: a worker never asks for a root). Staging buffers and
// logs alternate by the window's parity; the committer starts window g + 2
// only once every worker replayed the log of g. Anything the log cannot
// follow (a block left open, a log over PAX_LOGCAP, a write that failed, a
// dead worker, a window that ends early) has the next window fork the
// workers afresh.
//
// The committer imports each block as before; a non-system transaction
// whose header holds a record of this window goes through import.tl
// imp_px_exec: the record is replayed when every read still answers the
// same from the committer's state, else the transaction runs there. Roots,
// receipts, gas and the order of writes are the sequential ones whatever
// the workers did.
//
// Placement (pax_place, unless TL_PARX_PIN=0): the committer keeps a core
// to itself and the workers go one per core. The first CPU the process may
// run on is the committer's; its SMT siblings take no worker, so a busy
// worker never shares the committer's core. Each worker is pinned to one
// other core of the committer's package (its first thread; TL_PARX_SMT=1
// lets workers take the siblings as well), and TL_PARX is capped at the
// cores there are: past one worker per core a worker adds no records the
// committer would not have had, only one more copy of the state written
// page by page (every worker replays the whole log into its own copy) and
// a thread on a core the committer or another worker needs. A worker with
// nothing to do yields a few times, then sleeps 50 us between looks, so
// idle workers leave their cores (and an SMT sibling's share) alone; the
// committer keeps spinning for its records.
//
// Shared mapping (MAP_SHARED, forked into the workers): the control page
// (a phase-1 word per worker at 0, a log-replayed word per worker at
// PAX_ACK, the window words from PAX_GEN), then PAX_CAP transaction headers
// of PX_HDR bytes (import.tl's layout: the window's generation << 8 |
// state, record offset, record length, owner + 1 once the sender is
// recovered, sender, timing), then a PAX_WREG region per worker for its
// records. Two staging buffers (blocks, then their slots) and two logs are
// mappings of their own.
const PAX_MAXW = 64;
const PAX_CAP = 262144;
const PAX_HDR0 = 4096;
const PAX_ACK = 512;         // per worker: the last window whose log it replayed
const PAX_GEN = 1024;        // the window the committer runs
const PAX_CNT = 1032;        // blocks of window g, at PAX_CNT + 8 * (g % 2)
const PAX_LOGN = 1048;       // committed log bytes of window g, at PAX_LOGN + 8 * (g % 2)
const PAX_FIN = 1064;        // the last window whose log is final
const PAX_QUIT = 1072;       // 1: workers exit
const PAX_POS = 1080;        // the committer's window << 32 | window transactions before its block
const PAX_POSB = 1088;       // the committer's window << 32 | its block in the window
const PAX_STAGE = 134217728; // block bytes a window stages (drivers/node_follow.tl YF_CAP)
const PAX_SSZ = 135266304;   // a staging buffer: PAX_STAGE bytes, then 65536 slots of 16
const PAX_LOGCAP = 1073741824;
const PAX_WREG = 1073741824;   // record bytes per worker and window (touched as used)
const PAX_NONE = 18446744073709551615;
var pax_w: u64;              // workers (0: off)
var pax_win: u64;            // blocks per window
var pax_tab: u64;            // the shared mapping
var pax_stg: u64;            // the two staging buffers
var pax_lgm: u64;            // the two write logs
var pax_off: u64;            // per window block: offset, length (worker: in its staging buffer)
var pax_cnt: u64;            // blocks in this window
var pax_i: u64;              // window blocks the committer consumed
var pax_g: u64;              // window transactions before block pax_i
var pax_live: u64;           // workers forked and running
var pax_base: u64;           // the window's first byte (worker: in its staging buffer)
var pax_snd: u64;            // worker: sender scratch (32 bytes)
var pax_gen: u64;            // window generation (headers of older ones are pending)
var pax_fork_us: u64;        // committer: starting windows (forks, staging, waiting for workers)
var pax_forks: u64;          // times the workers were forked
var pax_wl: u64;             // committer: 1 while writes go to the log
var pax_lp: u64;             // the log being written (parity)
var pax_ln: u64;             // its bytes, the open block's too
var pax_lb: u64;             // the open block's first byte (PAX_NONE: none)
var pax_lbad: u64;           // 1: the log missed something (fork afresh)
var pax_open: u64;           // worker: a window block is open over its state
var pax_lbl: [u8; 128] = " parx_windows= parx_fork_us= parx_rep= parx_run= parx_wait_us= parx_commit_us= parx_local_us= parx_forks= parx_workers=";
var pax_env: [u8; 24] = "/proc/self/environ";
var pax_k1: [u8; 16] = "TL_PARX=";
var pax_k2: [u8; 16] = "TL_PARX_WIN=";
var pax_k3: [u8; 16] = "TL_PARX_WAIT=";
var pax_k4: [u8; 16] = "TL_PARX_PIN=";
var pax_k5: [u8; 16] = "TL_PARX_SMT=";
const PAX_NCPU = 1024;       // CPUs a mask holds
var pax_pin: u64;            // 1: the workers are pinned (pax_cpu)
var pax_cpu: [u64; 64];      // worker w's CPU
var pax_cm: [u8; 128];       // the committer's CPUs (the allowed ones less the workers')
var pax_am: [u8; 128];       // scratch masks
var pax_sm: [u8; 128];
var pax_tm: [u8; 128];
var pax_pm: [u8; 128];
var pax_path: [u8; 96];
var pax_rd: [u8; 512];
var pax_sp: [u8; 32] = "/sys/devices/system/cpu/cpu";
var pax_st: [u8; 32] = "/topology/thread_siblings_list";
var pax_sc: [u8; 32] = "/topology/core_siblings_list";
var pax_ts: [u8; 16];        // nanosleep
var pax_k6: [u8; 16] = "TL_PARX_D=";
var pax_d: u64;              // TL_PARX_D (default 1): roots on another core with the workers
var pax_dm: [u8; 128];       // pax_droots: the CPUs allowed; pax_dpin: the verifier's
var pax_co: [u8; 128];       // pax_dpin: the committer's (its core)
var pax_dp: u64;             // 1: the verifier is pinned beside the committer's core
var pax_dwant: u64;          // set before pax_init: 1 when a verifier runs or will (drivers/node_follow.tl)
var pax_k7: [u8; 16] = "TL_PARX_K=";
var pax_k8: [u8; 24] = "TL_PARX_KCANARY=";
var pax_kcan: u64;           // TL_PARX_KCANARY=1 (tests): shards never apply the committer's log; 2 (TL_PARX_P): shards accept every record unchecked

// Sharded record checks (TL_PARX_K=<k>, 1 to 16; node/handler.tl
// exec_par_sh): k more processes, forked with the workers, follow the
// committer's write log as it grows rather than once a block is in: every
// account entry, and the slot entries of the keys each owns
// (exec_par_own: a hash of the address and slot, mod k). For each record
// the committer posts it with the log's length in the control page
// (PAX_SSEQ, PAX_SREQ: window, length, record); each shard applies the log
// to that length, checks the record's plain account and slot reads it
// owns (exec_par_scheck) and writes its verdict (PAX_SVER, a cache line
// per shard: sequence * 2 + 1 when it accepts, then its pid). The
// committer replays the record when every shard accepts it and its own
// checks (existence, storage, config commitments, delta-window slots)
// pass. A shard acknowledges a window (PAX_SACK) once its log is final and
// applied, like the workers. Anything that leaves the log short of the
// committer's state (an aborted block, a log the workers cannot follow
// either) turns the shards off until the next fork.
const PAX_SKMAX = 16;
const PAX_SSEQ = 1152;
const PAX_SREQ = 1160;
const PAX_SVER = 1280;
const PAX_SACK = 2304;
var pax_k: u64;              // shards (0: off)
var pax_kl: u64;             // shards forked and running
var pax_soff: u64;           // 1: the shards cannot follow this window
var pax_lbl2: [u8; 48] = " parx_k= parx_kchk= parx_kbad= parx_kwait_us=";
var pax_lbl3: [u8; 48] = " parx_kbusy_us= parx_cr_us= parx_cw_us=";

// Pipelined partitioned checks (TL_PARX_P=<p>, 1 to 16; node/handler.tl
// px_pv): p shards, forked and pinned with the workers, each own the keys
// exec_par_own gives them (a hash of address and slot) and keep them, and
// every account, in their own copy of the state. A shard checks records
// ahead of the committer, up to TL_PARX_PD positions (default 64) past the
// last one it knows decided, on its copy as if every record before were
// replayed as recorded: the plain slot reads and the reads of existing
// accounts it owns (exec_par_pcheck), then applies the record's writes to
// its copy (exec_par_papply, a journal checkpoint before each), and posts
// a verdict word for the position. The committer publishes its write log's
// length and its position before it waits for the words (PAX_PPUB,
// PAX_PPOS) and takes a word only when the shard had applied every write
// that was not a replayed record's and knew every position the committer
// ran itself; it checks the rest of the record's reads (delta-window
// slots, missing accounts, existence, storage, commitments) and replays it.
// The log marks a replayed record's writes (entry 6: its position, entry
// 7: the end), so a shard skips the writes of a record it applied ahead;
// any other write (block-level writes, a transaction the committer ran)
// undoes what the shard applied ahead and is applied from the log; a
// position the log never named (a replay that wrote nothing, a run that
// wrote nothing) is decided by the committer's replayed-position words.
// Nothing waits on a round trip per record: the shards run ahead in
// parallel, the committer only reads their words.
var pax_k9: [u8; 16] = "TL_PARX_P=";
var pax_k10: [u8; 16] = "TL_PARX_PD=";
const PAX_PPUB = 3456;       // node/handler.tl PX_PPUB: window << 32 | log bytes / 8
const PAX_PPOS = 3464;       // window << 32 | positions decided
var pax_pp: u64;             // 1: TL_PARX_P
var pax_pd: u64;             // TL_PARX_PD
var pax_pvm: u64;            // verdict words, then the replayed-position words (shared)
var pax_seg: u64;            // committer: the replayed position the log's writes belong to, + 1
var pax_pcp: u64;            // shard: the journal before each position it applied ahead
var pax_pc: u64;             // shard: window positions it knows decided
var pax_ps: u64;             // shard: positions applied (pax_pc .. pax_ps - 1 ahead)
var pax_pblk: u64;           // shard: the position it stopped at ahead (refused or no record)
var pax_pmode: u64;          // shard: 1 inside a replayed record's writes in the log
var pax_prb: u64;            // shard: times it undid what it applied ahead
var pax_pnx: u64;            // shard: records checked
var pax_pset: u64;           // shard: pax_pnx when it last forgot its journal
const PAX_PSET = 4096;
var pax_lbl4: [u8; 80] = " parx_p= parx_pchk= parx_pref= parx_pwait_us= parx_pbusy_us= parx_prb=";

// MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE, read and write: 0 on failure.
fn pax_shm(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}

// ---- placement ----

fn pax_bit(m: u64, c: u64) -> u64 {
    return (load8(m + c / 8) >> (c % 8)) & 1;
}

fn pax_set(m: u64, c: u64) -> u64 {
    store8(m + c / 8, load8(m + c / 8) | (1 << (c % 8)));
    return 0;
}

fn pax_zero(m: u64) -> u64 {
    let i = 0;
    while i < 128 fuel 128 {
        store8(m + i, 0);
        i = i + 1;
    }
    return 0;
}

// CPU c's topology list f (pax_st: its core, pax_sc: its package; sysfs's
// "0-3,8,10-11") into mask m: 1 when it read.
fn pax_cpus(c: u64, f: u64, fl: u64, m: u64) -> u64 {
    pax_zero(m);
    let p = bufaddr(pax_path);
    mem_copy(p, bufaddr(pax_sp), 27);
    let n = 27;
    let d = 1;
    while d * 10 <= c fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        store8(p + n, 48 + (c / d) % 10);
        n = n + 1;
        d = d / 10;
    }
    mem_copy(p + n, f, fl);
    store8(p + n + fl, 0);
    let fd = syscall6(2, p, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let b = bufaddr(pax_rd);
    let r = syscall6(0, fd, b, 511, 0, 0, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if slt(r, 1) == 1 {
        return 0;
    }
    let k = 0;
    let a = 0;                   // the number being read
    let got = 0;
    let lo = PAX_NONE;           // a range's first CPU
    while k <= r fuel 512 {
        let ch = 10;
        if k < r {
            ch = load8(b + k);
        }
        if ch >= 48 && ch <= 57 {
            a = a * 10 + ch - 48;
            got = 1;
        } else if ch == 45 {
            lo = a;
            a = 0;
            got = 0;
        } else {
            if got == 1 {
                let s = a;
                if lo != PAX_NONE && lo < a {
                    s = lo;
                }
                while s <= a && s < PAX_NCPU fuel PAX_NCPU {
                    pax_set(m, s);
                    s = s + 1;
                }
            }
            a = 0;
            got = 0;
            lo = PAX_NONE;
        }
        k = k + 1;
    }
    return 1;
}

// 1 when CPU c is the first thread of its core (no lower CPU shares it).
fn pax_first(c: u64) -> u64 {
    let t = bufaddr(pax_tm);
    if pax_cpus(c, bufaddr(pax_st), 30, t) == 0 {
        return 1;
    }
    let j = 0;
    while j < c fuel PAX_NCPU {
        if pax_bit(t, j) == 1 {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// The workers that fit (at most w; see the header): the first CPU this
// process may run on is the committer's, the workers get the first threads
// of the other cores of its package (and with smt the other threads after
// them), and pax_cm the CPUs left for the committer. Nothing pinned when
// no CPU is left for a worker (w capped at the CPUs less one, at least 1).
fn pax_place(w: u64, smt: u64) -> u64 {
    let m = bufaddr(pax_am);
    pax_zero(m);
    let nb = syscall6(204, 0, 128, m, 0, 0, 0);
    if slt(nb, 1) == 1 {
        return w;
    }
    let c0 = PAX_NONE;
    let na = 0;                  // CPUs allowed
    let c = 0;
    while c < PAX_NCPU fuel PAX_NCPU {
        if pax_bit(m, c) == 1 {
            if c0 == PAX_NONE {
                c0 = c;
            }
            na = na + 1;
        }
        c = c + 1;
    }
    if c0 == PAX_NONE {
        return w;
    }
    let wmax = 1;                // unplaced: at most one worker per other CPU
    if na > 2 {
        wmax = na - 1;
    }
    if w > wmax {
        w = wmax;
    }
    let s = bufaddr(pax_sm);     // the committer's core
    pax_cpus(c0, bufaddr(pax_st), 30, s);
    pax_set(s, c0);
    let pk = bufaddr(pax_pm);    // its package (all of them when unknown)
    if pax_cpus(c0, bufaddr(pax_sc), 28, pk) == 0 {
        let i = 0;
        while i < 128 fuel 128 {
            store8(pk + i, 255);
            i = i + 1;
        }
    }
    let n = 0;
    let pass = 0;
    while pass < 2 && n < w fuel 2 {
        c = 0;
        while c < PAX_NCPU && n < w fuel PAX_NCPU {
            if pax_bit(m, c) == 1 && pax_bit(s, c) == 0 && pax_bit(pk, c) == 1 && pax_first(c) == 1 - pass {
                pax_cpu[n] = c;
                n = n + 1;
            }
            c = c + 1;
        }
        if smt == 0 {
            break;
        }
        pass = pass + 1;
    }
    if n == 0 {
        return w;
    }
    pax_cmask(m, s, n);
    // the roots verifier (TL_PARX_D) needs a core of its own: when the
    // workers took every other one, the last worker's goes to it, from three
    // workers on (the workers but one run a few percent of the records; the
    // roots are a third of the committer's time)
    if pax_d != 0 && pax_dwant == 1 && n >= 3 && pax_free() == 0 {
        n = n - 1;
        pax_cmask(m, s, n);
    }
    pax_pin = 1;
    return n;
}

// pax_cm: the allowed CPUs m less the cores of the first n workers (the
// committer's core s kept).
fn pax_cmask(m: u64, s: u64, n: u64) -> u64 {
    let cm = bufaddr(pax_cm);
    mem_copy(cm, m, 128);
    let t = bufaddr(pax_tm);
    let i = 0;
    while i < n fuel PAX_MAXW {
        if pax_cpus(pax_cpu[i], bufaddr(pax_st), 30, t) == 0 {
            pax_zero(t);
        }
        pax_set(t, pax_cpu[i]);
        let j = 0;
        while j < 128 fuel 128 {
            store8(cm + j, load8(cm + j) & (255 - (load8(t + j) & (255 - load8(s + j)))));
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// 1 when pax_cm holds a CPU outside the committer's core.
fn pax_free() -> u64 {
    let c = 0;
    while c < PAX_NCPU fuel PAX_NCPU {
        if pax_bit(bufaddr(pax_cm), c) == 1 && pax_bit(bufaddr(pax_sm), c) == 0 {
            return 1;
        }
        c = c + 1;
    }
    return 0;
}

// The roots verifier (pid, forked before the workers) onto the CPUs the
// committer has outside its own core, and the committer then onto its core
// alone (pax_start), so neither takes the other's (placed only).
fn pax_dpin(pid: u64) -> u64 {
    if pax_pin == 0 || pid == 0 || pax_free() == 0 {
        return 0;
    }
    let d = bufaddr(pax_dm);
    let o = bufaddr(pax_co);
    let j = 0;
    while j < 128 fuel 128 {
        store8(d + j, load8(bufaddr(pax_cm) + j) & (255 - load8(bufaddr(pax_sm) + j)));
        store8(o + j, load8(bufaddr(pax_cm) + j) & load8(bufaddr(pax_sm) + j));
        j = j + 1;
    }
    syscall6(203, pid, 128, d, 0, 0, 0);
    pax_dp = 1;
    return 0;
}

// This process onto mask m.
fn pax_affine(m: u64) -> u64 {
    syscall6(203, 0, 128, m, 0, 0, 0);
    return 0;
}

// Worker w onto its CPU.
fn pax_pinw(w: u64) -> u64 {
    if pax_pin == 0 {
        return 0;
    }
    let t = bufaddr(pax_tm);
    pax_zero(t);
    pax_set(t, pax_cpu[w]);
    pax_affine(t);
    return 0;
}

// A worker's wait, step i: a yield for the first 64 steps, then 50 us asleep.
fn pax_nap(i: u64) -> u64 {
    if i < 64 {
        syscall6(24, 0, 0, 0, 0, 0, 0);
        return 0;
    }
    store64(bufaddr(pax_ts), 0);
    store64(bufaddr(pax_ts) + 8, 50000);
    syscall6(35, bufaddr(pax_ts), 0, 0, 0, 0, 0);
    return 0;
}

fn pax_init() -> u64 {
    if pax_off != 0 {
        return 0;
    }
    pax_off = arena_alloc(16 * 65536);
    pax_snd = arena_alloc(64);
    pax_bn = arena_alloc(8 * 65536);
    pax_lb = PAX_NONE;
    let cap = 1048576;
    let b = mmap(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(pax_env), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 0 {
        while n < cap fuel 1024 {
            let r = syscall6(0, fd, b + n, cap - n, 0, 0, 0);
            if slt(r, 1) == 1 {
                break;
            }
            n = n + r;
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    let w = imp_px_getenv(b, n, bufaddr(pax_k1), 8, 0);
    pax_win = imp_px_getenv(b, n, bufaddr(pax_k2), 12, 1024);
    imp_pa_wait = imp_px_getenv(b, n, bufaddr(pax_k3), 13, 0);
    let pin = imp_px_getenv(b, n, bufaddr(pax_k4), 12, 1);
    let smt = imp_px_getenv(b, n, bufaddr(pax_k5), 12, 0);
    pax_d = imp_px_getenv(b, n, bufaddr(pax_k6), 10, 1);
    let k = imp_px_getenv(b, n, bufaddr(pax_k7), 10, 0);
    pax_kcan = imp_px_getenv(b, n, bufaddr(pax_k8), 16, 0);
    let pp = imp_px_getenv(b, n, bufaddr(pax_k9), 10, 0);
    pax_pd = imp_px_getenv(b, n, bufaddr(pax_k10), 11, 64);
    if pp != 0 {
        k = pp;
        pax_pp = 1;
    }
    if pax_pd == 0 {
        pax_pd = 1;
    }
    if k > PAX_SKMAX {
        k = PAX_SKMAX;
    }
    if pax_win == 0 {
        pax_win = 1;
    }
    if pax_win > 65536 {
        pax_win = 65536;
    }
    if w > PAX_MAXW {
        w = PAX_MAXW;
    }
    if w == 0 || state_par_settle() != 0 {
        return 0;                // (the workers need the full state)
    }
    if pin != 0 && pax_pp == 1 && k != 0 {
        // the shards get a core each too, after the workers
        if w + k > PAX_MAXW {
            k = PAX_MAXW - w;
        }
        let np = pax_place(w + k, smt);
        if np <= w {
            w = np;
            k = 0;
        } else {
            k = np - w;
        }
    } else if pin != 0 {
        w = pax_place(w, smt);
    }
    if pax_pp == 1 && k != 0 {
        pax_pvm = pax_shm(8 * (PAX_SKMAX + 1) * PAX_CAP);
        if pax_pvm == 0 {
            k = 0;
        }
    }
    if k == 0 {
        pax_pp = 0;
    }
    let m = pax_shm(PAX_HDR0 + PX_HDR * PAX_CAP + w * PAX_WREG);
    let s = pax_shm(2 * PAX_SSZ);
    let l = pax_shm(2 * PAX_LOGCAP);
    if m == 0 || s == 0 || l == 0 {
        return 0;
    }
    pax_tab = m;
    pax_stg = s;
    pax_lgm = l;
    pax_w = w;
    pax_k = k;
    return 0;
}

// 1 when TL_PARX runs with the state roots on another core (TL_PARX_D,
// default 1): drivers/node_follow.tl then starts the D line's verifier
// before the first window of a replay (Q line) unless a D line did. Only
// while a core is left beside the committer's and the workers' (placed:
// a CPU the committer may run on outside its own core; unplaced: two CPUs
// more than workers), since a verifier that takes a worker's core costs
// more than it saves.
fn pax_droots() -> u64 {
    if pax_w == 0 || pax_d == 0 {
        return 0;
    }
    if pax_pin == 1 {
        return pax_free();
    }
    let m = bufaddr(pax_dm);
    pax_zero(m);
    if slt(syscall6(204, 0, 128, m, 0, 0, 0), 1) == 1 {
        return 0;
    }
    let na = 0;
    let c = 0;
    while c < PAX_NCPU fuel PAX_NCPU {
        na = na + pax_bit(m, c);
        c = c + 1;
    }
    if na < pax_w + pax_k + 2 {
        return 0;
    }
    return 1;
}

// Workers (0: off), the most blocks a window takes, the slots the driver
// fills before pax_start (per block: offset from the window's first byte,
// length).
fn pax_on() -> u64 {
    return pax_w;
}

fn pax_max() -> u64 {
    return pax_win;
}

fn pax_slots() -> u64 {
    return pax_off;
}

// 1 when a worker or a shard exited (reaped).
fn pax_anydead() -> u64 {
    let w = 0;
    while w < pax_live fuel PAX_MAXW {
        if imp_px_dead(w) == 1 {
            return 1;
        }
        w = w + 1;
    }
    w = 0;
    while w < pax_kl fuel PAX_SKMAX {
        let pid = load64(pax_tab + PAX_SVER + 64 * w + 8);
        if pid == 0 || syscall6(61, pid, bufaddr(imp_px_st), 1, 0, 0, 0) == pid {
            store64(pax_tab + PAX_SVER + 64 * w + 8, 0);
            return 1;
        }
        w = w + 1;
    }
    return 0;
}

// The shards off for the rest of the window (the log no longer holds
// every write since their fork).
fn pax_soff_now() -> u64 {
    pax_soff = 1;
    exec_par_sh(0, pax_tab, 0);
    return 0;
}

// Until every worker replayed the log of window g: 0 when one died.
fn pax_await(g: u64) -> u64 {
    let w = 0;
    let i = 0;
    while w < pax_live fuel 18446744073709551615 {
        if load64(pax_tab + PAX_ACK + 8 * w) + 1 >= g + 1 {
            w = w + 1;
        } else {
            i = i + 1;
            if (i & 255) == 0 && pax_anydead() == 1 {
                return 0;
            }
            syscall6(24, 0, 0, 0, 0, 0, 0);
        }
    }
    w = 0;
    while w < pax_kl fuel 18446744073709551615 {
        if load64(pax_tab + PAX_SACK + 64 * w) + 1 >= g + 1 {
            w = w + 1;
        } else {
            i = i + 1;
            if (i & 255) == 0 && pax_anydead() == 1 {
                return 0;
            }
            syscall6(24, 0, 0, 0, 0, 0, 0);
        }
    }
    return 1;
}

// Starts a window of cnt blocks from base (pax_off's slots): stages them
// for the workers (forking them first when none run); the committer then
// imports them in order with pax_before / pax_after around each.
fn pax_start(base: u64, cnt: u64) -> u64 {
    pax_i = 0;
    pax_g = 0;
    pax_cnt = 0;
    if cnt == 0 || pax_w == 0 {
        return 0;
    }
    let t0 = imp_px_us();
    if pax_live != 0 && (pax_lbad == 1 || pax_lb != PAX_NONE || pax_anydead() == 1) {
        pax_stop();
    }
    let ng = pax_gen + 1;
    if pax_live != 0 && ng >= 2 && pax_await(ng - 2) == 0 {
        pax_stop();
    }
    let len = load64(pax_off + 16 * (cnt - 1)) + load64(pax_off + 16 * (cnt - 1) + 8);
    if len > PAX_STAGE {
        return 0;
    }
    let p = ng % 2;
    let sb = pax_stg + p * PAX_SSZ;
    mem_copy(sb, base, len);
    mem_copy(sb + PAX_STAGE, pax_off, 16 * cnt);
    store64(pax_tab + PAX_CNT + 8 * p, cnt);
    store64(pax_tab + PAX_LOGN + 8 * p, 0);
    store64(pax_tab + PAX_SREQ, ng);
    store64(pax_tab + PAX_SREQ + 8, 0);
    pax_gen = ng;
    // the committer's written-key notes stay off (they would miss the
    // block-level writes since the workers' state), so every read is checked
    exec_par_begin(0);
    if pax_live == 0 {
        store64(pax_tab + PAX_QUIT, 0);
        let i = 0;
        while i < PAX_MAXW fuel PAX_MAXW {
            store64(pax_tab + 8 * i, 0);
            store64(pax_tab + PAX_ACK + 8 * i, ng - 1);
            i = i + 1;
        }
        store64(pax_tab + PAX_FIN, ng - 1);
        store64(pax_tab + PAX_GEN, ng);
        flush();
        let w = 0;
        while w < pax_w fuel PAX_MAXW {
            let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
            if pid == 0 {
                pax_pinw(w);
                pax_worker(w, ng);
            }
            if slt(pid, 0) == 1 {
                break;
            }
            imp_px_pid[w] = pid;
            w = w + 1;
        }
        pax_live = w;
        imp_px_nk = w;
        pax_forks = pax_forks + 1;
        if pax_dp == 1 {
            pax_affine(bufaddr(pax_co));
        } else if pax_pin == 1 {
            pax_affine(bufaddr(pax_cm));
        }
        if w < pax_w {
            pax_stop();
            return 0;
        }
        store64(pax_tab + PAX_SSEQ, 0);
        store64(pax_tab + PAX_PPUB, 0);
        store64(pax_tab + PAX_PPOS, 0);
        exec_par_sh(0, pax_tab, 1);
        let k = 0;
        while k < pax_k fuel PAX_SKMAX {
            store64(pax_tab + PAX_SVER + 64 * k, 0);
            store64(pax_tab + PAX_SVER + 64 * k + 16, 0);
            store64(pax_tab + PAX_SVER + 64 * k + 24, 0);
            store64(pax_tab + PAX_SVER + 64 * k + 32, 0);
            store64(pax_tab + PAX_SACK + 64 * k, ng - 1);
            let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
            if pid == 0 {
                if pax_pp == 1 {
                    pax_pinw(pax_w + k);
                    pax_pshard(k, ng);
                }
                pax_shard(k, ng);
            }
            if slt(pid, 0) == 1 {
                break;
            }
            store64(pax_tab + PAX_SVER + 64 * k + 8, pid);
            k = k + 1;
        }
        pax_kl = k;
        if pax_pp == 1 {
            exec_par_pv(pax_pvm);
        }
        if k < pax_k {
            pax_stop();
            return 0;
        }
    } else {
        // the log of window ng - 1 was published at its last commit
        store64(pax_tab + PAX_FIN, ng - 1);
        store64(pax_tab + PAX_GEN, ng);
    }
    pax_wl = 1;
    pax_lp = p;
    pax_ln = 0;
    pax_seg = 0;
    px_plgn = 0;
    px_plgr = 0;
    pax_lb = PAX_NONE;
    pax_lbad = 0;
    pax_soff = 0;
    pax_cnt = cnt;
    pax_fork_us = pax_fork_us + imp_px_us() - t0;
    return 0;
}

// Ends the workers (the Y line's end, or a log they cannot follow).
fn pax_stop() -> u64 {
    if pax_tab != 0 {
        store64(pax_tab + PAX_QUIT, 1);
    }
    let w = 0;
    while w < pax_live fuel PAX_MAXW {
        let pid = imp_px_pid[w];
        if pid != 0 {
            syscall6(62, pid, 9, 0, 0, 0, 0);
            while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            imp_px_pid[w] = 0;
        }
        w = w + 1;
    }
    w = 0;
    while w < pax_kl fuel PAX_SKMAX {
        let pid = load64(pax_tab + PAX_SVER + 64 * w + 8);
        if pid != 0 {
            syscall6(62, pid, 9, 0, 0, 0, 0);
            while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            store64(pax_tab + PAX_SVER + 64 * w + 8, 0);
        }
        w = w + 1;
    }
    pax_kl = 0;
    exec_par_sh(0, pax_tab, 0);
    pax_live = 0;
    imp_px_nk = 0;
    pax_cnt = 0;
    imp_pa_on = 0;
    pax_wl = 0;
    pax_lb = PAX_NONE;
    return 0;
}

// Before the committer's next block: 1 when it is a window block.
fn pax_before() -> u64 {
    imp_pa_on = 0;
    if pax_w == 0 || pax_i >= pax_cnt {
        return 0;
    }
    if pax_kl != 0 && pax_soff == 0 && pax_lbad == 0 && pax_wl == 1 {
        exec_par_sh(pax_kl, pax_tab, 0);
    } else {
        exec_par_sh(0, pax_tab, 0);
    }
    imp_pa_on = 1;
    imp_pa_tab = pax_tab;
    imp_pa_hdr = pax_tab + PAX_HDR0;
    imp_pa_g = pax_g;
    imp_pa_cap = PAX_CAP;
    imp_pa_gen = pax_gen;
    imp_pa_n = 18446744073709551615;
    store64(pax_tab + PAX_POS, (pax_gen << 32) | pax_g);
    store64(pax_tab + PAX_POSB, (pax_gen << 32) | pax_i);
    return 1;
}

// After it: the next window block, or the end of the window (also when the
// block never reached its transactions: the workers are ended, their
// window's records no longer line up). 1 when no window is open.
fn pax_after() -> u64 {
    if imp_pa_on == 1 {
        imp_pa_on = 0;
        exec_par_sh(0, pax_tab, 0);
        if imp_pa_n == 18446744073709551615 {
            pax_stop();
        } else {
            pax_g = pax_g + imp_pa_n;
            pax_i = pax_i + 1;
            if pax_i >= pax_cnt && pax_pp == 1 {
                // every position of the window decided, with the log
                // that holds them (a shard ends the window once it is final)
                store64(pax_tab + PAX_PPUB, (pax_gen << 32) | (pax_ln >> 3));
                store64(pax_tab + PAX_PPOS, (pax_gen << 32) | pax_g);
            }
        }
    }
    if pax_i >= pax_cnt {
        return 1;
    }
    return 0;
}

// ---- the committer's write log (node/rpc_trace_state.tl) ----
// Entries: kind, length (8-aligned), then 1 account: address (24), nonce,
// balance, code hash; 2 slot: address, slot, value; 3 code: address, code
// length, code; 4 config commitment: address, value; 5 destroyed: address.

// The log's length for the shards: the request's PAX_SREQ + 8 (read by a
// shard only between the committer's post and its verdict, when the
// committer writes nothing).
fn pax_lg_put(kind: u64, len: u64) -> u64 {
    if pax_pp == 1 {
        // TL_PARX_P: a replayed record's writes follow its marker
        if px_pseg == 1 {
            if pax_seg != px_pgk + 1 {
                if pax_lg_raw(6, 24, px_pgk) == 0 {
                    return 0;
                }
                pax_seg = px_pgk + 1;
            }
        } else if pax_seg != 0 {
            if pax_lg_raw(7, 16, 0) == 0 {
                return 0;
            }
            pax_seg = 0;
        }
    }
    if pax_ln + len > PAX_LOGCAP {
        pax_lbad = 1;
        pax_wl = 0;
        pax_soff_now();
        return 0;
    }
    let e = pax_lgm + pax_lp * PAX_LOGCAP + pax_ln;
    store64(e, kind);
    store64(e + 8, len);
    pax_ln = pax_ln + len;
    if pax_pp == 0 {
        store64(pax_tab + PAX_SREQ + 8, pax_ln);
    }
    px_plgn = pax_ln;
    if px_pseg == 0 {
        px_plgr = pax_ln;
    }
    return e;
}

// A marker entry (TL_PARX_P): 6 a replayed record's position x, 7 the end
// of its writes. 0 when the log is full.
fn pax_lg_raw(kind: u64, len: u64, x: u64) -> u64 {
    if pax_ln + len > PAX_LOGCAP {
        pax_lbad = 1;
        pax_wl = 0;
        pax_soff_now();
        return 0;
    }
    let e = pax_lgm + pax_lp * PAX_LOGCAP + pax_ln;
    store64(e, kind);
    store64(e + 8, len);
    if len > 16 {
        store64(e + 16, x);
    }
    pax_ln = pax_ln + len;
    px_plgn = pax_ln;
    return 1;
}

fn pax_lg_begin(r: u64) -> u64 {
    if pax_lb != PAX_NONE || r != IF_OK {
        pax_lbad = 1;            // a block left open, or stacked
        pax_soff_now();
    }
    pax_lb = pax_ln;
    return 0;
}

fn pax_lg_commit() -> u64 {
    pax_lb = PAX_NONE;
    store64(pax_tab + PAX_LOGN + 8 * pax_lp, pax_ln);
    return 0;
}

fn pax_lg_abort() -> u64 {
    let c = load64(pax_tab + PAX_LOGN + 8 * pax_lp);
    if pax_kl != 0 && pax_ln != c {
        // the shards may have applied the aborted block's writes
        pax_lbad = 1;
        pax_soff_now();
    }
    pax_ln = c;
    store64(pax_tab + PAX_SREQ + 8, pax_ln);
    pax_seg = 0;
    px_plgn = pax_ln;
    px_plgr = pax_ln;
    pax_lb = PAX_NONE;
    return 0;
}

fn pax_lg_failed(r: u64) -> u64 {
    if r != IF_OK {
        pax_lbad = 1;
        pax_soff_now();
    }
    return 0;
}

fn pax_lg_acct(a20: u64, nonce: u64, bal32: u64, ch32: u64) -> u64 {
    let e = pax_lg_put(1, 112);
    if e != 0 {
        mem_copy(e + 16, a20, 20);
        store64(e + 40, nonce);
        mem_copy(e + 48, bal32, 32);
        mem_copy(e + 80, ch32, 32);
    }
    return 0;
}

fn pax_lg_slot(a20: u64, k32: u64, v32: u64) -> u64 {
    let e = pax_lg_put(2, 104);
    if e != 0 {
        mem_copy(e + 16, a20, 20);
        mem_copy(e + 40, k32, 32);
        mem_copy(e + 72, v32, 32);
    }
    return 0;
}

fn pax_lg_code(a20: u64, code: u64, n: u64) -> u64 {
    let e = pax_lg_put(3, 48 + (n + 7) / 8 * 8);
    if e != 0 {
        mem_copy(e + 16, a20, 20);
        store64(e + 40, n);
        mem_copy(e + 48, code, n);
    }
    return 0;
}

fn pax_lg_cc(a20: u64, h32: u64) -> u64 {
    let e = pax_lg_put(4, 72);
    if e != 0 {
        mem_copy(e + 16, a20, 20);
        mem_copy(e + 40, h32, 32);
    }
    return 0;
}

fn pax_lg_destroy(a20: u64) -> u64 {
    let e = pax_lg_put(5, 40);
    if e != 0 {
        mem_copy(e + 16, a20, 20);
    }
    return 0;
}

// ---- shards ----

// Log entries [off, n) of log lb written to shard k's state: every account
// entry, the slot entries of the keys it owns; n.
fn pax_sapply(k: u64, lb: u64, off: u64, n: u64) -> u64 {
    while off < n fuel 18446744073709551615 {
        let e = lb + off;
        let op = load64(e);
        if op == 2 {
            if exec_par_own(e + 16, e + 40, pax_k) == k {
                state_sstore(e + 16, e + 40, e + 72);
            }
        } else if op == 1 {
            state_set_account(e + 16, load64(e + 40), e + 48, e + 80);
        } else if op == 3 {
            state_set_code(e + 16, e + 48, load64(e + 40));
        } else if op == 4 {
            state_set_config_commitment(e + 16, e + 40);
        } else if op == 5 {
            state_destroy(e + 16);
        }
        off = off + load64(e + 8);
    }
    return off;
}

var pax_sbeg: u64;           // shard: a block is open over its state for the window's log

// Shard k: window g's log from off to n.
fn pax_sto(k: u64, g: u64, off: u64, n: u64) -> u64 {
    if off >= n || pax_kcan == 1 {
        return n;
    }
    if pax_sbeg == 0 {
        state_begin_block(0, 0);
        pax_sbeg = 1;
    }
    return pax_sapply(k, pax_lgm + (g % 2) * PAX_LOGCAP, off, n);
}

// Shard k: the rest of window g's log (final), then its acknowledgement.
fn pax_sfin(k: u64, g: u64, off: u64) -> u64 {
    pax_sto(k, g, off, load64(pax_tab + PAX_LOGN + 8 * (g % 2)));
    state_par_settle();
    pax_sbeg = 0;
    store64(pax_tab + PAX_SACK + 64 * k, g);
    return 0;
}

// Shard k (forked for window g0) until the committer ends it: answers each
// record posted, following the log between them, and finishes each window
// once its log is final.
fn pax_shard(k: u64, g0: u64) -> u64 {
    if_txquiet = 1;
    pax_wl = 0;
    n_out = 0;
    exec_par_sh(0, 0, 1);
    let cur = g0;
    let off = 0;
    let done = 0;
    let i = 0;
    pax_sbeg = 0;
    let vw = pax_tab + PAX_SVER + 64 * k;
    while 1 == 1 fuel 18446744073709551615 {
        let s = load64(pax_tab + PAX_SSEQ);
        if s > done {
            let g = load64(pax_tab + PAX_SREQ);
            let n = load64(pax_tab + PAX_SREQ + 8);
            let rec = load64(pax_tab + PAX_SREQ + 16);
            let t0 = 0;
            if imp_px_tim != 0 {
                t0 = imp_px_us();
            }
            while cur < g fuel 18446744073709551615 {
                pax_sfin(k, cur, off);
                off = 0;
                cur = cur + 1;
            }
            off = pax_sto(k, cur, off, n);
            let ok = exec_par_scheck(rec, k, pax_k);
            if t0 != 0 {
                store64(vw + 16, load64(vw + 16) + imp_px_us() - t0);
            }
            store64(vw, s * 2 + ok);
            done = s;
            i = 0;
        } else if load64(pax_tab + PAX_FIN) + 1 >= cur + 1 {
            pax_sfin(k, cur, off);
            off = 0;
            cur = cur + 1;
        } else {
            // spin: a record posted is answered on this core at once
            // (a yield, then the quit word, only every 2^20 rounds)
            i = i + 1;
            if (i & 1048575) == 0 {
                pax_quit();
                syscall6(24, 0, 0, 0, 0, 0, 0);
            }
        }
    }
    return 0;
}

// ---- pipelined shards (TL_PARX_P) ----

// Shard: gives up (the committer sees it exit and checks every read itself).
var pax_pmsg: [u8; 16] = "parx_pfail 000\n";

fn pax_pfail(why: u64) -> u64 {
    store8(bufaddr(pax_pmsg) + 11, 48 + (why / 100) % 10);
    store8(bufaddr(pax_pmsg) + 12, 48 + (why / 10) % 10);
    store8(bufaddr(pax_pmsg) + 13, 48 + why % 10);
    syscall6(1, 2, bufaddr(pax_pmsg), 15, 0, 0, 0);
    syscall6(231, 1, 0, 0, 0, 0, 0);
    return 0;
}

// Shard: undoes what it applied ahead of the decided positions.
fn pax_prev() -> u64 {
    if pax_ps > pax_pc {
        state_revert(load64(pax_pcp + 8 * pax_pc));
        pax_ps = pax_pc;
        pax_prb = pax_prb + 1;
    }
    pax_pblk = PAX_NONE;
    return 0;
}

// Shard k: the record of window g at position j applied to its copy
// without a check (the committer replayed it).
fn pax_papp(k: u64, g: u64, j: u64) -> u64 {
    let h = pax_tab + PAX_HDR0 + PX_HDR * j;
    let st = load64(h);
    if (st >> 8) != g || (st & 255) != 1 {
        pax_pfail(1);
    }
    if exec_par_papply(pax_tab + load64(h + 8), k, pax_k) != IF_OK {
        pax_pfail(2);
    }
    return 0;
}

// Shard k: positions of window g below j are decided. A replayed one it
// applied ahead stays, one it did not is applied now; one the committer
// ran itself (its writes, if any, came as other log entries) undoes what
// was applied from it on.
fn pax_psettle(k: u64, g: u64, j: u64) -> u64 {
    let dec = pax_pvm + 8 * PAX_SKMAX * PAX_CAP;
    while pax_pc < j fuel 18446744073709551615 {
        let pos = pax_pc;
        if load64(dec + 8 * pos) == ((g << 8) | 1) {
            if pos >= pax_ps {
                pax_papp(k, g, pos);
                pax_ps = pos + 1;
            }
        } else {
            if pos < pax_ps {
                state_revert(load64(pax_pcp + 8 * pos));
                pax_prb = pax_prb + 1;
            }
            pax_ps = pos + 1;
        }
        pax_pc = pos + 1;
    }
    if pax_pblk != PAX_NONE && pax_pblk < pax_pc {
        pax_pblk = PAX_NONE;
    }
    return 0;
}

// Shard k: entry e of the committer's log, not a replayed record's, to its
// copy: every account-level entry, the slot entries of the keys it owns.
fn pax_plog(k: u64, e: u64) -> u64 {
    let op = load64(e);
    let r = IF_OK;
    if op == 2 {
        if exec_par_own(e + 16, e + 40, pax_k) == k {
            r = state_sstore(e + 16, e + 40, e + 72);
        }
    } else if op == 1 {
        r = state_set_account(e + 16, load64(e + 40), e + 48, e + 80);
    } else if op == 3 {
        r = state_set_code(e + 16, e + 48, load64(e + 40));
    } else if op == 4 {
        r = state_set_config_commitment(e + 16, e + 40);
    } else if op == 5 {
        r = state_destroy(e + 16);
    }
    if r == IF_UNAVAILABLE {
        pax_pfail(3);
    }
    return 0;
}

// Shard k: window g's log lb from off to n; the new offset.
fn pax_pcons(k: u64, g: u64, lb: u64, off: u64, n: u64) -> u64 {
    while off < n fuel 18446744073709551615 {
        let e = lb + off;
        let op = load64(e);
        if op == 6 {
            let j = load64(e + 16);
            pax_psettle(k, g, j);
            if pax_pc != j {
                pax_pfail(4);
            }
            if pax_ps == j {
                pax_papp(k, g, j);
                pax_ps = j + 1;
            }
            pax_pc = j + 1;
            if pax_pblk != PAX_NONE && pax_pblk < pax_pc {
                pax_pblk = PAX_NONE;
            }
            pax_pmode = 1;           // its writes: what the record wrote
        } else if op == 7 {
            pax_pmode = 0;
        } else if pax_pmode == 0 && op >= 1 && op <= 5 {
            pax_prev();
            pax_plog(k, e);
        }
        let l = load64(e + 8);
        if l == 0 {
            pax_pfail(5);
        }
        off = off + l;
    }
    return off;
}

// Shard k over window g until its log is final and applied.
fn pax_pwin(k: u64, g: u64) -> u64 {
    let p = g % 2;
    let lb = pax_lgm + p * PAX_LOGCAP;
    state_begin_block(0, 0);
    pax_pc = 0;
    pax_ps = 0;
    pax_pblk = PAX_NONE;
    pax_pmode = 0;
    let off = 0;
    let i = 0;
    let vw = pax_pvm + 8 * k * PAX_CAP;
    let tag = (g & 32767) << 2;
    let sv = pax_tab + PAX_SVER + 64 * k;
    let cap = PAX_CAP;           // window positions (the headers)
    while 1 == 1 fuel 18446744073709551615 {
        let fin = 0;
        if load64(pax_tab + PAX_FIN) + 1 >= g + 1 {
            fin = 1;
        }
        let pos = load64(pax_tab + PAX_PPOS);
        let pub = load64(pax_tab + PAX_PPUB);
        let kc = 0;
        if (pos >> 32) == g {
            kc = pos & 4294967295;
        }
        let n = off;
        if (pub >> 32) == g && ((pub & 4294967295) << 3) > off {
            n = (pub & 4294967295) << 3;
        }
        if fin == 1 {
            n = load64(pax_tab + PAX_LOGN + 8 * p);
            if off > n {
                pax_pfail(6);         // the log was cut (an aborted block)
            }
        }
        let t0 = 0;
        if imp_px_tim != 0 {
            t0 = imp_px_us();
        }
        let busy = 0;
        if off < n {
            off = pax_pcons(k, g, lb, off, n);
            busy = 1;
        }
        if kc > pax_pc {
            pax_psettle(k, g, kc);
            busy = 1;
        }
        if fin == 1 && off >= n {
            pax_prev();
            break;
        }
        if pax_ps == pax_pc && pax_pnx - pax_pset > PAX_PSET {
            // nothing applied ahead: forget the journal (and the dirty
            // marks) so far, which the window would otherwise fill
            state_par_settle();
            state_begin_block(0, 0);
            pax_pset = pax_pnx;
        }
        if pax_pblk == PAX_NONE && pax_ps < pax_pc + pax_pd && pax_ps < cap {
            let h = pax_tab + PAX_HDR0 + PX_HDR * pax_ps;
            let st = load64(h);
            if (st >> 8) == g {
                if (st & 255) == 1 {
                    store64(pax_pcp + 8 * pax_ps, state_checkpoint());
                    let rec = pax_tab + load64(h + 8);
                    let r = exec_par_pcheck(rec, k, pax_k);
                    if pax_kcan == 2 {
                        r = 1;           // canary: every record accepted unchecked
                    }
                    pax_pnx = pax_pnx + 1;
                    store64(vw + 8 * pax_ps, ((off >> 3) << 36) | (pax_pc << 17) | tag | r);
                    if r == 1 {
                        if exec_par_papply(rec, k, pax_k) != IF_OK {
                            pax_pfail(7);
                        }
                        pax_ps = pax_ps + 1;
                    } else {
                        pax_pblk = pax_ps;
                    }
                } else {
                    pax_pblk = pax_ps;   // the committer runs it
                }
                busy = 1;
            }
        }
        if busy == 1 {
            i = 0;
            if t0 != 0 {
                store64(sv + 16, load64(sv + 16) + imp_px_us() - t0);
            }
        } else {
            // spin on this core, with a short delay between looks so the
            // polling does not keep pulling the lines the workers and the
            // committer write (headers, log words); a sched_yield would
            // hand the core away and add its wake-up to every verdict.
            // The quit word every 2^16 rounds.
            i = i + 1;
            let z = 0;
            while z < 128 fuel 128 {
                z = z + 1;
            }
            if (i & 65535) == 0 {
                pax_quit();
            }
        }
    }
    store64(sv + 24, pax_prb);
    store64(sv + 32, pax_pnx);
    state_par_settle();
    return 0;
}

// Pipelined shard k (forked for window g0) until the committer ends it.
fn pax_pshard(k: u64, g0: u64) -> u64 {
    if_txquiet = 1;
    pax_wl = 0;
    n_out = 0;
    exec_par_sh(0, 0, 1);
    exec_par_pv(0);
    pax_pcp = mmap(8 * PAX_CAP);
    let g = g0;
    while 1 == 1 fuel 18446744073709551615 {
        let i = 0;
        while load64(pax_tab + PAX_GEN) < g fuel 18446744073709551615 {
            pax_quit();
            pax_nap(i);
            i = i + 1;
        }
        pax_pwin(k, g);
        store64(pax_tab + PAX_SACK + 64 * k, g);
        g = g + 1;
    }
    return 0;
}

// ---- workers ----

// Window block i decoded in place (the parse tables' block 0): its
// transaction count, or 2^64 - 1 when it does not decode.
fn pax_decode(i: u64) -> u64 {
    let p = pax_base + load64(pax_off + 16 * i);
    let len = load64(pax_off + 16 * i + 8);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, p, p + len);
    if e != 0 || rd_end != p + len {
        return 18446744073709551615;
    }
    return pl[fld(0, B_TXS)];
}

// Worker w (forked for window g0) until the committer ends it: runs its
// part of each window it reaches before the committer moved past it, then
// replays the window's log; never flushes anything.
fn pax_worker(w: u64, g0: u64) -> u64 {
    if_txquiet = 1;
    pax_wl = 0;
    exec_par_keep(1);            // a record's writes go to this worker's state as it runs
    let g = g0;
    while 1 == 1 fuel 18446744073709551615 {
        n_out = 0;
        let cur = load64(pax_tab + PAX_GEN);
        let i = 0;
        while cur < g fuel 18446744073709551615 {
            pax_quit();
            pax_nap(i);
            i = i + 1;
            cur = load64(pax_tab + PAX_GEN);
        }
        if cur == g {
            let p = g % 2;
            pax_gen = g;
            pax_base = pax_stg + p * PAX_SSZ;
            pax_off = pax_base + PAX_STAGE;
            pax_open = 0;
            pax_child(w, load64(pax_tab + PAX_CNT + 8 * p));
            if pax_open == 1 {
                state_abort();
                pax_open = 0;
            }
        }
        pax_follow(g);
        store64(pax_tab + PAX_ACK + 8 * w, g);
        g = g + 1;
    }
    return 0;
}

fn pax_quit() -> u64 {
    if load64(pax_tab + PAX_QUIT) != 0 {
        syscall6(231, 0, 0, 0, 0, 0, 0);
    }
    return 0;
}

// 1 once the committer moved past window g.
fn pax_past(g: u64) -> u64 {
    if load64(pax_tab + PAX_GEN) > g {
        return 1;
    }
    return 0;
}

// The committer's log of window g over this worker's state, as it grows,
// until it is final.
fn pax_follow(g: u64) -> u64 {
    let p = g % 2;
    let lb = pax_lgm + p * PAX_LOGCAP;
    let off = 0;
    let begun = 0;
    let i = 0;
    while 1 == 1 fuel 18446744073709551615 {
        let fin = 0;
        if load64(pax_tab + PAX_FIN) + 1 >= g + 1 {
            fin = 1;
        }
        let n = load64(pax_tab + PAX_LOGN + 8 * p);
        if off < n {
            if begun == 0 {
                state_begin_block(0, 0);
                begun = 1;
            }
            off = pax_apply(lb, off, n);
            i = 0;
        } else if fin == 1 {
            break;
        } else {
            pax_quit();
            pax_nap(i);
            i = i + 1;
        }
    }
    state_par_settle();
    return 0;
}

// Log entries [off, n) of log lb written to this worker's state: n.
fn pax_apply(lb: u64, off: u64, n: u64) -> u64 {
    while off < n fuel 18446744073709551615 {
        let e = lb + off;
        let k = load64(e);
        if k == 1 {
            state_set_account(e + 16, load64(e + 40), e + 48, e + 80);
        } else if k == 2 {
            state_sstore(e + 16, e + 40, e + 72);
        } else if k == 3 {
            state_set_code(e + 16, e + 48, load64(e + 40));
        } else if k == 4 {
            state_set_config_commitment(e + 16, e + 40);
        } else if k == 5 {
            state_destroy(e + 16);
        }
        off = off + load64(e + 8);
    }
    return off;
}

// Worker w over cnt window blocks in slices of PAX_SUB blocks. Phase 1 of
// a slice (every worker its share of the senders) runs ahead: past the
// slice phase 2 is in, and two slices past the committer's block, so the
// committer never waits for a sender while workers run records. Phase 2 of
// a block waits until every worker did phase 1 of its slice (the owners are
// known) and skips a block the committer is past. Stops early once the
// committer moved past the window.
const PAX_SUB = 32;
var pax_pos: u64;           // worker: bytes of its region used
var pax_bad: u64;           // worker: a block did not decode or open
var pax_bn: u64;            // worker: per window block, its transactions (phase 1)

fn pax_child(w: u64, cnt: u64) -> u64 {
    pax_pos = 0;
    pax_bad = 0;
    let ns = (cnt + PAX_SUB - 1) / PAX_SUB;
    let f = 0;                   // slices this worker did phase 1 of
    let fg = 0;                  // window transactions before slice f
    let pb = 0;                  // the next block of phase 2
    let pg = 0;                  // window transactions before it
    while pb < cnt && pax_bad == 0 fuel 18446744073709551615 {
        let cb = 0;
        let cp = load64(pax_tab + PAX_POSB);
        if (cp >> 32) == pax_gen {
            cb = cp & 4294967295;
        }
        if f < ns && (f * PAX_SUB <= pb || f * PAX_SUB < cb + 2 * PAX_SUB) {
            let e = f * PAX_SUB + PAX_SUB;
            if e > cnt {
                e = cnt;
            }
            fg = pax_p1(w, f * PAX_SUB, e, fg);
            f = f + 1;
            store64(pax_tab + 8 * w, (pax_gen << 24) | f);
        } else {
            if pax_bar(pb / PAX_SUB + 1) == 0 {
                return 0;
            }
            if pb >= cb {
                pax_p2(w, pb, pb + 1, pg);
            }
            pg = pg + load64(pax_bn + 8 * pb);
            pb = pb + 1;
            if pax_past(pax_gen) == 1 {
                return 0;
            }
        }
    }
    return 0;
}

// Until every worker did phase 1 of slices below s; 0 when the committer
// moved past the window.
fn pax_bar(s: u64) -> u64 {
    let v = 0;
    let i = 0;
    while v < pax_w fuel 18446744073709551615 {
        if load64(pax_tab + 8 * v) >= ((pax_gen << 24) | s) {
            v = v + 1;
        } else {
            if pax_past(pax_gen) == 1 {
                return 0;
            }
            pax_quit();
            pax_nap(i);
            i = i + 1;
        }
    }
    return 1;
}

// Phase 1 of blocks [i, e) (transactions from g): the senders and owners of
// g % pax_w == w; the window transactions after block e - 1.
fn pax_p1(w: u64, i: u64, e: u64, g: u64) -> u64 {
    let hb = pax_tab + PAX_HDR0;
    let gen = pax_gen << 8;
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad = 1;
            return g;
        }
        store64(pax_bn + 8 * i, n);
        let txs = fld(0, B_TXS);
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            let gk = g + k;
            if gk < PAX_CAP && gk % pax_w == w {
                let h = hb + PX_HDR * gk;
                store64(h + 56, 0);
                let t = pv[txs] + k;
                if imp_is_system(t) == 1 {
                    store64(h + 24, 0);
                    store64(h, gen | 2);
                } else if recover_sender(t, h + 32) != IF_OK {
                    store64(h + 24, 0);
                    store64(h, gen | 3);
                } else {
                    store64(h + 24, 1 + load64(h + 32) % pax_w);
                }
                store64(h + 64, pax_gen);    // the sender is in: import.tl runs the tx without its record
            }
            k = k + 1;
        }
        g = g + n;
        i = i + 1;
    }
    return g;
}

// Phase 2 of blocks [i, e): this worker's senders, block by block over its
// own state.
fn pax_p2(w: u64, i: u64, e: u64, g: u64) -> u64 {
    let hb = pax_tab + PAX_HDR0;
    let reg = pax_tab + PAX_HDR0 + PX_HDR * PAX_CAP + w * PAX_WREG;
    let gen = pax_gen << 8;
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad = 1;
            return 0;
        }
        let cp = load64(pax_tab + PAX_POS);
        let past = 0;
        if (cp >> 32) == pax_gen {
            past = cp & 4294967295;      // window transactions the committer is past
        }
        if g + n <= past {
            g = g + n;
            i = i + 1;
            continue;
        }
        let hdr = fld(0, 0);
        let txs = fld(0, B_TXS);
        let env = imp_block_env(hdr);
        if state_begin_block(imp_u(hdr, I_NUMBER), 0) != IF_OK {
            pax_bad = 1;
            return 0;
        }
        pax_open = 1;
        exec_block_begin(env);
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            let gk = g + k;
            let h = hb + PX_HDR * gk;
            if gk < PAX_CAP && gk >= past && load64(h + 24) == w + 1 {
                let c0 = imp_px_us();
                mem_copy(pax_snd, h + 32, 20);
                let z = 20;
                while z < 32 fuel 12 {
                    store8(pax_snd + z, 0);
                    z = z + 1;
                }
                let len = 0;
                exec_par_sync();
                if PAX_WREG - pax_pos > 65536 {
                    len = exec_par_run(pv[txs] + k, pax_snd, env, reg + pax_pos, PAX_WREG - pax_pos);
                }
                if len == 0 {
                    store64(h, gen | 2);
                } else {
                    store64(h + 8, reg + pax_pos - pax_tab);
                    store64(h + 16, len);
                    store64(h + 56, (imp_px_us() - c0) << 32);
                    store64(h, gen | 1);
                    pax_pos = pax_pos + len;
                }
            }
            k = k + 1;
        }
        g = g + n;
        i = i + 1;
    }
    return 0;
}

// The summary's fields (with TL_PARX only).
fn pax_summary() -> u64 {
    if pax_w == 0 {
        return 0;
    }
    let s = bufaddr(pax_lbl);
    imp_px_put(s, 14);
    put_num(pax_gen);
    imp_px_put(s + 14, 14);
    put_num(pax_fork_us);
    imp_px_put(s + 28, 10);
    put_num(imp_px_rep);
    imp_px_put(s + 38, 10);
    put_num(imp_px_run);
    imp_px_put(s + 48, 14);
    put_num(imp_px_tw);
    imp_px_put(s + 62, 16);
    put_num(imp_px_tc);
    imp_px_put(s + 78, 15);
    put_num(imp_px_tl);
    imp_px_put(s + 93, 12);
    put_num(pax_forks);
    imp_px_put(s + 105, 14);
    put_num(pax_w);
    if pax_pp == 1 {
        let q = bufaddr(pax_lbl4);
        imp_px_put(q, 8);
        put_num(pax_k);
        imp_px_put(q + 8, 11);
        put_num(exec_par_stat(10));
        imp_px_put(q + 19, 11);
        put_num(exec_par_stat(11));
        imp_px_put(q + 30, 15);
        put_num(exec_par_stat(12));
        // TL_PAR_TIME: the busiest shard; times shards undid work ahead
        let b = 0;
        let rb = 0;
        let j = 0;
        while j < pax_k fuel PAX_SKMAX {
            let x = load64(pax_tab + PAX_SVER + 64 * j + 16);
            if x > b {
                b = x;
            }
            rb = rb + load64(pax_tab + PAX_SVER + 64 * j + 24);
            j = j + 1;
        }
        imp_px_put(q + 45, 15);
        put_num(b);
        imp_px_put(q + 60, 10);
        put_num(rb);
    } else if pax_k != 0 {
        let t = bufaddr(pax_lbl2);
        imp_px_put(t, 8);
        put_num(pax_k);
        imp_px_put(t + 8, 11);
        put_num(exec_par_stat(7));
        imp_px_put(t + 19, 11);
        put_num(exec_par_stat(8));
        imp_px_put(t + 30, 15);
        put_num(exec_par_stat(9));
        // TL_PAR_TIME: the slowest shard's time applying and checking
        let b = 0;
        let j = 0;
        while j < pax_k fuel PAX_SKMAX {
            let x = load64(pax_tab + PAX_SVER + 64 * j + 16);
            if x > b {
                b = x;
            }
            j = j + 1;
        }
        let u = bufaddr(pax_lbl3);
        imp_px_put(u, 15);
        put_num(b);
    }
    if imp_px_tim != 0 {
        let u = bufaddr(pax_lbl3);
        imp_px_put(u + 15, 12);
        put_num(exec_par_stat(0));
        imp_px_put(u + 27, 12);
        put_num(exec_par_stat(1));
    }
    return 0;
}

@legacy;
