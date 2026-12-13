// xe_x4.tl: TL_XE=4, the leader only orders (docs/engine/xe_shard_exec.md).
// Stage 1: the sealer Z, a process forked once that builds the hot
// segment's receipts, their bloom and the block's receipts root off the
// leader L. Prefix x4_.
//
// TL_XE=4 runs everything TL_XE=3 runs (xe_nb.tl maps it to xe_mode 3 with
// xe_x4 set), with these differences, all in L's hooks of xe_x3.tl:
//   x3_hot's end   x4_hot: the hot segment's kept receipt words (status,
//                  cumulative gas, gas used, the offset of its log list)
//                  into node/import.tl's imp_kept, and a post to Z: the
//                  block's hot refs with their gas used, the block facts a
//                  receipt needs (base fee, the fee part, the fee manager
//                  and the token columns' addresses), and, when no general
//                  transaction follows (the block is the hot segment), the
//                  block's end. Z builds the hot receipts while L writes
//                  the segment into the node state, executes the general
//                  segment and waits for r3's root.
//   xe_hot_put     the receipts loop is gone (x4_put: the lanes' gas, the
//                  kept counts): no receipt tail, no bloom, no receipts
//                  trie on L for the hot segment.
//   x3_after       x4_fin: after the last execution round, when general
//                  transactions follow, a second post (the general
//                  positions' refs and their kept receipts' rows), then
//                  the wait for Z's answer: its receipts root replaces the
//                  import's (which covered the general receipts alone) and
//                  its hot bloom is ORed into the import's bloom, before
//                  xe_pipe.tl's seal reads both.
//   x3_sealed      with TL_XE4_TXR=1 Z computes the transactions root too,
//                  and it must equal the seal's (xpp_txr): Z reads the same
//                  raw bytes.
// Z's hot receipts come from the encoder x3_tail uses (xe_seal.tl
// xsl_hhead, xsl_hbase, xsl_htail), so they are byte for byte those x3_tail
// and node/import.tl's imp_receipt_tail put (0x76 || rlp([1, cumulative
// gas, bloom, logs]), the logs Transfer(sender, recipient, amount) by the token, for
// transferWithMemo TransferWithMemo(sender, recipient, memo; amount), and
// Transfer(sender, fee manager, fee) by the fee token), the general ones
// those imp_receipt_enc puts from their kept log lists; the root is
// xe_seal.tl's ordered trie (xsl_val, xsl_root). Z writes each hot
// receipt's log list into imp_kept_logs at the offset L gave it, so the
// RPC's kept receipts (vt_rx_save) are TL_XE=3's.
//
// Shared memory (mapped before Z's fork, MAP_SHARED): Z's control region
// (x4_sh), node/import.tl's imp_kept and imp_kept_logs (mapped here in
// place of node/rpc.tl's private ones; imp_keep is on under TL_XE=4), and
// the records and raw bytes (admission's pool slab with TL_XE_SRC=1; the v0
// feed's slab, which xe_src.tl maps shared under TL_XE=4). Every word has
// one writer; a post is a plain store of the sequence number after its
// payload (x86 keeps stores in order), an answer the same the other way.
// Z dies with L (xo_pdeath); L halts (exit 91) when Z died or refused a
// block, rather than seal a receipts root it does not have.
//
// TL_XE4_CANARY=1: Z adds 1 to the first hot receipt's cumulative gas, so
// the chain must differ (tests/node/xe_x3/run.sh); TL_XE4_CANARY=2 claims
// the ring covered without loading it (x4_covered), so a live seen entry
// the arenas never read is missed and the chain must differ. TL_XE4_LAG=<us>: Z waits
// that long before reading each request, so L often posts a block's FIN
// before Z read its HOT (Z then builds both: x4_zserve).

use std::bytes;
use std::mem;

@deterministic;

const X4_HALT = 91;
const X4_SHB = 524288;             // Z's control region: the control page, then the block's refs
const X4_C_REQ = 0;                // L: the request's sequence number (the futex word Z sleeps on)
const X4_C_DONE = 64;              // Z: the last sequence number it answered (the futex word L sleeps on)
const X4_C_OP = 128;               // L: X4_OP_* bits
const X4_C_BLK = 136;              // L: the block's serial (a HOT post and its FIN share it)
const X4_C_H = 144;                // L: hot transactions, positions 0 .. h - 1
field X4_C_H: Len;
const X4_C_N = 152;                // L: the block's transactions (with X4_OP_FIN)
field X4_C_N: Len;
const X4_C_BF = 160;               // L: the block's base fee
field X4_C_BF: GasPrice;
const X4_C_FEE = 168;              // L: 1 when the kernel's fee part is on (xe_res_fee)
const X4_C_TXR = 176;              // L: 1: the transactions root too (TL_XE4_TXR)
const X4_C_BODY = 184;             // L: 1: the block's transactions list too, into x4_bb (TL_XE_RSEAL)
const X4_C_USED = 192;             // L: imp_kept_used after the block (with X4_OP_FIN)
const X4_C_LAG = 200;              // L: TL_XE4_LAG: us Z waits before reading each request (tests: a FIN posted before Z read its HOT)
const X4_C_NAP = 208;              // Z: the word its lag waits on (never written)
const X4_C_RXE = 216;              // L: the kept entry (node/voter.tl vt_rx_bld_on) + 1 the block's kept rows are in, 0 L's own (x4_zrx)
const X4_C_RXOK = 224;             // Z: 1 when it can read the kept entries (they were mapped shared before its fork)
const X4_C_TOK = 256;              // L: token column c's address, the 20 bytes at + 32 c (XE_NTOK columns)
const X4_C_ERR = 512;              // Z: 0, else what failed (X4_E_*)
const X4_C_ZNS = 520;              // Z: ns its answer took
const X4_C_ZN = 528;               // Z: receipts it built for the answer
const X4_C_BT = 536;               // Z: the transactions list's items, bytes (with X4_C_BODY)
const X4_C_BLH = 544;              // Z: the list's RLP header, bytes (in front of X4_BODY)
const X4_C_BOK = 552;              // Z: the block serial whose list x4_bb holds (0: none)
const X4_C_RR = 576;               // Z: the receipts root (32 bytes)
const X4_C_TR = 640;               // Z: the transactions root (32 bytes, with X4_C_TXR)
const X4_C_BL = 768;               // Z: the hot receipts' bloom (256 bytes)
const X4_A_REF = 4096;             // L: position k's ref | (k < h: its gas used; else its kept receipt's row) << 32
const X4_OP_HOT = 1;               // the hot segment's receipts (positions 0 .. h - 1)
const X4_OP_FIN = 2;               // the block's end: its n receipts, their root
const X4_STOP = 4294967295;        // the request that stops Z
const X4_E_SHAPE = 1;              // a hot record not of the shape, or past its raw bytes
const X4_E_BLK = 2;                // a FIN for a block whose HOT Z did not build
const X4_E_ROW = 3;                // a general position's kept row or log list out of range
const X4_E_ROOT = 4;               // xsl_root refused
const X4_E_BLOOM = 5;              // a general receipt's log list is not RLP
const X4_E_BUF = 6;                // the values outgrew Z's buffer
const X4_VB = 100663296;           // Z's receipt values (private)
const X4_BCB = 33554432;           // Z's address bits cache: XI_MAX entries of 32 bytes (private)
const X4_LOGS = 317;               // a transfer's kept log list: 0xf9 0x01 0x3a and two 157-byte logs
const X4_LOGM = 507;               // transferWithMemo's: 0xf9 0x01 0xf8, 157 + 190 + 157 bytes
// TL_XE_RSEAL=1: the block buffer Z writes the transactions list into
// (shared, mapped before Z's fork): the items from X4_BODY, then the
// ommers' and withdrawals' empty lists; L writes the block's list header,
// the header and the list's header in front of them (x4_rs_block)
const X4_BODY = 131072;            // where the items start: room for the block's header before them
const X4_BB = 8519680;             // X4_BODY + XPP_CAP
const X4_SHT = 17432576;           // the shared region: Z's control region (X4_SHB), the block buffer (X4_BB), then the key workers' region (X4K_SHB at X4_KOFF)
const X4_KOFF = 9043968;           // the key workers' region in it (X4_SHB + X4_BB)

