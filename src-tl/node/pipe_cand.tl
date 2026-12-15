// node/pipe_cand.tl: our own proposals made durable before we vote for them
// (PIPE_PROPOSE=1 validators: scripts/node-devnet/build-validator.sh links it
// after node/pipe.tl and the store's pipe_st_*.tl, before node/pipe_glue.tl;
// STATE_FILES=xe validators: before src-tl/xe/xe_glue.tl, whose
// vgl_vt_node_propose keeps every proposal it returns the same way; never
// into the shipped STATE_FILES=full validator).
//
// The bug it closes. The block store (JOURNAL.blocks, net/bstore.tl) holds
// finalized blocks only, while the voter journals its notarize vote for its
// own proposal (consensus/simplex.tl: persist before broadcast) as soon as
// node_propose returns. A validator SIGKILLed between that vote and the
// block's finalization restarts at the block below it (vg_store_replay)
// with a journal that re-forms the notarization of a block nobody holds: a
// lone validator then proposes on it in every later view (PrNoBlock.NoParent, 201)
// forever, as tests/node/pipe_devnet step 4 found with the pipelined
// propose's zero cadence. So vgl_vt_node_propose (node/pipe_glue.tl) gives
// a proposal to the voter only after ppc_keep appended the block's bytes to
// JOURNAL.cand and fdatasync'd them (ppc_voted is @after(ppc_keep): a
// proposal returned before it is kept does not compile, 132), and the first
// vgl_vt_node_propose after a start (ppc_init) feeds every block the file
// holds above the committed tip to the node (node_block) and verifies its
// execution on its parent (vt_node_certify), so the notarized block the
// journal names is held, verified and served again; a call that restored
// one declines (PPC_E_RESTORED) and the voter asks again, now with the
// parent known to node_propose's epoch checks.
//
//
// A proposal that was not kept is declined, never voted: ppc_keep returns
// a PpcKept (1 kept, 0 not) and ppc_voted takes it with @pre(k == 1), so
// the glue must check it (72 otherwise: bugrev/cand_keep_unchecked). A
// failed append (a short or failed write, or a region switch that could
// not carry the kept blocks over, below) is declined (PPC_E_UNKEPT): the
// voter asks again on its next step, and its record goes at the same
// offset with the same sequence number, over the torn one, so a disk that
// filled up for a moment costs a view, not a vote for a block a restart
// could not serve. What leaves the file's contents unknown stops the
// validator (vd_die 65), as the vote journal does after its fdatasync
// (drivers/sx_validator.tl journal_persist, 42): a failed fdatasync (the
// kernel may have dropped the dirty pages and cleared the error, so a
// later fdatasync could succeed with this record's bytes lost and every
// later record behind a torn one), a file that cannot be read or cut at
// the start, and a file or directory that cannot be opened or synced at
// the start (the directory is fsync'd once after the open, so a created
// JOURNAL.cand's entry is durable before its first record is).
//
// JOURNAL.cand (JOURNAL: the validator's journal path, argv 6; no file
// without one), one record per kept block (little-endian words):
//   0 magic   8 block length   16 block number   24 digest[32]
//   56 sequence number   64 FNV-1a 64 of header bytes 0..64 (net/bstore.tl
//   bs_fnv); then the block's bytes (its RLP, as broadcast). The magic is
//   PPC_MAGIC for a proposal kept by ppc_keep, PPC_MAGIC_C for a carried
//   copy (below). The body is not summed: node_block checks
//   keccak(header) == digest and vt_node_certify every root, so a damaged
//   body is never voted on.
// The file is two regions of ppc_fmax bytes (PPC_FMAX: 512 MiB at most in
// all), at offsets 0 and ppc_fmax. Each holds a session: a chain of
// records from the region's start, the sequence number's high 32 bits the
// session's tag and its low ones the record's index (each record its
// predecessor's plus 1), written with pwrite at the chain's end. A file
// written before the regions (one chain from 0, tag 0) reads as region 0's
// session. Every new session takes a tag above every tag the process wrote
// or read, so the region whose first record has the higher tag holds the
// newer session, and a record left by an older session (a lower tag) never
// extends a chain.
// Every kept block above the committed tip is in an in-memory table
// (ppc_td, ppc_tnum; PPC_K entries), filled by the restore and by each
// keep, and the region ppc_keep appends to (ppc_base) holds a durable copy
// of every entry. A keep appends to it while some entry is above the tip
// and the record fits; otherwise it switches regions (ppc_switch): the
// block store made durable (bs_durable: what is at or below the tip is in
// JOURNAL.blocks, on disk) and the entries at or below the tip forgotten
// (ppc_drop, @after(bs_durable)), it writes a carried copy of every entry
// left (their bytes from the voter's slots, in table order: parents first)
// as a new session at the other region's start, fdatasyncs them once, and
// takes that region as its own (a failed write or a carry that cannot be
// made leaves the keeping region as it was), then appends the new proposal
// there (its own fdatasync). The region switched away from is not written
// again until the next switch, which starts only from a region holding
// every entry, so a power loss at any point leaves one region with every
// kept block that may have been voted for:
//   - a session holding a proposal (PPC_MAGIC) holds every entry: that
//     record was written after its carried copies were durable, and every
//     later keep appends to it;
//   - a session of carried copies alone (or a torn first record, or none)
//     is a switch cut short, or one whose first proposal was not kept: the
//     other region, untouched since, still holds every entry (no keep
//     succeeded since, so the table only lost finalized blocks).
// The restore (ppc_restore) reads the newer region's chain; when it holds a
// proposal (or the other region holds no session) it is the file, else the
// other region's chain is read too and that region is the file. Every
// block read above the tip is fed to the node and verified on its parent
// (duplicates are known to node_block and change nothing) and enters the
// table; the keeping region is the file's, its chain's end the append
// offset. Nothing is cut: the bytes after a chain's end are torn or older
// records the next record goes over (a torn header fails its checksum, a
// torn body node_block's digest check, an older record its sequence
// number). A file over 2 * ppc_fmax bytes was never written by this code:
// it is cut to 0. When every entry is finalized the switch carries nothing:
// the new proposal is the other region's first record (the old file's
// emptying, at the same cost: one header, one body, one fdatasync). A
// switch declines the proposal when an entry left the voter's slots
// (vt_find: its bytes are not at hand) or the entries and the proposal do
// not fit in one region (more than ppc_fmax bytes of blocks unfinalized),
// and a keep declines when the table is full: a proposal the file cannot
// keep is never voted, and no kept block above the tip is dropped.
// Prints "node: candidates <records> restored <verified> above <tip> cut
// <bytes>" at the start when the file held any (records: those read,
// restored: of them, newly held above the tip and verified, cut: bytes
// after the chain's end in its region, left in place), and "node:
// candidates fail <code>" when it cannot be opened, read or written (a
// proposal not kept is declined; see above for the failures that stop the
// validator).
//
// Test knob (tests/node/pipe_devnet step 4 at fixed points): with
// TL_PIPE_DIE=<h> and TL_PIPE_DIE_AT=<p>, armed only when JOURNAL.cand was
// empty or absent at the start (a first run: the restart that follows
// finds a record and runs on), ppc_die(p, h) SIGKILLs the validator's
// process group ("node: candidates die <p> <h>" first) at point p:
//   1 block h proposed, not kept yet (no notarize vote for it anywhere)
//   2 block h kept, not returned to the voter (kept, not voted)
//   3 at pp_st_attach(h) (node/pipe.tl pp_attach, just before it, so on
//     every store backend: STATE_FILES=full's fake and disk2, whose sealer
//     may still be rooting h): the pipelined block h's root being attached
//   4 the next proposal's call on parent h while h is not finalized
//     (notarized and voted, not finalized: TL_PIPE_TS ahead of the clock
//     keeps h's certification waiting)
// and TL_PIPE_FAIL=<h> (armed the same way) fails the first append of
// block h as a short write would: its header written, its body not, then
// the failure path (the proposal declined; the voter's next ask keeps it
// over the torn record). tests/node/pipe_devnet KEEP_FAIL=<h> checks that.

