// ndb_root.tl: the NDB root worker (docs/engine/ndb.md (b)), prefix ndr_.
// A forked process holds one storage trie fully resident in
// store/mpt_mem.tl (keys the 64 nibbles of a hashed slot, values the RLP of
// the 32-byte big-endian slot value with its leading zeros stripped, as
// store/state.tl st_slot_rlp), applies the trie's writes as the producer
// streams them, and posts one 32-byte storage root per close.
//
//   ndr_init()          before any fork that should reach the roots: maps
//                       the shared ring, control and results pages once
//                       (store/r3_sys.tl r3s_shm), so every process forked
//                       after it reads them; reads TL_NDR_FLUSH (records
//                       between hash-ahead passes, default NDR_FLUSH0; 0:
//                       hash only at a close) and TL_NDR_CAN (1: every 7th
//                       root posted has a bit flipped: a test's canary).
//   ndr_start(src, n)   forks the worker. It builds its trie from the n
//                       pairs the seam ndb_base_at(i, hs_out32, val_out32)
//                       gives (1: a live pair, 0: an empty cell, skipped;
//                       store/ndb_base_none.tl is the empty default), then
//                       posts the base root (ndr_base_root). src is an
//                       address inside the mapping the seam reads (0:
//                       none): the fork leaves every other large private
//                       mapping of this process out of the worker
//                       (store/fork_skip.tl's list), never that one, nor
//                       store/mpt.tl's scratch stack (mpt_init runs here,
//                       before the fork). Ok, or why not (not initialized,
//                       already started, a forked copy of the producer,
//                       this process holds an mpt_mem pool of its own, the
//                       fork failed).
//   ndr_put(hs32, val32) appends a write (a zero value deletes);
//   ndr_wipe()          every leaf gone;
//   ndr_close(bn)       block bn's writes end (closes come in order: bn is
//                       the previous close's + 1, the first any); writes for
//                       bn + 1 may follow at once. Each returns Ok, or
//                       why not (the worker died or failed, not the
//                       producer, a close out of order). A full ring waits
//                       for the worker (polls, then a futex sleep on its
//                       tail).
//   ndr_root(bn, out32) any process forked after ndr_init: waits (polls,
//                       then a futex sleep on the results' sequence word)
//                       until root bn is posted; Ok, NdrErr.Old when its entry
//                       (bn % 64 of 64) already holds a later close's
//                       root, NdrErr.Dead when the worker died, or the
//                       worker's error.
//   ndr_base_root(out32) the same for the base root.
//   ndr_stop()          the producer: the worker told to exit, and reaped.
//   ndr_stat(k)         NdrStat below; ndr_pid() the worker's pid.
//
// The worker applies records as they come, runs a hash-ahead pass (mm_root
// of the dirty paths, its result discarded) every ndr_flush records so a
// close's tail is small, and at a close hashes, posts {bn + 1, root} at
// entry bn % 64 (tag 0 first, then the root, then the tag: a reader copies
// the root between two equal reads of the tag) and wakes the readers. It
// dies with its parent (PR_SET_PDEATHSIG) and exits on STOP.

@deterministic;

