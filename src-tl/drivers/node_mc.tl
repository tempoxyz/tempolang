// Node-level consensus model check (src-tl/tests/node_mc.files): the real
// node/voter.tl hooks over the real block import (node/import.tl, the
// state, execution), and the real node/pipe_cand.tl and node/pipe_glue.tl
// under a file seam that keeps JOURNAL.cand in memory and records each
// write, truncate and fdatasync, so a crash can be replayed at every point.
// Every case runs in a process forked from a pristine node (anchored at
// the fixture's block 0, nothing else held): a restart is a fresh fork,
// which keeps only what the seam made durable. The work is split over N
// worker processes (online CPUs, at most NM_MAXW; argument 2 sets N); the
// counts it reports do not depend on N.
//
// usage: node_mc [depth] [workers] < tests/node_mc/chain3.txt
//   (blocks 0..2 of tests/node/val_full's devnet, genesis alloc first)
//
// P1 (#119) certify: over every sequence of at most depth (default 5) hook
// calls from {block arrives, node_verify, node_certify} x {b1, b2 (child of
// b1), x1 (b1 with its state root changed: invalid)}, after each answer:
//   - node_certify(d) = 1 only for a valid d that this incarnation
//     verified: a node_verify of d or of a descendant answered 1 before,
//     or this certify call verified it (vt_n_valid moved);
//   - node_certify(d) of a held d whose ancestors are held decides: 1 for
//     a valid d, 0 for x1, never 2 (#119: a held block, never verified,
//     answered pending forever); of a d not held, 2;
//   - node_verify(d) = 1 only for a valid d, and decides when d and its
//     ancestors are held.
// A restart drops all of voter.tl's memory (none of it is durable) and the
// voter's journaled notarize vote only removes node_verify calls, so the
// restarted node's sequences (certify without verify) are among these.
//
// P3 (the W3 restart) proposals: the voter journals its notarize vote for
// our proposal as soon as node_propose (node/pipe_glue.tl
// vgl_vt_node_propose) returns. In every propose path (plain, pipelined
// with peers, pipelined alone) a run proposes p1, p2 on p1, finalizes both
// and proposes p3 on p2 (JOURNAL.cand emptied first). At every crash point
// (after each write, truncate and fdatasync, before and after each
// journaled vote, after each finalization), for every file the crash can
// leave (the bytes synced, those plus any prefix of the bytes written since
// (cut at every header byte and the body's first, middle and last bytes):
// a power loss; the bytes written: a killed process), a fresh node replays
// the finalized blocks and makes its first propose call (ppc_init restores
// JOURNAL.cand): every block the journal voted for above the tip must then
// be held and verified (VT_VALID). Write, fdatasync and open failures are
// run too and counted apart (io_unkept): pipe_cand gives such a proposal
// to the voter unkept, by design ("node: candidates fail").
//
// Prints "nodemc: ..." (the counts) and "meter: nodemc properties P of 4
// checked, crash points X, cases Y, T s" (P2, catch-up, is cons_fuzz's part
// D; P4, the F line after the commit, is node/val_glue.tl's and needs the
// whole validator: neither is checked here) and exits 1 after a line
// "nodemc: P<n> violated: ..." at a violation.

const NM_MAXW = 64;
const NM_RAW = 1048576;
const NM_FMAX = 65536;            // the in-memory JOURNAL.cand's bytes at most
const NM_WFD = 900;               // the seam's write descriptor
const NM_RFD = 901;               // and its read one

// --- output: the checker's own lines go to the saved stdout -----------------------
var nm_out: u64;                  // the saved stdout (dup); the node's output goes to /dev/null
var nm_ob: [u8; 4096];
@capacity(4096, drop) var nm_on: u64;
var nm_null: [u8; 16] = "/dev/null";

@trusted("write(2) of the first nm_on (at most 4096) bytes of nm_ob to the saved stdout") fn nm_emit() -> u64 {
    if nm_on > 4096 {
        nm_on = 4096;
    }
    syscall6(1, nm_out, bufaddr(nm_ob), nm_on, 0, 0, 0);
    nm_on = 0;
    return 0;
}

fn nm_c(c: u64) -> u64 {
    if nm_on < 4096 {
        nm_ob[nm_on] = c;
        nm_on = nm_on + 1;
    }
    return 0;
}

@trusted("test driver: raw memory and counters of this checker; its buffers are fixed-size globals, arena blocks or nd_shm mappings sized at start") fn nm_n(v: u64) -> u64 {
    let d = 1;
    while d <= v / 10 fuel 20 {
        d = d * 10;
    }
    let i = 0;
    while i < 20 fuel 20 {
        nm_c(48 + (v / d) % 10);
        if d == 1 {
            break;
        }
        d = d / 10;
        i = i + 1;
    }
    return 0;
}

@trusted("test driver: s maps n bytes (its callers pass a string var and its size)") @span(s, n) fn nm_s(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 256 {
        let c = load8(s + i);
        if c == 0 {
            break;
        }
        nm_c(c);
        i = i + 1;
    }
    return 0;
}

@trusted("test driver: d maps 32 bytes") @span(d, 32) fn nm_hex8(d: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        let b = load8(d + i);
        let hi = b >> 4;
        let lo = b & 15;
        if hi < 10 { nm_c(48 + hi); } else { nm_c(87 + hi); }
        if lo < 10 { nm_c(48 + lo); } else { nm_c(87 + lo); }
        i = i + 1;
    }
    return 0;
}

@trusted("dup(2) of stdout, then open(2) of the 0-terminated nm_null and dup2(2) of it onto stdout") fn nm_quiet() -> u64 {
    flush();
    nm_out = syscall6(32, 1, 0, 0, 0, 0, 0);
    let fd = syscall6(2, bufaddr(nm_null), 1, 0, 0, 0, 0);
    if fd < 4096 {
        syscall6(33, fd, 1, 0, 0, 0, 0);
    }
    return 0;
}