@deterministic;

const PPC_HDR = 72;
const PPC_MAGIC = 3622106042521898068;   // "TLPCAND2" little-endian
const PPC_MAGIC_C = 7166750542549650516; // "TLPCANDc": a carried copy
const PPC_BMAX = 16777216;               // net/bstore.tl BS_BMAX (node/propose.tl PR_CAP)
// A region's bytes at most (ppc_fmax's default): 256 MiB, ~40 of a 520k
// bench's ~6 MiB blocks, so a switch (which writes every unfinalized kept
// block again) comes every ~40 proposals. At 32 MiB (to Dec 13 2026) it came
// every few, and its carried copies were as many bytes as the proposals'
// own: 2.9% of the leader's thread at 448k tps (pwrite into JOURNAL.cand),
// 0.2% at 256 MiB. A file written with 32 MiB regions reads as region 0's
// chain only: upgrade a validator stopped at a finalized tip (nothing
// above it kept).
const PPC_FMAX = 268435456;
const PPC_K = 256;                       // kept blocks above the tip at most (VT_N: the slots they are carried from)
const PPC_TD = 8192;                     // PPC_K digests
const PPC_TAG = 4294967296;              // a sequence number's tag unit (its low 32 bits the index)
const PPC_E_RESTORED = 97;               // vt_propose_code: candidates restored in this call, ask again
const PPC_E_UNKEPT = 96;                 // vt_propose_code: the proposal could not be kept, declined

// ppc_init's one-time setup: Cold until ppc_init ran, Ready after.
machine PpcInit {
    Cold, Ready;
    Cold -> Ready;
    Ready -> Ready;
}
var ppc_ready: PpcInit;
var ppc_fd: u64;                         // JOURNAL.cand (O_WRONLY | O_CREAT); 0 none
var ppc_fmax: u64;                       // a region's bytes (PPC_FMAX; a model check sets it smaller)
var ppc_base: u64;                       // the keeping region's offset (0 or ppc_fmax)
var ppc_size: u64;                       // its chain's bytes
var ppc_seq: u64;                        // the sequence number of its next record
var ppc_tag: u64;                        // the next session's tag (above every tag written or read)
var ppc_td: [u8; 8192];                  // the table: kept blocks above the tip, digests
var ppc_tnum: [u64; PPC_K];              // and block numbers
@capacity(PPC_K, drop) var ppc_tn: u64;  // its entries
var ppc_path: [u8; 4112];                // JOURNAL.cand, 0-terminated
var ppc_dir: [u8; 4112];                 // its directory ("." when none), 0-terminated
var ppc_hdr: [u8; 72];                   // the record ppc_put writes
var ppc_rhdr: [u8; 72];                  // the record ppc_chain reads
var ppc_r_end: u64;                      // ppc_chain: the chain's bytes
var ppc_r_seq: u64;                      // the sequence number after its last record
var ppc_r_new: u64;                      // its proposals (PPC_MAGIC records)
var ppc_r_tag: u64;                      // the highest tag read, plus 1
var ppc_n_keep: u64;                     // records appended
var ppc_n_carry: u64;                    // carried copies written
var ppc_n_switch: u64;                   // region switches
var ppc_n_rec: u64;                      // records found at the start
var ppc_n_rest: u64;                     // of them, above the tip and verified
var ppc_n_fail: u64;
var ppc_m: [u8; 16] = " candidates ";
var ppc_m_r: [u8; 16] = " restored ";
var ppc_m_a: [u8; 8] = " above ";
var ppc_m_c: [u8; 8] = " cut ";
var ppc_m_f: [u8; 8] = "fail ";
var ppc_m_d: [u8; 8] = "die ";
var ppc_die_h: u64;                      // TL_PIPE_DIE (armed), 0 off
var ppc_die_p: u64;                      // TL_PIPE_DIE_AT
var ppc_k_dh: [u8; 16] = "TL_PIPE_DIE=";
var ppc_k_dp: [u8; 16] = "TL_PIPE_DIE_AT=";
var ppc_fail_h: u64;                     // TL_PIPE_FAIL (armed), 0 off
var ppc_k_df: [u8; 16] = "TL_PIPE_FAIL=";

// World seam (tl0c/det.tl): the process group's kill.
world pipe_cand_os { spawn: ppc_kill_group; }
@total fn ppc_kill_group() -> u64 {
    return syscall6(62, 0, 9, 0, 0, 0, 0);
}

// The test knob's kill at point p for block num (see above).
fn ppc_die(p: u64, num: u64) -> u64 {
    if ppc_die_h == 0 || ppc_die_p != p || num != ppc_die_h {
        return 0;
    }
    vga_puts(bufaddr(vg_m_node), 16);
    vga_puts(bufaddr(ppc_m), 16);
    vga_puts(bufaddr(ppc_m_d), 8);
    put_num(p);
    put(' ');
    put_num(num);
    put(10);
    flush();
    ppc_kill_group();
    return 0;
}

fn ppc_say_fail(code: u64) -> u64 {
    ppc_n_fail = wadd(ppc_n_fail, 1);
    vga_puts(bufaddr(vg_m_node), 16);
    vga_puts(bufaddr(ppc_m), 16);
    vga_puts(bufaddr(ppc_m_f), 8);
    put_num(code);
    put(10);
    flush();
    return 0;
}

// A failure that leaves JOURNAL.cand's contents unknown (see the header):
// the validator stops.
fn ppc_stop(code: u64) -> ! {
    ppc_say_fail(code);
    vd_die(65);
    return 0;
}

unitless ppc_cut.off "the byte length JOURNAL.cand is cut back to (0: a file this code never wrote), a file size passed to bs_sys_trunc, not a block, log or record offset";

// JOURNAL.cand cut to off bytes, or the validator stops.
fn ppc_cut(off: u64, code: u64) -> u64 {
    if sk_bad(bs_sys_trunc(ppc_fd, off)) {
        ppc_stop(code);
    }
    return 0;
}

// A new session at region base: the next record its first, under a fresh tag.
fn ppc_fresh(base: u64) -> u64 {
    ppc_base = base;
    ppc_size = 0;
    ppc_seq = wmul(ppc_tag, PPC_TAG);
    ppc_tag = wadd(ppc_tag, 1);
    return 0;
}

// 1 when a table entry is above the committed tip (or there is no tip yet).
@total fn ppc_above() -> u64 {
    let i = 0;
    while i < ppc_tn && i < PPC_K fuel PPC_K {
        if vt_have_tip == 0 || ppc_tnum[i] > vt_tip_num {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Block d (number num) into the table: 2 added, 1 there already, 0 full.
@span(d, 32) fn ppc_tadd(d: u64, num: u64) -> u64 {
    let i = 0;
    while i < ppc_tn && i < PPC_K fuel PPC_K {
        if mem_eq(mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32), d, 32) == 1 {
            return 1;
        }
        i = i + 1;
    }
    if ppc_tn >= PPC_K {
        return 0;
    }
    let k = ppc_tn;
    mem_copy(mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, k), 32), d, 32);
    ppc_tnum[k] = num;
    ppc_tn = k + 1;
    return 2;
}

