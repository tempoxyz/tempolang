// ndb_r3.tl: the NDB root engine (docs/engine/ndb.md (b)), prefix ndr_:
// the Nonce precompile's storage trie on r3's own workers, dedicated to it.
// A forked process (the relay) starts an r3 engine of its own
// (store/r3.tl: TL_NDB_W workers, default 4) over one account whose
// storage is that trie, with an empty provider (store/v3_r3p.tl
// r3p_empty_on: nothing is ever asked of the store), builds the trie from
// NDB's table (the seam ndb_base_at) as first writes, then forwards the
// trie's writes as the producer streams them (one r3_slot each) and posts
// one 32-byte storage root per close (r3's storage-root export,
// r3_sroot_get). The engine holds the whole trie and never restarts or
// evicts, so it needs no provider: its base is NDB's table at the open.
// src-tl/tests/ndb_root.tl is the same API over store/mpt_mem.tl, kept as the
// tests' second implementation (src-tl/tests/ndr_dst.tl runs both against
// store/mpt.tl's root from scratch).
//
//   ndr_init()          before any fork that should reach the roots: maps
//                       the shared ring, control and results pages once
//                       (lib/os.tl os_shm), so every process forked
//                       after it reads them; reads TL_NDB_W (the engine's
//                       workers, 1..16) TL_NDR_FLUSH (records per worker
//                       between r3's hash-ahead passes, default
//                       NDR_FLUSH0; 0: hash only at a close) and
//                       TL_NDR_CAN (1: every 7th root posted has a bit
//                       flipped: a test's canary).
//   ndr_start(src, n)   forks the relay. It builds the trie from the n
//                       pairs the seam ndb_base_at(i, hs_out32, val_out32)
//                       gives (1: a live pair, 0: an empty cell, skipped),
//                       then posts the base root (ndr_base_root). src is an
//                       address inside the mapping the seam reads (0:
//                       none): the fork leaves every other large private
//                       mapping of this process out of the relay
//                       (store/fork_skip.tl's list), never that one.
//   ndr_put(hs32, val32) appends a write (a zero value deletes);
//   ndr_wipe()          every leaf gone;
//   ndr_close(bn)       block bn's writes end (closes come in order: bn is
//                       the previous close's + 1, the first any); writes for
//                       bn + 1 may follow at once. Each returns Ok, or
//                       why not (the relay died or failed, not the
//                       producer, a close out of order). A full ring waits
//                       for the relay (polls, then a futex sleep on its
//                       tail).
//   ndr_root(bn, out32) any process forked after ndr_init: waits (polls,
//                       then a futex sleep on the results' sequence word)
//                       until root bn is posted; Ok, NdrErr.Old when its entry
//                       (bn % 64 of 64) already holds a later close's
//                       root, NdrErr.Dead when the relay died, or its error.
//   ndr_base_root(out32) the same for the base root.
//   ndr_stop()          the producer: the relay told to exit, and reaped.
//   ndr_stat(k)         NdrStat below; ndr_pid() the relay's pid.
//
// The relay forwards records as they come and, at a close, closes r3's
// block; it takes the root of that block (r3_root, then the account's
// storage root among r3's exports) while it forwards the next block's
// writes, at the latest before the close after (r3's exports of block N
// hold until block N + 2 closes), and posts {bn + 1, root} at entry bn %
// 64 (tag 0 first, then the root, then the tag: a reader copies the root
// between two equal reads of the tag) and wakes the readers. It and r3's
// workers die with their parent (PR_SET_PDEATHSIG); it exits on STOP.

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless ndr_r "off: a shared word's byte offset (NDR_C_* and the ring's slots), a constant or a slot's";
unitless ndr_w "off: a shared word's byte offset (NDR_C_* and the ring's slots), a constant or a slot's";
unitless ndr_wake "off: a shared word's byte offset, an NDR_C_* constant";
unitless ndr_waitw "off: a shared word's byte offset, an NDR_C_* constant";
unitless ndr_cp_out "off: a shared root entry's byte offset";
unitless ndr_close "bn: the relay's close number, store/r3.tl's as its seam passes it";
unitless ndr_root "bn: the relay's close number, store/r3.tl's as its seam passes it";
unitless ndr_wclose "bn: the relay's close number, store/r3.tl's as its seam passes it";
unitless ndr_mark_clean "bn: the relay's close number, store/r3.tl's as its seam passes it";
unitless ndr_fast_root "bn: the relay's close number, store/r3.tl's as its seam passes it";

const NDR_RN = 65536;              // ring records (a power of two)
const NDR_RB = 4194304;            // NDR_RN * 64
const NDR_RES = 4096;              // results: 64 entries of 64 bytes
const NDR_KND = 8192;              // a kind byte per ring record
const NDR_RING = 73728;            // NDR_KND + NDR_RN
const NDR_SHB = 10563584;          // NDR_RING + NDR_RB, then the dump's 4096 + NDR_DN * NDR_DTE
const NDR_SHB_W = 10563576;        // NDR_SHB - 8: the last word's offset
// control words (each on its own line where two processes write)
const NDR_C_HEAD = 0;              // records published (producer)
const NDR_C_TAIL = 64;             // records applied (worker)
const NDR_C_SLEEP = 128;           // worker: its sleep announcement (0: awake)
const NDR_C_PWAIT = 192;           // producer: 1 while it sleeps on the tail
const NDR_C_ERR = 256;             // the first error (the worker's, or a death found)
const NDR_C_PID = 320;             // the worker's pid
const NDR_C_GONE = 384;            // 1 once the worker exited
const NDR_C_SEQ = 448;             // roots posted (readers sleep on it)
const NDR_C_BASE = 512;            // 1 once the base root is posted
const NDR_C_BROOT = 520;           // the base root
const NDR_C_STAT = 576;            // the worker's counters, NdrStat Recs .. Pool
const NDR_C_EROOT = 704;           // expected base root (32 bytes, checked when NDR_C_ECHK == 1)
const NDR_C_ECHK = 768;            // 1: relay verifies base root == NDR_C_EROOT
const NDR_C_CLEAN = 832;           // bn + 1: highest close with no NDB writes since open
const NDR_C_READY = 896;           // 1: table ready for ndr_base; 0: waiting; 2: stop before ready
// ndr_stat(k): the worker's counters (Recs .. Pool, as of its last close
// or its base) and this producer's.
enum NdrStat {
    Recs = 0,                      // records applied
    Closes,                        // closes
    Apply,                         // ns applying records (hash passes excluded)
    HClose,                        // ns hashing at closes
    Ahead,                         // ns in hash-ahead passes
    Leaves,                        // leaves live (all ones: not counted, r3 holds the trie)
    BaseMs,                        // base build ms (inserts and its root)
    Cpu,                           // the worker's CPU ns
    Pool,                          // r3's workers' pool bytes (their footprints)
    PFull,                         // this producer's sleeps on a full ring
    Backlog,                       // records published and not yet applied
    Workers,                       // the relays started (1)
}
const NDR_S_N = 9;                 // the worker's words (Recs .. Pool)
// what the calls answer: Ok, or why not
enum NdrErr {
    Ok = 0,
    Init,                          // not initialized, or no worker started
    State,                         // already started, or this process holds a pool
    Prod,                          // not the producer (a forked copy of it)
    Fork,                          // the fork failed
    Dead,                          // the worker died
    Old,                           // the root's entry holds a later close's
    Order,                         // a close out of order
    Rec,                           // the worker read a record of no kind
    Engine,                        // the relay's r3 failed (its start, a root)
    Full,                          // the producer's spill is full
}
const NDR_FLUSH0 = 4096;           // r3's own default (TL_D3_R3_FLUSH)
const NDR_W0 = 4;                  // TL_NDB_W's default
const NDR_BCH = 262144;            // the base's writes per r3 close
const NDR_SPIN = 4096;             // polls before a futex sleep
const NDR_BS = 2000000;            // a sleep's backstop, ns
const NDR_TAILN = 1024;            // the worker stores its tail at least this often
const NDR_ENVB = 65536;

