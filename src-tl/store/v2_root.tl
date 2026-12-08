// v2_root.tl: datadir v2's state roots, batched and in parallel
// (docs/DISK_NODE.md 4, milestone M3), prefix v2r_. store/v2.tl's
// v2_root_pending calls v2r_roots once the staged accounts are prepared:
// every storage root, then the account trie.
//
// A root is a list of jobs, one per dirty bucket of a trie with D >= 1
// (kind 0: the bucket's summary) and one per owner rebuilt whole (kind 1:
// a trie with D = 0, a new owner, a wiped one; its root and leaf count).
// A job carries everything its rebuild reads besides the pages: the
// staged leaves of its key range (store/v2.tl's v2_slots_lr and
// v2_accts_lr, copied) over the delta layers' leaves of that range
// (store/v2_delta.tl, finalized blocks not merged yet: v2r_overlay), and
// the ids and checksums of the pages that hold its stored leaves, looked
// up in the page index here (none when a layer wiped the owner). Whoever runs it
// reads those pages (checked against the checksums), merges, and builds
// the subtrie from the leaves: a chunk of jobs at a time, every leaf node
// of the chunk hashed in one keccak256_many call, then the branches level
// by level, deepest first (one call per level, and one for the
// extensions above that level's branches). The result is the summary
// store/v2.tl's v2_build makes (same bytes; a LEAF's value beside it) or
// the root v2_whole_root makes; v2.tl's v2_build stays the reference, and
// runs for a job of more than V2R_CH leaves (v2r_config's cap in tests).
//
// Parallel: R root workers (v2r_config; the node's TL_V2_ROOTW). Job j
// belongs to worker (b * R) >> 8, b the first byte of its key range
// (keccak(slot) of a bucket, keccak(addr) of a whole owner): a static
// partition, since tl0 has no compare-and-swap for work stealing, and by
// key rather than by owner because one block's writes sit in a few
// owners (txgen's four tokens and the nonce ring). Worker 0 is the
// calling process; workers 1..R-1 are forked once (persistent) and wait
// on a socketpair (SOCK_SEQPACKET, sent with MSG_NOSIGNAL: a dead worker
// is an EPIPE or an end of stream, never a SIGPIPE). The jobs, leaves, page refs and results are MAP_SHARED
// regions mapped before the fork, so a worker reads the round the parent
// wrote and writes its jobs' results where the parent reads them; it
// reads pages with its own pread on the inherited datadir fd. The parent
// then applies the results in job order (v2_lv_put, a fresh value slot
// for a LEAF), fixes the summaries above each trie's dirty buckets
// (v2_fix) and takes the storage roots into the staged accounts, as
// v2_trie_update and v2_owner_root do; then the account trie the same
// way. A worker reads only committed pages: no commit runs while a round
// is out (v2_root_pending returns only after the collect), and a page a
// commit frees is reused only by a later commit.
//
// Fresh mode (v2r_config's second argument, for simdisk, whose image a
// worker forked earlier would not see): the workers are forked for each
// round and reaped after it. A process other than the one that started
// the workers (a forked speculative build) roots in-line over private
// copies of the regions. A worker that dies (a corrupt page under
// failstop exits 94) is lost: the parent runs its share itself and meets
// the same page. A worker in soft mode reports v2_bad in its answer.
// v2r_use_ref(1) roots with v2.tl's serial v2_trie_update and
// v2_owner_root instead (the reference for the tests).
//
// The raw syscalls are the @trusted leaves below (rows in
// ARCHITECTURE.md's trusted table).

use std::bytes;

@deterministic;

const V2R_WMAX = 16;
const V2R_JE = 128;               // job: kind @0 | x @8 | d @16 | b @24 | lf @32 | ln @40 | rf @48 | rn @56 | w @64 | wiped @72 | owner 32 @96
const V2R_JCAP = 4456448;         // V2_SSCAP + V2_SACAP
const V2R_JB = 570425344;         // V2R_JCAP * V2R_JE
const V2R_LB = 855638016;         // V2R_JCAP * V2_LR: staged leaves
const V2R_RCAP = 16777216;        // page refs: pid u32 | cs u32
const V2R_RB = 134217728;
const V2R_OE = 320;               // result: n @8 | root 32 @16 | summary 80 @48 | value 160 @128
const V2R_OB = 1426063360;        // V2R_JCAP * V2R_OE
const V2R_HB = 4096;              // header: jobs @0 | np @8 | gen @16 | canary @24 | soft @32 | flags @40 | cap @48
const V2R_CH = 65536;             // leaves of one chunk (merged)
const V2R_BE = 240;               // branch: lcp @0 | p @8 | first leaf @16 | top @24 | 16 children @32 | hash 32 @160 | ref len @192 | ref 33 @200
const V2R_BB = 15728640;          // V2R_CH * V2R_BE
const V2R_RE = 48;                // a leaf's reference: len @0 | ref 33 @8
const V2R_REB = 3145728;          // V2R_CH * V2R_RE
const V2R_MB = 41943040;          // messages to hash: 640 bytes per entry
const V2R_MB256 = 41942784;       // V2R_MB - 256: room for a leaf node
const V2R_MB640 = 41942400;       // V2R_MB - 640: room for a branch
const V2R_KB = 524288;            // V2R_CH words: keccak256_many's arrays
const V2R_GCAP = 262144;          // owner groups (V2_SACAP)
const V2R_GE = 48;                // group: ai @0 | t @8 | wiped @16 | j0 @24 | j1 @32
const V2R_GB = 12582912;
const V2R_CJE = 32;               // chunk job: job @0 | base @8 | nb @16 | top @24
const V2R_CJB = 2097152;          // V2R_CH * V2R_CJE
const V2R_FXE = 64;               // a queued fix: t @0 | k @8 | p @16 | cnt @24 | hash 32 @32
const V2R_FXB = 4194304;          // V2R_CH * V2R_FXE
const V2R_LVB = 2048;             // branches by level: 65 counts, then ids
const V2R_LVSZ = 264192;          // V2R_LVB + 4 * V2R_CH
const V2R_NONE = 18446744073709551615;
const V2R_HALT = 89;
const V2R_ENVB = 131072;

// The root is set up.
machine V2rReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var v2r_ready: V2rReady;
var v2r_ref: u64;                 // 1: v2.tl's serial roots
var v2r_cap: u64;                 // leaves per chunk (0: V2R_CH)
var v2r_r: u64;                   // root workers (1: all in this process)
var v2r_fresh: u64;               // 1: fork the workers for each round
var v2r_live: u64;                // workers 1..v2r_live - 1 are running
var v2r_owner: u64;               // the pid that started them
// This process's side of the root workers: the process that starts them,
// or a worker (v2r_serve, entered once per worker with whatever its parent
// held).
machine V2rSide {
    Owner, Worker;
    Owner -> Worker;
    Worker -> Worker;
}
var v2r_inw: V2rSide;
var v2r_gen: u64;
var v2r_lost: u64;                // workers that did not answer
var v2r_rounds: u64;
var v2r_jobs: u64;
var v2r_forks: u64;
var v2r_kill: u64;                // tests: worker 1 dies at its v2r_kill-th round
var v2r_served: u64;
// This process's time (ns) in its shares (v2r_part), in their builds
// (v2r_flush), in keccak256_many (and the messages it hashed), and
// applying results (v2r_roots: the parent's serial tail).
var v2r_tg: u64;
var v2r_tb: u64;
var v2r_ta: u64;
var v2r_th: u64;
var v2r_nh: u64;
var v2r_tpl: u64;                 // planning the storage round (ns)
var v2r_trt: u64;                 // all of v2r_roots (ns)
var v2r_fx: u64;                  // queued fixes: t | k | p | cnt | hash 32
@range(65537) var v2r_nfx: u64;
var v2r_tsb: [u8; 16];
var v2r_pid: [u64; 16];
var v2r_ch: [u64; 32];            // worker w's socketpair: the parent's end @2w, its own @2w + 1
var v2r_msg: [u8; 64];
var v2r_ms: [u8; 16];

// The regions of the round: private (v2r_p*) or shared (v2r_s*).
var v2r_j: u64;
var v2r_l: u64;
var v2r_rf: u64;
var v2r_o: u64;
var v2r_h: u64;
var v2r_pj: u64;
var v2r_pl: u64;
var v2r_prf: u64;
var v2r_po: u64;
var v2r_ph: u64;
var v2r_sj: u64;
var v2r_sl: u64;
var v2r_srf: u64;
var v2r_so: u64;
var v2r_sh: u64;
@range(4456449) var v2r_nj: u64;
@range(4456449) var v2r_nl: u64;
@range(16777217) var v2r_nr: u64;

// The parent's owner groups.
var v2r_g: u64;
@range(262145) var v2r_ng: u64;

// The builder's scratch (per process).
// The root's buffers are set up.
machine V2rBReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var v2r_bready: V2rBReady;
var v2r_br: u64;
@range(65537) var v2r_nbr: u64;
var v2r_lref: u64;
var v2r_mg: u64;
@range(41943041) var v2r_nm: u64;
var v2r_ks: u64;
var v2r_kl: u64;
var v2r_kd: u64;
@range(65537) var v2r_nk: u64;
var v2r_cj: u64;
@range(65537) var v2r_ncj: u64;
var v2r_lv: u64;
var v2r_pay: [u8; 640];
var v2r_enc: [u8; 640];
var v2r_envpath: [u8; 32] = "/proc/self/environ";
var v2r_envb: [u8; 131072];
var v2r_key: [u8; 16] = "TL_V2_ROOTW=";
var v2r_key3: [u8; 16] = "TL_V2_RECHECK=";
var v2r_key4: [u8; 16] = "TL_V2_SEAL2=";
var v2r_key5: [u8; 16] = "TL_D3X_LOG=";
var v2r_key6: [u8; 16] = "TL_V2_JOIN=";
var v2r_key7: [u8; 16] = "TL_V2_RDCH=";
var v2r_key8: [u8; 16] = "TL_V2_FADV=";
var v2r_key9: [u8; 16] = "TL_V2M_RDB=";

@halts("halt primitive: stops the process") fn v2r_halt(code: u64) -> ! {
    exit(code);
    return 0;
}

// --- raw leaves ----------------------------------------------------------------

// The root workers' OS seam: fork, shared memory, socketpairs and their
// messages, the environment (TL_V2_* knobs) and the clock (timings only).
world v2_root_os { spawn: v2r_shm, v2r_fork, v2r_fork_raw, v2r_pdeath, v2r_getpid, v2r_reap, v2r_wait, v2r_pair, v2r_close, v2r_wmsg, v2r_rmsg; env: v2r_env_read; clock: v2r_ns; }

@halts("start-up allocation: halts when the mmap fails") @span(return, n) fn v2r_shm(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        exit(V2R_HALT);
    }
    return p;
}

@total fn v2r_fork() -> u64 {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    v2r_ms[0] = 0;
    if slt(pid, 0) == 1 {
        v2r_ms[0] = 1;
        return 0;
    }
    return pid;
}

@total fn v2r_fork_raw() -> u64 {
    return syscall6(57, 0, 0, 0, 0, 0, 0);
}

@halts("a forked child: exits when its parent already died") fn v2r_pdeath(ppid: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    if syscall6(110, 0, 0, 0, 0, 0, 0) != ppid {
        syscall6(231, 0, 0, 0, 0, 0, 0);
    }
    return 0;
}

@total fn v2r_getpid() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

@halts("halt primitive: stops the process") fn v2r_exit(code: u64) -> ! {
    syscall6(231, code, 0, 0, 0, 0, 0);
    return 0;
}

@total fn v2r_reap(pid: u64) -> u64 {
    syscall6(62, pid, 9, 0, 0, 0, 0);
    let it = 0;
    while it < 1024 fuel 1024 {
        let r = syscall6(61, pid, bufaddr(v2r_ms), 0, 0, 0, 0);
        if r != 18446744073709551612 {
            return 0;
        }
        it = it + 1;
    }
    return 0;
}

@total fn v2r_wait(pid: u64) -> u64 {
    let it = 0;
    while it < 1000000 fuel 1000000 {
        it = it + 1;
        let r = syscall6(61, pid, bufaddr(v2r_ms), 0, 0, 0, 0);
        if r == pid {
            let st = load64(bufaddr(v2r_ms)) & 0xFFFFFFFF;
            if (st & 127) != 0 {
                return 255;
            }
            return (st >> 8) & 255;
        }
        if r != 18446744073709551612 {
            return 255;
        }
    }
    return 255;
}

@total fn v2r_pair(w: u64) -> u64 {
    if w >= V2R_WMAX {
        return 1;
    }
    if syscall6(53, 1, 524293, 0, bufaddr(v2r_ms), 0, 0) != 0 {
        return 1;
    }
    let m = bufaddr(v2r_ms);
    v2r_ch[2 * w] = load8(m) | (load8(m + 1) << 8) | (load8(m + 2) << 16) | (load8(m + 3) << 24);
    v2r_ch[2 * w + 1] = load8(m + 4) | (load8(m + 5) << 8) | (load8(m + 6) << 16) | (load8(m + 7) << 24);
    return 0;
}

@total fn v2r_close(fd: u64) -> u64 {
    return syscall6(3, fd, 0, 0, 0, 0, 0);
}

@total fn v2r_wmsg(fd: u64) -> u64 {
    let it = 0;
    while it < 1024 fuel 1024 {
        let r = syscall6(44, fd, bufaddr(v2r_msg), 32, 16384, 0, 0);
        if r != 18446744073709551612 {
            return r;
        }
        it = it + 1;
    }
    return 0;
}

@total fn v2r_rmsg(fd: u64) -> u64 {
    let it = 0;
    while it < 1048576 fuel 1048576 {
        let r = syscall6(0, fd, bufaddr(v2r_msg), 32, 0, 0, 0);
        if r != 18446744073709551612 {
            return r;
        }
        it = it + 1;
    }
    return 0;
}

fn v2r_hash(cnt: u64) -> u64 {
    if cnt > V2R_CH || v2r_ks == 0 || v2r_kl == 0 || v2r_kd == 0 {
        exit(V2R_HALT);
    }
    keccak256_many(cnt, v2r_ks, v2r_kl, v2r_kd);
    return 0;
}