// The directory of ppc_path (its first n bytes) into ppc_dir, "." when it
// names none; then that directory fsync'd, or the validator stops.
fn ppc_sync_dir(n: u64) -> u64 {
    let sl = 4096;               // none
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let c = ppc_path[i];
        ppc_dir[i] = c;
        if c == 47 {
            sl = i;
        }
        i = i + 1;
    }
    if sl == 4096 {
        ppc_dir[0] = 46;
        ppc_dir[1] = 0;
    } else if sl == 0 {
        ppc_dir[1] = 0;
    } else if sl < 4096 {
        ppc_dir[sl] = 0;
    }
    // O_RDONLY | O_DIRECTORY
    let dfd = sys_open(bufaddr(ppc_dir), 65536, 0);
    let bad = sk_bad(dfd);
    if bad == 0 {
        // fdatasync of a directory fd flushes its entries, as fsync does
        bad = sk_bad(dkx_fdatasync(dfd));
        sys_close(dfd);
    }
    if bad {
        ppc_stop(9);
    }
    return 0;
}

// Opens JOURNAL.cand and restores what it holds, once per process: 1 when
// this call restored a block (the caller declines this proposal), else 0.
fn ppc_init() -> u64 {
    if ppc_ready == PpcInit.Ready {
        return 0;
    }
    ppc_ready = PpcInit.Ready;
    if ppc_fmax == 0 || ppc_fmax > PPC_FMAX {
        ppc_fmax = PPC_FMAX;
    }
    let jb = bufaddr(vd_jbuf);
    let n = ep_strlen(jb, VD_JCAP);
    if n == 0 || n > 4096 {
        return 0;
    }
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        ppc_path[i] = load8(jb + i);
        i = i + 1;
    }
    if i > 4096 {
        return 0;
    }
    // ".cand"
    ppc_path[i] = 46;
    ppc_path[i + 1] = 99;
    ppc_path[i + 2] = 97;
    ppc_path[i + 3] = 110;
    ppc_path[i + 4] = 100;
    ppc_path[i + 5] = 0;
    // O_WRONLY | O_CREAT, 0644 (records go at their offsets: pwrite)
    let fd = sys_open(bufaddr(ppc_path), 65, 420);
    if slt(fd, 0) == 1 {
        ppc_stop(1);
        return 0;
    }
    ppc_fd = fd;
    // the file's entry durable (it may have been created just now) before
    // any record in it is
    ppc_sync_dir(i);
    let sz = bs_sys_end(ppc_fd);
    let r = ppc_restore(sz);
    if sz == 0 {
        ppc_die_h = imp_env(bufaddr(ppc_k_dh), 12, 0);
        ppc_die_p = imp_env(bufaddr(ppc_k_dp), 15, 0);
        ppc_fail_h = imp_env(bufaddr(ppc_k_df), 13, 0);
    }
    return r;
}

// 1 when the header at h starts a record (its magic and checksum).
@span(h, 72) fn ppc_hdr_ok(h: u64) -> u64 {
    let mg = mem_ld64(h, 9, 0);
    if mg != PPC_MAGIC && mg != PPC_MAGIC_C {
        return 0;
    }
    if bs_fnv(BS_FNV0, h, 64) != mem_ld64(h, 9, 8) {
        return 0;
    }
    return 1;
}

// The first header of the region at base (file bytes sz) into ppc_rhdr: 1
// when it starts a record, 2 when the seek failed.
fn ppc_peek(rfd: u64, base: u64, sz: u64) -> u64 {
    if sz < PPC_HDR || base > sz - PPC_HDR {
        return 0;
    }
    if sys_seek(rfd, base) != base {
        return 2;
    }
    let h = bufaddr(ppc_rhdr);
    if sk_read_exact(rfd, h, PPC_HDR, 0) != 0 {
        return 0;
    }
    return ppc_hdr_ok(h);
}

// The session of the region at base read in order (file bytes sz): each
// header into ppc_rhdr, each body into the proposer's block buffer
// (node/propose.tl pr_buf, PR_CAP bytes, free before this call's build;
// node_block copies it into a slot): no allocation at run time (tl0 safety
// 61). Each block above the committed tip fed to the node, verified on its
// parent and put in the table. Sets ppc_r_end, ppc_r_seq, ppc_r_new and
// ppc_r_tag; 1 when the seek failed, else 0.
fn ppc_chain(rfd: u64, base: u64, sz: u64) -> u64 {
    ppc_r_end = 0;
    ppc_r_seq = 0;
    ppc_r_new = 0;
    if base >= sz {
        return 0;
    }
    let lim = wadd(base, ppc_fmax);
    if lim > sz {
        lim = sz;
    }
    if sys_seek(rfd, base) != base {
        return 1;
    }
    let bb = mem_sl(pr_bufm(), PR_CAP, 0, PPC_BMAX);
    let h = bufaddr(ppc_rhdr);
    let off = base;
    let nr = 0;
    let k = 0;
    while k < 1048576 fuel 1048576 {
        k = k + 1;
        if off > lim {
            break;
        }
        let rem = lim - off;
        if rem < PPC_HDR {
            break;
        }
        if sk_read_exact(rfd, h, PPC_HDR, 0) != 0 {
            break;
        }
        if ppc_hdr_ok(h) == 0 {
            break;
        }
        let sq = mem_ld64(h, 9, 7);
        if nr > 0 && sq != ppc_r_seq {
            // a torn record, or an older session's after the chain's end
            break;
        }
        let bl = mem_ld64(h, 9, 1);
        let num = mem_ld64(h, 9, 2);
        if bl == 0 || bl > PPC_BMAX || bl > rem - PPC_HDR {
            break;
        }
        let b = mem_sl(bb, PPC_BMAX, 0, bl);
        if sk_read_exact(rfd, b, bl, 0) != 0 {
            break;
        }
        nr = nr + 1;
        ppc_n_rec = wadd(ppc_n_rec, 1);
        ppc_r_seq = wadd(sq, 1);
        let tg = wadd(sq >> 32, 1);
        if tg > ppc_r_tag {
            ppc_r_tag = tg;
        }
        if mem_ld64(h, 9, 0) == PPC_MAGIC {
            ppc_r_new = wadd(ppc_r_new, 1);
        }
        if vt_have_tip == 1 && num > vt_tip_num {
            let d = mem_sl(h, PPC_HDR, 24, 32);
            node_block(d, b, bl);
            vt_node_certify(d);
            let s = vt_find(d);
            if s < VT_N && ppc_tadd(d, num) == 2 && vt_st[s] == VtSt.Valid {
                ppc_n_rest = wadd(ppc_n_rest, 1);
            }
        }
        off = wadd(off, wadd(PPC_HDR, bl));
    }
    ppc_r_end = wsub(off, base);
    return 0;
}

