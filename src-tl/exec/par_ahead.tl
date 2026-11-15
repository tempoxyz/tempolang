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
const PAX_TABW = 2359808;    // words of the control page and the headers: (PAX_HDR0 + PX_HDR * PAX_CAP) / 8
const PAX_HW = 9;            // words per header (PX_HDR / 8)
const PAX_BAD = 96;          // exit code of the halting checks below
@range(64) var pax_w: u64;   // workers (0: off)
@range(65536) var pax_win: u64;  // blocks per window
@range(140737488355328) var pax_tab: u64;  // the shared mapping
@range(140737488355328) var pax_stg: u64;  // the two staging buffers
@range(140737488355328) var pax_lgm: u64;  // the two write logs
var pax_off: u64;            // per window block: offset, length (worker: in its staging buffer)
@range(65536) var pax_cnt: u64;  // blocks in this window
var pax_i: u64;              // window blocks the committer consumed
var pax_g: u64;              // window transactions before block pax_i
@range(64) var pax_live: u64;    // workers forked and running
var pax_base: u64;           // the window's first byte (worker: in its staging buffer)
var pax_snd: u64;            // worker: sender scratch (32 bytes)
var pax_gen: u64;            // window generation (headers of older ones are pending)
var pax_fork_us: u64;        // committer: starting windows (forks, staging, waiting for workers)
var pax_forks: u64;          // times the workers were forked
var pax_wl: u64;             // committer: 1 while writes go to the log
@range(1) var pax_lp: u64;   // the log being written (parity)
@range(1073741824) var pax_ln: u64;  // its bytes, the open block's too
var pax_lb: u64;             // the open block's first byte (PAX_NONE: none)
var pax_lbad: u64;           // 1: the log missed something (fork afresh)
var pax_open: u64;           // worker: a window block is open over its state
var pax_lbl: [u8; 120] = " parx_windows= parx_fork_us= parx_rep= parx_run= parx_wait_us= parx_commit_us= parx_local_us= parx_forks=";
var pax_env: [u8; 24] = "/proc/self/environ";
var pax_k1: [u8; 16] = "TL_PARX=";
var pax_k2: [u8; 16] = "TL_PARX_WIN=";
var pax_k3: [u8; 16] = "TL_PARX_WAIT=";

// Halts on a state the committer and workers never reach (each check stands
// where the unchecked code trapped or read past a buffer).
fn pax_bad() -> u64 {
    rt_fatal(PAX_BAD);
    return 0;
}

// Word o / 8 (o a multiple of 8) of the control page and headers.
@pre(o < 18878464) fn pax_tld(o: u64) -> u64 {
    return span_ld64(pax_tab, PAX_TABW, o / 8);
}

@pre(o < 18878464) fn pax_tst(o: u64, v: u64) -> u64 {
    return span_st64(pax_tab, PAX_TABW, o / 8, v);
}

// Word f of transaction header gk (import.tl's PX_HDR layout).
@pre(gk < PAX_CAP && f < PAX_HW) fn pax_hld(gk: u64, f: u64) -> u64 {
    return span_ld64(pax_tab, PAX_TABW, PAX_HDR0 / 8 + PAX_HW * gk + f);
}

@pre(gk < PAX_CAP && f < PAX_HW) fn pax_hst(gk: u64, f: u64, v: u64) -> u64 {
    return span_st64(pax_tab, PAX_TABW, PAX_HDR0 / 8 + PAX_HW * gk + f, v);
}

// MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE, read and write: 0 on failure.
@trusted("mmap(2) of n bytes, shared and anonymous; 0 on failure") fn pax_shm(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}

// /proc/self/environ into b[0..cap): its length.
@trusted("open, read and close of /proc/self/environ into the caller's cap bytes at b") fn pax_env_read(b: u64, cap: u64) -> u64 {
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
    return n;
}