enum NdrRec {
    None = 0,
    Put,
    Close,
    Wipe,
    Stop,
}

// The producer: the worker running (ndr_start) or not (ndr_stop, or never).
machine NdrRun {
    Off, Started;
    Off -> Started;
    * -> Off;
}

var ndr_sh0: u64;                  // the shared mapping
var ndr_tok: u64;                  // a MADV_WIPEONFORK page: word 0 is 1 in the producer alone
var ndr_ppid: u64;                 // the process that forked the worker
var ndr_run: NdrRun;
var ndr_flush: u64;                // records between hash-ahead passes (0: closes only)
var ndr_can: u64;                  // TL_NDR_CAN: 1 flips a bit of every 7th root posted
var ndr_h: u64;                    // producer: records published
var ndr_tc: u64;                   // producer: the tail as last read
var ndr_woke: u64;                 // producer: the last announcement woken
var ndr_next: u64;                 // producer: the next close's bn + 1 (0: any)
var ndr_pfull: u64;                // producer: sleeps on a full ring
var ndr_env: [u8; 65536];
var ndr_kf: [u8; 16] = "TL_NDR_FLUSH=";
var ndr_kw: [u8; 16] = "TL_NDB_W=";
var ndr_nw: u64;                   // r3's workers in the relay
// the worker's
var ndr_wt: u64;                   // records applied
var ndr_wann: u64;                 // sleep announcements
var ndr_wexp: u64;                 // the next close's bn + 1 (0: any)
var ndr_since: u64;                // records since the last hash pass
var ndr_st: [u64; 9];              // NdrStat Recs .. Pool
var ndr_rt: [u8; 32];
var ndr_bk: [u8; 32];
var ndr_bv: [u8; 32];


@total @pre(off <= NDR_SHB_W) fn ndr_r(off: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return pf_r64(ndr_sh0, NDR_SHB, off);
}

@total @pre(off <= NDR_SHB_W) fn ndr_w(off: u64, v: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return pf_w64(ndr_sh0, NDR_SHB, off, v);
}

// The shared word at off as a futex address.
// The futex word at off: woken, or slept on while it holds v (ns at most).
@pre(off <= NDR_SHB_W) fn ndr_wake(off: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return r3s_wake(mpt_sl(ndr_sh0, NDR_SHB, off, 8));
}

@pre(off <= NDR_SHB_W) fn ndr_waitw(off: u64, v: u64, ns: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return r3s_wait(mpt_sl(ndr_sh0, NDR_SHB, off, 8), v, ns);
}

