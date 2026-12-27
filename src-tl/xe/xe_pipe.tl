// xe_pipe.tl: xe's block pipeline v0 (docs/engine/xe_intake.md section
// 2.2, stages 3-5): a proposal as a selection popped from the ready source
// (xe_src.tl), its execution behind one seam (xe_exec_run), a seal from
// the kept raw bytes and finalization by refs, on today's node: consensus,
// the candidate store (node/voter.tl vt_*), the overlay state
// (node/state_full.tl ovl_*), the receipts the RPC keeps and the hashes
// finalization takes out of the mempool are those node/propose.tl's
// pr_seal leaves, so finalization, the block store, the RPC and peers see
// a normal block. xg_propose is the whole proposal; the validator's glue
// (xe_glue.tl) and the offline builder (drivers/node_build_xe.tl) call it.
//
// One block, as the session XeBlock:
//   xe_sel_take    selection: refs popped from the ready queue in arrival
//                  order, up to the block's cap (the build deadline over
//                  the measured cost a transaction, as pr_select's cap;
//                  gas limits up to PR_GAS_OVER blocks' worth; the block's
//                  byte budget); it reads only the records' gas and length
//   xe_exec_run    execution: the seam where SCHED's kernel plugs in. v0:
//                  today's build-mode execution (node/import.tl
//                  imp_execute) of the block assembled from the kept raw
//                  bytes in ref order, each sender a hint from its record
//                  (nothing recovered or classified again when the record
//                  has it). A transaction the execution left out (failed)
//                  goes back to the queue's tail (dropped after XSV_TRIES),
//                  one the deadline or the block's gas cut to its head, and
//                  the block is executed again without the failed ones
//                  (as pr_end: a build that struck one is not sealed from
//                  that execution), at most XPP_ROUNDS times
//   xe_seal_block  seal: the transactions root over the kept raw bytes
//                  (xe/xe_seal.tl's ordered trie), the receipts root, bloom
//                  and gas from the execution, the header and block bytes
//                  written once from what the builder knows (no decode of
//                  the block it built), the digest the keccak of the
//                  header's bytes, then pr_seal's steps: the block kept as
//                  a verified candidate (vt_node_keep), its overlay sealed
//                  (ovl_seal), its receipts kept (vt_rx_save), its hashes
//                  kept for its finalization (mempool.tl mp_hx:
//                  xe_seal_keep), its parent record kept from the header
//                  (voter.tl vt_ad_built), so neither the next proposal on
//                  it nor its finalization (vt_parent_at) decodes it, and
//                  the state back at the tip by the tip's kept record
//                  (vt_rewind_lazy, no decode of the tip; the tables left
//                  at the block's overlay, which the next proposal on it
//                  and its finalization start from, so its records are
//                  not written back and again). A block executed
//                  with a failure left in it is verified as a peer's
//                  instead (pr_seal's slow path)
//   xe_fin_keep    the sealed block's refs kept, keyed by its digest, until
//                  xe_fin_poll (at the next proposal) finds it finalized
//                  (the finalized tip's chain of our blocks: refs freed,
//                  xe_src_fin) or dead (on no path to the new parent: refs
//                  back to the queue's head): O(block), nothing hashed
// Each proposal's stage times (us) are kept in xpp_l_* for the glue's XP
// line; in the P line node/val_glue.tl prints, cls_us is the v0 feed's,
// merge_us the selection's, lres_us the finalization poll's, root_us the
// execution's roots and seal_us the seal's (@budget lines below).

@deterministic;

const XPP_CAP = 16777216;             // block bytes: PR_CAP
const XPP_REFB = 262144;             // PR_MAXTX * 4: a block's refs
const XPP_HPF = 16;                  // records ahead whose hash xe_seal_keep_pre prefetches
const XPP_ROUNDS = 4;                // executions a block, at most
const XFN_N = 64;                    // sealed blocks waiting for finalization
const XFN_RN = 524288;               // their refs' ring (4 * XSV_N refs)
const XFN_RB = 2097152;              // XFN_RN * 4
// The execution's ns a transaction (xpp_xns) is learned from blocks of
// XPP_EST_N or more besides node/propose.tl's rule (PR_EST_MIN or more, or
// a capped one that filled its cap), each sample at most XPP_XNS_MAX, and
// without TL_XE=3's one-time costs (xe_x3.tl x3_once_us): one slow block
// (an 11 s first execution filling the cache cold from disk3) set a cap of
// 87 transactions a block that no block under PR_EST_MIN could lower.
const XPP_EST_N = 32;
const XPP_XNS_MAX = 600000;