const NDR_RN = 65536;              // ring records (a power of two)
const NDR_RB = 4194304;            // NDR_RN * 64
const NDR_RES = 4096;              // results: 64 entries of 64 bytes
const NDR_KND = 8192;              // a kind byte per ring record
const NDR_RING = 73728;            // NDR_KND + NDR_RN
const NDR_SHB = 4268032;           // NDR_RING + NDR_RB
const NDR_SHB_W = 4268024;         // NDR_SHB - 8: the last word's offset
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
// ndr_stat(k): the worker's counters (Recs .. Pool, as of its last close
// or its base) and this producer's.
enum NdrStat {
    Recs = 0,                      // records applied
    Closes,                        // closes
    Apply,                         // ns applying records (hash passes excluded)
    HClose,                        // ns hashing at closes
    Ahead,                         // ns in hash-ahead passes
    Leaves,                        // leaves live
    BaseMs,                        // base build ms (inserts and its root)
    Cpu,                           // the worker's CPU ns
    Pool,                          // the worker's mpt_mem pool bytes in use
    PFull,                         // this producer's sleeps on a full ring
    Backlog,                       // records published and not yet applied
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
}
const NDR_FLUSH0 = 8192;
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
var ndr_kc: [u8; 16] = "TL_NDR_CAN=";
// the worker's
var ndr_wt: u64;                   // records applied
var ndr_wann: u64;                 // sleep announcements
var ndr_wexp: u64;                 // the next close's bn + 1 (0: any)
var ndr_since: u64;                // records since the last hash pass
var ndr_st: [u64; 9];              // NdrStat Recs .. Pool
var ndr_nib: [u8; 64];
var ndr_vb: [u8; 64];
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
@halts("start-up allocation: r3s_shm and r3s_wof halt when the mmap fails") fn ndr_init() -> NdrErr {
    if ndr_sh0 != 0 {
        return NdrErr.Ok;
    }
    ndr_sh0 = r3s_shm(NDR_SHB);
    ndr_tok = r3s_wof();
    let n = xo_environ(bufaddr(ndr_env), NDR_ENVB);
    ndr_flush = ndr_envv(bufaddr(ndr_kf), 13, n, NDR_FLUSH0);
    ndr_can = ndr_envv(bufaddr(ndr_kc), 11, n, 0) & 1;
    return NdrErr.Ok;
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
// on 1 MADV_DONTFORK, on 0 MADV_DOFORK again, through mpt_mem's madvise
// (mm_madv) itself, since a disk3 build's mm_fork_idle advises nothing.
fn ndr_skip(on: u64) -> u64 {
    let adv = 11;
    if on == 1 {
        adv = 10;
    }
    let n = fks_n();
    let q = 0;
    while q < n && q < FKS_NR fuel FKS_NR {
        mm_madv(fks_at(q), fks_len(q), adv);
        q = q + 1;
    }
    // mpt_mem's scratch stack (store/mpt.tl mpt_scr) forks with the worker
    if on == 1 && mpt_scr != 0 {
        mm_madv(mpt_scr, MPT_SCRATCH, 11);
    }
    return n;
}

@halts("reads /proc/self/maps: sys_read_file exits 3 at FKS_MAPB bytes") fn ndr_scan(src: u64) -> u64 {
    let n = sys_read_file(fks_path(), fks_buf(), FKS_MAPB);
    if n > FKS_MAPB {
        n = 0;
    }
    let exn = 0;
    if src != 0 {
        exn = 1;
    }
    return fks_scan(n, src, exn, 0, 0);
}

// Forks the worker (see the top of the file).
@halts("forks the worker, whose life ends in exit") fn ndr_start(src: u64, n: u64) -> NdrErr {
    if ndr_sh0 == 0 || ndr_tok == 0 {
        return NdrErr.Init;
    }
    if ndr_sh0 == 0 || ndr_tok == 0 {
        return NdrErr.Init;
    }
    if ndr_run == NdrRun.Started || mm_pool != 0 {
        return NdrErr.State;
    }
    if ndr_ppid != 0 && r3s_getpid() != ndr_ppid {
        // a forked copy of a producer: it may read the roots, never start
        return NdrErr.Prod;
    }
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, 0, NDR_RING), NDR_RING);
    ndr_h = 0;
    ndr_tc = 0;
    ndr_woke = 0;
    ndr_next = 0;
    ndr_pfull = 0;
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
        ndr_wmain(me, n);
        return NdrErr.Fork;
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

// The ring full: the producer waits for the worker's tail.
@event("ring full: waits for the NDB root worker")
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

// The producer's checks before a record: 0, or an error.
@total fn ndr_pre() -> NdrErr {
    if ndr_isprod() == 0 {
        if ndr_run != NdrRun.Started || ndr_tok == 0 {
            return NdrErr.Init;
        }
        return NdrErr.Prod;
    }
    let e = NdrErr(ndr_r(NDR_C_ERR));
    if e != NdrErr.Ok {
        return e;
    }
    return ndr_room();
}

@span(hs32, 32, val32, 32) fn ndr_put(hs32: u64, val32: u64) -> NdrErr {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let e = ndr_pre();
    if e != NdrErr.Ok {
        return e;
    }
    let d = mpt_sl(ndr_sh0, NDR_SHB, ndr_slot(ndr_h), 64);
    store64(d, load64(hs32));
    store64(d + 8, load64(hs32 + 8));
    store64(d + 16, load64(hs32 + 16));
    store64(d + 24, load64(hs32 + 24));
    store64(d + 32, load64(val32));
    store64(d + 40, load64(val32 + 8));
    store64(d + 48, load64(val32 + 16));
    store64(d + 56, load64(val32 + 24));
    ndr_pub(NdrRec.Put, 0);
    return NdrErr.Ok;
}