// The number after key (kn bytes, its '=' included) in ndr_env's n bytes
// (NUL-separated NAME=value entries), else def.
@span(key, 16) fn ndr_envv(key: u64, kn: u64, n: u64, def: u64) -> u64 {
    if kn > 16 || kn == 0 || n > NDR_ENVB {
        return def;
    }
    let i = 0;
    while i < n && i < NDR_ENVB fuel NDR_ENVB {
        if i == 0 || ndr_env[i - 1] == 0 {
            let k = 0;
            let ok = 1;
            while k < kn && ok == 1 fuel 16 {
                let q = wadd(i, k);
                if q >= n || q >= NDR_ENVB || ndr_env[q] != load8(key + k) {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 {
                let v = 0;
                let q = wadd(i, kn);
                let d = 0;
                while q < n && q < NDR_ENVB && ndr_env[q] >= '0' && ndr_env[q] <= '9' && d < 18 fuel 18 {
                    v = wadd(wmul(v, 10), wsub(ndr_env[q], '0'));
                    q = q + 1;
                    d = d + 1;
                }
                if d == 0 {
                    return def;
                }
                return v;
            }
        }
        i = i + 1;
    }
    return def;
}

// The shared pages, mapped once, and the knobs (see the top of the file).
@halts("start-up allocation: os_shm and os_wof halt when the mmap fails") fn ndr_init() -> NdrErr {
    if ndr_sh0 != 0 {
        return NdrErr.Ok;
    }
    ndr_sh0 = os_shm(NDR_SHB, 0, R3S_HALT);
    ndr_tok = os_wof(R3S_HALT);
    let n = xo_environ(bufaddr(ndr_env), NDR_ENVB);
    ndr_flush = ndr_envv(bufaddr(ndr_kf), 13, n, NDR_FLUSH0);
    ndr_can = 0;
    ndr_nw = ndr_wclamp(ndr_envv(bufaddr(ndr_kw), 9, n, NDR_W0));
    // the spill: private, touched only as used (the relay forks without it)
    ndr_sp = mpt_block(NDR_SPB, 1);
    ndr_spk = mpt_block(NDR_SPN, 1);
    return NdrErr.Ok;
}

@total fn ndr_wclamp(w: u64) -> u64 {
    if w == 0 {
        return 1;
    }
    if w > 16 {
        return 16;
    }
    return w;
}

// Tests: r3's workers in the relay (after ndr_init, before ndr_start).
@total fn ndr_config_w(w: u64) -> u64 {
    ndr_nw = ndr_wclamp(w);
    return 0;
}

// The relay's pid (w is ignored: one relay).
@total fn ndr_wpid(w: u64) -> u64 {
    return ndr_pid();
}

// Tests: the hash-ahead interval and the canary, after ndr_init and before
// ndr_start (the worker inherits them).
@total fn ndr_config(flush: u64, can: u64) -> u64 {
    ndr_flush = flush;
    ndr_can = can & 1;
    return 0;
}

// 1 in the process that started the worker (the token page is zero in
// every process forked from it).
@total fn ndr_isprod() -> u64 {
    if ndr_tok == 0 {
        return 0;
    }
    if ndr_tok == 0 || ndr_run != NdrRun.Started {
        return 0;
    }
    return pf_r64(ndr_tok, 4096, 0) & 1;
}

@total fn ndr_pid() -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return ndr_r(NDR_C_PID);
}

// 1 when the worker is gone: it said so, it was reaped here (its parent),
// or (in another process) it no longer exists. A death found here is
// posted in the error word, so every process sees it (a worker that died
// is a zombie, which kill(pid, 0) still finds, until its parent reaps it).
@total fn ndr_dead() -> u64 {
    if ndr_r(NDR_C_GONE) == 1 {
        return 1;
    }
    let pid = ndr_r(NDR_C_PID);
    if pid == 0 {
        return 0;
    }
    let dead = 0;
    if r3s_getpid() == ndr_ppid {
        if r3s_reap(pid, 1) == pid {
            dead = 1;
        }
    } else if r3s_kill(pid, 0) > 18446744073709547520 {
        dead = 1;
    }
    if dead == 1 {
        if ndr_r(NDR_C_ERR) == 0 {
            ndr_w(NDR_C_ERR, NdrErr.Dead);
        }
        ndr_w(NDR_C_GONE, 1);
    }
    return dead;
}

// The worker's error, else NdrErr.Dead when it is gone, else Ok.
@total fn ndr_fail() -> NdrErr {
    let e = NdrErr(ndr_r(NDR_C_ERR));
    if e != NdrErr.Ok {
        return e;
    }
    if ndr_dead() == 1 {
        let e2 = NdrErr(ndr_r(NDR_C_ERR));
        if e2 != NdrErr.Ok {
            return e2;
        }
        return NdrErr.Dead;
    }
    return NdrErr.Ok;
}

// Around the fork: this process's large private mappings left out of the
// worker but the one at src (store/fork_skip.tl's list, the arena's among
// them; the worker reads only its own image, the shared pages, its own
// pool, src's mapping and mpt.tl's scratch stack, which forks with it):
// on 1 MADV_DONTFORK, on 0 MADV_DOFORK again, through lib/os.tl.s madvise
// (os_madv) itself, since a disk3 build's mm_fork_idle advises nothing.
fn ndr_skip(on: u64) -> u64 {
    let adv = 11;
    if on == 1 {
        adv = 10;
    }
    let n = fks_n();
    let q = 0;
    while q < n && q < FKS_NR fuel FKS_NR {
        os_madv(fks_at(q), fks_len(q), adv);
        q = q + 1;
    }
    // mpt_mem's scratch stack (store/mpt.tl mpt_scr) forks with the worker
    if on == 1 && mpt_scr != 0 {
        os_madv(mpt_scr, MPT_SCRATCH, 11);
    }
    return n;
}

// The mappings the relay forks without: every large private one but the
// bump arena's, which its engine's start writes (store/r3.tl r3_start: the
// JIT's CPU probes and tables, crypto/x86_jit.tl). src (the NDB table) is a
// shared mapping, which every child has.
@halts("reads /proc/self/maps: sys_read_file exits 3 at FKS_MAPB bytes") fn ndr_scan(src: u64) -> u64 {
    let n = sys_read_file(fks_path(), fks_buf(), FKS_MAPB);
    if n > FKS_MAPB {
        n = 0;
    }
    if ndr_ar == 0 {
        ndr_ar = mpt_block(64, 0);
    }
    return fks_scan(n, ndr_ar, 1, 0, 0);
}
var ndr_ar: u64;                   // an arena block: the arena's mapping forks with the relay
var ndr_eroot: [u8; 32];           // expected base root passed via ndr_start_async
enum NdrEchk { Off = 0, Check = 1 }
enum NdrIReady { Default = 0, Ready = 1, Delayed = 2 }
var ndr_echk: NdrEchk;             // Check when ndr_start_async set ndr_eroot
var ndr_iready: NdrIReady;         // Delayed: wait for ndr_signal_ready; Ready/Default: ready immediately

// Forks the worker with async base verification and optional delayed start.
@span(exp32, 32) @halts("forks the worker, whose life ends in exit") fn ndr_start_async(src: u64, n: u64, exp32: u64, ready: u64) -> NdrErr {
    std_bytes_cp32(bufaddr(ndr_eroot), exp32);
    ndr_echk = NdrEchk.Check;
    if ready == 0 {
        ndr_iready = NdrIReady.Delayed;
    } else {
        ndr_iready = NdrIReady.Ready;
    }
    let rc = ndr_start(src, n);
    ndr_echk = NdrEchk.Off;
    ndr_iready = NdrIReady.Default;
    return rc;
}

// Signals the relay (from the stager) that initial migration into ndb_t finished.
@total fn ndr_signal_ready() -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    xo_fence();
    ndr_w(NDR_C_READY, 1);
    xo_fence();
    ndr_wake(NDR_C_READY);
    return 0;
}

// Records that close bn had zero NDB writes since open (root equals NDR_C_EROOT).
@total fn ndr_mark_clean(bn: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let v = wadd(bn, 1);
    if v > ndr_r(NDR_C_CLEAN) {
        ndr_w(NDR_C_CLEAN, v);
    }
    return 0;
}

// Fast path for r3x_root on clean blocks before ndr_base finishes: copies the
// expected base root and returns 1 when bn <= clean horizon and relay has no error.
@span(out32, 32) fn ndr_fast_root(bn: u64, out32: u64) -> u64 {
    if ndr_sh0 == 0 || ndr_r(NDR_C_ECHK) != 1 {
        return 0;
    }
    if ndr_r(NDR_C_ERR) != 0 || ndr_r(NDR_C_GONE) != 0 {
        return 0;
    }
    let c = ndr_r(NDR_C_CLEAN);
    if c == 0 || wadd(bn, 1) > c {
        return 0;
    }
    ndr_cp_out(NDR_C_EROOT, out32);
    return 1;
}