machine XppReady {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var xpp_ready_once: XppReady;
@span(XPP_CAP) var xpp_buf: u64;                    // XPP_CAP bytes (VT_SLOTB): the block, node/voter.tl vt_bld
var xpp_p: u64;
var xpp_stk: [u64; 16];
var xpp_sp: u64;
var xpp_len: Len;                    // the last block's length
var xpp_hoff: u64;                   // its header item's offset and length
var xpp_hlen: u64;
var xpp_zero: [u8; 256];
var xpp_eroot: [u8; 32];             // keccak(0x80): the empty trie's root
var xpp_eomm: [u8; 32];              // keccak(0xc0): the empty ommers list's hash
var xpp_rh: [u8; 32];                // sha256(""): the empty requests hash
var xpp_rhx: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
var xpp_sr: [u8; 32];
var xpp_txr: [u8; 32];
var xpp_rr: [u8; 32];
var xpp_bl: [u8; 256];
var xpp_gas: Gas;
var xpp_refs: [u8; XPP_REFB];         // the block's refs (u32)
var xpp_n: u64;
var xpp_res: [u64; PR_MAXTX];        // per tx: status | 256 deferred | gas used << 32
var xpp_dirty: u64;                  // 1: the last execution left a failed tx in the block
var xpp_code: u64;                   // the last failure's import code
var xpp_xfail: u64;                  // 1: the last proposal failed in its execution
var xpp_t0: u64;                     // the proposal's start (us)
var xpp_xns: u64;                    // execution+root ns a tx (moving average)
var xpp_zns: u64;                    // seal ns a tx
var xpp_xs_max: u64;                 // the largest execution sample learned (ns a tx, before XPP_XNS_MAX)
var xpp_selcap: u64;
var xpp_bo: u64;                     // the first ref xpp_block assembles (TL_XE=3: the general segment's)
var xpp_par: [u8; 32];               // the proposal's parent (x3_hot)
var xpp_hgl: u64;                    // the header's gas limit and base fee (xpp_header)
var xpp_hbf: u64;

// TL_XE_TXRH (read once, at xpp_th_start): the transactions root off L.
// 0 (the default): xpp_txroot computes it on L after the execution, as
// before. 1: xe_seal.tl's helper (xsl_start: a process forked once, at
// the validator's startup, node/val_glue.tl node_start) computes it while
// L executes: xe_exec_run posts the selection's (address, length) pairs
// before the execution's first step (xpp_th_post: before TL_XE=3's hot
// segment, x3_hot; posted again after it when its x3_order changed them
// and the helper is idle, xpp_th_again), and the seal takes the answer
// (xpp_th_take, xsl_hwait) when the block's refs are still those posted,
// in their order (a struck or cut transaction, or a reorder the helper was
// too busy to take, changes them: then L computes it, as when the helper
// died, XSL_E_HELPER). The raw bytes must lie in mappings shared
// before the fork: admission's pool slab and the big store (xin_src_on,
// xe_in.tl xin_init), or the v0 feed's slabs, which xsv_init maps shared
// under TL_XE_TXRH; neither, and the helper never starts. 2: as 1, and L
// computes the root too: a difference exits 75 ("xe: TL_XE_TXRH=2: the
// helper's transactions root differs"). The XP line then carries txrh=
// (blocks whose root the helper answered, since the start), txrh_l= (with
// the helper running, blocks L rooted itself) and txrh_w= (us the last
// seal waited for the answer).
enum XppTh {
    Unread,
    Off,
    On,
    Check,                           // on, and L's root compared
}
var xpp_th: XppTh;
var xpp_th_q: u64;                   // this block's post (xsl_hpost's sequence number; 0: none)
var xpp_th_n: u64;                   // its transactions
var xpp_th_refs: [u8; XPP_REFB];     // and refs, as posted
var xpp_thr: [u8; 32];               // the helper's root
var xpp_l_thw: u64;                  // us the last seal waited for it
var xpp_n_th: u64;                   // blocks the helper rooted
var xpp_n_thl: u64;                  // blocks L rooted with the helper on
var xpp_th_m1: [u8; 80] = "xe: TL_XE_TXRH=2: the helper's transactions root differs at block ";
var xpp_th_m2: [u8; 80] = "xe: TL_XE_TXRH: the raw bytes are not shared: the root stays on L";
var xpp_th_tq: u64;                  // the post whose root the last xpp_txroot took (0: L's own)
// TL_XE_BLKH (read once, at xpp_th_start, with the transactions root on
// the helper; default 1): the helper writes the block's transactions list
// too (xe_seal.tl xsl_blist), and a seal that took its root takes the list
// (xpp_bh_ok), with the state and receipts roots first, and writes only
// the header in front of it (xpp_bh_block): the raws' copy (xpp_block's
// two passes over them) leaves L. 0: xpp_block on L.
var xpp_k_blkh: [u8; 16] = "TL_XE_BLKH=";
var xpp_n_bh: u64;                   // blocks sealed around the helper's list
var xpp_n_kcp: u64;                  // of them (and the sealer's, TL_XE_RSEAL), copied into the builder's buffer to keep

// TL_XE_SEALH (read once, at xpp_th_start, with TL_XE_TXRH): both of the
// seal's tries on xe_seal.tl's helper. 0: as TL_XE_TXRH says. 1 (the
// default under TL_XE=3 and 4, xe_src.tl xsv_sh_def; under TL_XE=4 only the
// transactions root, the sealer's being the receipts'): the transactions root as TL_XE_TXRH=1 (whatever TL_XE_TXRH
// says), and the receipts root as well. Receipts follow the execution, so
// the build (node/import.tl imp_execute, at xe_rroot, after r3's early
// close, state_root_pre) copies the receipts trie's values into the
// helper's shared region and posts them (xe_seal.tl xsl_rpost)
// instead of hashing them; L goes on (the state root's wait, the build's
// end, the seal's head and xpp_block, which writes the header with a
// placeholder receipts root, xpp_rr_off) while the helper hashes them, and
// the seal takes the root (xpp_rch_take, xsl_rwait) and writes it into the
// header (xpp_rr_put) just before the header's hash. A post refused (no
// helper, entries xsl_mpt_root would not take, more bytes than the region
// holds) leaves the trie to L, as xe_rroot roots it; an answer lost (the
// helper died) or refused, and L roots its own copy in the region
// (xsl_rlocal). Only xe's own builds post (xpp_exec_once arms xe_rroot),
// and not under TL_XE=4, whose sealer roots the receipts. 2: as 1, and L
// computes both roots too: a difference exits 75 ("xe: TL_XE_SEALH=2: the
// helper's receipts root differs", or TL_XE_TXRH=2's message), and an
// answer lost has L's copy in the region rooted and compared as well. The
// XP line then carries, after TL_XE_TXRH's fields, rrh= (blocks whose
// receipts root the helper answered, since the start), rrh_l= (with the
// helper on, built blocks whose receipts root L computed itself instead)
// and rrh_w= (us the last seal waited for the answer).
enum XppRchArm {
    Off,
    Armed,                           // xpp_exec_once's build: xe_rroot posts its receipts trie
}
var xpp_rch: XppTh;                   // Unread and Off alike: the receipts root on L
var xpp_rch_arm: XppRchArm;
var xpp_k_rrh2: [u8; 16] = "TL_XE_RRH2=";
var xpp_rch_q: u64;                   // the last build's receipts post (xsl_rpost's sequence number; 0: none)
var xpp_rchr: [u8; 32];               // the helper's receipts root
var xpp_rr_at: u64;                  // xpp_header: the receipts root's string at xpp_p (moved by each xpp_close around it)
var xpp_rr_off: Off;                 // xpp_block: the receipts root's 32 bytes at xpp_buf + xpp_rr_off
var xpp_rr_ph: [u8; 32];             // the seal: the receipts root xpp_block wrote there (the placeholder)
var xpp_l_rq: u64;                    // the last receipts post: us to the helper taking it up
var xpp_l_rc: u64;                    // its work there
var xpp_l_r2: u64;                    // its start to the second helper's answer
var xpp_l_rchw: u64;                  // us the last seal waited for it
var xpp_n_rch: u64;                   // blocks the helper rooted
var xpp_n_rchl: u64;                  // built blocks L rooted with the helper on
var xpp_rch_m1: [u8; 80] = "xe: TL_XE_SEALH=2: the helper's receipts root differs at block ";

// TL_XE_SRD (read once, at the first build; default 1): xe's builds defer
// their state root to the seal (node/import.tl imp_b_rdefer). The build
// posts the root to r3 (store/state.tl state_root_post) instead of waiting
// for its workers, and the seal writes the block with a placeholder state
// root (xpp_sr_ph), takes the root (state_root_take) and writes it over the
// placeholder (xpp_sr_put) just before the header's hash, so L assembles
// the block while r3's workers hash. 0: the build waits for the root, as
// before. Under TL_XE_RSEAL's sealer block (x4_rs_ok) the seal takes the
// root first. The XP line's sr_w= is the last seal's wait for it (us).
enum XppSrd {
    Unread,
    Off,
    On,
}
var xpp_srd: XppSrd;
var xpp_k_srd: [u8; 16] = "TL_XE_SRD=";
var xpp_sr_ph: [u8; 32];             // the seal: the state root xpp_block wrote (the placeholder)
var xpp_l_srw: u64;                  // us the last seal waited for the deferred root
var xpp_k_rdef: [u8; 16] = "TL_XE4_RDEF=";
var xpp_bl_ph: [u8; 256];            // the seal: the bloom xpp_block wrote (the placeholder, TL_XE4_RDEF)

// the last proposal's figures (the glue's XP line)
var xpp_l_n: u64;
var xpp_l_sel: u64;
var xpp_l_exe: u64;
var xpp_l_seal: u64;
var xpp_l_fin: u64;
var xpp_l_feed: u64;
var xpp_l_fed: u64;
var xpp_l_hint: u64;
var xpp_l_rounds: u64;
var xpp_l_struck: u64;
var xpp_l_expd: u64;                 // refs dropped as expired (valid_before <= the block's time): at the selection, or struck
var xpp_l_sx3: u64;                  // of the struck, those expired (valid_before <= the block's time: hd_inv 4, the nonce window's code 3): dropped, not retried
var xpp_l_sinv: u64;                 // the handler's code (hd_inv_last) when a round struck a transaction that had not expired
var xpp_l_cut: u64;
var xpp_l_freed: u64;
var xpp_l_back: u64;
var xpp_l_full: u64;                 // 1: the selection stopped at a cap (count, gas or bytes), not an empty source
var xpp_l_stop: u64;                 // why it stopped: 0 an empty source, 1 the count cap, 2 gas, 3 bytes, 4 the cold tier's cap (TL_D3X_SEALNB)
var xpp_l_sn: u64;                   // its transactions, raw bytes (each + 4), byte budget and count cap
var xpp_l_sb: u64;
var xpp_l_budget: u64;
var xpp_l_scap: u64;
// totals
var xpp_n_prop: u64;
var xpp_n_struck: u64;
var xpp_n_expd: u64;
var xpp_n_cut: u64;
var xpp_n_slow: u64;
var xpp_n_xfail: u64;
var xpp_n_dead: u64;                 // refs back to the queue from blocks never finalized

// sealed blocks waiting for finalization
var xfn_on: [u64; XFN_N];
var xfn_dig: [u8; 2048];             // XFN_N * 32
var xfn_par: [u8; 2048];
var xfn_num: [u64; XFN_N];
var xfn_off: [Off; XFN_N];            // ring position of its first ref
var xfn_cnt: [u64; XFN_N];
var xfn_id: [u64; XFN_N];
var xfn_anc: [u64; XFN_N];
var xfn_refs: [u8; XFN_RB];
var xfn_rt: u64;                     // the ring's next position
var xfn_seq: u64;
// per ref: the id of the sealed block holding it (0 none). Sized for every
// ref a source hands out: admission's pool slots (xe_adm.tl, up to
// XAD_PMAX: its general records are the top ones, past XSV_N at the default
// 2^18 slots) as well as the v0 feed's XSV_N; a ref with no cell here would
// stay out forever, neither freed by xfn_fin nor requeued by xfn_back.
const XPP_RN = XAD_PMAX;
var xpp_own: [u64; XPP_RN];
var xpp_tmp: [u8; XPP_REFB];
var xpp_wd: [u8; 32];
var xpp_kw: [u8; 32];

// TL_XE_MULTI (read once; default on, TL_XE_MULTI=0 off): xe's pipeline on
// a validator of a network of several (the glue, xe_glue.tl, proposes
// through xg_propose whatever vd_n says; with TL_XE_MULTI=0 more validators
// keep the old path). A
// leader's block holds transactions the others' blocks may include first,
// so with it:
//   - xe_sel_take skips a ref whose transaction left the consensus
//     process's mempool (mempool.tl mp_include: a finalized block included
//     it, ours or a peer's; or the mempool dropped it): freed (xe_src_fin),
//     counted in stale=; and one an unfinalized ancestor of the parent
//     holds (node/pr_held.tl mh_held: a peer's block marks its entries as
//     it is verified, voter.tl vt_mempool_hints): back to the queue's head
//     after the selection, counted in held= (it is proposed again if that
//     ancestor is nullified). Records with no mempool entry (xe intake's
//     hot ones) are taken as before unless TL_XE_GOSSIP=1 sent them to
//     peers (then freed once a finalized block included them: xe_src.tl
//     xe_src_gone);
//   - each finalized block's digest (node/voter.tl, xe_fin_note) marks our
//     sealed block of that digest final, so xe_fin_poll frees it even when
//     the finalized tip is a peer's block above it (its walk from the tip
//     reaches only our consecutive blocks), counted in fnote=.
// A follower verifies a peer's block through node/voter.tl vt_node_verify
// (the generic import, every root checked; under TL_XE=3, unless
// TL_XE_VERIFY=0, its leading hot run on the kernel, xe_x3v.tl, after
// which the cache reflects that block), and TL_XE=3's cache is checked
// against each proposal's parent (xe_x3.tl x3_hot: dropped when it is not
// the block the cache reflects).
var xpp_kmulti: [u8; 16] = "TL_XE_MULTI=";
var xpp_multi: u64;                  // 0 unread, 1 off, 2 on
var xpp_n_fhx: u64;                  // finalizations whose hashes xe_fin_hx took from the records
var xpp_multi_x: u64;                // 1: TL_XE_MULTI=1 set (on whatever the validator count)
var xpp_nv: u64;                     // the validator count at the glue's last proposal (vd_n)
var xfn_fz: [u64; XFN_N];            // 1: finalized (xe_fin_note), freed at the next xe_fin_poll
const XPP_HELDB = 524288;            // XSV_N * 4: held refs a selection (two blocks' and more)
const XPP_DROPW = 524288;            // gone or expired refs a selection drops at most (4 XSV_N)
const XPP_WALK = 655360;             // XSV_N + XPP_DROPW: a selection's pops at most
var xpp_held: [u8; XPP_HELDB];       // the selection's held refs (u32), back to the head after it
var xpp_one: [u8; 8];                // one ref (u32) for xe_src_fin
var xpp_l_gone: u64;                 // the last selection's stale and held refs
var xpp_l_held: u64;
var xpp_n_gone: u64;                 // totals
var xpp_n_held: u64;
var xpp_n_fnote: u64;


@once fn xpp_init() -> u64 {
    if xpp_ready_once == XppReady.Ready {
        return 0;
    }
    xpp_ready_once = XppReady.Ready;
    xpp_buf = vt_bld_buf();
    let z = bufaddr(xpp_zero);
    store8(z, 0x80);
    keccak256(z, 1, bufaddr(xpp_eroot));
    store8(z, 0xc0);
    keccak256(z, 1, bufaddr(xpp_eomm));
    store8(z, 0);
    let i = 0;
    while i < 32 fuel 32 {
        xpp_rh[i] = (hex_val(xpp_rhx[2 * i]) * 16 + hex_val(xpp_rhx[2 * i + 1])) & 255;
        i = i + 1;
    }
    return 0;
}

// ---- the block's bytes (pr_block's layout) ----

fn xpp_b(v: u64) -> u64 {
    let p = xpp_p;
    if xpp_buf == 0 || p >= XPP_CAP {
        rt_fatal(70);
        return 0;
    }
    store8(xpp_buf + p, v & 255);
    xpp_p = p + 1;
    return 0;
}

// n bytes from src (the caller's span).
@span(src, n) fn xpp_put(src: u64, n: u64) -> u64 {
    let p = xpp_p;
    if xpp_buf == 0 || p > XPP_CAP || n > XPP_CAP - p {
        rt_fatal(70);
        return 0;
    }
    mem_copy(xpp_buf + p, src, n);
    xpp_p = p + n;
    return 0;
}

// Bytes an RLP length header of n takes.
@total fn xpp_hlen_of(n: u64) -> u64 {
    if n < 56 {
        return 1;
    }
    if n < 256 {
        return 2;
    }
    if n < 65536 {
        return 3;
    }
    if n < 16777216 {
        return 4;
    }
    if n < 4294967296 {
        return 5;
    }
    if n < 1099511627776 {
        return 6;
    }
    if n < 281474976710656 {
        return 7;
    }
    if n < 72057594037927936 {
        return 8;
    }
    return 9;
}

fn xpp_hdr(base: u64, n: u64) -> u64 {
    if n < 56 {
        return xpp_b(base + n);
    }
    let k = xpp_hlen_of(n) - 1;
    xpp_b(base + 55 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        xpp_b((n >> (8 * k)) & 255);
    }
    return 0;
}

@span(p, n) fn xpp_str(p: u64, n: u64) -> u64 {
    if n == 1 && load8(p) < 0x80 {
        return xpp_b(load8(p));
    }
    xpp_hdr(0x80, n);
    return xpp_put(p, n);
}

fn xpp_u64(v: u64) -> u64 {
    if v == 0 {
        return xpp_b(0x80);
    }
    if v < 0x80 {
        return xpp_b(v);
    }
    let k = xpp_hlen_of(v) - 1;
    if v < 56 {
        k = 1;
    }
    xpp_b(0x80 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        xpp_b((v >> (8 * k)) & 255);
    }
    return 0;
}

fn xpp_open() -> u64 {
    let sp = xpp_sp;
    if sp >= 16 {
        rt_fatal(70);
        return 0;
    }
    xpp_stk[sp] = xpp_p;
    xpp_sp = sp + 1;
    xpp_p = wadd(xpp_p, 9);
    return 0;
}

fn xpp_close() -> u64 {
    let sp = xpp_sp;
    if sp == 0 || sp > 16 {
        rt_fatal(70);
        return 0;
    }
    xpp_sp = sp - 1;
    let s = xpp_stk[sp - 1];
    let e = xpp_p;
    if xpp_buf == 0 || s > XPP_CAP - 9 || e < s + 9 || e > XPP_CAP {
        rt_fatal(70);
        return 0;
    }
    let pay = wsub(wsub(e, s), 9);
    xpp_p = s;
    xpp_hdr(0xc0, pay);
    let h = wsub(xpp_p, s);
    // h <= 9: a copy to a lower address (mem_copy's forward words)
    mem_copy(wadd(xpp_buf, wadd(s, h)), wadd(xpp_buf, wadd(s, 9)), pay);
    xpp_p = wadd(wadd(s, h), pay);
    // the receipts root's string (xpp_header) moves with the payload
    if xpp_rr_at >= wadd(s, 9) && xpp_rr_at < e {
        xpp_rr_at = wsub(xpp_rr_at, wsub(9, h));
    }
    return 0;
}

// The TempoHeader item at xpp_p (node/propose.tl pr_block's).
@after(pr_fee_own) @span(sr, 32, txr, 32, rr, 32, bl, 256) fn xpp_header(ts_ms: Millis, view: View, sr: u64, txr: u64, rr: u64, bl: u64, gas: Gas) -> u64 {
    let ts: u64 = ts_ms / 1000;
    let gl = imp_p_gas_limit;
    let f = imp_hf_at(ts);
    let shared = gl / 10;
    if hf_at(f, Hardfork.T4) {
        shared = 0;
    }
    let general = imp_general_gas(f, gl, shared);
    xpp_open();                      // TempoHeader
    xpp_u64(general);
    xpp_u64(shared);
    xpp_u64(ts_ms % 1000);
    xpp_open();                      // inner
    xpp_str(imp_p_hash_m(), 32);
    xpp_str(bufaddr(xpp_eomm), 32);
    xpp_put20(vt_fee_recipient);
    xpp_str(sr, 32);
    xpp_str(txr, 32);                // transactions root
    xpp_rr_at = xpp_p;               // (TL_XE_SEALH's seal writes it here again: xpp_rr_put)
    xpp_str(rr, 32);                 // receipts root
    xpp_str(bl, 256);                // logs bloom
    xpp_u64(0);                      // difficulty
    xpp_u64(wadd(imp_p_number, 1));
    xpp_u64(gl);
    xpp_u64(gas);                    // gas used
    xpp_u64(ts);
    xpp_extra();                     // extra data
    xpp_str(bufaddr(xpp_zero), 32);   // mix hash
    xpp_str(bufaddr(xpp_zero), 8);    // nonce
    let bf = imp_next_base_fee(ts);
    xpp_hgl = gl;
    xpp_hbf = bf;
    xpp_u64(bf);
    xpp_str(bufaddr(xpp_eroot), 32);  // withdrawals root
    xpp_u64(0);                      // blob gas used
    xpp_u64(0);                      // excess blob gas
    xpp_str(bufaddr(xpp_zero), 32);   // parent beacon block root
    xpp_str(bufaddr(xpp_rh), 32);     // requests hash
    xpp_close();
    // consensus context; from T14 none without a proposer key (node/propose.tl pr_block_w)
    if hf_before(f, Hardfork.T14) || hd_iszero(bufaddr(vt_ctx_leader), 32) == 0 {
        xpp_open();
        xpp_u64(vt_ctx_epoch);
        xpp_u64(view);
        xpp_u64(vt_ctx_pview);
        xpp_str(bufaddr(vt_ctx_leader), 32);
        xpp_close();
    }
    xpp_close();
    return 0;
}

// The fee recipient (vt_fee_recipient: 20 bytes, node/propose.tl
// pr_init's or a driver's; 0 is the zero address) as a 20-byte string.
fn xpp_put20(a: u64) -> u64 {
    xpp_hdr(0x80, 20);
    let p = xpp_p;
    if xpp_buf == 0 || p > XPP_CAP - 20 {
        rt_fatal(70);
        return 0;
    }
    if a == 0 {
        mem_copy(xpp_buf + p, bufaddr(xpp_zero), 20);
    } else {
        mem_copy(xpp_buf + p, a, 20);
    }
    xpp_p = p + 20;
    return 0;
}

// The extra data (vt_extra, vt_extra_n bytes: the glue's outcome or dealer
// log, a driver's buffer) as a string.
var xpp_x1: [u8; 8];
fn xpp_extra() -> u64 {
    let n = vt_extra_n;
    if n == 0 {
        return xpp_b(0x80);
    }
    if n == 1 {
        mem_copy(bufaddr(xpp_x1), vt_extra, 1);
        return xpp_str(bufaddr(xpp_x1), 1);
    }
    xpp_hdr(0x80, n);
    let p = xpp_p;
    if xpp_buf == 0 || p > XPP_CAP || n > XPP_CAP - p {
        rt_fatal(70);
        return 0;
    }
    mem_copy(xpp_buf + p, vt_extra, n);
    xpp_p = p + n;
    return 0;
}

// Ref r's block item: its raw bytes as a typed tx's string, or a legacy
// one's list as it is. Its length.
@insns(220) fn xpp_item_len(r: u64) -> Len {
    let x = xe_src_rec(r);
    let n = xr_raw_len(x);
    if n == 0 || n > XBG_MAX {
        rt_fatal(70);
        return 0;
    }
    let raw = xe_src_rawx(r, x, n);
    if load8(raw) >= 0xc0 || (n == 1 && load8(raw) < 0x80) {
        return n;
    }
    return xpp_hlen_of(n) + n;
}

// 0 when written; for a raw over its source's cell its length, nothing
// written (xpp_item_big writes it: its copy is up to XBG_MAX bytes, past
// this budget's).
@insns(9800) fn xpp_item(r: u64) -> u64 {
    let x = xe_src_rec(r);
    let n = xr_raw_len(x);
    // 1 .. XBG_MAX: xpp_block's xpp_item_len halted on any other length
    // for the same refs
    if n == 0 || n > XSV_RAWC {
        return n;
    }
    let raw = xe_src_rawc(r, n);
    if load8(raw) >= 0xc0 {
        return xpp_put(raw, n);
    }
    return xpp_str(raw, n);
}

// Ref r's raw of n bytes over its source's cell (xpp_item's answer; the
// big store's cell checks n against its size).
fn xpp_item_big(r: u64, n: u64) -> u64 {
    if n <= XSV_RAWC {
        return 0;
    }
    let raw = xe_src_rawx(r, xe_src_rec(r), n);
    if load8(raw) >= 0xc0 {
        return xpp_put(raw, n);
    }
    return xpp_str(raw, n);
}

// xpp_block's hint for its walk at k of n: the record of the ref
// XPP_PFR ahead and the raw cell of the one XPP_PFW ahead (its first line
// alone for the length pass, w 0; its first four, 256 bytes, for the copy,
// w 1). The refs land at random in the source's slabs, so without it each
// item waits on its misses in turn.
const XPP_PFR = 16;
const XPP_PFW = 8;
fn xpp_item_pf(k: u64, n: u64, w: u64) -> u64 {
    let j = wadd(k, XPP_PFR);
    if j < n && j < PR_MAXTX {
        prefetch(xe_src_rec(xe_ld32(mem_sl(bufaddr(xpp_refs), XPP_REFB, j * 4, 4))));
    }
    j = wadd(k, XPP_PFW);
    if j < n && j < PR_MAXTX {
        let c = xe_src_rawc(xe_ld32(mem_sl(bufaddr(xpp_refs), XPP_REFB, j * 4, 4)), 256);
        prefetch(c);
        if w == 1 {
            prefetch(c + 64);
            prefetch(c + 128);
            prefetch(c + 192);
        }
    }
    return 0;
}

// The block of the n refs in xpp_refs on the current parent record (the
// state at the parent: node/propose.tl pr_at_parent), with these roots,
// bloom and gas used, into xpp_buf: its length (xpp_len), the header item at
// xpp_hoff (xpp_hlen bytes).
@after(pr_fee_own) @span(sr, 32, txr, 32, rr, 32, bl, 256) fn xpp_block(ts_ms: Millis, view: View, sr: u64, txr: u64, rr: u64, bl: u64, gas: Gas) -> u64 {
    let n = xpp_n;
    if n > PR_MAXTX {
        rt_fatal(70);
        return 0;
    }
    xpp_sp = 0;
    xpp_p = 9;
    xpp_header(ts_ms, view, sr, txr, rr, bl, gas);
    let hl = wsub(xpp_p, 9);
    let t = 0;
    let k = xpp_bo;
    while k < n fuel PR_MAXTX {
        xpp_item_pf(k, n, 0);
        t = wadd(t, xpp_item_len(xe_ld32(bufaddr(xpp_refs) + k * 4)));
        k = k + 1;
    }
    let pay = wadd(wadd(hl, xpp_hlen_of(t)), wadd(t, 2));
    let bh = xpp_hlen_of(pay);
    // the block's encoded length, bh + pay, is at most PR_CAP: Rust tempo's
    // consensus refuses a longer one (MAX_RLP_BLOCK_SIZE,
    // Block::try_from_execution_block). xe_sel_take's budget keeps it
    // there (node/propose.tl PR_HDR_RES), so a longer one is a selection
    // that miscounted: halt before writing it
    if xpp_buf == 0 || hl > XPP_CAP - 9 || pay > XPP_CAP - 9 || wadd(bh, pay) > PR_CAP {
        rt_fatal(70);
        return 0;
    }
    // the header item down to its place after the block's list header
    // (bh <= 9: a forward copy)
    mem_copy(xpp_buf + bh, xpp_buf + 9, hl);
    xpp_p = 0;
    xpp_hdr(0xc0, pay);
    xpp_hoff = bh;
    xpp_hlen = hl;
    xpp_rr_off = wadd(wadd(wsub(xpp_rr_at, 9), bh), 1);
    xpp_p = bh + hl;
    xpp_hdr(0xc0, t);
    k = xpp_bo;
    while k < n fuel PR_MAXTX {
        xpp_item_pf(k, n, 1);
        let rf = xe_ld32(bufaddr(xpp_refs) + k * 4);
        let bn = xpp_item(rf);
        if bn != 0 {
            xpp_item_big(rf, bn);
        }
        k = k + 1;
    }
    xpp_b(0xc0);                     // ommers
    xpp_b(0xc0);                     // withdrawals
    xpp_len = xpp_p;
    return xpp_p;
}

// TL_XE_BLKH: 1 when the helper's list in xsl_bb is this block's: the post
// whose root xpp_txroot took (its refs this block's n, xpp_th_take), and
// the helper's list answer that post's.
fn xpp_bh_ok(n: u64) -> u64 {
    if xpp_th_tq == 0 || xsl_sh == 0 || xsl_bb == 0 || n == 0 || n != xpp_th_n {
        return 0;
    }
    let sh = xsl_shp();
    if load64(sh + XSL_S_DONE) != xpp_th_tq || load64(sh + XSL_S_BOK) != xpp_th_tq {
        return 0;
    }
    if load64(sh + XSL_S_BT) > XPP_CAP {
        return 0;
    }
    return 1;
}

// TL_XE_BLKH: the block (xpp_block's layout) around the helper's list in
// xsl_bb: the header written at 9 of xpp_buf as xpp_block writes it, then
// the block's list header and the header copied in front of the list's
// header, and the ommers' and withdrawals' empty lists after it (as
// xe_x4.tl x4_rs_block around Z's). Its length with x4_bkp, xpp_hoff and
// xpp_hlen set, else 0 (nothing set: the caller builds it on L).
@after(pr_fee_own) @span(sr, 32, txr, 32, rr, 32, bl, 256) fn xpp_bh_block(ts_ms: Millis, view: View, sr: u64, txr: u64, rr: u64, bl: u64, gas: Gas) -> u64 {
    let t = load64(xsl_shp() + XSL_S_BT);
    if xpp_buf == 0 || t > XPP_CAP || xsl_bb == 0 {
        return 0;
    }
    let lh = xpp_hlen_of(t);
    xpp_sp = 0;
    xpp_p = 9;
    xpp_header(ts_ms, view, sr, txr, rr, bl, gas);
    let hl = wsub(xpp_p, 9);
    if hl > XSL_BODY || hl > XPP_CAP - 9 || lh > 9 {
        return 0;
    }
    let pay = wadd(wadd(hl, lh), wadd(t, 2));
    let bh = xpp_hlen_of(pay);
    let front = wadd(wadd(bh, hl), lh);
    if bh > 9 || front > XSL_BODY || pay > XPP_CAP - 9 || wadd(bh, pay) > PR_CAP {
        return 0;
    }
    // (bh <= 9: a forward copy, as xpp_block's)
    mem_copy(xpp_buf + bh, xpp_buf + 9, hl);
    xpp_p = 0;
    xpp_hdr(0xc0, pay);
    xpp_p = wadd(bh, hl);
    xpp_hdr(0xc0, t);
    let s = wsub(XSL_BODY, front);
    mem_copy(mem_sl(xsl_bbm(), XSL_BB, s, front), xpp_buf, front);
    // the ommers' and withdrawals' empty lists after the items
    let e = wadd(XSL_BODY, t);
    let ep = mem_sl(xsl_bbm(), XSL_BB, e, 2);
    store8(ep, 0xc0);
    store8(ep + 1, 0xc0);
    xsl_bs = s;
    xsl_bz = XslBz.Held;
    xpp_hoff = bh;
    xpp_hlen = hl;
    xpp_len = wadd(bh, pay);
    xpp_p = xpp_len;
    xpp_n_bh = wadd(xpp_n_bh, 1);
    return xpp_len;
}

// ---- the session ----

session XeBlock {
    -> XeSelected by xe_sel_take;
    XeSelected -> XeExecuted by xe_exec_run;
    XeExecuted -> XeSealed by xe_seal_block;
    XeSealed -> by xe_fin_keep;
}

// 1 on a validator of several (xpp_nv, the glue's) unless TL_XE_MULTI=0,
// and with TL_XE_MULTI=1 whatever the count; else 0, so a lone validator's
// pipeline is the one it had before the default (no stale=, held= or fnote=
// bookkeeping) unless TL_XE_MULTI=1 asks for it.
fn xpp_multi_on() -> u64 {
    if xpp_multi == 0 {
        xpp_multi = 1;
        if imp_env(bufaddr(xpp_kmulti), 12, 1) != 0 {
            xpp_multi = 2;
        }
        if imp_env(bufaddr(xpp_kmulti), 12, 0) != 0 {
            xpp_multi_x = 1;
        }
    }
    if xpp_multi == 2 && (xpp_nv > 1 || xpp_multi_x == 1) {
        return 1;
    }
    return 0;
}

// node/voter.tl: the block with digest d32 finalized (on the committed
// chain, whoever proposed it). With TL_XE_MULTI=1 our sealed block of that
// digest is marked final, its refs freed at the next xe_fin_poll.
@span(d32, 32) fn xe_fin_note(d32: u64) -> u64 {
    if xpp_multi_on() == 0 {
        return 0;
    }
    let i = xfn_find(d32);
    if i < XFN_N {
        xfn_fz[i] = 1;
        xpp_n_fnote = wadd(xpp_n_fnote, 1);
    }
    xe_src_fmark(d32);               // its queued refs marked dead (xe_src.tl)
    xe_src_sweep();                  // the queue's head a finalized block included (xe_src.tl)
    return 0;
}

// 1 when ref r's transaction is an expiring-nonce one whose valid_before is
// at or before the block's time ts_ms (s): the handler refuses it
// (valid_before <= now: hd_inv 4, and check_and_mark_expiring_nonce's
// window, code 3) in this block and every later one, so it is dropped,
// never retried (a retried one kept the queue at its cap with
// transactions no block could include).
fn xpp_expired(r: u64, ts_ms: Millis) -> u64 {
    let vb = load64(xe_src_rec(r) + XR_VB);
    let now: u64 = ts_ms / 1000;
    if vb != 0 && vb <= now {
        return 1;
    }
    return 0;
}

// The bytes the selection counts for a raw transaction of n bytes: its
// item in the block, the raw bytes and their RLP string header (a typed
// transaction's; a legacy one's item is its raw list, smaller), from the
// record's length alone (xpp_item_len reads the raw).
@total fn xpp_sel_len(n: u64) -> Len {
    return wadd(n, xpp_hlen_of(n));
}

// xe_sel_take's prefetch distance in refs (xe_src.tl xe_src_ahead).
const XPP_PFD = 16;
// Selection: refs popped from the ready queue into xpp_refs (xpp_n), up to
// the cap. Never fails (an empty block is a block). An expired ref
// (xpp_expired) is dropped as it is popped.
@budget(stage=xe_select, us_tx=0.3, ratchet=5.0, field=P.merge_us, per=P.t)
fn xe_sel_take(ts_ms: Millis, view: View) -> XeSelected {
    let t0 = imp_now_us();
    let cap = PR_MAXTX;
    xpp_selcap = 0;
    if vt_build_ms > 0 && xpp_xns > 0 {
        let el = wsub(imp_now_ms(), pr_t0);
        let left = 0;
        if vt_build_ms > el {
            left = vt_build_ms - el;
        }
        let d = wadd(xpp_xns, xpp_zns);
        if d == 0 {
            d = 1;
        }
        let c = wadd(wmul(wmul(left, 1000000) / d, 9) / 8, 64);
        if c < cap {
            cap = c;
            xpp_selcap = c;
        }
    } else if vt_build_ms > 0 && PR_COLD < cap {
        cap = PR_COLD;
        xpp_selcap = PR_COLD;
    }
    // no more than the execution runs (vt_build_maxtx: drivers' cap)
    if vt_build_maxtx > 0 && vt_build_maxtx < cap {
        cap = vt_build_maxtx;
    }
    // the cold tier's (xe_nst_d3.tl xn_selcap: over disk3 with
    // TL_D3X_SEALNB=1, from its stager ring's fill; none otherwise)
    let cc = xn_selcap(xpp_l_n);
    let ring = 0;
    if cc < cap {
        cap = cc;
        ring = 1;
    }
    if vt_build_empty == VtBuild.Empty {
        cap = 0;                     // (drivers: NB_EMPTY's empty block)
    }
    let glim = wmul(imp_p_gas_limit, PR_GAS_OVER);
    // the transactions' items' bytes (node/propose.tl PR_HDR_RES: the
    // block is then at most PR_CAP bytes, which xpp_block checks)
    let budget = wsub(PR_CAP - PR_HDR_RES, vt_extra_n);
    let sum = 0;
    let bytes = 0;
    let n = 0;
    let multi = xpp_multi_on();
    let nh = 0;
    let c = 0;
    xpp_l_gone = 0;
    xpp_l_expd = 0;
    if multi == 1 {
        pr_bid = wadd(pr_bid, 1);    // mh_held walks the parent's unfinalized chain once for this selection
    }
    xpp_l_full = 1;
    xpp_l_stop = 1;
    if ring == 1 && vt_build_empty != VtBuild.Empty {
        xpp_l_stop = 4;              // the cold tier's cap (xn_selcap) binds
    }
    // a ref a finalized block included (gone) or past its valid_before
    // (expired) is dropped for good and counts against XPP_DROPW, not the
    // walk's XSV_N: over the nodes' rate (n4 RATE 270000, every line at
    // every validator) the queue's head held 131072 such refs in a row and
    // the leader proposed an empty block (~30 of ~150 a run) having dropped
    // them, the next selection taking the transactions behind them
    let dr = 0;
    let it = 0;
    while n < cap && n < PR_MAXTX && c < XSV_N && dr < XPP_DROPW && it < XPP_WALK fuel XPP_WALK {
        it = it + 1;
        if wadd(sum, 21000) > glim {
            xpp_l_stop = 2;
            break;
        }
        if wadd(bytes, 128) > budget {
            xpp_l_stop = 3;
            break;
        }
        if multi == 1 {
            xe_src_ahead(XPP_PFD);
        }
        if xe_src_pop(1, bufaddr(xpp_refs) + n * 4) == 0 {
            xpp_l_full = 0;
            xpp_l_stop = 0;
            break;
        }
        let r = xe_ld32(bufaddr(xpp_refs) + n * 4);
        if multi == 1 {
            let g = xe_src_gone(r);
            if g == 1 {
                xe_st32(bufaddr(xpp_one), r);
                xe_src_fin(bufaddr(xpp_one), 1);
                xpp_l_gone = wadd(xpp_l_gone, 1);
                dr = dr + 1;
                continue;
            }
            if g == 2 && nh < XSV_N {
                xe_st32(mem_sl(bufaddr(xpp_held), XPP_HELDB, wmul(nh, 4), 4), r);
                nh = nh + 1;
                c = c + 1;
                continue;
            }
        }
        if xpp_expired(r, ts_ms) == 1 {
            xe_src_drop(r);
            xpp_l_expd = wadd(xpp_l_expd, 1);
            dr = dr + 1;
            continue;
        }
        c = c + 1;
        let x = xe_src_rec(r);
        sum = wadd(sum, load64(x + XR_GAS));
        bytes = wadd(bytes, xpp_sel_len(xr_raw_len(x)));
        n = n + 1;
    }
    // the check before each pop stops once no transaction of 128 bytes or
    // more fits, so the last one popped may take the block's bytes past
    // the budget (a full block of 257-byte transfers, or one over its
    // source's cell, up to XBG_MAX bytes, xe_src.tl's big store): it goes
    // back to the queue's head (before the held ones, popped earlier), the
    // next block's first
    if bytes > budget && n > 1 {
        n = n - 1;
        let x0 = xe_src_rec(xe_ld32(bufaddr(xpp_refs) + n * 4));
        bytes = wsub(bytes, xpp_sel_len(xr_raw_len(x0)));
        xe_src_requeue(xe_ld32(bufaddr(xpp_refs) + n * 4));
    }
    // the held ones back to the queue's head, in their order
    let k = nh;
    while k > 0 fuel XSV_N {
        k = k - 1;
        xe_src_requeue(xe_ld32(mem_sl(bufaddr(xpp_held), XPP_HELDB, wmul(k, 4), 4)));
    }
    xpp_l_held = nh;
    xpp_l_sn = n;
    xpp_l_sb = bytes;
    xpp_l_budget = budget;
    xpp_l_scap = cap;
    if xpp_l_scap > PR_MAXTX {
        xpp_l_scap = PR_MAXTX;
    }
    xpp_n_gone = wadd(xpp_n_gone, xpp_l_gone);
    xpp_n_held = wadd(xpp_n_held, nh);
    xpp_n = n;
    xpp_l_sel = wsub(imp_now_us(), t0);
    return 1;
}

// Ref i of the selection (xpp_refs; halts past it).
@insns(55) fn xpp_ref(i: u64) -> u64 {
    return xe_ld32(mem_sl(bufaddr(xpp_refs), XPP_REFB, wmul(i, 4), 4));
}

// Every ref of the block being built back to the queue's head, in order.
fn xpp_back_all() -> u64 {
    let n = xpp_n;
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    while n > 0 fuel PR_MAXTX {
        n = n - 1;
        xe_src_requeue(xe_ld32(bufaddr(xpp_refs) + n * 4));
    }
    xpp_n = 0;
    return 0;
}

// The senders the records hold as import.tl sender hints, for the refs
// from b on (the block xpp_block assembled).
fn xpp_hints(b: u64) -> u64 {
    let n = wsub(xpp_n, b);
    if n > PR_MAXTX || b > PR_MAXTX {
        rt_fatal(70);
        return 0;
    }
    let hb = imp_hint_m();
    let h = 0;
    let k = 0;
    while k < n && k < IMP_MAX_TX && wadd(b, k) < PR_MAXTX fuel PR_MAXTX {
        let x = xe_src_rec(xpp_ref(wadd(b, k)));
        if (xr_flags(x) & XR_F_SENDER) != 0 {
            store8(hb + k * 21, 0);
            mem_copy(hb + k * 21 + 1, x + XR_SENDER, 20);
            h = wadd(h, 1);
        } else {
            store8(hb + k * 21, 1);
        }
        k = k + 1;
    }
    imp_hint_n = n;
    return h;
}

// One build-mode execution of the block of xpp_refs on the state at the
// parent: 0, else its import code. Leaves the failed and cut refs out of
// xpp_refs (the failed retried at the queue's tail, the cut back at its
// head) and each kept tx's result in xpp_res; xpp_l_struck counts the
// failed ones. With TL_XE=3 the first x3_base() refs are the hot segment
// the kernel ran (src-tl/xe/xe_x3.tl x3_hot): the block executed here is
// the rest (the general segment), the import writing the hot segment and
// putting its receipts first (xe_hot_put).
@after(pr_fee_own) @grant(decode) fn xpp_exec_once(ts_ms: Millis, view: View, first: u64) -> u64 {
    let b = x3_base();
    if b > xpp_n {
        return ImpErr.UnavCap;
    }
    xpp_bo = b;
    let len = xpp_block(ts_ms, view, bufaddr(xpp_zero), bufaddr(xpp_eroot), bufaddr(xpp_eroot), bufaddr(xpp_zero), 0);
    xpp_bo = 0;
    let e = vt_decode(xpp_buf, len);
    if e != 0 {
        return e;
    }
    xpp_l_hint = xpp_hints(b);
    let n = wsub(xpp_n, b);
    imp_build = 1;
    imp_b_skip = 1;
    imp_b_deadline = 0;
    if first == 1 && vt_build_ms > 0 {
        // leave the measured time sealing takes (at most a third)
        let z = wmul(n, xpp_zns) / 1000000;
        if z > vt_build_ms / 3 {
            z = vt_build_ms / 3;
        }
        // (and TL_XE=3's one-time costs already spent: x3_once_us)
        imp_b_deadline = wsub(wadd(wadd(pr_t0, vt_build_ms), x3_once_us() / 1000), z);
    }
    imp_b_maxtx = vt_build_maxtx;
    imp_b_root_us = 0;
    // TL_XE_SEALH: this build's receipts trie posted to the helper (xe_rroot)
    xpp_rch_q = 0;
    if (xpp_rch == XppTh.On || xpp_rch == XppTh.Check) && xe_x4 == 0 {
        xpp_rch_arm = XppRchArm.Armed;
    }
    // (not handed to TL_WARM_BUILD's persistent workers: their records
    // follow the old path's build, and with them a Hand run executed 1.85
    // ms/tx against 0.09 without)
    // SCHED's switch point: with TL_XE=3 the kernel ran the leading hot
    // segment already (x3_hot, before the rounds); the import writes it
    // and executes the rest (the general tier).
    if xpp_srd == XppSrd.Unread {
        xpp_srd = XppSrd.Off;
        if imp_env(bufaddr(xpp_k_srd), 10, 1) != 0 {
            xpp_srd = XppSrd.On;
        }
        x4_rdef = X4Rdef.Off;
        if imp_env(bufaddr(xpp_k_rdef), 12, 1) != 0 {
            x4_rdef = X4Rdef.On;
        }
    }
    imp_b_rdefer = ImpRoot.Now;
    imp_b_rtk = 0;
    if xpp_srd == XppSrd.On {
        imp_b_rdefer = ImpRoot.Deferred;
    }
    x3_arm_on();
    let tx0 = imp_now_us();
    e = imp_execute(0);
    imp_b_rdefer = ImpRoot.Now;
    xpp_rch_arm = XppRchArm.Off;
    x3_arm_off(wsub(imp_now_us(), tx0));
    pr_stg[PR_G_ROOT] = wadd(pr_stg[PR_G_ROOT], imp_b_root_us);
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_deadline = 0;
    imp_b_maxtx = 0;
    if e != 0 {
        return e;
    }
    if n > PR_MAXTX || n > IMP_MAX_TX || xpp_n > PR_MAXTX {
        return ImpErr.UnavCap;
    }
    let sk = imp_skip_m();
    let cut = imp_b_cut;
    if cut > n {
        cut = n;
    }
    // the cut ones (all skipped) back to the head, last first
    let k = n;
    while k > cut fuel PR_MAXTX {
        k = k - 1;
        if wadd(b, k) < PR_MAXTX {
            xe_src_requeue(xpp_ref(wadd(b, k)));
        }
        xpp_l_cut = wadd(xpp_l_cut, 1);
    }
    let kept = 0;
    if imp_keep == 1 && imp_kept != 0 {
        kept = 1;
    }
    let j = b;
    k = 0;
    while k < cut && j <= wadd(b, k) && wadd(b, k) < PR_MAXTX fuel PR_MAXTX {
        let r = xpp_ref(wadd(b, k));
        if load8(sk + k) == 1 {
            if xpp_expired(r, ts_ms) == 1 {
                xe_src_drop(r);
                xpp_l_sx3 = wadd(xpp_l_sx3, 1);
                xpp_l_expd = wadd(xpp_l_expd, 1);
            } else {
                xe_src_retry(r);
                xpp_l_sinv = hd_inv_last;
            }
            xpp_l_struck = wadd(xpp_l_struck, 1);
        } else {
            if j < PR_MAXTX {
                xe_st32(mem_sl(bufaddr(xpp_refs), XPP_REFB, wmul(j, 4), 4), r);
                xpp_res[j] = xpp_result(kept, wadd(b, k));
            }
            j = wadd(j, 1);
        }
        k = k + 1;
    }
    xpp_n = j;
    return 0;
}

// Kept receipt k's status and gas used as a result word (1 when the RPC
// keeps no receipts: kept 0).
@insns(570) fn xpp_result(kept: u64, k: u64) -> u64 {
    if kept == 0 || k >= IMP_MAX_TX {
        return 1;
    }
    // imp_kept: 32 bytes a tx (node/import.tl imp_keep_tx), IMP_MAX_TX of them
    mem_copy(bufaddr(xpp_kw), wadd(imp_kept, k * 32), 32);
    return (load64(bufaddr(xpp_kw)) & 255) | ((load64(bufaddr(xpp_kw) + 16) & 4294967295) << 32);
}

// The general segment's footprints (refs b .. xpp_n of the selection: the
// block's refs past TL_XE=3's hot segment, every ref without it) interned
// into xe's key table before it runs (src-tl/xe/xe_fp.tl), then the new
// keys' hashed keys written in one batch (xk_hseal); without the key
// table here (no xe intake, TL_XE_SRC=0, or the offline builder: nobody
// ran xs_open), each counts as xfp_skip. xe_fin_keep frees the kids at the
// seal and xe_fin_poll reclaims them at finalization.
fn xpp_fp(b: u64) -> u64 {
    xfp_begin();
    let n = xpp_n;
    if b >= n || n > PR_MAXTX {
        return 0;
    }
    if xfp_on() == 0 {
        return xfp_skip(n - b);
    }
    let o = xs_own(XFP_SITE);
    let k = b;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        xfp_intern(o, xe_src_rec(xpp_ref(k)));
        k = k + 1;
    }
    // the new kids' hashed keys, 8 at a time (xe_st.tl xk_hseal)
    xk_hseal(o);
    return 0;
}

