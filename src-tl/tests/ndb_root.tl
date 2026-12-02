// ndb_root.tl: the NDB root workers (docs/engine/ndb.md (b)), prefix ndr_.
// W forked processes (TL_NDB_W, default NDR_W0, 1..16) hold one storage
// trie fully resident between them in store/mpt_mem.tl (keys the 64
// nibbles of a hashed slot, values the RLP of the 32-byte big-endian slot
// value with its leading zeros stripped, as store/state.tl st_slot_rlp),
// apply the trie's writes as the producer streams them, and post what one
// 32-byte storage root per close is combined from.
//
// Sharding: worker w owns the first nibbles x with (x * W) >> 4 == w (r3's
// partition) and keeps one mpt_mem trie per owned nibble over the 63-nibble
// suffix of its keys, so a subtrie's root node is the full trie's node at
// depth 1. The producer routes each write to its nibble's worker ring and
// sends every close and wipe to all of them. At a close each worker posts,
// per owned nibble, empty or two hashes: the subtrie root node's (its RLP
// is never under 32 bytes, so that hash is the reference a branch holds)
// and its single root (the full trie's root were that nibble the only
// non-empty one: a leaf or an extension with the nibble put before its
// path, a branch under an extension of the one nibble). A reader combines:
// no nibble the empty trie's root, one that nibble's single root, two or
// more the hash of the 17-item branch of their references.
//
//   ndr_init()          before any fork that should reach the roots: maps
//                       the shared rings, control and results pages once
//                       (lib/os.tl os_shm), so every process forked
//                       after it reads them; reads TL_NDB_W (the workers),
//                       TL_NDR_FLUSH (records between a worker's hash-ahead
//                       passes, default NDR_FLUSH0 / W; 0: hash only at a
//                       close) and TL_NDR_CAN (1: every 7th root posted has
//                       a bit flipped: a test's canary).
//   ndr_start(src, n)   forks the workers. Each builds its subtries from the
//                       pairs of its nibbles among the n the seam
//                       ndb_base_at(i, hs_out32, val_out32) gives (1: a live
//                       pair, 0: an empty cell, skipped; every worker scans
//                       all n), then posts its part of the base root
//                       (ndr_base_root). src is an address inside the
//                       mapping the seam reads (0: none): the fork leaves
//                       every other large private mapping of this process
//                       out of the workers (store/fork_skip.tl's list), never
//                       that one, nor store/mpt.tl's scratch stack (mpt_init
//                       runs here, before the forks). Ok, or why not (not
//                       initialized, already started, a forked copy of the
//                       producer, this process holds an mpt_mem pool of its
//                       own, a fork failed).
//   ndr_put(hs32, val32) appends a write (a zero value deletes) to its
//                       nibble's worker;
//   ndr_wipe()          every leaf gone (all workers);
//   ndr_close(bn)       block bn's writes end (closes come in order: bn is
//                       the previous close's + 1, the first any); writes for
//                       bn + 1 may follow at once. Each returns Ok, or
//                       why not (a worker died or failed, not the
//                       producer, a close out of order). A full ring waits
//                       for its worker (polls, then a futex sleep on its
//                       tail).
//   ndr_root(bn, out32) any process forked after ndr_init: waits (polls,
//                       then a futex sleep on the first missing worker's
//                       sequence word) until every worker posted bn, and
//                       combines; Ok, NdrErr.Old when an entry (bn % 64 of
//                       64) already holds a later close's, NdrErr.Dead when
//                       a worker died, or a worker's error.
//   ndr_base_root(out32) the same for the base root.
//   ndr_stop()          the producer: the workers told to exit, and reaped.
//   ndr_stat(k)         NdrStat below; ndr_pid() worker 0's pid, ndr_wpid(w)
//                       worker w's.
//
// A worker applies records as they come, runs a hash-ahead pass (its dirty
// subtries' paths hashed, the results discarded) every ndr_flush records so
// a close's tail is small, and at a close hashes, posts its entry at bn % 64
// (tag 0 first, then the nibbles, then the tag bn + 1: a reader copies the
// entry between two equal reads of the tag) and wakes the readers. It dies
// with its parent (PR_SET_PDEATHSIG) and exits on STOP.

@deterministic;