// --- processes ----------------------------------------------------------------------
var nm_wst: [u8; 16];
@trusted("wait4(2) for pid into the 16-byte nm_wst, again on -EINTR") fn nm_wait(pid: u64) -> u64 {
    store64(bufaddr(nm_wst), 0);
    let i = 0;
    while i < 1048576 fuel 1048576 {
        let r = syscall6(61, pid, bufaddr(nm_wst), 0, 0, 0, 0);
        if r != wsub(0, 4) {
            break;
        }
        i = i + 1;
    }
    let st = load64(bufaddr(nm_wst)) & 65535;
    if (st & 127) != 0 {
        return 200 + (st & 127);        // killed by a signal (a trap: SIGILL is 4)
    }
    return (st >> 8) & 255;
}
fn nm_exit(code: u64) -> u64 {
    syscall6(231, code, 0, 0, 0, 0, 0);
    return 0;
}
var nm_aff: [u8; 128];
@trusted("sched_getaffinity(2) into the 128-byte nm_aff") fn nm_ncpu() -> u64 {
    let r = syscall6(204, 0, 128, bufaddr(nm_aff), 0, 0, 0);
    if r > 128 {
        return 1;
    }
    let n = 0;
    let i = 0;
    while i < 128 fuel 128 {
        let b = nm_aff[i];
        let j = 0;
        while j < 8 fuel 8 {
            n = n + ((b >> j) & 1);
            j = j + 1;
        }
        i = i + 1;
    }
    if n == 0 {
        return 1;
    }
    return n;
}
var nm_tsb: [u8; 16];
@trusted("clock_gettime(2) CLOCK_MONOTONIC into the 16-byte nm_tsb") fn nm_ms() -> u64 {
    syscall6(228, 1, bufaddr(nm_tsb), 0, 0, 0, 0);
    let b = bufaddr(nm_tsb);
    return wadd(wmul(load64(b), 1000), load64(b + 8) / 1000000);
}

// Violations (nd_shm, 512 bytes per worker): the least key's message
// (P3's keys below P1's), so what is reported does not depend on N.
var nm_vsh: u64;
@trusted("test driver: nm_vsh maps 512 bytes per worker for NM_MAXW workers (nd_shm in main); nm_w < NM_MAXW is checked and nm_on <= 4096 is cut to 496") fn nm_vio(key: u64) -> u64 {
    if key < (1 << 61) {
        nm_add(6, 1);
    } else if key < (1 << 62) {
        nm_add(13, 1);
    } else {
        nm_add(9, 1);
    }
    if nm_w >= NM_MAXW {
        nm_on = 0;
        return 0;
    }
    let a = wadd(nm_vsh, 512 * nm_w);
    if load64(a + 8) == 0 || key < load64(a) {
        let n = nm_on;
        if n > 496 {
            n = 496;
        }
        store64(a, key);
        store64(a + 8, n + 1);
        mem_copy(a + 16, bufaddr(nm_ob), n);
    }
    nm_on = 0;
    return 0;
}
// The least key's message to the saved stdout; 1 when there was one.
@trusted("test driver: nm_vsh as in nm_vio; a stored length is at most 497") fn nm_vio_emit(nw: u64) -> u64 {
    let best = NM_MAXW;
    let w = 0;
    while w < nw && w < NM_MAXW fuel NM_MAXW {
        let a = wadd(nm_vsh, 512 * w);
        if load64(a + 8) != 0 && (best == NM_MAXW || load64(a) < load64(wadd(nm_vsh, 512 * best))) {
            best = w;
        }
        w = w + 1;
    }
    if best == NM_MAXW {
        return 0;
    }
    let a = wadd(nm_vsh, 512 * best);
    let n = load64(a + 8) - 1;
    syscall6(1, nm_out, a + 16, n, 0, 0, 0);
    return 1;
}

// Shared counters (nd_shm), a row of 16 words per worker, summed at the end:
//   1 answers checked  2 crash states  3 restarts  4 io cases  5 io_unkept
//   6 violations  7 P1 sequences  8 crash points  10.. a path's states
var nm_sh: u64;
var nm_w: u64;                    // this process's worker
var nm_pid: [u64; 64];
var nm_parts: u64;               // argument 3: 1 P1, 2 P3, 3 both (the default)
@trusted("test driver: nm_sh maps 16 words per worker for NM_MAXW workers (nd_shm in main); w < NM_MAXW and k < 16 are checked") fn nm_add(k: u64, v: u64) -> u64 {
    if nm_w >= NM_MAXW || k >= 16 {
        return 0;
    }
    let a = wadd(nm_sh, 8 * (16 * nm_w + k));
    store64(a, wadd(load64(a), v));
    return 0;
}
@trusted("test driver: as nm_add") fn nm_get(k: u64) -> u64 {
    if nm_w >= NM_MAXW || k >= 16 {
        return 0;
    }
    return load64(wadd(nm_sh, 8 * (16 * nm_w + k)));
}
@trusted("test driver: as nm_add") fn nm_sum(k: u64, nw: u64) -> u64 {
    let t = 0;
    let w = 0;
    while w < nw && w < NM_MAXW fuel NM_MAXW {
        t = wadd(t, load64(wadd(nm_sh, 8 * (16 * w + k))));
        w = w + 1;
    }
    return t;
}

// --- the file seam: JOURNAL.cand in memory ------------------------------------------
// nm_f/nm_fn: the file as the process sees it (the page cache); nm_d/nm_dn:
// what fdatasync made durable. Each operation is a crash point (nm_cp).
var nm_f: [u8; NM_FMAX];
var nm_fn: u64;
var nm_d: [u8; NM_FMAX];
var nm_dn: u64;
var nm_rpos: u64;
var nm_ops: u64;                  // operations so far in this run
var nm_failop: u64;               // the operation (1-based) that fails, 0 none
var nm_rec: u64;                  // 1: record crash states (a P3 run)

const NM_OP_WRITE = 2;
const NM_OP_TRUNC = 3;
const NM_OP_SYNC = 4;
const NM_OP_VOTE0 = 5;            // node_propose returned, the vote not journaled yet
const NM_OP_VOTE = 6;             // the voter journaled its notarize vote
const NM_OP_FIN = 7;              // a finalization

fn nm_failing() -> u64 {
    nm_ops = wadd(nm_ops, 1);
    if nm_failop != 0 && nm_ops == nm_failop {
        return 1;
    }
    return 0;
}

fn sys_open(path: u64, flags: u64, mode: u64) -> u64 {
    if nm_failing() == 1 {
        return wsub(0, 5);
    }
    if (flags & 3) != 0 {
        return NM_WFD;
    }
    nm_rpos = 0;
    return NM_RFD;
}
fn sys_close(fd: u64) -> u64 {
    return 0;
}
@trusted("test driver: the seam: addr maps n bytes (the pipe_cand header and block); n <= NM_FMAX - nm_fn is checked") fn sys_write_all(fd: u64, addr: u64, n: u64) -> u64 {
    if fd != NM_WFD || nm_failing() == 1 || n > NM_FMAX - nm_fn {
        return 1;
    }
    mem_copy(bufaddr(nm_f) + nm_fn, addr, n);
    nm_fn = nm_fn + n;
    nm_cp(NM_OP_WRITE);
    return 0;
}
@trusted("test driver: nm_fn <= NM_FMAX") fn dkx_fdatasync(fd: u64) -> u64 {
    if nm_failing() == 1 {
        return wsub(0, 5);
    }
    mem_copy(bufaddr(nm_d), bufaddr(nm_f), nm_fn);
    nm_dn = nm_fn;
    nm_cp(NM_OP_SYNC);
    return 0;
}
fn bs_sys_end(fd: u64) -> u64 {
    return nm_fn;
}
fn bs_sys_trunc(fd: u64, off: u64) -> u64 {
    if nm_failing() == 1 {
        return wsub(0, 5);
    }
    if off < nm_fn {
        nm_fn = off;
    }
    nm_cp(NM_OP_TRUNC);
    return 0;
}
@trusted("test driver: buf maps n bytes (the pipe_cand header and block buffers); nm_rpos + n <= nm_fn is checked") fn sk_read_exact(fd: u64, buf: u64, n: u64, ms: u64) -> u64 {
    if fd != NM_RFD || nm_rpos > nm_fn || n > nm_fn - nm_rpos {
        return 1;
    }
    mem_copy(buf, bufaddr(nm_f) + nm_rpos, n);
    nm_rpos = nm_rpos + n;
    return 0;
}