// Execution: the block executed until no failed tx is left in it (at most
// XPP_ROUNDS times; each time again on the state at the parent, nanc
// unfinalized ancestors under it). 0 when it failed whole (xpp_code; its
// refs back to the queue's head).
@after(pr_fee_own) @grant(decode) fn xe_exec_run(b: XeSelected, ts_ms: Millis, view: View, nanc: u64) -> XeExecuted {
    let t0 = imp_now_us();
    xpp_dirty = 0;
    xpp_l_struck = 0;
    xpp_l_sx3 = 0;
    xpp_l_sinv = 0;
    xpp_l_cut = 0;
    xpp_th_post();                     // TL_XE_TXRH: the transactions root on xe_seal.tl's helper while L executes
    x3_hot(bufaddr(xpp_par), ts_ms);   // TL_XE=3: the hot segment on the kernel (xe_x3.tl)
    xpp_th_again();                    // (and again when the hot segment reordered the block)
    xpp_fp(x3_base());                 // the general segment's footprints (xe_fp.tl)
    let rounds = 0;
    let e = 0;
    while rounds < XPP_ROUNDS fuel XPP_ROUNDS {
        if rounds > 0 {
            x4s_round();                 // TL_XE_S: the hot segment stays S's open block (xe_x4.tl)
            e = vt_at(nanc, 0, 0);
            if e != 0 {
                break;
            }
        }
        x4s_rmore = X4sRmore.Last;
        if rounds + 1 < XPP_ROUNDS {
            x4s_rmore = X4sRmore.More;   // TL_XE_S: a struck transaction runs another round (x4s_hold)
        }
        let s0 = xpp_l_struck;
        let first = 0;
        if rounds == 0 {
            first = 1;
        }
        e = xpp_exec_once(ts_ms, view, first);
        rounds = rounds + 1;
        if e != 0 || xpp_l_struck == s0 {
            break;
        }
        xpp_dirty = 1;
        if rounds < XPP_ROUNDS {
            xpp_dirty = 0;
        }
    }
    x4s_rmore = X4sRmore.Last;
    xpp_l_rounds = rounds;
    if e != 0 {
        x3_after(0);
        xpp_l_exe = wsub(imp_now_us(), t0);
        x3_done(xpp_l_exe);
        xpp_code = e;
        xpp_back_all();
        return 0;
    }
    x3_after(1);                     // TL_XE=3: the cache follows the general segment's writes
    xpp_l_exe = wsub(imp_now_us(), t0);
    x3_done(xpp_l_exe);
    return 1;
}