const NDR_WMAX = 16;               // workers at most (one per first nibble)
const NDR_W0 = 4;                  // TL_NDB_W's default
const NDR_RN = 65536;              // ring records per worker (a power of two)
const NDR_RB = 4194304;            // NDR_RN * 64
// the shared mapping: a global page, then a region per worker
const NDR_G = 4096;
const NDR_G_ERR = 0;               // the first error (a worker's, or a death found)
const NDR_G_GONE = 64;             // 1 once any worker exited or was found dead
const NDR_G_W = 128;               // the started workers' count
// a worker's region at NDR_G + NDR_WB * w: control words (each on its own
// line where two processes write), its 64 result entries, its base entry,
// a kind byte per ring record, its ring
const NDR_C_HEAD = 0;              // records published (producer)
const NDR_C_TAIL = 64;             // records applied (worker)
const NDR_C_SLEEP = 128;           // worker: its sleep announcement (0: awake)
const NDR_C_PWAIT = 192;           // producer: 1 while it sleeps on the tail
const NDR_C_PID = 256;             // the worker's pid
const NDR_C_GONE = 320;            // 1 once the worker exited
const NDR_C_SEQ = 384;             // entries posted (readers sleep on it)
const NDR_C_STAT = 448;            // the worker's counters, NdrStat Recs .. Pool
const NDR_RES = 1024;              // 64 entries of NDR_EB bytes
// an entry: word 0 its tag (bn + 1; the base's 1), word 1 the mask of its
// non-empty nibbles, then nibble x's reference and single root at 64 + 64 x
const NDR_EB = 1088;
const NDR_BRES = 70656;            // the base entry (NDR_RES + 64 * NDR_EB)
const NDR_KND = 73728;             // a kind byte per ring record
const NDR_RING = 139264;           // NDR_KND + NDR_RN
const NDR_WB = 4333568;            // NDR_RING + NDR_RB
const NDR_WB_W = 4333560;          // NDR_WB - 8: a region's last word
const NDR_SHB = 69341184;          // NDR_G + NDR_WMAX * NDR_WB
const NDR_SHB_W = 69341176;        // NDR_SHB - 8: the last word's offset
// ndr_stat(k): the workers' counters (Recs .. Pool, as of their last close
// or their base: summed over the workers, but Closes (worker 0's) and
// BaseMs (the slowest's)) and this producer's.
enum NdrStat {
    Recs = 0,                      // records applied
    Closes,                        // closes
    Apply,                         // ns applying records (hash passes excluded)
    HClose,                        // ns hashing at closes
    Ahead,                         // ns in hash-ahead passes
    Leaves,                        // leaves live
    BaseMs,                        // base build ms (inserts and its hashes)
    Cpu,                           // the workers' CPU ns
    Pool,                          // the workers' mpt_mem pool bytes in use
    PFull,                         // this producer's sleeps on a full ring
    Backlog,                       // records published and not yet applied
    Workers,                       // the started workers
}
const NDR_S_N = 9;                 // a worker's words (Recs .. Pool)
// what the calls answer: Ok, or why not
enum NdrErr {
    Ok = 0,
    Init,                          // not initialized, or no worker started
    State,                         // already started, or this process holds a pool
    Prod,                          // not the producer (a forked copy of it)
    Fork,                          // a fork failed
    Dead,                          // a worker died
    Old,                           // the root's entry holds a later close's
    Order,                         // a close out of order
    Rec,                           // a worker read a record of no kind
}
const NDR_FLUSH0 = 8192;
const NDR_SPIN = 4096;             // polls before a futex sleep
const NDR_BS = 2000000;            // a sleep's backstop, ns
const NDR_TAILN = 1024;            // a worker stores its tail at least this often
const NDR_ENVB = 65536;

enum NdrRec {
    None = 0,
    Put,
    Close,
    Wipe,
    Stop,
}

// The producer: the workers running (ndr_start) or not (ndr_stop, or never).
machine NdrRun {
    Off, Started;
    Off -> Started;
    * -> Off;
}

var ndr_sh0: u64;                  // the shared mapping
var ndr_tok: u64;                  // a MADV_WIPEONFORK page: word 0 is 1 in the producer alone
var ndr_ppid: u64;                 // the process that forked the workers
var ndr_run: NdrRun;
var ndr_flush: u64;                // records between hash-ahead passes (0: closes only)
var ndr_can: u64;                  // TL_NDR_CAN: 1 flips a bit of every 7th root posted
var ndr_nw: u64;                   // the workers (TL_NDB_W; the producer's and theirs)
var ndr_wmap: [u64; 16];           // first nibble -> its worker
var ndr_h: [u64; 16];              // producer: records published, per worker
var ndr_tc: [u64; 16];             // producer: each tail as last read
var ndr_woke: [u64; 16];           // producer: the last announcement woken, per worker
var ndr_next: u64;                 // producer: the next close's bn + 1 (0: any)
var ndr_pfull: u64;                // producer: sleeps on a full ring
var ndr_env: [u8; 65536];
var ndr_kf: [u8; 16] = "TL_NDR_FLUSH=";
var ndr_kc: [u8; 16] = "TL_NDR_CAN=";
var ndr_kw: [u8; 16] = "TL_NDB_W=";
// a reader's: the entries' nibbles as copied, a branch's encoding
var ndr_cr: [u8; 1024];
var ndr_cb: [u8; 640];
// the worker's
var ndr_me: u64;                   // its index
var ndr_rn: [u64; 16];             // its subtries' root nodes by first nibble (0: empty)
var ndr_wt: u64;                   // records applied
var ndr_wann: u64;                 // sleep announcements
var ndr_wexp: u64;                 // the next close's bn + 1 (0: any)
var ndr_since: u64;                // records since the last hash pass
var ndr_st: [u64; 9];              // NdrStat Recs .. Pool
var ndr_nib: [u8; 64];
var ndr_vb: [u8; 64];
var ndr_rt: [u8; 32];
var ndr_sg: [u8; 32];
var ndr_bk: [u8; 32];
var ndr_bv: [u8; 32];
var ndr_enc: [u8; 256];
var ndr_pn: [u8; 72];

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

// Worker w's word at off of its region.
@total @pre(off <= NDR_WB_W) fn ndr_wr(w: u64, off: u64) -> u64 {
    return ndr_r(NDR_G + NDR_WB * (w & 15) + off);
}

@total @pre(off <= NDR_WB_W) fn ndr_ww(w: u64, off: u64, v: u64) -> u64 {
    return ndr_w(NDR_G + NDR_WB * (w & 15) + off, v);
}