fn ndr_wipe() -> NdrErr {
    let e = ndr_pre();
    if e != NdrErr.Ok {
        return e;
    }
    ndr_pub(NdrRec.Wipe, 0);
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
    if ndr_r(NDR_C_GONE) == 0 && ndr_r(NDR_C_ERR) == 0 && ndr_room() == NdrErr.Ok {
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

// ---- the worker ----

// The 64 nibbles of the 32-byte key at hs into ndr_nib.
@span(hs, 32) fn ndr_nibs(hs: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(hs + i);
        ndr_nib[2 * i] = b >> 4;
        ndr_nib[2 * i + 1] = b & 15;
        i = i + 1;
    }
    return 0;
}

// 1 when the trie holds a leaf at key ndr_nib (a walk of mpt_mem's nodes:
// a leaf's or an extension's path compared, a branch's child by nibble).
fn ndr_has() -> u64 {
    let n = mm_root_node;
    let d = 0;
    let lvl = 0;
    while n != 0 && lvl < 130 fuel 130 {
        lvl = lvl + 1;
        let s = mm_at(n, MM_NB);
        let t = MmKind(load64(s));
        if t == MmKind.Branch {
            if d >= 64 {
                return 0;
            }
            n = load64(s + 8 * (MM_CH + (ndr_nib[d] & 15)));
            d = d + 1;
        } else {
            let pl = load64(s + 8 * MM_PL);
            if pl > 64 || d > 64 - pl {
                return 0;
            }
            let p = mm_at(load64(s + 8 * MM_PA), pl);
            let j = 0;
            while j < pl && j < 64 fuel 64 {
                let q = d + j;
                if q >= 64 || load8(p + j) != ndr_nib[q] {
                    return 0;
                }
                j = j + 1;
            }
            d = d + pl;
            if t == MmKind.Leaf {
                if d == 64 {
                    return 1;
                }
                return 0;
            }
            n = load64(s + 8 * MM_XC);
        }
    }
    return 0;
}

// One write: the key's nibbles in ndr_nib, its 32-byte value at v.
@span(v, 32) fn ndr_apply(v: u64) -> u64 {
    let w = rlp_put_uint_be_s(bufaddr(ndr_vb), 64, 0, v, 32);
    if w > 33 || (w == 1 && ndr_vb[0] == 0x80) {
        w = 0;
    }
    let had = ndr_has();
    let kp = bufaddr(ndr_nib);
    mm_put(kp, 64, bufaddr(ndr_vb), w);
    if w == 0 && had == 1 {
        ndr_st[NdrStat.Leaves] = wsub(ndr_st[NdrStat.Leaves], 1);
    }
    if w != 0 && had == 0 {
        ndr_st[NdrStat.Leaves] = wadd(ndr_st[NdrStat.Leaves], 1);
    }
    return 0;
}

// The worker's counters into the control page.
@total fn ndr_wstat() -> u64 {
    ndr_st[NdrStat.Cpu] = r3s_cpu();
    ndr_st[NdrStat.Pool] = wsub(mm_pp, mm_pool);
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_w(NDR_C_STAT + 8 * k, ndr_st[k]);
        k = k + 1;
    }
    return 0;
}

// The worker's tail stored, and the producer woken when it sleeps on it.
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

// The worker's end: its error posted, readers and the producer woken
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

// A hash-ahead pass: the dirty paths hashed, the root discarded.
fn ndr_ahead() -> u64 {
    let t0 = r3s_now();
    mm_root(bufaddr(ndr_rt));
    ndr_st[NdrStat.Ahead] = wadd(ndr_st[NdrStat.Ahead], wsub(r3s_now(), t0));
    ndr_since = 0;
    return 0;
}

// Close bn: the root hashed and posted at entry bn % 64.
fn ndr_wclose(bn: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let t0 = r3s_now();
    mm_root(bufaddr(ndr_rt));
    ndr_st[NdrStat.HClose] = wadd(ndr_st[NdrStat.HClose], wsub(r3s_now(), t0));
    ndr_since = 0;
    ndr_st[NdrStat.Closes] = wadd(ndr_st[NdrStat.Closes], 1);
    if ndr_can == 1 && ndr_st[NdrStat.Closes] % 7 == 0 {
        ndr_rt[31] = ndr_rt[31] ^ 1;
    }
    let eo = NDR_RES + 64 * (bn & 63);
    ndr_w(eo, 0);
    if ndr_sh0 == 0 {
        return 0;
    }
    let d = mpt_sl(ndr_sh0, NDR_SHB, eo + 8, 32);
    let s = bufaddr(ndr_rt);
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    ndr_w(eo, wadd(bn, 1));
    ndr_wstat();
    ndr_posted();
    return 0;
}