// net/bstore.tl's record checksum (FNV-1a 64), which pipe_cand's header uses.
const BS_FNV0 = 14695981039346656037;
@trusted("test driver: a maps n bytes") @span(a, n) fn bs_fnv(h: u64, a: u64, n: u64) -> u64 {
    let x = h;
    let i = 0;
    while i < n fuel 4294967296 {
        x = wmul(x ^ load8(a + i), 1099511628211);
        i = i + 1;
    }
    return x;
}
@trusted("test driver: s maps sn bytes; the loop stays below sn") @span(s, sn) fn ep_strlen(s: u64, sn: u64) -> u64 {
    let n = 0;
    while n < 4096 && n < sn fuel 4096 {
        if load8(s + n) == 0 {
            return n;
        }
        n = n + 1;
    }
    return n;
}

// --- what pipe_cand and pipe_glue take from the validator (stubs) --------------------
var vg_m_node: [u8; 16] = "node:";
fn vga_puts(s: u64, n: u64) -> u64 { return 0; }
const VD_JCAP = 4096;
var vd_jbuf: [u8; 4096] = "/nodemc/JOURNAL";
var vd_n: u64;
var vd_dlog: [u8; 64];
var vd_dlogn: u64;
var vg_block_ms: u64;
var vg_spec: u64;
fn vg_kv(k: u64, kn: u64, v: u64) -> u64 { return 0; }
@span(digest, 32) fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return vt_node_block(digest, bytes, len);
}
// node/pipe.tl: the pipelined build is the plain one here (what pipe_glue
// and pipe_cand do around it is what is checked)
var pp_on: u64;
var pp_tok: [u64; 1];
var pp_n_fresh: u64;
var pp_n_pre: u64;
var pp_n_reexec: u64;
var pp_n_drop: u64;
var pp_n_idle: u64;
var pp_n_local: u64;
var pp_last_piped: u64;
var pp_last_pre_ms: u64;
var pp_last_wait_us: u64;
var pp_last_seal_us: u64;
var pp_last_nt: u64;
var pp_last_full: u64;
var pp_n_empty: u64;
var pp_why: u64;
var pp_xok: u64;
var pp_c_sel: u64;
var pp_c_exe: u64;
var pp_c_dfr: u64;
var pp_c_psl: u64;
var pp_c_call: u64;
var pp_n_hx: u64;
fn pp_init() -> u64 { return 0; }
fn pp_flush() -> u64 { return 0; }
fn pp_pend_ms() -> u64 { return 0; }
fn pp_pend_full() -> u64 { return 0; }
var nm_xb: u64;
@trusted("test driver: an 8 MiB arena block, n is PPC_BMAX (8 MiB) at most") @span(return, n) fn pp_xbytes(n: u64) -> u64 {
    if nm_xb == 0 {
        nm_xb = rt_alloc(8388608);
    }
    return nm_xb;
}
@span(parent, 32, out, 32) fn pp_xpropose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return vt_node_propose(parent, view, ts_ms, out);
}
@span(parent, 32, out, 32) fn pp_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return vt_node_propose(parent, view, ts_ms, out);
}

// STATE_FILES=full s generated seam (node/sources.sh): tl-exec runs on the full
// state, where absent accounts are known absent.
fn sf_exec_full() -> u64 {
    na_full_state = 1;
    return 0;
}

// --- the fixture --------------------------------------------------------------------
var nm_dg: [u8; 96];              // digests: 0 b1, 1 b2, 2 x1
var nm_raw: [u64; 3];
var nm_len: [u64; 3];
var nm_g: [u8; 32];               // block 0 (the tip)
var nm_bh: [u8; 32];
var nm_pa: [u8; 32];
var nm_pb: [u8; 32];
var nm_num: u64;

@trusted("test driver: raw memory and counters of this checker; its buffers are fixed-size globals, arena blocks or nd_shm mappings sized at start") @grant(decode) fn nm_load() -> u64 {
    read_in();
    let pcb = rt_alloc(1048576);
    let rawb = rt_alloc(NM_RAW);
    let chain = 4217;
    let inited = 0;
    let it = 0;
    while it < 100000000 fuel 100000000 {
        it = it + 1;
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' {
            chain = get_dec();
        } else if tag == 'B' {
            if inited == 0 {
                imp_init(chain);
                vt_init();
                inited = 1;
            }
            nm_num = get_dec();
            get_hex(bufaddr(nm_bh), 64);
            get_dec();
            prestate_reset();
        } else if tag == 'A' {
            get_hex(bufaddr(nm_pa), 64);
            get_hex(bufaddr(nm_pb), 64);
            let pnonce = get_dec();
            let cl = get_hex(pcb, 1048576);
            prestate_account(bufaddr(nm_pa), bufaddr(nm_pb), pnonce, pcb, cl);
        } else if tag == 'S' {
            get_hex(bufaddr(nm_pa), 64);
            get_hex(bufaddr(nm_pb), 64);
            get_hex(pcb, 1048576);
            prestate_slot(bufaddr(nm_pa), bufaddr(nm_pb), pcb);
        } else if tag == 'R' {
            let n = get_hex(rawb, NM_RAW);
            if n > NM_RAW {
                return 0;
            }
            if nm_num == 0 {
                if vt_anchor(rawb, n) != 0 {
                    return 0;
                }
                mem_copy(bufaddr(nm_g), bufaddr(nm_bh), 32);
            } else if nm_num <= 2 {
                let k = nm_num - 1;
                let b = rt_alloc(n + 64);
                mem_copy(b, rawb, n);
                nm_raw[k] = b;
                nm_len[k] = n;
                mem_copy(bufaddr(nm_dg) + 32 * k, bufaddr(nm_bh), 32);
            }
        } else {
            skip_line();
        }
    }
    if nm_raw[0] == 0 || nm_raw[1] == 0 || vt_have_tip == 0 {
        return 0;
    }
    // x1: b1 with a state root byte changed (its digest: its own header's hash)
    let n1 = nm_len[0];
    let x = rt_alloc(n1 + 64);
    mem_copy(x, nm_raw[0], n1);
    if vt_decode(x, n1) != 0 {
        return 0;
    }
    let so = pool_o(fld(imp_inner(fld(0, 0)), I_STATE_ROOT));
    if so < x || so - x >= n1 {
        return 0;
    }
    store8(so, load8(so) ^ 0x40);
    if vt_decode(x, n1) != 0 {
        return 0;
    }
    mem_copy(bufaddr(nm_dg) + 64, bufaddr(imp_hash), 32);
    nm_raw[2] = x;
    nm_len[2] = n1;
    return 1;
}