// len bytes at off of worker w's region (ndr_nul's before ndr_init).
var ndr_nul: [u8; 64];
@pre(len <= 64) @span(return, len) fn ndr_wa(w: u64, off: u64, len: u64) -> u64 {
    if ndr_sh0 == 0 {
        return mpt_sl(bufaddr(ndr_nul), 64, 0, len);
    }
    return mpt_sl(ndr_sh0, NDR_SHB, wadd(NDR_G + NDR_WB * (w & 15), off), len);
}

// The futex word at off of worker w's region: woken, or slept on while it
// holds v (ns at most).
@pre(off <= NDR_WB_W) fn ndr_wake(w: u64, off: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return r3s_wake(mpt_sl(ndr_sh0, NDR_SHB, NDR_G + NDR_WB * (w & 15) + off, 8));
}

@pre(off <= NDR_WB_W) fn ndr_waitw(w: u64, off: u64, v: u64, ns: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    return r3s_wait(mpt_sl(ndr_sh0, NDR_SHB, NDR_G + NDR_WB * (w & 15) + off, 8), v, ns);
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

// w as a worker count: 1..NDR_WMAX.
@total fn ndr_wclamp(w: u64) -> u64 {
    if w == 0 {
        return 1;
    }
    if w > NDR_WMAX {
        return NDR_WMAX;
    }
    return w;
}

// The shared pages, mapped once, and the knobs (see the top of the file).
@halts("start-up allocation: os_shm and os_wof halt when the mmap fails") fn ndr_init() -> NdrErr {
    if ndr_sh0 != 0 {
        return NdrErr.Ok;
    }
    ndr_sh0 = os_shm(NDR_SHB, 0, R3S_HALT);
    ndr_tok = os_wof(R3S_HALT);
    let n = xo_environ(bufaddr(ndr_env), NDR_ENVB);
    ndr_nw = ndr_wclamp(ndr_envv(bufaddr(ndr_kw), 9, n, NDR_W0));
    // by default the workers' records between passes add up to NDR_FLUSH0
    ndr_flush = ndr_envv(bufaddr(ndr_kf), 13, n, NDR_FLUSH0 / ndr_nw);
    ndr_can = ndr_envv(bufaddr(ndr_kc), 11, n, 0) & 1;
    return NdrErr.Ok;
}

// Tests: the hash-ahead interval and the canary, after ndr_init and before
// ndr_start (the workers inherit them).
@total fn ndr_config(flush: u64, can: u64) -> u64 {
    ndr_flush = flush;
    ndr_can = can & 1;
    return 0;
}

// Tests: the workers (1..NDR_WMAX), after ndr_init and before ndr_start.
@total fn ndr_config_w(w: u64) -> u64 {
    ndr_nw = ndr_wclamp(w);
    return 0;
}

// 1 in the process that started the workers (the token page is zero in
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

// The started workers (0: none).
@total fn ndr_nstarted() -> u64 {
    let n = ndr_r(NDR_G_W);
    if n > NDR_WMAX {
        return NDR_WMAX;
    }
    return n;
}

@total fn ndr_wpid(w: u64) -> u64 {
    if w >= ndr_nstarted() {
        return 0;
    }
    return ndr_wr(w, NDR_C_PID);
}

@total fn ndr_pid() -> u64 {
    return ndr_wpid(0);
}

// 1 when worker w is gone: it said so, it was reaped here (its parent),
// or (in another process) it no longer exists (a worker that died is a
// zombie, which kill(pid, 0) still finds, until its parent reaps it).
@total fn ndr_wdead(w: u64) -> u64 {
    if ndr_wr(w, NDR_C_GONE) == 1 {
        return 1;
    }
    let pid = ndr_wr(w, NDR_C_PID);
    if pid == 0 {
        return 0;
    }
    if r3s_getpid() == ndr_ppid {
        if r3s_reap(pid, 1) == pid {
            return 1;
        }
    } else if r3s_kill(pid, 0) > 18446744073709547520 {
        return 1;
    }
    return 0;
}

// 1 when any worker is gone. A death found here is posted in the error
// word and the gone word, so every process sees it.
@total fn ndr_dead() -> u64 {
    if ndr_r(NDR_G_GONE) == 1 {
        return 1;
    }
    let nw = ndr_nstarted();
    let w = 0;
    let dead = 0;
    while w < nw && dead == 0 fuel 16 {
        if ndr_wdead(w) == 1 {
            dead = 1;
            ndr_ww(w, NDR_C_GONE, 1);
        }
        w = w + 1;
    }
    if dead == 1 {
        if ndr_r(NDR_G_ERR) == 0 {
            ndr_w(NDR_G_ERR, NdrErr.Dead);
        }
        ndr_w(NDR_G_GONE, 1);
    }
    return dead;
}

// A worker's error, else NdrErr.Dead when one is gone, else Ok.
@total fn ndr_fail() -> NdrErr {
    let e = NdrErr(ndr_r(NDR_G_ERR));
    if e != NdrErr.Ok {
        return e;
    }
    if ndr_dead() == 1 {
        let e2 = NdrErr(ndr_r(NDR_G_ERR));
        if e2 != NdrErr.Ok {
            return e2;
        }
        return NdrErr.Dead;
    }
    return NdrErr.Ok;
}

// Around the forks: this process's large private mappings left out of the
// workers but the one at src (store/fork_skip.tl's list, the arena's among
// them; a worker reads only its own image, the shared pages, its own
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
    // mpt_mem's scratch stack (store/mpt.tl mpt_scr) forks with the workers
    if on == 1 && mpt_scr != 0 {
        os_madv(mpt_scr, MPT_SCRATCH, 11);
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

// Forks the workers (see the top of the file).
@halts("forks the workers, whose lives end in exit") fn ndr_start(src: u64, n: u64) -> NdrErr {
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
    let nw = ndr_wclamp(ndr_nw);
    ndr_nw = nw;
    // the global page and every region's control words and entries (a
    // smaller set's readers never see a larger earlier one's), the rings'
    // kind bytes of the workers to start
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, 0, NDR_G), NDR_G);
    let w = 0;
    while w < NDR_WMAX fuel 16 {
        let wo = NDR_G + NDR_WB * (w & 15);
        pf_zero(mpt_sl(ndr_sh0, NDR_SHB, wo, NDR_KND), NDR_KND);
        if w < nw {
            pf_zero(mpt_sl(ndr_sh0, NDR_SHB, wo + NDR_KND, NDR_RN), NDR_RN);
        }
        ndr_h[w & 15] = 0;
        ndr_tc[w & 15] = 0;
        ndr_woke[w & 15] = 0;
        w = w + 1;
    }
    let x = 0;
    while x < 16 fuel 16 {
        ndr_wmap[x & 15] = ((x & 15) * nw) >> 4;
        x = x + 1;
    }
    ndr_next = 0;
    ndr_pfull = 0;
    ndr_w(NDR_G_W, nw);
    let me = r3s_getpid();
    ndr_ppid = me;
    // mpt_mem's scratch stack (store/mpt.tl mpt_alloc) made here, before
    // the forks, so no worker allocates from the arena, which the forks
    // leave out (ndr_skip keeps the stack)
    mpt_init();
    ndr_scan(src);
    ndr_skip(1);
    let e = NdrErr.Ok;
    w = 0;
    while w < nw && w < NDR_WMAX fuel 16 {
        let pid = r3s_fork();
        if pid == 0 {
            ndr_wmain(me, n, w);
            return NdrErr.Fork;
        }
        if pid > 18446744073709547520 {
            e = NdrErr.Fork;
            break;
        }
        ndr_ww(w, NDR_C_PID, pid);
        w = w + 1;
    }
    ndr_skip(0);
    if e != NdrErr.Ok {
        // the ones forked killed and reaped
        let k = 0;
        while k < w && k < NDR_WMAX fuel 16 {
            let pid = ndr_wr(k, NDR_C_PID);
            r3s_kill(pid, 9);
            r3s_reap(pid, 0);
            k = k + 1;
        }
        ndr_w(NDR_G_W, 0);
        return e;
    }
    if ndr_tok == 0 || ndr_run == NdrRun.Started {
        return NdrErr.Init;
    }
    pf_w64(ndr_tok, 4096, 0, 1);
    ndr_run = NdrRun.Started;
    return NdrErr.Ok;
}