var x4_sh: u64;                    // Z's control region (shared), mapped once before the fork
var x4_vb: u64;                    // Z: its values (private)
var x4_bc: u64;                    // Z: its bits cache (private)
var x4_pid: u64;                   // L: Z's pid (0: not started)
var x4_started: u64;               // L: 1 once x4_start ran (its @once guard)
var x4_seq: u64;                   // L: the last sequence number posted
var x4_blk: u64;                   // L: the block serial of the last HOT post
var x4_fin: u64;                   // L: 1 when the last HOT post was the block's end as well
var x4_h: u64;                     // L: the hot segment that post covered
var x4_used: u64;                  // L: the hot segment's kept log bytes (imp_kept_used after it)
var x4_on: u64;                    // L: 1 while this proposal's hot segment is Z's (x4_hot to x4_fin)
var x4_early: u64;                 // L: 1 when x4_leave posted this block's FIN (its import's last round)
var x4_tk: u64;                    // L: the block serial whose answer this proposal took (x4_take), for x4_sealed; 0 none
// TL_XE4_RDEF (default 1; xe_pipe.tl reads it at the first build): Z's
// answer taken by the seal (x4_seal_take), not by x3_after: xe_pipe.tl
// xe_seal_block writes the block with the import's receipts root and bloom
// as placeholders, takes Z's answer and writes its root and bloom over
// them just before the header's hash, so L writes the block while Z
// finishes. Not under TL_XE_RSEAL (the seal needs Z's answer first). 0: x3_after waits, as before.
machine X4Rdef {
    Off, On;
    * -> Off;
    * -> On;
}
var x4_rdef: X4Rdef;
machine X4Pend {
    None, Held;                      // Held: x4_pend holds an answer not taken yet
    * -> None;
    * -> Held;
}
var x4_pend: X4Fin;                // L: x4_fin's answer the seal takes (while x4_pon is Held)
var x4_pon: X4Pend;
var x4_kforced: u64;               // L: 1 when x4_start turned imp_keep on (no RPC: x3_senders has nobody to keep senders for)
var x4_txr: u64;                   // TL_XE4_TXR
var x4_rseal: u64;                 // TL_XE_RSEAL's value: 1, the transactions root and list are Z's, L writes the header only
var x4_bb: u64;                    // the block buffer (X4_BB bytes, shared) with TL_XE_RSEAL
var x4_bz: u64;                    // the block serial whose sealed block is in x4_bb, from x4_bs (x4_rs_block); 0: in xpp_buf
var x4_bs: u64;
machine X4Ready {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var x4_ready: X4Ready;
var x4_w: [u8; 32];                // Z: a topic word's scratch (pad32 of an address)
var x4_k1: [u8; 16] = "TL_XE4_TXR=";
var x4_k3: [u8; 16] = "TL_XE4_LAG=";
var x4_k4: [u8; 16] = "TL_XE_RSEAL=";
var x4_lag: u64;                   // TL_XE4_LAG (us)
var x4_k5: [u8; 16] = "TL_XE4_Z2=";
// TL_XE4_Z2 (default 1): Z forks a second sealer Z2 once (x4_z2start), and
// each receipts root Z takes (x4_zroot) splits the trie's deepest level as
// xe_seal.tl's two receipts helpers do (xsl_root2, xsl_r2half): Z posts the
// values' places (offset and length in its value buffer, which is shared
// for this), Z2 hashes the level's upper half and copies its references
// into a shared region of their own, Z hashes the lower half, takes Z2's
// (or, when Z2 refused, died or is late, hashes them itself) and the
// levels above. 0: Z roots the receipts alone.
const X4_Z2_REQ = 0;               // Z: the post's sequence number (Z2 waits on it; X4_STOP: exit)
const X4_Z2_DONE = 64;             // Z2: the sequence number it answered
const X4_Z2_N = 128;               // Z: the values
const X4_Z2_ERR = 136;             // Z2: 0, else it did nothing usable
const X4_Z2_MID = 144;             // Z2: the first node it encoded
const X4_Z2_TAB = 4096;            // Z: value k's offset in x4_vb at + 16 k, its length at + 16 k + 8 (PR_MAXTX)
const X4_Z2_REF = 528384;          // Z2: the references, at xsl_ref's offsets (XSL_REB bytes)
const X4_Z2B = 19402752;           // X4_Z2_REF + XSL_REB
const X4_VBT = 120066048;          // X4_VB + X4_Z2B: x4_vb's mapping
const X4_Z2MIN = 1024;             // fewer receipts: Z roots them alone
var x4_z2want: u64;                // 1: x4_zmain forks Z2 (read in x4_init, so Z inherits it)
machine X4Z2 {
    Off, On;
    * -> Off;
    * -> On;
}
var x4_z2: X4Z2;                   // Z: On while Z2 runs (its region: x4_z2m)
var x4_z2pid: u64;
var x4_z2seq: u64;
var x4_z2out: [u8; 32];            // Z2: xsl_hlev's root slot (never the root: a deepest level)
// Z's per-block state
var x4_zblk: u64;                  // the block whose hot receipts it built
var x4_zh: u64;
var x4_zoff: u64;                  // the value bytes used
var x4_zvo: [u64; 32768];          // hot receipt k's value: its offset in the buffer (PR_MAXTX)
var x4_zvl: [u64; 32768];          // and length
var x4_zhbl: [u8; 256];            // the hot receipts' bloom
var x4_tad: [u8; 128];             // the token columns' addresses its bits are for (32 a column)
var x4_tbits: [u64; 4];            // token column c's bits as a log address
// counters: the last proposal's, then totals (L)
var x4_l_wus: u64;                 // us L waited for Z
var x4_l_once: u64;                // us of x4_start (Z's fork) in this proposal: a one-time cost (x3_once_us)
var x4_l_zns: u64;                 // ns Z's answers took
var x4_n_blk: u64;                 // blocks Z sealed
var x4_n_hot: u64;
var x4_n_gen: u64;
var x4_n_wus: u64;
var x4_n_zns: u64;
var x4_n_post: u64;                // posts
var x4_n_early: u64;               // FIN posts x4_leave made (before the block's roots)
var x4_loaded: u64;                // 1 once TL_XE=4 tried its one ring load (x4_ring_load)
var x4_n_cov: u64;                 // blocks whose ring and seen fill read nothing (x4_covered)
var x4_l_lus: u64;                 // us of the ring load in this proposal (a one-time cost)
var x4_n_lus: u64;                 // us of the ring load in all
var x4_n_lrd: u64;                 // values the ring load read
// the seal's split on L (xe_pipe.tl xe_seal_block: x4_seal_note): the
// transactions root and the block's bytes, us; blocks sealed from Z's list
var x4_l_txus: u64;
var x4_l_bkus: u64;
var x4_n_txus: u64;
var x4_n_bkus: u64;
var x4_n_rs: u64;

// The shared region (X4_SHT bytes, mapped once before Z's fork): Z's
// control region, then TL_XE_RSEAL's block buffer, touched only when used.
@span(return, X4_SHT) fn x4_regm() -> u64 {
    if x4_sh == 0 { exit(X4_HALT); }
    return x4_sh;
}
@span(return, X4_SHB) fn x4_shm() -> u64 {
    return mem_sl(x4_regm(), X4_SHT, 0, X4_SHB);
}

// Z's value buffer (X4_VBT bytes, mapped by Z): its values (X4_VB), then
// TL_XE4_Z2's region (X4_Z2B), touched only when Z2 runs.
@span(return, X4_VBT) fn x4_vtm() -> u64 {
    if x4_vb == 0 { exit(X4_HALT); }
    return x4_vb;
}
@span(return, X4_VB) fn x4_vbm() -> u64 {
    return mem_sl(x4_vtm(), X4_VBT, 0, X4_VB);
}

@span(return, X4_BCB) fn x4_bcm() -> u64 {
    if x4_bc == 0 { exit(X4_HALT); }
    return x4_bc;
}

@span(return, X4_BB) fn x4_bbm() -> u64 {
    return mem_sl(x4_regm(), X4_SHT, X4_SHB, X4_BB);
}
// The last sealed block's first byte (xe_pipe.tl xpp_len bytes): in x4_bb
// when x4_rs_block wrote it, else xpp_buf.
@span(return, XPP_CAP) fn x4_bkp() -> u64 {
    if xsl_bz == XslBz.Held && xsl_bs <= XSL_BODY && xsl_bb != 0 {
        return mem_sl(xsl_bbm(), XSL_BB, xsl_bs, XPP_CAP);   // TL_XE_BLKH's (xe_pipe.tl xpp_bh_block)
    }
    if x4_bz != 0 && x4_bs <= X4_BODY {
        return mem_sl(x4_bbm(), X4_BB, x4_bs, XPP_CAP);
    }
    if xpp_buf == 0 {
        // (never: the proposal's start maps it, xe_pipe.tl xpp_init)
        return mem_sl(x4_bbm(), X4_BB, 0, XPP_CAP);
    }
    return xpp_buf;
}
@pre(off <= 4088) fn x4_rd(off: u64) -> u64 {
    return load64(mem_sl(x4_shm(), X4_SHB, off, 8));
}

@pre(off <= 4088) fn x4_wr(off: u64, v: u64) -> u64 {
    store64(mem_sl(x4_shm(), X4_SHB, off, 8), v);
    return 0;
}

// Position k's ref word.
@pre(k < PR_MAXTX) @span(return, 8) fn x4_ref(k: u64) -> u64 {
    return mem_sl(x4_shm(), X4_SHB, X4_A_REF + 8 * k, 8);
}

@pre(off <= 4064) @span(return, 32) fn x4_c32(off: u64) -> u64 {
    return mem_sl(x4_shm(), X4_SHB, off, 32);
}

fn x4_init() -> u64 {
    if x4_ready == X4Ready.Ready {
        return 0;
    }
    x4_ready = X4Ready.Ready;
    x4_txr = 0;
    if xe_getenv(bufaddr(x4_k1), 11) == 1 {
        x4_txr = 1;
    }
    x4_rseal = xe_getenv(bufaddr(x4_k4), 12);
    if x4_rseal == 1 {
        // Z's transactions root is the seal's (and so computed)
        x4_txr = 1;
    }
    x4_z2want = imp_env(bufaddr(x4_k5), 10, 1);
    x4_lag = xe_getenv(bufaddr(x4_k3), 11);
    if x4_lag > 1000000 {
        x4_lag = 1000000;
    }
    return 0;
}

// ---- L: starting Z ------------------------------------------------------------------

// Around Z's fork: on 1 the mappings Z forks without listed
// (store/fork_skip.tl fks_scan, the rule store/state_r3.tl uses for r3's
// workers: every private writable mapping of FKS_MIN bytes or more outside
// the program's image, at or above 2^36: the node's tables, slabs and
// pools, xe's arenas and caches, the codec's pools), then MADV_DONTFORK of
// them; on 0 MADV_DOFORK of the same ranges (fks_fork; in a build over
// disk3, which has no madvise leaf, Z forks with them: tests run the
// in-memory node). Z reads none of them (its inputs are shared mappings and
// its globals), and a page L writes in one Z shares would be copied at L's
// first write and held twice for as long as Z lives.
fn x4_fork_skip(on: u64) -> u64 {
    if on == 1 {
        let n = sys_read_file(fks_path(), fks_buf(), FKS_MAPB);
        fks_scan(n, 0, 0, 0, 0);
    }
    return fks_fork(on);
}

// Z started once, at startup (x4_warm) under TL_XE=4: the kept receipts'
// buffers shared (imp_keep on), the control region mapped, then the fork.
// Without TL_XE=4 only its guard is set (x4_hot never needs Z then). 1 when
// Z runs.
@once fn x4_start() -> u64 {
    if x4_started == 1 {
        return 1;
    }
    x4_started = 1;
    if xe_mode_env() != 4 {
        return 0;
    }
    x4_init();
    // the kept receipts in shared memory (node/rpc.tl maps private ones when
    // the RPC is on: their pages released first)
    if imp_kept != 0 {
        xo_dontneed(imp_kept_m(), IMP_KEPT_REC);
    }
    if imp_kept_logs != 0 {
        xo_dontneed(imp_kept_logs_m(), IMP_KEPT_CAP);
    }
    imp_kept = xo_map(IMP_KEPT_REC, 0);
    imp_kept_logs = xo_map(IMP_KEPT_CAP, 0);
    // no fee payers kept here (node/import.tl imp_kept_fp): Z keeps the hot
    // transactions' receipts in its own copy, so the RPC store recovers
    // their fee payers as before
    imp_kept_fp = ImpFp.Off;
    if imp_keep == 0 {
        x4_kforced = 1;
    }
    imp_keep = 1;
    if x4_sh == 0 {
        // the control region prefaulted; the block buffer's pages only
        // when TL_XE_RSEAL writes them
        x4_sh = xo_map(X4_SHT, 0);
        xo_populate(x4_shm(), X4_SHB);
    }
    if x4_rseal == 1 && x4_bb == 0 {
        x4_bb = wadd(x4_sh, X4_SHB);     // (x4_bbm's: the region's block buffer)
    }
    x4_wr(X4_C_REQ, 0);
    x4_wr(X4_C_DONE, 0);
    x4_seq = 0;
    let pid = x4_spawn(xo_getpid(), X4K_WMAX);
    if sk_bad(pid) == 1 {
        exit(X4_HALT);
    }
    x4_pid = pid;
    return 1;
}

// A child of L forked (one fork site for Z and the key workers): Z when w
// is X4K_WMAX, else key worker w; L gets its pid. The child never returns
// here: its loop runs until L dies (PDEATHSIG).
fn x4_spawn(me: u64, w: u64) -> u64 {
    flush();
    x4_fork_skip(1);
    let pid = xo_fork();
    if pid == 0 {
        ly_child();          // off the pinned leader's core (lib/layout.tl)
        if w < X4K_WMAX {
            x4k_main(me, w);
        } else {
            if x4_rseal == 1 {
                ly_child_l3();   // and on the leader's L3: the seal's handoff stays in one CCD
            }
            x4_zmain(me);
        }
        xo_exit(0);
        return 0;
    }
    x4_fork_skip(0);
    return pid;
}

// Startup (drivers/sx_validator.tl main, once node_start forked the node's
// other workers, before the run phase): x4_start's mappings and Z's fork
// made now, not at TL_XE=4's first hot segment (x4_hot then finds Z running),
// then x3_prep's lanes (xe_rl.tl xrl_start, TL_XE=3 or 4), after Z's fork.
@init fn x4_warm() -> u64 {
    x4_start();
    x4k_start();
    xrl_start();
    return 0;
}

// ---- K: the hot segment's keys split with a worker (TL_X3_KW=1) ---------------------
//
// xe_x3.tl x3_keys_at's four passes (the ring slots' keys, the evicted
// hashes' seen keys, each slot's keys kept for its next turn, the new seen
// entries' trie keys) are per position: each reads its position's scratch
// line (x3_tsp), its record and the shared key caches, and writes only its
// position's line and its ring position's cell (x3_ksc). K, a worker forked
// once beside Z (x4_warm), runs positions m .. h - 1 while L runs 0 .. m - 1;
// the outputs are the same bytes either way (each is a keccak256 of the
// position's inputs, or a cached copy of one). The scratch lines and the key
// caches are mapped shared for it (x3_tsm_p, x3_mkm_p set before their first
// use); the refs and x3_ring_need's hints for its part are copied into K's
// region with the post, and K copies them into its own globals before it
// runs the passes. A dead or late K: L runs the part itself (x4k_wait).
const X4K_SHB = 8388608;           // the region: control page, refs, two hint arrays, the parallel writes' lists and staging
const X4K_C_REQ = 0;               // L: worker w's post's sequence number (it sleeps on it), at 256 w
const X4K_C_DONE = 64;             // worker w: the last sequence number it answered
const X4K_C_H0 = 128;              // L: worker w's first position
const X4K_C_H1 = 192;              // L: its end
const X4K_REFS = 4096;             // the refs (u32), by position
const X4K_RKP = 135168;            // x3_rkp's words, by position
const X4K_OKP = 397312;            // x3_okp's words, by position
const X4K_MIN = 4096;              // smaller segments stay on L
const X4K_SPIN = 4096;             // L's spins before it sleeps on a worker's answer
const X4K_WMAX = 8;                // workers at most (TL_X3_KW=1 .. 8)
var x4k_k: [u8; 16] = "TL_X3_KW=";
var x4k_nw: u64;                   // the workers forked (0: off)
var x4k_pidv: [u64; 8];            // worker w's pid (0: dead or never forked)
var x4k_seq: u64;
var x4k_n_job: u64;                // L: posts every worker answered
var x4k_n_late: u64;               // L: parts L ran itself (a worker dead)
var x4k_n_wus: u64;                // L: us waited for the workers
var x4k_why: u64;                  // L: 0 not asked (TL_X3_KW unset), 1 running, 2 the scratch already mapped, 3 a fork failed

// The workers' region: X4K_SHB bytes of Z's shared region (x4_regm).
@span(return, X4K_SHB) fn x4k_m() -> u64 {
    return mem_sl(x4_regm(), X4_SHT, X4_KOFF, X4K_SHB);
}

@pre(o <= 4088) fn x4k_rd(o: u64) -> u64 {
    return load64(mem_sl(x4k_m(), X4K_SHB, o, 8));
}

@pre(o <= 4088) fn x4k_wr(o: u64, v: u64) -> u64 {
    store64(mem_sl(x4k_m(), X4K_SHB, o, 8), v);
    return 0;
}

// Worker w's control word at o (X4K_C_*): its 256-byte line.
@pre(w < X4K_WMAX && o <= 192) fn x4k_cw(w: u64, o: u64) -> u64 {
    return mem_sl(x4k_m(), X4K_SHB, 256 * w + o, 8);
}

// xe_x3.tl's scratch lines and key caches made shared (xe_glue.tl's
// startup mappings call this before their first use; their accessors map
// them private when still 0), under TL_XE=4 and TL_X3_KW>=1 only.
var x4k_tsm: u64;                  // the shared x3_tsm_p made here (0: none)
var x4p_hdm: u64;                  // the shared x3_hdm_p made here (0: none)
fn x4k_pre() -> u64 {
    if x3_tsm_p != 0 || x3_mkm_p != 0 || xe_mode_env() != 4 || imp_env(bufaddr(x4k_k), 9, 0) == 0 {
        return 0;
    }
    x3_tsm_p = nd_mmap_shared(X3_TSB);
    x3_mkm_p = nd_mmap_shared(X3_MKA);
    x4k_tsm = x3_tsm_p;
    // TL_X3_PW=1: the ring slots' record handles too (the parties read them)
    if imp_env(bufaddr(x4p_k), 9, 0) == 1 && x3_hdm_p == 0 {
        x3_hdm_p = nd_mmap_shared(X3_HDB);
        x4p_hdm = x3_hdm_p;
    }
    return 0;
}

// The workers forked once (x4_warm) under TL_XE=4 and TL_X3_KW=N (N of
// them, at most X4K_WMAX), before xe_x3.tl's scratch and key caches exist
// (they are mapped shared then); nothing when either was already made
// private.
fn x4k_start() -> u64 {
    if x4k_nw != 0 || x4_sh == 0 || xe_mode_env() != 4 {
        return 0;
    }
    let nw = imp_env(bufaddr(x4k_k), 9, 0);
    if nw == 0 {
        return 0;
    }
    if nw > X4K_WMAX {
        nw = X4K_WMAX;
    }
    x4k_pre();
    if x4k_tsm == 0 || x4k_tsm != x3_tsm_p {
        x4k_why = 2;
        return 0;
    }
    // TL_X3_PW=1: the state's slab, journal and dirty list shared before
    // the workers fork (store/state.tl st_pa_share), with the handles
    // (node/propose.tl pr_fork builds here while it is on: its child's
    // writes would reach the shared state; xe's proposals turn the child
    // off for good, xe_glue.tl xgg_nospec, and x4p_nonce runs only then)
    if x4p_on == X4pOn.Off && imp_env(bufaddr(x4p_k), 9, 0) == 1 {
        if x4p_hdm == 0 || x4p_hdm != x3_hdm_p {
            x4p_why = 16;
        } else if st_pa_share() != 1 {
            x4p_why = 48;
        } else {
            x4p_on = X4pOn.On;
        }
    }
    xo_populate(x4k_m(), 4096);
    x4k_seq = 0;
    x4k_why = 1;
    let me = xo_getpid();
    let w = 0;
    while w < nw && w < X4K_WMAX fuel X4K_WMAX {
        store64(x4k_cw(w, X4K_C_REQ), 0);
        store64(x4k_cw(w, X4K_C_DONE), 0);
        let pid = x4_spawn(me, w);
        if sk_bad(pid) == 1 {
            x4k_why = 3;
            break;
        }
        x4k_pidv[w] = pid;
        w = w + 1;
    }
    x4k_nw = w;
    return w;
}

// Worker w's loop: a post's refs and hints into its own globals, then
// x3_keys_at over its part; it dies with L.
@pre(w < X4K_WMAX) fn x4k_main(ppid: u64, w: u64) -> u64 {
    xo_pdeath(ppid);
    keccak_use_jit();
    // the keccak batch's pointer arrays (xe_nb.tl xe_kam) were in a mapping
    // the worker forked without: its own
    xe_ka = xo_map(XE_KAB, XO_PRIV);
    if xm_base != 0 {
        xm_attach(1 << XM_R_RECS);
    }
    let sh = x4k_m();
    let rq = x4k_cw(w, X4K_C_REQ);
    let dn = x4k_cw(w, X4K_C_DONE);
    let last = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let q = load64(rq);
        if q == last {
            if it % 64 == 0 {
                xo_wait(rq, q, 100000000);
            }
        } else {
            let h0 = load64(x4k_cw(w, X4K_C_H0));
            let h1 = load64(x4k_cw(w, X4K_C_H1));
            if load64(x4k_cw(w, X4K_C_OP)) == 2 {
                let np = x4k_rd(X4P_NP);
                if np <= 9 {
                    x4p_run(w + 1, np);
                }
            } else if h0 < h1 && h1 <= PR_MAXTX {
                let i = h0;
                while i < h1 fuel PR_MAXTX {
                    xe_st32(mem_sl(bufaddr(xpp_refs), XPP_REFB, wmul(i, 4), 4), xe_ld32(mem_sl(sh, X4K_SHB, X4K_REFS + 4 * i, 4)));
                    x3_rkp[i] = load64(mem_sl(sh, X4K_SHB, X4K_RKP + 8 * i, 8));
                    x3_okp[i] = load64(mem_sl(sh, X4K_SHB, X4K_OKP + 8 * i, 8));
                    i = i + 1;
                }
                x3_keys_at(h0, h1);
            }
            store64(dn, q);
            xo_wake(dn, 1);
            last = q;
            it = 0;
        }
    }
    return 0;
}