// JOURNAL.cand's regions read once at the start (file bytes sz; see the
// header): the keeping region and its chain's end set, every block above
// the committed tip fed to the node and verified on its parent. 1 when a
// block was restored.
fn ppc_restore(sz: u64) -> u64 {
    ppc_tag = 1;
    if sk_bad(sz) {
        ppc_say_fail(2);
        ppc_fresh(0);
        return 0;
    }
    if sz == 0 {
        ppc_fresh(0);
        return 0;
    }
    if sz > wmul(2, ppc_fmax) {
        // never written this large: start empty
        ppc_cut(0, 3);
        ppc_fresh(0);
        return 0;
    }
    // an open or seek failure (io 1) leaves the regions unknown: the
    // validator stops, as a fresh session could write over a kept block
    let rfd = sys_open(bufaddr(ppc_path), 0, 0);
    let io = slt(rfd, 0);
    let va = 0;
    let ta = 0;
    let vb = 0;
    let tb = 0;
    if io == 0 {
        va = ppc_peek(rfd, 0, sz);
        ta = mem_ld64(bufaddr(ppc_rhdr), 9, 7) >> 32;
        vb = ppc_peek(rfd, ppc_fmax, sz);
        tb = mem_ld64(bufaddr(ppc_rhdr), 9, 7) >> 32;
        if va == 2 || vb == 2 {
            io = 1;
        }
    }
    let nb = 0;                  // the newer region's offset
    let ob = ppc_fmax;           // the other's
    let vo = vb;
    if vb == 1 && (va == 0 || tb > ta) {
        nb = ppc_fmax;
        ob = 0;
        vo = va;
    }
    if io == 0 && va == 0 && vb == 0 {
        sys_close(rfd);
        ppc_fresh(0);
        return 0;
    }
    let base = nb;
    if io == 0 {
        ppc_r_tag = 0;
        io = ppc_chain(rfd, nb, sz);
        if io == 0 && ppc_r_new == 0 && vo == 1 {
            // a switch cut short: the other region holds every kept block
            io = ppc_chain(rfd, ob, sz);
            base = ob;
        }
    }
    if io != 0 {
        ppc_stop(4);
    }
    sys_close(rfd);
    ppc_base = base;
    ppc_size = ppc_r_end;
    ppc_seq = ppc_r_seq;
    ppc_tag = wadd(ppc_r_tag, 1);
    let lim = wadd(base, ppc_fmax);
    if lim > sz {
        lim = sz;
    }
    let cut = 0;
    let e = wadd(base, ppc_size);
    if e < lim {
        cut = lim - e;
    }
    if ppc_size == 0 {
        ppc_fresh(base);
    }
    vga_puts(bufaddr(vg_m_node), 16);
    vga_puts(bufaddr(ppc_m), 16);
    put_num(ppc_n_rec);
    vga_puts(bufaddr(ppc_m_r), 16);
    put_num(ppc_n_rest);
    vga_puts(bufaddr(ppc_m_a), 8);
    put_num(vt_tip_num);
    vga_puts(bufaddr(ppc_m_c), 8);
    put_num(cut);
    put(10);
    flush();
    if ppc_n_rest > 0 {
        return 1;
    }
    return 0;
}

// One record at file offset at: magic mg, the bytes of slot s (bl of them,
// block num, digest d), sequence number sq. 0 written (not synced), 1 not.
@span(d, 32) fn ppc_put(mg: u64, at: u64, s: u64, bl: u64, num: u64, d: u64, sq: u64) -> u64 {
    let h = bufaddr(ppc_hdr);
    mem_st64(h, 9, 0, mg);
    mem_st64(h, 9, 1, bl);
    mem_st64(h, 9, 2, num);
    mem_copy(mem_sl(h, PPC_HDR, 24, 32), d, 32);
    mem_st64(h, 9, 7, sq);
    mem_st64(h, 9, 8, bs_fnv(BS_FNV0, h, 64));
    if sys_pwrite_all(ppc_fd, h, PPC_HDR, at) != 0 {
        return 1;
    }
    if ppc_fail_h != 0 && num == ppc_fail_h {
        // the test knob: this write fails once, its body not written
        ppc_fail_h = 0;
        return 1;
    }
    if sys_pwrite_all(ppc_fd, vt_rawb(s, bl), bl, wadd(at, PPC_HDR)) != 0 {
        return 1;
    }
    return 0;
}

// Our proposal out (its candidate slot's bytes) appended to JOURNAL.cand and
// made durable, before the voter journals its notarize vote for it: what a
// restarted validator's journal voted for, it holds. 1 kept (or no
// journal: a validator without one journals no vote either), 0 not kept
// (the caller declines the proposal: vt_propose_code PPC_E_UNKEPT).
unit PpcKept = ppc_keep;
@span(out, 32) fn ppc_keep(out: u64) -> PpcKept {
    if ppc_fd == 0 {
        return 1;
    }
    if ppcu_nop != 0 {
        // ppc_keep_start's keep in flight finished first (one at most)
        ppcu_finish();
    }
    vt_propose_code = PPC_E_UNKEPT;
    let s = vt_find(out);
    if s >= VT_N {
        return 0;
    }
    let bl = vt_len[s];
    let num = vt_num[s];
    ppc_die(1, num);
    if bl == 0 || bl > PPC_BMAX || wadd(PPC_HDR, bl) > ppc_fmax {
        return 0;
    }
    let rec = wadd(PPC_HDR, bl);
    let sw = 1;                  // ppc_switch's result (1: none needed)
    if ppc_size != 0 && (ppc_above() == 0 || wadd(ppc_size, rec) > ppc_fmax || ppc_tn >= PPC_K) {
        // every record the block store holds durable before the kept
        // copies at or below the tip are forgotten (ppc_drop is
        // @after(bs_durable): those blocks are in JOURNAL.blocks, and on
        // disk), then the rest carried to the other region
        let dr = bs_durable();
        if sk_bad(dr) {
            ppc_stop(11);
        }
        if ppc_drop() == 0 {
            return 0;
        }
        sw = ppc_switch(rec);
        if sw == 0 {
            return 0;
        }
    }
    // a failed fdatasync, of the carried copies (sw 2: no record follows
    // them) or of the record, stops the validator (see the header)
    let code = 12;
    let sq = ppc_seq;
    if sw != 2 {
        if ppc_tn >= PPC_K {
            ppc_say_fail(13);
            return 0;
        }
        if ppc_put(PPC_MAGIC, wadd(ppc_base, ppc_size), s, bl, num, out, sq) != 0 {
            // declined: the next record goes over this one (see the header)
            ppc_say_fail(7);
            return 0;
        }
        code = 0;
        if sk_bad(dkx_fdatasync(ppc_fd)) {
            code = 8;
        }
    }
    if code != 0 {
        ppc_stop(code);
    }
    ppc_size = wadd(ppc_size, rec);
    ppc_seq = wadd(sq, 1);
    ppc_tadd(out, num);
    ppc_n_keep = wadd(ppc_n_keep, 1);
    ppc_die(2, num);
    vt_propose_code = 0;
    return 1;
}

// The table's entries at or below the committed tip forgotten (1): their
// kept copies may go at the next region switch; only after the block store
// is durable (net/bstore.tl bs_durable).
@after(bs_durable) fn ppc_drop() -> u64 {
    let i = 0;
    let j = 0;
    while i < ppc_tn && i < PPC_K fuel PPC_K {
        if vt_have_tip == 0 || ppc_tnum[i] > vt_tip_num {
            if j < i {
                mem_copy(mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, j), 32), mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32), 32);
                ppc_tnum[j] = ppc_tnum[i];
            }
            j = j + 1;
        }
        i = i + 1;
    }
    ppc_tn = j;
    return 1;
}

// The other region taken as the keeping one, a record of rec bytes to
// follow (1): a carried copy of every table entry written as a new session
// at its start and fdatasync'd. 0 (nothing changed but bytes in that
// region, the proposal declined) when an entry is not in the voter's
// slots, they and the record do not fit, or a write failed; 2 when the
// fdatasync failed (ppc_keep stops the validator, code 12).
@after(ppc_drop) fn ppc_switch(rec: u64) -> u64 {
    let nb = 0;
    if ppc_base == 0 {
        nb = ppc_fmax;
    }
    let tot = 0;
    let i = 0;
    while i < ppc_tn && i < PPC_K fuel PPC_K {
        let s = vt_find(mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32));
        if s >= VT_N || vt_len[s] == 0 || vt_len[s] > PPC_BMAX {
            ppc_say_fail(12);
            return 0;
        }
        tot = wadd(tot, wadd(PPC_HDR, vt_len[s]));
        i = i + 1;
    }
    if wadd(tot, rec) > ppc_fmax {
        ppc_say_fail(12);
        return 0;
    }
    let sq = wmul(ppc_tag, PPC_TAG);
    ppc_tag = wadd(ppc_tag, 1);
    let off = 0;
    i = 0;
    while i < ppc_tn && i < PPC_K fuel PPC_K {
        let d = mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32);
        let s = vt_find(d);
        if s >= VT_N {
            return 0;
        }
        let bl = vt_len[s];
        if bl == 0 || bl > PPC_BMAX {
            return 0;
        }
        if ppc_put(PPC_MAGIC_C, wadd(nb, off), s, bl, ppc_tnum[i], d, sq) != 0 {
            ppc_say_fail(7);
            return 0;
        }
        off = wadd(off, wadd(PPC_HDR, bl));
        sq = wadd(sq, 1);
        i = i + 1;
    }
    if off != 0 && sk_bad(dkx_fdatasync(ppc_fd)) {
        // the carried copies' bytes unknown: ppc_keep stops the validator
        return 2;
    }
    ppc_base = nb;
    ppc_size = off;
    ppc_seq = sq;
    ppc_n_carry = wadd(ppc_n_carry, i);
    ppc_n_switch = wadd(ppc_n_switch, 1);
    return 1;
}