// The transactions root of xpp_refs over their kept raw bytes into xpp_txr
// (node/propose.tl pr_root's trie, built as xe/xe_seal.tl's ordered trie:
// xsl_root, bottom-up with keccak256_many): 0, else ImpErr.UnavTrie. With
// TL_XE_TXRH the helper's answer to this block's post when it has one
// (xpp_th_take); with TL_XE_TXRH=2 L's too, and the two compared.
fn xpp_txroot() -> u64 {
    let n = xpp_n;
    let q = xpp_th_q;
    xpp_th_q = 0;
    xpp_th_tq = 0;
    xpp_l_thw = 0;
    if n == 0 {
        mem_copy(bufaddr(xpp_txr), bufaddr(xpp_eroot), 32);
        return 0;
    }
    // the halt's code: 70, n past PR_MAXTX; 75, TL_XE_TXRH=2's difference
    let die = 70;
    if n <= PR_MAXTX {
        let h = 0;
        if q != 0 {
            h = xpp_th_take(q, n);
        }
        if h == 0 && (xpp_th == XppTh.On || xpp_th == XppTh.Check) {
            xpp_n_thl = wadd(xpp_n_thl, 1);
        }
        if h == 1 && xpp_th != XppTh.Check {
            mem_copy(bufaddr(xpp_txr), bufaddr(xpp_thr), 32);
            xpp_th_tq = q;
            return 0;
        }
        if xsl_ready == XslReady.Unset {
            xsl_init();
        }
        let k = 0;
        while k < n fuel PR_MAXTX {
            let r = xe_ld32(bufaddr(xpp_refs) + k * 4);
            let len = xr_raw_len(xe_src_rec(r));
            xsl_val(k, xe_src_raw(r, len), len);
            k = k + 1;
        }
        if xsl_root(n, bufaddr(xpp_txr)) != 0 {
            return ImpErr.UnavTrie;
        }
        if h == 0 || mem_eq(bufaddr(xpp_txr), bufaddr(xpp_thr), 32) == 1 {
            return 0;
        }
        xpp_th_say(bufaddr(xpp_th_m1), 80);
        put_num(wadd(imp_p_number, 1));
        put(10);
        flush();
        die = 75;
    }
    return xpp_die(die);
}

// The seal's halt with code c (TL_XE_TXRH=2 and TL_XE_SEALH=2: 75, a root
// the helper and L differ on; 70, xpp_txroot past PR_MAXTX); 0 goes on.
fn xpp_die(c: u64) -> u64 {
    if c != 0 {
        rt_fatal(c);
    }
    return 0;
}

// The message at m (at most mn bytes, up to its first 0) on stdout.
@span(m, mn) fn xpp_th_say(m: u64, mn: u64) -> u64 {
    let i = 0;
    while i < mn && load8(m + i) != 0 fuel 80 {
        put(load8(m + i));
        i = i + 1;
    }
    return 0;
}

// TL_XE_TXRH's helper, once (node/val_glue.tl node_start, or the offline
// builder's first proposal, drivers/node_build_xe.tl nb_propose; after the
// forks of xe's intake, xe_in.tl xin_start, so admission's pool slab and the big
// store are mapped and shared; the v0 feed's slabs by then too, xsv_init):
// xe_seal.tl's xsl_start forked without the node's large private mappings
// (xe_x4.tl x4_fork_skip, as TL_XE=4's sealer) and moved off the pinned
// leader's core (lib/layout.tl ly_child_of). 1 when it runs, else 0 (off,
// the raw bytes not shared, or the fork failed): the root stays on L.
fn xpp_th_start() -> u64 {
    if xpp_th != XppTh.Unread {
        return 0;
    }
    xpp_th = XppTh.Off;
    xpp_rch = XppTh.Off;
    let m = imp_env(bufaddr(xsv_k_th), 11, 0);
    // TL_XE_SEALH: both roots
    let rh = imp_env(bufaddr(xsv_k_sh), 12, xsv_sh_def());
    if rh > m {
        m = rh;
    }
    if m == 0 {
        return 0;
    }
    let sh = xsv_rawsh;
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            sh = 1;
        }
    }
    if sh == 0 {
        xpp_th_say(bufaddr(xpp_th_m2), 80);
        put(10);
        flush();
        if rh == 0 {
            return 0;
        }
    }
    if xsl_ready == XslReady.Unset {
        xsl_init();
    }
    flush();
    // TL_XE_RRH2 (default 1, with the receipts root on the helper): a
    // second helper hashes the upper half of the receipts trie's deepest
    // level (xe_seal.tl xsl_serve2) while the first hashes the rest
    xsl_h2want = XslH2.One;
    // (not under TL_XE=4, whose sealer roots the receipts: the helper roots
    // the transactions alone there)
    if rh != 0 && imp_env(bufaddr(xpp_k_rrh2), 11, 1) != 0 && imp_env(bufaddr(xe_k1), 6, 0) != 4 {
        xsl_h2want = XslH2.Two;
    }
    xsl_bbwant = XslBbWant.Off;
    if sh != 0 && imp_env(bufaddr(xpp_k_blkh), 11, 1) != 0 {
        xsl_bbwant = XslBbWant.On;
    }
    x4_fork_skip(1);
    let e = xsl_start();
    x4_fork_skip(0);
    if e != 0 {
        return 0;
    }
    ly_child_of(xsl_hpid);
    if xsl_h2pid != 0 {
        ly_child_of(xsl_h2pid);
    }
    if sh != 0 {
        xpp_th = XppTh.On;
        if m >= 2 {
            xpp_th = XppTh.Check;
        }
    }
    if rh != 0 {
        xpp_rch = XppTh.On;
        if rh >= 2 {
            xpp_rch = XppTh.Check;
        }
    }
    return 1;
}

// The selection's (address, length) pairs posted to the helper (xe_exec_run,
// before the execution's first step), so it hashes them while L executes;
// the refs kept as posted (xpp_th_take compares them). Nothing when the
// helper is off or gone, or the block is empty.
fn xpp_th_post() -> u64 {
    xpp_th_q = 0;
    if xpp_th == XppTh.Unread || xpp_th == XppTh.Off || xsl_sh == 0 {
        return 0;
    }
    let n = xpp_n;
    if n == 0 || n > PR_MAXTX || n > XSL_MAXN {
        return 0;
    }
    let k = 0;
    while k < n fuel PR_MAXTX {
        let r = xe_ld32(bufaddr(xpp_refs) + k * 4);
        let len = xr_raw_len(xe_src_rec(r));
        if len == 0 || len > XSL_VMAX {
            // xsl_val would refuse it: xpp_txroot puts them again and
            // refuses the block on L, as without the helper
            return 0;
        }
        xsl_val(k, xe_src_raw(r, len), len);
        k = k + 1;
    }
    mem_copy(bufaddr(xpp_th_refs), bufaddr(xpp_refs), wmul(n, 4));
    xpp_th_n = n;
    xpp_th_q = xsl_hpost(n);
    return 0;
}

// After TL_XE=3's hot segment (x3_hot): when it changed the block's refs
// (x3_order: the hot segment first, the rest after it; a gas cut) and the
// helper already answered the first post, the block's refs posted again,
// so the general segment's execution overlaps their root; while the helper
// still works on the first post, nothing (the seal's xpp_th_take finds the
// refs changed, and L roots them).
fn xpp_th_again() -> u64 {
    let q = xpp_th_q;
    let n = xpp_n;
    if q == 0 {
        return 0;
    }
    if n > PR_MAXTX {
        return 0;
    }
    let nb = n * 4;
    if n == xpp_th_n && mem_eq(mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), mem_sl(bufaddr(xpp_th_refs), XPP_REFB, 0, nb), nb) == 1 {
        return 0;
    }
    if xsl_hdone(q) == 0 {
        return 0;
    }
    return xpp_th_post();
}

// At the seal, the helper's answer to post q into xpp_thr: 1 when the
// block's n refs are those posted, in their order, and the helper rooted
// them; else 0 (the refs changed after the post, the helper died or refused
// them), and L roots them. An answer not waited for is left unread: the
// next post waits for it first (xsl_hpost).
fn xpp_th_take(q: u64, n: u64) -> u64 {
    if n != xpp_th_n || n > PR_MAXTX {
        return 0;
    }
    let nb = n * 4;
    if mem_eq(mem_sl(bufaddr(xpp_refs), XPP_REFB, 0, nb), mem_sl(bufaddr(xpp_th_refs), XPP_REFB, 0, nb), nb) == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    let e = xsl_hwait(q, bufaddr(xpp_thr));
    xpp_l_thw = wsub(imp_now_us(), t0);
    if e != 0 {
        return 0;
    }
    xpp_n_th = wadd(xpp_n_th, 1);
    return 1;
}

// node/import.tl's build, its receipts root: the open trie (store/
// trie_iface.tl's, from trie_begin: the receipts, keys 0..n-1 in order) by
// xe_seal.tl's ordered trie (xsl_mpt_root: bottom-up, keccak256_many
// batches, no sort) rather than mpt_root, then closed as trie_root closes
// it (its mark popped, mpt.tl's arena truncated to it): 1. 0 with the trie
// open and nothing changed when it does not apply (one entry, or keys not
// from 0, as TL_XE=4's general receipts): the caller's trie_root roots it.
// TL_XE_SEALH: in xpp_exec_once's build (armed) the trie is posted to
// xe_seal.tl's helper first (xsl_rpost); posted, and (=1) out is a
// placeholder, the empty root, and the trie closed: the seal takes the
// root (xpp_rch_take). =2, or a post refused: rooted here as well.
@span(out, 32) fn xe_rroot(out: u64) -> u64 {
    if sti_depth == 0 {
        return 0;
    }
    if xsl_ready == XslReady.Unset {
        xsl_init();
    }
    let m = sti_marks[sti_depth - 1];
    let arm = 0;
    if xpp_rch_arm == XppRchArm.Armed {
        xpp_rch_arm = XppRchArm.Off;
        arm = 1;
        xpp_rch_q = xsl_rpost(m);
        if xpp_rch_q != 0 && xpp_rch == XppTh.On {
            mem_copy(out, bufaddr(xpp_eroot), 32);
            sti_depth = sti_depth - 1;
            mpt_truncate(m);
            return 1;
        }
    }
    if xsl_mpt_root(m, out) == 0 || sti_depth == 0 {
        return 0;
    }
    if arm == 1 && xpp_rch_q == 0 {
        xpp_n_rchl = wadd(xpp_n_rchl, 1);
    }
    sti_depth = sti_depth - 1;
    mpt_truncate(m);
    return 1;
}