// Forks the worker (see the top of the file).
@halts("forks the worker, whose life ends in exit") fn ndr_start(src: u64, n: u64) -> NdrErr {
    if ndr_sh0 == 0 || ndr_tok == 0 {
        return NdrErr.Init;
    }
    if ndr_sh0 == 0 || ndr_tok == 0 {
        return NdrErr.Init;
    }
    if ndr_run == NdrRun.Started {
        return NdrErr.State;
    }
    if ndr_ppid != 0 && r3s_getpid() != ndr_ppid {
        // a forked copy of a producer: it may read the roots, never start
        return NdrErr.Prod;
    }
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, 0, NDR_RING), NDR_RING);
    if ndr_echk == NdrEchk.Check {
        std_bytes_cp32(mpt_sl(ndr_sh0, NDR_SHB, NDR_C_EROOT, 32), bufaddr(ndr_eroot));
        ndr_w(NDR_C_ECHK, 1);
    }
    if ndr_iready == NdrIReady.Delayed {
        ndr_w(NDR_C_READY, 0);
    } else {
        ndr_w(NDR_C_READY, 1);
    }
    ndr_h = 0;
    ndr_tc = 0;
    ndr_woke = 0;
    ndr_next = 0;
    ndr_pfull = 0;
    // a worker started again (after ndr_stop, or one that died) takes
    // nothing a former one left: no spilled record, no dump request
    ndr_spi = 0;
    ndr_spn = 0;
    ndr_dseq = 0;
    ndr_dq = 0;
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, NDR_DMP, 128), 128);
    let me = r3s_getpid();
    ndr_ppid = me;
    // mpt_mem's scratch stack (store/mpt.tl mpt_alloc) made here, before
    // the fork, so the worker allocates nothing from the arena, which the
    // fork leaves out (ndr_skip keeps the stack)
    mpt_init();
    ndr_scan(src);
    ndr_skip(1);
    let pid = r3s_fork();
    if pid == 0 {
        // the relay never returns here: its life ends in exit, with
        // ndr_wmain's code
        r3s_exit(ndr_wmain(me, n));
    }
    ndr_skip(0);
    if pid > 18446744073709547520 {
        return NdrErr.Fork;
    }
    ndr_w(NDR_C_PID, pid);
    if ndr_tok == 0 {
        return NdrErr.Init;
    }
    pf_w64(ndr_tok, 4096, 0, 1);
    ndr_run = NdrRun.Started;
    return NdrErr.Ok;
}

// The producer: room for one record, waiting for the worker while the ring
// is full. 0, or the worker's error.
@total fn ndr_room() -> NdrErr {
    if wsub(ndr_h, ndr_tc) < NDR_RN {
        return NdrErr.Ok;
    }
    return ndr_room_wait();
}

// The ring full: the producer waits for the relay's tail (at a close, a
// wipe or a stop: never on r3's write path, ndr_put spills there).
@total fn ndr_room_wait() -> NdrErr {
    let spins = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        ndr_tc = ndr_r(NDR_C_TAIL);
        if wsub(ndr_h, ndr_tc) < NDR_RN {
            return NdrErr.Ok;
        }
        let e = ndr_fail();
        if e != NdrErr.Ok {
            return e;
        }
        if spins < NDR_SPIN {
            xo_pause();
            spins = spins + 1;
        } else {
            ndr_w(NDR_C_PWAIT, 1);
            xo_fence();
            // the records were published without a fence (ndr_pub(.., 0)),
            // so the relay may have read an old head and gone to sleep on
            // it: after this fence a sleep it announced is seen, and woken
            // (else both sleep until the backstop)
            if ndr_r(NDR_C_SLEEP) != 0 {
                ndr_wake(NDR_C_HEAD);
            }
            let t = ndr_r(NDR_C_TAIL);
            if wsub(ndr_h, t) >= NDR_RN {
                ndr_pfull = wadd(ndr_pfull, 1);
                ndr_waitw(NDR_C_TAIL, t, NDR_BS);
            }
            ndr_w(NDR_C_PWAIT, 0);
        }
    }
    return NdrErr.Dead;
}

// Record h's 64 bytes' offset.
@total fn ndr_slot(h: u64) -> u64 {
    return NDR_RING + 64 * (h & (NDR_RN - 1));
}

// The producer: the record at ndr_h published, and the worker woken when
// it announced a sleep: once per announcement, without a fence, for a
// write (one missed in flight sleeps until the next publish or NDR_BS);
// after a fence, whatever it last woke, for a close (none waits on the
// backstop).
@total fn ndr_pub(k: NdrRec, fence: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let h = ndr_h;
    let kb = mpt_sl(ndr_sh0, NDR_SHB, NDR_KND + (h & (NDR_RN - 1)), 1);
    store8(kb, k & 255);
    ndr_h = wadd(h, 1);
    ndr_w(NDR_C_HEAD, ndr_h);
    if fence == 1 {
        xo_fence();
    }
    let a = ndr_r(NDR_C_SLEEP);
    if a != 0 && (a != ndr_woke || fence == 1) {
        ndr_woke = a;
        ndr_wake(NDR_C_HEAD);
    }
    return 0;
}

// The producer's checks before a record, without waiting for room: 0, or
// an error.
@total fn ndr_pre0() -> NdrErr {
    if ndr_isprod() == 0 {
        if ndr_run != NdrRun.Started || ndr_tok == 0 {
            return NdrErr.Init;
        }
        return NdrErr.Prod;
    }
    return NdrErr(ndr_r(NDR_C_ERR));
}

// The producer's checks before a close or a wipe, the spilled writes
// published first (waiting for room): 0, or an error.
fn ndr_pre() -> NdrErr {
    let e = ndr_pre0();
    if e != NdrErr.Ok {
        return e;
    }
    let e2 = ndr_unspill();
    if e2 != NdrErr.Ok {
        return e2;
    }
    return ndr_room();
}

// A write's 64 bytes (hashed slot, value) at d.
@span(d, 64, hs32, 32, val32, 32) fn ndr_rec(d: u64, hs32: u64, val32: u64) -> u64 {
    std_bytes_cp32(d, hs32);
    std_bytes_cp32(d + 32, val32);
    return 0;
}

// A write: into the ring when it has room and nothing is spilled, else
// appended to the spill (the producer's private overflow, NDR_SPN
// records), which the next close or wipe publishes in order, waiting for
// room there. It never waits: r3's write path (store/r3.tl r3_slot, under
// xe's instruction budgets) calls it. NdrErr.Full when the spill is full.
@span(hs32, 32, val32, 32) fn ndr_put(hs32: u64, val32: u64) -> NdrErr {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let e = ndr_pre0();
    if e != NdrErr.Ok {
        return e;
    }
    if ndr_spn == ndr_spi && wsub(ndr_h, ndr_tc) >= NDR_RN {
        ndr_tc = ndr_r(NDR_C_TAIL);
    }
    if ndr_spn == ndr_spi && wsub(ndr_h, ndr_tc) < NDR_RN {
        ndr_rec(mpt_sl(ndr_sh0, NDR_SHB, ndr_slot(ndr_h), 64), hs32, val32);
        ndr_pub(NdrRec.Put, 0);
        return NdrErr.Ok;
    }
    if ndr_sp == 0 || wsub(ndr_spn, ndr_spi) >= NDR_SPN {
        return NdrErr.Full;
    }
    if ndr_spk == 0 {
        return NdrErr.Full;
    }
    ndr_rec(mpt_sl(ndr_sp, NDR_SPB, 64 * (ndr_spn % NDR_SPN), 64), hs32, val32);
    store8(mpt_sl(ndr_spk, NDR_SPN, ndr_spn % NDR_SPN, 1), NdrRec.Put);
    ndr_spn = wadd(ndr_spn, 1);
    ndr_nsp = wadd(ndr_nsp, 1);
    return NdrErr.Ok;
}