@span(return, 32) fn nm_d32(k: u64) -> u64 {
    if k >= 3 {
        rt_fatal(70);
    }
    return bufaddr(nm_dg) + 32 * k;
}
// The block's parent: b2's is b1, the others' the tip.
@span(return, 32) fn nm_par(k: u64) -> u64 {
    if k == 1 {
        return nm_d32(0);
    }
    return bufaddr(nm_g);
}
// k and its ancestors above the tip, as a mask of blocks
fn nm_anc(k: u64) -> u64 {
    if k == 1 {
        return 3;
    }
    return 1 << k;
}
fn nm_valid(k: u64) -> u64 {
    if k < 2 {
        return 1;
    }
    return 0;
}

// --- P1: certify over every hook sequence ------------------------------------------------
var p1_depth: u64;
var p1_seq: [u64; 16];
var p1_held: u64;                 // blocks whose bytes arrived
var p1_ver: u64;                  // verified in this incarnation (closed over ancestors)
var p1_k: [u8; 8] = "bvc";
var p1_nm: [u8; 8] = "12x";

fn p1_trace(n: u64) -> u64 {
    let i = 0;
    while i < n && i < 16 fuel 16 {
        let e = p1_seq[i];
        nm_c(32);
        nm_c(p1_k[e % 3]);
        nm_c(p1_nm[(e / 3) % 3]);
        i = i + 1;
    }
    return 0;
}

var p1_m1: [u8; 64] = "nodemc: P1 violated: ";
var p1_m2: [u8; 64] = " answered ";
var p1_m3: [u8; 64] = " after";
var p1_m4: [u8; 64] = " (b: arrives, v: verify, c: certify)";
fn p1_bad(why: u64, e: u64, r: u64, n: u64) -> u64 {
    nm_s(bufaddr(p1_m1), 64);
    nm_s(why, 64);
    nm_c(58);
    nm_c(32);
    nm_c(p1_k[e % 3]);
    nm_c(p1_nm[(e / 3) % 3]);
    nm_s(bufaddr(p1_m2), 64);
    nm_n(r);
    nm_s(bufaddr(p1_m3), 64);
    p1_trace(n);
    nm_s(bufaddr(p1_m4), 64);
    nm_c(10);
    nm_vio(p1_key(n));
    nm_exit(1);
    return 0;
}

// A P1 sequence's order among violations: shorter first, then by its calls.
fn p1_key(n: u64) -> u64 {
    let k = n;
    let i = 0;
    while i < 15 fuel 15 {
        let e = 0;
        if i < n {
            e = p1_seq[i] + 1;
        }
        k = wadd(wmul(k, 10), e);
        i = i + 1;
    }
    return wadd(k, 1 << 62);
}
var p1_w1: [u8; 64] = "certified a block this node never verified";
var p1_w2: [u8; 64] = "certified an invalid block";
var p1_w3: [u8; 64] = "certify of a held block did not decide";
var p1_w4: [u8; 64] = "certify of a block not held did not answer pending";
var p1_w5: [u8; 64] = "verify accepted an invalid block";
var p1_w6: [u8; 64] = "verify of a held block did not decide";

// Event e (block e / 3; kind e % 3: arrives, verify, certify) as the n-th call.
fn p1_step(e: u64, n: u64) -> u64 {
    let k = (e / 3) % 3;
    let kind = e % 3;
    let d = nm_d32(k);
    let am = nm_anc(k);
    let anc_held = 0;
    if (p1_held & am) == am {
        anc_held = 1;
    }
    if kind == 0 {
        vt_node_block(d, nm_raw[k], nm_len[k]);
        p1_held = p1_held | (1 << k);
        return 0;
    }
    nm_add(1, 1);
    if kind == 1 {
        let r = vt_node_verify(nm_par(k), d);
        if r == 1 && nm_valid(k) == 0 {
            p1_bad(bufaddr(p1_w5), e, r, n);
        }
        if r == 2 && anc_held == 1 {
            p1_bad(bufaddr(p1_w6), e, r, n);
        }
        if r == 1 {
            p1_ver = p1_ver | am;
        }
        return 0;
    }
    let v0 = vt_n_valid;
    let r = vt_node_certify(d);
    let inner = 0;
    if vt_n_valid != v0 {
        inner = 1;
    }
    if r == 1 {
        if nm_valid(k) == 0 {
            p1_bad(bufaddr(p1_w2), e, r, n);
        }
        if (p1_ver & (1 << k)) == 0 && inner == 0 {
            p1_bad(bufaddr(p1_w1), e, r, n);
        }
        if inner == 1 {
            p1_ver = p1_ver | am;
        }
    }
    if (p1_held & (1 << k)) == 0 {
        if r != 2 {
            p1_bad(bufaddr(p1_w4), e, r, n);
        }
    } else if anc_held == 1 {
        if r != nm_valid(k) {
            p1_bad(bufaddr(p1_w3), e, r, n);
        }
    }
    return 0;
}