// node/import.tl imp_sv_end: 1 when the streamed block's receipts root is
// on xe_seal.tl's helper (xe_x3v.tl xe_sv_rpost posted it), so the finish
// takes the state root first and the receipts root after it
// (xe_sv_rroot), else 0.
fn xe_sv_rposted() -> u64 {
    if x3s_rq != 0 {
        return 1;
    }
    return 0;
}

// imp_sv_end's receipts root: the helper's answer to the stream's post
// (xsl_rwait; its copy in the region rooted on L, xsl_rlocal, when the
// helper died or refused), then the receipts trie closed as xe_rroot
// closes it: 1. Without a post, or when neither gives a root (the trie
// still open): xe_rroot's.
@span(out, 32) fn xe_sv_rroot(out: u64) -> u64 {
    let q = x3s_rq;
    x3s_rq = 0;
    if q == 0 || sti_depth == 0 {
        return xe_rroot(out);
    }
    let m = sti_marks[sti_depth - 1];
    // TL_SV_RDIRECT: the values only in the helper's region, the trie empty
    let tw = 0;
    if x3s_rd == X3sRd.Direct {
        if m != mpt_n {
            tw = 1;
        }
    } else if m >= mpt_n || mpt_n - m != xsl_rn {
        tw = 1;
    }
    if tw == 1 {
        xsl_rwait(q, bufaddr(xsl_hrr));  // (its answer goes nowhere: the trie is not the post's)
        return xe_rroot(out);
    }
    if xsl_rwait(q, out) != 0 {
        if xsl_rlocal(out) != 0 {
            return xe_rroot(out);
        }
    }
    x3s_n_rh = wadd(x3s_n_rh, 1);
    sti_depth = sti_depth - 1;
    mpt_truncate(m);
    return 1;
}

// At the seal, the helper's receipts root for post q (the block's last
// build's, xe_rroot) into xpp_rr: 0. Its answer lost (the helper died) or
// refused, L roots its own copy of the trie (xsl_rlocal). TL_XE_SEALH=2:
// xpp_rr holds L's root already (xe_rroot), and the helper's answer, or
// L's copy rooted when the answer is lost, differing from it exits 75.
// ImpErr.UnavTrie when L's copy cannot be rooted.
fn xpp_rch_take(q: u64) -> u64 {
    let t0 = imp_now_us();
    let e = xsl_rwait(q, bufaddr(xpp_rchr));
    xpp_l_rchw = wsub(imp_now_us(), t0);
    xpp_l_rq = xsl_rtime(0);
    xpp_l_rc = xsl_rtime(1);
    xpp_l_r2 = xsl_rtime(2);
    if e == 0 {
        xpp_n_rch = wadd(xpp_n_rch, 1);
        if xpp_rch != XppTh.Check {
            mem_copy(bufaddr(xpp_rr), bufaddr(xpp_rchr), 32);
            return 0;
        }
    } else {
        xpp_n_rchl = wadd(xpp_n_rchl, 1);
        if xpp_rch != XppTh.Check {
            if xsl_rlocal(bufaddr(xpp_rr)) != 0 {
                return ImpErr.UnavTrie;
            }
            return 0;
        }
        if xsl_rlocal(bufaddr(xpp_rchr)) != 0 {
            return ImpErr.UnavTrie;
        }
    }
    if mem_eq(bufaddr(xpp_rr), bufaddr(xpp_rchr), 32) == 1 {
        return 0;
    }
    xpp_th_say(bufaddr(xpp_rch_m1), 80);
    put_num(wadd(imp_p_number, 1));
    put(10);
    flush();
    return xpp_die(75);
}

// TL_XE_SEALH: the receipts root at xpp_rr written over the placeholder
// the header xpp_block wrote holds (xpp_rr_off: the 32 bytes after its
// string's 0xa0, inside the header item, which must hold xpp_rr_ph, the
// receipts root xpp_block was given): 0, else ImpErr.UnavTrie (nothing
// written: the seal refuses the block).
fn xpp_rr_put() -> u64 {
    let o = xpp_rr_off;
    if xpp_buf == 0 || o < 1 || o > XPP_CAP - 32 || o < xpp_hoff || wadd(o, 32) > wadd(xpp_hoff, xpp_hlen) || load8(xpp_buf + o - 1) != 0xa0 || mem_eq(xpp_buf + o, bufaddr(xpp_rr_ph), 32) == 0 {
        return ImpErr.UnavTrie;
    }
    mem_copy(xpp_buf + o, bufaddr(xpp_rr), 32);
    return 0;
}

// TL_XE_SRD: the state root at xpp_sr written over the placeholder the
// header xpp_block wrote holds (the 32 bytes of the string two before the
// receipts root's, xpp_rr_off - 66: state, transactions and receipts roots
// are consecutive 33-byte strings, xpp_header; it must hold xpp_sr_ph): 0,
// else ImpErr.UnavStateRoot (nothing written: the seal refuses the block).
fn xpp_sr_put() -> u64 {
    let o = wsub(xpp_rr_off, 66);
    if xpp_buf == 0 || xpp_rr_off < 67 || o < 1 || o > XPP_CAP - 32 || o < xpp_hoff || wadd(o, 32) > wadd(xpp_hoff, xpp_hlen) || load8(xpp_buf + o - 1) != 0xa0 || mem_eq(xpp_buf + o, bufaddr(xpp_sr_ph), 32) == 0 {
        return ImpErr.UnavStateRoot;
    }
    mem_copy(xpp_buf + o, bufaddr(xpp_sr), 32);
    return 0;
}

// TL_XE4_RDEF: the bloom at xpp_bl written over the placeholder the header
// xpp_block wrote holds (the 256 bytes of the string right after the
// receipts root's, xpp_rr_off + 32: 0xb9 0x01 0x00, then the bloom, xpp_header;
// it must hold xpp_bl_ph): 0, else ImpErr.UnavTrie (nothing written).
fn xpp_bl_put() -> u64 {
    let o = wadd(xpp_rr_off, 35);
    if xpp_buf == 0 || xpp_rr_off < 1 || o < 3 || o > XPP_CAP - 256 || o < xpp_hoff || wadd(o, 256) > wadd(xpp_hoff, xpp_hlen) || load8(xpp_buf + o - 3) != 0xb9 || load8(xpp_buf + o - 2) != 0x01 || load8(xpp_buf + o - 1) != 0x00 || mem_eq(xpp_buf + o, bufaddr(xpp_bl_ph), 256) == 0 {
        return ImpErr.UnavTrie;
    }
    mem_copy(xpp_buf + o, bufaddr(xpp_bl), 256);
    return 0;
}

// The block's hashes kept for its finalization (node/pr_hx.tl pr_hx_seal's,
// from the records: TL_FIN_HX as there) and the JSON-RPC's store
// (node/val_rpc.tl rs_hx_has), in a slot of mempool.tl's mp_hx ring of
// their own, so sealing block N+1 before N finalizes keeps N's. Over
// admission (TL_XE_SRC=1) only the general records' are marked pooled
// (mempool.tl mp_hx_pmark): its hot transactions never entered the
// consensus process's mempool (xe/xe_in.tl), so its finalization (voter.tl
// vt_fin_ovl, mempool.tl mp_seen_n) takes out of the mempool only what the
// mempool holds, instead of an included-set entry and a pool probe for
// every transaction.
// 1 when ref r's transaction came from the consensus process's mempool:
// every record of the v0 feed, a general record of admission's
// (xe_src_adm.tl xsa_mpos), not a hot one.
fn xpp_pooled(r: u64) -> u64 {
    if XSV_ADM == 1 {
        if xin_src_on() == 1 {
            if xsa_mpos(r) == 0 {
                return 0;
            }
        }
    }
    return 1;
}

machine XeSkp {
    Off, Held = 1;
    * -> Off;
    * -> Held;
}
var xe_skp: XeSkp;                   // Held while xe_seal_keep_pre's hashes wait for the digest
// The leader's last XSB_N sealed blocks, for admission's balances
// (xe_src_adm.tl xsa_sbal): at slot k % XSB_N the build that sealed it
// (xsb_seq + 1 when it sealed), 1 when the kernel's cache followed all of
// it (xsb_pure: the leader's build, the cache live to the seal) and its
// digest. x3_put_bal keeps each pathUSD balance it writes in xsb_bal's
// plane for its build (xsb_cell: the build % XSB_N) stamped with the build
// (xsb_seq + 1), so the committed head's values outlive the builds the
// leader runs ahead of it; a write of the general segment (xe_x3.tl
// x3_inv's x3_bal_sync) clears that stamp; every seal, sealed or not, ends
// the build (xsb_seq + 1), so a dropped build's stamps match no block.
// XA_SBR: the first build that stamped the account's record since it was
// set (xe_idx.tl clears it), so a cell an earlier record at the index left
// is not taken.
// xsb_tid1: pathUSD's token id + 1 once admission named it (0: x3_put_bal
// stamps nothing).
const XSB_N = 4;
const XSB_PL = 67108864;       // a plane: XE_MAXA cells of 32 bytes
const XSB_BALB = 268435456;    // XSB_N planes
var xsb_seq: u64;              // builds ended; the current one's stamp is xsb_seq + 1
var xsb_k: u64;
var xsb_run: [u64; 4];
var xsb_pure: [u64; 4];
var xsb_dg: [u8; 128];
var xsb_tid1: u64;
var xsb_bal: [u8; 268435456];  // per build plane, per account (lo, hi, build): the pathUSD balance x3_put_bal last wrote

// Account i's cell in build r's plane of xsb_bal.
@span(return, 32) @pre(i < XE_MAXA) fn xsb_cell(r: u64, i: u64) -> u64 {
    return mem_sl(bufaddr(xsb_bal), XSB_BALB, XSB_PL * (r % XSB_N) + 32 * i, 32);
}

// x3_sealed: the build ends; when sealed (ok 1), out its digest and pure 1
// when the kernel wrote every balance of it.
@span(d32, 32) fn xsb_note(ok: u64, pure: u64, d32: u64) -> u64 {
    if ok == 1 {
        let s = xsb_k % XSB_N;
        xsb_k = wadd(xsb_k, 1);
        xsb_run[s] = wadd(xsb_seq, 1);
        xsb_pure[s] = pure;
        mem_copy(mem_sl(bufaddr(xsb_dg), 128, 32 * s, 32), d32, 32);
    }
    xsb_seq = wadd(xsb_seq, 1);
    return 0;
}

// The build that sealed the node's committed head (imp_p_hash, the state
// admission's reads see) when the cache followed that build to the seal
// (each account whose XA_SBR it stamps holds the head's balance in
// xsb_bal: the kernel wrote it last); 0 none.
fn xsb_head() -> u64 {
    if imp_p_hash == 0 {
        return 0;
    }
    let s = 0;
    while s < XSB_N fuel XSB_N {
        if xsb_pure[s] == 1 && mem_eq(mem_sl(bufaddr(xsb_dg), 128, 32 * s, 32), imp_p_hash_m(), 32) == 1 {
            return xsb_run[s];
        }
        s = s + 1;
    }
    return 0;
}

@span(d32, 32) fn xe_seal_keep(d32: u64) -> u64 {
    if xe_skp == XeSkp.Held {
        xe_skp = XeSkp.Off;
        mp_hx_close(d32, xpp_n);
        vt_n_hxkeep = wadd(vt_n_hxkeep, 1);
        return 0;
    }
    if xe_seal_keep_pre() == 1 {
        xe_skp = XeSkp.Off;
        mp_hx_close(d32, xpp_n);
        vt_n_hxkeep = wadd(vt_n_hxkeep, 1);
    }
    return 0;
}

// xe_seal_keep's hashes copied ahead of the digest they are kept under
// (the slot opened and filled, its close left to xe_seal_keep; a seal
// that never keeps leaves the slot stale, as mp_hx_open found it): 1 when
// copied (xe_skp Held), else 0.
fn xe_seal_keep_pre() -> u64 {
    xe_skp = XeSkp.Off;
    let mode = imp_env(bufaddr(pr_hx_k), 10, 1);
    let n = xpp_n;
    if mode == 0 || imp_b_defer == 1 || mp_on == MpWatch.Off || mp_h == 0 || n > PR_MAXTX || n > MP_HXN {
        return 0;
    }
    mp_hx_open();
    let adm = 0;
    if XSV_ADM == 1 {
        adm = xin_src_on();
    }
    if adm == 1 {
        mp_hx_pclear(n);
    }
    let k = 0;
    while k < n && k < MP_HXN fuel PR_MAXTX {
        // the hash XPP_HPF records ahead: each is a miss in admission's
        // pool slab, which the copy below otherwise waits on in turn
        let ka = k + XPP_HPF;
        if ka < n && ka < MP_HXN {
            prefetch(xe_src_rec(xe_ld32(bufaddr(xpp_refs) + ka * 4)) + XR_HASH);
        }
        let r = xe_ld32(bufaddr(xpp_refs) + k * 4);
        let x = xe_src_rec(r);
        mem_copy(mp_hxp(k), x + XR_HASH, 32);
        if adm == 1 && xpp_pooled(r) == 1 {
            mp_hx_pmark(k);
        }
        k = k + 1;
    }
    if mode == 2 && n > 1 {
        mem_copy(mp_hxp(1), mp_hxp(0), 32);
    }
    xe_skp = XeSkp.Held;
    return 1;
}

// node/voter.tl vt_fin_ovl, when the pool's kept hashes for this block are
// gone (mempool.tl's mp_hx ring gave its slot to later blocks' before this
// one finalized): our sealed block with digest d32 gets them back from its
// records (xe_fin_keep's refs, which stay ours until xe_fin_poll frees
// them), each its XR_HASH, the hash the front worker took of the bytes the
// block holds (xe_fe.tl), as xe_seal_keep took them; 1 when kept, else 0
// (not ours, no longer kept, or not kept by TL_FIN_HX).
@span(d32, 32) fn xe_fin_hx(d32: u64) -> u64 {
    let i = xfn_find(d32);
    if i >= XFN_N || xfn_on[i] == 0 {
        return 0;
    }
    let mode = imp_env(bufaddr(pr_hx_k), 10, 1);
    let n = xfn_cnt[i];
    if mode == 0 || mp_on == MpWatch.Off || mp_h == 0 || n > PR_MAXTX || n > MP_HXN {
        return 0;
    }
    mp_hx_open();
    let adm = 0;
    if XSV_ADM == 1 {
        adm = xin_src_on();
    }
    if adm == 1 {
        mp_hx_pclear(n);
    }
    let o = xfn_off[i];
    let k = 0;
    while k < n && k < MP_HXN fuel PR_MAXTX {
        let r = xe_ld32(bufaddr(xfn_refs) + (wadd(o, k) % XFN_RN) * 4);
        let x = xe_src_rec(r);
        mem_copy(mp_hxp(k), x + XR_HASH, 32);
        if adm == 1 && xpp_pooled(r) == 1 {
            mp_hx_pmark(k);
        }
        k = k + 1;
    }
    if mode == 2 && n > 1 {
        mem_copy(mp_hxp(1), mp_hxp(0), 32);
    }
    mp_hx_close(d32, n);
    xpp_n_fhx = wadd(xpp_n_fhx, 1);
    return 1;
}

// Seal: 1 with the digest at out, the block kept as a verified candidate
// on parent; else 0 (vt_propose_code).
// ---- TL_PIPE_VERIFY: the verified parent's root before this block's seal ----
// xe/xe_glue.tl's vgl_verify_root arms it around the build it runs on a
// peer's block whose state root it left posted (docs/engine/pipe_verify.md):
// between this block's execution (r3 rooted the parent meanwhile) and its
// seal, the parent's root is taken (xpv_st_attach: xe/xe_pv_mem.tl or
// xe_pv_d3.tl) and compared with the parent's header. Unequal, the seal is
// refused, so no block is ever sealed on a parent whose root did not
// compare. A build that stops before its seal leaves it armed: the glue
// takes the root then (xpv_take).
machine XpvArm {
    Off, Armed = 1;
    * -> Off;
    * -> Armed;
}
var xpv_armed: XpvArm;
var xpv_num: u64;                  // the parent's number
var xpv_ok: u64;                   // 1: the last take compared equal
var xpv_rt: [u8; 32];              // the parent's root from the store
var xpv_wait: u64;                 // the last take's wait (us)