// The producer: room for one record in worker w's ring, waiting for it
// while the ring is full. 0, or a worker's error.
@total fn ndr_room(w: u64) -> NdrErr {
    if wsub(ndr_h[w & 15], ndr_tc[w & 15]) < NDR_RN {
        return NdrErr.Ok;
    }
    return ndr_room_wait(w);
}

// The ring full: the producer waits for its worker's tail.
@event("ring full: waits for an NDB root worker")
@total fn ndr_room_wait(w: u64) -> NdrErr {
    let wi = w & 15;
    let spins = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        ndr_tc[wi] = ndr_wr(wi, NDR_C_TAIL);
        if wsub(ndr_h[wi], ndr_tc[wi]) < NDR_RN {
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
            ndr_ww(wi, NDR_C_PWAIT, 1);
            xo_fence();
            let t = ndr_wr(wi, NDR_C_TAIL);
            if wsub(ndr_h[wi], t) >= NDR_RN {
                ndr_pfull = wadd(ndr_pfull, 1);
                ndr_waitw(wi, NDR_C_TAIL, t, NDR_BS);
            }
            ndr_ww(wi, NDR_C_PWAIT, 0);
        }
    }
    return NdrErr.Dead;
}

// Record h's 64 bytes' offset in its worker's region.
@total fn ndr_slot(h: u64) -> u64 {
    return NDR_RING + 64 * (h & (NDR_RN - 1));
}