// Part k of nw + 1 equal parts of 0 .. h: its first position.
fn x4k_cut(k: u64, nw: u64, h: u64) -> u64 {
    let d = wadd(nw, 1);
    if d == 0 {
        return h;
    }
    return wmul(h, k) / d;
}

// Worker w's answer to post q, or its part run here when it died: 1 when
// the worker answered.
@pre(w < X4K_WMAX) fn x4k_wait(w: u64, q: u64, h0: u64, h1: u64) -> u64 {
    let dn = x4k_cw(w, X4K_C_DONE);
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        if load64(dn) == q {
            return 1;
        }
        if it > X4K_SPIN {
            xo_wait(dn, load64(dn), 2000000);
            if it % 64 == 0 && xo_wait4(x4k_pidv[w], 1, RT_CH_XE_X4) == x4k_pidv[w] {
                // the worker died: off from here on, its part run here
                x4k_pidv[w] = 0;
                x4k_n_late = wadd(x4k_n_late, 1);
                x3_keys_at(h0, h1);
                return 0;
            }
        }
        it = it + 1;
    }
    x3_keys_at(h0, h1);
    return 0;
}

// x3_keys(h) on L: 0 .. h split into nw + 1 parts, part 0 run here and
// part w + 1 posted to worker w, then every worker's answer (or a dead
// one's part run here).
fn x4k_keys(h: u64) -> u64 {
    let nw = x4k_nw;
    if nw == 0 || nw > X4K_WMAX || x3_vm == 1 || h < X4K_MIN || h > PR_MAXTX {
        return x3_keys_at(0, h);
    }
    let m = x4k_cut(1, nw, h);
    let sh = x4k_m();
    let i = m;
    while i < h fuel PR_MAXTX {
        xe_st32(mem_sl(sh, X4K_SHB, X4K_REFS + 4 * i, 4), xpp_ref(i));
        store64(mem_sl(sh, X4K_SHB, X4K_RKP + 8 * i, 8), x3_rkp[i]);
        store64(mem_sl(sh, X4K_SHB, X4K_OKP + 8 * i, 8), x3_okp[i]);
        i = i + 1;
    }
    x4k_seq = wadd(x4k_seq, 1);
    let q = x4k_seq;
    let w = 0;
    while w < nw && w < X4K_WMAX fuel X4K_WMAX {
        if x4k_pidv[w] != 0 {
            store64(x4k_cw(w, X4K_C_H0), x4k_cut(w + 1, nw, h));
            store64(x4k_cw(w, X4K_C_H1), x4k_cut(w + 2, nw, h));
            store64(x4k_cw(w, X4K_C_OP), 0);
            store64(x4k_cw(w, X4K_C_REQ), q);
            xo_wake(x4k_cw(w, X4K_C_REQ), 1);
        }
        w = w + 1;
    }
    x3_keys_at(0, m);
    let t0 = imp_now_us();
    let all = 1;
    let w2 = 0;
    while w2 < nw && w2 < X4K_WMAX fuel X4K_WMAX {
        let a = x4k_cut(w2 + 1, nw, h);
        let b = x4k_cut(w2 + 2, nw, h);
        if x4k_pidv[w2] == 0 {
            x3_keys_at(a, b);
            all = 0;
        } else if x4k_wait(w2, q, a, b) == 0 {
            all = 0;
        }
        w2 = w2 + 1;
    }
    if all == 1 {
        x4k_n_job = wadd(x4k_n_job, 1);
    }
    x4k_n_wus = wadd(x4k_n_wus, wsub(imp_now_us(), t0));
    return 0;
}

// ---- P: the hot segment's existing nonce records written in parallel (TL_X3_PW=1) ----
//
// With the key workers (TL_X3_KW=N) and TL_X3_PW=1, x3_put_nonce_at's
// writes of records that exist (each evicted hash's seen entry zeroed, each
// held ring slot's new hash: X3_TFL 1, the records the slot's handles name,
// xe_x3.tl x3_hdl) run on L and the N workers at once, the parties of a
// post: L party 0, worker w party w + 1. Each record goes to one party, by
// its address (x4p_part), so a record two positions write (a hash evicted
// from two ring slots) has one writer, in position order. Every party walks
// the whole segment, counts each party's records, takes its own, and writes
// them through store/state.tl st_pa_put, which checks each handle is the
// record of that slot (else the write is the party's to hand back: its
// fallback list, which L writes the usual way after the parties) and
// journals the old value into the party's range of the journal (the ranges
// in party order, each as long as the party's count). L then closes the
// gaps a handed-back write left (st_pa_move, st_pa_close), writes the
// handed-back ones, and the new seen entries and empty ring slots as before.
// The writes are the sequential pass's: the same records take the same
// values, and a record's undo entries are in the order it was written.
// The state's three structures are shared once at startup (store/state.tl
// st_pa_share, before the workers fork); a worker that dies during a post
// halts L (its writes and journal entries are not known).
const X4K_C_OP = 32;               // L: worker w's post kind (0 the keys, 2 the nonce writes)
const X4P_H0 = 2048;               // the post: its first position
const X4P_H = 2056;                // its end
const X4P_J0 = 2064;               // the journal's end at the post (the first party's first entry)
const X4P_D0 = 2072;               // the dirty slots' list's end at the post
const X4P_SN = 2080;               // the slab's records at the post
const X4P_JEP = 2088;              // the journal's epoch
const X4P_A = 2096;                // the NonceManager's account record
const X4P_NP = 2104;               // the parties
const X4P_STG = 2112;              // 1 or 2: the records go to r3 from the staging (store/state_r3.tl sr3_pa_ok; 2 the catch-up list full, no marks), else marked dirty
const X4P_ST = 2097152;            // the staging: party q's at X4P_ST + 80 (its first journal entry - X4P_J0), 80 bytes a record (store/state.tl st_pa_put)
const X4P_R = 2304;                // party q's answer at X4P_R + 64 q: 0 entries journaled, 8 dirty listed (or staged), 16 handed back
const X4P_FB = 659456;             // party q's handed-back writes at X4P_FB + X4P_FBQ q (position << 1 | kind)
const X4P_FBQ = 32768;             // X4P_FBN * 8
const X4P_FBN = 4096;
const X4P_MIN = 4096;              // smaller segments stay on L
const X4P_PF = 8;                  // a party's prefetch distance over its records
var x4p_k: [u8; 16] = "TL_X3_PW=";
machine X4pOn {
    Off, On;
    Off -> On;
}
var x4p_on: X4pOn;                 // On: the state shared and the handles' mapping too (x4k_start)
var x4p_n_job: u64;                // L: posts
var x4p_n_wus: u64;                // L: us waited for the workers
var x4p_n_us: u64;                 // L: us of the whole parallel step
var x4p_n_fb: u64;                 // L: writes handed back
var x4p_n_stg: u64;                // L: posts whose records went to r3 from the staging
var x4p_why: u64;                  // L: the last reason the step did not run (1 off, 2 verifying, 3 small, 4 no account, 5 no room) or 0, plus 16 x st_pa_share's
var x4p_cnt: [u64; 9];             // a party's walk: each party's records
var x4p_s: [u64; 65536];           // and its own: the record
var x4p_i: [u64; 65536];           // and position << 1 | kind (0 the evicted seen entry, 1 the ring slot)
var x4p_z: [u8; 32];               // zero

// 1 while the parallel writes are on (the state shared): node/propose.tl
// pr_fork then builds in this process.
@total fn x4p_live() -> u64 {
    if x4p_on == X4pOn.On {
        return 1;
    }
    return 0;
}