@trusted("raw syscalls: open(/proc/self/environ, O_RDONLY), read into its own V2R_ENVB-byte v2r_envb, close; returns the bytes read") fn v2r_env_read() -> u64 {
    let fd = syscall6(2, bufaddr(v2r_envpath), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let k = 0;
    let t = 0;
    while t < 64 && k < V2R_ENVB fuel 65 {
        let r = syscall6(0, fd, bufaddr(v2r_envb) + k, V2R_ENVB - k, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > V2R_ENVB - k {
            t = 64;
        } else {
            k = k + r;
        }
        t = t + 1;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return k;
}

// Key sel (0 TL_V2_ROOTW=, 2 TL_V2_RECHECK=, 3 TL_V2_SEAL2=, 4 TL_D3X_LOG=,
// 5 TL_V2_JOIN=, 6 TL_V2_RDCH=, 7 TL_V2_FADV=, 8 TL_V2M_RDB=; 1 was
// root-ahead's TL_V2_AHEAD=, deleted) from the environment, in [lo, hi], else def.
fn v2r_envv(sel: u64, def: u64, lo: u64, hi: u64) -> u64 {
    let n = v2r_env_read();
    if n > V2R_ENVB {
        return def;
    }
    let kl = 12;
    if sel == 2 {
        kl = 14;
    } else if sel == 4 || sel == 5 || sel == 6 || sel == 7 || sel == 8 {
        kl = 11;
    }
    let i = 0;
    let prev = 0;
    while i < n && i < V2R_ENVB fuel 131073 {
        if prev == 0 {
            let k = 0;
            let ok = 1;
            while k < kl && ok == 1 fuel 15 {
                let q = i + k;
                let kc = v2r_key[k];
                if sel == 2 {
                    kc = v2r_key3[k];
                } else if sel == 3 {
                    kc = v2r_key4[k];
                } else if sel == 4 {
                    kc = v2r_key5[k];
                } else if sel == 5 {
                    kc = v2r_key6[k];
                } else if sel == 6 {
                    kc = v2r_key7[k];
                } else if sel == 7 {
                    kc = v2r_key8[k];
                } else if sel == 8 {
                    kc = v2r_key9[k];
                }
                if q >= n || q >= V2R_ENVB || v2r_envb[q] != kc {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 {
                let v = 0;
                let got = 0;
                let q2 = i + kl;
                let it = 0;
                while it < 4 fuel 4 {
                    it = it + 1;
                    if q2 >= n || q2 >= V2R_ENVB || v > 1000 {
                        break;
                    }
                    let c = v2r_envb[q2];
                    if c < '0' || c > '9' {
                        break;
                    }
                    v = v * 10 + (c - '0');
                    got = 1;
                    q2 = q2 + 1;
                }
                if got == 1 && v >= lo && v <= hi {
                    return v;
                }
                return def;
            }
        }
        prev = v2r_envb[i];
        i = i + 1;
    }
    return def;
}

@total fn v2r_ns() -> u64 {
    syscall6(228, 1, bufaddr(v2r_tsb), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(v2r_tsb)), 1000000000), load64(bufaddr(v2r_tsb) + 8));
}

// --- regions -------------------------------------------------------------------

@once fn v2r_setup() -> u64 {
    if v2r_ready == V2rReady.Ready {
        return 0;
    }
    v2r_pj = mpt_block(V2R_JB, 1);
    v2r_pl = mpt_block(V2R_LB, 1);
    v2r_prf = mpt_block(V2R_RB, 1);
    v2r_po = mpt_block(V2R_OB, 1);
    v2r_ph = mpt_block(V2R_HB, 1);
    v2r_g = mpt_block(V2R_GB, 1);
    v2r_j = v2r_pj;
    v2r_l = v2r_pl;
    v2r_rf = v2r_prf;
    v2r_o = v2r_po;
    v2r_h = v2r_ph;
    if v2r_r == 0 {
        // without TL_V2_ROOTW one per CPU, 1 to 16 (lib/layout.tl; bloat10gf
        // loads at 8 CPUs: 8 > 4 > 1)
        let d = ly_count(LY_V2ROOT);
        if d > V2R_WMAX {
            d = V2R_WMAX;
        }
        v2r_r = ly_use(LY_V2ROOT, v2r_envv(0, d, 1, V2R_WMAX));
    }
    v2r_ready = V2rReady.Ready;
    return 0;
}

@once fn v2r_bsetup() -> u64 {
    if v2r_bready == V2rBReady.Ready {
        return 0;
    }
    v2r_br = mpt_block(V2R_BB, 1);
    v2r_lref = mpt_block(V2R_REB, 1);
    v2r_mg = mpt_block(V2R_MB, 1);
    v2r_ks = mpt_block(V2R_KB, 1);
    v2r_kl = mpt_block(V2R_KB, 1);
    v2r_kd = mpt_block(V2R_KB, 1);
    v2r_cj = mpt_block(V2R_CJB, 1);
    v2r_lv = mpt_block(V2R_LVSZ, 1);
    v2r_fx = mpt_block(V2R_FXB, 1);
    v2r_bready = V2rBReady.Ready;
    return 0;
}

// R root workers (1..V2R_WMAX; 1: none forked) and fresh (1: fork them for
// each round); workers already running keep running until v2r_stop.
@total fn v2r_config(r: u64, fresh: u64) -> u64 {
    if r >= 1 && r <= V2R_WMAX {
        v2r_r = r;
    }
    v2r_fresh = fresh & 1;
    return 0;
}

// Tests: on 1, v2.tl's serial roots (the reference); cap: leaves per chunk
// (1..V2R_CH; a job past it is built by v2_build).
@total fn v2r_use_ref(on: u64, cap: u64) -> u64 {
    v2r_ref = on & 1;
    if cap >= 1 && cap <= V2R_CH {
        v2r_cap = cap;
    }
    return 0;
}

// Tests: worker 1 exits instead of answering its n-th round (0: never).
@total fn v2r_test_kill(n: u64) -> u64 {
    v2r_kill = n;
    return 0;
}

@total fn v2r_on() -> u64 {
    return 1 - v2r_ref;
}

@total fn v2r_chunk() -> u64 {
    if v2r_cap == 0 || v2r_cap > V2R_CH {
        return V2R_CH;
    }
    return v2r_cap;
}

@total fn v2r_workers() -> u64 {
    if v2r_r == 0 || v2r_r > V2R_WMAX {
        return 1;
    }
    return v2r_r;
}

@span(return, V2R_JE) fn v2r_jp(i: u64) -> u64 {
    if v2r_j == 0 || i >= V2R_JCAP {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_j, V2R_JB, i * V2R_JE, V2R_JE);
}

@span(return, V2_LR) fn v2r_lp(i: u64) -> u64 {
    if v2r_l == 0 || i >= V2R_JCAP {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_l, V2R_LB, i * V2_LR, V2_LR);
}

@span(return, 8) fn v2r_rp8(i: u64) -> u64 {
    if v2r_rf == 0 || i >= V2R_RCAP {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_rf, V2R_RB, i * 8, 8);
}

@span(return, V2R_OE) fn v2r_op(i: u64) -> u64 {
    if v2r_o == 0 || i >= V2R_JCAP {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_o, V2R_OB, i * V2R_OE, V2R_OE);
}

@span(return, V2R_HB) fn v2r_hp() -> u64 {
    if v2r_h == 0 {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_h, V2R_HB, 0, V2R_HB);
}

@span(return, V2R_GE) fn v2r_gp(i: u64) -> u64 {
    if v2r_g == 0 || i >= V2R_GCAP {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_g, V2R_GB, i * V2R_GE, V2R_GE);
}

@span(return, V2R_BE) fn v2r_bp(i: u64) -> u64 {
    if v2r_br == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_br, V2R_BB, i * V2R_BE, V2R_BE);
}

@span(return, V2R_RE) fn v2r_lrf(i: u64) -> u64 {
    if v2r_lref == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_lref, V2R_REB, i * V2R_RE, V2R_RE);
}

@span(return, V2R_CJE) fn v2r_cjp(i: u64) -> u64 {
    if v2r_cj == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_cj, V2R_CJB, i * V2R_CJE, V2R_CJE);
}

// Branches by level: the count (then the next free place) of level l <= 64
// at 8 l, and branch ids (u32) from V2R_LVB.
fn v2r_lvc(l: u64) -> u64 {
    if v2r_lv == 0 || l > 64 {
        exit(V2R_HALT);
    }
    return load64(mpt_sl(v2r_lv, V2R_LVSZ, 8 * l, 8));
}

fn v2r_lvcw(l: u64, v: u64) -> u64 {
    if v2r_lv == 0 || l > 64 {
        exit(V2R_HALT);
    }
    store64(mpt_sl(v2r_lv, V2R_LVSZ, 8 * l, 8), v);
    return 0;
}

fn v2r_lvi(i: u64) -> u64 {
    if v2r_lv == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return pf_r32(v2r_lv, V2R_LVSZ, V2R_LVB + 4 * i);
}

fn v2r_lviw(i: u64, v: u64) -> u64 {
    if v2r_lv == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return pf_w32(v2r_lv, V2R_LVSZ, V2R_LVB + 4 * i, v & 0xFFFFFFFF);
}

// The word at p[i..i + 8) of the n-byte span p (halts outside it).
@halts("unreviewed") @span(p, n) fn v2r_ld(p: u64, n: u64, i: u64) -> u64 {
    if i > n || n - i < 8 {
        return v2r_halt(V2R_HALT);
    }
    return load64(p + i);
}

@halts("unreviewed") @span(p, n) fn v2r_st(p: u64, n: u64, i: u64, v: u64) -> u64 {
    if i > n || n - i < 8 {
        return v2r_halt(V2R_HALT);
    }
    store64(p + i, v);
    return 0;
}

// keccak256_many's entry k: src, len, dst.
fn v2r_kset(k: u64, src: u64, len: Len, dst: u64) -> u64 {
    if k >= V2R_CH || v2r_ks == 0 || v2r_kl == 0 || v2r_kd == 0 {
        exit(V2R_HALT);
    }
    store64(mpt_sl(v2r_ks, V2R_KB, 8 * k, 8), src);
    store64(mpt_sl(v2r_kl, V2R_KB, 8 * k, 8), len);
    store64(mpt_sl(v2r_kd, V2R_KB, 8 * k, 8), dst);
    return 0;
}

// 33 bytes from s to d.
@span(d, 33, s, 33) fn v2r_cp33(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    store8(d + 32, load8(s + 32));
    return 0;
}

// --- planning (the parent) -----------------------------------------------------

// A new job: its index.
@span(owner, 32) fn v2r_job(kind: u64, x: V2Idx, d: u64, b: u64, owner: u64, wiped: u64) -> u64 {
    if v2r_nj >= V2R_JCAP {
        return v2r_halt(V2R_HALT + 1);
    }
    let j = v2r_nj;
    let e = v2r_jp(j);
    pf_zero(e, V2R_JE);
    pf_w64(e, V2R_JE, 0, kind);
    pf_w64(e, V2R_JE, 8, x);
    pf_w64(e, V2R_JE, 16, d);
    pf_w64(e, V2R_JE, 24, b);
    pf_w64(e, V2R_JE, 32, v2r_nl);
    pf_w64(e, V2R_JE, 48, v2r_nr);
    pf_w64(e, V2R_JE, 72, wiped);
    std_bytes_cp32(mpt_sl(e, V2R_JE, 96, 32), owner);
    // its worker: by the first byte of its key range
    let kb = 0;
    if kind == 0 {
        kb = v2_lo8(b, d) >> 56;
    } else {
        kb = load8(owner);
    }
    pf_w64(e, V2R_JE, 64, (kb * v2r_workers()) >> 8);
    v2r_nj = j + 1;
    return j;
}

// The first n leaves of v2.tl's array 2 as job j's staged leaves.
fn v2r_take(j: u64, n: u64) -> u64 {
    let e = v2r_jp(j);
    let i = 0;
    while i < n && i < V2_LRCAP fuel V2_LRCAP {
        if v2r_nl >= V2R_JCAP {
            return v2r_halt(V2R_HALT + 2);
        }
        rlp_copy_from(v2r_lp(v2r_nl), V2_LR, 0, v2_lrp(2, i), V2_LR, 0, V2_LR);
        v2r_nl = v2r_nl + 1;
        i = i + 1;
    }
    pf_w64(e, V2R_JE, 40, wadd(pf_r64(e, V2R_JE, 40), n));
    return 0;
}

// The pages of index x (FS: owner's) that hold keys whose first 8 bytes
// lie in [lo8, hi8], as v2_read_leaves walks them, as job j's page refs.
@span(owner, 32) fn v2r_refs(j: u64, x: V2Idx, owner: u64, lo8: u64, hi8: u64) -> u64 {
    let k1 = 0;
    if x == V2Idx.Fs {
        k1 = v2_k8(owner);
    }
    let pos = v2x_find(x, k1, lo8);
    if pos == V2X_NONE {
        pos = v2x_next(x, V2X_NONE);
    } else if v2x_k1(v2x_at(x, pos)) != k1 {
        pos = v2x_next(x, pos);
    }
    let n = 0;
    let it = 0;
    while pos != V2X_NONE && it < 4294967296 fuel 4294967296 {
        it = it + 1;
        let e = v2x_at(x, pos);
        if v2x_k1(e) != k1 || v2x_k2(e) > hi8 {
            break;
        }
        if v2r_nr >= V2R_RCAP {
            return v2r_halt(V2R_HALT + 3);
        }
        let r = v2r_rp8(v2r_nr);
        pf_w32(r, 8, 0, v2x_pid(e) & 0xFFFFFFFF);
        pf_w32(r, 8, 4, v2x_cs(e) & 0xFFFFFFFF);
        v2r_nr = v2r_nr + 1;
        n = wadd(n, 1);
        pos = v2x_next(x, pos);
    }
    let je = v2r_jp(j);
    pf_w64(je, V2R_JE, 56, wadd(pf_r64(je, V2R_JE, 56), n));
    return 0;
}

// With delta layers (store/v2_delta.tl), job j's staged leaves become
// staged over the layers' leaves of its key range (newer wins a key; a
// delete stays a delete, so it still removes the page leaf below it), the
// same leaves v2_read_leaves gives the serial path. 1 when a layer wiped
// the owner: the pages hold none of its leaves, and the job gets no page
// refs. Arrays 0, 1 and 2 are scratch.
@span(owner, 32) fn v2r_overlay(j: u64, x: V2Idx, owner: u64, lo8: u64, hi8: u64) -> u64 {
    if v2l_on() == 0 {
        return 0;
    }
    let nl = v2l_leaves(x, owner, lo8, hi8);
    let wipe = v2l_wipe;
    if nl == 0 {
        return wipe;
    }
    return v2r_ov_merge(j, nl, wipe);
}