// The producer: the record at worker w's head published, and the worker
// woken when it announced a sleep: once per announcement, without a fence,
// for a write (one missed in flight sleeps until the next publish or
// NDR_BS); after a fence, whatever it last woke, for a close (none waits
// on the backstop).
@total fn ndr_pub(w: u64, k: NdrRec, fence: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let wi = w & 15;
    let h = ndr_h[wi];
    store8(ndr_wa(wi, NDR_KND + (h & (NDR_RN - 1)), 1), k & 255);
    ndr_h[wi] = wadd(h, 1);
    ndr_ww(wi, NDR_C_HEAD, ndr_h[wi]);
    if fence == 1 {
        xo_fence();
    }
    let a = ndr_wr(wi, NDR_C_SLEEP);
    if a != 0 && (a != ndr_woke[wi] || fence == 1) {
        ndr_woke[wi] = a;
        ndr_wake(wi, NDR_C_HEAD);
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
    return NdrErr(ndr_r(NDR_G_ERR));
}

@span(hs32, 32, val32, 32) fn ndr_put(hs32: u64, val32: u64) -> NdrErr {
    if ndr_sh0 == 0 {
        return NdrErr.Init;
    }
    let e = ndr_pre();
    if e != NdrErr.Ok {
        return e;
    }
    let w = ndr_wmap[(load8(hs32) >> 4) & 15];
    let e2 = ndr_room(w);
    if e2 != NdrErr.Ok {
        return e2;
    }
    let d = ndr_wa(w, ndr_slot(ndr_h[w & 15]), 64);
    store64(d, load64(hs32));
    store64(d + 8, load64(hs32 + 8));
    store64(d + 16, load64(hs32 + 16));
    store64(d + 24, load64(hs32 + 24));
    store64(d + 32, load64(val32));
    store64(d + 40, load64(val32 + 8));
    store64(d + 48, load64(val32 + 16));
    store64(d + 56, load64(val32 + 24));
    ndr_pub(w, NdrRec.Put, 0);
    return NdrErr.Ok;
}

fn ndr_wipe() -> NdrErr {
    let e = ndr_pre();
    if e != NdrErr.Ok {
        return e;
    }
    return ndr_wipe_all();
}

// The wipe sent to every worker (rare: the owner's storage cleared).
@event("a wipe of the trie: sent to every NDB root worker")
fn ndr_wipe_all() -> NdrErr {
    let nw = ndr_nstarted();
    let w = 0;
    while w < nw fuel 16 {
        let e2 = ndr_room(w);
        if e2 != NdrErr.Ok {
            return e2;
        }
        ndr_pub(w, NdrRec.Wipe, 0);
        w = w + 1;
    }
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
    let nw = ndr_nstarted();
    let w = 0;
    while w < nw fuel 16 {
        let e2 = ndr_room(w);
        if e2 != NdrErr.Ok {
            return e2;
        }
        ndr_ww(w, ndr_slot(ndr_h[w & 15]), bn);
        ndr_pub(w, NdrRec.Close, 1);
        w = w + 1;
    }
    ndr_next = wadd(bn, 2);
    return NdrErr.Ok;
}

// Records published and not yet applied, over the workers.
@total fn ndr_backlog() -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let nw = ndr_nstarted();
    let s = 0;
    let w = 0;
    while w < nw fuel 16 {
        s = wadd(s, wsub(ndr_wr(w, NDR_C_HEAD), ndr_wr(w, NDR_C_TAIL)));
        w = w + 1;
    }
    return s;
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
        return ndr_nstarted();
    }
    if k > NdrStat.Pool {
        return 0;
    }
    if k == NdrStat.Closes {
        return ndr_wr(0, NDR_C_STAT + 8 * k);
    }
    let nw = ndr_nstarted();
    let s = 0;
    let w = 0;
    while w < nw fuel 16 {
        let v = ndr_wr(w, NDR_C_STAT + 8 * k);
        if k == NdrStat.BaseMs {
            if v > s {
                s = v;
            }
        } else {
            s = wadd(s, v);
        }
        w = w + 1;
    }
    return s;
}

// ---- the readers ----

// Worker w's entry at eo copied: its nibbles' reference and single root
// into ndr_cr; its mask.
fn ndr_take(w: u64, eo: u64) -> u64 {
    if eo > NDR_BRES {
        return 0;
    }
    let m = ndr_wr(w, eo + 8) & 0xFFFF;
    let x = 0;
    while x < 16 fuel 16 {
        if ((m >> x) & 1) == 1 {
            rlp_copy_from(bufaddr(ndr_cr), 1024, 64 * x, ndr_wa(w, eo + 64 + 64 * x, 64), 64, 0, 64);
        }
        x = x + 1;
    }
    return m;
}

@total fn ndr_cb_set(i: u64, v: u64) -> u64 {
    if i < 640 {
        ndr_cb[i] = v & 255;
    }
    return 0;
}

// The root of the nibbles in mask m (their copies in ndr_cr) into out32:
// none the empty trie's, one its single root, more the 17-item branch's.
@span(out32, 32) fn ndr_comb(m: u64, out32: u64) -> u64 {
    let cnt = 0;
    let one = 0;
    let x = 0;
    while x < 16 fuel 16 {
        if ((m >> x) & 1) == 1 {
            cnt = cnt + 1;
            one = x;
        }
        x = x + 1;
    }
    let cb = bufaddr(ndr_cb);
    if cnt == 0 {
        ndr_cb_set(0, 0x80);
        st_keccak256(cb, 1, out32);
        return 0;
    }
    if cnt == 1 {
        rlp_copy_from(out32, 32, 0, bufaddr(ndr_cr), 1024, 64 * (one & 15) + 32, 32);
        return 0;
    }
    let p = 3;
    x = 0;
    while x < 16 fuel 16 {
        if ((m >> x) & 1) == 1 {
            ndr_cb_set(p, 0xa0);
            rlp_copy_from(cb, 640, p + 1, bufaddr(ndr_cr), 1024, 64 * x, 32);
            p = p + 33;
        } else {
            ndr_cb_set(p, 0x80);
            p = p + 1;
        }
        x = x + 1;
    }
    ndr_cb_set(p, 0x80);
    p = p + 1;
    if p < 3 || p > 600 {
        return 1;
    }
    let pl = p - 3;
    let h = rlp_hlen(pl);
    if h > 3 {
        return 1;
    }
    let eo = 3 - h;
    let tl = wadd(h, pl);
    if tl > 600 {
        return 1;
    }
    rlp_put_hdr_s(cb, 640, eo, 0xc0, pl);
    st_keccak256(mpt_sl(cb, 640, eo, tl), tl, out32);
    return 0;
}