// vgl_vt_node_propose's "proposed" (1): only after ppc_keep kept it, with
// its result: a proposal not kept is declined (k 0 does not reach here).
@after(ppc_keep) @pre(k == 1) @total fn ppc_voted(k: PpcKept) -> u64 {
    return 1;
}


// ---- the asynchronous keep (TL_PPC_ASYNC, default on) ----
// node/val_glue.tl's vg_sl_build builds the block of a view this validator
// leads before the view starts and holds it until node_propose takes it
// (vg_sl_take); xe_glue.tl keeps such a block with ppc_keep_start, at the
// build, and vg_sl_take finishes the keep with ppc_keep_wait (through
// vgl_keep_wait) before it gives the block out, so the proposal reaches the
// voter only kept, as with ppc_keep: vg_sl_take returns the held block only
// when ppc_keep_wait returned 1 (ppc_voted_w is @after(ppc_keep_wait)).
// Meanwhile this thread finalizes and admits, while the kernel's io_uring
// workers copy the records into the page cache and make them durable (each
// write IOSQE_ASYNC with RWF_DSYNC: the bytes and what reading them back
// needs, as fdatasync gives them).
// ppc_keep_start decides what ppc_keep decides before its writes (the
// switch, bs_durable, ppc_drop) the same way, at the start; ppc_keep_wait
// records what ppc_keep records after them (the region taken, the chain's
// end and sequence, the table) only once every write completed. One keep
// is in flight at most: ppc_keep and ppc_keep_start finish it first. Its
// writes read the voter's slot buffers until they complete, so vt_keep_slot
// and vt_keep_tip (node/voter.tl: the one place a slot's buffer, or the
// tip's, is written or replaced) wait for them first (vt_io_quiesce, through
// vt_io_fd and vt_io_n).
// The writes go out together, not in order: a power loss may leave any of
// them durable and not the others, as one before ppc_keep's fdatasync may.
// None of them is voted for until all are, and a switch's region is taken
// only when every carried copy in it is durable, so the region switched
// away from still holds every entry until then. A short write, ENOSPC or
// EDQUOT is a failed append (declined, as a failed sys_pwrite_all); any
// other error may be the sync's, which leaves the file's contents unknown
// as a failed fdatasync does: the validator stops. ppc_keep runs instead
// (synchronously) without a ring (its setup failed or TL_PPC_ASYNC=0), for
// more than PPCU_REC records, and when TL_PIPE_FAIL is armed for the block.
const PPCU_N = 64;                       // submission entries
const PPCU_MASK = 63;
const PPCU_CQ_N = 128;
const PPCU_REC = 24;                     // records one keep writes at most
const PPCU_OPS = 48;                     // two writes each: header, body
const PPCU_HB = 1728;                    // PPCU_REC headers of PPC_HDR
const PPCU_SQES_BYTES = 4096;
const PPCU_M32 = 4294967295;
const PPCU_HI32 = 18446744069414584320;
const PPCU_OP_WRITE = 23;                // IORING_OP_WRITE
const PPCU_SQE_ASYNC = 16;               // IOSQE_ASYNC: a worker issues it
const PPCU_DSYNC = 2;                    // RWF_DSYNC
const PPCU_SETUP_SUBMIT_ALL = 128;
const PPCU_SETUP_NO_SQARRAY = 65536;
const PPCU_FEAT_SINGLE_MMAP = 1;
const PPCU_OFF_SQES = 268435456;
const PPCU_ENTER_GETEVENTS = 1;
const PPCU_EINTR = 4;
const PPCU_EAGAIN = 11;
const PPCU_EBUSY = 16;
const PPCU_EINVAL = 22;
const PPCU_ENOSPC = 28;
const PPCU_EDQUOT = 122;

// The ring: not set up yet, up, or off (keeps run ppc_keep).
machine PpcuState {
    Down, Ring, Off;
    Down -> Ring | Off;
    Ring -> Ring;
    Off -> Off;
}
var ppcu_state: PpcuState;
var ppcu_fd: u64;
var ppcu_flags: u64;
var ppcu_ring: u64;
var ppcu_rlen: u64;
var ppcu_sqes: u64;
var ppcu_sq_tail_off: u64;
var ppcu_cq_head_off: u64;
var ppcu_cq_tail_off: u64;
var ppcu_cqes_off: u64;
var ppcu_tail: u64;                      // the SQ tail (u32 counter)
var ppcu_head: u64;                      // the CQ head
var ppcu_p: [u8; 128];                   // struct io_uring_params
var ppcu_key: [u8; 16] = "TL_PPC_ASYNC=";
var ppcu_hdr: [u8; 1728];                // the in-flight records' headers
var ppcu_len: [u64; 48];                 // each write's bytes
var ppcu_res: [u64; 48];                 // and its result (sign-extended)
var ppcu_nop: u64;                       // writes in flight, 0: no keep is
// The keep in flight: its record (slot s, bl bytes, block num, digest,
// sequence number), its switch (sw 1: to region nb, the carried copies
// ncar records of off bytes, the sequence after them csq), the record's
// bytes.
var ppcu_s: u64;
var ppcu_bl: u64;
var ppcu_num: u64;
var ppcu_d: [u8; 32];
var ppcu_sq: u64;
// The keep in flight appends where the chain ends (Stay) or switches
// regions first (Switch: ppc_switch's carried copies, then the record).
machine PpcuSw {
    Stay, Switch;
    * -> Stay;
    * -> Switch;
}
var ppcu_sw: PpcuSw;
var ppcu_nb: u64;
var ppcu_off: u64;
var ppcu_csq: u64;
var ppcu_ncar: u64;
var ppcu_rec: u64;
// ppcu_d's keep was started here (Started) or none was (No); its verdict
// once finished (Kept, else Declined).
machine PpcuMine {
    No, Started;
    * -> No;
    * -> Started;
}
var ppcu_have: PpcuMine;
machine PpcuVerdict {
    Declined, Kept;
    * -> Declined;
    * -> Kept;
}
var ppcu_lastk: PpcuVerdict;
// The workers' CPUs registered (ppcu_sys_aff) once the layout is known.
machine PpcuAff {
    Unset, Done;
    Unset -> Done;
    Done -> Done;
}
var ppcu_aff: PpcuAff;
var ppcu_n_async: u64;                   // keeps started
var ppcu_n_sync: u64;                    // keeps ppc_keep made instead