// Job j's staged leaves (the last ones taken) merged over the layers'
// leaves at array 2 [0, nl): wipe back.
fn v2r_ov_merge(j: u64, nl: u64, wipe: u64) -> u64 {
    let e = v2r_jp(j);
    let lf = pf_r64(e, V2R_JE, 32);
    let ln = pf_r64(e, V2R_JE, 40);
    if lf > v2r_nl || ln > v2r_nl - lf || ln > V2_LRCAP {
        return v2r_halt(V2R_HALT + 2);
    }
    // the staged leaves (newer) to array 1
    let q = 0;
    while q < ln && q < V2_LRCAP fuel V2_LRCAP {
        rlp_copy_from(v2_lrp(1, q), V2_LR, 0, v2r_lp(wadd(lf, q)), V2_LR, 0, V2_LR);
        q = q + 1;
    }
    // staged (array 1) over the layers (array 2) into array 0
    let i = 0;
    let k = 0;
    let m = 0;
    let it = 0;
    while (i < ln || k < nl) && it < 8388608 fuel 8388608 {
        it = it + 1;
        let c = 0;
        if k >= nl {
            c = 0;
        } else if i >= ln {
            c = 2;
        } else {
            c = pf_cmp(v2_lrp(1, i), v2_lrp(2, k));
        }
        if m >= V2_LRCAP {
            return v2r_halt(V2_HALT + 11);
        }
        if c == 2 {
            rlp_copy_from(v2_lrp(0, m), V2_LR, 0, v2_lrp(2, k), V2_LR, 0, V2_LR);
            k = wadd(k, 1);
        } else {
            rlp_copy_from(v2_lrp(0, m), V2_LR, 0, v2_lrp(1, i), V2_LR, 0, V2_LR);
            i = wadd(i, 1);
            if c == 1 {
                k = wadd(k, 1);
            }
        }
        m = wadd(m, 1);
    }
    // the job's leaves rewritten (they are the last ones taken)
    if wadd(lf, ln) != v2r_nl {
        return v2r_halt(V2R_HALT + 2);
    }
    v2r_nl = lf;
    pf_w64(e, V2R_JE, 40, 0);
    let q2 = 0;
    while q2 < m && q2 < V2_LRCAP fuel V2_LRCAP {
        if v2r_nl >= V2R_JCAP {
            return v2r_halt(V2R_HALT + 2);
        }
        rlp_copy_from(v2r_lp(v2r_nl), V2_LR, 0, v2_lrp(0, q2), V2_LR, 0, V2_LR);
        v2r_nl = v2r_nl + 1;
        q2 = q2 + 1;
    }
    pf_w64(e, V2R_JE, 40, m);
    return wipe;
}

// Jobs of trie t (D >= 1; kind 0 an owner's slots, 1 the accounts) for the
// sorted staged items [i, j): one per bucket a run of them falls in, as
// v2_trie_update rebuilds them.
@span(owner, 32) fn v2r_plan_trie(t: u64, kind: u64, owner: u64, i: u64, j: u64) -> u64 {
    let d = v2_tr_d(v2_trp(t));
    if d == 0 || d > V2_DMAX {
        return v2r_halt(V2R_HALT);
    }
    let sh = 64 - 4 * d;
    let x = V2Idx.Fs;
    let wo = 0;
    if kind == 1 {
        x = V2Idx.Fa;
    } else {
        wo = v2oc_who(owner);
    }
    let s = i;
    let it = 0;
    while s < j && it < V2_SSCAP fuel V2_SSCAP {
        it = it + 1;
        let b = v2_k8(v2_skey(kind, s)) >> sh;
        let e = wadd(s, 1);
        let it3 = 0;
        while e < j && v2_bkt(kind, e, sh) == b && it3 < V2_SSCAP fuel V2_SSCAP {
            e = e + 1;
            it3 = it3 + 1;
        }
        let fe = v2f_get(t, d, b);
        if fe != V2_NONE && v2f_chk == V2fChk.Off && v2f_samp(t, b) == 0 {
            // r3's record of the bucket (v2f_get): a reused job
            let jf = v2r_job(2, x, d, b, owner, 0);
            v2r_st(v2r_jp(jf), V2R_JE, 64, V2R_SKIP);
            v2f_res(t, fe, v2r_op(jf));
            v2oc_bk(wo, 6);
        } else {
            v2oc_bk(wo, 7);
            let nc = 0;
            if kind == 0 {
                nc = v2_slots_lr(s, e, 0);
            } else {
                nc = v2_accts_lr(s, e);
            }
            let jb = v2r_job(0, x, d, b, owner, 0);
            v2r_take(jb, nc);
            if v2r_overlay(jb, x, owner, v2_lo8(b, d), v2_hi8(b, d)) == 0 {
                v2r_refs(jb, x, owner, v2_lo8(b, d), v2_hi8(b, d));
            }
        }
        s = e;
    }
    return 0;
}

// The storage jobs: an owner group per run of one owner's staged slots
// (v2_root_pending's loop): its trie's buckets, or the owner whole.
fn v2r_plan_storage() -> u64 {
    let i = 0;
    let it = 0;
    while i < v2_nso && it < V2_SSCAP fuel V2_SSCAP {
        it = it + 1;
        let r = v2_ssp(v2_u32(0, i));
        let j = wadd(i, 1);
        let it2 = 0;
        while j < v2_nso && v2_eq32(v2_ssp(v2_u32(0, j)), r) == 1 && it2 < V2_SSCAP fuel V2_SSCAP {
            j = j + 1;
            it2 = it2 + 1;
        }
        let ai = v2_sa_find(r);
        if ai == V2_NONE {
            return v2r_halt(V2_HALT + 12);
        }
        let a2 = v2_sap(ai);
        let owner = mpt_sl(a2, V2_SAE, 32, 32);
        let wiped = 0;
        if (pf_r64(a2, V2_SAE, 64) & V2_OP_WIPE) != 0 {
            wiped = 1;
        }
        let t = V2_NONE;
        if wiped == 0 {
            t = v2_trie_find(owner);
        }
        if v2r_ng >= V2R_GCAP {
            return v2r_halt(V2R_HALT + 4);
        }
        let g = v2r_gp(v2r_ng);
        pf_w64(g, V2R_GE, 0, ai);
        pf_w64(g, V2R_GE, 8, t);
        pf_w64(g, V2R_GE, 16, wiped);
        pf_w64(g, V2R_GE, 24, v2r_nj);
        if t != V2_NONE {
            v2r_plan_trie(t, 0, owner, i, j);
        } else {
            let jw = v2r_job(1, V2Idx.Fs, 0, 0, owner, wiped);
            v2r_take(jw, v2_slots_lr(i, j, wiped));
            // a staged wipe hides the layers too
            if wiped == 0 && v2r_overlay(jw, V2Idx.Fs, owner, 0, 18446744073709551615) == 0 {
                v2r_refs(jw, V2Idx.Fs, owner, 0, 18446744073709551615);
            }
        }
        pf_w64(g, V2R_GE, 32, v2r_nj);
        v2r_ng = v2r_ng + 1;
        i = j;
    }
    return 0;
}

// --- a worker's share -------------------------------------------------------------

// Job j's stored leaves (its pages, keys in its range) into array 0: their
// count; a page that fails its check reports through v2_corrupt and ends
// the read there, as v2_read_leaves does.
fn v2r_gather(j: u64) -> u64 {
    let e = v2r_jp(j);
    let x = V2Idx(pf_r64(e, V2R_JE, 8));
    let owner = mpt_sl(e, V2R_JE, 96, 32);
    let lo8 = 0;
    let hi8 = 18446744073709551615;
    if pf_r64(e, V2R_JE, 0) == 0 {
        lo8 = v2_lo8(pf_r64(e, V2R_JE, 24), pf_r64(e, V2R_JE, 16));
        hi8 = v2_hi8(pf_r64(e, V2R_JE, 24), pf_r64(e, V2R_JE, 16));
    }
    let kind = PageKind.Fa;
    if x == V2Idx.Fs {
        kind = PageKind.Fs;
    }
    let rf = pf_r64(e, V2R_JE, 48);
    let rn = pf_r64(e, V2R_JE, 56);
    let m = 0;
    let q = 0;
    while q < rn && q < V2R_RCAP fuel V2R_RCAP {
        let r = v2r_rp8(wadd(rf, q));
        let pg = v2_pgb(0);
        if v2_pget(pf_r32(r, 8, 0), pf_r32(r, 8, 4), kind, pg) == 0 {
            return m;
        }
        let d = v2_decode(x, pg, owner);
        let i = 0;
        while i < d && i < 10922 fuel 10922 {
            if m >= V2_LRCAP {
                return v2r_halt(V2_HALT + 11);
            }
            if x == V2Idx.Fs {
                let rr = v2_decr(i);
                let k8 = v2_k8(rr);
                if k8 >= lo8 && k8 <= hi8 {
                    v2_sr_lr(mpt_sl(rr, 96, 0, 64), v2_lrp(0, m));
                    m = wadd(m, 1);
                }
            } else {
                let ar = v2_deca(i);
                let k8a = v2_k8(ar);
                if k8a >= lo8 && k8a <= hi8 {
                    v2_ar_lr(ar, v2_lrp(0, m));
                    m = wadd(m, 1);
                }
            }
            i = i + 1;
        }
        q = q + 1;
    }
    return m;
}

// Job j's staged leaves into array 2: their count.
fn v2r_staged(j: u64) -> u64 {
    let e = v2r_jp(j);
    let lf = pf_r64(e, V2R_JE, 32);
    let ln = pf_r64(e, V2R_JE, 40);
    let i = 0;
    while i < ln && i < V2_LRCAP fuel V2_LRCAP {
        rlp_copy_from(v2_lrp(2, i), V2_LR, 0, v2r_lp(wadd(lf, i)), V2_LR, 0, V2_LR);
        i = i + 1;
    }
    return ln;
}

// v2_merge into array 1 from base: stored A (array 0, na) with staged C
// (array 2, nc; vlen 0 deletes). The count written.
fn v2r_merge(na: u64, nc: u64, base: u64) -> u64 {
    let i = 0;
    let j = 0;
    let k = base;
    let it = 0;
    while (i < na || j < nc) && it < 8388608 fuel 8388608 {
        it = it + 1;
        let c = 0;
        if j >= nc {
            c = 0;
        } else if i >= na {
            c = 2;
        } else {
            c = pf_cmp(v2_lrp(0, i), v2_lrp(2, j));
        }
        if c == 0 {
            if k >= V2_LRCAP {
                return v2r_halt(V2_HALT + 11);
            }
            rlp_copy_from(v2_lrp(1, k), V2_LR, 0, v2_lrp(0, i), V2_LR, 0, V2_LR);
            k = k + 1;
            i = wadd(i, 1);
        } else {
            let cl = v2_lrp(2, j);
            if pf_r64(cl, V2_LR, 32) == 0 && v2_canary == 2 && c == 1 {
                if k >= V2_LRCAP {
                    return v2r_halt(V2_HALT + 11);
                }
                rlp_copy_from(v2_lrp(1, k), V2_LR, 0, v2_lrp(0, i), V2_LR, 0, V2_LR);
                k = wadd(k, 1);
            }
            if pf_r64(cl, V2_LR, 32) != 0 {
                if k >= V2_LRCAP {
                    return v2r_halt(V2_HALT + 11);
                }
                rlp_copy_from(v2_lrp(1, k), V2_LR, 0, cl, V2_LR, 0, V2_LR);
                k = k + 1;
            }
            j = wadd(j, 1);
            if c == 1 {
                i = wadd(i, 1);
            }
        }
    }
    return wsub(k, base);
}

// The LEAF summary of leaf lr into result o, its value beside it.
@span(lr, V2_LR, o, V2R_OE) fn v2r_leaf_sum(lr: u64, o: u64) -> u64 {
    let s = mpt_sl(o, V2R_OE, 48, V2_SE);
    pf_zero(s, V2_SE);
    let vl = v2_lr_vl(lr);
    let vp = mpt_sl(o, V2R_OE, 128, V2_VE);
    pf_zero(vp, V2_VE);
    pf_w64(vp, V2_VE, 0, vl);
    rlp_copy_from(vp, V2_VE, 8, lr, V2_LR, 40, vl);
    std_bytes_cp32(mpt_sl(s, V2_SE, 32, 32), lr);
    store8(s + 64, V2Kind.Leaf);
    store8(s + 65, 64);
    store8(s + 66, 1);
    pf_w32(s, V2_SE, 68, 1);
    return 0;
}

// Job j of nb merged leaves at array 1 [0, nb), by v2.tl's v2_build and
// v2_whole_root (a job past the chunk's leaves).
fn v2r_big(j: u64, nb: u64) -> u64 {
    let e = v2r_jp(j);
    let o = v2r_op(j);
    pf_w64(o, V2R_OE, 8, nb);
    let sv = v2_undo_on;
    v2_undo_on = 0;
    if pf_r64(e, V2R_JE, 0) == 1 {
        let root = mpt_sl(o, V2R_OE, 16, 32);
        if nb == 0 {
            std_bytes_cp32(root, bufaddr(v2_eroot));
        } else {
            v2_whole_root(1, nb, root);
        }
    } else {
        let bs = v2_bs(0);
        v2_build(66, 1, 0, nb, pf_r64(e, V2R_JE, 16), bs);
        let s = mpt_sl(o, V2R_OE, 48, V2_SE);
        v2_s_cp(s, bs);
        if v2_s_kind(bs) == V2Kind.Leaf {
            let vi = pf_r64(bs, V2_SE, 72);
            rlp_copy_from(mpt_sl(o, V2R_OE, 128, V2_VE), V2_VE, 0, v2_vp(vi), V2_VE, 0, V2_VE);
            pf_w64(s, V2_SE, 72, 0);
            v2_vfree(vi);
        }
    }
    v2_undo_on = sv;
    return 0;
}

// --- the batched builder ---------------------------------------------------------

// The message src[0..n) queued to be hashed into dst (32 bytes there).
@span(src, n) fn v2r_queue(src: u64, n: u64, dst: u64) -> u64 {
    if v2r_mg == 0 || n > V2R_MB || v2r_nm > V2R_MB || v2r_nk >= V2R_CH {
        return v2r_halt(V2R_HALT + 5);
    }
    let nn = v2r_nm + n;
    if nn > V2R_MB {
        return v2r_halt(V2R_HALT + 5);
    }
    let at = mpt_sl(v2r_mg, V2R_MB, v2r_nm, n);
    rlp_copy_from(at, n, 0, src, n, 0, n);
    v2r_kset(v2r_nk, at, n, dst);
    v2r_nk = v2r_nk + 1;
    v2r_nm = nn;
    return 0;
}

// Every queued message hashed (one keccak256_many call).
fn v2r_drain() -> u64 {
    if v2r_nk > 0 {
        let t0 = v2r_ns();
        v2r_hash(v2r_nk);
        v2r_th = wadd(v2r_th, wsub(v2r_ns(), t0));
        v2r_nh = wadd(v2r_nh, v2r_nk);
    }
    v2r_nk = 0;
    v2r_nm = 0;
    return 0;
}