// Every continuation of a sequence of n calls (this process holds its state).
// The search, without recursion: a process takes the calls at its depth
// in turn, each in a forked child that makes the call and then goes on as
// the next depth's process (so a child's continuation is its own loop).
// The worker's own process (depth 0) takes the first calls e with
// e % nw == w and returns; every other process exits. 0, or 1 at a
// violation or a trap (its line printed).
var p1_mt: [u8; 64] = "nodemc: P1 trapped (signal ";
@trusted("test driver: raw memory and counters of this checker; its buffers are fixed-size globals, arena blocks or nd_shm mappings sized at start") fn p1_worker(w: u64, nw: u64) -> u64 {
    let n = 0;
    let e = 0;
    let mine = 0;                 // 1 in a child (exits instead of returning)
    let it = 0;
    while it < 1024 fuel 1024 {
        it = it + 1;
        if e >= 9 || n >= p1_depth {
            if mine == 1 {
                nm_exit(0);
            }
            return 0;
        }
        let take = 1;
        // a block arrives once per incarnation (again is a no-op: vt_find)
        if e % 3 == 0 && (p1_held & (1 << (e / 3))) != 0 {
            take = 0;
        }
        if n == 0 && e % nw != w {
            take = 0;
        }
        if take == 1 {
            let pid = nd_fork();
            if pid == 0 {
                nm_add(7, 1);
                if n < 16 {
                    p1_seq[n] = e;
                }
                let k = (e / 3) % 3;
                let had = (p1_held >> k) & 1;
                p1_step(e, n + 1);
                // a call about a block not held changes nothing: no continuation
                if e % 3 != 0 && had == 0 {
                    nm_exit(0);
                }
                mine = 1;
                n = n + 1;
                e = 0;
                continue;
            }
            if pid > 4294967295 {
                if mine == 1 {
                    nm_exit(1);
                }
                return 1;
            }
            let c = nm_wait(pid);
            if c != 0 {
                if c >= 200 {
                    nm_s(bufaddr(p1_mt), 64);
                    nm_n(c - 200);
                    nm_c(41);
                    nm_s(bufaddr(p1_m3), 64);
                    if n < 16 {
                        p1_seq[n] = e;
                    }
                    p1_trace(n + 1);
                    nm_c(10);
                    nm_vio(p1_key(n + 1));
                }
            }
        }
        e = e + 1;
    }
    if mine == 1 {
        nm_exit(1);
    }
    return 1;
}


// --- P3: proposals durable at every crash point ------------------------------------------
// A crash state (P3_SSZ bytes, in this worker's shared p3_st): words 0 the
// operation, 1 the file's bytes, 2 votes journaled, 3 blocks finalized;
// bytes 64..192 the votes' digests; then the file.
const P3_SMAX = 1024;             // crash states per run
const P3_SB = 16384;              // a state's file bytes at most
const P3_HB = 192;
const P3_SSZ = 16576;             // P3_HB + P3_SB
const P3_VMAX = 4;
var p3_st: u64;
@capacity(P3_SMAX, drop) var p3_ns: u64;
var p3_votes: [u8; 128];          // the journal's votes so far
@capacity(P3_VMAX, drop) var p3_nv: u64;
var p3_nf: u64;                   // proposals finalized (p1, then p2)
var p3_fraw: u64;                 // their bytes (shared: written by the run)
var p3_meta: u64;                 // shared: finalized digests (64 bytes), then their lengths

@trusted("test driver: p3_st maps P3_SSZ * P3_SMAX bytes (nd_shm in p3_worker); p3_ns < P3_SMAX and n <= P3_SB are checked, and src maps n bytes") @span(src, n) fn p3_state(op: u64, src: u64, n: u64) -> u64 {
    if nm_rec == 0 || p3_ns >= P3_SMAX || n > P3_SB {
        return 0;
    }
    let s = p3_st + P3_SSZ * p3_ns;
    store64(s, op);
    store64(s + 8, n);
    store64(s + 16, p3_nv);
    store64(s + 24, p3_nf);
    mem_copy(s + 64, bufaddr(p3_votes), 128);
    mem_copy(s + P3_HB, src, n);
    p3_ns = p3_ns + 1;
    nm_add(2, 1);
    return 0;
}

// A crash now. The file it leaves: the durable bytes (nm_d), those plus a
// prefix of the bytes written since when the page cache extends them (cut
// at every byte of the next 64-byte header, then the body's first, middle
// and last bytes), and the page cache (nm_f: a killed process).
@trusted("test driver: nm_f and nm_d map NM_FMAX bytes and nm_fn, nm_dn stay at most NM_FMAX (the seam writes check it)") fn nm_cp(op: u64) -> u64 {
    if nm_rec == 0 {
        return 0;
    }
    nm_add(8, 1);
    let c = 0;
    while c < nm_dn && c < nm_fn && c < NM_FMAX && nm_d[c] == nm_f[c] fuel NM_FMAX {
        c = c + 1;
    }
    p3_state(op, bufaddr(nm_d), nm_dn);
    if c == nm_dn && nm_fn > nm_dn {
        let off = 1;
        let rest = nm_fn - nm_dn;
        while off < rest fuel 4096 {
            p3_state(op, bufaddr(nm_f), nm_dn + off);
            if off < 65 {
                off = off + 1;
            } else if off < 64 + (rest - 64) / 2 {
                off = 64 + (rest - 64) / 2;
            } else if off < rest - 1 {
                off = rest - 1;
            } else {
                off = rest;
            }
        }
    }
    if nm_fn != nm_dn || c != nm_dn {
        p3_state(op, bufaddr(nm_f), nm_fn);
    }
    return 0;
}

var p3_out: [u8; 32];
var p3_par: [u8; 32];
var p3_last: [u8; 32];

// One proposal on p3_par in view: node_propose (asked again when it
// declined after restoring), then the voter's journaled notarize vote.
@trusted("test driver: raw memory and counters of this checker; its buffers are fixed-size globals, arena blocks or nd_shm mappings sized at start") fn p3_propose(view: u64) -> u64 {
    let s = vt_find(bufaddr(p3_par));
    let ts = vt_tip_ms + 500 * view;
    if s < VT_N {
        ts = vt_ms[s] + 500;
    }
    let r = 0;
    let tries = 0;
    while tries < 3 fuel 3 {
        r = vgl_vt_node_propose(bufaddr(p3_par), view, ts, bufaddr(p3_out));
        if r == 1 || vt_propose_code != PPC_E_RESTORED {
            break;
        }
        tries = tries + 1;
    }
    if r != 1 {
        return 0;
    }
    nm_cp(NM_OP_VOTE0);
    if p3_nv < P3_VMAX {
        mem_copy(bufaddr(p3_votes) + 32 * p3_nv, bufaddr(p3_out), 32);
        p3_nv = p3_nv + 1;
    }
    nm_cp(NM_OP_VOTE);
    mem_copy(bufaddr(p3_par), bufaddr(p3_out), 32);
    return 1;
}

@trusted("test driver: p3_meta maps 4096 bytes and p3_fraw NM_RAW * 2 (nd_shm in p3_worker); k < 2 and n <= NM_RAW are checked") fn p3_finalize(k: u64) -> u64 {
    if k >= 2 {
        return 0;
    }
    let d = bufaddr(p3_votes) + 32 * k;
    let s = vt_find(d);
    if s >= VT_N {
        return 0;
    }
    let n = vt_len[s];
    if n > NM_RAW {
        return 0;
    }
    mem_copy(p3_fraw + NM_RAW * k, vt_rawb(s, n), n);
    store64(p3_meta + 64 + 8 * k, n);
    mem_copy(p3_meta + 32 * k, d, 32);
    vt_node_finalized(d, 0, k + 1, 0, 0);
    if vt_have_tip == 0 || mem_eq(bufaddr(vt_tip), d, 32) == 0 {
        return 0;
    }
    p3_nf = k + 1;
    nm_cp(NM_OP_FIN);
    return 1;
}