// A wait on worker w's sequence word, which read s: a poll while spins is
// under NDR_SPIN, then a futex sleep (at most NDR_BS). The new spin count.
@total fn ndr_nap(w: u64, s: u64, spins: u64) -> u64 {
    if spins < NDR_SPIN {
        xo_pause();
        return wadd(spins, 1);
    }
    ndr_waitw(w, NDR_C_SEQ, s, NDR_BS);
    return spins;
}

// The root of the entries at eo tagged tag into out32: waits for every
// worker's, then combines (see the top of the file).
@span(out32, 32) fn ndr_get(eo: u64, tag: u64, out32: u64) -> NdrErr {
    if ndr_sh0 == 0 || eo > NDR_BRES {
        return NdrErr.Init;
    }
    let nw = ndr_nstarted();
    if nw == 0 {
        return NdrErr.Init;
    }
    let spins = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        // the first worker whose entry is not posted yet, and its
        // sequence word read before its tag
        let miss = NDR_WMAX;
        let ms = 0;
        let w = 0;
        while w < nw fuel 16 {
            let s = ndr_wr(w, NDR_C_SEQ);
            let t = ndr_wr(w, eo);
            if t != tag {
                if t != 0 && t > tag {
                    return NdrErr.Old;
                }
                if miss == NDR_WMAX {
                    miss = w;
                    ms = s;
                }
            }
            w = w + 1;
        }
        if miss == NDR_WMAX {
            let m = 0;
            w = 0;
            while w < nw fuel 16 {
                m = m | ndr_take(w, eo);
                w = w + 1;
            }
            // each tag again: unchanged while it was copied
            let same = 1;
            w = 0;
            while w < nw fuel 16 {
                if ndr_wr(w, eo) != tag {
                    same = 0;
                }
                w = w + 1;
            }
            if same == 1 {
                ndr_comb(m, out32);
                return NdrErr.Ok;
            }
        } else {
            let e = ndr_fail();
            if e != NdrErr.Ok {
                // unless it was posted before the worker failed
                if ndr_wr(miss, eo) != tag {
                    return e;
                }
            } else {
                spins = ndr_nap(miss, ms, spins);
            }
        }
    }
    return NdrErr.Dead;
}

// Root bn into out32 (see the top of the file).
@span(out32, 32) fn ndr_root(bn: u64, out32: u64) -> NdrErr {
    return ndr_get(NDR_RES + NDR_EB * (bn & 63), wadd(bn, 1), out32);
}

@span(out32, 32) fn ndr_base_root(out32: u64) -> NdrErr {
    return ndr_get(NDR_BRES, 1, out32);
}

// The producer: the workers told to exit (killed when they cannot take
// the record, or one is gone or failed), and reaped. 0, or NdrErr.Prod.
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
    let nw = ndr_nstarted();
    let kill = 0;
    if ndr_r(NDR_G_GONE) != 0 || ndr_r(NDR_G_ERR) != 0 {
        kill = 1;
    }
    let w = 0;
    while w < nw fuel 16 {
        let pid = ndr_wr(w, NDR_C_PID);
        if kill == 0 && ndr_wr(w, NDR_C_GONE) == 0 && ndr_room(w) == NdrErr.Ok {
            ndr_pub(w, NdrRec.Stop, 1);
        } else {
            r3s_kill(pid, 9);
        }
        w = w + 1;
    }
    w = 0;
    while w < nw fuel 16 {
        r3s_reap(ndr_wr(w, NDR_C_PID), 0);
        ndr_ww(w, NDR_C_GONE, 1);
        w = w + 1;
    }
    ndr_w(NDR_G_GONE, 1);
    pf_w64(ndr_tok, 4096, 0, 0);
    ndr_run = NdrRun.Off;
    return NdrErr.Ok;
}

// ---- the workers ----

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