// The leaf node of lr at depth d into v2r_enc: its length (v2_leaf_ref's
// encoding).
@span(lr, V2_LR) fn v2r_leaf_enc(lr: u64, d: u64) -> u64 {
    let vl = v2_lr_vl(lr);
    let nb = bufaddr(v2r_pay);
    let h = v2_hp(nb, 640, 3, lr, d, 64, 1);
    let l = rlp_put_bytes_s(nb, 640, 3 + h, mpt_sl(lr, V2_LR, 40, vl), vl);
    let pl = wadd(h, l);
    return mpt_wrap_s(bufaddr(v2r_enc), 640, 0, mpt_sl(nb, 640, 3, pl), pl);
}

// The leaf node of lr at depth d (< 64), v2r_leaf_enc's bytes, written
// straight into the message scratch at v2r_nm: its first byte's offset
// there in the low 32 bits and its length above (the scratch's cursor
// moves past it).
@span(lr, V2_LR) fn v2r_leaf_msg(lr: u64, d: u64) -> u64 {
    let at = v2r_nm;
    if d > 63 || v2r_mg == 0 || at > V2R_MB256 {
        return v2r_halt(V2R_HALT + 5);
    }
    let vl = pf_r64(lr, V2_LR, 32);
    if vl > V2_VMAX {
        return v2r_halt(V2_HALT + 7);
    }
    let m = mpt_sl(v2r_mg, V2R_MB, at, 256);
    // the hex-prefix path at 3 (the list header goes before it)
    let n = 64 - d;
    let hl = n / 2 + 1;
    let o = 3;
    if hl > 1 {
        store8(m + o, 0x80 + hl);
        o = o + 1;
    }
    let kb = d / 2;
    if d % 2 == 1 {
        store8(m + o, 0x30 | (load8(lr + kb) & 15));
        kb = kb + 1;
    } else {
        store8(m + o, 0x20);
    }
    o = o + 1;
    while kb < 32 && o < 40 fuel 32 {
        store8(m + o, load8(lr + kb));
        o = o + 1;
        kb = kb + 1;
    }
    // the value's RLP as a string
    if vl == 1 && load8(lr + 40) < 0x80 {
        store8(m + o, load8(lr + 40));
        o = o + 1;
    } else {
        if vl < 56 {
            store8(m + o, 0x80 + vl);
            o = o + 1;
        } else {
            store8(m + o, 0xb8);
            store8(m + o + 1, vl);
            o = o + 2;
        }
        let q = 0;
        while q < vl && o < 250 fuel 152 {
            store8(m + o, load8(lr + 40 + q));
            o = o + 1;
            q = q + 1;
        }
    }
    if o > 255 || o < 4 {
        return v2r_halt(V2R_HALT + 7);
    }
    let pl = o - 3;
    let s = 2;
    if pl < 56 {
        store8(m + 2, 0xc0 + pl);
    } else {
        store8(m + 1, 0xf8);
        store8(m + 2, pl);
        s = 1;
    }
    v2r_nm = at + o;
    return (at + s) | ((o - s) << 32);
}

// Leaf i of array 1 placed at depth d: its reference, the node itself
// under 32 bytes, else queued to be hashed (mpt_ref).
fn v2r_leaf(i: u64, d: u64) -> u64 {
    let rf = v2r_lrf(i);
    let e = v2r_leaf_msg(v2_lrp(1, i), d);
    let at = e & 0xFFFFFFFF;
    let n = e >> 32;
    if v2r_mg == 0 || n > 256 || at > V2R_MB256 {
        return v2r_halt(V2R_HALT + 5);
    }
    if n < 32 {
        v2r_st(rf, V2R_RE, 0, n);
        rlp_copy_from(rf, V2R_RE, 8, mpt_sl(v2r_mg, V2R_MB, at, n), n, 0, n);
        return 0;
    }
    if v2r_nk >= V2R_CH {
        return v2r_halt(V2R_HALT + 5);
    }
    v2r_st(rf, V2R_RE, 0, 33);
    store8(rf + 8, 0xa0);
    v2r_kset(v2r_nk, mpt_sl(v2r_mg, V2R_MB, at, n), n, rf + 9);
    v2r_nk = v2r_nk + 1;
    return 0;
}

// The branch over leaves [lo, hi) of array 1 (two or more, distinct keys
// sharing their first d nibbles) placed at depth d, its children made
// below it (v2_build's grouping): its id. top 1: a bucket's top (no
// extension above it), 2: a root (its extension hashed whatever its length).
// The branch over leaves [lo, hi) of array 1 (two or more, distinct keys
// sharing their first d nibbles) placed at depth d, its children made
// below it (v2_build's grouping): its id. top 1: a bucket's top (no
// extension above it), 2: a root (its extension hashed whatever its length).
@rec(66) fn v2r_sb(r: u64, lo: u64, hi: u64, d: u64, top: u64) -> u64 {
    if r == 0 || v2r_nbr >= V2R_CH || hi <= lo || hi > V2_LRCAP {
        return v2r_halt(V2R_HALT + 6);
    }
    let lcp = pf_lcpn(v2_lrp(1, lo), v2_lrp(1, hi - 1));
    if lcp >= 63 || lcp < d {
        return v2r_halt(V2_HALT + 10);
    }
    let id = v2r_nbr;
    v2r_nbr = v2r_nbr + 1;
    let b = v2r_bp(id);
    v2r_st(b, V2R_BE, 0, lcp);
    v2r_st(b, V2R_BE, 8, d);
    v2r_st(b, V2R_BE, 16, lo);
    v2r_st(b, V2R_BE, 24, top);
    v2r_lvcw(lcp, wadd(v2r_lvc(lcp), 1));
    let kb = lcp / 2;
    let sh = 4;
    if lcp % 2 == 1 {
        sh = 0;
    }
    let i = lo;
    let c = 0;
    while c < 16 fuel 16 {
        let j = i;
        let it = 0;
        while j < hi && ((load8(v2_lrp(1, j) + kb) >> sh) & 15) == c && it < V2_LRCAP fuel V2_LRCAP {
            j = j + 1;
            it = it + 1;
        }
        let code = 0;
        if wsub(j, i) == 1 {
            if i >= V2R_CH {
                return v2r_halt(V2R_HALT + 6);
            }
            v2r_leaf(i, lcp + 1);
            code = 1 + i;
        } else if j > i {
            code = 0x80000000 | v2r_sb(r - 1, i, j, lcp + 1, 0);
        }
        v2r_st(v2r_bp(id), V2R_BE, 32 + 8 * c, code);
        i = j;
        c = c + 1;
    }
    return id;
}

// Branch id's node (v2_build's: the 16 children's references, then the
// empty value) written into the message scratch and queued to be hashed
// into its hash.
// Branch id's node (v2_build's: the 16 children's references, then the
// empty value) written into the message scratch and queued to be hashed
// into its hash.
fn v2r_branch_msg(id: u64) -> u64 {
    let at = v2r_nm;
    if v2r_mg == 0 || at > V2R_MB640 || v2r_nk >= V2R_CH {
        return v2r_halt(V2R_HALT + 5);
    }
    let b = v2r_bp(id);
    let m = mpt_sl(v2r_mg, V2R_MB, at, 640);
    let o = 3;
    let c = 0;
    while c < 16 fuel 16 {
        if o > 560 {
            return v2r_halt(V2R_HALT + 7);
        }
        let code = v2r_ld(b, V2R_BE, 32 + 8 * c);
        if code == 0 {
            store8(m + o, 0x80);
            o = o + 1;
        } else if (code & 0x80000000) == 0 {
            let rf = v2r_lrf(code - 1);
            let rl = v2r_ld(rf, V2R_RE, 0);
            if rl > 33 || rl == 0 {
                return v2r_halt(V2R_HALT + 7);
            }
            if rl == 33 {
                v2r_cp33(mpt_sl(m, 640, o, 33), mpt_sl(rf, V2R_RE, 8, 33));
            } else {
                rlp_copy_from(m, 640, o, rf, V2R_RE, 8, rl);
            }
            o = o + rl;
        } else {
            let cb = v2r_bp(code & 0x7FFFFFFF);
            let rl2 = v2r_ld(cb, V2R_BE, 192);
            if rl2 > 33 || rl2 == 0 {
                return v2r_halt(V2R_HALT + 7);
            }
            if rl2 == 33 {
                v2r_cp33(mpt_sl(m, 640, o, 33), mpt_sl(cb, V2R_BE, 200, 33));
            } else {
                rlp_copy_from(m, 640, o, cb, V2R_BE, 200, rl2);
            }
            o = o + rl2;
        }
        c = c + 1;
    }
    if o > 600 {
        return v2r_halt(V2R_HALT + 7);
    }
    store8(m + o, 0x80);
    o = o + 1;
    if o > 639 {
        return v2r_halt(V2R_HALT + 7);
    }
    let pl = o - 3;
    let s = 2;
    if pl < 56 {
        store8(m + 2, 0xc0 + pl);
    } else if pl < 256 {
        store8(m + 1, 0xf8);
        store8(m + 2, pl);
        s = 1;
    } else {
        store8(m, 0xf9);
        store8(m + 1, pl >> 8);
        store8(m + 2, pl & 255);
        s = 0;
    }
    v2r_nm = at + o;
    v2r_kset(v2r_nk, mpt_sl(v2r_mg, V2R_MB, at + s, o - s), o - s, b + 160);
    v2r_nk = v2r_nk + 1;
    return 0;
}

// The extension at depth p over nibbles [p, lcp) of key k to the branch
// hash h into v2r_enc: its length (v2_ext_ref's encoding).
@span(k, 32, h, 32) fn v2r_ext_enc(k: u64, h: u64, p: u64, lcp: u64) -> u64 {
    if lcp > 64 || p > lcp {
        return v2r_halt(V2R_HALT + 7);
    }
    let nb = bufaddr(v2r_pay);
    let hl = v2_hp(nb, 640, 3, k, p, lcp, 0);
    if hl > 40 {
        return v2r_halt(V2R_HALT + 7);
    }
    store8(nb + 3 + hl, 0xa0);
    rlp_copy_from(nb, 640, 4 + hl, h, 32, 0, 32);
    let pl = hl + 33;
    return mpt_wrap_s(bufaddr(v2r_enc), 640, 0, mpt_sl(nb, 640, 3, pl), pl);
}

// The chunk's branches hashed, deepest level first: a level's branches in
// one keccak256_many call, then their references (the extensions above
// them hashed in one more).
// The chunk's branches hashed, deepest level first: a level's branches in
// one keccak256_many call, then their references (the extensions above
// them hashed in one more).
fn v2r_levels() -> u64 {
    // ids by level, deepest first: each level's start from the counts
    let off = 0;
    let l = 65;
    let it = 0;
    while l > 0 && it < 65 fuel 65 {
        it = it + 1;
        l = l - 1;
        let c = v2r_lvc(l);
        v2r_lvcw(l, off);
        off = wadd(off, c);
    }
    let id = 0;
    while id < v2r_nbr && id < V2R_CH fuel V2R_CH {
        let lc = v2r_ld(v2r_bp(id), V2R_BE, 0);
        let at = v2r_lvc(lc);
        v2r_lviw(at, id);
        v2r_lvcw(lc, wadd(at, 1));
        id = id + 1;
    }
    // level l's ids now end at v2r_lvc(l), and start where level l + 1's end
    let start = 0;
    let l2 = 65;
    let it2 = 0;
    while l2 > 0 && it2 < 65 fuel 65 {
        it2 = it2 + 1;
        l2 = l2 - 1;
        let end = v2r_lvc(l2);
        if end > start {
            let q = start;
            while q < end && q < V2R_CH fuel V2R_CH {
                v2r_branch_msg(v2r_lvi(q));
                q = q + 1;
            }
            v2r_drain();
            q = start;
            while q < end && q < V2R_CH fuel V2R_CH {
                let b = v2r_bp(v2r_lvi(q));
                let lcp = v2r_ld(b, V2R_BE, 0);
                let p = v2r_ld(b, V2R_BE, 8);
                let top = v2r_ld(b, V2R_BE, 24);
                if p == lcp {
                    v2r_st(b, V2R_BE, 192, 33);
                    store8(b + 200, 0xa0);
                    std_bytes_cp32(mpt_sl(b, V2R_BE, 201, 32), mpt_sl(b, V2R_BE, 160, 32));
                } else if top != 1 {
                    let k = v2_lrp(1, v2r_ld(b, V2R_BE, 16));
                    let n2 = v2r_ext_enc(k, mpt_sl(b, V2R_BE, 160, 32), p, lcp);
                    if n2 < 32 && top != 2 {
                        v2r_st(b, V2R_BE, 192, n2);
                        rlp_copy_from(b, V2R_BE, 200, bufaddr(v2r_enc), 640, 0, n2);
                    } else {
                        v2r_st(b, V2R_BE, 192, 33);
                        store8(b + 200, 0xa0);
                        v2r_queue(mpt_sl(bufaddr(v2r_enc), 640, 0, n2), n2, b + 201);
                    }
                }
                q = q + 1;
            }
            v2r_drain();
        }
        start = end;
    }
    return 0;
}

