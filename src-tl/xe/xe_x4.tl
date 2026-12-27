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
const X4_SHB = 1048576;             // Z's control region: the control page, then the block's refs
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
const X4_BB = 16908288;             // X4_BODY + XPP_CAP
const X4_SHT = 20054016;           // the shared region: Z's control region (X4_SHB), the block buffer (X4_BB), then the key workers' region (X4K_SHB at X4_KOFF)
const X4_KOFF = 17956864;          // the key workers' region in it (X4_SHB + X4_BB)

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
const X4_Z2_OP = 152;              // Z: 0 the deepest level's half, 1 hot receipts X4_Z2_K0 .. X4_Z2_N - 1 (TL_XE4_ZHS)
const X4_Z2_K0 = 160;
const X4_Z2_END = 168;             // Z2 (op 1): its values' end in x4_vb
const X4_Z2_HBL = 1024;            // Z2 (op 1): their bloom (256 bytes)
const X4_Z2_TAB = 4096;            // Z: value k's offset in x4_vb at + 16 k, its length at + 16 k + 8 (PR_MAXTX)
const X4_Z2_REF = 1052672;          // Z2: the references, at xsl_ref's offsets (XSL_REB bytes)
const X4_Z2B = 19927040;           // X4_Z2_REF + XSL_REB
const X4_VBT = 120590336;          // X4_VB + X4_Z2B: x4_vb's mapping
const X4_Z2MIN = 1024;             // fewer receipts: Z roots them alone
// TL_XE4_ZHS (default 0): with Z2, Z builds the block's first half of hot
// receipts and Z2 the second (x4_z2hot), each into its own half of x4_vb
// (Z2's from X4_ZHB), Z2's places and bloom through its region; Z builds
// whatever Z2 did not answer in time
var x4_k6: [u8; 16] = "TL_XE4_ZHS=";
var x4_zhswant: u64;
const X4_ZHB = 50331648;           // X4_VB / 2: where Z2's hot values start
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
var x4_zvo: [u64; 65536];          // hot receipt k's value: its offset in the buffer (PR_MAXTX)
var x4_zvl: [u64; 65536];          // and length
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
    x4_zhswant = imp_env(bufaddr(x4_k6), 11, 0);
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
    x4s_start();
    x4k_start();
    if x4s_on() == 0 {
        pw_start();                  // TL_PW: the tables shared, the party helpers forked (xe_pw.tl); under TL_XE_S the state process's (x4s_main)
    }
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
const X4K_SHB = 2097152;           // the region: control page, refs, two hint arrays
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
// Workers when TL_X3_KW is unset (Dec 15 2026): 2. ab.sh's recipe at
// 9d15962f4, 8 interleaved rounds: unset (then 0) 451.0k, 1 464.0k, 2
// 466.9k tx/s, 2 ahead of 0 and of 1 in every round; the chain replayed by
// Rust. n4 (scripts/netbench/n4.sh, RATE 300000, 10 interleaved pairs at
// 838bc1810, this default against TL_X3_KW=0): 266.5k -> 268.4k tx/s
// (+0.72%, 95% +-0.21, 10/10), lost ~0; the chain replayed OK.
// TL_X3_KW=0 runs the keys on L alone.
const X4K_DEF = 2;
fn x4k_env() -> u64 {
    return imp_env(bufaddr(x4k_k), 9, X4K_DEF);
}
var x4k_nw: u64;                   // the workers forked (0: off)
var x4k_pidv: [u64; 8];            // worker w's pid (0: dead or never forked)
var x4k_seq: u64;
var x4k_n_job: u64;                // L: posts every worker answered
var x4k_n_late: u64;               // L: parts L ran itself (a worker dead)
var x4k_n_wus: u64;                // L: us waited for the workers
var x4k_why: u64;                  // L: 0 not asked (TL_X3_KW=0), 1 running, 2 the scratch already mapped, 3 a fork failed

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
fn x4k_pre() -> u64 {
    pw_pre();                        // TL_PW: the ring handles shared (xe_pw.tl)
    if x3_tsm_p != 0 || x3_mkm_p != 0 || xe_mode_env() != 4 || (x4k_env() == 0 && pw_env() == 0 && x4s_env() == 0) {
        return 0;
    }
    x3_tsm_p = nd_mmap_shared(X3_TSB);
    x3_mkm_p = nd_mmap_shared(X3_MKA);
    x4k_tsm = x3_tsm_p;
    // TL_XE_S=1: the balances and the account index too (the state
    // process reads them: x4s_*), when not mapped yet
    if x4s_env() == 1 {
        if xe_m == 0 {
            xe_m = nd_mmap_shared(XE_BYTES);
            x4s_why = x4s_why | 1;
        }
        if xi_acc == 0 {
            xi_acc = nd_mmap_shared(XI_RB);
            x4s_why = x4s_why | 2;
        }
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
    let nw = x4k_env();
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
            if h0 < h1 && h1 <= PR_MAXTX {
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

// ---- S: the state process (TL_XE_S=1, a bench prototype) ----------------------------
//
// With TL_XE_S=1 under TL_XE=4, a child S forked once at startup (x4_warm,
// after the sealer and the key workers, before r3 has started) keeps the
// node's tables (store/state.tl, forked with them, no fork skip) and owns
// r3: L detaches from r3 (store/state_r3.tl sr3_detach) and S repins it
// (sr3_repin), so r3's first root starts its workers from S. Per block L
// does not write the hot segment into its own tables: it posts the hot
// segment to S (x4s_hot: positions, the dirty balance cells, the ring
// pointer and fee flags, the refs), and S runs x3_put_bal and
// x3_put_nonce_at over its own tables with xe's arenas mapped shared (the
// balances, the account index, the per-position scratch: x4s_env), streams
// them to r3 as it writes (sr3_early), and at L's root post (x4s_post) roots
// and commits its block (st_begin_any .. st_commit_one); L takes the root
// for its header (x4s_take). L's tables never take the hot segment: L
// ships the rest of each block, every record its journal holds at its
// value then (store/state.tl st_dl_ship: the general segment, the system
// writes), with the close post (x4s_post), and S writes it over its own
// tables (st_dl_apply) before it roots. L's reads of the keys hot
// segments write come from xe's cells while L's tables lag S's (x4s_rd,
// from xe_nst.tl xn_rdh and node/state_api.tl state_sload): a balance in
// a token xe knows of an account whose cell xe holds, the fee manager's
// balance and collected_fees, the nonce manager's pointer and the ring
// slot at it; a key L wrote after the last hot post is its table's (the
// record's journal epoch, kept across undo). S gets L's fixed addresses
// and token records (made after its fork) with each hot post.
// Prototype limits (bench only): L's reads of the seen entries hot
// segments wrote see its tables (they decide only a replay or a full
// ring), as do the RPC's state reads; a cache drop after the first hot
// post needs L's tables made S's first (x4s_rollback's shipment; else it
// halts: xe's cells are the hot keys' only copy on L), or with
// TL_XE_S_LZ=1 L reading from S what its tables lag ("the lag" below). S
// undoes its last X4S_UK blocks for a fork, a view change to another
// parent or a failed build or verify ("S's undo" below); it keeps no
// history beyond them. A peer's block is rooted by S too (x4s_vroot).
const X4S_C = 3072;                // S's control words in x4k_m: 0 L's posts (sequence), 64 S's done, 128 S's pid word
const X4S_Q = 3328;                // post q's slot at X4S_Q + 64 (q % 4): 0 kind (1 hot, 2 close, 3 and 4 a rollback, 5 a fetch: TL_XE_S_LZ), 8 block number, 16 h0, 24 h, 32 cells, 40 ring pointer, 48 fee flags (bit t: x3_fu[t])
const X4S_RT = 3712;               // close q's root (32 bytes) at X4S_RT + 32 (q % 8): a close's root outlives the next close's (TL_XE_SP)
const X4S_REFS = 1048576;          // the hot post's refs (u32), by position
const X4S_DL = 1179648;            // its dirty cells (u64), X3_DLN at most
// L's other writes of a block (store/state.tl st_dl_ship: what the block
// wrote besides the hot segment, at its close), in one of two halves of a
// shared region mapped before S's fork, by close parity: S writes them
// before its root (st_dl_apply)
const X4S_GH = 134217728;          // a half
const X4S_GB = 268439552;          // the region: the two halves, then the hot post's fixed data (X4S_FX)
const X4S_FX = 268435456;          // L's xe_idx.tl fixed addresses (XF_B), token records (XT_B), xi_fm: S has none of its own (made after its fork)
var x4s_gm: u64;                   // the region (0: none)
var x4s_gcl: [u64; 2];             // L: the last close post that used each half
var x4s_ncl: u64;                  // L: closes posted
var x4s_ehot: u64;                 // L: the journal epoch of the last hot post (store/state.tl st_jep_mark)
var x4s_fmw: u64;                  // L: bit t: S wrote the fee manager's balance and collected_fees in token t
var x4s_ep0: u64;                  // L: 1 + xe's cache epoch at the first hot post (a later drop halts)
var x4s_n_rd: u64;                 // L: reads served from xe's cells
var x4s_n_rdt: u64;                // L: reads of those keys the table answered (L wrote them since)
var x4s_n_nm: u64;                 // L: the nonce manager's reads x4s_rd saw, the ring slot's key matched, its slot not held
var x4s_n_rk: u64;
var x4s_n_rh: u64;
var x4s_kb: [u8; 96];              // L: x4s_nm_keep's: 32 the ring slot's key, 64 the pointer's value
var x4s_pre: [u8; 64];             // L: a ring slot's key preimage
var x4s_n_ship: u64;               // L: us shipping its other writes
var x4s_s_gen: u64;                // S: us applying them
// TL_XE_SP: the close of a block built ahead (on its parent's provisional
// digest, node/import.tl imp_b_ppro) is held until L knows the parent's
// real digest (xe_pipe.tl xsp_propose): its EIP-2935 history slot holds the
// provisional one, set right in the shipment (x4s_fixval) before S roots it
var x4s_hq: u64;                   // L: the held close post (0: none)
var x4s_hb: u64;                   // its half, bytes
var x4s_hn: u64;
var x4s_n_fix: u64;                // L: slots set right
var x4s_k: [u8; 16] = "TL_XE_S=";
machine X4sOn {
    Off, On;
    Off -> On;
}
var x4s_st: X4sOn;                 // On: S runs (L)
var x4s_pid: u64;
var x4s_seq: u64;                  // L: the last post
var x4s_n_wus: u64;                // L: us waited for S's roots
var x4s_n_post: u64;
var x4s_s_cmt: u64;                // S: us in st_commit_one
var x4s_s_all: u64;                // S: us busy on posts
machine X4sEarly {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var x4s_early: X4sEarly;           // L: On when x3_hot posted this block's hot segment already (xe_hot_put posts nothing)
var x4s_s_app: u64;                // S: us applying hot segments
var x4s_s_nh: u64;                 // S: positions applied
var x4s_s_post: u64;               // S: us in root posts
var x4s_s_take: u64;               // S: us waiting for r3's roots
var x4s_s_nc: u64;                 // S: closes
var x4s_why: u64;                  // bits: 1 the balances, 2 the account index mapped shared by x4k_pre; 4 S forked
machine X4sSp {
    Off, On = 1;
    * -> On;
}
var x4s_sp: X4sSp;                 // L: On under TL_XE_SP (xe_pipe.tl xsp_*): L posts the next block while S works on the last
var x4s_lhot: u64;                 // L: the last hot post
var x4s_n_sync: u64;               // L: us waited in x4s_hot_sync
// TL_XE_S_LZ=1 (off by default; not under TL_XE_SP): a rollback that drops
// xe's cells ships L only the records its undo wrote back (st_s_ship_j),
// not every record S wrote since the last full shipment; L's tables then
// lag S's (x4s_lag) for the keys hot segments wrote before the drop, and
// L reads each such key from S at its first read: batched through the
// prefetch seam (xe_nst.tl xn_pf, xn_pf_flush: x3's fills of a block, its
// ring slots and seen entries), else one at a time (x4s_rd), its value
// kept in the lag's value cache, which answers it from there ("the lag"
// below).
var x4s_kz: [u8; 16] = "TL_XE_S_LZ=";
var x4s_kzm: [u8; 16] = "TL_XE_S_LZ_MIN=";
var x4s_lzmin: u64;                // TL_XE_S_LZ_MIN: a drop with fewer slot records tracked on S ships them all (no lag)
var x4s_n_lzw: u64;                // L: us of the fetches waiting for S
var x4s_s_lzus: u64;               // S: us looking the fetched keys up
var x4s_lzr: X4sRbtr;
var x4s_lzv: u64;                  // TL_XE_S_LZ
machine X4sLag {
    Off, On;
    * -> Off;
    * -> On;
}
var x4s_lag: X4sLag;               // L: On while its tables may lag S's beyond xe's cells
var x4s_lje: u64;                  // L: the lag's journal epoch (a slot record journaled at it or later is L's newer value)
var x4s_lzm: u64;                  // the fetch region (shared, mapped before S's fork): X4S_LZE bytes a key
var x4s_lzn: u64;                  // L: keys queued in it
var x4s_lpid: u64;                 // L's pid (a forked child of L never posts)
var x4s_n_lzd: u64;                // L: drops that left the lag (no full shipment)
var x4s_n_lzb: u64;                // L: fetches posted, keys fetched, single-key fetches, cache hits, us
var x4s_n_lzk: u64;
var x4s_n_lz1: u64;
var x4s_n_vh: u64;
var x4s_n_lzus: u64;
var x4s_n_lzc: [u64; 4];           // L: keys fetched by x4s_lz_cls class (1 the nonce manager, 2 the fee manager, 3 a token)
var x4s_n_full: u64;               // L: full shipments (every tracked record)
var x4s_vm: u64;                   // L: the value cache (X4S_VN cells of X4S_VC bytes), mapped with the fetch region
var x4s_vser: u64;                 // L: its serial (a cell is in the cache when its tag is it)
var x4s_vn: u64;                   // L: keys in the cache

// 1 when TL_XE_S=1 under TL_XE=4 over store/state.tl's tables (st_s_able:
// never over disk3, xe_x4s_d3_none.tl) (read at each call: the mappings it
// shares are made before S's fork).
fn x4s_env() -> u64 {
    if xe_mode_env() != 4 || st_s_able() == 0 {
        return 0;
    }
    if imp_env(bufaddr(x4s_k), 8, 0) == 1 {
        return 1;
    }
    return 0;
}

// 1 while S runs (L's hooks: xe_x3.tl xe_hot_put, node/import.tl's root
// post, xe_pipe.tl xe_seal_block's take).
@total fn x4s_on() -> u64 {
    if x4s_st == X4sOn.On {
        return 1;
    }
    return 0;
}

@pre(q < 4 && o <= 56) fn x4s_slot(q: u64, o: u64) -> u64 {
    return mem_sl(x4k_m(), X4K_SHB, X4S_Q + 64 * q + o, 8);
}

// S forked (x4_warm, after Z and the key workers): 1 when it runs.
fn x4s_start() -> u64 {
    if x4s_st == X4sOn.On || x4_sh == 0 || x4s_env() == 0 {
        return 0;
    }
    // the balances and the account index shared with S, in place (mapped
    // private before x4k_pre could: store/state.tl st_shm_copy)
    if (x4s_why & 1) == 0 && xe_m != 0 && st_shm_copy(xe_m, XE_BYTES, XE_BYTES, st_scp_name()) == 1 {
        x4s_why = x4s_why | 8;
    }
    if (x4s_why & 2) == 0 && xi_acc != 0 && st_shm_copy(xi_acc, XI_RB, XI_RB, st_scp_name()) == 1 {
        x4s_why = x4s_why | 16;
    }
    if x4s_gm == 0 {
        x4s_gm = nd_mmap_shared(X4S_GB);
    }
    if x4s_lzm == 0 && x4s_lz_env() == 1 {
        x4s_lzm = nd_mmap_shared(X4S_LZB);
        x4s_vm = nd_mmap_shared(X4S_VB);     // L's value cache (S never touches it)
    }
    x4s_lpid = xo_getpid();
    store64(mem_sl(x4k_m(), X4K_SHB, X4S_C, 8), 0);
    store64(mem_sl(x4k_m(), X4K_SHB, X4S_C + 64, 8), 0);
    x4s_seq = 0;
    // a core of its own (the fourth hot role: lib/layout.tl ly_hot), taken
    // before the key workers and the lanes fork, so their pool leaves it
    let cpu = ly_hot(3);
    let me = xo_getpid();
    flush();
    let pid = xo_fork();
    if pid == 0 {
        if cpu < 1024 {
            xo_pin(cpu);
        } else {
            ly_child();
        }
        x4s_main(me);
        xo_exit(0);
        return 0;
    }
    if sk_bad(pid) == 1 {
        return 0;
    }
    x4s_pid = pid;
    x4s_why = x4s_why | 4;
    sr3_detach();
    st_pa_detach();                  // TL_PW: the shared tables are S's now (store/state.tl)
    x4s_st = X4sOn.On;
    return 1;
}

// 1 once L has posted a hot segment to S (L's tables lag S's from there).
@total fn x4s_live() -> u64 {
    if x4s_st == X4sOn.On && x4s_n_post > 0 {
        return 1;
    }
    return 0;
}

// L: post q's slot free (S done with post q - 4), then the post written
// by the caller and published here.
fn x4s_free(q: u64) -> u64 {
    if q <= 4 {
        return 0;
    }
    return x4s_wait(q - 4);
}

fn x4s_pub(q: u64) -> u64 {
    let c = mem_sl(x4k_m(), X4K_SHB, X4S_C, 8);
    store64(c, q);
    xo_wake(c, 1);
    x4s_n_post = wadd(x4s_n_post, 1);
    return 0;
}

// L: S done with post q; its death halts L.
fn x4s_wait(q: u64) -> u64 {
    let dn = mem_sl(x4k_m(), X4K_SHB, X4S_C + 64, 8);
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        let d = load64(dn);
        if d >= q {
            return 1;
        }
        if it > 4096 {
            xo_wait(dn, d, 2000000);
            if it % 64 == 0 && xo_wait4(x4s_pid, 1, RT_CH_XE_X4) == x4s_pid {
                exit(X4_HALT);
            }
        }
        it = it + 1;
    }
    return 0;
}

// L: the hot segment h0 .. h (its dirty cells x3_dn) to S instead of L's
// tables.
fn x4s_hot(h0: u64, h: u64) -> u64 {
    if h > PR_MAXTX || h0 > h || x3_dn > X3_DLN {
        rt_fatal(98);
        return 0;
    }
    x4s_pub_held();
    let q = wadd(x4s_seq, 1);
    x4s_free(q);
    if x4s_lhot != 0 {
        // S done with the last hot post's refs, cells and fixed words (one
        // copy, below): under TL_XE_SP the next block's post, and always a
        // streamed verify's next chunk (xe_x3.tl xe_hot_put, x3s_on), which
        // followed the last at once and overwrote the dirty list S was
        // still reading (cells it then never wrote: the stream's root
        // refused, ImpErr.StateRoot, and the block verified again whole)
        x4s_wait(x4s_lhot);
    }
    let sh = x4k_m();
    let fx = mem_sl(x4s_gbm(), X4S_GB, X4S_FX, 4096);
    mem_copy(mem_sl(fx, 4096, 0, XF_B), xi_fixm(), XF_B);
    mem_copy(mem_sl(fx, 4096, 512, XT_B), xi_tokm(), XT_B);
    store64(mem_sl(fx, 4096, 1536, 8), xi_fm);
    let i = h0;
    while i < h fuel PR_MAXTX {
        xe_st32(mem_sl(sh, X4K_SHB, X4S_REFS + 4 * i, 4), xpp_ref(i));
        i = i + 1;
    }
    let n = x3_dn;
    let k = 0;
    while k < n && k < X3_DLN fuel X3_DLN {
        store64(mem_sl(sh, X4K_SHB, X4S_DL + 8 * k, 8), load64(mem_sl(x3_dlm(), X3_DLB, 8 * k, 8)));
        k = k + 1;
    }
    let fu = 0;
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        if x3_fu[t] == 1 {
            fu = fu | (1 << t);
        }
        t = t + 1;
    }
    // L's later writes have later journal epochs (x4s_rd); xe's cells
    // stay the hot keys' values from here (a cache drop would lose them)
    x4s_fmw = x4s_fmw | fu;
    x4s_ehot = st_jep_mark();
    x4s_v_clear();                   // TL_XE_S_LZ: S's values change with this post
    st_wbits_clear();
    x4s_win_build(x3_ptr1);
    if x4s_ep0 == 0 {
        x4s_ep0 = wadd(x3_ep, 1);
        st_wall_on();
    } else if x4s_ep0 != wadd(x3_ep, 1) {
        rt_fatal(98);
        return 0;
    }
    let s = q & 3;
    store64(x4s_slot(s, 0), 1);
    store64(x4s_slot(s, 8), st_number);
    store64(x4s_slot(s, 16), h0);
    store64(x4s_slot(s, 24), h);
    store64(x4s_slot(s, 32), n);
    store64(x4s_slot(s, 40), x3_ptr1);
    store64(x4s_slot(s, 48), fu);
    store64(x4s_slot(s, 56), x3_vm);   // 1: a peer's block (its records in xe_x3.tl's shared x3_vrecm)
    x4s_seq = q;
    x4s_lhot = q;
    x4s_uo = X4sUo.Open;
    x4s_pub(q);
    return 0;
}

// L (TL_XE_SP): S done with the last hot post, before the next block's
// execution writes what S reads for it (xe's arenas, the per-position
// scratch).
fn x4s_hot_sync() -> u64 {
    if x4s_lhot == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    x4s_wait(x4s_lhot);
    x4s_n_sync = wadd(x4s_n_sync, wsub(imp_now_us(), t0));
    return 0;
}

// The region of L's other writes.
@span(return, X4S_GB) fn x4s_gbm() -> u64 {
    if x4s_gm == 0 {
        exit(X4_HALT);
    }
    return x4s_gm;
}

// Half b of it.
@span(return, X4S_GH) fn x4s_gbuf(b: u64) -> u64 {
    return mem_sl(x4s_gbm(), X4S_GB, X4S_GH * (b & 1), X4S_GH);
}

// L: slot k32 of a20 answered from xe's cells into out32 (1), when it is a
// key the hot segments write and L's tables lag S's (0: the table
// answers): a balance of an account whose cell xe holds in a token it
// knows, the fee manager's balance and collected_fees in a token S wrote
// them in, the ring pointer and the ring slot at it. A key L wrote after
// the last hot post (its record's journal epoch is later: x4s_ehot) is
// the table's. Not the seen entries (a gap: their reads decide only a
// replay or a full ring, never in the bench). Under TL_XE_S_LZ's lag a key
// the cells do not answer is S's when L's table may lag it (x4s_lz_rd).
@span(a20, 20, k32, 32, out32, 32) fn x4s_rd(a20: u64, k32: u64, out32: u64) -> u64 {
    if x4s_st != X4sOn.On {
        return 0;
    }
    if x4s_ep0 != 0 && x4s_rd_c(a20, k32, out32) == 1 {
        return 1;
    }
    if x4s_lag == X4sLag.On {
        return x4s_lz_rd(a20, k32, out32);
    }
    return 0;
}

// x4s_rd's answer from xe's cells (once a hot post pinned the epoch).
@span(a20, 20, k32, 32, out32, 32) fn x4s_rd_c(a20: u64, k32: u64, out32: u64) -> u64 {
    let w0 = load64(a20);
    let nm = xe_fixa_nm();
    if w0 == load64(nm) && hd_eqs(a20, nm, 20) == 1 {
        return x4s_rd_nm(a20, k32, out32);
    }
    let fma = xi_fixa(XFA_FM) + 12;
    if w0 == load64(fma) && hd_eqs(a20, fma, 20) == 1 {
        let t2 = 0;
        while t2 < XE_NTOK fuel XE_NTOK {
            if ((x4s_fmw >> t2) & 1) == 1 && xe_eq32(xi_trec(t2) + XT_COLL, k32) == 1 {
                let cl = mem_sl(xe_misc(), 512, XM_COLL + 16 * t2, 16);
                return x4s_rd_take(a20, k32, out32, load64(cl), load64(cl + 8));
            }
            t2 = t2 + 1;
        }
        return 0;
    }
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        let tr = xi_trec(t);
        if load64(tr + XT_USED) == 1 && w0 == load64(tr + 12) && hd_eqs(a20, tr + 12, 20) == 1 {
            // the fee manager first (x3's reverse map has only the
            // accounts its fills read: xe_fee reads the fee manager's)
            let i = xi_fm;
            if i >= XI_MAX || xe_eq32(xi_rec(i) + XA_BKEY, k32) == 0 {
                i = x3_rm_find(k32);
            }
            if i >= XI_MAX || xe_eq32(xi_rec(i) + XA_BKEY, k32) == 0 {
                return 0;
            }
            if i == xi_fm {
                if ((x4s_fmw >> t) & 1) == 0 {
                    return 0;
                }
            } else {
                if i >= XE_MAXA || load64(x3_ar(i) + X3_ABE + 8 * t) != x3_ep || (load8(xe_flg(i)) & XF_WIDE) != 0 {
                    return 0;
                }
            }
            let c = xe_cell(t, i);
            return x4s_rd_take(a20, k32, out32, load64(c), load64(c + 8));
        }
        t = t + 1;
    }
    return 0;
}

// x4s_rd's answer (lo, hi) as a u128 slot, unless L wrote the key after
// the last hot post (the table's answer then).
@span(a20, 20, k32, 32, out32, 32) fn x4s_rd_take(a20: u64, k32: u64, out32: u64, lo: u64, hi: u64) -> u64 {
    if st_wbit(k32) == 1 && st_slot_jep(a20, k32, out32) > x4s_ehot {
        x4s_n_rdt = wadd(x4s_n_rdt, 1);
        return 1;
    }
    xe_put128(out32, lo, hi);
    x4s_n_rd = wadd(x4s_n_rd, 1);
    return 1;
}

// ---- the lag (TL_XE_S_LZ) -----------------------------------------------------------
//
// After a rollback that dropped xe's cells with no full shipment
// (x4s_rollback), L's tables hold S's values for every key but the ones hot
// segments wrote before the drop (S's alone: L's tables never take a hot
// segment); the records the undo wrote back came with the rollback
// (st_s_ship_j). Hot segments write only the nonce manager's slots, the fee
// manager's and the balances of the tokens xe knows (xe_x3.tl x3_put_bal,
// x3_put_nonce_at), so a slot of any other account is the table's. A slot
// of those three that L journaled at the lag's epoch (x4s_lje) or later is
// the table's too: L's own newer value (L's undo of it puts the epoch before
// back, and it reads from S again). Any other such read is S's: from the
// lag's value cache when S answered it already ("the value cache" below),
// else one fetch post (kind 5) with the keys queued (x4s_lz_q), S's values
// into the cache. Every reader of a slot on L comes through x4s_rd: xe_nst.tl
// xn_rdh (x3's fills, the ring's and the seen entries' reads, the fee
// manager's every block) and store/state.tl bk_state_sload (the general
// segment, a peer block's, pool admission and the RPC's calls on L's own
// thread); the lazy head's reads (node/state_full.tl bk_state_head_sload)
// give way to it while the lag lasts (st_lag_set). x3's prefetch seam
// (xe_nst.tl xn_pf_on, xn_pf, xn_pf_flush: a block's fills, its ring slots,
// then the seen entries of the hashes they hold) queues the keys and fetches
// them in one post. A forked child of L posts nothing (it reads its tables,
// as the RPC's forked readers did before: a prototype limit above). S roots
// every block from its own tables, so no root reads L's. The lag ends with a
// full shipment (a drop with fewer than TL_XE_S_LZ_MIN slot records tracked
// on S, or one whose undo's records did not fit the region); a later drop
// starts a new one (a new epoch: what hot segments wrote since is S's again).
const X4S_LZE = 96;                // an entry: the address at 0, the slot at 32, S's value at 64
// TL_XE_S_LZ_MIN's default: under it the full shipment (L applies ~0.72 us a
// record on n4: ~1.5 s at 2M), over it the lag, whose fetches cost L about
// 1.3 s in all on n4 at 300k tx/s, spread over the ~90 blocks until x3's
// cells hold the whole ring again (xe_x3.tl x3_ring_need), whatever S had
// tracked
const X4S_LZMIN = 2097152;
const X4S_LZN = 131072;            // entries a post
const X4S_LZB = 12582912;          // X4S_LZN * X4S_LZE

// TL_XE_S_LZ=1, read once.
fn x4s_lz_env() -> u64 {
    if x4s_lzr == X4sRbtr.Unread {
        x4s_lzv = imp_env(bufaddr(x4s_kz), 11, 0);
        x4s_lzmin = imp_env(bufaddr(x4s_kzm), 15, X4S_LZMIN);
        x4s_lzr = X4sRbtr.Read;
    }
    if x4s_lzv == 1 {
        return 1;
    }
    return 0;
}

// 1 when a drop may leave the lag: the flag, its region, and not under
// TL_XE_SP (a post publishes a held close: x4s_pub).
fn x4s_lz_ok() -> u64 {
    if x4s_lzm == 0 || x4s_lz_env() == 0 || xsp_on() == 1 || x4s_sp == X4sSp.On {
        return 0;
    }
    return 1;
}

// xe_nst.tl xn_pf_on: 1 while the lag lasts (x3 then queues its cold keys).
@total fn x4s_lz_pf() -> u64 {
    if x4s_lag == X4sLag.On {
        return 1;
    }
    return 0;
}

// The region's entry i (callers run only with the region mapped: the lag
// needs it, x4s_lz_ok, and S inherits it; else a scratch entry).
var x4s_lzfb: [u8; 96];
@span(return, X4S_LZE) fn x4s_lze(i: u64) -> u64 {
    if x4s_lzm == 0 {
        return bufaddr(x4s_lzfb);
    }
    return mem_sl(x4s_lzm, X4S_LZB, wmul(X4S_LZE, i), X4S_LZE);
}

// 1 the nonce manager, 2 the fee manager, 3 a token xe knows (the accounts
// hot segments write), else 0.
@span(a20, 20) fn x4s_lz_cls(a20: u64) -> u64 {
    let w0 = load64(a20);
    let nm = xe_fixa_nm();
    if w0 == load64(nm) && hd_eqs(a20, nm, 20) == 1 {
        return 1;
    }
    let fma = xi_fixa(XFA_FM) + 12;
    if w0 == load64(fma) && hd_eqs(a20, fma, 20) == 1 {
        return 2;
    }
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        let tr = xi_trec(t);
        if load64(tr + XT_USED) == 1 && w0 == load64(tr + 12) && hd_eqs(a20, tr + 12, 20) == 1 {
            return 3;
        }
        t = t + 1;
    }
    return 0;
}