// The base: the seam's n pairs inserted, its root posted.
fn ndr_base(n: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let t0 = r3s_now();
    let i = 0;
    while i < n fuel 18446744073709551615 {
        if ndb_base_at(i, bufaddr(ndr_bk), bufaddr(ndr_bv)) == 1 {
            ndr_nibs(bufaddr(ndr_bk));
            ndr_apply(bufaddr(ndr_bv));
        }
        i = i + 1;
    }
    let hs = bufaddr(ndr_rt);
    mm_root(hs);
    if ndr_sh0 == 0 {
        return 0;
    }
    let d = mpt_sl(ndr_sh0, NDR_SHB, NDR_C_BROOT, 32);
    store64(d, load64(hs));
    store64(d + 8, load64(hs + 8));
    store64(d + 16, load64(hs + 16));
    store64(d + 24, load64(hs + 24));
    ndr_st[NdrStat.BaseMs] = wsub(r3s_now(), t0) / 1000000;
    ndr_wstat();
    ndr_w(NDR_C_BASE, 1);
    ndr_posted();
    return 0;
}

// A worker with nothing to apply sleeps on the head word until a publish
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

// The records [ndr_wt, h) applied (at most NDR_RN): 0, 1 at a STOP, 2 a
// record out of order or of no kind (ndr_derr says which), 3 unmapped.
var ndr_derr: NdrErr;
fn ndr_drain(h: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 3;
    }
    let t0 = r3s_now();
    let ah0 = ndr_st[NdrStat.Ahead];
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
            ndr_nibs(mpt_sl(ndr_sh0, NDR_SHB, o, 32));
            ndr_apply(mpt_sl(ndr_sh0, NDR_SHB, o + 32, 32));
            ndr_since = wadd(ndr_since, 1);
            if ndr_flush != 0 && ndr_since >= ndr_flush {
                ndr_ahead();
            }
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
            ndr_wclose(bn);
        } else if ki == NdrRec.Wipe {
            mm_reset();
            ndr_st[NdrStat.Leaves] = 0;
            ndr_since = 0;
        } else if ki == NdrRec.Stop {
            stop = 1;
        } else {
            ndr_derr = NdrErr.Rec;
            return 2;
        }
        k = k + 1;
    }
    ndr_tail();
    // apply time: the drain's, less its hash passes
    let all = wsub(r3s_now(), t0);
    let hp = wadd(wsub(ndr_st[NdrStat.Ahead], ah0), wsub(ndr_st[NdrStat.HClose], hc0));
    if all > hp {
        ndr_st[NdrStat.Apply] = wadd(ndr_st[NdrStat.Apply], all - hp);
    }
    return stop;
}

// A forked worker's life: it exits (once, at its end) at a STOP or an
// error, and dies with its parent; it returns only for ppid 0, which no
// fork passes.
@halts("the forked worker: dies with its parent, exits at STOP or an error") fn ndr_wmain(ppid: u64, n: u64) -> u64 {
    if ppid == 0 {
        return 1;
    }
    r3s_pdeath(ppid);
    mm_init();
    ndr_wt = 0;
    ndr_wann = 0;
    ndr_wexp = 0;
    ndr_since = 0;
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_st[k] = 0;
        k = k + 1;
    }
    ndr_base(n);
    let idle = 0;
    let it = 0;
    let code = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let h = ndr_r(NDR_C_HEAD);
        if h != ndr_wt {
            idle = 0;
            let d = ndr_drain(h);
            if d == 1 {
                break;
            }
            if d == 2 {
                code = ndr_derr;
                break;
            }
            if d != 0 {
                code = NdrErr.Init;
                break;
            }
        } else {
            idle = wadd(idle, 1);
            xo_pause();
            if idle > NDR_SPIN {
                ndr_sleep();
                idle = 0;
            }
        }
    }
    ndr_wend(code);
    return r3s_exit(code);
}
