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