// The value cache: S's value of each key fetched since the last hot post
// (L's, mapped with the fetch region), open addressing over X4S_VN cells:
// the address at 0, the serial at 24 (a cell is in the cache when it is
// x4s_vser), the slot at 32, the value at 64. What can change a key's value
// on S after its fetch is L's own write (journaled at the lag's epoch or
// later: the table answers it first), a hot post's or a rollback's undo,
// which empty the cache (x4s_hot, x4s_rollback: a new serial), so a read
// after a hot post sees the seen entries it wrote, which L's tables never
// held (the gap above). A new lag, or a cache half full, empties it too.
const X4S_VN = 4194304;
const X4S_VC = 96;
const X4S_VB = 402653184;          // X4S_VN * X4S_VC

@span(a20, 20, k32, 32) fn x4s_vh(a20: u64, k32: u64) -> u64 {
    return (load64(k32) ^ load64(k32 + 24) ^ wmul(load64(a20), 11400714819323198485)) & (X4S_VN - 1);
}

// Slot k32 of a20's cached value: 1 + its cell, 0 when not cached.
@span(a20, 20, k32, 32) fn x4s_v_get(a20: u64, k32: u64) -> u64 {
    if x4s_vm == 0 {
        return 0;
    }
    let i = x4s_vh(a20, k32);
    let n = 0;
    while n < 64 fuel 64 {
        let c = mem_sl(x4s_vm, X4S_VB, wmul(X4S_VC, i), X4S_VC);
        if load64(c + 24) != x4s_vser {
            return 0;
        }
        if xe_eq32(c + 32, k32) == 1 && hd_eqs(c, a20, 20) == 1 {
            return i + 1;
        }
        i = (i + 1) & (X4S_VN - 1);
        n = n + 1;
    }
    return 0;
}