// The chunk's jobs built (leaves, then branches by level) and their
// results written.
fn v2r_flush() -> u64 {
    if v2r_ncj == 0 {
        return 0;
    }
    v2r_nbr = 0;
    v2r_nk = 0;
    v2r_nm = 0;
    let l = 0;
    while l <= 64 fuel 65 {
        v2r_lvcw(l, 0);
        l = l + 1;
    }
    let q = 0;
    while q < v2r_ncj && q < V2R_CH fuel V2R_CH {
        let c = v2r_cjp(q);
        let j = pf_r64(c, V2R_CJE, 0);
        let base = pf_r64(c, V2R_CJE, 8);
        let nb = pf_r64(c, V2R_CJE, 16);
        let whole = pf_r64(v2r_jp(j), V2R_JE, 0);
        let o = v2r_op(j);
        pf_w64(o, V2R_OE, 8, nb);
        pf_w64(c, V2R_CJE, 24, V2R_NONE);
        if nb == 1 && whole == 1 {
            // the root of one leaf: its node's hash, whatever its length
            let n = v2r_leaf_enc(v2_lrp(1, base), 0);
            v2r_queue(mpt_sl(bufaddr(v2r_enc), 640, 0, n), n, o + 16);
        } else if nb >= 2 {
            let d = 0;
            let top = 2;
            if whole == 0 {
                d = pf_r64(v2r_jp(j), V2R_JE, 16);
                top = 1;
            }
            pf_w64(c, V2R_CJE, 24, v2r_sb(66, base, wadd(base, nb), d, top));
        }
        q = q + 1;
    }
    v2r_drain();
    v2r_levels();
    q = 0;
    while q < v2r_ncj && q < V2R_CH fuel V2R_CH {
        let c2 = v2r_cjp(q);
        let j2 = pf_r64(c2, V2R_CJE, 0);
        let base2 = pf_r64(c2, V2R_CJE, 8);
        let nb2 = pf_r64(c2, V2R_CJE, 16);
        let top2 = pf_r64(c2, V2R_CJE, 24);
        let o2 = v2r_op(j2);
        if pf_r64(v2r_jp(j2), V2R_JE, 0) == 1 {
            let root = mpt_sl(o2, V2R_OE, 16, 32);
            if nb2 == 0 {
                std_bytes_cp32(root, bufaddr(v2_eroot));
            } else if nb2 >= 2 {
                let b = v2r_bp(top2);
                if v2r_ld(b, V2R_BE, 0) == 0 {
                    std_bytes_cp32(root, mpt_sl(b, V2R_BE, 160, 32));
                } else {
                    std_bytes_cp32(root, mpt_sl(b, V2R_BE, 201, 32));
                }
            }
        } else {
            let s = mpt_sl(o2, V2R_OE, 48, V2_SE);
            pf_zero(s, V2_SE);
            if nb2 == 1 {
                v2r_leaf_sum(v2_lrp(1, base2), o2);
            } else if nb2 >= 2 {
                let b2 = v2r_bp(top2);
                std_bytes_cp32(mpt_sl(s, V2_SE, 0, 32), mpt_sl(b2, V2R_BE, 160, 32));
                std_bytes_cp32(mpt_sl(s, V2_SE, 32, 32), v2_lrp(1, base2));
                store8(s + 64, V2Kind.Node);
                store8(s + 65, v2r_ld(b2, V2R_BE, 0) & 255);
                store8(s + 66, 1);
                pf_w32(s, V2_SE, 68, nb2 & 0xFFFFFFFF);
            }
        }
        q = q + 1;
    }
    v2r_ncj = 0;
    return 0;
}

// Worker w's jobs (V2R_WMAX: every job) built, a chunk at a time.
fn v2r_part(w: u64) -> u64 {
    return v2r_part_r(w, 0, pf_r64(v2r_hp(), V2R_HB, 0));
}

// Worker w's jobs among [j0, j1) (V2R_WMAX: all of them) built; a reused
// job (kind 2) is never built.
fn v2r_part_r(w: u64, j0: u64, n: u64) -> u64 {
    let tp = v2r_ns();
    v2r_bsetup();
    v2r_ncj = 0;
    let cap = v2r_chunk();
    let base = 0;
    let j = j0;
    while j < n && j < V2R_JCAP fuel V2R_JCAP {
        let ej = v2r_jp(j);
        if (w == V2R_WMAX || v2r_ld(ej, V2R_JE, 64) == w) && v2r_ld(ej, V2R_JE, 0) != 2 {
            let na = v2r_gather(j);
            let nc = v2r_staged(j);
            let up = wadd(na, nc);
            if up > cap {
                v2r_flush();
                base = 0;
                v2r_big(j, v2r_merge(na, nc, 0));
            } else {
                if wadd(base, up) > cap || v2r_ncj >= V2R_CH {
                    let t2 = v2r_ns();
                    v2r_flush();
                    v2r_tb = wadd(v2r_tb, wsub(v2r_ns(), t2));
                    base = 0;
                }
                let nb = v2r_merge(na, nc, base);
                if v2r_ncj >= V2R_CH {
                    return v2r_halt(V2R_HALT + 8);
                }
                let c = v2r_cjp(v2r_ncj);
                pf_w64(c, V2R_CJE, 0, j);
                pf_w64(c, V2R_CJE, 8, base);
                pf_w64(c, V2R_CJE, 16, nb);
                v2r_ncj = v2r_ncj + 1;
                base = wadd(base, nb);
            }
        }
        j = j + 1;
    }
    let t4 = v2r_ns();
    v2r_flush();
    v2r_tb = wadd(v2r_tb, wsub(v2r_ns(), t4));
    v2r_tg = wadd(v2r_tg, wsub(v2r_ns(), tp));
    return 0;
}

// --- workers -------------------------------------------------------------------

// Worker w: each request builds its share, then answers its generation,
// its v2_bad and the op: op 1 a root's round (the final regions); op 0 or
// a closed socket ends it.
fn v2r_serve(w: u64) -> u64 {
    v2r_inw = V2rSide.Worker;
    let rc = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        if v2r_rmsg(v2r_ch[2 * w + 1]) != 32 || v2r_msg[0] == 0 {
            break;
        }
        let gen = pf_r64(bufaddr(v2r_msg), 64, 8);
        v2r_served = wadd(v2r_served, 1);
        if v2r_kill != 0 && w == 1 && v2r_served == v2r_kill {
            // the test's lost worker
            rc = 3;
            break;
        }
        let h = v2r_hp();
        v2_np = pf_r64(h, V2R_HB, 8);
        v2_canary = pf_r64(h, V2R_HB, 24);
        v2_soft = pf_r64(h, V2R_HB, 32);
        v2_flags = pf_r64(h, V2R_HB, 40);
        v2r_cap = pf_r64(h, V2R_HB, 48);
        v2_bad = 0;
        v2r_part(w);
        pf_w64(bufaddr(v2r_msg), 64, 0, gen);
        pf_w64(bufaddr(v2r_msg), 64, 8, v2_bad);
        pf_w64(bufaddr(v2r_msg), 64, 16, 1);
        if v2r_wmsg(v2r_ch[2 * w + 1]) != 32 {
            break;
        }
    }
    return rc;
}

// The final rounds' shared regions, mapped once.
@once fn v2r_smap() -> u64 {
    if v2r_sj != 0 {
        return 0;
    }
    v2r_sj = v2r_shm(V2R_JB);
    v2r_sl = v2r_shm(V2R_LB);
    v2r_srf = v2r_shm(V2R_RB);
    v2r_so = v2r_shm(V2R_OB);
    v2r_sh = v2r_shm(V2R_HB);
    return 0;
}

// A round's (or a worker's) regions: the ones this process's workers share.
fn v2r_use_shared() -> u64 {
    v2r_j = v2r_sj;
    v2r_l = v2r_sl;
    v2r_rf = v2r_srf;
    v2r_o = v2r_so;
    v2r_h = v2r_sh;
    return 0;
}

// The shared regions, and workers 1..R - 1 forked over them: 0, or 1 when
// a socketpair or fork failed (the ones started stop; the rounds run here).
fn v2r_start() -> u64 {
    v2r_setup();
    if v2r_live > 1 {
        return 0;
    }
    v2r_smap();
    let me = v2r_getpid();
    v2r_owner = me;
    let r = v2r_workers();
    let w = 1;
    while w < r && w < V2R_WMAX fuel V2R_WMAX {
        if v2r_pair(w) != 0 {
            v2r_live = w;
            v2r_stop();
            return 1;
        }
        let pid = v2r_fork();
        if pid == 0 && v2r_ms[0] == 0 {
            v2r_pdeath(me);
            v2r_use_shared();
            v2r_close(v2r_ch[2 * w]);
            v2r_exit(v2r_serve(w));
        }
        // only the worker holds its end: when it dies, the parent's reads
        // see the end of the stream
        v2r_close(v2r_ch[2 * w + 1]);
        if pid == 0 {
            v2r_close(v2r_ch[2 * w]);
            v2r_live = w;
            v2r_stop();
            return 1;
        }
        v2r_pid[w] = pid;
        v2r_forks = wadd(v2r_forks, 1);
        w = w + 1;
    }
    v2r_live = r;
    return 0;
}

// Every worker told to stop, killed and reaped (only by the process that
// started them; a forked copy just forgets them).
fn v2r_stop() -> u64 {
    if v2r_inw == V2rSide.Worker {
        return 0;
    }
    if v2r_live > 1 && v2r_getpid() == v2r_owner {
        let w = 1;
        while w < v2r_live && w < V2R_WMAX fuel V2R_WMAX {
            if v2r_pid[w] != 0 {
                v2r_msg[0] = 0;
                v2r_wmsg(v2r_ch[2 * w]);
            }
            v2r_close(v2r_ch[2 * w]);
            if v2r_pid[w] != 0 {
                v2r_reap(v2r_pid[w]);
            }
            v2r_pid[w] = 0;
            w = w + 1;
        }
    }
    v2r_live = 0;
    return 0;
}

// A round handed to the workers is collected exactly once
// (docs/DISK_NODE.md 6.2: Sent, then on_done or on_lost per range).
session V2rRound {
    -> V2rSent by v2r_send;
    V2rSent -> by v2r_collect;
}

// Workers 1..v2r_live - 1 asked for the round: a V2rSent (the round's
// generation), or 0 when none could be asked.
fn v2r_send() -> V2rSent {
    v2r_gen = wadd(v2r_gen, 1);
    if v2r_gen == 0 {
        v2r_gen = 1;
    }
    let w = 1;
    let sent = 0;
    while w < v2r_live && w < V2R_WMAX fuel V2R_WMAX {
        pf_w64(bufaddr(v2r_msg), 64, 0, 1);
        pf_w64(bufaddr(v2r_msg), 64, 8, v2r_gen);
        pf_w64(bufaddr(v2r_msg), 64, 16, 0);
        pf_w64(bufaddr(v2r_msg), 64, 24, 0);
        if v2r_pid[w] != 0 && v2r_wmsg(v2r_ch[2 * w]) == 32 {
            sent = 1;
        } else {
            v2r_pid[w] = 0;
        }
        w = w + 1;
    }
    if sent == 0 {
        return 0;
    }
    return v2r_gen;
}

// Every asked worker's answer, its v2_bad through v2_corrupt; a worker
// that did not answer is lost: its share runs here, and the workers stop
// (a later round starts them again).
fn v2r_collect(tok: V2rSent) -> u64 {
    let w = 1;
    let lost = 0;
    while w < v2r_live && w < V2R_WMAX fuel V2R_WMAX {
        let ok = 0;
        if v2r_pid[w] != 0 && v2r_rmsg(v2r_ch[2 * w]) == 32 && pf_r64(bufaddr(v2r_msg), 64, 16) == 1 {
            if pf_r64(bufaddr(v2r_msg), 64, 0) == v2r_gen {
                ok = 1;
                let bad = pf_r64(bufaddr(v2r_msg), 64, 8);
                if bad != 0 {
                    v2_corrupt(bad);
                }
            }
        }
        if ok == 0 {
            lost = 1;
            v2r_lost = wadd(v2r_lost, 1);
            v2r_part(w);
        }
        w = w + 1;
    }
    if lost == 1 {
        v2r_stop();
    }
    return 0;
}

// The planned round built: here alone, or by the workers.
fn v2r_round() -> u64 {
    let h = v2r_hp();
    pf_w64(h, V2R_HB, 0, v2r_nj);
    pf_w64(h, V2R_HB, 8, v2_np);
    pf_w64(h, V2R_HB, 16, v2r_gen);
    pf_w64(h, V2R_HB, 24, v2_canary);
    pf_w64(h, V2R_HB, 32, v2_soft);
    pf_w64(h, V2R_HB, 40, v2_flags);
    pf_w64(h, V2R_HB, 48, v2r_cap);
    v2r_rounds = wadd(v2r_rounds, 1);
    v2r_jobs = wadd(v2r_jobs, v2r_nj);
    if v2r_live <= 1 || v2r_nj < 2 || v2r_j != v2r_sj {
        v2r_part(V2R_WMAX);
        return 0;
    }
    let tok = v2r_send();
    v2r_part(0);
    if tok == 0 {
        let w = 1;
        while w < v2r_live && w < V2R_WMAX fuel V2R_WMAX {
            v2r_part(w);
            w = w + 1;
        }
        v2r_stop();
        return 0;
    }
    v2r_collect(tok);
    return 0;
}

// The round's regions: shared when this process runs the workers (forked
// now when they are not running), else private.
fn v2r_begin() -> u64 {
    v2r_setup();
    v2r_nj = 0;
    v2r_nl = 0;
    v2r_nr = 0;
    v2r_ng = 0;
    v2r_j = v2r_pj;
    v2r_l = v2r_pl;
    v2r_rf = v2r_prf;
    v2r_o = v2r_po;
    v2r_h = v2r_ph;
    if v2r_workers() <= 1 || v2r_inw == V2rSide.Worker {
        return 0;
    }
    if v2r_live > 1 && v2r_getpid() != v2r_owner {
        // a forked copy of the process that runs them: here, privately
        return 0;
    }
    if v2r_fresh == 1 {
        v2r_stop();
    }
    if v2r_live <= 1 && v2r_start() != 0 {
        return 0;
    }
    return v2r_use_shared();
}

fn v2r_end() -> u64 {
    if v2r_fresh == 1 {
        v2r_stop();
    }
    return 0;
}

const V2R_SKIP = 255;             // a reused job's worker: nobody builds it

// --- applying the results (the parent) ------------------------------------------

// Job j's summary (a bucket of trie t) into the level arrays; a LEAF gets
// a fresh value slot.
fn v2r_apply_bucket(t: u64, j: u64) -> u64 {
    let e = v2r_jp(j);
    let o = v2r_op(j);
    let s = mpt_sl(bufaddr(v2r_pay), 640, 0, V2_SE);
    v2_s_cp(s, mpt_sl(o, V2R_OE, 48, V2_SE));
    if pf_r64(e, V2R_JE, 0) == 0 && (v2f_chk == V2fChk.Check || v2f_samp(t, pf_r64(e, V2R_JE, 24)) == 1) {
        // self-check: the rebuilt bucket against r3's record
        let fe = v2f_get(t, pf_r64(e, V2R_JE, 16), pf_r64(e, V2R_JE, 24));
        if fe != V2_NONE {
            if v2f_chk == V2fChk.Off {
                v2f_nsamp = wadd(v2f_nsamp, 1);
            }
            v2f_check(fe, s);
            if v2_s_kind(s) == V2Kind.Leaf {
                v2f_checkv(fe, mpt_sl(o, V2R_OE, 128, V2_VE));
            }
        }
    }
    if v2_s_kind(s) == V2Kind.Leaf {
        let vi = v2_valloc();
        rlp_copy_from(v2_vp(vi), V2_VE, 0, o, V2R_OE, 128, V2_VE);
        pf_w64(s, V2_SE, 72, vi);
    }
    v2_lv_put(t, pf_r64(e, V2R_JE, 16), pf_r64(e, V2R_JE, 24), s);
    return 0;
}

// Trie t's buckets of jobs [j0, j1) into the level arrays.
fn v2r_apply_buckets(t: u64, j0: u64, j1: u64) -> u64 {
    let q = j0;
    while q < j1 && q < V2R_JCAP fuel V2R_JCAP {
        v2r_apply_bucket(t, q);
        q = q + 1;
    }
    return 0;
}