// 1 when the subtrie at n holds a leaf at key ndr_nib (a walk of mpt_mem's
// nodes from depth 1: a leaf's or an extension's path compared, a
// branch's child by nibble).
fn ndr_has(n0: u64) -> u64 {
    let n = n0;
    let d = 1;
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

// One write: the key's nibbles in ndr_nib, its 32-byte value at v, into
// the subtrie of its first nibble (the 63 nibbles after it).
@span(v, 32) fn ndr_apply(v: u64) -> u64 {
    let w = rlp_put_uint_be_s(bufaddr(ndr_vb), 64, 0, v, 32);
    if w > 33 || (w == 1 && ndr_vb[0] == 0x80) {
        w = 0;
    }
    let x = ndr_nib[0] & 15;
    let r = ndr_rn[x];
    let had = ndr_has(r);
    let kp = bufaddr(ndr_nib);
    if w == 0 {
        r = mm_del(r, kp, 64, 1);
    } else {
        r = mm_ins(r, kp, 64, 1, bufaddr(ndr_vb), w);
    }
    ndr_rn[x] = r;
    if w == 0 && had == 1 {
        ndr_st[NdrStat.Leaves] = wsub(ndr_st[NdrStat.Leaves], 1);
    }
    if w != 0 && had == 0 {
        ndr_st[NdrStat.Leaves] = wadd(ndr_st[NdrStat.Leaves], 1);
    }
    return 0;
}

// Every dirty path of this worker's subtries hashed (one batched flush).
fn ndr_hash() -> u64 {
    mm_flush_begin();
    let x = 0;
    while x < 16 fuel 16 {
        if ndr_wmap[x] == ndr_me && ndr_rn[x] != 0 {
            mm_flush_add(ndr_rn[x]);
        }
        x = x + 1;
    }
    mm_flush_run();
    return 0;
}

@total fn ndr_enc_set(i: u64, v: u64) -> u64 {
    if i < 256 {
        ndr_enc[i] = v & 255;
    }
    return 0;
}

// The single root of nibble x's subtrie at n (flushed; its hash at ref32)
// into out32: the full trie's root were x the only non-empty nibble. 0, or
// 1 for a node no 63-nibble trie holds.
@span(ref32, 32, out32, 32) fn ndr_single(x: u64, n: u64, ref32: u64, out32: u64) -> u64 {
    let s = mm_at(n, MM_NB);
    let t = MmKind(load64(s));
    let e = bufaddr(ndr_enc);
    let p = 3;
    if t == MmKind.Branch {
        // an extension of the one nibble over the branch's reference
        ndr_enc_set(3, 0x10 | (x & 15));
        ndr_enc_set(4, 0xa0);
        rlp_copy_from(e, 256, 5, ref32, 32, 0, 32);
        p = 37;
    } else {
        // the leaf or extension with x put before its path
        let pl = load64(s + 8 * MM_PL);
        if pl > 63 {
            return 1;
        }
        ndr_pn[0] = x & 15;
        rlp_copy_from(bufaddr(ndr_pn), 72, 1, mm_at(load64(s + 8 * MM_PA), pl), pl, 0, pl);
        let leaf = 0;
        if t == MmKind.Leaf {
            leaf = 1;
        }
        p = p + mm_hp(e, 256, p, bufaddr(ndr_pn), pl + 1, leaf);
        if t == MmKind.Leaf {
            let vl = load64(s + 8 * MM_VL);
            if vl > 64 {
                return 1;
            }
            p = wadd(p, rlp_put_bytes_s(e, 256, p, mm_at(load64(s + 8 * MM_VA), vl), vl));
        } else {
            let cs = mm_at(load64(s + 8 * MM_XC), MM_NB);
            let rl = load64(cs + 8 * MM_RL);
            if rl > 33 || p > 200 {
                return 1;
            }
            rlp_copy_from(e, 256, p, cs, MM_NB, 8 * MM_REF, rl);
            p = p + rl;
        }
    }
    if p > 250 || p < 3 {
        return 1;
    }
    let pl2 = p - 3;
    let h = rlp_hlen(pl2);
    if h > 3 {
        return 1;
    }
    let eo = 3 - h;
    let tl = wadd(h, pl2);
    if tl > 250 {
        return 1;
    }
    rlp_put_hdr_s(e, 256, eo, 0xc0, pl2);
    st_keccak256(mpt_sl(e, 256, eo, tl), tl, out32);
    return 0;
}

// This worker's entry at eo (hashed): tag 0, then each owned non-empty
// nibble's reference and single root (a bit off in both with can 1), its
// mask, then tag.
fn ndr_wpost(eo: u64, tag: u64, can: u64) -> u64 {
    if ndr_sh0 == 0 || eo > NDR_BRES {
        return 0;
    }
    let me = ndr_me;
    ndr_ww(me, eo, 0);
    let m = 0;
    let x = 0;
    while x < 16 fuel 16 {
        let n = ndr_rn[x];
        if ndr_wmap[x] == me && n != 0 {
            mm_root_of(n, bufaddr(ndr_rt));
            ndr_single(x, n, bufaddr(ndr_rt), bufaddr(ndr_sg));
            if can == 1 {
                ndr_rt[31] = ndr_rt[31] ^ 1;
                ndr_sg[31] = ndr_sg[31] ^ 1;
            }
            let d = ndr_wa(me, eo + 64 + 64 * x, 64);
            rlp_copy_from(d, 64, 0, bufaddr(ndr_rt), 32, 0, 32);
            rlp_copy_from(d, 64, 32, bufaddr(ndr_sg), 32, 0, 32);
            m = m | (1 << x);
        }
        x = x + 1;
    }
    ndr_ww(me, eo + 8, m);
    ndr_ww(me, eo, tag);
    return 0;
}

// The worker's counters into its control words.
@total fn ndr_wstat() -> u64 {
    ndr_st[NdrStat.Cpu] = r3s_cpu();
    ndr_st[NdrStat.Pool] = wsub(mm_pp, mm_pool);
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_ww(ndr_me, NDR_C_STAT + 8 * k, ndr_st[k]);
        k = k + 1;
    }
    return 0;
}

// The worker's tail stored, and the producer woken when it sleeps on it.
@total fn ndr_tail() -> u64 {
    ndr_ww(ndr_me, NDR_C_TAIL, ndr_wt);
    xo_fence();
    if ndr_wr(ndr_me, NDR_C_PWAIT) != 0 {
        ndr_wake(ndr_me, NDR_C_TAIL);
    }
    return 0;
}

// An entry posted: the worker's sequence word moved and its readers woken.
@total fn ndr_posted() -> u64 {
    ndr_ww(ndr_me, NDR_C_SEQ, wadd(ndr_wr(ndr_me, NDR_C_SEQ), 1));
    ndr_wake(ndr_me, NDR_C_SEQ);
    return 0;
}

// The worker's end: its error posted, readers and the producer woken
// (ndr_wmain exits after it).
fn ndr_wend(code: u64) -> u64 {
    if code != 0 && ndr_r(NDR_G_ERR) == 0 {
        ndr_w(NDR_G_ERR, code);
    }
    ndr_wstat();
    ndr_ww(ndr_me, NDR_C_GONE, 1);
    ndr_w(NDR_G_GONE, 1);
    ndr_posted();
    ndr_wake(ndr_me, NDR_C_TAIL);
    return 0;
}