unitless ppcu_sq_tail_off "a byte offset into the io_uring ring mapping (io_sqring_offsets.tail), not a file, block or log offset";
unitless ppcu_cq_head_off "a byte offset into the io_uring ring mapping (io_cqring_offsets.head), not a file, block or log offset";
unitless ppcu_cq_tail_off "a byte offset into the io_uring ring mapping (io_cqring_offsets.tail), not a file, block or log offset";
unitless ppcu_cqes_off "a byte offset into the io_uring ring mapping (io_cqring_offsets.cqes), not a file, block or log offset";
unitless ppcu_len "each in-flight write's byte count (an SQE's len), not a block or record count";
unitless ppcu_off "the carried copies' bytes in the new region: the JOURNAL.cand offset of the record after them";
unitless ppcu_ld32.off "a byte offset into the io_uring ring mapping";
unitless ppcu_st32.off "a byte offset into the io_uring ring mapping";
unitless ppcu_p32.off "a byte offset into struct io_uring_params";
unitless ppcu_push.off "the JOURNAL.cand file offset a write goes to (an SQE's off)";
unitless ppcu_push.len "a write's byte count (an SQE's len)";

world pipe_cand_ur { disk: ppcu_sys_setup, ppcu_sys_enter, ppcu_map, ppcu_sys_close; spawn: ppcu_sys_aff; }

// io_uring_register(IORING_REGISTER_IOWQ_AFF) of the pool's CPUs (lib/
// layout.tl ly_pm: the allowed CPUs less the hot roles' cores): the
// kernel's workers that copy the records run beside this thread, not on
// its core (they would take its affinity, one CPU when it is pinned).
@trusted("raw syscall: io_uring_register(fd, IORING_REGISTER_IOWQ_AFF, ly_pm, 128): the kernel reads the 128-byte CPU mask ly_pm") fn ppcu_sys_aff(fd: u64) -> u64 {
    return syscall6(427, fd, 17, bufaddr(ly_pm), 128, 0, 0);
}

@total fn ppcu_sys_setup(entries: u64) -> u64 {
    return syscall6(425, entries, bufaddr(ppcu_p), 0, 0, 0, 0);
}

@total fn ppcu_sys_close(fd: u64) -> u64 { return syscall6(3, fd, 0, 0, 0, 0, 0); }

@trusted("raw syscall: io_uring_enter(fd, to_submit, min_complete, flags) with no signal mask; the kernel reads the SQEs ppcu_push wrote and the buffers they name (a header of ppcu_hdr, or a voter slot's bytes that vt_io_quiesce keeps unwritten until the write completes), and writes CQEs into the ring mapping") fn ppcu_sys_enter(fd: u64, sub: u64, minc: u64, fl: u64) -> u64 {
    return syscall6(426, fd, sub, minc, fl, 0, 0);
}

// mmap(MAP_SHARED, read and write) of n bytes of the ring fd at offset
// off: its SQ and CQ rings (off 0) or its SQEs (PPCU_OFF_SQES).
@halts("ring setup: halts (77) when the ring or SQE mmap fails") @span(return, n) fn ppcu_map(fd: u64, n: u64, off: Off) -> u64 {
    let m = syscall6(9, 0, n, 3, 1, fd, off);
    if m > 18446744073709547520 {
        exit(77);
    }
    return m;
}

@trusted("ppcu_ring is 0 or ppcu_map's ppcu_rlen bytes; off % 4 == 0 and off + 8 <= ppcu_rlen checked; halts otherwise") fn ppcu_ld32(off: u64) -> u64 {
    if ppcu_ring == 0 || off % 4 != 0 || off > ppcu_rlen || ppcu_rlen - off < 8 {
        exit(77);
    }
    return load64(ppcu_ring + off) & PPCU_M32;
}

// Stores the u32 v at off (the aligned word that holds it, its other half
// as it was). Called only with no write in flight, so the kernel writes
// none of the ring's words meanwhile (no SQPOLL: the SQ head moves only in
// this thread's io_uring_enter; the CQ tail only as writes complete).
@trusted("ppcu_ring is 0 or ppcu_map's ppcu_rlen bytes; off % 4 == 0 and off + 8 <= ppcu_rlen checked, so the aligned word holding the u32 lies inside; halts otherwise; no write is in flight, so no kernel store races it") fn ppcu_st32(off: u64, v: u64) -> u64 {
    if ppcu_ring == 0 || off % 4 != 0 || off > ppcu_rlen || ppcu_rlen - off < 8 {
        exit(77);
    }
    let w = off - off % 8;
    let old = load64(ppcu_ring + w);
    if off % 8 == 0 {
        store64(ppcu_ring + w, (old & PPCU_HI32) | (v & PPCU_M32));
    } else {
        store64(ppcu_ring + w, (old & PPCU_M32) | ((v & PPCU_M32) << 32));
    }
    return 0;
}

// CQE i (mod PPCU_CQ_N): its user_data, and its res sign-extended.
@trusted("ppcu_ring holds PPCU_CQ_N CQEs of 16 bytes at ppcu_cqes_off, checked against ppcu_rlen; the index is masked; halts if the ring is unmapped") fn ppcu_cqe_ud(i: u64) -> u64 {
    if ppcu_ring == 0 || ppcu_cqes_off > ppcu_rlen || ppcu_rlen - ppcu_cqes_off < 16 * PPCU_CQ_N {
        exit(77);
    }
    return load64(ppcu_ring + ppcu_cqes_off + 16 * (i % PPCU_CQ_N));
}

@trusted("ppcu_ring holds PPCU_CQ_N CQEs of 16 bytes at ppcu_cqes_off, checked against ppcu_rlen; the index is masked; halts if the ring is unmapped") fn ppcu_cqe_res(i: u64) -> u64 {
    if ppcu_ring == 0 || ppcu_cqes_off > ppcu_rlen || ppcu_rlen - ppcu_cqes_off < 16 * PPCU_CQ_N {
        exit(77);
    }
    let r = load64(ppcu_ring + ppcu_cqes_off + 16 * (i % PPCU_CQ_N) + 8) & PPCU_M32;
    if r >= 2147483648 {
        return r | PPCU_HI32;
    }
    return r;
}

@pre(off <= 116) fn ppcu_p32(off: u64) -> u64 {
    return load64(bufaddr(ppcu_p) + off) & PPCU_M32;
}

fn ppcu_try_setup(fl: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 17 {
        store64(bufaddr(ppcu_p) + 8 * i, 0);
        i = i + 1;
    }
    store64(bufaddr(ppcu_p) + 8, fl);
    return ppcu_sys_setup(PPCU_N);
}

// Checks the kernel's ring against what this file expects and maps it: 1
// when it fits (and is mapped), else 0 (uring.tl's ur_layout, this ring's
// sizes).
fn ppcu_layout(fd: u64) -> u64 {
    let sq_n = ppcu_p32(0);
    let cq_n = ppcu_p32(4);
    let feat = ppcu_p32(20);
    let sq_tail = ppcu_p32(44);
    let sq_mask = ppcu_p32(48);
    let sq_arr = ppcu_p32(64);
    let cq_head = ppcu_p32(80);
    let cq_tail = ppcu_p32(84);
    let cq_mask = ppcu_p32(88);
    let cqes = ppcu_p32(100);
    if sq_n != PPCU_N || cq_n != PPCU_CQ_N || (feat & PPCU_FEAT_SINGLE_MMAP) == 0 {
        return 0;
    }
    if sq_tail % 4 != 0 || cq_head % 4 != 0 || cq_tail % 4 != 0 || sq_mask % 4 != 0 || cq_mask % 4 != 0 || cqes % 16 != 0 {
        return 0;
    }
    if sq_tail > 4096 || cq_head > 4096 || cq_tail > 4096 || cqes > 4096 || sq_arr > 1048576 || sq_mask > 4096 || cq_mask > 4096 {
        return 0;
    }
    let nosq = ppcu_flags & PPCU_SETUP_NO_SQARRAY;
    let len = cqes + 16 * PPCU_CQ_N;
    if nosq == 0 && sq_arr + 8 + 4 * PPCU_N > len {
        len = sq_arr + 8 + 4 * PPCU_N;
    }
    if sq_tail + 8 > len || cq_head + 8 > len || cq_tail + 8 > len || sq_mask + 8 > len || cq_mask + 8 > len {
        return 0;
    }
    if ppcu_ring == 0 {
        ppcu_ring = ppcu_map(fd, len, 0);
        ppcu_rlen = len;
    }
    if ppcu_sqes == 0 {
        ppcu_sqes = ppcu_map(fd, PPCU_SQES_BYTES, PPCU_OFF_SQES);
    }
    ppcu_sq_tail_off = sq_tail;
    ppcu_cq_head_off = cq_head;
    ppcu_cq_tail_off = cq_tail;
    ppcu_cqes_off = cqes;
    if ppcu_ld32(sq_mask) != PPCU_MASK || ppcu_ld32(cq_mask) != PPCU_CQ_N - 1 {
        return 0;
    }
    if nosq == 0 {
        if sq_arr % 4 != 0 {
            return 0;
        }
        let i = 0;
        while i < PPCU_N fuel 65 {
            ppcu_st32(sq_arr + 4 * i, i);
            i = i + 1;
        }
    }
    ppcu_tail = ppcu_ld32(sq_tail);
    ppcu_head = ppcu_ld32(cq_head);
    return 1;
}