// The 16 summaries p * 16 .. p * 16 + 15 of level k (>= 1) of trie t: one
// span (v2_sp's arithmetic, once for the 16).
@span(return, 1280) fn v2r_kids(t: u64, k: u64, p: u64) -> u64 {
    let r = v2_trp(t);
    let d = v2_tr_d(r);
    if k == 0 || k > d || d > V2_DMAX || p >= v2_p16(k - 1) {
        exit(V2_HALT);
    }
    let off = pf_r64(r, V2_TRE, 48);
    if v2_lv == 0 || off > V2_LVB {
        exit(V2_HALT);
    }
    return mpt_sl(v2_lv, V2_LVB, wadd(off, wmul(wadd(v2_lbase(k), p * 16), V2_SE)), 1280);
}

@span(return, V2R_FXE) fn v2r_fxp(i: u64) -> u64 {
    if v2r_fx == 0 || i >= V2R_CH {
        exit(V2R_HALT);
    }
    return mpt_sl(v2r_fx, V2R_FXB, i * V2R_FXE, V2R_FXE);
}

// The queued fixes' branches hashed (one keccak256_many call) and their
// summaries put: v2_fix's NODE of two or more children.
fn v2r_fix_drain() -> u64 {
    v2r_drain();
    let i = 0;
    while i < v2r_nfx && i < V2R_CH fuel V2R_CH {
        let x = v2r_fxp(i);
        let s = mpt_sl(bufaddr(v2r_pay), 640, 0, V2_SE);
        pf_zero(s, V2_SE);
        std_bytes_cp32(mpt_sl(s, V2_SE, 0, 32), mpt_sl(x, V2R_FXE, 32, 32));
        let k = v2r_ld(x, V2R_FXE, 8);
        store8(s + 64, V2Kind.Node);
        store8(s + 65, k & 255);
        store8(s + 66, 1);
        pf_w32(s, V2_SE, 68, v2r_ld(x, V2R_FXE, 24) & 0xFFFFFFFF);
        v2_lv_put(v2r_ld(x, V2R_FXE, 0) & 0xFFFF, k & 7, v2r_ld(x, V2R_FXE, 16) & 0xFFFFFF, s);
        v2_rehash = wadd(v2_rehash, 1);
        i = i + 1;
    }
    v2r_nfx = 0;
    return 0;
}

// Summary p of level k of trie t recomputed from its 16 children (level
// k + 1, final): v2_fix itself for fewer than two, else its branch queued
// (v2_fix's payload, written into the message scratch) to be hashed with
// the level's others.
fn v2r_fix1(t: u64, k: u64, p: u64) -> u64 {
    if k >= V2_DMAX || p >= 16777216 || t >= V2_TCAP {
        return v2r_halt(V2R_HALT);
    }
    let kids = v2r_kids(t, k + 1, p);
    let m = 0;
    let cnt = 0;
    let c = 0;
    while c < 16 fuel 16 {
        let ch = mpt_sl(kids, 1280, c * V2_SE, V2_SE);
        if v2_s_kind(ch) != V2Kind.Empty {
            m = wadd(m, 1);
            cnt = wadd(cnt, v2_s_cnt(ch));
        }
        c = c + 1;
    }
    if m < 2 {
        return v2_fix(t, k, p);
    }
    if v2r_nfx >= V2R_CH || v2r_nk >= V2R_CH {
        v2r_fix_drain();
    }
    let at = v2r_nm;
    if v2r_mg == 0 || at > V2R_MB640 || v2r_nk >= V2R_CH || v2r_nfx >= V2R_CH {
        return v2r_halt(V2R_HALT + 5);
    }
    let mg = mpt_sl(v2r_mg, V2R_MB, at, 640);
    let o = 3;
    let c2 = 0;
    while c2 < 16 fuel 16 {
        if o > 560 {
            return v2r_halt(V2R_HALT + 7);
        }
        let ch2 = mpt_sl(kids, 1280, c2 * V2_SE, V2_SE);
        if v2_s_kind(ch2) != V2Kind.Empty && load8(ch2 + 66) == 0 {
            v2_lazy(t, k + 1, p * 16 + c2);
        }
        let rl = v2_sref(ch2, k + 1, mpt_sl(mg, 640, o, 33), 0);
        if rl > 33 {
            return v2r_halt(V2R_HALT + 7);
        }
        o = o + rl;
        c2 = c2 + 1;
    }
    if o > 600 {
        return v2r_halt(V2R_HALT + 7);
    }
    store8(mg + o, 0x80);
    o = o + 1;
    if o > 639 || o < 4 {
        return v2r_halt(V2R_HALT + 7);
    }
    let pl = o - 3;
    let s = 2;
    if pl < 56 {
        store8(mg + 2, 0xc0 + pl);
    } else if pl < 256 {
        store8(mg + 1, 0xf8);
        store8(mg + 2, pl);
        s = 1;
    } else {
        store8(mg, 0xf9);
        store8(mg + 1, pl >> 8);
        store8(mg + 2, pl & 255);
        s = 0;
    }
    let x = v2r_fxp(v2r_nfx);
    v2r_st(x, V2R_FXE, 0, t);
    v2r_st(x, V2R_FXE, 8, k);
    v2r_st(x, V2R_FXE, 16, p);
    v2r_st(x, V2R_FXE, 24, cnt);
    let nf = v2r_nfx;
    let nk = v2r_nk;
    if nf >= V2R_CH || nk >= V2R_CH || at > V2R_MB640 || o > 639 || s > 2 || o < 4 {
        return v2r_halt(V2R_HALT + 5);
    }
    v2r_nfx = nf + 1;
    v2r_nm = at + o;
    let a2 = at + s;
    let n2 = o - s;
    let dst = x + 32;
    if v2r_mg == 0 {
        return v2r_halt(V2R_HALT + 5);
    }
    let sl = mpt_sl(v2r_mg, V2R_MB, a2, n2);
    v2r_kset(nk, sl, n2, dst);
    v2r_nk = nk + 1;
    return 0;
}

// The summaries above the dirty buckets, level by level, deepest first,
// every level's branches over all the tries in one keccak256_many call
// (more past V2R_CH): of the storage tries of owner groups [0, v2r_ng)
// (acct 0), or of the account trie and jobs [0, v2r_nj) (acct 1). The
// same summaries as v2_trie_update's v2_fix calls: a level reads only the
// one below it, which the previous pass finished.
fn v2r_fix_all(acct: u64) -> u64 {
    v2r_bsetup();
    v2r_nfx = 0;
    v2r_nk = 0;
    v2r_nm = 0;
    let k = V2_DMAX;
    let it = 0;
    while k > 0 && it < 7 fuel 7 {
        it = it + 1;
        k = k - 1;
        let ng = v2r_ng;
        if acct == 1 {
            ng = 1;
        }
        let g = 0;
        while g < ng && g < V2R_GCAP fuel V2R_GCAP {
            let t = 0;
            let j0 = 0;
            let j1 = v2r_nj;
            if acct == 0 {
                let ge = v2r_gp(g);
                t = pf_r64(ge, V2R_GE, 8);
                j0 = pf_r64(ge, V2R_GE, 24);
                j1 = pf_r64(ge, V2R_GE, 32);
            }
            if t != V2_NONE && t < V2_TCAP {
                let d = v2_tr_d(v2_trp(t));
                if d > k && d <= V2_DMAX {
                    let sh2 = 4 * (d - k);
                    let last = V2_NONE;
                    let q = j0;
                    while q < j1 && q < V2R_JCAP fuel V2R_JCAP {
                        let p = (pf_r64(v2r_jp(q), V2R_JE, 24) & 0xFFFFFF) >> sh2;
                        if p != last {
                            v2r_fix1(t, k, p);
                            last = p;
                        }
                        q = q + 1;
                    }
                }
            }
            g = g + 1;
        }
        v2r_fix_drain();
    }
    return 0;
}

// Every storage root into the staged accounts, then the account trie's
// root to out, as v2_root_pending's serial loops: 0, or 8 for slots of an
// account that does not exist after the batch.
@span(out, 32) fn v2r_roots(out: u64) -> u64 {
    let t0 = v2r_ns();
    let rc = v2r_roots1(out);
    v2r_trt = wadd(v2r_trt, wsub(v2r_ns(), t0));
    return rc;
}

@span(out, 32) fn v2r_roots1(out: u64) -> u64 {
    let tp = v2r_ns();
    v2r_begin();
    v2r_plan_storage();
    v2r_tpl = wadd(v2r_tpl, wsub(v2r_ns(), tp));
    v2r_round();
    let ta = v2r_ns();
    let g = 0;
    while g < v2r_ng && g < V2R_GCAP fuel V2R_GCAP {
        let ge = v2r_gp(g);
        let t = pf_r64(ge, V2R_GE, 8);
        if t != V2_NONE {
            v2r_apply_buckets(t, pf_r64(ge, V2R_GE, 24), pf_r64(ge, V2R_GE, 32));
        }
        g = g + 1;
    }
    v2r_fix_all(0);
    g = 0;
    while g < v2r_ng && g < V2R_GCAP fuel V2R_GCAP {
        let ge2 = v2r_gp(g);
        let a2 = v2_sap(pf_r64(ge2, V2R_GE, 0));
        let t2 = pf_r64(ge2, V2R_GE, 8);
        let sr = mpt_sl(a2, V2_SAE, 176, 32);
        if t2 != V2_NONE {
            v2_sroot(v2_sp(t2, 0, 0), sr);
            pf_w64(a2, V2_SAE, 232, v2_s_cnt(v2_sp(t2, 0, 0)));
            pf_w64(a2, V2_SAE, 240, 0);
        } else {
            let o = v2r_op(pf_r64(ge2, V2R_GE, 24));
            rlp_copy_from(sr, 32, 0, o, V2R_OE, 16, 32);
            pf_w64(a2, V2_SAE, 232, pf_r64(o, V2R_OE, 8));
            pf_w64(a2, V2_SAE, 240, 1);
        }
        pf_w64(a2, V2_SAE, 208, 1);
        if pf_r64(a2, V2_SAE, 216) == 0 && v2_eq32(sr, bufaddr(v2_eroot)) == 0 {
            v2r_end();
            return 8;
        }
        g = g + 1;
    }
    v2r_ta = wadd(v2r_ta, wsub(v2r_ns(), ta));
    v2f_sroots();
    // the account trie
    v2r_nj = 0;
    v2r_nl = 0;
    v2r_nr = 0;
    let zero = bufaddr(v2_key2);
    std_bytes_zero32(zero);
    if v2_tr_d(v2_trp(0)) >= 1 {
        v2r_plan_trie(0, 1, zero, 0, v2_nsa);
        v2r_round();
        v2r_apply_buckets(0, 0, v2r_nj);
        v2r_fix_all(1);
        v2_sroot(v2_sp(0, 0, 0), out);
    } else {
        let jw = v2r_job(1, V2Idx.Fa, 0, 0, zero, 0);
        v2r_take(jw, v2_accts_lr(0, v2_nsa));
        if v2r_overlay(jw, V2Idx.Fa, zero, 0, 18446744073709551615) == 0 {
            v2r_refs(jw, V2Idx.Fa, zero, 0, 18446744073709551615);
        }
        v2r_round();
        let o2 = v2r_op(jw);
        v2_acct_n = pf_r64(o2, V2R_OE, 8);
        rlp_copy_from(out, 32, 0, o2, V2R_OE, 16, 32);
    }
    v2r_end();
    return 0;
}

// Counters for the drivers: rounds, jobs, workers lost, workers forked,
// workers running (4); this process's ns in its shares (5), planning (6),
// builds (7), applying (8), keccak256_many (9) and its messages (10), and in
// v2r_roots (11).
@total fn v2r_stat(i: u64) -> u64 {
    if i == 0 {
        return v2r_rounds;
    }
    if i == 1 {
        return v2r_jobs;
    }
    if i == 2 {
        return v2r_lost;
    }
    if i == 3 {
        return v2r_forks;
    }
    if i == 5 {
        return v2r_tg;
    }
    if i == 6 {
        return v2r_tpl;
    }
    if i == 7 {
        return v2r_tb;
    }
    if i == 8 {
        return v2r_ta;
    }
    if i == 9 {
        return v2r_th;
    }
    if i == 11 {
        return v2r_trt;
    }
    if i == 10 {
        return v2r_nh;
    }
    return v2r_live;
}


// --- bucket records: merges that take r3's summaries (docs/engine/r3.md) -------
// Under given roots (store/v2_wal.tl v2_finalize_given) a merge re-roots
// its layers over the pages, and rebuilding every dirty bucket from its
// leaves was half of a merge's cost. r3 (store/r3.tl) hands v2, per
// finalized block, a record per bucket of a v2 trie (D >= 1) the block's
// writes touched: that bucket's summary in the block's post-state, in
// v2's own layout (V2F_RE, r3's R3_BKE, the layout of v2g_export's V2K_SE
// entry and V2_VE value):
//   0 st u64 (0 the account trie, 1 a storage trie) | 8 D u64 (the depth
//   it was made for) | 16 b u64 (the bucket: the keys' first D nibbles) |
//   24 owner 32 (keccak(addr), zero for the account trie) | 56 summary 80
//   (V2_SE: EMPTY, LEAF or NODE as v2_build makes it for the bucket's
//   leaves at depth D; a NODE's key need only hold the first lcp nibbles)
//   | 136 value 160 (V2_VE: vlen | value RLP; a LEAF's).
// store/v2_merge.tl's v2g_buckets takes a block's records before its
// finalization (pending, below); the finalization (v2g_bk_final) first
// drops the map's record of every bucket the block's layer touched, then
// keeps the block's own, so a bucket's record is always that of the
// newest finalized block that touched it, or there is none. A record
// whose owner has no trie, or whose D is not the trie's depth, is dropped
// when it is taken. The map (key t << 24 | b: one record per bucket of a
// trie, its block beside it) is private memory: a forked merger inherits
// it at its fork. While a given-roots merge roots (v2f_use), a dirty
// bucket of trie t at depth d takes its record (v2f_get: live, made at d,
// for t's owner, of a block no newer than the merge's newest, v2f_fb)
// instead of a rebuild: v2.tl's serial v2_trie_update installs it
// (v2f_install), store/v2_root.tl's v2r_plan_trie plans it as a reused
// job (kind 2, built by nobody) whose result is the record (v2f_res).
// Everything above the buckets (v2_fix, the storage roots, the account
// trie) runs as before, and the merge's root check against the given root
// still holds every installed hash to account. A bucket without a record
// is rebuilt from its leaves, so records are only ever an optimization.
// Self-check (v2f_chk, every TL_V2_RECHECK-th merge, default 16, at most
// 64, and every merge when store/v2_merge.tl's v2g_selfcheck is 1, as the
// test drivers set it): every dirty bucket is rebuilt and each record that
// would have been installed is compared with the rebuilt summary
// (v2f_check: kind, lcp, cnt; a NODE's hash and the first lcp nibbles of
// its key; a LEAF's key and value); a mismatch halts (V2_HALT + 26). The
// merges between check one in TL_V2_RECHECK of their dirty buckets the
// same way (v2f_samp, drawn afresh each merge from the trie, the bucket and
// the merge's generation), so no merge installs only records it checked
// against r3's own root. v2g_selfcheck 2 (tests of the install path)
// checks none.