// The parent's root taken and compared with its header's (node/import.tl
// imp_v_hroot): 1 when equal.
fn xpv_take() -> u64 {
    xpv_armed = XpvArm.Off;
    xpv_ok = 0;
    let t0 = imp_now_us();
    let e = xpv_st_attach(xpv_num, bufaddr(xpv_rt));
    xpv_wait = wsub(imp_now_us(), t0);
    if e == 0 && mem_eq(bufaddr(xpv_rt), bufaddr(imp_v_hroot), 32) == 1 {
        xpv_ok = 1;
    }
    return xpv_ok;
}

// The block x4_bkp holds (len bytes), when it is not the builder's
// buffer, copied into it (rep movsb: node/voter.tl vt_copy): 1 copied.
fn xpp_keep_cp(len: Len) -> u64 {
    let b = x4_bkp();
    if b == 0 || xpp_buf == 0 || b == xpp_buf || len > XPP_CAP || len < 4096 {
        return 0;
    }
    vt_copy(mem_sl(xpp_buf, XPP_CAP, 0, len), b, XPP_CAP, len);
    xpp_n_kcp = wadd(xpp_n_kcp, 1);
    return 1;
}

// The build's deferred state root into xpp_sr: the state process's under
// TL_XE_S (xe_x4.tl x4s_take), else the state's.
fn xpp_root_take(tk: u64) -> u64 {
    if x4s_on() == 1 {
        return x4s_take(tk, bufaddr(xpp_sr));
    }
    return state_root_take(tk, bufaddr(xpp_sr));
}

@budget(stage=xe_seal, us_tx=1.5, ratchet=20, field=P.seal_us, per=P.t)
@run @after(pr_fee_own) @grant(decode) @span(parent, 32, out, 32) fn xe_seal_block(b: XeExecuted, parent: u64, ts_ms: Millis, view: View, out: u64) -> XeSealed {
    let t0 = imp_now_us();
    xe_skp = XeSkp.Off;
    ovl_seal_drop();
    if xpv_armed == XpvArm.Armed && xpv_take() == 0 {
        // the parent's root did not compare: this block is never sealed
        vt_rewind();
        vt_propose_code = PrNoBlock.Invalid;
        xpp_l_seal = wsub(imp_now_us(), t0);
        return 0;
    }
    mem_copy(bufaddr(xpp_sr), imp_root_m(), 32);
    mem_copy(bufaddr(xpp_rr), imp_b_rroot_m(), 32);
    mem_copy(bufaddr(xpp_bl), imp_bloom_m(), 256);
    xpp_gas = imp_b_gas;
    let reached = imp_reach_word();
    let num = wadd(imp_p_number, 1);
    // TL_XE_RSEAL=1: the sealer's transactions root and list, when its
    // answer for this block holds them (xe_x4.tl x4_rs_ok)
    let zs = x4_rs_ok(xpp_n);
    // TL_XE_SRD: the build's deferred state root, taken once the block is
    // written (or first, before the sealer's block)
    let tk = imp_b_rtk;
    imp_b_rtk = 0;
    xpp_l_srw = 0;
    // TL_XE_SP: sealed over a placeholder root (a provisional digest), the
    // root's ticket left to xsp_propose, which writes the root later
    // (xsp_fix)
    if xsp_prov == XspProv.On && tk != 0 {
        xsp_tk = tk;
        tk = 0;
        mem_copy(bufaddr(xpp_sr), bufaddr(xsp_ph), 32);
    }
    if tk != 0 && zs == 1 {
        let ts0 = imp_now_us();
        xpp_root_take(tk);
        xpp_l_srw = wsub(imp_now_us(), ts0);
        tk = 0;
    }
    // TL_XE_SEALH: the receipts root the build posted (xe_rroot), taken
    // once the block is written (or before the sealer's block)
    let rq = xpp_rch_q;
    xpp_rch_q = 0;
    xpp_l_rchw = 0;
    let te = 0;
    if zs == 1 {
        x4_rs_txr(bufaddr(xpp_txr));
        if rq != 0 {
            te = xpp_rch_take(rq);
            rq = 0;
        }
    } else {
        te = xpp_txroot();
    }
    let t1 = imp_now_us();
    if te != 0 {
        vt_rewind();
        vt_propose_code = te;
        xpp_l_seal = wsub(imp_now_us(), t0);
        return 0;
    }
    let len = 0;
    xsl_bz = XslBz.Gone;
    if zs == 1 {
        len = x4_rs_block(ts_ms, view, bufaddr(xpp_sr), bufaddr(xpp_txr), bufaddr(xpp_rr), bufaddr(xpp_bl), xpp_gas);
    }
    // TL_XE_BLKH: the helper's list, with the state and receipts roots
    // taken first (as the sealer's block, zs), so the header is written
    // once with them
    if len == 0 && zs == 0 && xpp_bh_ok(xpp_n) == 1 {
        // with no block to write, the overlay's records first (node/
        // state_full.tl ovl_seal_pre), while r3 and the helper finish
        // the state and receipts roots; ovl_seal below files them under
        // the digest, or they are dropped
        if xpp_dirty == 0 && vt_self_check == 0 {
            if ovl_on() == 1 {
                ovl_seal_pre();
            }
            xe_seal_keep_pre();
        }
        if tk != 0 {
            let ts1 = imp_now_us();
            xpp_root_take(tk);
            xpp_l_srw = wsub(imp_now_us(), ts1);
            tk = 0;
        }
        if rq != 0 {
            te = xpp_rch_take(rq);
            rq = 0;
            if te != 0 {
                ovl_seal_drop();
                vt_rewind();
                vt_propose_code = te;
                xpp_l_seal = wsub(imp_now_us(), t0);
                return 0;
            }
        }
        if x4_pon == X4Pend.Held {
            // TL_XE4_RDEF: the sealer's receipts root and bloom, taken
            // before the header (no placeholders to write over)
            x4_seal_take();
            mem_copy(bufaddr(xpp_rr), imp_b_rroot_m(), 32);
            mem_copy(bufaddr(xpp_bl), imp_bloom_m(), 256);
        }
        len = xpp_bh_block(ts_ms, view, bufaddr(xpp_sr), bufaddr(xpp_txr), bufaddr(xpp_rr), bufaddr(xpp_bl), xpp_gas);
    }
    if len == 0 {
        x4_bz = 0;
        len = xpp_block(ts_ms, view, bufaddr(xpp_sr), bufaddr(xpp_txr), bufaddr(xpp_rr), bufaddr(xpp_bl), xpp_gas);
        if rq != 0 {
            mem_copy(bufaddr(xpp_rr_ph), bufaddr(xpp_rr), 32);
            te = xpp_rch_take(rq);
            if te == 0 {
                te = xpp_rr_put();
            }
            if te != 0 {
                vt_rewind();
                vt_propose_code = te;
                xpp_l_seal = wsub(imp_now_us(), t0);
                return 0;
            }
        }
        if x4_pon == X4Pend.Held {
            // TL_XE4_RDEF: the sealer's receipts root and bloom over the
            // import's, which the header holds now
            mem_copy(bufaddr(xpp_rr_ph), bufaddr(xpp_rr), 32);
            mem_copy(bufaddr(xpp_bl_ph), bufaddr(xpp_bl), 256);
            x4_seal_take();
            mem_copy(bufaddr(xpp_rr), imp_b_rroot_m(), 32);
            mem_copy(bufaddr(xpp_bl), imp_bloom_m(), 256);
            te = xpp_rr_put();
            if te == 0 {
                te = xpp_bl_put();
            }
            if te != 0 {
                vt_rewind();
                vt_propose_code = te;
                xpp_l_seal = wsub(imp_now_us(), t0);
                return 0;
            }
        }
        if tk != 0 {
            mem_copy(bufaddr(xpp_sr_ph), bufaddr(xpp_sr), 32);
            let ts0 = imp_now_us();
            xpp_root_take(tk);
            xpp_l_srw = wsub(imp_now_us(), ts0);
            if xpp_sr_put() != 0 {
                vt_rewind();
                vt_propose_code = ImpErr.UnavStateRoot;
                xpp_l_seal = wsub(imp_now_us(), t0);
                return 0;
            }
        }
    }
    let bk = x4_bkp();               // the block's first byte: xpp_buf, or in the sealer's buffer
    if xpp_buf == 0 || xpp_hoff > XPP_CAP || xpp_hlen > XPP_CAP - xpp_hoff {
        rt_fatal(70);
        return 0;
    }
    x4_seal_note(wsub(t1, t0), wsub(imp_now_us(), t1));
    keccak256(bk + xpp_hoff, xpp_hlen, out);
    if xpp_dirty == 0 && vt_self_check == 0 {
        xe_seal_keep(out);
        // a block around a helper's list (TL_XE_BLKH, TL_XE_RSEAL) into
        // the builder's buffer by x86_jit.tl's rep movsb, which the slot
        // then takes by a swap (vt_keep_slot): its own copy was tl0's word
        // loop, ~2.1 ms of each seal at ~4.2 MB a block
        let kb = bk;
        if xpp_keep_cp(len) == 1 {
            kb = xpp_buf;
        }
        vt_node_keep(out, kb, len, num, ts_ms, parent);
        let s = vt_find(out);
        if s < VT_N && mem_eq(bufaddr(vt_par) + s * 32, parent, 32) == 1 {
            if vt_st[s] != VtSt.Valid && ovl_on() == 1 {
                ovl_seal(out);
            } else {
                ovl_seal_drop();
            }
            // its receipts are the execution's, whose roots it seals
            if reached == 2 && imp_b_defer == 0 {
                vt_rx_save(out, 3);
            }
            // our own block, valid without a second execution: its roots
            // are this execution's, as on the old path (node/propose.tl
            // pr_seal; vt_self_check=1 verifies it as a peer's) and in
            // Rust tempo, whose consensus records its own proposal as
            // verified without calling verify and whose build returns the
            // payload builder's executed block with no new_payload of it;
            // the other validators verify it
            vt_mark_ok(s);
            vt_code[s] = 0;
            vt_n_self = wadd(vt_n_self, 1);
            mem_copy(bufaddr(imp_hash), out, 32);
            // its parent record from the header written above, so the
            // next proposal on it and its finalization (vt_parent_at)
            // decode nothing; the tip's from its last advance (no decode)
            vt_ad_built(out, bufaddr(xpp_sr), num, ts_ms, xpp_hgl, xpp_gas, xpp_hbf);
            vt_rewind_lazy();
            pr_stg[PR_G_SEAL] = wsub(imp_now_us(), t0);
            xpp_l_seal = pr_stg[PR_G_SEAL];
            return 1;
        }
    }
    // verified as a peer's (pr_seal's slow path)
    ovl_seal_drop();
    xpp_n_slow = wadd(xpp_n_slow, 1);
    vt_rewind();
    let de = vt_decode(bk, len);
    if de != 0 {
        vt_propose_code = de;
        xpp_l_seal = wsub(imp_now_us(), t0);
        return 0;
    }
    if mem_eq(bufaddr(imp_hash), out, 32) == 0 {
        vt_propose_code = PrNoBlock.Invalid;
        xpp_l_seal = wsub(imp_now_us(), t0);
        return 0;
    }
    vt_node_block(out, bk, len);
    let save = vt_ctx_on;
    vt_ctx_on = 0;
    let v = vt_node_verify(parent, out);
    vt_ctx_on = save;
    pr_stg[PR_G_SEAL] = wsub(imp_now_us(), t0);
    xpp_l_seal = pr_stg[PR_G_SEAL];
    if v != 1 {
        vt_propose_code = vt_last_code;
        return 0;
    }
    return 1;
}

// ---- finalization ----