// Slot k32 of a20 cached with value v32 (a full probe run leaves it out:
// the key is fetched again).
@span(a20, 20, k32, 32, v32, 32) fn x4s_v_put(a20: u64, k32: u64, v32: u64) -> u64 {
    if x4s_vm == 0 {
        return 0;
    }
    if x4s_vn >= X4S_VN / 2 {
        x4s_v_clear();
    }
    let i = x4s_vh(a20, k32);
    let n = 0;
    while n < 64 fuel 64 {
        let c = mem_sl(x4s_vm, X4S_VB, wmul(X4S_VC, i), X4S_VC);
        if load64(c + 24) != x4s_vser {
            hd_copy(c, a20, 20);
            hd_copy(c + 32, k32, 32);
            hd_copy(c + 64, v32, 32);
            store64(c + 24, x4s_vser);
            x4s_vn = wadd(x4s_vn, 1);
            return 1;
        }
        if xe_eq32(c + 32, k32) == 1 && hd_eqs(c, a20, 20) == 1 {
            hd_copy(c + 64, v32, 32);
            return 1;
        }
        i = (i + 1) & (X4S_VN - 1);
        n = n + 1;
    }
    return 0;
}

fn x4s_v_clear() -> u64 {
    x4s_vser = wadd(x4s_vser, 1);
    x4s_vn = 0;
    return 0;
}

// L, the lag on: slot k32 of a20 from S into out32 (1) when L's table may
// lag it, else 0 (the table answers).
@span(a20, 20, k32, 32, out32, 32) fn x4s_lz_rd(a20: u64, k32: u64, out32: u64) -> u64 {
    if x4s_lz_cls(a20) == 0 {
        return 0;
    }
    if st_slot_jep(a20, k32, out32) >= x4s_lje {
        return 0;
    }
    let v = x4s_v_get(a20, k32);
    if v != 0 && v <= X4S_VN && x4s_vm != 0 {
        hd_copy(out32, mem_sl(x4s_vm, X4S_VB, wadd(wmul(X4S_VC, v - 1), 64), 32), 32);
        x4s_n_vh = wadd(x4s_n_vh, 1);
        return 1;
    }
    if xo_getpid() != x4s_lpid {
        // a forked child of L (TL_PAR's workers: the committer checks each
        // read again, through here) reads its tables
        return 0;
    }
    x4s_lz_flush();                  // (keys queued and not yet fetched go first)
    x4s_lz_q(a20, k32);
    if x4s_lz_flush() != 1 {
        return 0;                    // (no fetch: never while the lag lasts, which TL_XE_SP's held close excludes)
    }
    hd_copy(out32, x4s_lze(0) + 64, 32);
    x4s_n_lz1 = wadd(x4s_n_lz1, 1);
    return 1;
}

// L (xe_nst.tl xn_pf): slot k32 of a20 queued for the next fetch when the
// lag is on, a20 is an account hot segments write, and S's value is not
// cached already.
@span(a20, 20, k32, 32) fn x4s_lz_q(a20: u64, k32: u64) -> u64 {
    if x4s_lag != X4sLag.On {
        return 0;
    }
    let c = x4s_lz_cls(a20);
    if c == 0 || x4s_v_get(a20, k32) != 0 {
        return 0;
    }
    if x4s_lzn >= X4S_LZN {
        x4s_lz_flush();
    }
    let e = x4s_lze(x4s_lzn);
    hd_copy(e, a20, 20);
    hd_copy(e + 32, k32, 32);
    x4s_lzn = wadd(x4s_lzn, 1);
    x4s_n_lzc[c & 3] = wadd(x4s_n_lzc[c & 3], 1);
    return 1;
}

// L (xe_nst.tl xn_pf_flush): the queued keys fetched from S in one post,
// each value cached. The keys fetched.
fn x4s_lz_flush() -> u64 {
    let n = x4s_lzn;
    x4s_lzn = 0;
    if n == 0 || n > X4S_LZN || x4s_lag != X4sLag.On || x4s_st != X4sOn.On || x4s_hq != 0 {
        return 0;
    }
    if xo_getpid() != x4s_lpid {
        return 0;
    }
    let t0 = imp_now_us();
    let q = wadd(x4s_seq, 1);
    x4s_free(q);
    let s = q & 3;
    store64(x4s_slot(s, 0), 5);
    store64(x4s_slot(s, 8), n);
    x4s_seq = q;
    x4s_pub(q);
    x4s_wait(q);
    x4s_n_lzw = wadd(x4s_n_lzw, wsub(imp_now_us(), t0));
    let i = 0;
    while i < n fuel X4S_LZN {
        let e = x4s_lze(i);
        x4s_v_put(e, e + 32, e + 64);
        i = i + 1;
    }
    x4s_n_lzb = wadd(x4s_n_lzb, 1);
    x4s_n_lzk = wadd(x4s_n_lzk, n);
    x4s_n_lzus = wadd(x4s_n_lzus, wsub(imp_now_us(), t0));
    return n;
}

// Hints ahead of S's lookup of entry i of n: the slots table's cell 16
// entries ahead, the record it names 8 ahead.
fn x4s_lz_pfa(i: u64, n: u64) -> u64 {
    let j = wadd(i, 16);
    if j < n && j < X4S_LZN {
        let e = x4s_lze(j);
        xn_spf(e, e + 32, 0);
    }
    let j2 = wadd(i, 8);
    if j2 < n && j2 < X4S_LZN {
        let e2 = x4s_lze(j2);
        xn_spf(e2, e2 + 32, 1);
    }
    return 0;
}

// S: fetch post s (kind 5): each key's value in S's tables now into the
// region (zero for a slot with no record).
fn x4s_s_lz(s: u64) -> u64 {
    let n = load64(x4s_slot(s, 8));
    if n > X4S_LZN || x4s_lzm == 0 {
        return 0;                    // (L posts at most X4S_LZN, and only with the region)
    }
    let t0 = imp_now_us();
    let i = 0;
    while i < n fuel X4S_LZN {
        x4s_lz_pfa(i, n);
        let e = x4s_lze(i);
        st_slot_jep(e, e + 32, e + 64);
        i = i + 1;
    }
    x4s_s_lzus = wadd(x4s_s_lzus, wsub(imp_now_us(), t0));
    return 0;
}