// The spilled writes published in order, waiting for room: 0, or an error.
fn ndr_unspill() -> NdrErr {
    let it = 0;
    while ndr_spi != ndr_spn && ndr_sp != 0 && ndr_spk != 0 && ndr_sh0 != 0 && it < NDR_SPN fuel NDR_SPN {
        let e = ndr_room();
        if e != NdrErr.Ok {
            return e;
        }
        let k = NdrRec(load8(mpt_sl(ndr_spk, NDR_SPN, ndr_spi % NDR_SPN, 1)));
        if k == NdrRec.Put {
            let d = mpt_sl(ndr_sh0, NDR_SHB, ndr_slot(ndr_h), 64);
            let s = mpt_sl(ndr_sp, NDR_SPB, 64 * (ndr_spi % NDR_SPN), 64);
            ndr_rec(d, s, s + 32);
        }
        ndr_pub(k, 0);
        ndr_spi = wadd(ndr_spi, 1);
        it = it + 1;
    }
    return NdrErr.Ok;
}

// A wipe: as a write, never waiting (r3_delacct, on r3's write path).
fn ndr_wipe() -> NdrErr {
    let e = ndr_pre0();
    if e != NdrErr.Ok {
        return e;
    }
    if ndr_spn == ndr_spi && wsub(ndr_h, ndr_tc) >= NDR_RN {
        ndr_tc = ndr_r(NDR_C_TAIL);
    }
    if ndr_spn == ndr_spi && wsub(ndr_h, ndr_tc) < NDR_RN {
        ndr_pub(NdrRec.Wipe, 0);
        return NdrErr.Ok;
    }
    if ndr_sp == 0 || ndr_spk == 0 || wsub(ndr_spn, ndr_spi) >= NDR_SPN {
        return NdrErr.Full;
    }
    store8(mpt_sl(ndr_spk, NDR_SPN, ndr_spn % NDR_SPN, 1), NdrRec.Wipe);
    ndr_spn = wadd(ndr_spn, 1);
    return NdrErr.Ok;
}

fn ndr_close(bn: u64) -> NdrErr {
    let e = ndr_pre();
    if e != NdrErr.Ok {
        return e;
    }
    if ndr_next != 0 && wadd(bn, 1) != ndr_next {
        return NdrErr.Order;
    }
    ndr_w(ndr_slot(ndr_h), bn);
    ndr_next = wadd(bn, 2);
    ndr_pub(NdrRec.Close, 1);
    return NdrErr.Ok;
}

// Records published and not yet applied.
@total fn ndr_backlog() -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return wsub(ndr_r(NDR_C_HEAD), ndr_r(NDR_C_TAIL));
}

@total fn ndr_stat(k: NdrStat) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    if k == NdrStat.PFull {
        return ndr_pfull;
    }
    if k == NdrStat.Backlog {
        return ndr_backlog();
    }
    if k == NdrStat.Workers {
        if ndr_run == NdrRun.Started {
            return 1;
        }
        return 0;
    }
    if k <= NdrStat.Pool {
        return ndr_r(NDR_C_STAT + 8 * k);
    }
    return 0;
}

// 32 bytes at shared offset off into out.
@span(out, 32) fn ndr_cp_out(off: u64, out: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let s = mpt_sl(ndr_sh0, NDR_SHB, off, 32);
    store64(out, load64(s));
    store64(out + 8, load64(s + 8));
    store64(out + 16, load64(s + 16));
    store64(out + 24, load64(s + 24));
    return 0;
}

// A wait on the roots' sequence word, which read s: a poll while spins is
// under NDR_SPIN, then a futex sleep (at most NDR_BS). The new spin count.
@total fn ndr_nap(s: u64, spins: u64) -> u64 {
    if spins < NDR_SPIN {
        xo_pause();
        return wadd(spins, 1);
    }
    ndr_waitw(NDR_C_SEQ, s, NDR_BS);
    return spins;
}

// Root bn into out32 (see the top of the file).
@span(out32, 32) fn ndr_root(bn: u64, out32: u64) -> NdrErr {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let tag = wadd(bn, 1);
    let eo = NDR_RES + 64 * (bn & 63);
    let spins = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let s = ndr_r(NDR_C_SEQ);
        let t1 = ndr_r(eo);
        if t1 == tag {
            ndr_cp_out(eo + 8, out32);
            if ndr_r(eo) == t1 {
                return NdrErr.Ok;
            }
        } else if t1 != 0 && t1 > tag {
            return NdrErr.Old;
        } else {
            let e = ndr_fail();
            if e != NdrErr.Ok {
                // unless it was posted before the worker failed
                if ndr_r(eo) != tag {
                    return e;
                }
            } else {
                spins = ndr_nap(s, spins);
            }
        }
    }
    return NdrErr.Dead;
}

@span(out32, 32) fn ndr_base_root(out32: u64) -> NdrErr {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let spins = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let s = ndr_r(NDR_C_SEQ);
        if ndr_r(NDR_C_BASE) == 1 {
            ndr_cp_out(NDR_C_BROOT, out32);
            return NdrErr.Ok;
        }
        let e = ndr_fail();
        if e != NdrErr.Ok {
            if ndr_r(NDR_C_BASE) != 1 {
                return e;
            }
        } else {
            spins = ndr_nap(s, spins);
        }
    }
    return NdrErr.Dead;
}