// 1 when the ring is up: ppcu_init set it up at startup (xe/xe_glue.tl
// xe_warm, before any fork), off without that (TL_PPC_ASYNC=0, a failed
// setup, a build that never calls it). The workers' CPUs registered at the
// first use, once lib/layout.tl reserved the hot roles' cores: a failure
// leaves them on this thread's CPUs (slower, as safe).
fn ppcu_on() -> u64 {
    if ppcu_state != PpcuState.Ring {
        return 0;
    }
    if ppcu_aff == PpcuAff.Unset && ly_done == 1 {
        ppcu_aff = PpcuAff.Done;
        if ly_nr != 0 {
            ppcu_sys_aff(ppcu_fd);
        }
    }
    return 1;
}

// The ring, set up once at startup: 1 up, 0 off.
@init fn ppcu_init() -> u64 {
    if ppcu_state != PpcuState.Down {
        return 0;
    }
    if imp_env(bufaddr(ppcu_key), 13, 1) == 0 {
        ppcu_state = PpcuState.Off;
        return 0;
    }
    let fl = PPCU_SETUP_SUBMIT_ALL | PPCU_SETUP_NO_SQARRAY;
    let fd = ppcu_try_setup(fl);
    if fd == wsub(0, PPCU_EINVAL) {
        fl = PPCU_SETUP_SUBMIT_ALL;
        fd = ppcu_try_setup(fl);
    }
    if slt(fd, 0) == 1 {
        ppcu_state = PpcuState.Off;
        return 0;
    }
    ppcu_flags = fl;
    if ppcu_layout(fd) == 0 {
        // its mappings stay (unused): the ring is off for the process
        ppcu_sys_close(fd);
        ppcu_state = PpcuState.Off;
        return 0;
    }
    ppcu_fd = fd;
    ppcu_state = PpcuState.Ring;
    return 1;
}

// Queues write i: len bytes at addr to JOURNAL.cand at off.
@trusted("ppcu_sqes is ppcu_map's PPCU_N SQEs of 64 bytes, the index masked; the write reads len bytes at addr (a header of ppcu_hdr, or the voter slot's bytes vt_rawb gave, which vt_io_quiesce keeps unwritten until it completes)") fn ppcu_push(i: u64, off: u64, addr: u64, len: u64) -> u64 {
    if ppcu_sqes == 0 || i >= PPCU_OPS || len == 0 || len > PPCU_M32 {
        exit(77);
    }
    let s = ppcu_sqes + 64 * (ppcu_tail & PPCU_MASK);
    store64(s, PPCU_OP_WRITE | (PPCU_SQE_ASYNC << 8) | wmul(ppc_fd & PPCU_M32, 4294967296));
    store64(s + 8, off);
    store64(s + 16, addr);
    store64(s + 24, len | wmul(PPCU_DSYNC, 4294967296));
    store64(s + 32, i);
    store64(s + 40, 0);
    store64(s + 48, 0);
    store64(s + 56, 0);
    ppcu_tail = wadd(ppcu_tail, 1) & PPCU_M32;
    ppcu_len[i] = len;
    ppcu_res[i] = 0;
    return 0;
}

// Record i's header at ppcu_hdr: magic mg, slot s's bl bytes, block num,
// digest d, sequence number sq (ppc_put's header). Its address.
@pre(i < 24) @span(d, 32) fn ppcu_hfill(i: u64, mg: u64, bl: u64, num: u64, d: u64, sq: u64) -> u64 {
    let h = mem_sl(bufaddr(ppcu_hdr), PPCU_HB, wmul(PPC_HDR, i), PPC_HDR);
    mem_st64(h, 9, 0, mg);
    mem_st64(h, 9, 1, bl);
    mem_st64(h, 9, 2, num);
    mem_copy(mem_sl(h, PPC_HDR, 24, 32), d, 32);
    mem_st64(h, 9, 7, sq);
    mem_st64(h, 9, 8, bs_fnv(BS_FNV0, h, 64));
    return h;
}

// Every write in flight complete: each result in ppcu_res, the CQ head
// past them; the voter's slot buffers free again.
fn ppcu_reap() -> u64 {
    let got = 0;
    let it = 0;
    while got < ppcu_nop && it < 1048576 fuel 1048576 {
        it = it + 1;
        let avail = wsub(ppcu_ld32(ppcu_cq_tail_off), ppcu_head) & PPCU_M32;
        if avail == 0 {
            let r = ppcu_sys_enter(ppcu_fd, 0, ppcu_nop - got, PPCU_ENTER_GETEVENTS);
            if slt(r, 0) == 1 && r != wsub(0, PPCU_EINTR) && r != wsub(0, PPCU_EAGAIN) && r != wsub(0, PPCU_EBUSY) {
                ppc_stop(14);
            }
        } else {
            let ud = ppcu_cqe_ud(ppcu_head);
            if ud >= PPCU_OPS {
                ppc_stop(14);
            }
            ppcu_res[ud] = ppcu_cqe_res(ppcu_head);
            ppcu_head = wadd(ppcu_head, 1) & PPCU_M32;
            got = got + 1;
        }
    }
    if got < ppcu_nop {
        ppc_stop(14);
    }
    ppcu_st32(ppcu_cq_head_off, ppcu_head);
    ppcu_nop = 0;
    vt_io_fd = 0;
    vt_io_n = 0;
    return 0;
}

// Writes [a, b) done: 0 every one whole, 1 a failed append (short, ENOSPC,
// EDQUOT); any other error stops the validator (the sync's may be lost).
@pre(b <= 48) fn ppcu_verdict(a: u64, b: u64) -> u64 {
    let bad = 0;
    let i = a;
    while i < b fuel 49 {
        let r = ppcu_res[i];
        if r != ppcu_len[i] {
            if slt(r, 0) == 1 && r != wsub(0, PPCU_ENOSPC) && r != wsub(0, PPCU_EDQUOT) {
                ppc_stop(15);
            }
            bad = 1;
        }
        i = i + 1;
    }
    return bad;
}

// 1 while a keep is in flight.
@total fn ppc_pending() -> u64 {
    if ppcu_nop != 0 {
        return 1;
    }
    return 0;
}