// A hash-ahead pass: the dirty paths hashed, the roots discarded.
fn ndr_ahead() -> u64 {
    let t0 = r3s_now();
    ndr_hash();
    ndr_st[NdrStat.Ahead] = wadd(ndr_st[NdrStat.Ahead], wsub(r3s_now(), t0));
    ndr_since = 0;
    return 0;
}

// Close bn: hashed and posted at entry bn % 64.
fn ndr_wclose(bn: u64) -> u64 {
    let t0 = r3s_now();
    ndr_hash();
    ndr_since = 0;
    ndr_st[NdrStat.Closes] = wadd(ndr_st[NdrStat.Closes], 1);
    let can = 0;
    if ndr_can == 1 && ndr_st[NdrStat.Closes] % 7 == 0 {
        can = 1;
    }
    ndr_wpost(NDR_RES + NDR_EB * (bn & 63), wadd(bn, 1), can);
    ndr_st[NdrStat.HClose] = wadd(ndr_st[NdrStat.HClose], wsub(r3s_now(), t0));
    ndr_wstat();
    ndr_posted();
    return 0;
}

// The base: this worker's nibbles' pairs of the seam's n inserted, its
// entry posted.
fn ndr_base(n: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 0;
    }
    let t0 = r3s_now();
    let i = 0;
    while i < n fuel 18446744073709551615 {
        if ndb_base_at(i, bufaddr(ndr_bk), bufaddr(ndr_bv)) == 1 && ndr_wmap[(ndr_bk[0] >> 4) & 15] == ndr_me {
            ndr_nibs(bufaddr(ndr_bk));
            ndr_apply(bufaddr(ndr_bv));
        }
        i = i + 1;
    }
    ndr_hash();
    ndr_wpost(NDR_BRES, 1, 0);
    ndr_st[NdrStat.BaseMs] = wsub(r3s_now(), t0) / 1000000;
    ndr_wstat();
    ndr_posted();
    return 0;
}

// A worker with nothing to apply sleeps on its head word until a publish
// wakes it (ndr_pub; at most NDR_BS): its announcement first, a fence,
// then the head read again.
@total fn ndr_sleep() -> u64 {
    ndr_wann = wadd(ndr_wann, 1);
    if ndr_wann == 0 {
        ndr_wann = 1;
    }
    ndr_ww(ndr_me, NDR_C_SLEEP, ndr_wann);
    xo_fence();
    let h = ndr_wr(ndr_me, NDR_C_HEAD);
    if h == ndr_wt {
        ndr_waitw(ndr_me, NDR_C_HEAD, h, NDR_BS);
    }
    ndr_ww(ndr_me, NDR_C_SLEEP, 0);
    return 0;
}

// The records [ndr_wt, h) applied (at most NDR_RN): 0, 1 at a STOP, 2 a
// record out of order or of no kind (ndr_derr says which), 3 unmapped.
var ndr_derr: NdrErr;
fn ndr_drain(h: u64) -> u64 {
    if ndr_sh0 == 0 {
        return 3;
    }
    let me = ndr_me;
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
        let ki = NdrRec(load8(ndr_wa(me, NDR_KND + (t & (NDR_RN - 1)), 1)));
        let o = ndr_slot(t);
        ndr_wt = wadd(t, 1);
        ndr_st[NdrStat.Recs] = wadd(ndr_st[NdrStat.Recs], 1);
        if ki == NdrRec.Put {
            ndr_nibs(ndr_wa(me, o, 32));
            ndr_apply(ndr_wa(me, o + 32, 32));
            ndr_since = wadd(ndr_since, 1);
            if ndr_flush != 0 && ndr_since >= ndr_flush {
                ndr_ahead();
            }
            if (ndr_wt & (NDR_TAILN - 1)) == 0 {
                ndr_tail();
            }
        } else if ki == NdrRec.Close {
            let bn = ndr_wr(me, o);
            if ndr_wexp != 0 && wadd(bn, 1) != ndr_wexp {
                ndr_derr = NdrErr.Order;
                return 2;
            }
            ndr_wexp = wadd(bn, 2);
            ndr_tail();
            ndr_wclose(bn);
        } else if ki == NdrRec.Wipe {
            mm_reset();
            let x = 0;
            while x < 16 fuel 16 {
                ndr_rn[x] = 0;
                x = x + 1;
            }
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

// A forked worker's life (worker me of ndr_nw): it exits (once, at its
// end) at a STOP or an error, and dies with its parent; it returns only
// for ppid 0, which no fork passes.
@halts("a forked worker: dies with its parent, exits at STOP or an error") fn ndr_wmain(ppid: u64, n: u64, me: u64) -> u64 {
    if ppid == 0 {
        return 1;
    }
    r3s_pdeath(ppid);
    mm_init();
    ndr_me = me & 15;
    ndr_wt = 0;
    ndr_wann = 0;
    ndr_wexp = 0;
    ndr_since = 0;
    let k = 0;
    while k < NDR_S_N fuel 9 {
        ndr_st[k] = 0;
        k = k + 1;
    }
    let x = 0;
    while x < 16 fuel 16 {
        ndr_rn[x] = 0;
        x = x + 1;
    }
    ndr_base(n);
    let idle = 0;
    let it = 0;
    let code = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let h = ndr_wr(ndr_me, NDR_C_HEAD);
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