// The producer: the worker told to exit (killed when it cannot take the
// record), and reaped. 0, or NdrErr.Prod.
fn ndr_stop() -> NdrErr {
    if ndr_tok == 0 {
        return NdrErr.Init;
    }
    if ndr_run != NdrRun.Started {
        return NdrErr.Ok;
    }
    if ndr_isprod() == 0 {
        return NdrErr.Prod;
    }
    let pid = ndr_r(NDR_C_PID);
    if ndr_r(NDR_C_READY) == 0 {
        ndr_w(NDR_C_READY, 2);
        xo_fence();
        ndr_wake(NDR_C_READY);
    }
    if ndr_r(NDR_C_GONE) == 0 && ndr_r(NDR_C_ERR) == 0 && ndr_unspill() == NdrErr.Ok && ndr_room() == NdrErr.Ok {
        ndr_pub(NdrRec.Stop, 1);
    } else {
        r3s_kill(pid, 9);
    }
    r3s_reap(pid, 0);
    ndr_w(NDR_C_GONE, 1);
    pf_w64(ndr_tok, 4096, 0, 0);
    ndr_run = NdrRun.Off;
    return NdrErr.Ok;
}


// ---- the dump: ring tuples for xe's arenas, read off the producer ----
//
// xe's x3 loads its ring and seen arenas from a dump of the precompile's
// ring (xe/xe_x3r.tl, over disk3 xe/xe_nst_d3.tl xn_ring_dump_*): per ring
// index i the tuple (i + 1, h = ring[i], seen[h]) and P, the ring pointer
// they hold, all of one finalized state. Under NDB the relay serves it from
// the table (node/state_disk3_ndb.tl's seams ndb_dump_one and
// ndb_dump_ptr) at the epoch applied when it took the request, NDR_DCH
// tuples a turn of its loop between its records. One request at a time:
// the producer writes the request words, the relay the tuples, the answer
// words and the done word last. Header (NDR_DMP): 0 request number | 8 its
// first index | 16 its count | 64 the last request done | 72 its answer (1
// still, 2 not: a version it needed was gone) | 80 S (the epoch) | 88 P |
// 96 tuples written; the tuples from NDR_DMP + 4096, NDR_DTE bytes each.
const NDR_DMP = 4268032;           // after the ring
const NDR_DN = 65536;              // tuples a request
const NDR_DTE = 96;
const NDR_DCH = 4096;              // tuples the relay fills a turn
var ndr_dseq: u64;                 // producer: its last request (0: none)
// the producer's spill of writes the full ring could not take (ndr_put)
const NDR_SPN = 16777216;          // records
const NDR_SPB = 1073741824;        // NDR_SPN * 64
var ndr_sp: u64;
var ndr_spk: u64;                  // a kind byte per spilled record (Put, Wipe)
var ndr_spi: u64;                  // records published from it
var ndr_spn: u64;                  // records spilled
var ndr_nsp: u64;                  // writes spilled (stats)

// The producer: n tuples from ring index i0 on. 1 asked, 0 not (no relay,
// a request still out, n out of range).
fn ndr_dump_req(i0: u64, n: u64) -> u64 {
    if ndr_isprod() == 0 || n == 0 || n > NDR_DN {
        return 0;
    }
    if ndr_dseq != 0 && ndr_r(NDR_DMP + 64) != ndr_dseq {
        return 0;
    }
    ndr_w(NDR_DMP + 8, i0);
    ndr_w(NDR_DMP + 16, n);
    ndr_dseq = wadd(ndr_dseq, 1);
    xo_fence();
    ndr_w(NDR_DMP, ndr_dseq);
    return 1;
}

// The last request's answer: 0 not done (or none out), 1 still, 2 not.
fn ndr_dump_get() -> u64 {
    if ndr_dseq == 0 || ndr_r(NDR_DMP + 64) != ndr_dseq {
        return 0;
    }
    if ndr_r(NDR_DMP + 72) != 1 {
        return 2;
    }
    return 1;
}

@total fn ndr_dump_cnt() -> u64 {
    return ndr_r(NDR_DMP + 96);
}

@total fn ndr_dump_ptr() -> u64 {
    return ndr_r(NDR_DMP + 88);
}

// Tuple j of the buffer.
@span(return, NDR_DTE) fn ndr_dump_t(j: u64) -> u64 {
    if ndr_sh0 == 0 {
        return bufaddr(ndr_dz);
    }
    return mpt_sl(ndr_sh0, NDR_SHB, NDR_DMP + 4096 + (j % NDR_DN) * NDR_DTE, NDR_DTE);
}
var ndr_dz: [u8; 96];

// ---- the relay ----

// The relay: a dump request served a chunk at a time (NDR_DCH tuples a
// call). The request taken at its first chunk: its epoch fixed (the
// table's applied one), P read at it; the answer and the done word
// published after its last tuple.
var ndr_dq: u64;                   // the request being served (0: none)
var ndr_dj: u64;                   // its tuples written
var ndr_de: u64;                   // its epoch
// whether every value of the request being served read at its epoch
machine NdrDok {
    No, Yes;
    * -> No;
    * -> Yes;
}
var ndr_dok: NdrDok;
fn ndr_dserve() -> u64 {
    let s = ndr_r(NDR_DMP);
    if s == 0 || s == ndr_r(NDR_DMP + 64) {
        return 0;
    }
    let i0 = ndr_r(NDR_DMP + 8);
    let n = ndr_r(NDR_DMP + 16);
    if n > NDR_DN {
        n = NDR_DN;
    }
    if ndr_dq != s {
        ndr_dq = s;
        ndr_dj = 0;
        ndr_de = ndb_dump_epoch();
        ndr_dok = NdrDok.Yes;
        let p = ndb_dump_ptr(ndr_de);
        if p == 18446744073709551615 {
            ndr_dok = NdrDok.No;
        }
        ndr_w(NDR_DMP + 88, p);
        ndr_w(NDR_DMP + 80, ndr_de);
    }
    let k = 0;
    while ndr_dj < n && ndr_dok == NdrDok.Yes && k < NDR_DCH fuel NDR_DCH {
        if ndb_dump_one(wadd(i0, ndr_dj), ndr_de, ndr_dump_t(ndr_dj)) != 0 {
            ndr_dok = NdrDok.No;
        }
        ndr_dj = ndr_dj + 1;
        k = k + 1;
    }
    if ndr_dj < n && ndr_dok == NdrDok.Yes {
        return 1;
    }
    ndr_w(NDR_DMP + 96, ndr_dj);
    if ndr_dok == NdrDok.Yes {
        ndr_w(NDR_DMP + 72, 1);
    } else {
        ndr_w(NDR_DMP + 72, 2);
    }
    xo_fence();
    ndr_w(NDR_DMP + 64, s);
    ndr_dq = 0;
    return 0;
}

var ndr_hk: [u8; 32];              // the account's hashed key in the relay's engine (any: only its storage root is read)
var ndr_cz: [u8; 32];              // zero: the account's balance, code hash and cc
var ndr_last: [u8; 32];            // the storage root of the last close taken
var ndr_ow: [u8; 32];
var ndr_rk: R3Close;               // the engine's next close
var ndr_pk: R3Close;               // the engine's close not yet taken
var ndr_pb: u64;                   // its ndr close's bn
// a close of the engine's not yet taken (its root, then its storage root)
machine NdrPend {
    No, Yes;
    * -> No;
    * -> Yes;
}
var ndr_pend: NdrPend;