// The party of record s among np.
@total fn x4p_part(s: u64, np: u64) -> u64 {
    if np == 0 {
        return 0;
    }
    return (s / 152) % np;
}

// Party q's handed-back write e (its k-th).
@pre(q < 9) fn x4p_fbput(q: u64, k: u64, e: u64) -> u64 {
    if k >= X4P_FBN {
        return 0;
    }
    store64(mem_sl(x4k_m(), X4K_SHB, X4P_FB + X4P_FBQ * q + 8 * k, 8), e);
    return 0;
}

// Party q of np over positions h0 .. h (the post's words in x4k_m): its
// records written, its answer at X4P_R + 64 q. Run by L (q 0, and a dead
// worker's party before the post) and by the workers.
@pre(q < 9 && np <= 9) fn x4p_run(q: u64, np: u64) -> u64 {
    let sh = x4k_m();
    let h0 = x4k_rd(X4P_H0);
    let h = x4k_rd(X4P_H);
    let j0 = x4k_rd(X4P_J0);
    let d0 = x4k_rd(X4P_D0);
    let sn = x4k_rd(X4P_SN);
    let jep = x4k_rd(X4P_JEP);
    let a = x4k_rd(X4P_A);
    let stg = x4k_rd(X4P_STG);
    let r0 = X4P_R + 64 * q;
    let c = 0;
    while c < 9 fuel 9 {
        x4p_cnt[c] = 0;
        c = c + 1;
    }
    let n = 0;
    let nfb = 0;
    if h0 < h && h <= PR_MAXTX && np > 0 {
        let i = h0;
        while i < h fuel PR_MAXTX {
            let x = x3_tsp(i);
            if load64(x + X3_TFL) == 1 {
                let p = load64(x + X3_TPOS);
                if p < XE_RN {
                    let hd = x3_hdl(p);
                    let k = 0;
                    while k < 2 fuel 2 {
                        let s = load64(hd + 8);
                        if k == 1 {
                            s = load64(hd);
                        }
                        if s == 0 {
                            if q == 0 {
                                x4p_fbput(0, nfb, wadd(wmul(i, 2), k));
                                nfb = wadd(nfb, 1);
                            }
                        } else {
                            let pt = x4p_part(s, np);
                            if pt < 9 {
                                x4p_cnt[pt] = wadd(x4p_cnt[pt], 1);
                            }
                            if pt == q && n < 65536 {
                                x4p_s[n] = s;
                                x4p_i[n] = wadd(wmul(i, 2), k);
                                n = n + 1;
                            }
                        }
                        k = k + 1;
                    }
                }
            }
            i = i + 1;
        }
    }
    let pre = 0;
    let c2 = 0;
    while c2 < q && c2 < 9 fuel 9 {
        pre = wadd(pre, x4p_cnt[c2]);
        c2 = c2 + 1;
    }
    let jo = wadd(j0, pre);
    let dofs = wadd(d0, pre);
    let uj = 0;
    let ud = 0;
    let e = 0;
    while e < n && e < 65536 fuel 65536 {
        let f = wadd(e, X4P_PF);
        if f < n && f < 65536 {
            let sf = x4p_s[f];
            prefetch(sf);
            prefetch(wadd(sf, 64));
            prefetch(wadd(sf, 128));
        }
        let s2 = x4p_s[e];
        let pi = x4p_i[e];
        let i2 = pi >> 1;
        let r = 0;
        let sm = 0;
        let so = wadd(pre, ud);
        if stg != 0 && so < 65536 {
            sm = stg;
        } else {
            so = 0;
        }
        let sg = mem_sl(sh, X4K_SHB, X4P_ST + 80 * so, 80);
        if i2 < PR_MAXTX {
            let x2 = x3_tsp(i2);
            if (pi & 1) == 0 {
                r = st_pa_put(s2, a, x2 + X3_TOK, bufaddr(x4p_z), wadd(jo, uj), jep, sn, sg, sm);
            } else {
                let rf = xe_ld32(mem_sl(sh, X4K_SHB, X4K_REFS + 4 * i2, 4));
                r = st_pa_put(s2, a, x2 + X3_TRK, xe_src_rec(rf) + XR_REPLAY, wadd(jo, uj), jep, sn, sg, sm);
            }
        }
        if r == 0 {
            x4p_fbput(q, nfb, pi);
            nfb = wadd(nfb, 1);
        } else {
            uj = wadd(uj, 1);
            if r == 2 {
                st_pa_dput(wadd(dofs, ud), s2);
                ud = wadd(ud, 1);
            } else if r == 3 {
                ud = wadd(ud, 1);
            }
        }
        e = e + 1;
    }
    x4k_wr(r0, uj);
    x4k_wr(r0 + 8, ud);
    x4k_wr(r0 + 16, nfb);
    return 0;
}

// Worker w's answer to post q; its death halts L (the records it wrote and
// their journal entries are not known).
@pre(w < X4K_WMAX) fn x4p_wait(w: u64, q: u64) -> u64 {
    let dn = x4k_cw(w, X4K_C_DONE);
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        if load64(dn) == q {
            return 1;
        }
        if it > X4K_SPIN {
            xo_wait(dn, load64(dn), 2000000);
            if it % 64 == 0 && xo_wait4(x4k_pidv[w], 1, RT_CH_XE_X4) == x4k_pidv[w] {
                exit(X4_HALT);
            }
        }
        it = it + 1;
    }
    return 0;
}

// L: x3_put_nonce_at's writes of existing records over h0 .. h (nm the
// NonceManager's address) on the parties, the journal and dirty list
// closed and the handed-back writes done here: the records written (each
// once), or XE_U64 when it did not run (the caller writes them itself).
@span(nm, 20) fn x4p_nonce(h0: u64, h: u64, nm: u64) -> u64 {
    let nw = x4k_nw;
    if x4p_on != X4pOn.On || nw == 0 || nw > X4K_WMAX {
        x4p_why = (x4p_why & 0xFFFFFFF0) | 1;
        return XE_U64;
    }
    if x3_vm == 1 || vg_spec != 0 {
        x4p_why = (x4p_why & 0xFFFFFFF0) | 2;
        return XE_U64;
    }
    if h > PR_MAXTX || h0 >= h || h - h0 < X4P_MIN {
        x4p_why = (x4p_why & 0xFFFFFFF0) | 3;
        return XE_U64;
    }
    let a = xn_sha(nm);
    if a == 0 {
        x4p_why = (x4p_why & 0xFFFFFFF0) | 4;
        return XE_U64;
    }
    if st_pa_room(wmul(2, h - h0)) == 0 {
        x4p_why = (x4p_why & 0xFFFFFFF0) | 5;
        return XE_U64;
    }
    x4p_why = x4p_why & 0xFFFFFFF0;
    let t0 = imp_now_us();
    let np = nw + 1;
    let sh = x4k_m();
    let i = h0;
    while i < h fuel PR_MAXTX {
        xe_st32(mem_sl(sh, X4K_SHB, X4K_REFS + 4 * i, 4), xpp_ref(i));
        i = i + 1;
    }
    let j0 = st_pa_jn();
    let d0 = st_pa_dsn();
    let stg = sr3_pa_ok(wmul(2, h - h0));
    if stg == 1 && sr3_pa_pend(wmul(2, h - h0)) == 0 {
        stg = 2;
    }
    x4k_wr(X4P_STG, stg);
    if stg != 0 {
        x4p_n_stg = wadd(x4p_n_stg, 1);
    }
    x4k_wr(X4P_H0, h0);
    x4k_wr(X4P_H, h);
    x4k_wr(X4P_J0, j0);
    x4k_wr(X4P_D0, d0);
    x4k_wr(X4P_SN, st_pa_sn());
    x4k_wr(X4P_JEP, st_pa_jep());
    x4k_wr(X4P_A, a);
    x4k_wr(X4P_NP, np);
    x4k_seq = wadd(x4k_seq, 1);
    let q = x4k_seq;
    let w = 0;
    while w < nw && w < X4K_WMAX fuel X4K_WMAX {
        if x4k_pidv[w] != 0 {
            store64(x4k_cw(w, X4K_C_OP), 2);
            store64(x4k_cw(w, X4K_C_REQ), q);
            xo_wake(x4k_cw(w, X4K_C_REQ), 1);
        }
        w = w + 1;
    }
    x4p_run(0, np);
    let t1 = imp_now_us();
    let w2 = 0;
    while w2 < nw && w2 < X4K_WMAX fuel X4K_WMAX {
        if x4k_pidv[w2] == 0 {
            x4p_run(w2 + 1, np);       // a worker dead before the post: its party here
        } else {
            x4p_wait(w2, q);
        }
        w2 = w2 + 1;
    }
    x4p_n_wus = wadd(x4p_n_wus, wsub(imp_now_us(), t1));
    // the journal's and the dirty list's gaps closed (a party's handed-back
    // writes left its range short), in party order; the counts are party
    // 0's walk's (every party's walk counts the same records)
    let aj = j0;
    let ad = d0;
    let pre = 0;
    let all = 0;
    let fb = 0;
    let p = 0;
    while p < np && p < 9 fuel 9 {
        let r0 = X4P_R + 64 * p;
        let uj = x4k_rd(r0);
        let ud = x4k_rd(r0 + 8);
        let nf = x4k_rd(r0 + 16);
        if stg != 0 {
            st_pa_move(aj, wadd(j0, pre), uj, 0, 0, 0);
            x4p_stream(a, pre, ud);
        } else {
            st_pa_move(aj, wadd(j0, pre), uj, ad, wadd(d0, pre), ud);
            ad = wadd(ad, ud);
        }
        aj = wadd(aj, uj);
        pre = wadd(pre, x4p_cnt[p]);
        all = wadd(all, uj);
        if nf > X4P_FBN {
            fb = 1;
        }
        p = p + 1;
    }
    st_pa_close(aj, ad);
    if stg != 0 {
        sr3_pa_end();
    }
    // the handed-back writes, the usual way: the evicted seen entries
    // first, then the ring slots (the sequential pass's order)
    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    let kind = 0;
    while kind < 2 fuel 2 {
        let p2 = 0;
        while p2 < np && p2 < 9 fuel 9 {
            let nf2 = x4k_rd(X4P_R + 64 * p2 + 16);
            if nf2 > X4P_FBN {
                nf2 = X4P_FBN;
            }
            let k = 0;
            while k < nf2 fuel X4P_FBN {
                let e = load64(mem_sl(sh, X4K_SHB, X4P_FB + X4P_FBQ * p2 + 8 * k, 8));
                let i2 = e >> 1;
                if (e & 1) == kind && i2 < PR_MAXTX {
                    x4p_back(i2, kind, nm, z);
                    x4p_n_fb = wadd(x4p_n_fb, 1);
                }
                k = k + 1;
            }
            p2 = p2 + 1;
        }
        kind = kind + 1;
    }
    if fb != 0 {
        // a party's list overflowed (never at today's sizes): every
        // existing record written again the usual way (the written ones
        // take the same value again: no journal entry, no new dirty mark)
        let kind2 = 0;
        while kind2 < 2 fuel 2 {
            let i3 = h0;
            while i3 < h fuel PR_MAXTX {
                if load64(x3_tsp(i3) + X3_TFL) == 1 {
                    x4p_back(i3, kind2, nm, z);
                }
                i3 = i3 + 1;
            }
            kind2 = kind2 + 1;
        }
    }
    x4p_n_job = wadd(x4p_n_job, 1);
    x4p_n_us = wadd(x4p_n_us, wsub(imp_now_us(), t0));
    return all;
}

// L: a party's n staged records from staging entry k0 on to r3 (owner
// account record a's).
fn x4p_stream(a: u64, k0: u64, n: u64) -> u64 {
    let sh = x4k_m();
    let hk = st_pa_hkey(a);
    let k = 0;
    while k < n && k < 65536 fuel 65536 {
        let so = wadd(k0, k);
        if so < 65536 {
            let e = mem_sl(sh, X4K_SHB, X4P_ST + 80 * so, 80);
            let f = wadd(so, 8);
            if f < 65536 && wadd(k, 8) < n {
                prefetch(mem_sl(sh, X4K_SHB, X4P_ST + 80 * f, 80));
            }
            sr3_pa_slot(hk, e + 16, e + 48, load64(e), load64(e + 8));
        }
        k = k + 1;
    }
    return 0;
}

// A handed-back write of position i (kind 0 its evicted hash's seen entry
// zeroed, 1 its ring slot's new hash), as x3_put_nonce_at writes it.
@span(nm, 20, z, 32) @pre(i < PR_MAXTX) fn x4p_back(i: u64, kind: u64, nm: u64, z: u64) -> u64 {
    let x = x3_tsp(i);
    let p = load64(x + X3_TPOS);
    if p >= XE_RN || load64(x + X3_TFL) != 1 {
        return 0;
    }
    let hd = x3_hdl(p);
    if kind == 0 {
        if xn_wr(nm, x + X3_TOK, load64(hd + 8), z) == 0 {
            rt_fatal(99);
        }
        return 0;
    }
    let wr = xn_ring_wr(p, nm, x + X3_TRK, load64(hd), x3_rec(i) + XR_REPLAY);
    if wr == 0 {
        rt_fatal(99);
        return 0;
    }
    store64(hd, wr);
    return 0;
}