// The live entry holding digest d32, else XFN_N.
@span(d32, 32) fn xfn_find(d32: u64) -> u64 {
    let i = 0;
    while i < XFN_N fuel XFN_N {
        if xfn_on[i] == 1 && mem_eq(bufaddr(xfn_dig) + i * 32, d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return XFN_N;
}

// Entry i's refs still held by it (xpp_own), into xpp_tmp: their count.
fn xfn_take(i: u64) -> u64 {
    if i >= XFN_N {
        return 0;
    }
    let id = xfn_id[i];
    let n = xfn_cnt[i];
    if n > PR_MAXTX {
        n = PR_MAXTX;
    }
    let m = 0;
    let k = 0;
    while k < n fuel PR_MAXTX {
        let r = xe_ld32(bufaddr(xfn_refs) + (wadd(xfn_off[i], k) % XFN_RN) * 4);
        if r < XPP_RN && xpp_own[r] == id {
            xpp_own[r] = 0;
            if m < PR_MAXTX {
                xe_st32(bufaddr(xpp_tmp) + m * 4, r);
                m = m + 1;
            }
        }
        k = k + 1;
    }
    xfn_on[i] = 0;
    xfn_fz[i] = 0;
    return m;
}

// Entry i finalized: its refs freed.
fn xfn_fin(i: u64) -> u64 {
    let m = xfn_take(i);
    if m > PR_MAXTX {
        return 0;
    }
    xe_src_fin(bufaddr(xpp_tmp), m);
    xpp_l_freed = wadd(xpp_l_freed, m);
    return m;
}

// Entry i dead (never finalized): its refs back to the queue's head, in
// their order.
fn xfn_back(i: u64) -> u64 {
    let m = xfn_take(i);
    if m > PR_MAXTX {
        return 0;
    }
    let k = m;
    while k > 0 fuel PR_MAXTX {
        k = k - 1;
        xe_src_requeue(xe_ld32(bufaddr(xpp_tmp) + k * 4));
    }
    xpp_l_back = wadd(xpp_l_back, m);
    xpp_n_dead = wadd(xpp_n_dead, m);
    return m;
}

// Before a proposal on parent: our sealed blocks on the finalized tip's
// chain freed, those on no path to parent (a nullified view's, or below
// the tip on another branch) back to the queue. O(their transactions).
@budget(stage=xe_finalize, us_tx=0.2, ratchet=5.0, field=P.lres_us, per=P.t)
@run @span(parent, 32) fn xe_fin_poll(parent: u64) -> u64 {
    let t0 = imp_now_us();
    xpp_l_freed = 0;
    xpp_l_back = 0;
    let hi = 0;
    if vt_have_tip == 1 {
        let i = xfn_find(bufaddr(vt_tip));
        let g = 0;
        while i < XFN_N && g < XFN_N fuel XFN_N {
            let p = bufaddr(xfn_par) + i * 32;
            if xfn_num[i] > hi {
                hi = xfn_num[i];
            }
            xfn_fin(i);
            i = xfn_find(p);
            g = g + 1;
        }
    }
    if xpp_multi_on() == 1 {
        // our blocks a finalization named (xe_fin_note), wherever the tip is
        let f = 0;
        while f < XFN_N fuel XFN_N {
            if xfn_on[f] == 1 && xfn_fz[f] == 1 {
                if xfn_num[f] > hi {
                    hi = xfn_num[f];
                }
                xfn_fin(f);
            }
            f = f + 1;
        }
    }
    if xfp_on() == 1 {
        // the footprints' kids freed in blocks up to the highest finalized
        // one back to the key table (xe_fp.tl)
        let o = xs_own(XFP_SITE);
        xfp_fin(o, hi);
    }
    let j = 0;
    while j < XFN_N fuel XFN_N {
        xfn_anc[j] = 0;
        j = j + 1;
    }
    // parent's ancestors: ours by their entries, any other through the
    // candidate store (a block the old path built, a peer's)
    let w = bufaddr(xpp_wd);
    mem_copy(w, parent, 32);
    let h = 0;
    while h < 128 fuel 128 {
        let a = xfn_find(w);
        if a < XFN_N {
            xfn_anc[a] = 1;
            mem_copy(w, bufaddr(xfn_par) + a * 32, 32);
        } else {
            let s = vt_find(w);
            if s >= VT_N {
                break;
            }
            mem_copy(w, bufaddr(vt_par) + s * 32, 32);
        }
        h = h + 1;
    }
    j = 0;
    while j < XFN_N fuel XFN_N {
        if xfn_on[j] == 1 && xfn_anc[j] == 0 {
            xfn_back(j);
        }
        j = j + 1;
    }
    xpp_l_fin = wsub(imp_now_us(), t0);
    pr_stg[PR_G_LRES] = xpp_l_fin;
    return 0;
}

// The sealed block's refs kept for xe_fin_poll, keyed by its digest.
@span(out, 32, parent, 32) fn xe_fin_keep(b: XeSealed, out: u64, parent: u64, num: u64) -> u64 {
    let n = xpp_n;
    if n > PR_MAXTX {
        rt_fatal(70);
        return 0;
    }
    if xfp_on() == 1 {
        // the kids its footprints interned freed with its number (xe_fp.tl)
        let o = xs_own(XFP_SITE);
        xfp_keep(o, num);
    }
    let i = xfn_find(out);
    if i < XFN_N {
        // the same block sealed again (asked again for the same view):
        // its refs are this selection's now
        xfn_back(i);
    }
    // a free entry, else the lowest block's (back to the queue)
    let f = XFN_N;
    let lo = XFN_N;
    let j = 0;
    while j < XFN_N fuel XFN_N {
        if xfn_on[j] == 0 && f == XFN_N {
            f = j;
        }
        if xfn_on[j] == 1 && (lo == XFN_N || xfn_num[j] < xfn_num[lo]) {
            lo = j;
        }
        j = j + 1;
    }
    if f == XFN_N {
        xfn_back(lo);
        f = lo;
    }
    if f >= XFN_N {
        return 0;
    }
    // entries whose refs the ring is about to overwrite: back to the queue
    let end = wadd(xfn_rt, n);
    j = 0;
    while j < XFN_N fuel XFN_N {
        if xfn_on[j] == 1 && wadd(xfn_off[j], XFN_RN) < end {
            xfn_back(j);
        }
        j = j + 1;
    }
    xfn_seq = wadd(xfn_seq, 1);
    let id = xfn_seq;
    let k = 0;
    while k < n fuel PR_MAXTX {
        let r = xe_ld32(bufaddr(xpp_refs) + k * 4);
        xe_st32(bufaddr(xfn_refs) + (wadd(xfn_rt, k) % XFN_RN) * 4, r);
        if r < XPP_RN {
            xpp_own[r] = id;
        }
        k = k + 1;
    }
    mem_copy(bufaddr(xfn_dig) + f * 32, out, 32);
    mem_copy(bufaddr(xfn_par) + f * 32, parent, 32);
    xfn_num[f] = num;
    xfn_off[f] = xfn_rt;
    xfn_cnt[f] = n;
    xfn_id[f] = id;
    xfn_fz[f] = 0;
    xfn_on[f] = 1;
    xfn_rt = end;
    return 1;
}

// ---- the proposal ----

// A block on parent at view, timestamp ts_ms, through xe's pipeline: 1
// with its digest at out, else 0 (vt_propose_code; xpp_xfail 1 when its
// execution failed whole, its refs back to the queue). While it runs
// (xpp_busy), the blocks it imports itself (its ancestors, a round's
// re-execution, a seal verified as a peer's) take the generic import, not
// TL_XE_VERIFY's (xe_x3v.tl): x3's cells and arenas are this proposal's.
var xpp_busy: u64;
@run @span(parent, 32, out, 32) fn xg_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    xpp_busy = 1;
    let r = xg_propose1(parent, view, ts_ms, out);
    xpp_busy = 0;
    return r;
}

@span(parent, 32, out, 32) fn xg_propose1(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 {
    vt_init();
    pr_init();
    xsv_init();
    xpp_init();
    // the builder's buffer (node/voter.tl vt_bld): the last seal's slot
    // took the one it wrote (vt_keep_slot), so each proposal takes it again
    xpp_buf = vt_bld_buf();
    xpp_t0 = imp_now_us();
    pr_t0 = imp_now_ms();
    vt_n_propose = wadd(vt_n_propose, 1);
    pr_pre = 0;
    let g = 0;
    while g < PR_G_N fuel PR_G_N {
        pr_stg[g] = 0;
        g = g + 1;
    }
    xpp_xfail = 0;
    xe_fin_poll(parent);
    let tf = imp_now_us();
    xpp_l_fed = xe_src_v0_feed(0);
    xpp_l_feed = wsub(imp_now_us(), tf);
    pr_stg[PR_G_CLS] = xpp_l_feed;
    let nanc = pr_at_parent(parent, ts_ms);    // and the beneficiary from T14 (pr_fee_own)
    if nanc == VT_NONE {
        return xpp_fail(vt_propose_code);
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = wadd(imp_p_ms, 1);
    }
    xbp_open(view, ts);              // TL_SVER=1: the block's parts as it builds (xe_glue.tl)
    let num = wadd(imp_p_number, 1);
    let sel = xe_sel_take(ts, view);
    vr_sel_note(xpp_n);              // no longer waiting (node/val_rpc.tl: the RPC hold's count)
    pr_stg[PR_G_MERGE] = xpp_l_sel;
    mem_copy(bufaddr(xpp_par), parent, 32);
    let tx0 = imp_now_ms();
    // the receipts written straight into a kept entry (node/voter.tl
    // vt_rx_bld_on), when the sealer Z can read it there (x4_rxe)
    if x4_rxe_ok() == 1 {
        x4_rxe(vt_rx_bld_on());
    }
    let exe = xe_exec_run(sel, ts, view, nanc);
    let xms = wsub(imp_now_ms(), tx0);
    if exe == 0 {
        xpp_rx_end();
        xpp_xfail = 1;
        xpp_n_xfail = wadd(xpp_n_xfail, 1);
        return xpp_fail(xpp_code);
    }
    xbp_rest();                      // TL_SVER=1: the general segment's part
    let sealed = xe_seal_block(exe, parent, ts, view, out);
    xpp_rx_end();
    if sealed == 0 {
        x3_sealed(0, out);
        xpp_back_all();
        return xpp_fail(vt_propose_code);
    }
    xbp_close(out);                  // TL_SVER=1: the final part, before the block goes anywhere
    x3_sealed(1, out);               // TL_XE=3: the cache reflects this block
    xe_fin_keep(sealed, out, parent, num);
    let n = xpp_n;
    vt_propose_code = 0;
    pr_nsel = n;
    pr_gas = xpp_gas;
    pr_selcap = xpp_selcap;
    pr_ms_sel = xpp_l_sel / 1000;
    pr_ms_exec = xms;
    pr_ms = wsub(imp_now_ms(), pr_t0);
    if pr_ms > vt_build_ms_max {
        vt_build_ms_max = pr_ms;
    }
    if n > 0 {
        vt_n_prop_tx = wadd(vt_n_prop_tx, n);
        vt_n_prop_txblk = wadd(vt_n_prop_txblk, 1);
    }
    let once = x3_once_us();         // TL_XE=3: a cold cache's account fills, not learned
    let ex = 0;
    if xpp_l_exe > once {
        ex = xpp_l_exe - once;
    }
    if n > 0 && (n >= XPP_EST_N || n >= PR_EST_MIN || (xpp_selcap > 0 && xpp_selcap < PR_COLD && wmul(n, 8) >= wmul(xpp_selcap, 7))) {
        let xs = wmul(ex, 1000) / n;
        if xs > xpp_xs_max {
            xpp_xs_max = xs;
        }
        if xs > XPP_XNS_MAX {
            xs = XPP_XNS_MAX;
        }
        let zs = wmul(xpp_l_seal, 1000) / n;
        if xpp_xns == 0 {
            xpp_xns = xs;
            xpp_zns = zs;
        } else {
            if xs > xpp_xns {
                xpp_xns = wadd(xpp_xns, xs) / 2;
            } else {
                xpp_xns = wadd(wmul(xpp_xns, 3), xs) / 4;
            }
            xpp_zns = wadd(wmul(xpp_zns, 3), zs) / 4;
        }
    }
    xpp_l_n = n;
    xpp_n_prop = wadd(xpp_n_prop, 1);
    xpp_n_struck = wadd(xpp_n_struck, xpp_l_struck);
    xpp_n_expd = wadd(xpp_n_expd, xpp_l_expd);
    xpp_n_cut = wadd(xpp_n_cut, xpp_l_cut);
    return 1;
}

// vt_rx_bld_on undone, and Z told (x4_rxe 0).
fn xpp_rx_end() -> u64 {
    if vt_rx_bld1 != 0 {
        vt_rx_bld_end();
        x4_rxe(0);
    }
    return 0;
}

fn xpp_fail(code: u64) -> u64 {
    xbp_abort();                     // TL_SVER=1: a stream this proposal opened
    vt_rewind();
    vt_propose_code = code;
    vt_n_propose_fail = wadd(vt_n_propose_fail, 1);
    pr_ms = wsub(imp_now_ms(), pr_t0);
    return 0;
}

// ---- TL_XE_SP=1: leader pipelining over the state process (bench only) ----
// Under TL_XE_S (xe_x4.tl x4s_*) S roots each block while L waits for the
// root (xe_seal_block's take). With TL_XE_SP=1 too, the leader's proposal
// of N (xsp_propose, from the glue's vgl_vt_node_propose) seals N over a
// placeholder root (xsp_prov: its digest provisional, filed as any seal's),
// executes and seals N + 1 on it the same way while S roots N, then takes
// N's root, writes it into N's header, files N under its real digest
// wherever the provisional one was (xsp_fix, xsp_rekey), rewrites N + 1's
// parent hash (xsp_child), and returns N. N + 1 waits for the next view,
// whose proposal takes it instead of building. N + 1 runs on N's
// post-state as L holds it (N's overlay, xe's cells), never on S's tables.
// Single proposer only: with more than one validator TL_XE_SP is refused
// (xsp_refuse: off for the run, one line says so). TL_XE_S alone rolls S
// back for forks and view changes (xe_x4.tl "S's undo"); the held block's
// paths below still halt, and a forced undo and redo under TL_XE_SP
// (TL_XE_S_RBT) led to a block Rust refused two blocks later (Dec 15
// 2026), so the refusal stays. A proposal at a later
// view than the held block's (the view it was built for passed with no
// block) on the same parent, epoch and parent view takes it re-viewed
// (xsp_review); a BLOCKHASH of the proposal's block in the block built
// ahead waits for its root and reads its real digest (xsp_bh). What is left
// cannot fall back: S applied the held block's writes (its hot post, then
// its close) and xe's cells hold them (S keeps no undo, and under TL_XE_S
// xe's cells are L's only copy of the hot keys: a cache drop halts, xe_x4.tl
// x4s_hot), so a proposal on another parent or epoch, or with extra data,
// halts with a line saying why (XSP_FORK), as do a block built ahead that
// fails after posting to S (XSP_LOST) and a header not as sealed (XSP_FIX).
const XSP_FORK = 111;
const XSP_LOST = 112;
const XSP_FIX = 113;
var xsp_k: [u8; 16] = "TL_XE_SP=";
machine XspEnv {
    Unread, On, Off;
    Unread -> On;
    Unread -> Off;
    On -> Off;
}
var xsp_e: XspEnv;
machine XspProv {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var xsp_prov: XspProv;             // On: xe_seal_block seals over xsp_ph, its root's ticket into xsp_tk
var xsp_tk: u64;
var xsp_ph: [u8; 32] = "tl-xe-sp provisional state root.";
machine XspHold {
    None, Held = 1;
    * -> None;
    * -> Held;
}
var xsp_hold: XspHold;             // Held: the next block held (sealed provisionally)
var xsp_hd: [u8; 32];              // its provisional digest
var xsp_hpar: [u8; 32];            // its parent's real digest
var xsp_hview: View;
var xsp_hpv: u64;                  // its parent's view
var xsp_hep: u64;                  // its epoch
var xsp_htk: u64;                  // its root's ticket at S
var xsp_cd: [u8; 32];              // the proposal's block: its provisional digest
var xsp_rt: [u8; 32];              // its root
var xsp_ho: u64;                   // xsp_hdr: the header's offset and length
var xsp_hl: u64;
var xsp_n_prop: u64;
var xsp_n_used: u64;               // proposals that took the held block
var xsp_n_spec: u64;               // blocks built ahead
var xsp_n_skip: u64;               // proposals that built none ahead
var xsp_n_ex: u64;                 // us in the builds ahead
var xsp_n_wus: u64;                // us waited for S's roots
var xsp_n_fix: u64;                // us from the root's take to the return
var xsp_n_fv: u64;                 // history records xsp_child rewrote
var xsp_n_rv: u64;                 // held blocks re-viewed (xsp_review)
var xsp_n_bh: u64;                 // BLOCKHASH reads xsp_bh answered
var xsp_pnum: u64;                 // while the next block is built ahead: the proposal's block's number
var xsp_ptk: u64;                  // and its root's ticket at S (0: none)
var xsp_hb: [u8; 4096];            // xsp_bh's copy of its header
var xsp_eb: [u8; 16];              // xsp_enc's RLP
// TL_XE_SP_FILL=<ms> (20 under TL_XE_SP; 0 off: cb95484's behavior): the
// build ahead fed. A proposal that built N + 1 right after N's selection
// took a pool still refilling: the queue after it held less than a block
// (xpp_q_full), so the next view waited out the node input's
// cadence (140-270 ms, a stall) although a block was held. With it the
// leader, before building N + 1, waits (while S roots N, a wait it makes
// anyway in x4s_take) until the ready queue holds a whole block or ms
// have passed, then builds from what is there; and after a proposal that
// holds a non-empty block the next view's skips the cadence (xgg_full_after).
// The XP line carries, under TL_XE_SP: spr0 (ready refs before the wait),
// spw (us it waited), spdl (waits that hit the deadline), sphn (the held
// block's transactions), spsk (cadences skipped for a held block).
var xsp_kf: [u8; 16] = "TL_XE_SP_FILL=";
var xsp_fr: u64;                   // 1: TL_XE_SP_FILL read
var xsp_fms: u64;                  // its deadline (ms), 0 off
var xsp_hn: u64;                   // the held block's transactions
var xsp_l_r0: u64;                 // the last build ahead: ready refs before its wait
var xsp_l_fw: u64;                 // and us waited
var xsp_n_fdl: u64;                // waits that hit the deadline
var xsp_n_fsk: u64;                // cadences skipped for a held block
var xsp_m1: [u8; 80] = "xe: TL_XE_SP=1 refused (single proposer only), off; validators: ";
var xsp_m2: [u8; 80] = "xe: TL_XE_SP: the held block re-viewed to view ";
var xsp_m3: [u8; 80] = "xe: TL_XE_SP: the held block's parent, epoch or extra moved; S applied it: halt ";

// TL_XE_SP=1 with more than one validator (xe_glue.tl
// vgl_vt_node_propose's count): refused, off for the rest of the run, one
// line says so. A block held then (built ahead while the validators were
// one) halts: S applied it.
fn xsp_refuse(nv: u64) -> u64 {
    if xsp_e == XspEnv.Off {
        return 0;
    }
    if xsp_e == XspEnv.Unread && imp_env(bufaddr(xsp_k), 9, 0) != 1 {
        xsp_e = XspEnv.Off;
        return 0;
    }
    xsp_e = XspEnv.Off;
    xpp_th_say(bufaddr(xsp_m1), 80);
    put_num(nv);
    put(10);
    flush();
    if xsp_hold == XspHold.Held {
        xsp_halt(XSP_FORK);
    }
    return 0;
}

// Halt with code c (XSP_*): its line first.
fn xsp_halt(c: u64) -> u64 {
    xpp_th_say(bufaddr(xsp_m3), 80);
    put_num(c);
    put(10);
    flush();
    xpp_die(c);
    return 0;
}

// v's RLP (xpp_u64's) into xsp_eb: its length.
fn xsp_enc(v: u64) -> u64 {
    let m = bufaddr(xsp_eb);
    if v == 0 {
        mem_st8(m, 16, 0, 0x80);
        return 1;
    }
    if v < 0x80 {
        mem_st8(m, 16, 0, v & 255);
        return 1;
    }
    let k = 0;
    let x = v;
    while x != 0 && k < 8 fuel 9 {
        k = k + 1;
        x = x >> 8;
    }
    mem_st8(m, 16, 0, (0x80 + k) & 255);
    let j = 1;
    while j <= k && j < 9 fuel 8 {
        mem_st8(m, 16, j, (v >> (8 * (k - j))) & 255);
        j = j + 1;
    }
    return k + 1;
}

// The held block at view instead of the view it was built for (that view
// passed with no block; same parent, epoch and parent view): its consensus
// context (the last list in its TempoHeader: epoch, view, parent view,
// leader; xpp_header) rewritten in place, when the new view's RLP is as
// long as the old one's. Its digest is taken from its bytes at its fix
// (xsp_fix), so it is the new one's. 1 done, else 0.
fn xsp_review(view: View) -> u64 {
    let s = vt_find(bufaddr(xsp_hd));
    if s >= VT_N || hd_iszero(bufaddr(vt_ctx_leader), 32) == 1 {
        return 0;
    }
    let n = vt_len[s];
    let b = vt_rawb(s, n);
    if xsp_hdr(b, n) == 0 || xsp_hl < 64 {
        return 0;
    }
    let e = wadd(xsp_ho, xsp_hl);
    if e > n {
        return 0;
    }
    let lo = wsub(e, 33);
    if lo >= n {
        return 0;
    }
    if mem_ld8(b, n, lo) != 0xa0 || mem_eq(mem_sl(b, n, wadd(lo, 1), 32), bufaddr(vt_ctx_leader), 32) == 0 {
        return 0;
    }
    let lp = xsp_enc(xsp_hpv);
    if lp > 9 || lp > lo {
        return 0;
    }
    let po = wsub(lo, lp);
    if mem_eq(mem_sl(b, n, po, lp), bufaddr(xsp_eb), lp) == 0 {
        return 0;
    }
    let lv = xsp_enc(xsp_hview);
    if lv > 9 || lv > po {
        return 0;
    }
    let vo = wsub(po, lv);
    if mem_eq(mem_sl(b, n, vo, lv), bufaddr(xsp_eb), lv) == 0 {
        return 0;
    }
    if xsp_enc(view) != lv {
        return 0;
    }
    mem_copy(mem_sl(b, n, vo, lv), bufaddr(xsp_eb), lv);
    xsp_hview = view;
    xsp_n_rv = wadd(xsp_n_rv, 1);
    xpp_th_say(bufaddr(xsp_m2), 80);
    put_num(view);
    put(10);
    flush();
    return 1;
}

// BLOCKHASH(n) in the block built ahead (node/import.tl imp_b_ppro: its
// parent's provisional digest is in no ring) when n is its parent, the
// proposal's block (xsp_pnum): S's root for it taken now (its ticket
// xsp_ptk), written into a copy of its header over the placeholder, and
// the copy's hash (its real digest, as xsp_fix makes it after) into out32
// and the ring. 1 then, else 0 (the read stays a miss). From xe_x4.tl
// x4s_bh (exec/node_adapter.tl na_bh_get).
@span(out32, 32) fn xsp_bh(n: u64, out32: u64) -> u64 {
    if imp_b_ppro != ImpPpro.On || xsp_ptk == 0 || n != xsp_pnum {
        return 0;
    }
    let s = vt_find(bufaddr(xsp_cd));
    if s >= VT_N {
        return 0;
    }
    let ln = vt_len[s];
    let b = vt_rawb(s, ln);
    if xsp_hdr(b, ln) == 0 {
        return 0;
    }
    let a = xsp_at(b, ln, bufaddr(xsp_ph));
    let hl = xsp_hl;
    if a == 0 || hl > 4096 || wadd(a, 32) > hl {
        return 0;
    }
    x4s_take(xsp_ptk, bufaddr(xsp_rt));
    mem_copy(mem_sl(bufaddr(xsp_hb), 4096, 0, hl), mem_sl(b, ln, xsp_ho, hl), hl);
    mem_copy(mem_sl(bufaddr(xsp_hb), 4096, a, 32), bufaddr(xsp_rt), 32);
    keccak256(mem_sl(bufaddr(xsp_hb), 4096, 0, hl), hl, out32);
    if_bh_put(n, out32);
    xsp_n_bh = wadd(xsp_n_bh, 1);
    return 1;
}

// 1 with TL_XE_SP=1 while S runs (xe_x4.tl x4s_on).
fn xsp_on() -> u64 {
    if xsp_e == XspEnv.Unread {
        if imp_env(bufaddr(xsp_k), 9, 0) == 1 {
            xsp_e = XspEnv.On;
        } else {
            xsp_e = XspEnv.Off;
        }
    }
    if xsp_e == XspEnv.On && x4s_on() == 1 {
        x4s_sp = X4sSp.On;
        return 1;
    }
    return 0;
}

// The header of the block at b (n bytes): 1 with its offset in xsp_ho and
// its length in xsp_hl, else 0.
@span(b, n) fn xsp_hdr(b: u64, n: u64) -> u64 {
    if n < 64 || n > XPP_CAP {
        return 0;
    }
    let b0 = mem_ld8(b, n, 0);
    if b0 < 0xf8 || b0 > 0xfb {
        return 0;
    }
    let o = wadd(1, wsub(b0, 0xf7));
    if o >= n {
        return 0;
    }
    // a header of 256 bytes or more, under 64 KiB: 0xf9 and two length bytes
    let o1 = wadd(o, 1);
    let o2 = wadd(o, 2);
    if o2 >= n || mem_ld8(b, n, o) != 0xf9 {
        return 0;
    }
    let nb = 2;
    let pl = 0;
    if o1 < n {
        pl = wmul(mem_ld8(b, n, o1), 256);
    }
    if o2 < n {
        pl = wadd(pl, mem_ld8(b, n, o2));
    }
    let hl = wadd(wadd(1, nb), pl);
    if hl > 4096 || wadd(o, hl) > n {
        return 0;
    }
    xsp_ho = o;
    xsp_hl = hl;
    return 1;
}

// The offset in the header xsp_hdr found in b (n bytes) of the 32-byte
// string holding pat (0xa0 before it), else 0.
@span(b, n, pat, 32) fn xsp_at(b: u64, n: u64, pat: u64) -> u64 {
    let ho = xsp_ho;
    let hl = xsp_hl;
    if hl > 4096 || ho > n || hl > n - ho {
        return 0;
    }
    let i = 1;
    while i < hl fuel 4096 {
        if wadd(i, 32) > hl {
            return 0;
        }
        let j = wadd(ho, i);
        let k = wsub(j, 1);
        if k < n {
            if mem_ld8(b, n, k) == 0xa0 {
                if mem_eq(mem_sl(b, n, j, 32), pat, 32) == 1 {
                    return i;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// Every filing of the block sealed under the provisional digest old32
// (number num) moved to new32, its state root rt: its slot and its
// children's parent, its parent record (vt_ad), its overlay, finalization
// entry (xfn), hashes (mp_hx) and receipts (vt_rx), the cache's tag and
// the BLOCKHASH ring.
@span(old32, 32, new32, 32, rt, 32) fn xsp_rekey(old32: u64, new32: u64, rt: u64, num: u64) -> u64 {
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] != VtSt.Empty {
            if mem_eq(bufaddr(vt_dig) + i * 32, old32, 32) == 1 {
                mem_copy(bufaddr(vt_dig) + i * 32, new32, 32);
            }
            if mem_eq(bufaddr(vt_par) + i * 32, old32, 32) == 1 {
                mem_copy(bufaddr(vt_par) + i * 32, new32, 32);
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < VT_ADN fuel VT_ADN {
        if vt_ad_ok[i] == 1 && mem_eq(bufaddr(vt_ad_d) + 32 * i, old32, 32) == 1 {
            mem_copy(bufaddr(vt_ad_d) + 32 * i, new32, 32);
            mem_copy(bufaddr(vt_ad_sr) + 32 * i, rt, 32);
        }
        i = i + 1;
    }
    ovl_rekey(old32, new32);
    x4s_rekey(old32, new32);         // TL_XE_S's list of the blocks S applied (xe_x4.tl)
    i = 0;
    while i < XFN_N fuel XFN_N {
        if xfn_on[i] == 1 {
            if mem_eq(bufaddr(xfn_dig) + i * 32, old32, 32) == 1 {
                mem_copy(bufaddr(xfn_dig) + i * 32, new32, 32);
            }
            if mem_eq(bufaddr(xfn_par) + i * 32, old32, 32) == 1 {
                mem_copy(bufaddr(xfn_par) + i * 32, new32, 32);
            }
        }
        i = i + 1;
    }
    let o = mp_hx_find(old32);
    if o < MP_HXR {
        mem_copy(mem_sl(bufaddr(mp_hx_d), 256, 32 * o, 32), new32, 32);
    }
    let e = vt_rx_find(old32);
    if e < VT_RXN {
        mem_copy(bufaddr(vt_rx_dig) + 32 * e, new32, 32);
    }
    if mem_eq(bufaddr(imp_hash), old32, 32) == 1 {
        mem_copy(bufaddr(imp_hash), new32, 32);
    }
    if mem_eq(imp_p_hash_m(), old32, 32) == 1 {
        mem_copy(imp_p_hash_m(), new32, 32);
    }
    if mem_eq(bufaddr(x3_tag), old32, 32) == 1 {
        mem_copy(bufaddr(x3_tag), new32, 32);
    }
    if_bh_put(num, new32);
    return 0;
}

// The block sealed under the provisional digest old32 (number num) given
// its state root rt: the root written over its header's placeholder, its
// real digest into out, its filings moved there (xsp_rekey).
@span(old32, 32, rt, 32, out, 32) fn xsp_fix(old32: u64, rt: u64, num: u64, out: u64) -> u64 {
    let s = vt_find(old32);
    if s >= VT_N {
        xpp_die(XSP_FIX);
        return 0;
    }
    let n = vt_len[s];
    let b = vt_rawb(s, n);
    if xsp_hdr(b, n) == 0 {
        xpp_die(XSP_FIX);
        return 0;
    }
    let a = xsp_at(b, n, bufaddr(xsp_ph));
    if a == 0 {
        xpp_die(XSP_FIX);
        return 0;
    }
    mem_copy(mem_sl(b, n, wadd(xsp_ho, a), 32), rt, 32);
    keccak256(mem_sl(b, n, xsp_ho, xsp_hl), xsp_hl, out);
    xsp_rekey(old32, out, rt, num);
    return 1;
}

// The held block (provisional digest d32) on its parent's real digest
// new32 instead of the provisional old32: its header's parent hash, and
// the EIP-2935 history slot its system call wrote (its overlay's record).
@span(d32, 32, old32, 32, new32, 32) fn xsp_child(d32: u64, old32: u64, new32: u64) -> u64 {
    let s = vt_find(d32);
    if s >= VT_N {
        xpp_die(XSP_FIX);
        return 0;
    }
    let n = vt_len[s];
    let b = vt_rawb(s, n);
    if xsp_hdr(b, n) == 0 {
        xpp_die(XSP_FIX);
        return 0;
    }
    let a = xsp_at(b, n, old32);
    if a == 0 {
        xpp_die(XSP_FIX);
        return 0;
    }
    mem_copy(mem_sl(b, n, wadd(xsp_ho, a), 32), new32, 32);
    xsp_n_fv = wadd(xsp_n_fv, ovl_fixval(d32, old32, new32));
    return 1;
}

// 1 when the ready queue holds a whole block by the last selection's caps.
// Here, not in xe_glue.tl, so builds of xe_pipe.tl without the validator's
// glue (the offline builder, refck_x3, xe_nst) link.
fn xpp_q_full() -> u64 {
    let q = xe_src_ready();
    if xpp_l_scap > 0 && q >= xpp_l_scap {
        return 1;
    }
    if xpp_l_sn == 0 || xpp_l_budget == 0 {
        return 0;
    }
    if wmul(q, xpp_l_sb) >= wmul(xpp_l_budget, xpp_l_sn) {
        return 1;
    }
    return 0;
}

// TL_XE_SP_FILL's deadline (ms; 0 off), read once.
fn xsp_fill_dl() -> u64 {
    if xsp_fr == 0 {
        xsp_fr = 1;
        xsp_fms = imp_env(bufaddr(xsp_kf), 14, 20);
    }
    return xsp_fms;
}

// Before the build ahead: wait until the ready queue holds a whole block
// or dl ms have passed (TL_XE_SP_FILL above). 1 filled, 2 the deadline, 0
// no wait.
fn xsp_fill_wait(dl: u64) -> u64 {
    xsp_l_r0 = xe_src_ready();
    xsp_l_fw = 0;
    if dl == 0 || xpp_q_full() == 1 {
        return 0;
    }
    let t0 = imp_now_us();
    let lim = wmul(dl, 1000);
    let it = 0;
    while it < 1000000000 fuel 1000000000 {
        let d = wsub(imp_now_us(), t0);
        if xpp_q_full() == 1 {
            xsp_l_fw = d;
            return 1;
        }
        if d >= lim {
            xsp_l_fw = d;
            xsp_n_fdl = wadd(xsp_n_fdl, 1);
            return 2;
        }
        it = it + 1;
    }
    return 0;
}

// The leader's proposal on parent at view under TL_XE_SP (xe_glue.tl
// vgl_vt_node_propose): 1 with its block's digest at out, else 0. ok: 1
// when the next view's block may be built ahead (the glue's: no epoch
// boundary near), ep the epoch, now the wall clock (ms).
@span(parent, 32, out, 32) fn xsp_propose(parent: u64, view: View, ts_ms: Millis, out: u64, ok: u64, ep: u64, now: u64) -> u64 {
    xsp_n_prop = wadd(xsp_n_prop, 1);
    let tk = 0;
    if xsp_hold == XspHold.Held {
        if mem_eq(parent, bufaddr(xsp_hpar), 32) == 0 || ep != xsp_hep || vt_ctx_pview != xsp_hpv || vt_extra_n != 0 {
            xsp_halt(XSP_FORK);
            return 0;
        }
        if view != xsp_hview && (view < xsp_hview || xsp_review(view) == 0) {
            xsp_halt(XSP_FORK);
            return 0;
        }
        xsp_hold = XspHold.None;
        mem_copy(bufaddr(xsp_cd), bufaddr(xsp_hd), 32);
        tk = xsp_htk;
        xsp_n_used = wadd(xsp_n_used, 1);
    } else {
        xsp_tk = 0;
        xsp_prov = XspProv.On;
        let r = xg_propose(parent, view, ts_ms, bufaddr(xsp_cd));
        xsp_prov = XspProv.Off;
        if r != 1 {
            return r;
        }
        tk = xsp_tk;
    }
    let s = vt_find(bufaddr(xsp_cd));
    if s >= VT_N {
        xpp_die(XSP_LOST);
        return 0;
    }
    let num = vt_num[s];
    let cms = vt_ms[s];
    // N + 1 on N while S roots N
    if tk != 0 && ok == 1 {
        xsp_fill_wait(xsp_fill_dl());
        let t0 = imp_now_us();
        let cp = vt_ctx_pview;
        let xn = vt_extra_n;
        vt_ctx_pview = view;
        vt_extra_n = 0;
        x4s_hot_sync();
        let ts1 = now;
        if ts1 <= cms {
            ts1 = wadd(cms, 1);
        }
        let q0 = x4s_seq;
        xsp_tk = 0;
        xsp_prov = XspProv.On;
        xsp_pnum = num;
        xsp_ptk = tk;
        imp_b_ppro = ImpPpro.On;
        let rn = xg_propose(bufaddr(xsp_cd), wadd(view, 1), ts1, bufaddr(xsp_hd));
        imp_b_ppro = ImpPpro.Off;
        xsp_ptk = 0;
        xsp_prov = XspProv.Off;
        vt_ctx_pview = cp;
        vt_extra_n = xn;
        if rn == 1 {
            xsp_hold = XspHold.Held;
            xsp_hn = xpp_l_n;
            xsp_htk = xsp_tk;
            xsp_hview = wadd(view, 1);
            xsp_hpv = view;
            xsp_hep = ep;
            xsp_n_spec = wadd(xsp_n_spec, 1);
        } else if x4s_seq != q0 {
            xsp_halt(XSP_LOST);     // S applied a block that was never sealed
            return 0;
        }
        xsp_n_ex = wadd(xsp_n_ex, wsub(imp_now_us(), t0));
    } else {
        xsp_n_skip = wadd(xsp_n_skip, 1);
    }
    // N: its root, header and digest
    let tw = imp_now_us();
    if tk != 0 {
        x4s_take(tk, bufaddr(xsp_rt));
        xsp_n_wus = wadd(xsp_n_wus, wsub(imp_now_us(), tw));
        xsp_fix(bufaddr(xsp_cd), bufaddr(xsp_rt), num, out);
    } else {
        mem_copy(out, bufaddr(xsp_cd), 32);
    }
    if xsp_hold == XspHold.Held {
        if mem_eq(out, bufaddr(xsp_cd), 32) == 0 {
            xsp_child(bufaddr(xsp_hd), bufaddr(xsp_cd), out);
            x4s_fixval(bufaddr(xsp_cd), out);   // and in its writes S roots (xe_x4.tl)
        }
        mem_copy(bufaddr(xsp_hpar), out, 32);
    }
    x4s_pub_held();
    let tz = wsub(imp_now_us(), tw);
    xsp_n_fix = wadd(xsp_n_fix, tz);
    xpp_l_seal = wadd(xpp_l_seal, tz);
    if xsp_n_prop % 50 == 0 {
        // the SP line: proposals, built ahead, taken held, none ahead, then
        // us in the builds ahead, S's root waits, take to return, x4s_hot_sync
        put('S'); put('P'); put(' ');
        put_num(xsp_n_prop); put(' ');
        put_num(xsp_n_spec); put(' ');
        put_num(xsp_n_used); put(' ');
        put_num(xsp_n_skip); put(' ');
        put_num(xsp_n_ex); put(' ');
        put_num(xsp_n_wus); put(' ');
        put_num(xsp_n_fix); put(' ');
        put_num(x4s_n_sync); put(' ');
        put_num(xsp_n_fv); put(10);
        flush();
    }
    return 1;
}