// The account's storage root at the engine's close k into ndr_last (kept
// when the close did not change the account): 0, or the engine's error.
fn ndr_take(k: R3Close) -> u64 {
    let rc = r3_root(k, bufaddr(ndr_rt));
    if rc != 0 {
        return rc;
    }
    let n = r3_sroot_n(k);
    if n == R3_SR_NONE {
        return R3Err.Seq;
    }
    let j = 0;
    while j < n && j < 64 fuel 64 {
        let ex = r3_sroot_get(k, j, bufaddr(ndr_ow), bufaddr(ndr_rt));
        if ex == R3_SR_NONE {
            return R3Err.Seq;
        }
        if pf_cmp(bufaddr(ndr_ow), bufaddr(ndr_hk)) == 1 {
            std_bytes_cp32(bufaddr(ndr_last), bufaddr(ndr_rt));
        }
        j = j + 1;
    }
    return 0;
}

// The account made in the engine (again after a wipe): empty storage.
fn ndr_acct() -> u64 {
    let p = r3_prod(0);
    return r3_acct(p, bufaddr(ndr_hk), 1, bufaddr(ndr_cz), bufaddr(ndr_cz), bufaddr(ndr_cz));
}

// One close of the engine's (its number ndr_rk), the next one's number.
fn ndr_eclose() -> R3Close {
    let p = r3_prod(0);
    let k = ndr_rk;
    r3_close(p, k);
    ndr_rk = wadd(k, 1);
    return k;
}

// The relay's counters into the control page: its own, and r3's workers'
// CPU and footprints summed.
@total fn ndr_wstat() -> u64 {
    let cpu = r3s_cpu();
    let foot = 0;
    let w = 0;
    while w < ndr_nw && w < 16 fuel 16 {
        cpu = wadd(cpu, r3_wstat(w, 10));
        foot = wadd(foot, r3_wstat(w, 23));
        w = w + 1;
    }
    ndr_st[NdrStat.Cpu] = cpu;
    ndr_st[NdrStat.Pool] = wmul(foot, 128);
    ndr_st[NdrStat.Leaves] = 18446744073709551615;
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_w(NDR_C_STAT + 8 * k, ndr_st[k]);
        k = k + 1;
    }
    return 0;
}

// The relay's tail stored, and the producer woken when it sleeps on it.
@total fn ndr_tail() -> u64 {
    ndr_w(NDR_C_TAIL, ndr_wt);
    xo_fence();
    if ndr_r(NDR_C_PWAIT) != 0 {
        ndr_wake(NDR_C_TAIL);
    }
    return 0;
}

// A root posted: the sequence word moved and every reader woken.
@total fn ndr_posted() -> u64 {
    ndr_w(NDR_C_SEQ, wadd(ndr_r(NDR_C_SEQ), 1));
    ndr_wake(NDR_C_SEQ);
    return 0;
}

// The relay's end: its error posted, readers and the producer woken
// (ndr_wmain exits after it).
fn ndr_wend(code: u64) -> u64 {
    if code != 0 && ndr_r(NDR_C_ERR) == 0 {
        ndr_w(NDR_C_ERR, code);
    }
    ndr_wstat();
    ndr_w(NDR_C_GONE, 1);
    ndr_posted();
    ndr_wake(NDR_C_TAIL);
    return 0;
}

// The pending close taken and its root posted at entry ndr_pb % 64: 0, or
// the engine's error.
fn ndr_finish() -> u64 {
    if ndr_pend != NdrPend.Yes {
        return 0;
    }
    let t0 = r3s_now();
    let rc = ndr_take(ndr_pk);
    ndr_st[NdrStat.HClose] = wadd(ndr_st[NdrStat.HClose], wsub(r3s_now(), t0));
    ndr_pend = NdrPend.No;
    if rc != 0 {
        return rc;
    }
    ndr_st[NdrStat.Closes] = wadd(ndr_st[NdrStat.Closes], 1);
    std_bytes_cp32(bufaddr(ndr_rt), bufaddr(ndr_last));
    if ndr_can == 1 && ndr_st[NdrStat.Closes] % 7 == 0 {
        ndr_rt[31] = ndr_rt[31] ^ 1;
    }
    let eo = NDR_RES + 64 * (ndr_pb & 63);
    ndr_w(eo, 0);
    if ndr_sh0 == 0 {
        return 0;
    }
    let d = mpt_sl(ndr_sh0, NDR_SHB, eo + 8, 32);
    std_bytes_cp32(d, bufaddr(ndr_rt));
    ndr_w(eo, wadd(ndr_pb, 1));
    ndr_wstat();
    ndr_posted();
    return 0;
}

// Close bn: the one before taken first (r3's exports hold for one more
// close), then the engine's block closed and left pending. 0, or an error.
fn ndr_wclose(bn: u64) -> u64 {
    let rc = ndr_finish();
    if rc != 0 {
        return rc;
    }
    ndr_pk = ndr_eclose();
    ndr_pb = bn;
    ndr_pend = NdrPend.Yes;
    return 0;
}

// The base: the seam's n pairs written into the engine as first writes
// (closed every NDR_BCH), its root posted. 0, or the engine's error.
fn ndr_base(n: u64) -> u64 {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let t0 = r3s_now();
    ndr_acct();
    let c = 0;
    let i = 0;
    while i < n fuel 18446744073709551615 {
        if ndb_base_at(i, bufaddr(ndr_bk), bufaddr(ndr_bv)) == 1 {
            let p = r3_prod(0);
            r3_slot(p, bufaddr(ndr_hk), bufaddr(ndr_bk), bufaddr(ndr_bv));
            c = wadd(c, 1);
            if c % NDR_BCH == 0 {
                let rc = ndr_take(ndr_eclose());
                if rc != 0 {
                    return rc;
                }
            }
        }
        i = i + 1;
    }
    let rc2 = ndr_take(ndr_eclose());
    if rc2 != 0 {
        return rc2;
    }
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let d = mpt_sl(ndr_sh0, NDR_SHB, NDR_C_BROOT, 32);
    std_bytes_cp32(d, bufaddr(ndr_last));
    ndr_st[NdrStat.BaseMs] = wsub(r3s_now(), t0) / 1000000;
    ndr_wstat();
    ndr_w(NDR_C_BASE, 1);
    ndr_posted();
    return 0;
}