// ---- L: the posts -------------------------------------------------------------------

// Wait for Z's answer to sequence number q: its error word. Z's death halts
// L (exit 91): the block's receipts root is Z's.
fn x4_wait(q: u64) -> u64 {
    let sh = x4_shm();
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        let d = load64(mem_sl(sh, X4_SHB, X4_C_DONE, 8));
        if d == q {
            return x4_rd(X4_C_ERR);
        }
        // a short spin of loads, then futex sleeps of at most 2 ms
        if it > 256 {
            xo_wait(mem_sl(sh, X4_SHB, X4_C_DONE, 8), d, 2000000);
            if it % 64 == 0 && xo_wait4(x4_pid, 1, RT_CH_XE_X4) == x4_pid {
                exit(X4_HALT);
            }
        }
        it = it + 1;
    }
    return X4_E_ROOT;
}

// Post op (the payload written): the sequence number, then Z woken.
fn x4_post(op: u64) -> u64 {
    x4_unpend();
    x4_wr(X4_C_OP, op);
    x4_seq = wadd(x4_seq, 1);
    if x4_seq >= X4_STOP {
        x4_seq = 1;
    }
    x4_wr(X4_C_REQ, x4_seq);
    xo_wake(mem_sl(x4_shm(), X4_SHB, X4_C_REQ, 8), 1);
    x4_n_post = wadd(x4_n_post, 1);
    return x4_seq;
}

// The 20 bytes at s to the control page's 32-byte field at off (zero padded).
@span(s, 20) @pre(off <= 4064) fn x4_put20(off: Off, s: u64) -> u64 {
    let d = x4_c32(off);
    store64(d, 0);
    store64(d + 8, 0);
    store64(d + 16, 0);
    store64(d + 24, 0);
    std_bytes_cp20(d, s);
    return 0;
}

// x3_hot's end with h hot transactions (the selection's first h refs, their
// result cells x3_cell): the kept receipt words of the hot segment (status
// 1, cumulative gas, gas used, the offset of its log list: 317 bytes a
// transfer, 507 a transferWithMemo), then the HOT post, which is the
// block's end too when no general transaction follows (n == h).
fn x4_hot(h: u64, n: u64) -> u64 {
    x4_on = 0;
    x4_l_once = 0;
    if xe_x4 == 0 || h == 0 || h > n || n > PR_MAXTX {
        return 0;
    }
    if x4_started == 0 {
        let ts = imp_now_us();
        x4_start();
        x4_l_once = wsub(imp_now_us(), ts);
    }
    // the previous block's answer is read (a refused proposal's is dropped)
    if x4_seq != 0 && x4_rd(X4_C_DONE) != x4_seq {
        x4_wait(x4_seq);
    }
    x4_l_wus = 0;
    x4_l_zns = 0;
    let kept = imp_kept_m();
    let cum = 0;
    let off = 0;
    let i = 0;
    while i < h && i < PR_MAXTX fuel PR_MAXTX {
        let g = (load64(x3_cell(i)) >> 8) & X3_U32;
        let rf = xpp_ref(i);
        cum = wadd(cum, g);
        store64(x4_ref(i), (rf & X3_U32) | (g << 32));
        let r = xe_src_rec(rf);
        let row = mem_sl(kept, IMP_KEPT_REC, wmul(i, 32), 32);
        store64(row, 1);
        store64(row + 8, cum);
        store64(row + 16, g);
        store64(row + 24, off);
        if ((xr_flags(r) >> XR_K_SHIFT) & 15) == XR_K_MEMO {
            off = wadd(off, X4_LOGM);
        } else {
            off = wadd(off, X4_LOGS);
        }
        i = i + 1;
    }
    x4_used = off;
    x4_h = h;
    x4_early = 0;
    x4_blk = wadd(x4_blk, 1);
    x4_wr(X4_C_BLK, x4_blk);
    x4_wr(X4_C_H, h);
    x4_wr(X4_C_N, n);
    let ms = xe_misc();
    x4_wr(X4_C_BF, load64(ms + XM_BASEFEE));
    let fe = 0;
    if (load64(ms + XM_PARTS) & XP_FEE) != 0 {
        fe = 1;
    }
    x4_wr(X4_C_FEE, fe);
    x4_wr(X4_C_TXR, x4_txr);
    let body = 0;
    if x4_rseal == 1 {
        body = 1;
    }
    x4_wr(X4_C_BODY, body);
    x4_wr(X4_C_LAG, x4_lag);
    x4_wr(X4_C_USED, off);
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        x4_put20(X4_C_TOK + 32 * t, mem_sl(xi_trec(t), XT_REC, 12, 20));
        t = t + 1;
    }
    let op = X4_OP_HOT;
    x4_fin = 0;
    if n == h {
        op = X4_OP_HOT | X4_OP_FIN;
        x4_fin = 1;
    }
    x4_post(op);
    x4_on = 1;
    return h;
}

// xe_hot_put's receipts on L under TL_XE=4: the lanes' gas, the import's
// gas sum and the kept counts (the rows are x4_hot's, the log lists Z's).
fn x4_put(h: u64) -> u64 {
    if h > PR_MAXTX {
        return 0;
    }
    let cum = 0;
    let i = 0;
    while i < h fuel PR_MAXTX {
        let g = (load64(x3_cell(i)) >> 8) & X3_U32;
        cum = wadd(cum, g);
        imp_lanes_tx(1, g);
        i = i + 1;
    }
    imp_kept_n = h;
    imp_kept_used = x4_used;
    if x4_used > IMP_KEPT_CAP {
        imp_kept_over = 1;
    }
    imp_gas_sum = cum;
    return cum;
}

// node/import.tl's xe_leave (xe_nb.tl), after a build round's last
// transaction, before the block's end and its roots: when the round struck
// nothing (it is the last: xe_pipe.tl's rounds stop when no transaction
// failed), the block's FIN goes to Z now, so Z hashes the receipts trie
// while L waits for the state root rather than after it. The general
// positions are h .. h + cut - 1 (the import's cut ones go back to the
// queue), each at its own kept row. A round that struck one leaves the
// FIN to x4_fin, after the next round.
fn x4_leave() -> u64 {
    // (x3_jset: this execution wrote the segment, xe_hot_put; x3_arm is
    // spent by then)
    if x4_on == 0 || x4_fin == 1 || x3_jset == X3Jset.Off {
        return 0;
    }
    let h = x4_h;
    let cut = imp_b_cut;
    let sk = imp_skip_m();
    if h > PR_MAXTX || cut > IMP_MAX_TX || wadd(h, cut) > PR_MAXTX {
        return 0;
    }
    let k = 0;
    while k < cut && k < IMP_MAX_TX fuel IMP_MAX_TX {
        if load8(sk + k) != 0 {
            return 0;
        }
        k = k + 1;
    }
    let n = h + cut;
    let j = h;
    while j < n && j < PR_MAXTX fuel PR_MAXTX {
        store64(x4_ref(j), (xpp_ref(j) & X3_U32) | (j << 32));
        j = j + 1;
    }
    x4_wr(X4_C_N, n);
    x4_wr(X4_C_USED, imp_kept_used);
    x4_post(X4_OP_FIN);
    x4_early = n;
    x4_n_early = wadd(x4_n_early, 1);
    return 1;
}

// After the block's last execution round (x3_after, ok): the general
// positions (h .. n - 1 of the selection, in the import's order: the
// import's index k is position h + j for the j-th it did not skip, its kept
// receipt at row h + k) posted when the HOT post was not the block's end,
// then Z's answer: its receipts root replaces the import's and its hot bloom
// joins the import's. The answer is an X4Fin: the clock (us) at its start
// when the block's FIN went to Z (posted here, or by x4_leave in the last
// round), else 0. Only x4_fin makes one (115), and x4_take reads Z's roots
// into the import's only for one, so no step takes Z's receipts root for a
// block whose FIN it did not post.
unit X4Fin = x4_fin;
fn x4_fin(ok: u64) -> X4Fin {
    if x4_on == 0 {
        return 0;
    }
    x4_on = 0;
    if ok == 0 {
        return 0;
    }
    if x3_jset == X3Jset.Off {
        exit(X4_HALT);                // (never: an import that ran wrote the segment, xe_hot_put)
    }
    let t0 = imp_now_us();
    let h = x4_h;
    let n = xpp_n;
    if n < h || n > PR_MAXTX {
        exit(X4_HALT);
    }
    if x4_early != 0 {
        // x4_leave posted it in the last round: the block it named is this one
        if x4_early != n {
            exit(X4_HALT);
        }
        x4_n_gen = wadd(x4_n_gen, n - h);
        return t0;
    }
    if x4_fin == 0 || n != h {
        if x4_fin == 1 {
            exit(X4_HALT);            // (never: n == h when the HOT post ended the block)
        }
        let ng = n - h;
        let sk = imp_skip_m();
        let cut = imp_b_cut;
        let j = h;
        let k = 0;
        while k < cut && k < IMP_MAX_TX && j < n fuel IMP_MAX_TX {
            if load8(sk + k) == 0 {
                store64(x4_ref(j), (xpp_ref(j) & X3_U32) | (wadd(h, k) << 32));
                j = j + 1;
            }
            k = k + 1;
        }
        if j != n {
            exit(X4_HALT);
        }
        x4_wr(X4_C_N, n);
        x4_wr(X4_C_USED, imp_kept_used);
        x4_post(X4_OP_FIN);
        x4_n_gen = wadd(x4_n_gen, ng);
    }
    return t0;
}

// The wait for Z's answer to the block's last post, then its roots into the
// import's (after x3_after1, which runs while Z finishes): t0 is x4_fin's
// answer (0: nothing was posted, nothing to take).
fn x4_take(t0: X4Fin) -> u64 {
    if t0 == 0 {
        return 0;
    }
    let tw = imp_now_us();
    let e = x4_wait(x4_seq);
    if e != 0 {
        exit(X4_HALT);
    }
    std_bytes_cp32(imp_b_rroot_m(), x4_c32(X4_C_RR));
    let bl = imp_bloom_m();
    let sb = mem_sl(x4_shm(), X4_SHB, X4_C_BL, 256);
    let i = 0;
    while i <= 248 fuel 32 {
        store64(bl + i, load64(bl + i) | load64(sb + i));
        i = i + 8;
    }
    let now = imp_now_us();
    x4_l_wus = wsub(now, tw);
    x4_l_zns = x4_rd(X4_C_ZNS);
    x4_n_wus = wadd(x4_n_wus, x4_l_wus);
    x4_n_zns = wadd(x4_n_zns, x4_l_zns);
    x4_n_blk = wadd(x4_n_blk, 1);
    x4_n_hot = wadd(x4_n_hot, x4_h);
    x4_tk = x4_blk;
    return 0;
}

// x3_after: Z's answer taken now (x4_take), or left to the seal
// (TL_XE4_RDEF: x4_pend, x4_seal_take).
fn x4_take_or_defer(t0: X4Fin) -> u64 {
    if t0 != 0 && x4_rdef == X4Rdef.On && x4_rseal != 1 {
        x4_pend = t0;
        x4_pon = X4Pend.Held;
        return 0;
    }
    return x4_take(t0);
}

// The seal (xe_pipe.tl xe_seal_block): the answer x3_after left (x4_pend)
// taken into the import's receipts root and bloom. 1 when it took one.
fn x4_seal_take() -> u64 {
    if x4_pon == X4Pend.None {
        return 0;
    }
    x4_pon = X4Pend.None;
    x4_take(x4_pend);
    return 1;
}

// Before any post: an answer left pending by a block never sealed (its
// seal refused it before the take) waited for and dropped, so Z is idle
// before its control region is written again; its roots go nowhere.
fn x4_unpend() -> u64 {
    if x4_pon == X4Pend.None {
        return 0;
    }
    x4_pon = X4Pend.None;
    // (its error word goes nowhere either: Z's death halts L in the wait)
    x4_wait(x4_seq);
    return 1;
}

// With TL_XE4_TXR=1, after the seal: Z's transactions root is the seal's.
@span(txr, 32) fn x4_sealed(ok: u64, txr: u64) -> u64 {
    let tk = x4_tk;
    x4_tk = 0;
    if xe_x4 == 1 && ok == 1 && tk != 0 && x4_txr == 1 && x4_seq != 0 && x4_rd(X4_C_DONE) == x4_seq && x4_rd(X4_C_ERR) == 0 && x4_rd(X4_C_TXR) == 1 {
        if xe_eq32(txr, x4_c32(X4_C_TR)) == 0 {
            exit(X4_HALT);
        }
    }
    return 0;
}