const V2F_RE = 296;
const V2F_E = 320;                // an entry: key u64 | block u64 | live u64 | the record (V2F_RE) @24
const V2F_CAP = 1048576;          // the map's entries
const V2F_MB = 335544320;         // V2F_CAP * V2F_E
const V2F_ICAP = 2097152;         // its index: gen << 32 | entry + 1 (linear probing)
const V2F_IB = 16777216;          // V2F_ICAP * 8
const V2F_PCAP = 262144;          // one block's records, pending its finalization
const V2F_PB = 83886080;          // V2F_PCAP * V2F_E
const V2F_DEF = 16;               // merges between full re-roots (TL_V2_RECHECK)

var v2f_m: u64;                   // V2F_MB: the map's entries
var v2f_ix: u64;                  // V2F_IB: its index
var v2f_p: u64;                   // V2F_PB: the pending records
@range(1048577) var v2f_n: u64;
@range(262145) var v2f_np: u64;
var v2f_pblk: u64;                // the block the pending records describe
var v2f_gen: u64;                 // index slots of another generation are empty
// A given-roots merge roots.
machine V2fUse {
    Off, Rooting;
    * -> Off;
    * -> Rooting;
}
var v2f_use: V2fUse;                 // 1 while a given-roots merge roots
var v2f_fb: u64;                  // that merge's newest block
// That merge rebuilds every dirty bucket and checks its record.
machine V2fChk {
    Off, Check;
    * -> Off;
    * -> Check;
}
var v2f_chk: V2fChk;                 // 1: that merge rebuilds every dirty bucket and checks its record
var v2f_every: u64;               // TL_V2_RECHECK (0: not read yet)
// Tests' canary (see v2f_canary below).
machine V2fCanary {
    Off, Early, OtherDepth;
    * -> Off;
    * -> Early;
    * -> OtherDepth;
}
var v2f_canary: V2fCanary;              // tests: 1 records enter the map before their block is final and a merge takes records of blocks past its newest, 2 a record of another depth is kept and taken
var v2f_s: [u8; 80];
// counters (this process's; a forked merger's reach the node at its
// adoption: store/v2_merge.tl v2g_adopt)
var v2f_inst: u64;                // records installed
var v2f_cmps: u64;                // records checked against a rebuild
var v2f_mi: u64;                  // the running merge's installs
var v2f_mc: u64;                  // and checks
var v2f_took: u64;                // records kept by finalizations
var v2f_drop: u64;                // records dropped when taken (no trie, another depth)
var v2f_full: u64;                // records dropped: the map full

// A first-use initializer (@once): disk3's block path reaches it
// (store/v2_merge.tl v2g_buckets), and a run path may only allocate there.
// The given-roots map is set up.
machine V2fReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var v2f_ready: V2fReady;

@once fn v2f_init() -> u64 {
    if v2f_ready == V2fReady.Ready {
        return 0;
    }
    v2f_m = mpt_block(V2F_MB, 1);
    v2f_ix = mpt_block(V2F_IB, 1);
    v2f_p = mpt_block(V2F_PB, 1);
    v2f_gen = 1;
    v2f_ready = V2fReady.Ready;
    return 0;
}

@span(return, V2F_E) fn v2f_ep(i: u64) -> u64 {
    if v2f_m == 0 || i >= V2F_CAP {
        exit(V2_HALT);
    }
    return mpt_sl(v2f_m, V2F_MB, i * V2F_E, V2F_E);
}

@span(return, V2F_E) fn v2f_pp(i: u64) -> u64 {
    if v2f_p == 0 || i >= V2F_PCAP {
        exit(V2_HALT);
    }
    return mpt_sl(v2f_p, V2F_PB, i * V2F_E, V2F_E);
}

fn v2f_ixg(s: u64) -> u64 {
    if v2f_ix == 0 || s >= V2F_ICAP {
        exit(V2_HALT);
    }
    return pf_r64(v2f_ix, V2F_IB, s * 8);
}

fn v2f_ixw(s: u64, v: u64) -> u64 {
    if v2f_ix == 0 || s >= V2F_ICAP {
        exit(V2_HALT);
    }
    return pf_w64(v2f_ix, V2F_IB, s * 8, v);
}

@total fn v2f_slot(key: u64) -> u64 {
    return wmul(key, 0x9E3779B97F4A7C15) >> 43;
}

// The map's entry of key, or V2_NONE.
fn v2f_find(key: u64) -> u64 {
    if v2f_n == 0 || v2f_ix == 0 {
        return V2_NONE;
    }
    let s = v2f_slot(key);
    let it = 0;
    while it < V2F_ICAP fuel V2F_ICAP {
        let w = v2f_ixg(s);
        let e1 = w & 0xFFFFFFFF;
        if (w >> 32) != v2f_gen || e1 == 0 {
            return V2_NONE;
        }
        let e = e1 - 1;
        if e < v2f_n && pf_r64(v2f_ep(e), V2F_E, 0) == key {
            return e;
        }
        s = (s + 1) & (V2F_ICAP - 1);
        it = it + 1;
    }
    return V2_NONE;
}

// Entry e of key into the index (key not in it).
fn v2f_ixadd(key: u64, e: u64) -> u64 {
    let s = v2f_slot(key);
    let it = 0;
    while it < V2F_ICAP fuel V2F_ICAP {
        let w = v2f_ixg(s);
        if (w >> 32) != v2f_gen || (w & 0xFFFFFFFF) == 0 {
            v2f_ixw(s, (v2f_gen << 32) | (wadd(e, 1) & 0xFFFFFFFF));
            return 0;
        }
        s = (s + 1) & (V2F_ICAP - 1);
        it = it + 1;
    }
    return v2_halt(V2_HALT + 27);
}

// Every index slot empty: the next generation.
fn v2f_regen() -> u64 {
    if v2f_ix == 0 {
        return 0;
    }
    if v2f_gen >= 0xFFFFFFFE {
        pf_zero(mpt_sl(v2f_ix, V2F_IB, 0, V2F_IB), V2F_IB);
        v2f_gen = 1;
    } else {
        v2f_gen = v2f_gen + 1;
    }
    return 0;
}

// The map without the records of blocks <= after (and the dropped ones).
fn v2f_keep_after(after: u64) -> u64 {
    if v2f_n == 0 {
        return 0;
    }
    let n = v2f_n;
    let k = 0;
    let i = 0;
    while i < n && i < V2F_CAP fuel V2F_CAP {
        let x = v2f_ep(i);
        if pf_r64(x, V2F_E, 16) == 1 && pf_r64(x, V2F_E, 8) > after && k < V2F_CAP {
            if k != i {
                rlp_copy_from(v2f_ep(k), V2F_E, 0, x, V2F_E, 0, V2F_E);
            }
            k = k + 1;
        }
        i = i + 1;
    }
    v2f_n = k;
    v2f_regen();
    let j = 0;
    while j < k && j < V2F_CAP fuel V2F_CAP {
        v2f_ixadd(pf_r64(v2f_ep(j), V2F_E, 0), j);
        j = j + 1;
    }
    return 0;
}

// No record and nothing pending (an open, a settle: recovery and the
// settle's merges re-root from the leaves).
fn v2f_clear() -> u64 {
    v2f_n = 0;
    v2f_np = 0;
    v2f_regen();
    return 0;
}

// The map's record of key dropped.
fn v2f_kill(key: u64) -> u64 {
    let e = v2f_find(key);
    if e != V2_NONE {
        pf_w64(v2f_ep(e), V2F_E, 16, 0);
    }
    return 0;
}

// The pending records' keys as a set (v2g_bk_final): a bucket the
// finalized layer touched whose record is pending takes that record at the
// flush, which replaces the map's entry of its key as a kill would drop it,
// so only the keys with no pending record are killed (each kill a probe of
// the 16 MiB index and a read of its 335 MB entry: two misses). Open
// addressing over V2F_PSN slots, a slot of another generation empty.
const V2F_PSN = 524288;           // 2 * V2F_PCAP
var v2f_psk: [u64; 524288];       // key
var v2f_psg: [u64; 524288];       // generation
var v2f_psgen: u64;
var v2f_psn: u64;                 // keys in the set (0: empty)
var v2f_skip: u64;                // kills the set saved

// The set holds the pending keys of block (none when the pending records
// are another block's).
fn v2f_ps_build(block: u64) -> u64 {
    v2f_psgen = wadd(v2f_psgen, 1);
    v2f_psn = 0;
    if v2f_np == 0 || v2f_pblk != block {
        return 0;
    }
    let i = 0;
    while i < v2f_np && i < V2F_PCAP fuel V2F_PCAP {
        let key = pf_r64(v2f_pp(i), V2F_E, 0);
        let h = v2f_slot(key) & (V2F_PSN - 1);
        let it = 0;
        while it < V2F_PSN && v2f_psg[h] == v2f_psgen && v2f_psk[h] != key fuel V2F_PSN {
            h = (h + 1) & (V2F_PSN - 1);
            it = it + 1;
        }
        v2f_psk[h] = key;
        v2f_psg[h] = v2f_psgen;
        v2f_psn = wadd(v2f_psn, 1);
        i = i + 1;
    }
    return 0;
}

// 1 when key is in the set.
fn v2f_ps_has(key: u64) -> u64 {
    if v2f_psn == 0 {
        return 0;
    }
    let h = v2f_slot(key) & (V2F_PSN - 1);
    let it = 0;
    while it < V2F_PSN && v2f_psg[h] == v2f_psgen fuel V2F_PSN {
        if v2f_psk[h] == key {
            return 1;
        }
        h = (h + 1) & (V2F_PSN - 1);
        it = it + 1;
    }
    return 0;
}

// v2f_kill of key unless its pending record replaces the entry at the
// flush.
fn v2f_kill_np(key: u64) -> u64 {
    if v2f_ps_has(key) == 1 {
        v2f_skip = wadd(v2f_skip, 1);
        return 0;
    }
    return v2f_kill(key);
}

// Pending entry x (key, block, record) into the map, replacing its key's.
@span(x, V2F_E) fn v2f_put(x: u64) -> u64 {
    let key = pf_r64(x, V2F_E, 0);
    let e = v2f_find(key);
    if e == V2_NONE {
        if v2f_n >= V2F_CAP {
            v2f_keep_after(0);
        }
        if v2f_n >= V2F_CAP {
            v2f_full = wadd(v2f_full, 1);
            return 0;
        }
        e = v2f_n;
        v2f_n = e + 1;
        v2f_ixadd(key, e);
    }
    rlp_copy_from(v2f_ep(e), V2F_E, 0, x, V2F_E, 0, V2F_E);
    pf_w64(v2f_ep(e), V2F_E, 16, 1);
    v2f_took = wadd(v2f_took, 1);
    return 0;
}

// The pending records of block into the map (its finalization). Each put
// probes the index and reads its entry, two cache misses at random: the
// index slot of the record 16 ahead and the entry of the one 8 ahead are
// prefetched (the pending records themselves are read in order).
fn v2f_flush(block: u64) -> u64 {
    if v2f_np != 0 && v2f_pblk == block {
        let i = 0;
        while i < v2f_np && i < V2F_PCAP fuel V2F_PCAP {
            if v2f_ix != 0 && v2f_m != 0 {
                let a = i + 16;
                if a < v2f_np && a < V2F_PCAP {
                    prefetch(wadd(v2f_ix, v2f_slot(pf_r64(v2f_pp(a), V2F_E, 0)) << 3));
                }
                let b = i + 8;
                if b < v2f_np && b < V2F_PCAP {
                    let w = v2f_ixg(v2f_slot(pf_r64(v2f_pp(b), V2F_E, 0)));
                    let e1 = w & 0xFFFFFFFF;
                    if (w >> 32) == v2f_gen && e1 != 0 && e1 <= V2F_CAP {
                        prefetch(wadd(v2f_m, (e1 - 1) * V2F_E));
                    }
                }
            }
            v2f_put(v2f_pp(i));
            i = i + 1;
        }
    }
    v2f_np = 0;
    return 0;
}

// Record r (V2F_RE) of block, pending: 0 kept, 1 dropped (its owner has
// no trie, or the trie is at another depth), 2 out of range (st, D, b, or
// the summary's kind, lcp or value length).
@span(r, V2F_RE) fn v2f_take(block: u64, r: u64) -> u64 {
    let st = pf_r64(r, V2F_RE, 0);
    let d = pf_r64(r, V2F_RE, 8);
    let b = pf_r64(r, V2F_RE, 16);
    if st > 1 || d < 1 || d > V2_DMAX || b >= v2_p16(d) {
        return 2;
    }
    let s = mpt_sl(r, V2F_RE, 56, V2_SE);
    let kind = v2_s_kind(s);
    let lcp = v2_s_lcp(s);
    if kind > V2Kind.Node || (kind == V2Kind.Leaf && (lcp != 64 || pf_r64(r, V2F_RE, 136) > V2_VMAX)) || (kind == V2Kind.Node && (lcp < d || lcp > 63)) {
        return 2;
    }
    let t = 0;
    if st == 1 {
        t = v2_trie_find(mpt_sl(r, V2F_RE, 24, 32));
        if t == V2_NONE || t == 0 {
            v2f_drop = wadd(v2f_drop, 1);
            return 1;
        }
    }
    if t >= V2_TCAP || (v2_tr_d(v2_trp(t)) != d && v2f_canary != V2fCanary.OtherDepth) {
        v2f_drop = wadd(v2f_drop, 1);
        return 1;
    }
    if v2f_np >= V2F_PCAP {
        return 2;
    }
    let x = v2f_pp(v2f_np);
    pf_w64(x, V2F_E, 0, (t << 24) | (b & 0xFFFFFF));
    pf_w64(x, V2F_E, 8, block);
    pf_w64(x, V2F_E, 16, 1);
    rlp_copy_from(x, V2F_E, 24, r, V2F_RE, 0, V2F_RE);
    v2f_np = v2f_np + 1;
    return 0;
}