// Starts keeping our proposal out (ppc_keep's contract, finished by
// ppc_keep_wait): 1 started, or kept already (no journal); 0 declined.
@span(out, 32) fn ppc_keep_start(out: u64) -> u64 {
    if ppc_fd == 0 {
        return 1;
    }
    if ppcu_nop != 0 {
        ppcu_finish();
    }
    vt_propose_code = PPC_E_UNKEPT;
    let s = vt_find(out);
    if s >= VT_N {
        return 0;
    }
    let bl = vt_len[s];
    let num = vt_num[s];
    if ppcu_on() == 0 || (ppc_fail_h != 0 && num == ppc_fail_h) || ppc_tn >= PPCU_REC {
        ppcu_n_sync = wadd(ppcu_n_sync, 1);
        let k = ppc_keep(out);
        if k != 1 {
            return 0;
        }
        return 1;
    }
    ppc_die(1, num);
    if bl == 0 || bl > PPC_BMAX || wadd(PPC_HDR, bl) > ppc_fmax {
        return 0;
    }
    let rec = wadd(PPC_HDR, bl);
    let t0 = ppcu_tail;                  // the SQ tail back here on a failure below
    let sw = PpcuSw.Stay;
    let nb = ppc_base;
    let off = ppc_size;
    let sq = ppc_seq;
    let i = 0;
    let op = 0;
    if ppc_size != 0 && (ppc_above() == 0 || wadd(ppc_size, rec) > ppc_fmax || ppc_tn >= PPC_K) {
        // ppc_keep's switch, its decisions first (as ppc_switch makes them)
        let dr = bs_durable();
        if sk_bad(dr) {
            ppc_stop(11);
        }
        if ppc_drop() == 0 {
            return 0;
        }
        sw = PpcuSw.Switch;
        nb = 0;
        if ppc_base == 0 {
            nb = ppc_fmax;
        }
        let tot = 0;
        while i < ppc_tn && i < PPC_K fuel PPC_K {
            let s2 = vt_find(mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32));
            if s2 >= VT_N || vt_len[s2] == 0 || vt_len[s2] > PPC_BMAX {
                ppc_say_fail(12);
                return 0;
            }
            tot = wadd(tot, wadd(PPC_HDR, vt_len[s2]));
            i = i + 1;
        }
        if wadd(tot, rec) > ppc_fmax {
            ppc_say_fail(12);
            return 0;
        }
        sq = wmul(ppc_tag, PPC_TAG);
        ppc_tag = wadd(ppc_tag, 1);
        off = 0;
        i = 0;
        while i < ppc_tn && i < PPC_K && i < 23 fuel PPCU_REC {
            let d = mem_sl(bufaddr(ppc_td), PPC_TD, wmul(32, i), 32);
            let s2 = vt_find(d);
            if s2 >= VT_N {
                ppcu_tail = t0;
                return 0;
            }
            let b2 = vt_len[s2];
            if b2 == 0 || b2 > PPC_BMAX {
                ppcu_tail = t0;
                return 0;
            }
            if op + 2 > PPCU_OPS {
                ppcu_tail = t0;
                return 0;
            }
            let h = ppcu_hfill(i, PPC_MAGIC_C, b2, ppc_tnum[i], d, sq);
            ppcu_push(op, wadd(nb, off), h, PPC_HDR);
            ppcu_push(op + 1, wadd(wadd(nb, off), PPC_HDR), vt_rawb(s2, b2), b2);
            op = op + 2;
            off = wadd(off, wadd(PPC_HDR, b2));
            sq = wadd(sq, 1);
            i = i + 1;
        }
        if i != ppc_tn {
            // never: ppc_tn < PPCU_REC checked above
            ppcu_tail = t0;
            return 0;
        }
    }
    if i >= PPCU_REC || op + 2 > PPCU_OPS {
        ppcu_tail = t0;
        return 0;
    }
    ppcu_ncar = i;
    let hr = ppcu_hfill(i, PPC_MAGIC, bl, num, out, sq);
    ppcu_push(op, wadd(nb, off), hr, PPC_HDR);
    ppcu_push(op + 1, wadd(wadd(nb, off), PPC_HDR), vt_rawb(s, bl), bl);
    op = op + 2;
    ppcu_have = PpcuMine.Started;
    ppcu_lastk = PpcuVerdict.Declined;
    ppcu_s = s;
    ppcu_bl = bl;
    ppcu_num = num;
    mem_copy(bufaddr(ppcu_d), out, 32);
    ppcu_sq = sq;
    ppcu_sw = sw;
    ppcu_nb = nb;
    ppcu_off = off;
    ppcu_csq = sq;
    ppcu_rec = rec;
    // the voter's slot buffers stay unwritten until these complete
    vt_io_fd = wadd(ppcu_fd, 1);
    vt_io_n = op;
    ppcu_nop = op;
    ppcu_st32(ppcu_sq_tail_off, ppcu_tail);
    let tries = 0;
    let r = ppcu_sys_enter(ppcu_fd, op, 0, 0);
    while slt(r, 0) == 1 && tries < 64 fuel 64 {
        if r != wsub(0, PPCU_EINTR) && r != wsub(0, PPCU_EAGAIN) && r != wsub(0, PPCU_EBUSY) {
            break;
        }
        tries = tries + 1;
        r = ppcu_sys_enter(ppcu_fd, op, 0, 0);
    }
    if r != op {
        // never on a ring that set up (SUBMIT_ALL takes every entry): the
        // file's contents unknown
        ppc_stop(16);
    }
    ppcu_n_async = wadd(ppcu_n_async, 1);
    return 1;
}

// The keep in flight finished (ppcu_lastk its verdict): 1 kept, 0
// declined (the next record goes over this one, as after ppc_keep's).
fn ppcu_finish() -> u64 {
    if ppcu_nop == 0 {
        if ppcu_lastk == PpcuVerdict.Kept {
            return 1;
        }
        return 0;
    }
    ppcu_lastk = PpcuVerdict.Declined;
    let nop = ppcu_nop;
    ppcu_reap();
    let ro = wmul(2, ppcu_ncar);
    if ppcu_ncar >= PPCU_REC || ro > 46 {
        ppc_stop(14);
    }
    if ppcu_sw == PpcuSw.Switch {
        if ppcu_verdict(0, ro) != 0 {
            // the carried copies not all written: the region stays (ppc_switch's 0)
            ppc_say_fail(7);
            return 0;
        }
        ppc_base = ppcu_nb;
        ppc_size = ppcu_off;
        ppc_seq = ppcu_csq;
        ppc_n_carry = wadd(ppc_n_carry, ppcu_ncar);
        ppc_n_switch = wadd(ppc_n_switch, 1);
    }
    if ro + 2 != nop || ppcu_verdict(ro, ro + 2) != 0 {
        ppc_say_fail(7);
        return 0;
    }
    ppc_size = wadd(ppc_size, ppcu_rec);
    ppc_seq = wadd(ppcu_sq, 1);
    ppc_tadd(bufaddr(ppcu_d), ppcu_num);
    ppc_n_keep = wadd(ppc_n_keep, 1);
    ppc_die(2, ppcu_num);
    vt_propose_code = 0;
    ppcu_lastk = PpcuVerdict.Kept;
    return 1;
}

// Block d's keep, finished: what its ppc_keep_start's writes came to (1
// kept, 0 declined), or 1 when this process started none for d (ppc_keep
// kept it synchronously: vgl_vt_node_propose returned 1 only then).
unit PpcKeptW = ppc_keep_wait;
@span(d, 32) fn ppc_keep_wait(d: u64) -> PpcKeptW {
    if ppcu_nop != 0 {
        ppcu_finish();
    }
    if ppcu_have == PpcuMine.Started && mem_eq(bufaddr(ppcu_d), d, 32) == 1 {
        if ppcu_lastk == PpcuVerdict.Kept {
            return 1;
        }
        return 0;
    }
    return 1;
}



// vg_sl_take's "the held block goes out" (1): only after ppc_keep_wait kept it.
@after(ppc_keep_wait) @pre(k == 1) @total fn ppc_voted_w(k: PpcKeptW) -> u64 {
    return 1;
}