// The propose path: 0 plain, 1 pipelined with peers, 2 pipelined alone.
fn p3_setup(path: u64) -> u64 {
    pp_on = 0;
    vd_n = 1;
    if path >= 1 {
        pp_on = 1;
    }
    if path == 1 {
        vd_n = 4;
    }
    return 0;
}
fn p3_run(path: u64) -> u64 {
    p3_setup(path);
    nm_rec = 1;
    mem_copy(bufaddr(p3_par), bufaddr(vt_tip), 32);
    if p3_propose(1) == 0 || p3_propose(2) == 0 {
        return 0;
    }
    if p3_finalize(0) == 0 || p3_finalize(1) == 0 {
        return 0;
    }
    if p3_propose(3) == 0 {
        return 0;
    }
    return 1;
}

var p3_m1: [u8; 64] = "nodemc: P3 violated: path ";
var p3_m2: [u8; 64] = " crash state ";
var p3_m2b: [u8; 64] = " after op ";
var p3_m3: [u8; 64] = " file bytes ";
var p3_m4: [u8; 64] = ": the journal voted for ";
var p3_m5: [u8; 64] = ", the restarted node does not hold it verified";
var p3_m6: [u8; 64] = "nodemc: P3 run failed: path ";

// The restart from crash state i: 0 when the node holds, verified, every
// block the journal voted for above its tip.
@trusted("test driver: p3_st maps P3_SSZ * P3_SMAX bytes and i < P3_SMAX (p3_path); p3_meta 4096 bytes, p3_fraw NM_RAW * 2") fn p3_restart(path: u64, i: u64) -> u64 {
    let s = p3_st + P3_SSZ * i;
    let n = load64(s + 8);
    let nv = load64(s + 16);
    let nf = load64(s + 24);
    if n > P3_SB || nv > P3_VMAX || nf > 2 {
        return 9;
    }
    p3_setup(path);
    nm_rec = 0;
    mem_copy(bufaddr(nm_f), s + P3_HB, n);
    nm_fn = n;
    mem_copy(bufaddr(nm_d), bufaddr(nm_f), n);
    nm_dn = n;
    // the finalized blocks, from the block store (taken as durable once
    // finalized: JOURNAL.blocks, vg_store_replay)
    let k = 0;
    while k < nf fuel 2 {
        let d = p3_meta + 32 * k;
        vt_node_block(d, p3_fraw + NM_RAW * k, load64(p3_meta + 64 + 8 * k));
        vt_node_finalized(d, 0, k + 1, 0, 0);
        k = k + 1;
    }
    // the first propose call after the start (ppc_init restores JOURNAL.cand)
    mem_copy(bufaddr(p3_par), bufaddr(vt_tip), 32);
    vgl_vt_node_propose(bufaddr(p3_par), 9, vt_tip_ms + 500, bufaddr(p3_last));
    let j = 0;
    while j < nv fuel P3_VMAX {
        let d = s + 64 + 32 * j;
        let t = vt_find(d);
        let ok = 0;
        if t < VT_N && vt_st[t] == VT_VALID {
            ok = 1;
        }
        // finalized: the replayed tip or below it
        if vt_have_tip == 1 && mem_eq(d, bufaddr(vt_tip), 32) == 1 {
            ok = 1;
        }
        let f = 0;
        while f < nf fuel 2 {
            if mem_eq(d, p3_meta + 32 * f, 32) == 1 {
                ok = 1;
            }
            f = f + 1;
        }
        if ok == 0 {
            nm_s(bufaddr(p3_m1), 64);
            nm_n(path);
            nm_s(bufaddr(p3_m2), 64);
            nm_n(i);
            nm_s(bufaddr(p3_m2b), 64);
            nm_n(load64(s));
            nm_s(bufaddr(p3_m3), 64);
            nm_n(n);
            nm_s(bufaddr(p3_m4), 64);
            nm_c(112);
            nm_n(j + 1);
            nm_c(32);
            nm_hex8(d);
            nm_s(bufaddr(p3_m5), 64);
            nm_c(10);
            nm_vio(path * P3_SMAX + i);
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// The run of path in a child (its crash states into this worker's p3_st);
// then the states i with i % nw == w, each restarted in a child of this
// pristine process.
fn p3_path(path: u64, w: u64, nw: u64) -> u64 {
    let pid = nd_fork();
    if pid == 0 {
        p3_ns = 0;
        let ok = p3_run(path);
        nm_add(10 + path, p3_ns);
        if ok == 0 {
            nm_s(bufaddr(p3_m6), 64);
            nm_n(path);
            nm_c(32);
            nm_n(p3_nv);
            nm_c(32);
            nm_n(p3_nf);
            nm_c(32);
            nm_n(vt_propose_code);
            nm_c(32);
            nm_n(vt_tip_num);
            nm_c(32);
            nm_n(vt_have_tip);
            nm_c(10);
            nm_vio(path * P3_SMAX);
            nm_exit(3);
        }
        nm_exit(0);
    }
    if nm_wait(pid) != 0 {
        return 0;
    }
    let ns = nm_get(10 + path);
    let i = 0;
    while i < ns && i < P3_SMAX fuel P3_SMAX {
        if i % nw == w {
            let c = nd_fork();
            if c == 0 {
                nm_exit(p3_restart(path, i));
            }
            nm_add(3, 1);
            let r = nm_wait(c);
            if r >= 200 {
                nm_s(bufaddr(p3_m6), 64);
                nm_n(path);
                nm_c(32);
                nm_n(i);
                nm_c(32);
                nm_n(r);
                nm_c(10);
                nm_vio(path * P3_SMAX + i);
            }
        }
        i = i + 1;
    }
    return 0;
}

// I/O failures: the run with its op-th seam operation failing; counted in
// io_unkept when a proposal reached the voter with its record not durable.
fn p3_io(path: u64, op: u64) -> u64 {
    let pid = nd_fork();
    if pid == 0 {
        nm_failop = op;
        p3_setup(path);
        nm_rec = 0;
        mem_copy(bufaddr(p3_par), bufaddr(vt_tip), 32);
        let unk = 0;
        let v = 0;
        while v < 2 fuel 2 {
            let d0 = nm_dn;
            if p3_propose(v + 1) == 1 && nm_dn == d0 {
                unk = 1;
            }
            v = v + 1;
        }
        nm_exit(unk);
    }
    let r = nm_wait(pid);
    nm_add(4, 1);
    if r == 1 {
        nm_add(5, 1);
    }
    return 0;
}

fn p3_worker(w: u64, nw: u64) -> u64 {
    p3_st = nd_shm(P3_SSZ * P3_SMAX);
    p3_fraw = nd_shm(NM_RAW * 2);
    p3_meta = nd_shm(4096);
    if p3_st == 0 || p3_fraw == 0 || p3_meta == 0 {
        return 1;
    }
    let path = 0;
    while path < 3 fuel 3 {
        if p3_path(path, w, nw) != 0 {
            return 1;
        }
        // open, then each proposal's two writes and fdatasync
        let op = 1;
        while op <= 7 fuel 7 {
            if (path * 7 + op) % nw == w {
                p3_io(path, op);
            }
            op = op + 1;
        }
        path = path + 1;
    }
    return 0;
}

// --- P2: cons_fuzz's part D, run as a child -------------------------------------------
// With argument 4 (the cons_fuzz binary: tests run it as $B/t_cons_fuzz)
// and 5 (a directory for its block store), cons_fuzz 0 DIR runs part D
// alone (net/resolver.tl's catch-up over every gap x failing-finalization
// case, with its end-state checks: cf_dpre, cf_dpost); P2 holds when its
// summary says sync_stalls 0 and sync_bad 0 (its sync_cases count in the
// cases, its last stderr line is the violation).
var p2_path: [u8; 4096];
var p2_dir: [u8; 4096];
var p2_argv: [u8; 32];
var p2_out: [u8; 65536];
var p2_pfd: [u8; 8];
var p2_k1: [u8; 32] = " sync_cases ";
var p2_k2: [u8; 32] = " sync_stalls 0 ";
var p2_k3: [u8; 32] = " sync_bad 0";
var p2_k4: [u8; 32] = " sync_refused ";
var p2_zero: [u8; 8] = "0";
var p2_cases: u64;
var p2_ref: u64;
var p2_m1: [u8; 64] = "nodemc: P2 violated: ";
var p2_m2: [u8; 64] = "nodemc: P2 not run (cons_fuzz did not start)";
var p2_m3: [u8; 64] = "nodemc: P2 not checked: no cons_fuzz binary";

@trusted("test driver: pipe2(2), fork, dup2(2) and execve(2) of the 0-terminated p2_path with the argv array p2_argv (pointers to p2_path, p2_zero, p2_dir, 0), then read(2) of the child's output into the 65536-byte p2_out and wait4") fn p2_run() -> u64 {
    if syscall6(293, bufaddr(p2_pfd), 0, 0, 0, 0, 0) != 0 {
        return 0;
    }
    let rfd = load64(bufaddr(p2_pfd)) & 4294967295;
    let wfd = load64(bufaddr(p2_pfd)) >> 32;
    let a = bufaddr(p2_argv);
    store64(a, bufaddr(p2_path));
    store64(a + 8, bufaddr(p2_zero));
    store64(a + 16, bufaddr(p2_dir));
    store64(a + 24, 0);
    let pid = nd_fork();
    if pid == 0 {
        syscall6(33, wfd, 1, 0, 0, 0, 0);
        syscall6(33, wfd, 2, 0, 0, 0, 0);
        let nfd = syscall6(2, bufaddr(nm_null), 0, 0, 0, 0, 0);
        if nfd < 4096 {
            syscall6(33, nfd, 0, 0, 0, 0, 0);
        }
        syscall6(59, bufaddr(p2_path), a, 0, 0, 0, 0);
        nm_exit(127);
    }
    syscall6(3, wfd, 0, 0, 0, 0, 0);
    let n = 0;
    let i = 0;
    while i < 1048576 && n < 65535 fuel 1048576 {
        let r = syscall6(0, rfd, bufaddr(p2_out) + n, 65535 - n, 0, 0, 0);
        if r == 0 || r > 65535 {
            break;
        }
        n = n + r;
        i = i + 1;
    }
    syscall6(3, rfd, 0, 0, 0, 0, 0);
    p2_out[n] = 0;
    nm_wait(pid);
    return n;
}

// The offset just past key (kn bytes) in p2_out's n bytes, or 0.
@trusted("test driver: p2_out holds n < 65536 bytes, key kn bytes") fn p2_find(n: u64, key: u64, kn: u64) -> u64 {
    let i = 0;
    while i + kn <= n fuel 65536 {
        if mem_eq(bufaddr(p2_out) + i, key, kn) == 1 {
            return i + kn;
        }
        i = i + 1;
    }
    return 0;
}
@trusted("test driver: p2_out holds 65536 bytes, 0-terminated") fn p2_num(at: u64) -> u64 {
    let v = 0;
    let i = at;
    while i < 65536 && p2_out[i] >= 48 && p2_out[i] <= 57 fuel 32 {
        v = wadd(wmul(v, 10), p2_out[i] - 48);
        i = i + 1;
    }
    return v;
}
// argv 4 into p2_path and argv 5 into p2_dir, 0-terminated: their lengths
// (0 when absent or longer than 4000 bytes).
@trusted("test driver: argv(2) into the 4096-byte p2_path and p2_dir, at most 4000 bytes each") fn p2_args() -> u64 {
    let n = argv(4, p2_path, 0, 4000);
    if n == 0 || n >= 4000 {
        return 0;
    }
    p2_path[n] = 0;
    let m = argv(5, p2_dir, 0, 4000);
    if m == 0 || m >= 4000 {
        return 0;
    }
    p2_dir[m] = 0;
    return m;
}

// 1 when part D ran and held, 0 when it ran and failed (its line in the
// violations), 2 when it was not given or did not start.
@trusted("test driver: p2_dir 4096 bytes, its name at most 4000 + 24") fn p2_check() -> u64 {
    if argc() < 6 {
        return 2;
    }
    let dn = p2_args();
    if dn == 0 {
        return 2;
    }
    // not built (a run of node_mc alone): P2 not checked, said so
    if syscall6(21, bufaddr(p2_path), 1, 0, 0, 0, 0) != 0 {
        nm_s(bufaddr(p2_m3), 64);
        nm_c(10);
        nm_emit();
        return 2;
    }
    // a directory of its own: DIR/nodemc.<pid>
    let d = bufaddr(p2_dir) + dn;
    store8(d, 47);
    store64(d + 1, 13057170432356206);    // "nodemc." and a 0
    let pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    let k = 8;
    let x = pid;
    let m = 1;
    while m <= x / 10 fuel 20 {
        m = m * 10;
    }
    while k < 30 fuel 30 {
        store8(d + k, 48 + (x / m) % 10);
        k = k + 1;
        if m == 1 {
            break;
        }
        m = m / 10;
    }
    store8(d + k, 0);
    syscall6(83, bufaddr(p2_dir), 448, 0, 0, 0, 0);
    let n = p2_run();
    syscall6(84, bufaddr(p2_dir), 0, 0, 0, 0, 0);
    let c = p2_find(n, bufaddr(p2_k1), 12);
    if c == 0 {
        nm_s(bufaddr(p2_m2), 64);
        nm_c(10);
        nm_vio(1 << 61);
        return 2;
    }
    p2_cases = p2_num(c);
    let r = p2_find(n, bufaddr(p2_k4), 14);
    if r != 0 {
        p2_ref = p2_num(r);
    }
    if p2_find(n, bufaddr(p2_k2), 15) != 0 && p2_find(n, bufaddr(p2_k3), 11) != 0 {
        return 1;
    }
    // its first "cons_fuzz: syncmc" or FAIL line
    nm_s(bufaddr(p2_m1), 64);
    let i = 0;
    while i < n fuel 65536 {
        if p2_out[i] == 99 && i + 9 <= n && mem_eq(bufaddr(p2_out) + i, bufaddr(p2_k5), 9) == 1 {
            let j = i;
            while j < n && p2_out[j] != 10 fuel 256 {
                nm_c(p2_out[j]);
                j = j + 1;
            }
            break;
        }
        i = i + 1;
    }
    nm_c(10);
    nm_vio(1 << 61);
    return 0;
}
var p2_k5: [u8; 16] = "cons_fuzz";

var nm_m0: [u8; 64] = "nodemc: fixture not read (blocks 0..2 on stdin)";
var nm_m1: [u8; 64] = "meter: nodemc properties ";
var nm_m2: [u8; 64] = " of 4 checked, crash points ";
var nm_m3: [u8; 64] = ", cases ";
var nm_m4: [u8; 64] = "nodemc: depth ";
var nm_m5: [u8; 64] = " workers ";
var nm_m6: [u8; 64] = " P1 sequences ";
var nm_m7: [u8; 64] = " answers ";
var nm_m8: [u8; 64] = " P3 crash_states ";
var nm_m8b: [u8; 64] = " restarts ";
var nm_m9: [u8; 64] = " io_cases ";
var nm_m10: [u8; 64] = " io_unkept ";
var nm_m12: [u8; 64] = " violations ";
var nm_m13: [u8; 64] = " P2 cases ";
var nm_m14: [u8; 64] = " refused ";

@trusted("test driver: raw memory and counters of this checker; its buffers are fixed-size globals, arena blocks or nd_shm mappings sized at start") fn main() -> u64 {
    let t0 = nm_ms();
    nm_quiet();
    tempo_schemas();
    if_txquiet = 1;
    pr_init();
    mp_enable();
    p1_depth = 5;
    if argc() > 1 {
        p1_depth = na_num(1);
    }
    if p1_depth > 15 {
        p1_depth = 15;
    }
    let nw = nm_ncpu();
    if argc() > 2 && na_num(2) != 0 {
        nw = na_num(2);
    }
    if nw < 1 {
        nw = 1;
    }
    if nw > NM_MAXW - 1 {
        nw = NM_MAXW - 1;
    }
    nm_parts = 3;
    if argc() > 3 {
        nm_parts = na_num(3);
    }
    if nm_load() == 0 {
        nm_s(bufaddr(nm_m0), 64);
        nm_c(10);
        nm_emit();
        return 2;
    }
    nm_sh = nd_shm(8 * 16 * NM_MAXW);
    nm_vsh = nd_shm(512 * NM_MAXW);
    if nm_sh == 0 || nm_vsh == 0 {
        return 2;
    }
    let w = 0;
    while w < nw fuel NM_MAXW {
        let pid = nd_fork();
        if pid == 0 {
            nm_w = w;
            let bad = 0;
            if (nm_parts & 2) != 0 {
                bad = p3_worker(w, nw);
            }
            if bad == 0 && (nm_parts & 1) != 0 {
                bad = p1_worker(w, nw);
            }
            nm_exit(bad);
        }
        nm_pid[w] = pid;
        w = w + 1;
    }
    // P2 in this process (its own row: nm_w = nw) while the workers run
    nm_w = nw;
    let p2 = p2_check();
    let fails = 0;
    w = 0;
    while w < nw fuel NM_MAXW {
        if nm_wait(nm_pid[w]) != 0 {
            fails = fails + 1;
        }
        w = w + 1;
    }
    // every worker runs each path's run (the same crash states): one's count
    let cs = nm_sum(2, nw) / nw;
    let cp = nm_sum(8, nw) / nw;
    let p1c = nm_sum(7, nw);
    let rs = nm_sum(3, nw);
    let props = 0;
    if fails == 0 && (nm_parts & 1) != 0 && nm_sum(9, nw) == 0 {
        props = props + 1;
    }
    if fails == 0 && (nm_parts & 2) != 0 && nm_sum(6, nw) == 0 {
        props = props + 1;
    }
    if p2 == 1 {
        props = props + 1;
    }
    let bad = nm_vio_emit(nw + 1);
    nm_s(bufaddr(nm_m4), 64);
    nm_n(p1_depth);
    nm_s(bufaddr(nm_m5), 64);
    nm_n(nw);
    nm_s(bufaddr(nm_m6), 64);
    nm_n(p1c);
    nm_s(bufaddr(nm_m7), 64);
    nm_n(nm_sum(1, nw));
    nm_s(bufaddr(nm_m8), 64);
    nm_n(cs);
    nm_s(bufaddr(nm_m8b), 64);
    nm_n(rs);
    nm_s(bufaddr(nm_m9), 64);
    nm_n(nm_sum(4, nw));
    nm_s(bufaddr(nm_m10), 64);
    nm_n(nm_sum(5, nw));
    nm_s(bufaddr(nm_m12), 64);
    nm_n(nm_sum(9, nw) + nm_sum(6, nw) + nm_sum(13, nw + 1));
    nm_s(bufaddr(nm_m13), 64);
    nm_n(p2_cases);
    nm_s(bufaddr(nm_m14), 64);
    nm_n(p2_ref);
    nm_c(10);
    nm_emit();
    let ms = nm_ms() - t0;
    nm_s(bufaddr(nm_m1), 64);
    nm_n(props);
    nm_s(bufaddr(nm_m2), 64);
    nm_n(cp);
    nm_s(bufaddr(nm_m3), 64);
    nm_n(p1c + rs + p2_cases);
    nm_c(44);
    nm_c(32);
    nm_n(ms / 1000);
    nm_c(46);
    nm_n((ms / 100) % 10);
    nm_c(32);
    nm_c(115);
    nm_c(10);
    nm_emit();
    if fails != 0 || bad != 0 {
        return 1;
    }
    return 0;
}