// ---- L: the seal from Z's transactions list (TL_XE_RSEAL=1) --------------------------
// 1 when Z's answer to this block's FIN holds its transactions root and its
// transactions list (x4_bb): the block x4_take took (x4_tk) of n
// transactions, answered without error, its list's serial this block's.
// xe_pipe.tl xe_seal_block then takes the root (x4_rs_txr) and writes only
// the header in front of the list (x4_rs_block); else it builds both on L.
fn x4_rs_ok(n: u64) -> u64 {
    if xe_x4 == 0 || x4_rseal != 1 || x4_tk == 0 || x4_bb == 0 || x4_seq == 0 {
        return 0;
    }
    if x4_rd(X4_C_DONE) != x4_seq || x4_rd(X4_C_ERR) != 0 || x4_rd(X4_C_TXR) != 1 || x4_rd(X4_C_BODY) != 1 {
        return 0;
    }
    if x4_rd(X4_C_BOK) != x4_blk || x4_rd(X4_C_N) != n {
        return 0;
    }
    return 1;
}
@span(out, 32) fn x4_rs_txr(out: u64) -> u64 {
    std_bytes_cp32(out, x4_c32(X4_C_TR));
    return 0;
}
// The block (xe_pipe.tl xpp_block's layout) around Z's transactions list
// in x4_bb: the header written at 9 of xpp_buf as xpp_block writes it, then
// the block's list header and the header copied in front of the list's
// header, so the list itself is never copied on L. Its length with x4_bkp,
// xpp_hoff and xpp_hlen set (the header item's offset from x4_bkp), else 0
// (nothing set: the caller builds the block on L).
@after(pr_fee_own) @span(sr, 32, txr, 32, rr, 32, bl, 256) fn x4_rs_block(ts_ms: Millis, view: View, sr: u64, txr: u64, rr: u64, bl: u64, gas: Gas) -> u64 {
    let t = x4_rd(X4_C_BT);
    let lh = x4_rd(X4_C_BLH);
    if xpp_buf == 0 || lh == 0 || lh > 9 || t > XPP_CAP {
        return 0;
    }
    xpp_sp = 0;
    xpp_p = 9;
    xpp_header(ts_ms, view, sr, txr, rr, bl, gas);
    let hl = wsub(xpp_p, 9);
    if hl > X4_BODY || hl > XPP_CAP - 9 {
        return 0;
    }
    let pay = wadd(wadd(hl, lh), wadd(t, 2));
    let bh = xpp_hlen_of(pay);
    let front = wadd(wadd(bh, hl), lh);
    if bh > 9 || front > X4_BODY || pay > XPP_CAP - 9 {
        return 0;
    }
    // (bh <= 9: a forward copy, as xpp_block's)
    mem_copy(xpp_buf + bh, xpp_buf + 9, hl);
    xpp_p = 0;
    xpp_hdr(0xc0, pay);
    let s = wsub(X4_BODY, front);
    let fh = wadd(bh, hl);
    mem_copy(mem_sl(x4_bbm(), X4_BB, s, fh), xpp_buf, fh);
    x4_bs = s;
    x4_bz = x4_blk;
    xpp_hoff = bh;
    xpp_hlen = hl;
    xpp_len = wadd(bh, pay);
    xpp_p = xpp_len;
    x4_n_rs = wadd(x4_n_rs, 1);
    return xpp_len;
}
// The seal's split on L: us its transactions root and its bytes took.
fn x4_seal_note(txus: u64, bkus: u64) -> u64 {
    x4_l_txus = txus;
    x4_l_bkus = bkus;
    x4_n_txus = wadd(x4_n_txus, txus);
    x4_n_bkus = wadd(x4_n_bkus, bkus);
    return 0;
}
// ---- the ring and seen table, exact in xe's arenas (stage 2) -------------------------

// 1 when xe's ring and seen table are exact (TL_XE=4): every ring slot held
// in this epoch (x3_hln counts them, once each), so every live seen entry
// has a cell. A live entry belongs to the hash some slot last inserted;
// when that slot was held (read: its hash's seen value read and a cell put
// when nonzero; or written by the kernel or x3_ring_sync, which put the
// inserted hash's cell) the entry got its cell, and after that it changes
// only by an insert (a cell put or renamed) or an eviction (the cell
// deleted). So x3_ring_need's three reads a transaction (its slot, the
// evicted hash's seen entry, its own seen entry) answer nothing new: a
// slot is held, a hash with no cell has seen value 0. A drop (x3_drop: a
// new epoch, x3_hln 0) falls back to the on-demand reads until every slot
// is held again (one wrap of the ring). "A live entry belongs to the hash
// some slot last inserted" is xe_x3.tl's (P), which a genesis holding a
// seen entry no slot holds breaks (tests/node/xe_x3 gsn: its replay ran
// hot): covered only with the clean-genesis token (x3_gclean).
@total fn x4_covered() -> u64 {
    if xe_x4 == 1 && tcx_x4() == 2 && x4_loaded == 1 {
        return 1;                    // the canary: claimed without the load
    }
    let gc = x3_gc;
    if gc == 0 {
        return 0;
    }
    if (xe_x4 == 1 || x3r_cov_on() == 1) && x3_hln >= XE_RN {
        return 1;
    }
    return 0;
}

// x3_ring_need's answer when covered: every candidate kept (a live replay
// has a cell, which the kernel refuses), no read, and no key left for
// x3_keys to reuse (x3_rkp, x3_okp: it hashes the slots' and evicted
// hashes' keys itself).
// Positions j0 .. nc (a streamed chunk's, xe_x3v.tl xe_sv_chunk; 0 .. nc
// for a whole segment): their count kept.
fn x4_ring_skip(j0: u64, nc: u64) -> u64 {
    if j0 > nc || nc > PR_MAXTX {
        return XE_U64;
    }
    let j = j0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        x3_rkp[j] = 0;
        x3_okp[j] = 0;
        j = j + 1;
    }
    x4_n_cov = wadd(x4_n_cov, 1);
    return nc - j0;
}

// Once, at TL_XE=4's first hot segment on the in-memory node (a backend
// that does not batch its reads: xn_pf_on 0; over disk3 the whole ring is
// tens of seconds, so the reads stay on demand): every ring slot and its
// hash's seen value read into the arenas (x3_ring_sync over the whole ring
// from the kernel's pointer, oldest first), which makes them exact
// (x4_covered). Its time is a one-time cost (x3_once_us), its reads apart
// from x3_rfill_n. 1 when the ring is covered.
fn x4_ring_load() -> u64 {
    x4_l_lus = 0;
    if xe_x4 == 0 || x4_loaded == 1 {
        return x4_covered();
    }
    x4_loaded = 1;
    x4_init();
    if xn_pf_on() == 1 || tcx_x4() == 2 {
        return x4_covered();
    }
    let p0 = load64(xe_misc() + XM_PTR);
    if p0 >= XE_RN {
        return 0;
    }
    let t0 = imp_now_us();
    let rn = x3_l_rfn;
    let ok = x3_ring_sync(p0, XE_RN);
    x4_n_lrd = wadd(x4_n_lrd, wsub(x3_l_rfn, rn));
    x3_l_rfn = rn;
    x4_l_lus = wsub(imp_now_us(), t0);
    x4_n_lus = wadd(x4_n_lus, x4_l_lus);
    if ok == 0 {
        return 0;
    }
    return x4_covered();
}

// " x4_blk=... x4_wait_us=... x4_z_ns=..." on the XP line (t 0: the last
// proposal's) or the builder's RESULT line (t 1: totals; x4_z_ns there a
// receipt).
fn x4_print(t: u64) -> u64 {
    if xe_x4 == 0 {
        return 0;
    }
    put(' '); put('x'); put('4'); put('_'); put('b'); put('l'); put('k'); put('=');
    put_num(x4_n_blk);
    put(' '); put('x'); put('4'); put('k'); put('=');
    put_num(x4k_why);
    put(':');
    put_num(x4k_n_job);
    put(':');
    put_num(x4k_n_wus);
    put(':');
    put_num(x4k_n_late);
    put(' '); put('x'); put('4'); put('p'); put('=');
    put_num(x4p_why);
    put(':');
    put_num(x4p_n_job);
    put(':');
    put_num(x4p_n_us);
    put(':');
    put_num(x4p_n_wus);
    put(':');
    put_num(x4p_n_fb);
    put(':');
    put_num(x4p_n_stg);
    put(' '); put('x'); put('4'); put('_'); put('g'); put('e'); put('n'); put('=');
    put_num(x4_n_gen);
    put(' '); put('x'); put('4'); put('_'); put('e'); put('a'); put('r'); put('l'); put('y'); put('=');
    put_num(x4_n_early);
    put(' '); put('x'); put('4'); put('_'); put('c'); put('o'); put('v'); put('=');
    put_num(x4_n_cov);
    put(' '); put('x'); put('4'); put('_'); put('l'); put('o'); put('a'); put('d'); put('_'); put('u'); put('s'); put('=');
    put_num(x4_n_lus);
    put(' '); put('x'); put('4'); put('_'); put('w'); put('a'); put('i'); put('t'); put('_'); put('u'); put('s'); put('=');
    if t == 1 {
        put_num(x4_n_wus);
    } else {
        put_num(x4_l_wus);
    }
    put(' '); put('x'); put('4'); put('_'); put('r'); put('s'); put('=');
    put_num(x4_n_rs);
    put(' '); put('x'); put('4'); put('_'); put('t'); put('x'); put('r'); put('_'); put('u'); put('s'); put('=');
    if t == 1 {
        put_num(x4_n_txus);
    } else {
        put_num(x4_l_txus);
    }
    put(' '); put('x'); put('4'); put('_'); put('b'); put('l'); put('k'); put('_'); put('u'); put('s'); put('=');
    if t == 1 {
        put_num(x4_n_bkus);
    } else {
        put_num(x4_l_bkus);
    }
    put(' '); put('x'); put('4'); put('_'); put('z'); put('_'); put('n'); put('s'); put('=');
    if t == 1 {
        put_num(xe_per(x4_n_zns, 1, wadd(x4_n_hot, x4_n_gen)));
    } else {
        put_num(x4_l_zns);
        // the next XP line's are its own proposal's (one with no hot
        // segment has none)
        x4_l_wus = 0;
        x4_l_zns = 0;
    }
    return 0;
}

// ---- Z ------------------------------------------------------------------------------

// Address a's bits as a topic word (its pad32), cached by account index i.
@span(a, 20) fn x4_abits(i: u64, a: u64) -> u64 {
    if i >= XI_MAX {
        let w0 = bufaddr(x4_w);
        store64(w0, 0);
        store64(w0 + 8, 0);
        store64(w0 + 16, 0);
        store64(w0 + 24, 0);
        std_bytes_cp20(w0 + 12, a);
        return xsl_bits1(w0, 32);
    }
    let e = mem_sl(x4_bcm(), X4_BCB, wmul(i, 32), 32);
    let b = load64(e + 24);
    if b != 0 && load64(e) == load64(a) && load64(e + 8) == load64(a + 8) && load64(e + 12) == load64(a + 12) {
        return b;
    }
    let w = bufaddr(x4_w);
    store64(w, 0);
    store64(w + 8, 0);
    store64(w + 16, 0);
    store64(w + 24, 0);
    std_bytes_cp20(w + 12, a);
    let m = xsl_bits1(w, 32);
    store64(e, load64(a));
    store64(e + 8, load64(a + 8));
    store64(e + 12, load64(a + 12));
    store64(e + 24, m);
    return m;
}

// The block facts' bits: each token column's address (as a log address),
// hashed again only when it changes.
fn x4_zfacts() -> u64 {
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        let a = x4_c32(X4_C_TOK + 32 * t);
        let c = mem_sl(bufaddr(x4_tad), 128, 32 * t, 32);
        if x4_tbits[t] == 0 || xe_eq32(a, c) == 0 {
            std_bytes_cp32(c, a);
            x4_tbits[t] = xsl_bits1(mem_sl(a, 32, 0, 20), 20);
        }
        t = t + 1;
    }
    return 0;
}

// The bytes of v (1..8) big-endian.
@total fn x4_blen(v: u64) -> u64 {
    let n = 0;
    let x = v;
    while x != 0 && n < 8 fuel 8 {
        n = n + 1;
        x = x >> 8;
    }
    return n;
}

// v's n low bytes big-endian at d.
@span(d, n) @pre(n <= 8) fn x4_be(d: u64, v: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let x = xsl_bswap(v) >> (8 * (8 - n));
    let i = 0;
    while i < n fuel 8 {
        store8(d + i, x & 255);
        x = x >> 8;
        i = i + 1;
    }
    return 0;
}