// L: "XSZ lazy-drops full-shipments fetch-posts keys single-key-reads
// cache-hits us us-waiting-for-S keys-nm:fm:token" (cumulative).
fn x4s_lz_line() -> u64 {
    put('X'); put('S'); put('Z'); put(' ');
    put_num(x4s_n_lzd); put(' ');
    put_num(x4s_n_full); put(' ');
    put_num(x4s_n_lzb); put(' ');
    put_num(x4s_n_lzk); put(' ');
    put_num(x4s_n_lz1); put(' ');
    put_num(x4s_n_vh); put(' ');
    put_num(x4s_n_lzus); put(' ');
    put_num(x4s_n_lzw); put(' ');
    put_num(x4s_n_lzc[1]); put(':');
    put_num(x4s_n_lzc[2]); put(':');
    put_num(x4s_n_lzc[3]); put(10);
    flush();
    return 0;
}

// The nonce manager's slots the general segment reads while L's tables
// lag S's: from the kernel's pointer after a hot post (x3_ptr1), X4S_WN
// ring slots and the seen entries of the hashes they hold (the ones a
// general transaction there evicts), their keys in a table (x4s_win_build
// at the post, x4s_win_find); exec reads the pointer from its own cache
// after the first, so a slot's key, not the pointer, names it.
const X4S_WN = 1024;
const X4S_WT = 4096;               // the table's cells: 1 + the key's index (a ring slot's, + X4S_WN its seen entry's), 0 empty
var x4s_wp0: u64;                  // the window's first position
var x4s_wpre: [u8; 65536];         // X4S_WN preimages
var x4s_wrk: [u8; 32768];          // the ring slots' keys
var x4s_wsk: [u8; 32768];          // the seen entries' keys
var x4s_wtab: [u64; 4096];
var x4s_wfl: [u64; 1024];          // window slot i: 1 + the serial of the build that made its seen entry's key (x4s_wser)
var x4s_wser: u64;

@span(k32, 32) fn x4s_win_put(k32: u64, v: u64) -> u64 {
    let i = load64(k32) & (X4S_WT - 1);
    let n = 0;
    while n < X4S_WT fuel X4S_WT {
        if x4s_wtab[i] == 0 {
            x4s_wtab[i] = v;
            return 1;
        }
        i = (i + 1) & (X4S_WT - 1);
        n = n + 1;
    }
    return 0;
}

// 1 + the window key's index for k32, 0 when it is none of them.
@span(k32, 32) fn x4s_win_find(k32: u64) -> u64 {
    let i = load64(k32) & (X4S_WT - 1);
    let n = 0;
    while n < X4S_WT fuel X4S_WT {
        let v = x4s_wtab[i];
        if v == 0 {
            return 0;
        }
        let ix = v - 1;
        if ix < X4S_WN {
            if xe_eq32(mem_sl(bufaddr(x4s_wrk), 32768, 32 * ix, 32), k32) == 1 {
                return v;
            }
        } else if ix < 2 * X4S_WN {
            if xe_eq32(mem_sl(bufaddr(x4s_wsk), 32768, 32 * (ix - X4S_WN), 32), k32) == 1 {
                return v;
            }
        }
        i = (i + 1) & (X4S_WT - 1);
        n = n + 1;
    }
    return 0;
}

fn x4s_win_build(p0: u64) -> u64 {
    x4s_wser = wadd(x4s_wser, 1);
    let t = 0;
    while t < X4S_WT fuel X4S_WT {
        x4s_wtab[t] = 0;
        t = t + 1;
    }
    if p0 >= XE_RN {
        return 0;
    }
    x4s_wp0 = p0;
    let pre = bufaddr(x4s_wpre);
    let kb = 0;
    let i = 0;
    let p = p0;
    while i < X4S_WN fuel X4S_WN {
        let q = mem_sl(pre, 65536, 64 * i, 64);
        hd_u64_32(q, p);
        hd_u64_32(q + 32, HD_RING);
        xe_kput(kb, q, 64, mem_sl(bufaddr(x4s_wrk), 32768, 32 * i, 32));
        kb = kb + 1;
        if kb >= XE_KB {
            xe_kmany(XE_KB);
            kb = 0;
        }
        p = wadd(p, 1);
        if p >= XE_RN {
            p = 0;
        }
        i = i + 1;
    }
    xe_kmany(kb);
    i = 0;
    while i < X4S_WN fuel X4S_WN {
        x4s_win_put(mem_sl(bufaddr(x4s_wrk), 32768, 32 * i, 32), i + 1);
        i = i + 1;
    }
    kb = 0;
    i = 0;
    p = p0;
    let ns = 0;
    while i < X4S_WN fuel X4S_WN {
        let rs = xe_ring(p);
        if load64(x3_rsl(p)) == x3_ep && std_bytes_is_zero32(rs) == 0 {
            let q2 = mem_sl(pre, 65536, 64 * i, 64);
            hd_copy(q2, rs, 32);
            hd_u64_32(q2 + 32, HD_SEEN);
            xe_kput(kb, q2, 64, mem_sl(bufaddr(x4s_wsk), 32768, 32 * i, 32));
            kb = kb + 1;
            if kb >= XE_KB {
                xe_kmany(XE_KB);
                kb = 0;
            }
            x4s_wfl[i] = x4s_wser;
        }
        p = wadd(p, 1);
        if p >= XE_RN {
            p = 0;
        }
        i = i + 1;
    }
    xe_kmany(kb);
    i = 0;
    while i < X4S_WN fuel X4S_WN {
        if x4s_wfl[i] == x4s_wser {
            x4s_win_put(mem_sl(bufaddr(x4s_wsk), 32768, 32 * i, 32), X4S_WN + i + 1);
        }
        i = i + 1;
    }
    return 0;
}

// The nonce manager's: the ring pointer, the ring slot at it. The pointer
// and its slot's key are kept (x4s_kb) until the journal, xe's pointer or
// the last hot post move: most of the nonce manager's reads are seen
// entries, which match neither key.
var x4s_c_jn: u64;                 // st_jn, xe's pointer, x4s_ehot when kept (x4s_ehot is 1 or more: 0 none kept)
var x4s_c_xp: u64;
var x4s_c_eh: u64;
var x4s_c_p: u64;                  // the pointer (the ring slot's key at x4s_kb + 32 is its, when under XE_RN)
machine X4sPt {
    Xe, Table;
    * -> Xe;
    * -> Table;
}
var x4s_c_pt: X4sPt;               // Table: L wrote the pointer after the last hot post (its value at x4s_kb + 64)
fn x4s_nm_keep(a20: u64) -> u64 {
    // (whether L wrote the pointer since the last hot post changes only
    // with the journal's length; once it did, its value is read each time)
    let xp = load64(xe_misc() + XM_PTR);
    let kb = bufaddr(x4s_kb);
    let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
    if x4s_c_eh == x4s_ehot && x4s_c_jn == st_dl_jn() && x4s_c_xp == xp {
        if x4s_c_pt == X4sPt.Xe {
            return 0;
        }
        st_slot_jep(a20, kp, mem_sl(kb, 96, 64, 32));
        if bswap(load64(mem_sl(kb, 96, 88, 8))) == x4s_c_p {
            return 0;
        }
    }
    let p = xp;
    x4s_c_pt = X4sPt.Xe;
    if st_slot_jep(a20, kp, mem_sl(kb, 96, 64, 32)) > x4s_ehot {
        x4s_c_pt = X4sPt.Table;
        p = bswap(load64(mem_sl(kb, 96, 88, 8)));
    }
    x4s_c_p = p;
    x4s_c_jn = st_dl_jn();
    x4s_c_xp = xp;
    x4s_c_eh = x4s_ehot;
    return 0;
}

@span(a20, 20, k32, 32, out32, 32) fn x4s_rd_nm(a20: u64, k32: u64, out32: u64) -> u64 {
    x4s_n_nm = wadd(x4s_n_nm, 1);
    x4s_nm_keep(a20);
    let kb = bufaddr(x4s_kb);
    let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
    if xe_eq32(kp, k32) == 1 {
        if x4s_c_pt == X4sPt.Table {
            hd_copy(out32, mem_sl(kb, 96, 64, 32), 32);
            x4s_n_rdt = wadd(x4s_n_rdt, 1);
        } else {
            hd_u64_32(out32, x4s_c_p);
            x4s_n_rd = wadd(x4s_n_rd, 1);
        }
        return 1;
    }
    // the seen entry of the hash the handler mapped last (its own replay
    // check, an eviction's): a hash with a cell in xe's seen table (every
    // hash a hot segment inserted has one while it is live) answers its
    // expiry from there, unless L wrote the entry since the last hot post;
    // without a cell the table answers (a hash no hot segment made live:
    // L's table holds it, or an expired value that reads the same)
    if xe_eq32(k32, bufaddr(hd_slk)) == 1 {
        let mm0 = xe_mm();
        let c0 = xe_seen_find(mm0, bufaddr(hd_slh));
        if c0 != 0 && c0 <= XE_SCAP {
            if st_wbit(k32) == 1 && st_slot_jep(a20, k32, out32) > x4s_ehot {
                x4s_n_rdt = wadd(x4s_n_rdt, 1);
                return 1;
            }
            hd_u64_32(out32, xe_seen_exp(mm0, c0 - 1));
            x4s_n_rd = wadd(x4s_n_rd, 1);
            x4s_n_sn = wadd(x4s_n_sn, 1);
            return 1;
        }
    }
    // a ring slot of the window or the seen entry of the hash it holds
    let v = x4s_win_find(k32);
    if v == 0 {
        return 0;
    }
    x4s_n_rk = wadd(x4s_n_rk, 1);
    let ix = v - 1;
    let w = ix % X4S_WN;
    let p = wadd(x4s_wp0, w);
    if p >= XE_RN {
        p = p - XE_RN;
    }
    if p >= XE_RN || load64(x3_rsl(p)) != x3_ep {
        x4s_n_rh = wadd(x4s_n_rh, 1);
        return 0;
    }
    if st_wbit(k32) == 1 && st_slot_jep(a20, k32, out32) > x4s_ehot {
        x4s_n_rdt = wadd(x4s_n_rdt, 1);
        return 1;
    }
    let rs = xe_ring(p);
    if ix < X4S_WN {
        hd_copy(out32, rs, 32);
    } else {
        // seen[h] of the hash h the slot holds: exp[pos] of h's cell (the
        // arenas are exact under TL_XE=4: no cell, no live entry)
        let mm = xe_mm();
        let c = xe_seen_find(mm, rs);
        let e = 0;
        if c != 0 && c <= XE_SCAP {
            e = xe_seen_exp(mm, c - 1);
        }
        hd_u64_32(out32, e);
    }
    x4s_n_rd = wadd(x4s_n_rd, 1);
    return 1;
}

// L: the block's close to S (its root and commit there), with the block's
// other writes (every record L still has marked: store/state.tl
// st_dl_ship) in a half of the region S is done with: the ticket.
fn x4s_post() -> u64 {
    x4s_pub_held();
    let q = wadd(x4s_seq, 1);
    let t0 = imp_now_us();
    let b = x4s_ncl & 1;
    if x4s_gcl[b] != 0 {
        x4s_wait(x4s_gcl[b]);
    }
    let gn = st_dl_ship(x4s_gbuf(b), X4S_GH);
    if gn == 0 {
        rt_fatal(98);
        return 0;
    }
    st_dl_drop();                    // L roots nothing: its marks dropped
    x4s_free(q);
    let s = q & 3;
    store64(x4s_slot(s, 0), 2);
    store64(x4s_slot(s, 8), st_number);
    store64(x4s_slot(s, 16), b);
    store64(x4s_slot(s, 24), gn);
    x4s_gcl[b] = q;
    x4s_ncl = wadd(x4s_ncl, 1);
    if x4s_n_lzd > 0 && x4s_ncl % 64 == 0 {
        x4s_lz_line();
    }
    x4s_upush();
    x4s_seq = q;
    x4s_n_ship = wadd(x4s_n_ship, wsub(imp_now_us(), t0));
    if x4s_sp == X4sSp.On && imp_b_ppro == ImpPpro.On {
        x4s_hq = q;
        x4s_hb = b;
        x4s_hn = gn;
        return q;
    }
    x4s_pub(q);
    return q;
}

