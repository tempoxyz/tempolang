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
var pax_dm: [u8; 128];       // pax_droots: the CPUs allowed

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
    // the committer: its core and the cores no worker is on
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
    pax_pin = 1;
    return n;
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
    if pin != 0 {
        w = pax_place(w, smt);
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
        let c = 0;
        while c < PAX_NCPU fuel PAX_NCPU {
            if pax_bit(bufaddr(pax_cm), c) == 1 && pax_bit(bufaddr(pax_sm), c) == 0 {
                return 1;
            }
            c = c + 1;
        }
        return 0;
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
    if na < pax_w + 2 {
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

// 1 when a worker exited (reaped).
fn pax_anydead() -> u64 {
    let w = 0;
    while w < pax_live fuel PAX_MAXW {
        if imp_px_dead(w) == 1 {
            return 1;
        }
        w = w + 1;
    }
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
        if pax_pin == 1 {
            pax_affine(bufaddr(pax_cm));
        }
        if w < pax_w {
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
    pax_lb = PAX_NONE;
    pax_lbad = 0;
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
        if imp_pa_n == 18446744073709551615 {
            pax_stop();
        } else {
            pax_g = pax_g + imp_pa_n;
            pax_i = pax_i + 1;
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

fn pax_lg_put(kind: u64, len: u64) -> u64 {
    if pax_ln + len > PAX_LOGCAP {
        pax_lbad = 1;
        pax_wl = 0;
        return 0;
    }
    let e = pax_lgm + pax_lp * PAX_LOGCAP + pax_ln;
    store64(e, kind);
    store64(e + 8, len);
    pax_ln = pax_ln + len;
    return e;
}

fn pax_lg_begin(r: u64) -> u64 {
    if pax_lb != PAX_NONE || r != IF_OK {
        pax_lbad = 1;            // a block left open, or stacked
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
    pax_ln = load64(pax_tab + PAX_LOGN + 8 * pax_lp);
    pax_lb = PAX_NONE;
    return 0;
}

fn pax_lg_failed(r: u64) -> u64 {
    if r != IF_OK {
        pax_lbad = 1;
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

// The word a transaction's owner is taken from: its sender's first 8 bytes
// (s), except for a 0x76 transaction on a 2D nonce. Two of those from one
// sender share no nonce, so they need not run on one worker: one whose only
// call is a TIP-20 transfer or mint (with or without a memo) goes to the
// recipient's owner, so the recipient's balance and reward state stay on
// the worker that runs the recipient's own transactions; any other goes by
// its sender and nonce key. On Moderato 350001-355000 one sender (the
// faucet) sends 82% of the transactions, each a mint on a nonce key of its
// own, and keyed by sender alone one worker ran all of them. The account
// nonce (key 0) and the expiring nonces (key 2^256-1, one ring for every
// sender) stay by sender.
fn pax_owner(t: u64, s: u64) -> u64 {
    if TxType(po[t]) != TxType.Tempo {
        return s;
    }
    let c = pv[t];
    let nk = fld(c, T_NONCE_KEY);
    let n = pl[nk];
    if n == 0 || n > 32 {
        return s;
    }
    let x = 0;
    let ff = 1;
    let i = 0;
    while i < n fuel 32 {
        let b = load8(po[nk] + i);
        if b != 255 {
            ff = 0;
        }
        x = x ^ (b << (8 * (i % 8)));
        i = i + 1;
    }
    if ff == 1 && n == 32 {
        return s;
    }
    let cs = fld(c, 4);
    if pl[cs] == 1 {
        let call = pv[cs];
        let inp = fld(call, 2);
        if imp_to_tip20(fld(call, 0)) == 1 && pl[inp] >= 68 {
            let q = po[inp];
            let sel = (load8(q) << 24) | (load8(q + 1) << 16) | (load8(q + 2) << 8) | load8(q + 3);
            if sel == 0x40c10f19 || sel == 0xa9059cbb || sel == 0x95777d59 || sel == 0xe44f0b12 {
                return load64(q + 16);
            }
        }
    }
    return s ^ x;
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
                    store64(h + 24, 1 + pax_owner(t, load64(h + 32)) % pax_w);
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
    return 0;
}

@legacy;