// A relay with nothing to forward sleeps on the head word until a publish
// wakes it (ndr_pub; at most NDR_BS): its announcement first, a fence,
// then the head read again.
@total fn ndr_sleep() -> u64 {
    ndr_wann = wadd(ndr_wann, 1);
    if ndr_wann == 0 {
        ndr_wann = 1;
    }
    ndr_w(NDR_C_SLEEP, ndr_wann);
    xo_fence();
    let h = ndr_r(NDR_C_HEAD);
    if h == ndr_wt {
        ndr_waitw(NDR_C_HEAD, h, NDR_BS);
    }
    ndr_w(NDR_C_SLEEP, 0);
    return 0;
}

// The records [ndr_wt, h) forwarded (at most NDR_RN): 0, 1 at a STOP, 2 a
// record out of order or of no kind or the engine's error (ndr_derr says
// which), 3 unmapped.
var ndr_derr: NdrErr;
fn ndr_drain(h: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 3;
    }
    let t0 = r3s_now();
    let hc0 = ndr_st[NdrStat.HClose];
    let k = 0;
    let stop = 0;
    while ndr_wt != h && stop == 0 && k < NDR_RN fuel NDR_RN {
        if ndr_sh0 == 0 {
            return 3;
        }
        let t = ndr_wt;
        let ki = NdrRec(load8(mpt_sl(ndr_sh0, NDR_SHB, NDR_KND + (t & (NDR_RN - 1)), 1)));
        let o = ndr_slot(t);
        ndr_wt = wadd(t, 1);
        ndr_st[NdrStat.Recs] = wadd(ndr_st[NdrStat.Recs], 1);
        if ki == NdrRec.Put {
            let p = r3_prod(0);
            r3_slot(p, bufaddr(ndr_hk), mpt_sl(ndr_sh0, NDR_SHB, o, 32), mpt_sl(ndr_sh0, NDR_SHB, o + 32, 32));
            if (ndr_wt & (NDR_TAILN - 1)) == 0 {
                ndr_tail();
            }
        } else if ki == NdrRec.Close {
            let bn = ndr_r(o);
            if ndr_wexp != 0 && wadd(bn, 1) != ndr_wexp {
                ndr_derr = NdrErr.Order;
                return 2;
            }
            ndr_wexp = wadd(bn, 2);
            ndr_tail();
            if ndr_wclose(bn) != 0 {
                ndr_derr = NdrErr.Engine;
                return 2;
            }
        } else if ki == NdrRec.Wipe {
            let p2 = r3_prod(0);
            r3_delacct(p2, bufaddr(ndr_hk));
            ndr_acct();
        } else if ki == NdrRec.Stop {
            stop = 1;
        } else {
            ndr_derr = NdrErr.Rec;
            return 2;
        }
        k = k + 1;
    }
    ndr_tail();
    // forwarding time: the drain's, less the roots it waited for
    let all = wsub(r3s_now(), t0);
    let hp = wsub(ndr_st[NdrStat.HClose], hc0);
    if all > hp {
        ndr_st[NdrStat.Apply] = wadd(ndr_st[NdrStat.Apply], all - hp);
    }
    return stop;
}

// The relay's life: its engine started (r3 told nothing of NDB: no
// external owner, no stats line, an empty provider), the base built, then
// records forwarded until a STOP or an error, when it exits; it dies with
// its parent. It returns only for ppid 0, which no fork passes.
@halts("the forked relay: dies with its parent (r3s_pdeath); ndr_start exits with its code at STOP or an error") fn ndr_wmain(ppid: u64, n: u64) -> u64 {
    if ppid == 0 {
        return 1;
    }
    r3s_pdeath(ppid);
    ndr_wt = 0;
    ndr_wann = 0;
    ndr_wexp = 0;
    ndr_pend = NdrPend.No;
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_st[k] = 0;
        k = k + 1;
    }
    let j = 0;
    while j < 32 fuel 32 {
        ndr_hk[j] = 0x4e;
        ndr_cz[j] = 0;
        j = j + 1;
    }
    r3_config_xown(0, bufaddr(ndr_cz));
    r3_stat_every = 0;
    // the node's own engine knobs, which this fork inherits, set back to
    // r3's defaults: this engine's provider is empty (nothing is ever read
    // from the store), so no read-ahead (TL_D3_R3_PF=1 forked workers that
    // opened the store's batched reads and failed the base), no regions
    // (TL_D3_R3_SPLIT) and no late passes (TL_D3_R3_TAIL)
    r3_config_pf(0);
    r3_config_split(0, 0);
    r3_config_split_remote(0);
    r3_config_tail(0, 0);
    r3p_empty_on();
    let rwait = 0;
    while ndr_r(NDR_C_READY) == 0 && ndr_r(NDR_C_ERR) == 0 && rwait < 18446744073709551615 fuel 18446744073709551615 {
        ndr_waitw(NDR_C_READY, 0, NDR_BS);
        rwait = rwait + 1;
    }
    if ndr_r(NDR_C_READY) == 2 {
        ndr_wend(0);
        return 0;
    }
    let code = 0;
    if r3_start(ndr_nw, 0, ndr_flush) != 0 {
        code = NdrErr.Engine;
    } else if ndr_base(n) != 0 {
        code = NdrErr.Engine;
    } else if ndr_sh0 != 0 && ndr_r(NDR_C_ECHK) == 1 && pf_cmp(bufaddr(ndr_last), mpt_sl(ndr_sh0, NDR_SHB, NDR_C_EROOT, 32)) != 1 {
        code = NdrErr.Engine;
    }
    let idle = 0;
    let it = 0;
    while code == 0 && it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let h = ndr_r(NDR_C_HEAD);
        let dm = ndr_dserve();
        if h != ndr_wt {
            idle = 0;
            let d = ndr_drain(h);
            if d == 1 {
                break;
            }
            if d == 2 {
                code = ndr_derr;
            } else if d != 0 {
                code = NdrErr.Init;
            }
        } else if ndr_pend == NdrPend.Yes && (r3_ready(ndr_pk) == 1 || idle > NDR_SPIN) {
            // nothing to forward: the pending close's root, ready or waited for
            if ndr_finish() != 0 {
                code = NdrErr.Engine;
            }
            idle = 0;
        } else if dm == 0 {
            idle = wadd(idle, 1);
            xo_pause();
            if idle > NDR_SPIN {
                ndr_sleep();
                if ndr_r(NDR_C_HEAD) == ndr_wt {
                    idle = NDR_SPIN;
                } else {
                    idle = 0;
                }
            }
        }
    }
    if code == 0 && ndr_finish() != 0 {
        code = NdrErr.Engine;
    }
    ndr_wend(code);
    if code == 0 {
        r3_stop(r3_prod(0));
    }
    return code;
}