// L, at a build round's root step (node/import.tl): 1 when struck
// transactions (struck) run the block again (xe_pipe.tl xe_exec_run's next
// round, x4s_rmore): the round's close stays off S, whose open block keeps
// the hot segment the kernel ran once for every round (x3_hot), and L's
// marks drop as a close's would (the next round marks what it writes; a
// record this round wrote holds the parent's value again on L and on S).
// Posting it instead had S close the round and the next round's begin roll
// it back, hot segment and all, with xe's cells put back to the parent
// (x4s_restore) and x3_dn spent: the final close then lacked the hot
// writes, a state root the peers refused (ImpErr.StateRoot).
machine X4sRmore {
    Last, More;
    * -> Last;
    * -> More;
}
var x4s_rmore: X4sRmore;           // L: More while another build round may follow (xe_pipe.tl)
var x4s_n_hold: u64;               // L: round closes held off S
fn x4s_hold(struck: u64) -> u64 {
    if x4s_st != X4sOn.On || x4s_rmore == X4sRmore.Last || struck == 0 {
        return 0;
    }
    st_dl_drop();
    x4s_n_hold = wadd(x4s_n_hold, 1);
    return 1;
}

// L, before a build's next round (xe_pipe.tl xe_exec_run): a hot post the
// last round's import left open (its close held, x4s_hold) is this block's,
// so the next round's begin keeps it (x4s_at's dangling post is an earlier
// attempt's) and its import posts it no second time (xe_x3.tl xe_hot_put).
fn x4s_round() -> u64 {
    if x4s_st == X4sOn.On && x4s_uo == X4sUo.Open {
        x4s_early = X4sEarly.On;
    }
    return 0;
}

// L (TL_XE_SP): the held close's shipment with old32, its parent's
// provisional digest, set to new32, the real one.
@span(old32, 32, new32, 32) fn x4s_fixval(old32: u64, new32: u64) -> u64 {
    let hn = x4s_hn;
    if x4s_hq == 0 || hn > X4S_GH {
        return 0;
    }
    let k = st_dl_fixval(mem_sl(x4s_gbuf(x4s_hb), X4S_GH, 0, hn), hn, old32, new32);
    x4s_n_fix = wadd(x4s_n_fix, k);
    return k;
}

// L: the held close published (S roots it now).
fn x4s_pub_held() -> u64 {
    if x4s_hq == 0 {
        return 0;
    }
    let q = x4s_hq;
    x4s_hq = 0;
    x4s_pub(q);
    return 0;
}

// L (TL_XE_SP): BLOCKHASH(n) the node's ring missed (exec/node_adapter.tl
// na_bh_get): xe_pipe.tl xsp_bh's answer for the block built ahead, else 0.
@span(out32, 32) fn x4s_bh(n: u64, out32: u64) -> u64 {
    if x4s_sp != X4sSp.On {
        return 0;
    }
    return xsp_bh(n, out32);
}

// L: a peer's block (an import that is not a build) rooted by S: its close
// posted (L's other writes shipped), its root taken into out32: 1; 0 while
// S does not run.
@span(out32, 32) fn x4s_vroot(out32: u64) -> u64 {
    if x4s_st != X4sOn.On {
        return 0;
    }
    let t = x4s_post();
    // its digest is known now (the import's): no seal needed to name it
    let e = (x4s_ut + X4S_UK - 1) & (X4S_UK - 1);
    if x4s_uh > 0 {
        mem_copy(x4s_udg(e), bufaddr(imp_hash), 32);
        x4s_uc[e] = 0;
    }
    x4s_take(t, out32);
    return 1;
}

// L: ticket t's root into out.
@span(out, 32) fn x4s_take(t: u64, out: u64) -> u64 {
    let t0 = imp_now_us();
    x4s_wait(t);
    mem_copy(out, mem_sl(x4k_m(), X4K_SHB, X4S_RT + 32 * (t & 7), 32), 32);
    x4s_n_wus = wadd(x4s_n_wus, wsub(imp_now_us(), t0));
    return 0;
}


// ---- S's undo (TL_XE_S): forks, view changes, failed builds ------------------------
//
// S keeps the journal of each block it closes (store/state.tl st_s_keep:
// every record as it was before the block) for its last X4S_UK blocks, with
// the root it gave for each. L keeps the same list (x4s_u*): per close, the
// block's number and, once the block is sealed, the digest it was sealed
// under (node/state_full.tl's seal log: the seal that follows the close,
// ovl_seal_at), and the digest under the oldest (x4s_ub). Before L uses
// xe's cache or opens a block (x4s_at: x3_hot, xe_vfy_begin, the import's
// begin), it compares the block its tables are at (ovl_pos, the parent)
// with S's newest: when they differ (a proposal or a peer's block on
// another parent, a view change to another parent, a build or a verify that
// failed after S applied it), or a hot post was left without its close (a
// build that failed after its kernel ran), L posts a rollback (kind 3):
// S undoes its open block and the kept blocks above the parent
// (st_s_undo), checks its root against the one it kept for the parent
// (exit when they differ), and ships back every record it wrote or wrote
// back since the last rollback (st_s_ship, kind 4 for the rest when they
// fill the region; under TL_XE_S_LZ only the records the undo wrote back,
// st_s_ship_j, when they fit: then L's tables lag S's, "the lag" above).
// L writes them over its own tables (st_dl_apply), so its tables are S's: xe's cells, which held what L's tables lacked, are
// dropped (x3_drop: refilled from the tables at the next use), x4s_rd is off
// until the next hot post pins the new cache epoch, and L's list drops the
// undone blocks. The parent not in the list (deeper than X4S_UK, a block
// never posted) halts with a line. TL_XE_S_RBT=<n> (a test): every n-th
// close the next block's x4s_at undoes the newest block and S redoes it
// (st_s_save: its records at their values, written over the tables again
// after the undo; both roots checked), then the same shipment and drop.
const X4S_UK = 16;                 // store/state.tl ST_SJ_K
const X4S_NONE = 18446744073709551615;
const X4S_SL = 64;                 // node/state_full.tl SF_SL
var x4s_ud: [u8; 512];             // L: entry e's digest at 32 e (x4s_uc[e] 0: known)
var x4s_un: [u64; 16];             // its block number
var x4s_uc: [u64; 16];             // 1 + the seal count at its close (state_full ovl_nseal) until its digest is known
@capacity(X4S_UK, drop) var x4s_uh: u64;   // entries (S keeps as many journals)
var x4s_ut: u64;                   // the next entry's index
var x4s_ub: [u8; 32];              // the digest under the oldest entry (S's tables before it)
machine X4sUbk {
    Unknown, Known;
    * -> Unknown;
    * -> Known;
}
var x4s_ubk: X4sUbk;               // Known when x4s_ub is
machine X4sUo {
    Closed, Open;
    * -> Closed;
    * -> Open;
}
var x4s_uo: X4sUo;                 // Open: a hot post since the last close (S's block open)
var x4s_pd: [u8; 32];              // x4s_at: the position's digest
var x4s_ukd: [u64; 16];            // entry e's block: 1 L's own build, 2 a peer's
var x4s_atc: u64;                  // the last x4s_at's caller (0 the import's begin, 1 x3_hot, 2 xe_vfy_begin, 3 xe_sv_begin, 4 x4s_predrop)
var x4s_rsn: u64;                  // the pending rollback's reason (XSR)
var x4s_n_rb: u64;                 // L: rollbacks, blocks undone, records shipped back, us
var x4s_n_rbk: u64;
var x4s_n_rbr: u64;
var x4s_n_rbus: u64;
var x4s_n_sn: u64;                 // L: seen entries answered from xe's seen table (x4s_rd_nm)
var x4s_rbt: u64;                  // TL_XE_S_RBT
machine X4sRbtr {
    Unread, Read;
    Unread -> Read;
}
var x4s_rbtr: X4sRbtr;
var x4s_rbl: u64;                  // the close count at the last redo test
var x4s_kr: [u8; 16] = "TL_XE_S_RBT=";
var x4s_krs: [u8; 16] = "TL_XE_S_RST=";
var x4s_rstr: X4sRbtr;
var x4s_rstv: u64;
var x4s_m4: [u8; 80] = "xe: TL_XE_S: the block's parent is not among the state process's: halt     ";
var x4s_m5: [u8; 80] = "xe: TL_XE_S: the state process could not undo (root or depth): halt        ";
// S: each kept journal's root and block number (store/state.tl's index),
// the root under the oldest (x4s_s_r0k 1: known), the redo's records
var x4s_s_rt: [u8; 512];
var x4s_s_num: [u64; 16];
var x4s_s_r0: [u8; 32];
machine X4sR0k {
    Unknown, Known;
    * -> Known;
}
var x4s_s_r0k: X4sR0k;
var x4s_s_rb: [u8; 32];
var x4s_s_rr: [u8; 32];

// L: entry e's digest.
@span(return, 32) fn x4s_udg(e: u64) -> u64 {
    return mem_sl(bufaddr(x4s_ud), 512, 32 * (e & (X4S_UK - 1)), 32);
}