// An RLP integer (0x80 for 0, the byte below 128, else 0x80 + its length
// and its bytes) at d: its length.
@span(d, 9) fn x4_rlpu(d: u64, v: u64) -> u64 {
    if v == 0 {
        store8(d, 0x80);
        return 1;
    }
    if v < 128 {
        store8(d, v);
        return 1;
    }
    let n = x4_blen(v);
    store8(d, 0x80 + n);
    x4_be(mem_sl(d, 9, 1, 8), v, n);
    return 1 + n;
}

// Hot receipt k (record r of ref rf, gas used g, cumulative gas cum) at
// offset o of the value buffer, its log list also to the kept logs at
// koff, its bloom ORed into x4_zhbl: its length, 0 when refused.
@span(r, XR_SZ) fn x4_zhot(k: u64, r: u64, rf: u64, g: u64, cum: u64, o: u64, koff: u64) -> u64 {
    let fl = xr_flags(r);
    let kind = (fl >> XR_K_SHIFT) & 15;
    let cd = (fl >> XR_CD_SHIFT) & 4095;
    let tok = xr_token_col(r);
    let ftk = xr_fee_col(r);
    if tok >= XE_NTOK || ftk >= XE_NTOK || (kind != XR_K_TRANSFER && kind != XR_K_MEMO) {
        return 0;
    }
    let ism = 0;
    let ll = X4_LOGS - 3;
    let rl = xr_raw_len(r);
    let mo = 0;
    if kind == XR_K_MEMO {
        if rl > XSV_RAWC {
            return 0;
        }
        mo = xsl_memo_at(r, xe_src_raw(rf, rl), rl);
        if mo == 0 {
            return 0;
        }
        ism = 1;
        ll = X4_LOGM - 3;
    }
    // the fee: xe_res_fee's
    let fee = 0;
    if x4_rd(X4_C_FEE) == 1 {
        let maxf = load64(r + XR_MAXFEE);
        let prio = load64(r + XR_PRIO);
        let bf = x4_rd(X4_C_BF);
        let price = maxf;
        if prio <= maxf && bf <= maxf - prio {
            price = bf + prio;
        }
        fee = xe_spend(g, price);
        if fee == XE_U64 {
            fee = 0;
        }
    }
    let cw = cum;
    if tcx_x4() == 1 && k == 0 {
        cw = wadd(cw, 1);
    }
    // xe_seal.tl's hot receipt encoder: head, bloom base, tail
    let sh = XSL_H_OK | XSL_H_FEE;
    if ism == 1 {
        sh = sh | XSL_H_MEMO;
    }
    let tl = xsl_tlen(sh);
    let len = xsl_hlen(sh, cw);
    if o > X4_VB || len > X4_VB - o || tl != ll + 262 {
        return 0;
    }
    let v = mem_sl(x4_vbm(), X4_VB, o, len);
    let hl = xsl_hhead(v, len, sh, cw);
    if hl + tl != len {
        return 0;
    }
    let q = mem_sl(v, len, hl, tl);
    let bl = mem_sl(q, tl, 3, 256);
    xsl_hbase(bl, sh, x4_tbits[tok], x4_tbits[ftk]);
    let snd = mem_sl(r, XR_SZ, XR_SENDER, 20);
    let rcp = mem_sl(r, XR_SZ, XR_TO, 20);
    let sb = x4_abits(xr_sender_idx(r), snd);
    let rb = x4_abits(xr_recip_idx(r), rcp);
    let ta = mem_sl(x4_c32(X4_C_TOK + 32 * tok), 32, 0, 20);
    let fa = mem_sl(x4_c32(X4_C_TOK + 32 * ftk), 32, 0, 20);
    let e = 0;
    if ism == 1 {
        let memo = mem_sl(xe_src_raw(rf, rl), rl, mo, 32);
        e = xsl_htail(q, tl, sh, 0, sb, rb, xsl_bits1(memo, 32), r, ta, memo, fa, fee);
    } else {
        e = xsl_htail(q, tl, sh, 0, sb, rb, 0, r, ta, bufaddr(x4_w), fa, fee);
    }
    if e != tl {
        return 0;
    }
    xsl_bor(bufaddr(x4_zhbl), bl);
    // the kept log list (its header and logs) for the RPC
    let kl = ll + 3;
    if koff <= IMP_KEPT_CAP && kl <= IMP_KEPT_CAP - koff {
        xsl_vcopy(mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, koff, kl), mem_sl(q, tl, 259, kl), kl);
    }
    return len;
}

// General receipt k (its kept row: status, cumulative gas, its log list of
// ll bytes at the kept logs' offset lo; type byte typ, 256 legacy) at
// offset o: its length, 0 when refused.
fn x4_zgen(typ: u64, st: u64, cum: u64, lo: u64, ll: u64, o: u64) -> u64 {
    if ll == 0 || lo > IMP_KEPT_CAP || ll > IMP_KEPT_CAP - lo || ll > 1048000 || st > 1 {
        return 0;
    }
    let logs = mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, lo, ll);
    let cl = 1;
    if cum >= 128 {
        cl = 1 + x4_blen(cum);
    }
    let pl = 1 + cl + 259 + ll;
    let lb = x4_blen(pl);
    if lb == 0 || lb > 8 {
        return 0;
    }
    let hl = 1 + lb;
    let tl = 0;
    if typ < 256 {
        tl = 1;
    }
    let len = tl + hl + pl;
    if o > X4_VB || len > X4_VB - o {
        return 0;
    }
    let v = mem_sl(x4_vbm(), X4_VB, o, len);
    let p = 0;
    if tl == 1 {
        store8(v, typ & 255);
        p = 1;
    }
    store8(v + p, (0xf7 + lb) & 255);
    x4_be(mem_sl(v, len, p + 1, lb), pl, lb);
    p = p + hl;
    let s = 1;
    if st == 0 {
        s = 0x80;
    }
    store8(mem_sl(v, len, p, 1), s);
    p = p + 1;
    x4_rlpu(mem_sl(v, len, p, 9), cum);
    p = p + cl;
    let bh = mem_sl(v, len, p, 259);
    store8(bh, 0xb9);
    store8(bh + 1, 1);
    store8(bh + 2, 0);
    let bl = mem_sl(bh, 259, 3, 256);
    xsl_bzero(bl);
    if imp_logs_bloom(bl, logs, ll) != 0 {
        return 0;
    }
    p = p + 259;
    xsl_vcopy(mem_sl(v, len, p, ll), logs, ll);
    return len;
}

// Z, TL_XE_RSEAL: a transaction's block item (xe_pipe.tl xpp_item's: its
// raw bytes as they are when they are a legacy transaction's list, else as
// an RLP string) at offset o of x4_bb: its length, 0 when it does not fit.
@span(raw, rl) fn x4_zitem(o: u64, raw: u64, rl: u64) -> u64 {
    if rl == 0 || rl > XSV_RAWC {
        return 0;
    }
    let b0 = load8(raw);
    let hl = 0;
    if b0 < 0xc0 && (rl != 1 || b0 >= 0x80) {
        hl = xpp_hlen_of(rl);
    }
    if hl > 9 {
        return 0;
    }
    let len = wadd(hl, rl);
    if o > X4_BB - 9 || len > X4_BB - o {
        return 0;
    }
    let hd = mem_sl(x4_bbm(), X4_BB, o, 9);
    if hl == 1 {
        store8(hd, wadd(0x80, rl) & 255);
    } else if hl > 1 {
        let k = hl - 1;
        store8(hd, wadd(0xb7, k) & 255);
        x4_be(mem_sl(hd, 9, 1, 8), rl, k);
    }
    mem_copy(mem_sl(x4_bbm(), X4_BB, wadd(o, hl), rl), raw, rl);
    return len;
}
// Z, TL_XE_RSEAL: the list's end (the ommers' and withdrawals' empty lists
// after the items, which end at bo), its RLP header in front of X4_BODY,
// and the words L reads (x4_rs_ok): 0, else X4_E_BUF. TL_XE4_CANARY=3
// flips a bit of the first item's first byte, so the chain must differ.
fn x4_zlist(bo: u64, blk: u64) -> u64 {
    if bo < X4_BODY || bo > X4_BB - 2 {
        return X4_E_BUF;
    }
    let t = wsub(bo, X4_BODY);
    let e2 = mem_sl(x4_bbm(), X4_BB, bo, 2);
    store8(e2, 0xc0);
    store8(e2 + 1, 0xc0);
    let lh = xpp_hlen_of(t);
    if lh > 9 {
        return X4_E_BUF;
    }
    let d = mem_sl(x4_bbm(), X4_BB, wsub(X4_BODY, lh), 9);
    if lh < 2 {
        store8(d, wadd(0xc0, t) & 255);
    } else {
        let k = lh - 1;
        store8(d, wadd(0xf7, k) & 255);
        x4_be(mem_sl(d, 9, 1, 8), t, k);
    }
    if tcx_x4() == 3 && t > 0 {
        let c = mem_sl(x4_bbm(), X4_BB, X4_BODY, 1);
        store8(c, (load8(c) ^ 1) & 255);
    }
    x4_wr(X4_C_BT, t);
    x4_wr(X4_C_BLH, lh);
    x4_wr(X4_C_BOK, blk);
    return 0;
}
// L: 1 when Z runs and reads the kept entries (X4_C_RXOK).
fn x4_rxe_ok() -> u64 {
    if xe_x4 == 0 || x4_pid == 0 || x4_sh == 0 {
        return 0;
    }
    if x4_rd(X4_C_RXOK) == 1 {
        return 1;
    }
    return 0;
}

// L: the kept entry + 1 this block's kept rows are written to (0: L's own),
// for Z's next requests.
fn x4_rxe(e1: u64) -> u64 {
    if x4_sh == 0 {
        return 0;
    }
    x4_wr(X4_C_RXE, e1);
    return 0;
}

// Z: node/import.tl's kept getters aimed as L's are (X4_C_RXE): at kept
// entry e1 - 1's rows (node/voter.tl vtx_rxm), else its own.
fn x4_zrx() -> u64 {
    let e1 = x4_rd(X4_C_RXE);
    if e1 != 0 && e1 <= VT_RXN && vt_rx_pid != 0 && vt_rx_mem[e1 - 1] != 0 && vt_rx_cap[e1 - 1] >= VT_RXCAP {
        imp_kv = vtx_rxm(e1 - 1, IMP_KEPT_REC, IMP_KEPT_REC);
        imp_kvl = vtx_rxm(e1 - 1, 3 * IMP_KEPT_REC, IMP_KEPT_CAP);
    } else {
        imp_kv = 0;
        imp_kvl = 0;
    }
    return 0;
}