fn pax_init() -> u64 {
    if pax_off != 0 {
        return 0;
    }
    pax_off = fk_alloc(16 * 65536);
    pax_snd = fk_alloc(64);
    pax_bn = fk_alloc(8 * 65536);
    pax_lb = PAX_NONE;
    let cap = 1048576;
    let b = rt_mmap(cap);
    let n = pax_env_read(b, cap);
    let w = pax_getenv(b, n, bufaddr(pax_k1), 8, 0);
    let win = pax_getenv(b, n, bufaddr(pax_k2), 12, 1024);
    imp_pa_wait = pax_getenv(b, n, bufaddr(pax_k3), 13, 0);
    if win == 0 {
        win = 1;
    }
    if win > 65536 {
        win = 65536;
    }
    pax_win = win;
    if w > PAX_MAXW {
        w = PAX_MAXW;
    }
    if w == 0 || pax_settle() != 0 {
        return 0;                // (the workers need the full state)
    }
    let m = pax_shm(PAX_HDR0 + PX_HDR * PAX_CAP + w * PAX_WREG);
    let s = pax_shm(2 * PAX_SSZ);
    let l = pax_shm(2 * PAX_LOGCAP);
    if m == 0 || s == 0 || l == 0 {
        return 0;
    }
    if m >= 140737488355328 || s >= 140737488355328 || l >= 140737488355328 {
        return pax_bad();        // user mappings lie below 2^47
    }
    pax_tab = m;
    pax_stg = s;
    pax_lgm = l;
    pax_w = w;
    return 0;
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
        if pax_dead(w) == 1 {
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
        let a = pax_tld(PAX_ACK + 8 * w);
        if a == 18446744073709551615 {
            return pax_bad();    // a + 1 overflows
        }
        if a + 1 >= g + 1 {
            w = w + 1;
        } else {
            i = (i & 255) + 1;
            if (i & 255) == 0 && pax_anydead() == 1 {
                return 0;
            }
            pax_yield();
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
    if cnt > 65536 {
        return pax_bad();        // pax_off holds 65536 slots
    }
    let t0 = pax_us();
    if pax_live != 0 && (pax_lbad == 1 || pax_lb != PAX_NONE || pax_anydead() == 1) {
        pax_stop();
    }
    if pax_gen == 18446744073709551615 {
        return pax_bad();
    }
    let ng = pax_gen + 1;
    if pax_live != 0 && ng >= 2 && pax_await(ng - 2) == 0 {
        pax_stop();
    }
    let o = span_ld64(pax_off, 131072, 2 * (cnt - 1));
    let ol = span_ld64(pax_off, 131072, 2 * (cnt - 1) + 1);
    if o > PAX_STAGE || ol > PAX_STAGE - o {
        return 0;
    }
    let len = o + ol;
    let p = ng % 2;
    let sb = pax_stg + p * PAX_SSZ;
    sx_bytes_copy(sb, base, len);
    sx_bytes_copy(sb + PAX_STAGE, pax_off, 16 * cnt);
    pax_tst(PAX_CNT + 8 * p, cnt);
    pax_tst(PAX_LOGN + 8 * p, 0);
    pax_gen = ng;
    // the committer's written-key notes stay off (they would miss the
    // block-level writes since the workers' state), so every read is checked
    pax_par_begin(0);
    if pax_live == 0 {
        pax_tst(PAX_QUIT, 0);
        let i = 0;
        while i < PAX_MAXW fuel PAX_MAXW {
            pax_tst(8 * i, 0);
            pax_tst(PAX_ACK + 8 * i, ng - 1);
            i = i + 1;
        }
        pax_tst(PAX_FIN, ng - 1);
        pax_tst(PAX_GEN, ng);
        flush();
        let w = 0;
        while w < pax_w fuel PAX_MAXW {
            let pid = pax_fork();
            if pid == 0 {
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
        let nf = pax_forks;
        if nf == 18446744073709551615 {
            return pax_bad();
        }
        pax_forks = nf + 1;
        if w < pax_w {
            pax_stop();
            return 0;
        }
    } else {
        // the log of window ng - 1 was published at its last commit
        pax_tst(PAX_FIN, ng - 1);
        pax_tst(PAX_GEN, ng);
    }
    pax_wl = 1;
    pax_lp = p;
    pax_ln = 0;
    pax_lb = PAX_NONE;
    pax_lbad = 0;
    pax_cnt = cnt;
    let d = pax_since(t0);
    let fu = pax_fork_us;
    if d >= 4294967296 || fu >= 18446744069414584320 {
        return pax_bad();        // microseconds of a run stay far below 2^63
    }
    pax_fork_us = fu + d;
    return 0;
}

// Ends the workers (the Y line's end, or a log they cannot follow).
fn pax_stop() -> u64 {
    if pax_tab != 0 {
        pax_tst(PAX_QUIT, 1);
    }
    let w = 0;
    while w < pax_live fuel PAX_MAXW {
        let pid = imp_px_pid[w];
        if pid != 0 {
            pax_reap(pid);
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
    pax_tst(PAX_POS, (pax_gen << 32) | pax_g);
    pax_tst(PAX_POSB, (pax_gen << 32) | pax_i);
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
            let n = imp_pa_n;
            let g = pax_g;
            let i = pax_i;
            if n > IMP_MAX_TX || g >= 18446744069414584320 || i >= pax_cnt {
                return pax_bad();    // a block's transactions; pax_before checked pax_i
            }
            pax_g = g + n;
            pax_i = i + 1;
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

// An entry of len bytes (8-aligned, at least 40): its address, 0 when the
// log is full.
@pre(len >= 40) fn pax_lg_put(kind: u64, len: u64) -> u64 {
    let ln = pax_ln;
    if len > PAX_LOGCAP - ln {
        pax_lbad = 1;
        pax_wl = 0;
        return 0;
    }
    let e = pax_lgm + pax_lp * PAX_LOGCAP + ln;
    span_st64(e, len / 8, 0, kind);
    span_st64(e, len / 8, 1, len);
    let nl = ln + len;
    if nl > PAX_LOGCAP {
        return pax_bad();        // len fits, checked above
    }
    pax_ln = nl;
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
    pax_tst(PAX_LOGN + 8 * pax_lp, pax_ln);
    return 0;
}

fn pax_lg_abort() -> u64 {
    let n = pax_tld(PAX_LOGN + 8 * pax_lp);
    if n > PAX_LOGCAP {
        return pax_bad();        // pax_lg_commit stores pax_ln
    }
    pax_ln = n;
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
        sx_bytes_copy(e + 16, a20, 20);
        span_st64(e, 14, 5, nonce);
        sx_bytes_copy(e + 48, bal32, 32);
        sx_bytes_copy(e + 80, ch32, 32);
    }
    return 0;
}

fn pax_lg_slot(a20: u64, k32: u64, v32: u64) -> u64 {
    let e = pax_lg_put(2, 104);
    if e != 0 {
        sx_bytes_copy(e + 16, a20, 20);
        sx_bytes_copy(e + 40, k32, 32);
        sx_bytes_copy(e + 72, v32, 32);
    }
    return 0;
}

fn pax_lg_code(a20: u64, code: u64, n: u64) -> u64 {
    if n > PAX_LOGCAP {
        pax_lbad = 1;            // pax_lg_put's full log
        pax_wl = 0;
        return 0;
    }
    let e = pax_lg_put(3, 48 + (n + 7) / 8 * 8);
    if e != 0 {
        sx_bytes_copy(e + 16, a20, 20);
        span_st64(e, 6, 5, n);
        sx_bytes_copy(e + 48, code, n);
    }
    return 0;
}

fn pax_lg_cc(a20: u64, h32: u64) -> u64 {
    let e = pax_lg_put(4, 72);
    if e != 0 {
        sx_bytes_copy(e + 16, a20, 20);
        sx_bytes_copy(e + 40, h32, 32);
    }
    return 0;
}

fn pax_lg_destroy(a20: u64) -> u64 {
    let e = pax_lg_put(5, 40);
    if e != 0 {
        sx_bytes_copy(e + 16, a20, 20);
    }
    return 0;
}

// ---- workers ----

// Window block i decoded in place (the parse tables' block 0): its
// transaction count, or 2^64 - 1 when it does not decode.
@pre(i < 65536) fn pax_decode(i: u64) -> u64 {
    let o = span_ld64(pax_off, 131072, 2 * i);
    let len = span_ld64(pax_off, 131072, 2 * i + 1);
    if o > PAX_STAGE || len > PAX_STAGE - o {
        return pax_bad();        // the committer staged the window's blocks inside PAX_STAGE
    }
    if pax_dec(pax_base + o, len) != 0 {
        return 18446744073709551615;
    }
    return na_l(na_fld(0, B_TXS));
}

// Worker w (forked for window g0) until the committer ends it: runs its
// part of each window it reaches before the committer moved past it, then
// replays the window's log; never flushes anything.
@pre(w < PAX_MAXW) fn pax_worker(w: u64, g0: u64) -> u64 {
    if_txquiet = 1;
    pax_wl = 0;
    exec_par_keep(1);            // a record's writes go to this worker's state as it runs
    let g = g0;
    while 1 == 1 fuel 18446744073709551615 {
        n_out = 0;
        let cur = pax_tld(PAX_GEN);
        while cur < g fuel 18446744073709551615 {
            pax_quit();
            pax_yield();
            cur = pax_tld(PAX_GEN);
        }
        if cur == g {
            let p = g % 2;
            pax_gen = g;
            pax_base = pax_stg + p * PAX_SSZ;
            pax_off = pax_base + PAX_STAGE;
            pax_open = 0;
            pax_child(w, pax_tld(PAX_CNT + 8 * p));
            if pax_open == 1 {
                pax_abort();
                pax_open = 0;
            }
        }
        pax_follow(g);
        pax_tst(PAX_ACK + 8 * w, g);
        if g == 18446744073709551615 {
            return pax_bad();
        }
        g = g + 1;
    }
    return 0;
}

fn pax_quit() -> u64 {
    if pax_tld(PAX_QUIT) != 0 {
        rt_fatal(0);
    }
    return 0;
}

// 1 once the committer moved past window g.
fn pax_past(g: u64) -> u64 {
    if pax_tld(PAX_GEN) > g {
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
    while 1 == 1 fuel 18446744073709551615 {
        let fin = 0;
        let f = pax_tld(PAX_FIN);
        if f == 18446744073709551615 || g == 18446744073709551615 {
            return pax_bad();    // f + 1 or g + 1 overflows
        }
        if f + 1 >= g + 1 {
            fin = 1;
        }
        let n = pax_tld(PAX_LOGN + 8 * p);
        if off < n {
            if begun == 0 {
                pax_sbegin0();
                begun = 1;
            }
            off = pax_apply(lb, off, n);
        } else if fin == 1 {
            break;
        } else {
            pax_quit();
            pax_yield();
        }
    }
    pax_settle();
    return 0;
}

// Log entries [off, n) of log lb written to this worker's state: n.
fn pax_apply(lb: u64, off: u64, n: u64) -> u64 {
    if n > PAX_LOGCAP {
        return pax_bad();        // the committer's log stays inside PAX_LOGCAP
    }
    while off < n fuel 18446744073709551615 {
        let e = lb + off;
        let k = span_ld64(e, 2, 0);
        if k == 1 {
            fk_if_set_account(e + 16, span_ld64(e, 14, 5), e + 48, e + 80);
        } else if k == 2 {
            fk_if_sstore(e + 16, e + 40, e + 72);
        } else if k == 3 {
            fk_if_set_code(e + 16, e + 48, span_ld64(e, 6, 5));
        } else if k == 4 {
            pax_set_cc(e + 16, e + 40);
        } else if k == 5 {
            pax_destroy(e + 16);
        }
        let len = span_ld64(e, 2, 1);
        if len > PAX_LOGCAP {
            return pax_bad();
        }
        off = off + len;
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
@range(1073741824) var pax_pos: u64;  // worker: bytes of its region used
var pax_bad_blk: u64;       // worker: a block did not decode or open
var pax_bn: u64;            // worker: per window block, its transactions (phase 1)

@pre(w < PAX_MAXW) fn pax_child(w: u64, cnt: u64) -> u64 {
    pax_pos = 0;
    pax_bad_blk = 0;
    if cnt > 65536 {
        return pax_bad();        // a window holds at most 65536 blocks
    }
    let ns = (cnt + PAX_SUB - 1) / PAX_SUB;
    let f = 0;                   // slices this worker did phase 1 of
    let fg = 0;                  // window transactions before slice f
    let pb = 0;                  // the next block of phase 2
    let pg = 0;                  // window transactions before it
    while pb < cnt && pax_bad_blk == 0 fuel 18446744073709551615 {
        let cb = 0;
        let cp = pax_tld(PAX_POSB);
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
            pax_tst(8 * w, (pax_gen << 24) | f);
        } else {
            if pax_bar(pb / PAX_SUB + 1) == 0 {
                return 0;
            }
            if pb >= cb {
                pax_p2(w, pb, pb + 1, pg);
            }
            let bn = span_ld64(pax_bn, 65536, pb);
            if bn > IMP_MAX_TX || pg >= 18446744069414584320 {
                return pax_bad();    // pax_p1 stored the block's transaction count
            }
            pg = pg + bn;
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
    while v < pax_w fuel 18446744073709551615 {
        if pax_tld(8 * v) >= ((pax_gen << 24) | s) {
            v = v + 1;
        } else {
            if pax_past(pax_gen) == 1 {
                return 0;
            }
            pax_quit();
            pax_yield();
        }
    }
    return 1;
}

// Phase 1 of blocks [i, e) (transactions from g): the senders and owners of
// g % pax_w == w; the window transactions after block e - 1.
@pre(e <= 65536) fn pax_p1(w: u64, i: u64, e: u64, g: u64) -> u64 {
    let gen = pax_gen << 8;
    let nw = pax_w;
    if nw == 0 {
        return pax_bad();        // workers run only with pax_w workers
    }
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad_blk = 1;
            return g;
        }
        span_st64(pax_bn, 65536, i, n);
        let txs = na_fld(0, B_TXS);
        if n > IMP_MAX_TX || g >= 18446744069414584320 {
            return pax_bad();    // a block holds at most IMP_MAX_TX transactions
        }
        let k = 0;
        while k < n fuel IMP_MAX_TX {
            let gk = g + k;
            if gk < PAX_CAP && gk % nw == w {
                pax_hst(gk, 7, 0);
                let t = na_fld(txs, k);
                if pax_is_system(t) == 1 {
                    pax_hst(gk, 3, 0);
                    pax_hst(gk, 0, gen | 2);
                } else if pax_recover(t, pax_tab + PAX_HDR0 + PX_HDR * gk + 32) != IF_OK {
                    pax_hst(gk, 3, 0);
                    pax_hst(gk, 0, gen | 3);
                } else {
                    pax_hst(gk, 3, 1 + pax_hld(gk, 4) % nw);
                }
                pax_hst(gk, 8, pax_gen);    // the sender is in: import.tl runs the tx without its record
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
@pre(w < PAX_MAXW && e <= 65536) fn pax_p2(w: u64, i: u64, e: u64, g: u64) -> u64 {
    while i < e fuel 65536 {
        let n = pax_decode(i);
        if n == 18446744073709551615 {
            pax_bad_blk = 1;
            return 0;
        }
        if n > IMP_MAX_TX || g >= 18446744069414584320 {
            return pax_bad();    // window transactions stay far below 2^64
        }
        let cp = pax_tld(PAX_POS);
        let past = 0;
        if (cp >> 32) == pax_gen {
            past = cp & 4294967295;      // window transactions the committer is past
        }
        if g + n > past {
            if pax_p2_block(w, n, g, past) == 0 {
                return 0;
            }
        }
        g = g + n;
        i = i + 1;
    }
    return 0;
}

// Phase 2 of the decoded block of n transactions from g: 0 when it does not
// open.
@pre(w < PAX_MAXW && n <= IMP_MAX_TX) fn pax_p2_block(w: u64, n: u64, g: u64, past: u64) -> u64 {
    let ro = PAX_HDR0 + PX_HDR * PAX_CAP + w * PAX_WREG;   // the worker's region, from pax_tab
    let gen = pax_gen << 8;
    if g >= 18446744069414584320 {
        return pax_bad();
    }
    let hdr = na_fld(0, 0);
    let txs = na_fld(0, B_TXS);
    let env = pax_blk_open(hdr);
    if env == 0 {
        pax_bad_blk = 1;
        return 0;
    }
    pax_open = 1;
    let k = 0;
    while k < n fuel IMP_MAX_TX {
        let gk = g + k;
        if gk < PAX_CAP && gk >= past && pax_hld(gk, 3) == w + 1 {
            let c0 = pax_us();
            sx_bytes_copy(pax_snd, pax_tab + PAX_HDR0 + PX_HDR * gk + 32, 20);
            let z = 0;
            while z < 12 fuel 12 {
                span_st8(pax_snd, 64, 20 + z, 0);
                z = z + 1;
            }
            let len = 0;
            pax_par_sync();
            let pos = pax_pos;
            if PAX_WREG - pos > 65536 {
                len = pax_par_run(na_fld(txs, k), pax_snd, env, pax_tab + ro + pos, PAX_WREG - pos);
            }
            if len == 0 {
                pax_hst(gk, 0, gen | 2);
            } else {
                if len > PAX_WREG - pos {
                    return pax_bad();    // exec_par_run writes at most its cap
                }
                pax_hst(gk, 1, ro + pos);
                pax_hst(gk, 2, len);
                pax_hst(gk, 7, pax_since(c0) << 32);
                pax_hst(gk, 0, gen | 1);
                let np = pos + len;
                if np > PAX_WREG {
                    return pax_bad();    // len fits, checked above
                }
                pax_pos = np;
            }
        }
        k = k + 1;
    }
    return 1;
}

// Microseconds since t0 (import.tl's clock never runs backwards).
fn pax_since(t0: u64) -> u64 {
    let t = pax_us();
    if t < t0 {
        return pax_bad();
    }
    return t - t0;
}

// The summary's fields (with TL_PARX only).
@pre(i <= 120 && n <= 120) fn pax_put(i: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 120 {
        let x = i + j;
        if x < 120 {
            put(pax_lbl[x]);
        }
        j = j + 1;
    }
    return 0;
}

fn pax_summary() -> u64 {
    if pax_w == 0 {
        return 0;
    }
    pax_put(0, 14);
    put_num(pax_gen);
    pax_put(14, 14);
    put_num(pax_fork_us);
    pax_put(28, 10);
    put_num(imp_px_rep);
    pax_put(38, 10);
    put_num(imp_px_run);
    pax_put(48, 14);
    put_num(imp_px_tw);
    pax_put(62, 16);
    put_num(imp_px_tc);
    pax_put(78, 15);
    put_num(imp_px_tl);
    pax_put(93, 12);
    put_num(pax_forks);
    return 0;
}

// ---- system calls and the node's unchecked code ----

@trusted("import.tl's imp_px_getenv: the decimal value of variable key (klen bytes) in the n environment bytes at e, else def") fn pax_getenv(e: u64, n: u64, key: u64, klen: u64, def: u64) -> u64 {
    return imp_px_getenv(e, n, key, klen, def);
}

@trusted("sched_yield(2)") fn pax_yield() -> u64 {
    return syscall6(24, 0, 0, 0, 0, 0, 0);
}

@trusted("fork(2): the child's pid, 0 in the child") fn pax_fork() -> u64 {
    return syscall6(57, 0, 0, 0, 0, 0, 0);
}

@trusted("kill(2) SIGKILL of pid, then wait4(2) into import.tl's imp_px_st, retried on EINTR") fn pax_reap(pid: u64) -> u64 {
    syscall6(62, pid, 9, 0, 0, 0, 0);
    while syscall6(61, pid, bufaddr(imp_px_st), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
    }
    return 0;
}

@trusted("import.tl's imp_px_dead: wait4(2) WNOHANG on worker w") fn pax_dead(w: u64) -> u64 {
    return imp_px_dead(w);
}

@trusted("import.tl's imp_px_us: the monotonic clock in microseconds") fn pax_us() -> u64 {
    return imp_px_us();
}

@trusted("node state interface: the backend's state_par_settle") fn pax_settle() -> u64 {
    return state_par_settle();
}

@trusted("node state interface: the backend's state_abort") fn pax_abort() -> u64 {
    return state_abort();
}

@trusted("node state interface: state_begin_block without a number or root (a worker's log replay)") fn pax_sbegin0() -> u64 {
    return state_begin_block(0, 0);
}

@trusted("node state interface: the backend's state_set_config_commitment") fn pax_set_cc(addr20: u64, h32: u64) -> u64 {
    return state_set_config_commitment(addr20, h32);
}

@trusted("node state interface: the backend's state_destroy") fn pax_destroy(addr20: u64) -> u64 {
    return state_destroy(addr20);
}

// Opens window block hdr over the worker's state: import.tl's env of the
// header, state_begin_block of its number, exec_block_begin; the env, or 0
// when the state cannot open it.
@trusted("import.tl's imp_block_env and imp_u, the state's state_begin_block, then exec_block_begin on the env") fn pax_blk_open(hdr: u64) -> u64 {
    let env = imp_block_env(hdr);
    if state_begin_block(imp_u(hdr, I_NUMBER), 0) != IF_OK {
        return 0;
    }
    exec_block_begin(env);
    return env;
}

@trusted("node codec's dec_field over the len bytes at p into the parse tables' block 0: 0 when the block decodes whole") fn pax_dec(p: u64, len: u64) -> u64 {
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, p, p + len);
    if e != 0 || rd_end != p + len {
        return 1;
    }
    return 0;
}

@trusted("import.tl's imp_is_system on parse slot t") fn pax_is_system(t: u64) -> u64 {
    return imp_is_system(t);
}

@trusted("sighash.tl's recover_sender of parse slot t into the 20 bytes at out20") fn pax_recover(t: u64, out20: u64) -> u64 {
    return recover_sender(t, out20);
}

@trusted("handler.tl's exec_par_begin") fn pax_par_begin(on: u64) -> u64 {
    return exec_par_begin(on);
}

@trusted("handler.tl's exec_par_sync") fn pax_par_sync() -> u64 {
    return exec_par_sync();
}

@trusted("handler.tl's exec_par_run: tx t's record into cap bytes at rec") fn pax_par_run(t: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    return exec_par_run(t, sender, env, rec, cap);
}