// L: the digests of the entries whose seal happened: an entry's block is
// the first block of its number sealed after its close (the seal log,
// node/state_full.tl ovl_seal_at); a block whose seal is not in the log any
// more stays unknown (it matches no position).
fn x4s_uresolve() -> u64 {
    let ns = ovl_nseal();
    let i = 0;
    while i < x4s_uh && i < X4S_UK fuel X4S_UK {
        let e = (x4s_ut + X4S_UK - 1 - i) & (X4S_UK - 1);
        let uc = x4s_uc[e];
        if uc != 0 {
            let c = uc - 1;
            if wadd(c, X4S_SL) < ns {
                c = wsub(ns, X4S_SL);
            }
            let n = 0;
            while c < ns && n < X4S_SL fuel X4S_SL {
                if ovl_seal_at(c, x4s_udg(e)) == x4s_un[e] {
                    x4s_uc[e] = 0;
                    break;
                }
                c = c + 1;
                n = n + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// L, at a close: the block's entry (S keeps its journal), the oldest
// dropped when X4S_UK are kept.
fn x4s_upush() -> u64 {
    let e = x4s_ut & (X4S_UK - 1);
    if x4s_uh == 0 && x4s_ubk == X4sUbk.Unknown {
        if ovl_pos(bufaddr(x4s_ub)) == 1 {
            x4s_ubk = X4sUbk.Known;
        }
    }
    if x4s_uh >= X4S_UK {
        x4s_uresolve();
        x4s_ubk = X4sUbk.Unknown;
        if x4s_uc[e] == 0 {
            mem_copy(bufaddr(x4s_ub), x4s_udg(e), 32);
            x4s_ubk = X4sUbk.Known;
        }
    }
    x4s_un[e] = st_number;
    x4s_uc[e] = wadd(ovl_nseal(), 1);
    x4s_ukd[e] = 2;
    if imp_build == 1 {
        x4s_ukd[e] = 1;
    }
    x4s_ut = (e + 1) & (X4S_UK - 1);
    if x4s_uh < X4S_UK {
        x4s_uh = x4s_uh + 1;
    }
    x4s_uo = X4sUo.Closed;
    return 0;
}

// L: "XSD" lines before a halt: the position's digest (its first word),
// then each entry, newest first: its block number, 1 + its close's seal
// count (0: digest known) and its digest's first word; the seal count.
@span(d, 32) fn x4s_dump(d: u64) -> u64 {
    put('X'); put('S'); put('D'); put(' ');
    put_num(bswap(load64(d))); put(' ');
    put_num(ovl_nseal()); put(' ');
    put_num(st_number); put(10);
    let i = 0;
    while i < x4s_uh && i < X4S_UK fuel X4S_UK {
        let e = (x4s_ut + X4S_UK - 1 - i) & (X4S_UK - 1);
        put('X'); put('S'); put('D'); put(' ');
        put_num(x4s_un[e]); put(' ');
        put_num(x4s_uc[e]); put(' ');
        put_num(bswap(load64(x4s_udg(e)))); put(10);
        i = i + 1;
    }
    let c = wsub(ovl_nseal(), 8);
    if c > ovl_nseal() {
        c = 0;
    }
    let n = 0;
    while c < ovl_nseal() && n < 8 fuel 8 {
        let num = ovl_seal_at(c, bufaddr(x4s_s_rb));
        put('X'); put('S'); put('L'); put(' ');
        put_num(c); put(' ');
        put_num(num); put(' ');
        put_num(bswap(load64(bufaddr(x4s_s_rb)))); put(10);
        c = c + 1;
        n = n + 1;
    }
    flush();
    return 0;
}

// L (TL_XE_SP xsp_fix): a block sealed under old32 filed under new32.
@span(old32, 32, new32, 32) fn x4s_rekey(old32: u64, new32: u64) -> u64 {
    let i = 0;
    while i < X4S_UK fuel X4S_UK {
        if x4s_uc[i] == 0 && mem_eq(x4s_udg(i), old32, 32) == 1 {
            mem_copy(x4s_udg(i), new32, 32);
        }
        i = i + 1;
    }
    if x4s_ubk == X4sUbk.Known && mem_eq(bufaddr(x4s_ub), old32, 32) == 1 {
        mem_copy(bufaddr(x4s_ub), new32, 32);
    }
    return 0;
}

// L: a halt with line m (80 bytes).
@span(m, 80) fn x4s_halt(m: u64) -> ! {
    xpp_th_say(m, 80);
    put(10);
    flush();
    rt_fatal(98);
}

// L, before xe's cache is used for a block (fresh 1: x3_hot, xe_vfy_begin)
// or a block opens on L's tables (fresh 0: the import's begin): S's tables
// brought to the block L's tables are at, when they are not.
fn x4s_at(code: u64) -> u64 {
    if x4s_st != X4sOn.On || x4s_n_post == 0 || st_in_block == StBlock.Open {
        return 0;                    // (a block open on L, a stack's: S's newest is it)
    }
    x4s_atc = code;
    let fresh = 0;
    if code != 0 {
        fresh = 1;
    }
    let dang = 0;
    if x4s_uo == X4sUo.Open && (fresh == 1 || x4s_early == X4sEarly.Off) {
        dang = 1;                    // a hot post of an earlier attempt, never closed
    }
    let d = bufaddr(x4s_pd);
    if x4s_uh == 0 && x4s_ubk == X4sUbk.Unknown {
        if dang == 1 {
            x4s_rsn = 1;
            x4s_rollback(0, 0, 1);
        }
        return 0;
    }
    if ovl_pos(d) == 0 {
        return 0;
    }
    x4s_uresolve();
    let k = X4S_NONE;
    let i = 0;
    while i < x4s_uh && i < X4S_UK fuel X4S_UK {
        let e = (x4s_ut + X4S_UK - 1 - i) & (X4S_UK - 1);
        if x4s_uc[e] == 0 && mem_eq(x4s_udg(e), d, 32) == 1 {
            k = i;
            break;
        }
        i = i + 1;
    }
    if k == X4S_NONE && x4s_ubk == X4sUbk.Known && mem_eq(bufaddr(x4s_ub), d, 32) == 1 {
        k = x4s_uh;
    }
    if k == X4S_NONE {
        x4s_dump(d);
        x4s_halt(bufaddr(x4s_m4));
        return 0;
    }
    if k == 0 && dang == 0 {
        if fresh == 1 && x4s_ep0 != 0 && (x3_valid == 0 || mem_eq(bufaddr(x3_tag), d, 32) == 0) {
            // xe's cache would drop (it reflects no block here): L's tables
            // made S's first, the drop then
            x4s_rsn = 2;
            x4s_rollback(0, 0, 1);
            return 0;
        }
        if x4s_rbtr == X4sRbtr.Unread {
            x4s_rbt = imp_env(bufaddr(x4s_kr), 12, 0);
            x4s_rbtr = X4sRbtr.Read;
        }
        if fresh == 1 && x4s_hq == 0 && x4s_uo == X4sUo.Closed && x4s_rbt != 0 && x4s_uh > 0 && x4s_ncl != x4s_rbl && x4s_ncl % x4s_rbt == 0 {
            x4s_rbl = x4s_ncl;
            x4s_rsn = 4;
            x4s_rollback(1, 1, 0);
        }
        return 0;
    }
    x4s_rsn = 3;
    if k == 0 {
        x4s_rsn = 1;
    }
    x4s_rollback(k, 0, 0);
    return 0;
}


// L, after a rollback whose shipment holds just the records the undo wrote
// back (n bytes at g, st_dl_ship's format, already written over L's tables):
// xe's cells put right from them, so the cache stays (no drop). A balance
// cell of a record in it is no longer held (refilled from L's table, which
// holds the record now), nor is the user_tokens entry of one in it; an
// account whose record or receive policy is in it has its facts read again
// with its other balance cells kept (xe_x3.tl x3_acc_again); the fee manager's balance
// and collected fees, which only xe holds, get the record's value; the ring
// pointer goes back to the record's, and each ring slot from there to xe's
// pointer gets its hash back (its record, found through its key,
// keccak256(u(pos) . u(2))), with its expiry (its hash's seen record, else
// 0) and its seen cell, the hash the slot held dropping its own. 1 when
// done, 0 when the shipment cannot say (a slot's record not in it, a value
// past 128 bits, too many records for the map): the caller drops the cache.
const X4S_RM = 1048576;            // the map's cells: 1 + a shipped slot's index
var x4s_rmap: [u64; 1048576];
var x4s_rpre: [u8; 16384];         // XE_KB preimages (64 bytes)
var x4s_rkey: [u8; 8192];          // XE_KB keys
var x4s_rv: [u8; 32];
var x4s_n_rst: u64;                // rollbacks put right without a drop

@span(k32, 32) fn x4s_rm_put(k32: u64, v: u64) -> u64 {
    let i = load64(k32) & (X4S_RM - 1);
    let n = 0;
    while n < X4S_RM fuel X4S_RM {
        if x4s_rmap[i] == 0 {
            x4s_rmap[i] = v;
            return 1;
        }
        i = (i + 1) & (X4S_RM - 1);
        n = n + 1;
    }
    return 0;
}

// The shipped slot (of n bytes at g, its slots from so) whose key is k32:
// its value's address, 0 when none.
@span(g, n, k32, 32) fn x4s_rm_get(g: u64, n: u64, so: u64, k32: u64) -> u64 {
    let i = load64(k32) & (X4S_RM - 1);
    let c = 0;
    while c < X4S_RM fuel X4S_RM {
        let v = x4s_rmap[i];
        if v == 0 {
            return 0;
        }
        let o = wadd(so, wmul(v - 1, ST_DLS));
        if wadd(o, ST_DLS) <= n {
            let p = mem_sl(g, n, o, ST_DLS);
            if xe_eq32(p + 24, k32) == 1 {
                return p + 56;
            }
        }
        i = (i + 1) & (X4S_RM - 1);
        c = c + 1;
    }
    return 0;
}

// The u128 in the 32 bytes at v32 into x4s_rv's words 0 (lo) and 1 (hi): 1,
// 0 when it does not fit.
@span(v32, 32) fn x4s_get128(v32: u64) -> u64 {
    if load64(v32) != 0 || load64(v32 + 8) != 0 {
        return 0;
    }
    store64(bufaddr(x4s_rv), bswap(load64(v32 + 24)));
    store64(bufaddr(x4s_rv) + 8, bswap(load64(v32 + 16)));
    return 1;
}

@span(g, n) fn x4s_restore(g: u64, n: u64) -> u64 {
    if n < 16 {
        return 0;
    }
    let an = load64(g);
    let dn = load64(g + 8);
    if an > ST_D_CAP || dn > X4S_RM / 2 || wadd(wadd(16, wmul(an, ST_DLA)), wmul(dn, ST_DLS)) > n {
        return 0;
    }
    let so = wadd(16, wmul(an, ST_DLA));
    // the accounts: their facts read again, their balance cells kept
    // (x3_acc's refill would drop them all, and L's tables lag S's for the
    // balances earlier hot segments wrote: xe_x3.tl x3_acc_again)
    let j = 0;
    while j < an fuel ST_D_CAP {
        let pa = mem_sl(g, n, wadd(16, wmul(j, ST_DLA)), ST_DLA);
        let ia = x3_find(pa);
        if ia < XI_MAX && x3_acc_again(ia) == 0 {
            return 0;
        }
        j = j + 1;
    }
    let q = 0;
    while q < X4S_RM fuel X4S_RM {
        x4s_rmap[q] = 0;
        q = q + 1;
    }
    let nm = xe_fixa_nm();
    let fma = xi_fixa(XFA_FM) + 12;
    let reg = xi_fixa(XFA_REG) + 12;
    let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
    let mi = xe_misc();
    let np = X4S_NONE;
    let d = 0;
    while d < dn fuel X4S_RM {
        let p = mem_sl(g, n, wadd(so, wmul(d, ST_DLS)), ST_DLS);
        let k32 = p + 24;
        let v32 = p + 56;
        if hd_eqs(p, nm, 20) == 1 {
            if xe_eq32(k32, kp) == 1 {
                if x4s_get128(v32) == 0 || load64(bufaddr(x4s_rv) + 8) != 0 {
                    return 0;
                }
                np = load64(bufaddr(x4s_rv));
            } else if x4s_rm_put(k32, d + 1) == 0 {
                return 0;
            }
        } else if hd_eqs(p, fma, 20) == 1 {
            let t2 = 0;
            while t2 < XE_NTOK fuel XE_NTOK {
                let tr2 = xi_trec(t2);
                if load64(tr2 + XT_USED) == 1 && xe_eq32(tr2 + XT_COLL, k32) == 1 {
                    if x4s_get128(v32) == 0 {
                        return 0;
                    }
                    let cl = mem_sl(mi, 512, XM_COLL + 16 * t2, 16);
                    store64(cl, load64(bufaddr(x4s_rv)));
                    store64(cl + 8, load64(bufaddr(x4s_rv) + 8));
                }
                t2 = t2 + 1;
            }
            let iu = x3_rm_find(k32);
            if iu < XI_MAX && xe_eq32(xi_rec(iu) + XA_UKEY, k32) == 1 {
                store64(x3_ar(iu) + X3_AUE, 0);
            }
        } else if hd_eqs(p, reg, 20) == 1 {
            let ip = x3_rm_find(k32);
            if ip < XI_MAX && xe_eq32(xi_rec(ip) + XA_PKEY, k32) == 1 && x3_acc_again(ip) == 0 {
                return 0;
            }
        } else {
            let t = 0;
            while t < XE_NTOK fuel XE_NTOK {
                let tr = xi_trec(t);
                if load64(tr + XT_USED) == 1 && hd_eqs(p, tr + 12, 20) == 1 {
                    let i = xi_fm;
                    if i >= XI_MAX || xe_eq32(xi_rec(i) + XA_BKEY, k32) == 0 {
                        i = x3_rm_find(k32);
                    }
                    if i < XI_MAX && xe_eq32(xi_rec(i) + XA_BKEY, k32) == 1 {
                        if i == xi_fm {
                            if i >= XE_MAXA || x4s_get128(v32) == 0 {
                                return 0;
                            }
                            let c = xe_cell(t, i);
                            store64(c, load64(bufaddr(x4s_rv)));
                            store64(c + 8, load64(bufaddr(x4s_rv) + 8));
                        } else {
                            store64(x3_ar(i) + X3_ABE + 8 * t, 0);
                        }
                    }
                }
                t = t + 1;
            }
        }
        d = d + 1;
    }
    // the ring: positions np .. xe's pointer back to their hashes
    let pt = load64(mi + XM_PTR);
    if np == X4S_NONE || np == pt {
        return 1;
    }
    if np >= XE_RN || pt >= XE_RN {
        return 0;
    }
    let cnt = wsub(wadd(pt, XE_RN), np);
    if pt >= np {
        cnt = pt - np;
    }
    if cnt > X4S_RM / 2 {
        return 0;
    }
    let mm = xe_mm();
    let pre = bufaddr(x4s_rpre);
    let ky = bufaddr(x4s_rkey);
    let nch = (cnt + XE_KB - 1) / XE_KB;
    let ch = 0;
    while ch < nch fuel 4096 {
        let done = ch * XE_KB;
        let m = wsub(cnt, done);
        if m > XE_KB {
            m = XE_KB;
        }
        // the slots' keys
        let b = 0;
        while b < m && b < XE_KB fuel XE_KB {
            let pp = wadd(np, wadd(done, b)) % XE_RN;
            let qq = mem_sl(pre, 16384, 64 * b, 64);
            hd_u64_32(qq, pp);
            hd_u64_32(qq + 32, HD_RING);
            xe_kput(b, qq, 64, mem_sl(ky, 8192, 32 * b, 32));
            b = b + 1;
        }
        xe_kmany(m);
        // each slot's hash back, then the seen keys of those hashes
        b = 0;
        while b < m && b < XE_KB fuel XE_KB {
            let pp2 = wadd(np, wadd(done, b)) % XE_RN;
            let hv = x4s_rm_get(g, n, so, mem_sl(ky, 8192, 32 * b, 32));
            if hv == 0 {
                return 0;
            }
            let rs = xe_ring(pp2);
            let hc = xe_seen_find(mm, rs);
            if hc != 0 && hc <= XE_SCAP {
                xe_seen_del(mm, hc - 1);
            }
            hd_copy(rs, mem_sl(g, n, wsub(hv, g), 32), 32);
            let qq2 = mem_sl(pre, 16384, 64 * b, 64);
            hd_copy(qq2, rs, 32);
            hd_u64_32(qq2 + 32, HD_SEEN);
            xe_kput(b, qq2, 64, mem_sl(ky, 8192, 32 * b, 32));
            b = b + 1;
        }
        xe_kmany(m);
        b = 0;
        while b < m && b < XE_KB fuel XE_KB {
            let pp3 = wadd(np, wadd(done, b)) % XE_RN;
            let rs2 = xe_ring(pp3);
            let ex = 0;
            let sv = x4s_rm_get(g, n, so, mem_sl(ky, 8192, 32 * b, 32));
            if sv != 0 && std_bytes_is_zero32(rs2) == 0 {
                if x4s_get128(mem_sl(g, n, wsub(sv, g), 32)) == 0 || load64(bufaddr(x4s_rv) + 8) != 0 {
                    return 0;
                }
                ex = load64(bufaddr(x4s_rv));
            }
            if ex != 0 {
                xe_seen_put(mm, rs2, pp3, ex);
            }
            store64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * pp3, 8), ex);
            b = b + 1;
        }
        ch = ch + 1;
    }
    store64(mi + XM_PTR, np);
    return 1;
}

// L, before xe's cache drops (xe_x3.tl x3_drop) once a hot post went to S:
// xe's cells hold what L's tables lack, so L's tables take S's first (S
// brought to L's block when it is elsewhere, x4s_at, then every record it
// wrote since shipped over: a rollback with the drop). Not from a rollback
// (its own drop: xe_x3.tl x3_drop_now), nor with a block open on L.
var x4s_n_pd: u64;                 // drops x4s_predrop made L's tables S's for
fn x4s_predrop() -> u64 {
    if x4s_st != X4sOn.On || x4s_ep0 == 0 || st_in_block == StBlock.Open {
        return 0;
    }
    x4s_at(4);
    if x4s_ep0 != 0 {
        x4s_atc = 4;
        x4s_rsn = 5;
        x4s_rollback(0, 0, 1);
    }
    x4s_n_pd = wadd(x4s_n_pd, 1);
    return 0;
}

// L: S's open block and its newest k kept blocks undone (redo 1: the newest
// redone after, k 1), its records taken over L's tables, xe's cells
// dropped.
fn x4s_rollback(k: u64, redo: u64, full: u64) -> u64 {
    let t0 = imp_now_us();
    let rkd = 0;
    let rnum = 0;
    if x4s_uh > 0 {
        let re = (x4s_ut + X4S_UK - 1) & (X4S_UK - 1);
        rkd = x4s_ukd[re];
        rnum = x4s_un[re];
    }
    // a kernel run never posted (its cells changed, S has none of it): only
    // the drop puts the cache right
    let drop = full;
    if x3_dn != 0 && x4s_uo == X4sUo.Closed {
        drop = 1;
    }
    if x4s_rstr == X4sRbtr.Unread {
        x4s_rstv = imp_env(bufaddr(x4s_krs), 12, 1);
        x4s_rstr = X4sRbtr.Read;
    }
    if x4s_rstv == 0 {
        drop = 1;                    // TL_XE_S_RST=0: always the drop
    }
    let wasv = x3_valid;
    x4s_pub_held();
    x4s_wait(x4s_seq);
    let aw = mem_sl(x4k_m(), X4K_SHB, X4S_C + 192, 64);
    if load64(aw + 24) != 1 || k > x4s_uh {
        x4s_halt(bufaddr(x4s_m5));
        return 0;
    }
    // TL_XE_S_LZ: S ships the undo's records even for a drop, and a drop
    // with only those leaves L's tables lagging S's (the lag, x4s_lz_rd)
    let lz = x4s_lz_ok();
    let jo1 = 0;
    let kind = 3;
    let more = 1;
    let it = 0;
    let nr = 0;
    while more == 1 && it < 4096 fuel 4096 {
        let q = wadd(x4s_seq, 1);
        x4s_free(q);
        let s = q & 3;
        store64(x4s_slot(s, 0), kind);
        store64(x4s_slot(s, 8), k);
        store64(x4s_slot(s, 16), redo);
        store64(x4s_slot(s, 24), drop);
        store64(x4s_slot(s, 32), lz);
        store64(x4s_slot(s, 40), x4s_lzmin);
        x4s_seq = q;
        x4s_pub(q);
        x4s_wait(q);
        if load64(aw + 16) != 1 {
            x4s_halt(bufaddr(x4s_m5));
            return 0;
        }
        let n = load64(aw);
        more = load64(aw + 8);
        let tg = load64(aw + 32);
        if n > 2 * X4S_GH {
            rt_fatal(98);
            return 0;
        }
        if n >= 16 {
            let g = mem_sl(x4s_gbm(), X4S_GB, 0, n);
            nr = wadd(nr, wadd(load64(g), load64(g + 8)));
            st_dl_apply(g, n);
            st_dl_drop();
            if kind == 3 && drop == 0 && (tg == 0 || x4s_restore(g, n) == 0) {
                drop = 1;
                if tg == 1 && (lz == 0 || load64(aw + 40) < x4s_lzmin) {
                    more = 1;            // the rest of what S wrote, for the drop
                }
            }
        }
        if kind == 3 && tg == 1 && more == 0 {
            jo1 = 1;                     // the undo's records alone
        }
        kind = 4;
        it = it + 1;
    }
    x4s_n_rbr = wadd(x4s_n_rbr, nr);
    if redo == 0 {
        // L forgets the undone blocks' overlays too (node/state_full.tl
        // ovl_drop, through xe_nst.tl xn_s_ovl_drop): S cannot take them
        // again, so a later position at one executes it again
        // (node/voter.tl vt_at), which S applies
        let j = 0;
        while j < k && j < X4S_UK fuel X4S_UK {
            let e = (x4s_ut + X4S_UK - 1 - j) & (X4S_UK - 1);
            if x4s_uc[e] == 0 {
                xn_s_ovl_drop(x4s_udg(e));
            }
            j = j + 1;
        }
        x4s_ut = (x4s_ut + X4S_UK - (k & (X4S_UK - 1))) & (X4S_UK - 1);
        if k <= x4s_uh {
            x4s_uh = x4s_uh - k;
        }
        x4s_n_rbk = wadd(x4s_n_rbk, k);
    }
    x4s_uo = X4sUo.Closed;
    x4s_early = X4sEarly.Off;
    x4s_c_eh = 0;
    x4s_lhot = 0;
    if x4s_lag == X4sLag.On {
        // S's undo changed what the value cache holds
        x4s_v_clear();
    }
    let lzd = 0;
    if drop == 1 {
        // L's tables hold S's now: xe's cells dropped, x4s_rd off until
        // the next hot post pins the new epoch; with the undo's records
        // alone (TL_XE_S_LZ) they hold S's but for what hot segments wrote
        // before: the lag, from a new epoch, before the drop's own reads
        // (x3_drop_now: the ring pointer)
        x4s_ep0 = 0;
        x4s_fmw = 0;
        if lz == 1 && jo1 == 1 && it == 1 {
            lzd = 1;
            x4s_lje = st_jep_mark();
            if x4s_lje == 0 {
                x4s_lje = st_jep_mark();
            }
            x4s_lag = X4sLag.On;
            st_lag_set(1);
            x4s_v_clear();
            x4s_n_lzd = wadd(x4s_n_lzd, 1);
        } else {
            x4s_lag = X4sLag.Off;        // every tracked record shipped
            st_lag_set(0);
            x4s_n_full = wadd(x4s_n_full, 1);
        }
        x3_drop_now();
        x3_valid = 0;
    } else {
        // xe's cells put right (x4s_restore): the cache reflects the block
        // L's tables are at
        x4s_n_rst = wadd(x4s_n_rst, 1);
        if wasv == 1 {
            mem_copy(bufaddr(x3_tag), bufaddr(x4s_pd), 32);
        }
    }
    x4s_n_rb = wadd(x4s_n_rb, 1);
    let us = wsub(imp_now_us(), t0);
    x4s_n_rbus = wadd(x4s_n_rbus, us);
    // XSR k redo drop records us count reason path newest-kind newest-number
    // number lag (reason: 1 an unclosed hot post, 2 xe's cache elsewhere, 3
    // another parent, 4 the redo test, 5 a cache drop; path: x4s_at's code;
    // kind: the newest undone block's x4s_ukd, 1 own build, 2 a peer's; lag
    // 1: a drop with the undo's records alone, TL_XE_S_LZ), then the XSZ
    // line once a drop left the lag (x4s_lz_line)
    put('X'); put('S'); put('R'); put(' ');
    put_num(k); put(' ');
    put_num(redo); put(' ');
    put_num(drop); put(' ');
    put_num(nr); put(' ');
    put_num(us); put(' ');
    put_num(x4s_n_rb); put(' ');
    put_num(x4s_rsn); put(' ');
    put_num(x4s_atc); put(' ');
    put_num(rkd); put(' ');
    put_num(rnum); put(' ');
    put_num(st_number); put(' ');
    put_num(lzd); put(10);
    x4s_rsn = 0;
    x4s_atc = 9;
    flush();
    if x4s_n_lzd > 0 {
        x4s_lz_line();
    }
    return 0;
}

// S: the root of its tables now into out (a block of its own around it:
// r3's post and take, as a close's).
@span(out, 32) fn x4s_s_root(num: u64, out: u64) -> u64 {
    st_begin_any(num);
    let tk = state_root_post();
    if tk == 0 {
        state_root(out);
    } else {
        state_root_take(tk, out);
    }
    st_commit_one();
    return 0;
}

// S: its kept root at index i.
@span(return, 32) fn x4s_s_rti(i: u64) -> u64 {
    return mem_sl(bufaddr(x4s_s_rt), 512, 32 * (i & (X4S_UK - 1)), 32);
}

// S: the redo's records, in the region's second half (shipped over after).
@span(return, X4S_GH) fn x4s_s_sv() -> u64 {
    return x4s_gbuf(1);
}

// S: the newest block redone from its sv saved bytes (x4s_s_sv) after
// its undo, as block rnum, its root checked against the one kept (x4s_s_rr)
// and kept again: 1 when the roots match.
fn x4s_s_redo(rnum: u64, sv: u64) -> u64 {
    if sv > X4S_GH {
        return 0;
    }
    st_begin_any(rnum);
    st_dl_apply(mem_sl(x4s_s_sv(), X4S_GH, 0, sv), sv);
    let jn = st_dl_jn();
    let tk = state_root_post();
    if tk == 0 {
        state_root(bufaddr(x4s_s_rb));
    } else {
        state_root_take(tk, bufaddr(x4s_s_rb));
    }
    let ok = mem_eq(bufaddr(x4s_s_rb), bufaddr(x4s_s_rr), 32);
    st_commit_one();
    if st_s_keep(jn) == 1 {
        mem_copy(x4s_s_rti(st_s_top()), bufaddr(x4s_s_rb), 32);
        x4s_s_num[st_s_top()] = rnum;
    }
    return ok;
}

// S: rollback post s (kind 3: the open block and the newest k kept blocks
// undone, the root checked; redo 1 redoes the newest, k 1; kind 4: the
// shipment's next part), then the tracked records shipped into the region.
fn x4s_s_rbk(kind: u64, s: u64) -> u64 {
    let aw = mem_sl(x4k_m(), X4K_SHB, X4S_C + 192, 64);
    if kind == 3 {
        let k = load64(x4s_slot(s, 8));
        let redo = load64(x4s_slot(s, 16));
        let ok = 1;
        let jo = 0;
        if st_in_block == StBlock.Open {
            jo = st_dl_jn();
        }
        let top = st_s_top();
        st_s_abort();
        let sv = 0;
        let rnum = 0;
        if redo == 1 {
            if k != 1 || st_s_kept() == 0 {
                ok = 0;
            } else {
                rnum = x4s_s_num[st_s_top()];
                mem_copy(bufaddr(x4s_s_rr), x4s_s_rti(st_s_top()), 32);
                sv = st_s_save(x4s_s_sv(), X4S_GH);
                if sv == 0 {
                    ok = 0;
                }
            }
        }
        if ok == 1 && k > 0 {
            if st_s_undo(k) != k {
                ok = 0;
            } else if st_s_kept() > 0 {
                x4s_s_root(x4s_s_num[st_s_top()], bufaddr(x4s_s_rb));
                ok = mem_eq(bufaddr(x4s_s_rb), x4s_s_rti(st_s_top()), 32);
            } else if x4s_s_r0k == X4sR0k.Known {
                x4s_s_root(0, bufaddr(x4s_s_rb));
                ok = mem_eq(bufaddr(x4s_s_rb), bufaddr(x4s_s_r0), 32);
            }
        }
        if ok == 1 && redo == 1 {
            ok = x4s_s_redo(rnum, sv);
            top = st_s_top();
        }
        store64(aw + 16, ok);
        // the records the undo wrote back (each block's journal), when they
        // fit: L puts xe's cells right from them (x4s_restore)
        let g = mem_sl(x4s_gbm(), X4S_GB, 0, 2 * X4S_GH);
        // TL_XE_S_LZ: the undo's records alone for a drop too, unless what S
        // tracks is under TL_XE_S_LZ_MIN (then all of it: no lag)
        let nt = st_s_ntrk();
        store64(aw + 40, nt);
        let lzs = load64(x4s_slot(s, 32));
        if nt < load64(x4s_slot(s, 40)) {
            lzs = 0;
        }
        let tg = 0;
        if load64(x4s_slot(s, 24)) == 0 || lzs == 1 {
            tg = st_s_ship_j(g, 2 * X4S_GH, jo, top, k);
        }
        store64(aw + 32, tg);
        put('X'); put('S'); put('U'); put(' ');
        put_num(k); put(' ');
        put_num(redo); put(' ');
        put_num(ok); put(' ');
        put_num(tg); put(' ');
        put_num(jo); put(10);
        flush();
        if tg == 1 {
            store64(aw, st_sj_shn);
            store64(aw + 8, 0);
            return 0;
        }
    }
    let n = st_s_ship(mem_sl(x4s_gbm(), X4S_GB, 0, 2 * X4S_GH), 2 * X4S_GH);
    store64(aw, n);
    store64(aw + 8, st_s_more());
    store64(aw + 32, 0);
    return 0;
}

// S's loop: each post in order; it dies with L.
@unspecced("calls x3_put_bal and x3_put_nonce_at over the state process's tables, whose cells are store records no term names") fn x4s_main(ppid: u64) -> u64 {
    xo_pdeath(ppid);
    keccak_use_jit();
    sr3_repin();
    pw_start();                      // TL_PW: its tables shared with its own party helpers (xe_pw.tl)
    let sh = x4k_m();
    let rq = mem_sl(sh, X4K_SHB, X4S_C, 8);
    let dn = mem_sl(sh, X4K_SHB, X4S_C + 64, 8);
    // its undo: each close's journal kept (store/state.tl st_s_begin)
    store64(mem_sl(sh, X4K_SHB, X4S_C + 216, 8), st_s_begin());
    let done = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let q = load64(rq);
        if q <= done {
            if it % 64 == 0 {
                xo_wait(rq, q, 100000000);
            }
        } else {
            let p = wadd(done, 1);
            let s = p & 3;
            let kind = load64(x4s_slot(s, 0));
            let tw = imp_now_us();
            let num = load64(x4s_slot(s, 8));
            if st_in_block == StBlock.Between && kind <= 2 {
                st_begin_any(num);
            }
            if kind == 3 || kind == 4 {
                x4s_s_rbk(kind, s);
            } else if kind == 5 {
                x4s_s_lz(s);             // TL_XE_S_LZ: L's fetch
            } else if kind == 1 {
                let h0 = load64(x4s_slot(s, 16));
                let h = load64(x4s_slot(s, 24));
                let n = load64(x4s_slot(s, 32));
                if h0 <= h && h <= PR_MAXTX && n <= X3_DLN {
                    // L's fixed addresses and token records (xe_idx.tl),
                    // x3's constants (the ring pointer's key)
                    x3_init();
                    let fx = mem_sl(x4s_gbm(), X4S_GB, X4S_FX, 4096);
                    mem_copy(xi_fixm(), mem_sl(fx, 4096, 0, XF_B), XF_B);
                    mem_copy(xi_tokm(), mem_sl(fx, 4096, 512, XT_B), XT_B);
                    xi_fm = load64(mem_sl(fx, 4096, 1536, 8));
                    let i = h0;
                    while i < h fuel PR_MAXTX {
                        xe_st32(mem_sl(bufaddr(xpp_refs), XPP_REFB, wmul(i, 4), 4), xe_ld32(mem_sl(sh, X4K_SHB, X4S_REFS + 4 * i, 4)));
                        i = i + 1;
                    }
                    let k = 0;
                    while k < n fuel X3_DLN {
                        store64(mem_sl(x3_dlm(), X3_DLB, 8 * k, 8), load64(mem_sl(sh, X4K_SHB, X4S_DL + 8 * k, 8)));
                        k = k + 1;
                    }
                    x3_dn = n;
                    x3_ptr1 = load64(x4s_slot(s, 40));
                    let fu = load64(x4s_slot(s, 48));
                    let t = 0;
                    while t < XE_NTOK fuel XE_NTOK {
                        x3_fu[t] = (fu >> t) & 1;
                        t = t + 1;
                    }
                    x3_r3c = 0;
                    let ta = imp_now_us();
                    x3_vm = load64(x4s_slot(s, 56)) & 1;
                    x3_put_bal();
                    x3_dn = 0;
                    if h > h0 {
                        x3_put_nonce_at(h0, h);
                    }
                    x3_vm = 0;
                    xn_root_early();
                    x4s_s_app = wadd(x4s_s_app, wsub(imp_now_us(), ta));
                    x4s_s_nh = wadd(x4s_s_nh, wsub(h, h0));
                }
            } else {
                // the block's other writes (L's st_dl_ship), then its root
                let gb = load64(x4s_slot(s, 16));
                let gn = load64(x4s_slot(s, 24));
                if gn > X4S_GH {
                    rt_fatal(98);
                    return 0;
                }
                let tg = imp_now_us();
                st_dl_apply(mem_sl(x4s_gbuf(gb), X4S_GH, 0, gn), gn);
                x4s_s_gen = wadd(x4s_s_gen, wsub(imp_now_us(), tg));
                let tp = imp_now_us();
                let tk = state_root_post();
                let tt = imp_now_us();
                state_root_take(tk, mem_sl(sh, X4K_SHB, X4S_RT + 32 * (p & 7), 32));
                let tc = imp_now_us();
                let jn = st_dl_jn();
                if st_s_kept() == X4S_UK {
                    mem_copy(bufaddr(x4s_s_r0), x4s_s_rti(st_s_next()), 32);
                    x4s_s_r0k = X4sR0k.Known;
                }
                st_commit_one();
                if st_s_keep(jn) == 1 {
                    mem_copy(x4s_s_rti(st_s_top()), mem_sl(sh, X4K_SHB, X4S_RT + 32 * (p & 7), 32), 32);
                    x4s_s_num[st_s_top()] = num;
                }
                x4s_s_cmt = wadd(x4s_s_cmt, wsub(imp_now_us(), tc));
                x4s_s_post = wadd(x4s_s_post, wsub(tt, tp));
                x4s_s_take = wadd(x4s_s_take, wsub(tc, tt));
                x4s_s_nc = wadd(x4s_s_nc, 1);
                if x4s_s_nc % 50 == 0 {
                    // S's line: its closes, positions, and us in its applies,
                    // root posts (the close's stream) and root waits
                    put('X'); put('S'); put(' ');
                    put_num(x4s_s_nc); put(' ');
                    put_num(x4s_s_nh); put(' ');
                    put_num(x4s_s_app); put(' ');
                    put_num(x4s_s_post); put(' ');
                    put_num(x4s_s_take); put(' ');
                    put_num(pw_nw); put(':');
                    put_num(pw_n_job); put(':');
                    put_num(pw_n_us); put(':');
                    put_num(pw_n_wus); put(':');
                    put_num(pw_n_fb); put(':');
                    put_num(pw_why); put(' ');
                    put_num(x4s_s_cmt); put(' ');
                    put_num(x4s_s_all); put(' ');
                    put_num(x4s_s_gen); put(' ');
                    put_num(x4s_s_lzus); put(10);
                    flush();
                }
            }
            x4s_s_all = wadd(x4s_s_all, wsub(imp_now_us(), tw));
            done = p;
            store64(dn, p);
            xo_wake(dn, 1);
            it = 0;
        }
    }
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
    if x4s_live() == 1 {
        x3_rs_keep = X3RsKeep.Held;  // TL_XE_S after a hot post: held slots kept (xe_x3.tl x3_ring_sync)
        x3_n_rskp = wadd(x3_n_rskp, 1);
    }
    let ok = x3_ring_sync(p0, XE_RN);
    x3_rs_keep = X3RsKeep.Off;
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
    put(' '); put('p'); put('w'); put('=');
    put_num(pw_nw);
    put(':');
    put_num(pw_n_job);
    put(':');
    put_num(pw_n_us);
    put(':');
    put_num(pw_n_wus);
    put(':');
    put_num(pw_n_fb);
    put(':');
    put_num(pw_n_stg);
    put(':');
    put_num(pw_why);
    put(' '); put('x'); put('4'); put('s'); put('=');
    put_num(x4s_why);
    put(':');
    put_num(x4s_n_post);
    put(':');
    put_num(x4s_n_wus);
    put(':');
    put_num(x4s_n_rd);
    put(':');
    put_num(x4s_n_rdt);
    put(':');
    put_num(x4s_n_nm);
    put(':');
    put_num(x4s_n_rk);
    put(':');
    put_num(x4s_n_rh);
    put(':');
    put_num(x4s_n_ship);
    put(':');
    put_num(st_dl_stat(0));
    put(':');
    put_num(st_dl_stat(1));
    put(':');
    put_num(st_dl_stat(2));
    put(':');
    put_num(x4s_n_fix);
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
// Hot receipts k0 .. k1 - 1 into x4_vb from o (their gas before k0: cum),
// under lim: their places in x4_zvo / x4_zvl, their bloom or'd into
// x4_zhbl; the values' end, XE_U64 when one would not build or fit.
fn x4_zhrun(k0: u64, k1: u64, o0: u64, cum0: u64, lim: u64) -> u64 {
    let kept = imp_kept_m();
    let o = o0;
    let cum = cum0;
    let k = k0;
    while k < k1 && k < PR_MAXTX fuel PR_MAXTX {
        let w = load64(x4_ref(k));
        let rf = w & X3_U32;
        let g = w >> 32;
        cum = wadd(cum, g);
        let r = xe_src_rec(rf);
        let koff = load64(mem_sl(kept, IMP_KEPT_REC, k * 32 + 24, 8));
        let len = x4_zhot(k, r, rf, g, cum, o, koff);
        if len == 0 || o > lim || len > lim - o {
            return XE_U64;
        }
        x4_zvo[k] = o;
        x4_zvl[k] = len;
        o = wadd(o, len);
        k = k + 1;
    }
    return o;
}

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
        let o = 0;
        let m = h;
        let q = 0;
        if x4_zhswant == 1 && x4_z2 == X4Z2.On && h >= X4_Z2MIN {
            // Z2 builds m .. h - 1
            m = h / 2;
            x4_z2seq = wadd(x4_z2seq, 1);
            q = x4_z2seq;
            x4_z2wr(X4_Z2_OP, 1);
            x4_z2wr(X4_Z2_K0, m);
            x4_z2wr(X4_Z2_N, h);
            x4_z2wr(X4_Z2_REQ, q);
            xo_wake(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_REQ, 8), 1);
        }
        o = x4_zhrun(0, m, 0, 0, X4_ZHB);
        if o == XE_U64 {
            e = X4_E_SHAPE;
        } else {
            built = m;
        }
        if q != 0 {
            let got = 0;
            let it = 0;
            while it < 40 fuel 40 {
                let d = x4_z2rd(X4_Z2_DONE);
                if d == q {
                    if x4_z2rd(X4_Z2_ERR) == 0 {
                        got = 1;
                    }
                    break;
                }
                xo_wait(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_DONE, 8), d, 5000000);
                it = it + 1;
            }
            if e == 0 && got == 1 {
                let k = m;
                while k < h && k < PR_MAXTX fuel PR_MAXTX {
                    x4_zvo[k] = x4_z2rd(X4_Z2_TAB + 16 * k);
                    x4_zvl[k] = x4_z2rd(X4_Z2_TAB + 16 * k + 8);
                    k = k + 1;
                }
                xsl_bor(bufaddr(x4_zhbl), mem_sl(x4_z2m(), X4_Z2B, X4_Z2_HBL, 256));
                o = x4_z2rd(X4_Z2_END);
                built = h;
            } else if e == 0 {
                // Z2 refused or is late: the rest here, after Z's own
                let cum = 0;
                let j = 0;
                while j < m && j < PR_MAXTX fuel PR_MAXTX {
                    cum = wadd(cum, load64(x4_ref(j)) >> 32);
                    j = j + 1;
                }
                o = x4_zhrun(m, h, o, cum, X4_ZHB);
                if o == XE_U64 {
                    e = X4_E_SHAPE;
                } else {
                    built = h;
                }
            }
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

// Z2's part of an op 1 post: hot receipts k0 .. n - 1 from X4_ZHB, their
// places to the table, their bloom and end to the region: 0, else 1.
fn x4_z2hot(k0: u64, n: u64) -> u64 {
    if k0 >= n || n > PR_MAXTX {
        return 1;
    }
    x4_zfacts();
    xsl_bzero(bufaddr(x4_zhbl));
    let cum = 0;
    let j = 0;
    while j < k0 && j < PR_MAXTX fuel PR_MAXTX {
        cum = wadd(cum, load64(x4_ref(j)) >> 32);
        j = j + 1;
    }
    let o = x4_zhrun(k0, n, X4_ZHB, cum, X4_VB);
    if o == XE_U64 {
        return 1;
    }
    let k = k0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        x4_z2wr(X4_Z2_TAB + 16 * k, x4_zvo[k]);
        x4_z2wr(X4_Z2_TAB + 16 * k + 8, x4_zvl[k]);
        k = k + 1;
    }
    xsl_vcopy(mem_sl(x4_z2m(), X4_Z2B, X4_Z2_HBL, 256), bufaddr(x4_zhbl), 256);
    x4_z2wr(X4_Z2_END, o);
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
            let e = 1;
            if x4_z2rd(X4_Z2_OP) == 1 {
                e = x4_z2hot(x4_z2rd(X4_Z2_K0), x4_z2rd(X4_Z2_N));
            } else {
                e = x4_z2half(x4_z2rd(X4_Z2_N));
            }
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
    x4_z2wr(X4_Z2_OP, 0);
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