// The record bucket b of trie t (at depth d, its current one) takes in
// this merge's root, or V2_NONE.
fn v2f_get(t: u64, d: u64, b: u64) -> u64 {
    if v2f_use == V2fUse.Off || v2f_n == 0 || t >= V2_TCAP || b > 0xFFFFFF {
        return V2_NONE;
    }
    let e = v2f_find((t << 24) | b);
    if e == V2_NONE {
        return V2_NONE;
    }
    let x = v2f_ep(e);
    if pf_r64(x, V2F_E, 16) != 1 || (pf_r64(x, V2F_E, 8) > v2f_fb && v2f_canary != V2fCanary.Early) {
        return V2_NONE;
    }
    if pf_r64(x, V2F_E, 32) != d && v2f_canary != V2fCanary.OtherDepth {
        return V2_NONE;
    }
    let r = v2_trp(t);
    if pf_r64(r, V2_TRE, 80) != 1 || v2_eq32(r, mpt_sl(x, V2F_E, 48, 32)) == 0 {
        return V2_NONE;
    }
    return e;
}

// Entry e's summary, its value slot word cleared (a LEAF's value is the
// record's), into s.
@span(s, V2_SE) fn v2f_sum(e: u64, s: u64) -> u64 {
    v2_s_cp(s, mpt_sl(v2f_ep(e), V2F_E, 80, V2_SE));
    pf_w64(s, V2_SE, 72, 0);
    pf_w8(s, V2_SE, 66, 1);
    return 0;
}

// Record e installed as summary b of level d of trie t (v2.tl's
// v2_trie_update): a LEAF takes a value slot.
fn v2f_install(t: u64, d: u64, b: u64, e: u64) -> u64 {
    let s = bufaddr(v2f_s);
    v2f_sum(e, s);
    if v2_s_kind(s) == V2Kind.Leaf {
        let vi = v2_valloc();
        rlp_copy_from(v2_vp(vi), V2_VE, 0, v2f_ep(e), V2F_E, 160, V2_VE);
        pf_w64(s, V2_SE, 72, vi);
    }
    v2_lv_put(t, d, b, s);
    v2f_mark(t);
    v2f_inst = wadd(v2f_inst, 1);
    v2f_mi = wadd(v2f_mi, 1);
    return 0;
}

// Record e as a reused job's result o (V2R_OE: summary @48, value @128).
@span(o, V2R_OE) fn v2f_res(t: u64, e: u64, o: u64) -> u64 {
    v2f_mark(t);
    v2f_sum(e, mpt_sl(o, V2R_OE, 48, V2_SE));
    rlp_copy_from(o, V2R_OE, 128, v2f_ep(e), V2F_E, 160, V2_VE);
    v2f_inst = wadd(v2f_inst, 1);
    v2f_mi = wadd(v2f_mi, 1);
    return 0;
}

// Self-check: record e against the summary s rebuilt from the leaves
// (kind, lcp, cnt; a NODE's hash and the first lcp nibbles of its key, a
// LEAF's key; its value: v2f_checkv); halts (V2_HALT + 26) unless they
// agree.
@span(s, V2_SE) fn v2f_check(e: u64, s: u64) -> u64 {
    let x = v2f_ep(e);
    let rs = mpt_sl(x, V2F_E, 80, V2_SE);
    let kind = v2_s_kind(s);
    let ok = 1;
    if v2_s_kind(rs) != kind {
        ok = 0;
    } else if kind != V2Kind.Empty {
        let lcp = v2_s_lcp(s);
        if v2_s_lcp(rs) != lcp || v2_s_cnt(rs) != v2_s_cnt(s) {
            ok = 0;
        } else if kind == V2Kind.Leaf {
            if v2_eq32(mpt_sl(rs, V2_SE, 32, 32), mpt_sl(s, V2_SE, 32, 32)) == 0 {
                ok = 0;
            }
        } else if v2_eq32(mpt_sl(rs, V2_SE, 0, 32), mpt_sl(s, V2_SE, 0, 32)) == 0 {
            ok = 0;
        } else {
            let rk = mpt_sl(rs, V2_SE, 32, 32);
            let sk = mpt_sl(s, V2_SE, 32, 32);
            let q = 0;
            while q < lcp && q < 64 fuel 64 {
                if pf_nib(rk, q) != pf_nib(sk, q) {
                    ok = 0;
                }
                q = q + 1;
            }
        }
    }
    v2f_cmps = wadd(v2f_cmps, 1);
    v2f_mc = wadd(v2f_mc, 1);
    if ok == 0 {
        v2f_say_bad(e, s, 0);
        return v2_halt(V2_HALT + 26);
    }
    return 0;
}

// The self-check's mismatch, one line before its halt: the record's key
// (trie << 24 | bucket), its block, depth and bucket, the merge's newest
// finalized block, then kind / lcp / count and the first 8 bytes of the
// hash and of the key, the record's and then the rebuilt summary's (what =
// 0 a summary, 1 a leaf's value).
var v2f_m_bad: [u8; 40] = "v2f: bucket record mismatch what=";
var v2f_m_sp: [u8; 4] = " ";

@span(s, V2_SE) fn v2f_say_bad(e: u64, s: u64, what: u64) -> u64 {
    let x = v2f_ep(e);
    let rs = mpt_sl(x, V2F_E, 80, V2_SE);
    flush();
    let i = 0;
    while i < 40 && v2f_m_bad[i] != 0 fuel 40 {
        put(v2f_m_bad[i]);
        i = i + 1;
    }
    put_num(what);
    v2f_say_w(pf_r64(x, V2F_E, 0));
    v2f_say_w(pf_r64(x, V2F_E, 8));
    v2f_say_w(pf_r64(x, V2F_E, 32));
    v2f_say_w(pf_r64(x, V2F_E, 40));
    v2f_say_w(v2f_fb);
    v2f_say_w(v2_s_kind(rs));
    v2f_say_w(v2_s_lcp(rs));
    v2f_say_w(v2_s_cnt(rs));
    v2f_say_w(bswap(pf_r64(rs, V2_SE, 0)));
    v2f_say_w(bswap(pf_r64(rs, V2_SE, 32)));
    v2f_say_w(v2_s_kind(s));
    v2f_say_w(v2_s_lcp(s));
    v2f_say_w(v2_s_cnt(s));
    v2f_say_w(bswap(pf_r64(s, V2_SE, 0)));
    v2f_say_w(bswap(pf_r64(s, V2_SE, 32)));
    put(10);
    flush();
    return 0;
}

@total fn v2f_say_w(v: u64) -> u64 {
    put(32);
    put_num(v);
    return 0;
}

// Self-check of a LEAF's value: record e's against vp's (V2_VE).
@span(vp, V2_VE) fn v2f_checkv(e: u64, vp: u64) -> u64 {
    let x = v2f_ep(e);
    let vl = pf_r64(vp, V2_VE, 0);
    let ok = 1;
    if vl > V2_VMAX || pf_r64(x, V2F_E, 160) != vl {
        ok = 0;
    } else {
        let i = 0;
        while i < vl && i < V2_VMAX fuel V2_VMAX {
            if pf_r8(x, V2F_E, 168 + i) != pf_r8(vp, V2_VE, 8 + i) {
                ok = 0;
            }
            i = i + 1;
        }
    }
    if ok == 0 {
        v2f_say_bad(e, mpt_sl(x, V2F_E, 80, V2_SE), 1);
        return v2_halt(V2_HALT + 26);
    }
    return 0;
}

// Merges between full re-roots: TL_V2_RECHECK (1..64), read once.
fn v2f_recheck() -> u64 {
    if v2f_every == 0 {
        v2f_every = v2r_envv(2, V2F_DEF, 1, 64);
    }
    return v2f_every;
}

// 1 when bucket b of trie t is rebuilt and its record checked in a merge
// that installs records (the sample between full checks: 1 in
// TL_V2_RECHECK buckets, drawn afresh each merge). The merge's serial
// planner (v2.tl) and its batched one (v2r_plan_trie, v2r_apply_bucket)
// draw the same buckets.
var v2f_nsamp: u64;               // buckets the sample rebuilt and checked
// A merge samples, or not (v2g_selfcheck 2).
machine V2fSamp {
    Sample, NoSample;
    * -> Sample;
    * -> NoSample;
}
var v2f_sampoff: V2fSamp;             // 1: no sample (store/v2_merge.tl v2g_selfcheck 2, set at each merge's start)

fn v2f_samp(t: u64, b: u64) -> u64 {
    if v2f_sampoff == V2fSamp.NoSample {
        return 0;
    }
    let n = v2f_recheck();
    if n <= 1 {
        return 1;
    }
    let h = wmul(((t << 24) | (b & 0xFFFFFF)) ^ wmul(wadd(v2_gen, 1), 0x9E3779B97F4A7C15), 0xBF58476D1CE4E5B9);
    h = h ^ (h >> 31);
    if h % n == 0 {
        return 1;
    }
    return 0;
}

// Counters for the drivers: 0 installed, 1 checked, 2 kept by
// finalizations, 3 dropped when taken, 4 dropped with the map full, 5 the
// map's entries, 6 account buckets rebuilt for a storage root not given.
@total fn v2f_stat(i: u64) -> u64 {
    if i == 0 {
        return v2f_inst;
    }
    if i == 1 {
        return v2f_cmps;
    }
    if i == 2 {
        return v2f_took;
    }
    if i == 3 {
        return v2f_drop;
    }
    if i == 4 {
        return v2f_full;
    }
    if i == 6 {
        return v2f_unk;
    }
    return v2f_n;
}


// --- storage roots under installed records --------------------------------------
// A record installed in the account trie commits to its accounts' storage
// roots as r3 had them; the storage roots the merge writes into the
// account pages are its own, from the storage tries' summaries, records
// included. So every staged account whose storage trie took a record is
// held to the storage root its newest merged layer was given (v2f_note):
// another one halts (V2_HALT + 23: the layers do not make the given
// state), and with that root unknown (a layer's zero root) the account's
// bucket of the account trie takes no record, so it is rebuilt from the
// leaves and the root check covers that storage root.
const V2F_SRE = 40;               // per staged account: given storage root 32 | the merge's serial when known
const V2F_SRB = 10485760;         // V2_SACAP * V2F_SRE
var v2f_sr: u64;
var v2f_tt: u64;                  // V2_TCAP bytes: 1 a storage trie took a record in this merge
var v2f_serial: u64;
var v2f_ms: Len;                  // storage-trie records this merge installed
var v2f_unk: u64;                 // account buckets rebuilt: a storage root under records not given

@span(return, V2F_SRE) fn v2f_srp(i: u64) -> u64 {
    if v2f_sr == 0 || i >= V2_SACAP {
        exit(V2_HALT);
    }
    return mpt_sl(v2f_sr, V2F_SRB, i * V2F_SRE, V2F_SRE);
}

// The storage-root table and the tries' marks, once (disk3's block path
// reaches a merge's start: a run path allocates only in @once regions).
// The sample roots are set up.
machine V2fSrReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var v2f_srready: V2fSrReady;

@once fn v2f_sr_init() -> u64 {
    if v2f_srready == V2fSrReady.Ready {
        return 0;
    }
    v2f_sr = mpt_block(V2F_SRB, 1);
    v2f_tt = mpt_block(V2_TCAP, 1);
    v2f_srready = V2fSrReady.Ready;
    return 0;
}

// A merge's start (store/v2_merge.tl v2g_flat_begin, with records).
fn v2f_merge_start() -> u64 {
    v2f_sr_init();
    if v2f_tt == 0 {
        exit(V2_HALT);
    }
    pf_zero(mpt_sl(v2f_tt, V2_TCAP, 0, V2_TCAP), V2_TCAP);
    v2f_serial = wadd(v2f_serial, 1);
    if v2f_serial == 0 {
        v2f_serial = 1;
    }
    v2f_ms = 0;
    return 0;
}

// Trie t took a record.
fn v2f_mark(t: u64) -> u64 {
    if t != 0 && t < V2_TCAP && v2f_tt != 0 {
        pf_w8(mpt_sl(v2f_tt, V2_TCAP, 0, V2_TCAP), V2_TCAP, t, 1);
        v2f_ms = wadd(v2f_ms, 1);
    }
    return 0;
}

// A merged layer's account record ar (PF_AR, staged by v2m_plan): its
// given storage root, newest layer last.
@span(ar, PF_AR) fn v2f_note(ar: u64) -> u64 {
    if v2f_use == V2fUse.Off || v2f_sr == 0 {
        return 0;
    }
    let ai = v2_sa_find(mpt_sl(ar, PF_AR, 0, 32));
    if ai == V2_NONE || ai >= V2_SACAP {
        return 0;
    }
    let g = v2f_srp(ai);
    pf_w64(g, V2F_SRE, 32, 0);
    if (pf_r8(ar, PF_AR, 72) & 2) == 0 {
        std_bytes_cp32(mpt_sl(g, V2F_SRE, 0, 32), bufaddr(v2_eroot));
        pf_w64(g, V2F_SRE, 32, v2f_serial);
    } else if v2_z32(mpt_sl(ar, PF_AR, 112, 32)) == 0 {
        rlp_copy_from(g, V2F_SRE, 0, ar, PF_AR, 112, 32);
        pf_w64(g, V2F_SRE, 32, v2f_serial);
    }
    return 0;
}

// After the storage roots of a merge's root, before its account trie (see
// above).
fn v2f_sroots() -> u64 {
    if v2f_use == V2fUse.Off || v2f_ms == 0 || v2f_tt == 0 {
        return 0;
    }
    let d0 = v2_tr_d(v2_trp(0));
    let q = 0;
    while q < v2_nsa && q < V2_SACAP fuel V2_SACAP {
        let a = v2_sap(q);
        if pf_r64(a, V2_SAE, 216) == 1 && (pf_r64(a, V2_SAE, 64) & V2_OP_WIPE) == 0 {
            let t = v2_trie_find(mpt_sl(a, V2_SAE, 32, 32));
            if t != V2_NONE && t < V2_TCAP && pf_r8(mpt_sl(v2f_tt, V2_TCAP, 0, V2_TCAP), V2_TCAP, t) == 1 {
                let g = v2f_srp(q);
                if pf_r64(g, V2F_SRE, 32) == v2f_serial {
                    if v2_eq32(mpt_sl(a, V2_SAE, 176, 32), mpt_sl(g, V2F_SRE, 0, 32)) == 0 {
                        flush();
                        return v2_halt(V2_HALT + 23);
                    }
                } else if d0 >= 1 && d0 <= V2_DMAX {
                    v2f_kill(v2_k8(mpt_sl(a, V2_SAE, 32, 8)) >> (64 - 4 * d0));
                    v2f_unk = wadd(v2f_unk, 1);
                }
            }
        }
        q = q + 1;
    }
    return 0;
}