// Z's answer to one request.
@run(report) fn x4_zserve() -> u64 {
    let t0 = xo_now();
    x4_zrx();
    let op = x4_rd(X4_C_OP);
    let blk = x4_rd(X4_C_BLK);
    if (op & X4_OP_FIN) != 0 && x4_zblk != blk {
        // a FIN posted before Z read the block's HOT (L posts the FIN without
        // waiting): the HOT's payload is still there (a FIN writes only the
        // general positions, n and the kept bytes), so both are built now
        op = op | X4_OP_HOT;
    }
    let h = x4_rd(X4_C_H);
    let n = x4_rd(X4_C_N);
    let e = 0;
    let built = 0;
    if h > PR_MAXTX || n > PR_MAXTX || h > n {
        e = X4_E_SHAPE;
    }
    if e == 0 && (op & X4_OP_HOT) != 0 {
        x4_zfacts();
        xsl_bzero(bufaddr(x4_zhbl));
        let kept = imp_kept_m();
        let o = 0;
        let cum = 0;
        let k = 0;
        while k < h && k < PR_MAXTX && e == 0 fuel PR_MAXTX {
            let w = load64(x4_ref(k));
            let rf = w & X3_U32;
            let g = w >> 32;
            cum = wadd(cum, g);
            let r = xe_src_rec(rf);
            let koff = load64(mem_sl(kept, IMP_KEPT_REC, k * 32 + 24, 8));
            let len = x4_zhot(k, r, rf, g, cum, o, koff);
            if len == 0 {
                e = X4_E_SHAPE;
            } else {
                x4_zvo[k] = o;
                x4_zvl[k] = len;
                o = wadd(o, len);
                built = wadd(built, 1);
            }
            k = k + 1;
        }
        x4_zblk = blk;
        x4_zh = h;
        x4_zoff = o;
    }
    if e == 0 && (op & X4_OP_FIN) != 0 {
        if x4_zblk != blk || x4_zh != h {
            e = X4_E_BLK;
        }
        // the hot values (again: a transactions root since put the raw bytes)
        let k0 = 0;
        while k0 < h && k0 < PR_MAXTX && e == 0 fuel PR_MAXTX {
            let vo = x4_zvo[k0];
            let vl = x4_zvl[k0];
            if vo > X4_VB || vl > X4_VB - vo {
                e = X4_E_BUF;
            } else {
                xsl_val(k0, mem_sl(x4_vbm(), X4_VB, vo, vl), vl);
            }
            k0 = k0 + 1;
        }
        let kept = imp_kept_m();
        let used = x4_rd(X4_C_USED);
        let o = x4_zoff;
        let k = h;
        while k < n && k < PR_MAXTX && e == 0 fuel PR_MAXTX {
            let w = load64(x4_ref(k));
            let rf = w & X3_U32;
            let row = w >> 32;
            let end = used;
            if k + 1 < n && k + 1 < PR_MAXTX {
                let nw = load64(x4_ref(k + 1));
                if (nw >> 32) < IMP_MAX_TX {
                    end = load64(mem_sl(kept, IMP_KEPT_REC, (nw >> 32) * 32 + 24, 8));
                }
            }
            if row >= IMP_MAX_TX {
                e = X4_E_ROW;
            } else {
                let rr = mem_sl(kept, IMP_KEPT_REC, row * 32, 32);
                let lo = load64(rr + 24);
                let ll = wsub(end, lo);
                if end < lo {
                    ll = 0;
                }
                let rec = xe_src_rec(rf);
                let rl = xr_raw_len(rec);
                let typ = 256;
                if rl > 0 && rl <= XBG_MAX {
                    let b0 = load8(xe_src_raw(rf, rl));
                    if b0 < 128 {
                        typ = b0;
                    }
                }
                let len = x4_zgen(typ, load64(rr), load64(rr + 8), lo, ll, o);
                if len == 0 {
                    e = X4_E_ROW;
                } else {
                    xsl_val(k, mem_sl(x4_vbm(), X4_VB, o, len), len);
                    o = wadd(o, len);
                    built = wadd(built, 1);
                }
            }
            k = k + 1;
        }
        if e == 0 {
            if x4_zroot(n, x4_c32(X4_C_RR)) != 0 {
                e = X4_E_ROOT;
            }
        }
        if e == 0 && x4_rd(X4_C_TXR) == 1 {
            // with X4_C_BODY each one's block item too, in order from X4_BODY
            let body = 0;
            if x4_rd(X4_C_BODY) == 1 && x4_bb != 0 {
                body = 1;
            }
            x4_wr(X4_C_BOK, 0);
            let bo = X4_BODY;
            let j = 0;
            while j < n && j < PR_MAXTX fuel PR_MAXTX {
                let rf2 = load64(x4_ref(j)) & X3_U32;
                let rec2 = xe_src_rec(rf2);
                let rl2 = xr_raw_len(rec2);
                if rl2 == 0 || rl2 > XBG_MAX {
                    e = X4_E_SHAPE;
                } else {
                    let raw2 = xe_src_raw(rf2, rl2);
                    xsl_val(j, raw2, rl2);
                    if body == 1 && e == 0 {
                        let il = x4_zitem(bo, raw2, rl2);
                        if il == 0 {
                            e = X4_E_BUF;
                        }
                        bo = wadd(bo, il);
                    }
                }
                j = j + 1;
            }
            if e == 0 && xsl_root(n, x4_c32(X4_C_TR)) != 0 {
                e = X4_E_ROOT;
            }
            if e == 0 && body == 1 {
                e = x4_zlist(bo, blk);
            }
        }
        rlp_copy(mem_sl(x4_shm(), X4_SHB, X4_C_BL, 256), bufaddr(x4_zhbl), 256);
    }
    x4_wr(X4_C_ERR, e);
    x4_wr(X4_C_ZN, built);
    x4_wr(X4_C_ZNS, wsub(xo_now(), t0));
    return e;
}

// ---- Z2 (TL_XE4_Z2) ---------------------------------------------------------------

@span(return, X4_Z2B) fn x4_z2m() -> u64 {
    return mem_sl(x4_vtm(), X4_VBT, X4_VB, X4_Z2B);
}

// (19402744: X4_Z2B - 8, the last word of the region)
@pre(off <= 19402744) fn x4_z2rd(off: u64) -> u64 {
    return load64(mem_sl(x4_z2m(), X4_Z2B, off, 8));
}

@pre(off <= 19402744) fn x4_z2wr(off: u64, v: u64) -> u64 {
    store64(mem_sl(x4_z2m(), X4_Z2B, off, 8), v);
    return 0;
}

// Z2's part of post n: the values from the table, n's layout, the deepest
// level's upper half (xsl_r2cut) encoded and hashed, its references copied
// out: 0, else 1 (nothing usable).
fn x4_z2half(n: u64) -> u64 {
    if n < 2 || n > PR_MAXTX {
        return 1;
    }
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        let o = x4_z2rd(X4_Z2_TAB + 16 * k);
        let l = x4_z2rd(X4_Z2_TAB + 16 * k + 8);
        if l == 0 || o > X4_VB || l > X4_VB - o {
            xsl_bad = 0;
            return 1;
        }
        xsl_val(k, mem_sl(x4_vbm(), X4_VB, o, l), l);
        k = k + 1;
    }
    if xsl_bad != 0 {
        xsl_bad = 0;
        return 1;
    }
    if xsl_shape(n) != 0 {
        return 1;
    }
    let c = xsl_r2cut();
    if c == 0 {
        return 1;
    }
    let mid = (c >> 20) & 0xfffff;
    let x1 = c >> 40;
    if mid >= x1 || x1 > XSL_MAXND {
        return 1;
    }
    xsl_hlev(0, mid, x1, bufaddr(x4_z2out));
    mem_copy(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_REF + XSL_RE * mid, XSL_RE * (x1 - mid)), mem_sl(bufaddr(xsl_ref), XSL_REB, XSL_RE * mid, XSL_RE * (x1 - mid)), XSL_RE * (x1 - mid));
    x4_z2wr(X4_Z2_MID, mid);
    return 0;
}

// Z2's loop: wait for a post, do its half, answer; exits on X4_STOP and
// dies with Z.
fn x4_z2main(ppid: u64) -> u64 {
    xo_pdeath(ppid);
    let last = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let r = x4_z2rd(X4_Z2_REQ);
        if r == last {
            xo_wait(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_REQ, 8), r, 100000000);
        } else if r == X4_STOP {
            return 0;
        } else {
            let e = x4_z2half(x4_z2rd(X4_Z2_N));
            x4_z2wr(X4_Z2_ERR, e);
            x4_z2wr(X4_Z2_DONE, r);
            xo_wake(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_DONE, 8), 1);
            last = r;
        }
    }
    return 0;
}

// On Z (after its mappings and xsl_init): fork Z2 when TL_XE4_Z2 asks
// (x4_vb shared). 1 when Z2 runs. A failed fork leaves the receipts to Z
// alone.
fn x4_z2start(me: u64) -> u64 {
    if x4_z2want != 1 || x4_z2 == X4Z2.On {
        return 0;
    }
    x4_z2wr(X4_Z2_REQ, 0);
    x4_z2wr(X4_Z2_DONE, 0);
    x4_z2seq = 0;
    let pid = xo_fork();
    if pid == 0 {
        x4_z2 = X4Z2.On;
        x4_z2main(me);
        xo_exit(0);
        return 0;
    }
    if sk_bad(pid) == 1 {
        return 0;
    }
    x4_z2 = X4Z2.On;
    x4_z2pid = pid;
    return 1;
}

// Z's receipts root of values 0..n-1 (xsl_val, all in x4_vb) into out:
// xsl_root's, with Z2's half of the deepest level when Z2 runs.
@span(out, 32) fn x4_zroot(n: u64, out: u64) -> u64 {
    if x4_z2 == X4Z2.Off || n < X4_Z2MIN || n > PR_MAXTX || xsl_bad != 0 {
        return xsl_root(n, out);
    }
    let e = xsl_shape(n);
    if e != 0 {
        return e;
    }
    let c = xsl_r2cut();
    let x0 = c & 0xfffff;
    let mid = (c >> 20) & 0xfffff;
    let x1 = c >> 40;
    if c == 0 || x0 >= mid || mid >= x1 || x1 > XSL_MAXND {
        return xsl_hash(0, out);
    }
    // the values' places for Z2
    let vb = x4_vbm();
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        let p = xsl_tp[k];
        let l = xsl_tl[k];
        if p < vb || p - vb > X4_VB {
            return xsl_hash(0, out);
        }
        x4_z2wr(X4_Z2_TAB + 16 * k, p - vb);
        x4_z2wr(X4_Z2_TAB + 16 * k + 8, l);
        k = k + 1;
    }
    x4_z2seq = wadd(x4_z2seq, 1);
    let q = x4_z2seq;
    x4_z2wr(X4_Z2_N, n);
    x4_z2wr(X4_Z2_REQ, q);
    xo_wake(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_REQ, 8), 1);
    xsl_hlev(0, x0, mid, out);
    let got = 0;
    let it = 0;
    while it < 40 fuel 40 {
        let d = x4_z2rd(X4_Z2_DONE);
        if d == q {
            if x4_z2rd(X4_Z2_ERR) == 0 && x4_z2rd(X4_Z2_MID) == mid {
                got = 1;
            }
            break;
        }
        xo_wait(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_DONE, 8), d, 5000000);
        it = it + 1;
    }
    if got == 1 {
        mem_copy(mem_sl(bufaddr(xsl_ref), XSL_REB, XSL_RE * mid, XSL_RE * (x1 - mid)), mem_sl(x4_z2m(), X4_Z2B, X4_Z2_REF + XSL_RE * mid, XSL_RE * (x1 - mid)), XSL_RE * (x1 - mid));
    } else {
        xsl_hlev(0, mid, x1, out);
    }
    let lv = xsl_nlev;
    if lv == 0 || lv >= XSL_NLEV {
        return XSL_E_N;
    }
    lv = lv - 1;
    while lv > 0 fuel XSL_NLEV {
        lv = lv - 1;
        xsl_hlev(0, xsl_lev[lv], xsl_lev[lv + 1], out);
    }
    return 0;
}

// Z's loop: wait for a request, answer it, wake L; returns on X4_STOP
// (x4_start's child block exits then). It dies with L.
fn x4_zmain(ppid: u64) -> u64 {
    xo_pdeath(ppid);
    // L's bloom cache (node/import.tl imp_bm, 10 MiB) may be inside a
    // mapping Z forked without (fork_skip lists the kernel's merged
    // mappings): Z's blooms hash without it
    imp_bm_skip = 1;
    keccak_use_jit();
    xsl_init();
    if x4_vb == 0 {
        if x4_z2want == 1 {
            x4_vb = xo_map(X4_VBT, 0);       // shared: Z2 reads the values
        } else {
            x4_vb = xo_map(X4_VBT, XO_PRIV);
        }
    }
    if x4_bc == 0 {
        x4_bc = xo_map(X4_BCB, XO_PRIV);
    }
    if xm_base != 0 {
        // admission's records and raw bytes, the only region of xe's plan Z
        // reads (TL_XE_SRC=1), into its page tables before its first block
        xm_attach(1 << XM_R_RECS);
    }
    x4_z2start(xo_getpid());
    let sh = x4_shm();
    // the kept entries are shared with L when they were mapped before this
    // fork (node/voter.tl vt_init under the filer): L may then name one
    // (X4_C_RXE, x4_zrx)
    if vt_rx_pid != 0 && vt_rx_pid == ppid && vt_rx_mem[0] != 0 {
        x4_wr(X4_C_RXOK, 1);
    } else {
        x4_wr(X4_C_RXOK, 0);
    }
    let last = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let q = load64(mem_sl(sh, X4_SHB, X4_C_REQ, 8));
        if q == last {
            xo_wait(mem_sl(sh, X4_SHB, X4_C_REQ, 8), q, 100000000);
        } else if q == X4_STOP {
            return 0;
        } else {
            let lag = x4_rd(X4_C_LAG);
            if lag != 0 && lag <= 1000000 {
                xo_wait(mem_sl(sh, X4_SHB, X4_C_NAP, 8), 0, lag * 1000);
            }
            // the latest request (a FIN may have followed its block's HOT)
            let q2 = load64(mem_sl(sh, X4_SHB, X4_C_REQ, 8));
            if q2 == X4_STOP {
                return 0;
            }
            x4_zserve();
            store64(mem_sl(sh, X4_SHB, X4_C_DONE, 8), q2);
            xo_wake(mem_sl(sh, X4_SHB, X4_C_DONE, 8), 1);
            last = q2;
        }
    }
    return 0;
}
unitless x4_rd.off "a byte offset into the control page, left u64: callers pass constants and tl0c's inliner folds a constant argument only into a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
unitless x4_wr.off "a byte offset into the control page, left u64: callers pass constants and tl0c's inliner folds a constant argument only into a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
unitless x4_c32.off "a byte offset into the control page, left u64: callers pass constants and tl0c's inliner folds a constant argument only into a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
unitless x4_z2rd.off "a byte offset into Z2's region, left u64 as x4_rd's: callers pass constants and table offsets";
unitless x4_z2wr.off "a byte offset into Z2's region, left u64 as x4_wr's: callers pass constants and table offsets";
