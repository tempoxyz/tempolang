// Validator hooks of the Simplex voter (src-tl/consensus/simplex.tl) over
// the node's block import (node/import.tl) and state hooks (node/iface.tl).
//
//   vt_node_block(digest, bytes, len)      a block's bytes (the execution block's
//                                       RLP, as tempo's consensus Block
//                                       encodes it) arrived; kept when
//                                       keccak(header) == digest
//   vt_node_verify(parent, digest)  -> 1   the block extends parent and imports:
//                                       header, body, execution and every
//                                       root match (and the consensus
//                                       context, when the voter set it)
//                                   0   invalid (an E_* import code, a parent
//                                       that is not its parent, an invalid
//                                       ancestor)
//                                   2   pending: its bytes or an ancestor's
//                                       are missing, or a hook or a capacity
//                                       limit left it unavailable (U_*): the
//                                       node abstains
//   vt_node_certify(digest)         -> 1   verified and its timestamp is not
//                                       ahead of the local clock; 0 invalid;
//                                       2 not yet
//   vt_node_finalized(digest, epoch, view, cert, certlen)
//                                       the finalization certificate (when
//                                       cert != 0) is checked (vt_cert_ok),
//                                       then every block from the finalized
//                                       tip to digest is applied for good
//                                       (state_commit) and becomes the tip
//   vt_node_propose(parent, view, ts_ms, out) is in node/propose.tl.
//
// State. The committed state is the finalized tip's. A candidate is
// verified over a per-candidate overlay: the state is rewound to the tip
// (state_abort), each unfinalized ancestor and then the candidate are
// applied in order, and the overlay is dropped again (state_abort). So
// any number of candidates on different parents verify independently and
// committed state changes only in vt_node_finalized.
//
// On the full state (node/state_full.tl, ovl_on() == 1) each block that
// executes is kept as an overlay keyed by its digest (its post-state as
// the records it changed), so a candidate is executed once: vt_at positions
// the state at the deepest block of its chain with an overlay (writing
// records, not executing) and executes only the blocks above it. A block
// this validator built is kept with the overlay of its build's execution
// and marked verified (node/propose.tl pr_seal), so vt_node_verify of our own
// proposal checks its consensus context and nothing else. vt_node_finalized
// commits the overlays (ovl_commit) instead of executing the blocks again;
// with the JSON-RPC on (vt_wants_receipts) each finalized block is
// executed once more on the committed state for its receipts. Between
// hooks the state is always the committed tip's (vt_rewind: ovl_home), as
// the RPC, the pool and the glue read it; after our own seal only lazily
// (vt_rewind_lazy: those readers position it first, node/state_full.tl
// ovl_settle).
//
// Blocks live in VT_N slots keyed by digest; slots at or below the tip's
// number are freed when the tip moves. vt_used counts the taken slots: a
// ring by its @capacity, so the one function that takes a slot must also
// evict when every slot is taken (#59: a lagging node's table filled with
// blocks near the network's tip and dropped the blocks it commits next).

@deterministic;

const VT_N = 256;
// A slot's state, for
// the answers that must decide every state: vt_node_certify matches on it
// without a _ arm, so a state it forgets is error 80 (#119: a held block,
// never verified, fell through to "pending" and was never certified;
// bugrev/certify_held_119).
enum VtSt {
    Empty,
    Have,       // bytes kept, not verified
    Valid,
    Invalid,
}
// A slot's state moves only by these steps: a block's bytes are held only
// in a free slot (vt_hold), a verdict goes only to a slot holding a block
// not judged invalid (vt_ok, vt_bad: an evicted or reused slot, or a block
// known invalid, takes none), and only a taken slot is freed (vt_drop). Any
// other store into vt_st is error 122 (docs/TYPESTATE.md, VtSlot). A token
// is the slot + 1, 0 unless the slot is in that state.
session VtSlot {
    -> VtFree by vt_free_of;
    -> VtHeld by vt_held_of;
    -> VtOcc by vt_occ_of;
    VtFree -> by vt_hold;
    VtHeld -> by vt_ok;
    VtHeld -> by vt_bad;
    VtOcc -> by vt_drop;
    parks vt_st;
}
const VT_NONE = 18446744073709551615;
const VT_DEPTH = 256;

var vt_ready: u64;
@capacity(VT_N, evict, 32768) var vt_used: u64;   // slots not VtSt.Empty
var vt_dig: [u8; VT_N * 32];            // VT_N * 32
var vt_par: [u8; VT_N * 32];            // VT_N * 32
var vt_raw: [u64; VT_N];
var vt_cap: [u64; VT_N];
// Each slot's lending token (net/resolver.tl rv_lend: a block served from
// the slot's buffer instead of a copy): changed by vt_keep_slot before the
// slot's buffer is written or replaced, the one place either happens.
var vt_lgen: [u8; VT_N * 8];      // VT_N u64s (mem_ld64), one per slot
var vt_len: [Len; VT_N];
var vt_num: [BlockNum; VT_N];
var vt_ms: [Millis; VT_N];
var vt_st: [u64; VT_N];
var vt_code: [u64; VT_N];   // import code of the last verification
var vt_chain: [u64; VT_DEPTH];

// Slot s + 1 while its state is one of mask m's bits (1 << VT_*), else 0.
@total fn vt_in(s: u64, m: u64) -> u64 {
    if s < VT_N && vt_st[s] < 4 && ((m >> vt_st[s]) & 1) == 1 {
        return s + 1;
    }
    return 0;
}
fn vt_free_of(s: u64) -> VtFree { return vt_in(s, 1); }
fn vt_held_of(s: u64) -> VtHeld { return vt_in(s, 6); }     // VtSt.Have, VtSt.Valid
fn vt_occ_of(s: u64) -> VtOcc { return vt_in(s, 14); }      // any but VtSt.Empty
// The slot of token value t (VT_NONE for 0 or past VT_N).
@total fn vt_slot_of(t: u64) -> u64 {
    if t == 0 || t > VT_N {
        return VT_NONE;
    }
    return t - 1;
}
fn vt_hold(t: VtFree) -> u64 {
    let s = vt_slot_of(t + 0);
    if s < VT_N {
        vt_st[s] = VtSt.Have;
    }
    return 0;
}
fn vt_ok(t: VtHeld) -> u64 {
    let s = vt_slot_of(t + 0);
    if s < VT_N {
        vt_st[s] = VtSt.Valid;
    }
    return 0;
}
fn vt_bad(t: VtHeld) -> u64 {
    let s = vt_slot_of(t + 0);
    if s < VT_N {
        vt_st[s] = VtSt.Invalid;
    }
    return 0;
}
// Slot s's verdict, when it still holds a block not judged invalid.
fn vt_mark_ok(s: u64) -> u64 {
    let hv = vt_held_of(s);
    if hv != 0 {
        vt_ok(hv);
    }
    return 0;
}
fn vt_mark_bad(s: u64) -> u64 {
    let hb = vt_held_of(s);
    if hb != 0 {
        vt_bad(hb);
    }
    return 0;
}
fn vt_drop(t: VtOcc) -> u64 {
    let s = vt_slot_of(t + 0);
    if s < VT_N {
        vt_st[s] = VtSt.Empty;
    }
    return 0;
}

var vt_have_tip: u64;
var vt_tip: [u8; 32];            // 32: the finalized tip's digest
var vt_tip_raw: u64;
var vt_tip_cap: u64;
var vt_tip_len: Len;
var vt_tip_num: BlockNum;
var vt_tip_ms: Millis;         // its header's timestamp (ms)
var vt_ts: [u8; 16];        // clock_gettime(2)'s timespec
var vt_h: [u8; 32];              // 32 scratch

// Expected consensus context of the block being verified, set by the
// voter glue before vt_node_verify / vt_node_certify (vt_ctx_on = 0: not checked).
var vt_ctx_on: u64;
var vt_ctx_epoch: Epoch;
var vt_ctx_view: View;
var vt_ctx_pview: u64;
var vt_ctx_leader: [u8; 32];     // 32: the leader's ed25519 key

// Counters.
var vt_n_block: u64;
var vt_n_baddig: u64;
var vt_n_full: u64;
var vt_n_evict: u64;
var vt_n_verify: u64;
var vt_n_ctxdec: u64;            // vt_node_verify's already-executed blocks whose context was checked (vt_decode_hdr)
var vt_n_valid: u64;
var vt_n_invalid: u64;
var vt_n_pending: u64;
var vt_n_final: u64;
var vt_n_certbad: u64;
var vt_n_finfail: u64;
var vt_last_code: u64;
var vt_at_i: u64;           // vt_at: the index of the block that failed
var vt_n_exec: u64;         // blocks executed by vt_at (stats)
var vt_n_cached: u64;       // blocks vt_at positioned on from an overlay
var vt_n_self: u64;         // own blocks kept verified from their build
var vt_n_rx: u64;           // finalized blocks executed again for receipts
// Each block vt_at executes (vt_apply: decode, checks, execution, roots),
// timed for the stats line and the catch-up's "node: vx" lines
// (node/val_glue.tl, the node input's "U" line).
var vt_vx_n: u64;           // blocks timed
var vt_vx_us: u64;          // their us
var vt_vx_tx: u64;          // their transactions
var vt_vx_last: u64;        // the last one's us
var vt_vx_ltx: u64;         // and its transactions
// The vx line's split of node_verify (node/val_glue.tl vg_vx_more's nvs=):
// us per step since its snapshot (vg_vx_snap zeroes them), each slot one
// step of vt_node_verify / vt_at / vt_apply:
//   0 vt_node_verify before vt_path   1 vt_path
//   2 vt_at's overlay search + state_abort   3 ovl_open   4 vt_parent_at
//   5 vt_rewind_rec (no overlay to start from)
//   6 vt_apply's decode   7 hash, context and header checks   8 body
//   9 vt_mempool_hints   10 imp_execute   11 imp_advance   12 vt_ad_save
//   13 the verdict's marks   14 vt_rx_save   15 ovl_seal   16 ovl_open
//   17 vt_rewind_rec after vt_at
// vt_nv_t is the last step's end (the rest up to the vx line is its own
// slot there).
var vt_nvs: [u64; 18];
var vt_nv_t: u64;
@total @pre(i < 18) fn vt_nv(i: u64, t0: u64) -> u64 {
    let t = imp_now_us();
    vt_nvs[i] = wadd(vt_nvs[i], wsub(t, t0));
    vt_nv_t = t;
    return t;
}

// A verified block's seal after the vote: node/val_glue.tl's node_verify
// sets vt_ds_want around vt_node_verify. The verdict rests on vt_apply
// alone (every root, the receipts, gas and bloom are checked there), so
// vt_at leaves the last block of the chain it verified executed on the
// state, its writes open, and vt_settle keeps its receipts (vt_rx_save),
// seals its overlay (disk3: the stager's entry, ~0.1 us per write) and
// rewinds, at the next hook (val_glue.tl vg_dl_run and every hook that may
// read or execute on the state call it first, so after the vote went
// out) or at the next vt_* entry that reads the state. A seal that fails
// there (the open block gone) leaves the block without an overlay, and the
// next vt_at executes it again (vt_n_dsfail: never on a healthy node,
// tests/node/tlnet/verify_net.sh checks it).
var vt_ds_want: u64;
// TL_PIPE_VERIFY=1 (docs/engine/pipe_verify.md; xe/xe_glue.tl
// xpv_verify_want): 1 for one node_verify, whose last block's state root
// vt_at leaves to the glue (node/import.tl imp_v_post). That block is
// left open on the vt_ds path and not marked verified: the glue posts its
// root, seals it, builds the next view's block on it and only then
// compares the root and gives the verdict.
var vt_vr_want: u64;
unitless vt_vr_want "a 0/1 switch: leave the verified block's state root to the glue, not a root";
// The block whose verdict waits on that compare (the pending verdict):
// while vt_pv_on is On, vt_node_verify answers 2 for digest vt_pv_d, never
// 1 (its overlay is kept, so the executed-already shortcut would take it
// as verified), and node/propose.tl pr_at_parent takes it as the parent of
// the build the glue runs on it, and only that build.
machine VtPv {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var vt_pv_on: VtPv;
var vt_pv_d: [u8; 32];
@span(d32, 32) fn vt_pv_is(d32: u64) -> u64 {
    if vt_pv_on == VtPv.On && mem_eq(d32, bufaddr(vt_pv_d), 32) == 1 {
        return 1;
    }
    return 0;
}
// Open: block vt_ds_d executed on the state, not sealed yet (one at a time;
// vt_settle seals it).
machine VtDs {
    None, Open = 1;
    None -> Open;
    Open -> None;
}
var vt_ds: VtDs;
var vt_ds_d: [u8; 32];
var vt_ds_reached: u64;     // its imp_exec_reached (vt_rx_save)
var vt_ds_t: u64;           // when it was left open (us)
var vt_ds_us: u64;          // the last vt_settle's time
var vt_ds_gap: u64;         // its start less the time its block was left open (us)
var vt_ds_site: VtSite;        // the site that ran it (a VtSite)
var vt_ds_rx: u64;          // of its us: its receipts kept (vt_rx_save)
var vt_ds_sl: u64;          // and its seal (ovl_seal; disk3: the stager's entry)
var vt_n_ds: u64;           // seals deferred
var vt_n_dsfail: u64;       // of those, failed or dropped in vt_settle
// vt_settle's sites: node/val_glue.tl's hooks, then voter.tl's entries
enum VtSite {
    Dl = 1,         // val_glue.tl vg_dl_run (a hook not named below)
    Intake,     // node_intake
    Txin,       // node_tx_in
    Gossip,     // node_gossip_tx
    Dwtx,       // node_dw_tx
    Idle,       // node_idle
    Bound,      // node_boundary
    Sync,       // node_sync
    Syncc,      // node_sync_commit
    Stop,      // node_stop
    At,        // vt_at (a build, a re-execution)
    Verify,    // vt_node_verify
    Fin,       // vt_node_finalized
    Sload,     // val_glue.tl vgl_state_sload (the validator config's reads)
    Block,     // node_block
    Nverify,   // node_verify
    Propose,   // node_propose
    Final,     // node_finalized
}
var vt_ap_ntx: u64;         // vt_apply: the decoded block's transactions

// ---- checked access ----
// The checker proves this file (docs/ARCHITECTURE.md, "Checks on by
// default"). The calls into files that are still @legacy go through the
// one-line forwarders below, and the raw memory it reads through the
// accessors after them.

@halts("unreviewed") fn vtx_imp_seal(blk: u64) -> u64 { return imp_seal(blk); }
// Slot i's block (vt_raw / vt_len) as a span of its n bytes.
@trusted("vt_init maps VT_N + 1 buffers of VT_SLOTB bytes (nd_mmap, never unmapped) into vt_raw[i] and vt_tip_raw, setting vt_cap[i] and vt_tip_cap to VT_SLOTB (never assigned after); after it a buffer only moves between vt_raw[i], vt_tip_raw, vt_spare, the builder's vt_bld and the stream rebuild's vt_skb, which vt_init maps at VT_SLOTB too (vt_set_tip, vt_keep_slot, vt_keep_tip), so vt_raw[i] maps vt_cap[i] bytes; halts unless i < VT_N, vt_raw[i] != 0, n is vt_len[i] and n <= vt_cap[i]") @span(return, n) fn vt_rawb(i: u64, n: u64) -> u64 {
    if i >= VT_N || vt_raw[i] == 0 || n != vt_len[i] || n > vt_cap[i] {
        rt_fatal(70);
        return 0;
    }
    return vt_raw[i];
}
@span(d32, 32) fn vtx_ovl_has(d32: u64) -> u64 { return ovl_has(d32); }
fn vtx_ovl_open(d32: u64) -> u64 { return ovl_open(d32); }
@span(d32, 32) fn vtx_ovl_seal(d32: u64) -> u64 { return ovl_seal(d32); }
fn vtx_ovl_drop(d32: u64) -> u64 { return ovl_drop(d32); }
@span(d32, 32) fn vtx_ovl_commit(d32: u64) -> u64 { return ovl_commit(d32); }


// The decoder's pool (node/codec.tl's pv, po, pl): slot i of a decoded
// block is below POOL (halts otherwise, where the index would trap).
// (one checked index, vtx_pi, their one halt site)
@halts("unreviewed") @ensures(result == i && result < POOL) fn vtx_pi(i: u64) -> u64 {
    if i >= POOL { rt_fatal(70); return 0; }
    return i;
}
@halts("unreviewed") fn vtx_pv(i: u64) -> u64 {
    return pv[vtx_pi(i)];
}
@halts("unreviewed") fn vtx_po(i: u64) -> u64 {
    return po[vtx_pi(i)];
}
@halts("unreviewed") fn vtx_pl(i: u64) -> u64 {
    return pl[vtx_pi(i)];
}

// Every block buffer is mapped here, once, at its limit (static
// allocation, as TigerBeetle's: sized at start-up, nothing allocated once
// the node runs): each slot's VT_SLOTB bytes, the finalized tip's, and the
// receipts ring's VT_RXN entries (vt_rx_save). The mappings are lazy, so a
// buffer's pages are touched only as far as its largest block. Nothing
// grows past them: vt_node_block and vt_anchor refuse a block past
// VT_SLOTB (none decodes: node/vectors.tl RAW_CAP), so vt_keep_slot and
// vt_keep_tip always copy into these.
const VT_SLOTB = 134217728;     // a block's bytes at most (node/vectors.tl RAW_CAP)
@once fn vt_init() -> u64 {
    if vt_ready == 1 {
        return 0;
    }
    let s = 0;
    while s < VT_N fuel VT_N {
        if vt_cap[s] < VT_SLOTB {
            vt_raw[s] = nd_mmap(VT_SLOTB);
            vt_cap[s] = VT_SLOTB;
        }
        s = s + 1;
    }
    if vt_tip_cap < VT_SLOTB {
        vt_tip_raw = nd_mmap(VT_SLOTB);
        vt_tip_cap = VT_SLOTB;
    }
    // the builder's (vt_bld_buf) and the stream rebuild's (vt_skb_buf)
    vt_bld = nd_mmap(VT_SLOTB);
    vt_skb = nd_mmap(VT_SLOTB);
    // under xe's filer (TL_XE_FIN_W=1, before its fork: xe/xe_fin.tl
    // xfw_start) the entries are shared with it, so a committed block's job
    // names its entry instead of carrying its receipts (xfw_post)
    let sh = 0;
    if VT_RX == 1 && imp_env(bufaddr(vt_k_fw), 12, 1) == 1 {
        sh = 1;
    }
    let e = 0;
    while e < VT_RXN fuel VT_RXN {
        if vt_rx_cap[e] < VT_RXCAP {
            if sh == 1 {
                vt_rx_mem[e] = nd_mmap_shared(VT_RXCAP);
            } else {
                vt_rx_mem[e] = nd_mmap(VT_RXCAP);
            }
            vt_rx_cap[e] = VT_RXCAP;
        }
        e = e + 1;
    }
    if sh == 1 {
        vt_rx_pid = nd_getpid();
    }
    vt_ready = 1;
    return 0;
}

// The voter's world seam (tl0c/det.tl): its wall clock.
world voter_os { clock: vt_now_ms; }
// clock_gettime(CLOCK_REALTIME) into the 16-byte vt_ts, read back as ms.
@total fn vt_now_ms() -> Millis {
    syscall6(228, 0, bufaddr(vt_ts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(vt_ts)), 1000), load64(bufaddr(vt_ts) + 8) / 1000000);
}

@total @span(d32, 32) fn vt_find(d32: u64) -> u64 {
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] != VtSt.Empty && mem_eq(bufaddr(vt_dig) + i * 32, d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return VT_NONE;
}

@total fn vt_free_slot() -> u64 {
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] == VtSt.Empty {
            return i;
        }
        i = i + 1;
    }
    return VT_NONE;
}

// Every slot taken: frees the one holding the greatest height when that
// is above num and returns it, else VT_NONE (vt_node_block counts it in
// vt_used). A node far behind holds
// blocks near the network's tip (proposals, certificates' blocks) that
// it cannot commit yet; the blocks it commits next, from its tip up,
// must still fit. An evicted block is fetched again when it is wanted.
fn vt_evict(num: u64) -> u64 {
    let m = 0;
    let f = 0;          // m holds a slot
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] != VtSt.Empty && (f == 0 || vt_num[i] > vt_num[m]) {
            m = i;
            f = 1;
        }
        i = i + 1;
    }
    if f == 0 || vt_num[m] <= num {
        return VT_NONE;
    }
    let o = vt_occ_of(m);
    if o != 0 {
        vt_drop(o);
    }
    vt_n_evict = wadd(vt_n_evict, 1);
    return m;
}

// The n bytes at p that vt_decode reads: a slot's or the tip's buffer
// (vt_raw[s] / vt_tip_raw, which vt_keep_slot sized to hold vt_len[s] /
// vt_tip_len) or a caller's message buffer of n bytes.
@trusted("p is vt_raw[s] / vt_tip_raw with n = vt_len[s] / vt_tip_len (vt_keep_slot sized them), vt_raw[s] with n at most vt_cap[s] (vt_node_block, after vt_keep_slot sized it to n) or a caller's received message of n bytes; halts if [p, p + n) wraps") @span(return, n) fn vt_bytes(p: u64, n: u64) -> u64 { if n > VT_NONE - p { rt_fatal(70); } return p; }

// Decodes n bytes at p into pool slot 0 and seals it (imp_hash). 0 ok,
// RLP_E_* or ImpErr.UnavCap otherwise.
var vt_dec_seq: u64;               // vt_decode calls
@effect(decode) fn vt_decode(p: u64, n: u64) -> u64 {
    return vt_decode_s(p, n, 1);
}

// vt_decode without the seal (imp_hash left as it was) when seal is 0:
// node/propose.tl's pr_classify decodes each pool transaction inside a
// one-transaction block whose header nothing reads, and hashing that
// header was a keccak of ~600 bytes per transaction classified.
@effect(decode) fn vt_decode_s(p: u64, n: u64, seal: u64) -> u64 {
    vt_dec_seq = wadd(vt_dec_seq, 1);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(DEC_DEP, FieldKind.Struct, S_BLOCK, 0, vt_bytes(p, n), n);
    if e != 0 && cap_full != 0 {
        return ImpErr.UnavCap;
    }
    if e != 0 {
        return e;
    }
    if rd_end != wadd(p, n) {
        return RLP_E_LENGTH;
    }
    if seal == 1 {
        vtx_imp_seal(0);
    }
    return 0;
}

// The transaction of n bytes at p (a block's list item: a legacy list, a
// typed one as a string) decoded alone into the pool as a block's
// transaction (node/propose.tl pr_classify): its slot, else 0 (they do not
// decode whole).
@effect(decode) fn vt_decode_tx(p: u64, n: u64) -> u64 {
    vt_dec_seq = wadd(vt_dec_seq, 1);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let t = pool_alloc(1);
    if t >= POOL || dec_field(DEC_DEP, FieldKind.Tx, 0, t, vt_bytes(p, n), n) != 0 || rd_end != wadd(p, n) {
        return 0;
    }
    return t;
}

// The header alone of the n-byte block at p, decoded into pool slot 0 as
// its own struct (so slot 0 is the TempoHeader: fld(0, H_CTX) its consensus
// context), its bytes' span kept (vt_dh_p, vt_dh_n: the digest is their
// keccak, which is imp_seal's: dec_field takes canonical RLP only) and the
// transaction list's payload found by its header (vt_dh_to, vt_dh_tn),
// none of the transactions decoded. 0 ok, else an RLP_E_* or
// ImpErr.UnavCap. A block's body is checked when its import decodes it
// (vt_decode_kept): the callers are paths that do not need it, the
// already-executed block's context check (vt_node_verify) and a store
// replay's block read ahead (vt_node_block_ahead).
var vt_dh_p: u64;
var vt_dh_n: u64;
var vt_dh_to: u64;
var vt_dh_tn: u64;
@effect(decode) fn vt_decode_hdr(p: u64, n: u64) -> u64 {
    vt_dec_seq = wadd(vt_dec_seq, 1);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let q = vt_bytes(p, n);
    let lim = wadd(q, n);
    let e = rlp_list(q, lim);
    if e != 0 {
        return e;
    }
    if rd_end != lim {
        return RLP_E_LENGTH;
    }
    let bend = rd_end;
    let hp = rd_off;
    e = rlp_list(hp, bend);
    if e != 0 {
        return e;
    }
    let hn = wsub(rd_end, hp);
    let tp = rd_end;
    e = rlp_list(tp, bend);
    if e != 0 {
        return e;
    }
    vt_dh_to = rd_off;
    vt_dh_tn = rd_len;
    e = dec_field(DEC_DEP, FieldKind.Struct, S_HEADER, 0, mem_sl(q, n, wsub(hp, q), hn), hn);
    if e != 0 && cap_full != 0 {
        return ImpErr.UnavCap;
    }
    if e != 0 {
        return e;
    }
    if rd_end != wadd(hp, hn) {
        return RLP_E_LENGTH;
    }
    vt_dh_p = hp;
    vt_dh_n = hn;
    return 0;
}

// Mempool entry s as transaction k of a transactions root (node/propose.tl
// pr_root): its bytes (mempool.tl mp_raw, its EIP-2718 bytes) under key
// rlp(k) into the trie trie_begin opened; the trie's status. Here, not in
// mempool.tl, which builds without the node's interface and tries
// (tests/node/mempool).
fn vt_root_put(k: u64, s: u64) -> u64 {
    if s >= MP_N {
        return IfRes.Unavailable;
    }
    enc_init();
    enc_u64(k);
    let m = mp_len[s];
    let kl = wp;
    return trie_put(enc_at(0, kl), kl, mp_raw_of(s, m), m);
}

// The decode node/vpx.tl's vpx_hand made of a block at its arrival, kept
// for vt_apply (vt_decode_kept): pool slot 0 still holds it when no decode
// ran since, the pool's top is where the decode left it and its header
// seals to the block's digest again. The verification decoded every handed
// block twice (~10 ms a block of ~13k transactions on its thread).
var vt_dc_p: u64;
var vt_dc_n: u64;
var vt_dc_seq: u64;
var vt_dc_pn: u64;
@total fn vt_dc_arm(p: u64, n: u64) -> u64 {
    vt_dc_p = p;
    vt_dc_n = n;
    vt_dc_seq = vt_dec_seq;
    vt_dc_pn = pn;
    return 0;
}

// vt_decode of n bytes at p, the block of digest dig, or the decode
// vt_dc_arm kept of them.
@effect(decode) @span(dig, 32) fn vt_decode_kept(p: u64, n: u64, dig: u64) -> u64 {
    let kept = 0;
    if p != 0 && vt_dc_p == p && vt_dc_n == n && vt_dc_seq == vt_dec_seq && vt_dc_pn == pn {
        kept = 1;
    }
    vt_dc_p = 0;
    if kept == 1 {
        vtx_imp_seal(0);
        if mem_eq(bufaddr(imp_hash), dig, 32) == 1 {
            return 0;
        }
    }
    return vt_decode(p, n);
}

// The finalized tip's bytes are a slot's own (vt_set_tip: vt_tip_raw is
// vt_raw[vt_tip_sl1 - 1], no copy of the block) until that slot is kept
// again; the buffer the tip had before is then the spare (vt_spare),
// which the slot takes when it is kept again (vt_keep_slot)
// or the tip when it copies a block in (vt_keep_tip), so the VT_N + 1
// buffers stay VT_N + 1 (each VT_SLOTB bytes, as every cap).
var vt_tip_sl1: u64;               // the slot the tip's bytes are (+ 1), 0: its own buffer
var vt_spare: u64;                 // the buffer no one holds while vt_tip_sl1 != 0

// The streamed block's rebuild buffer (node/val_glue.tl vgb_bp_skbuild):
// one more buffer of VT_SLOTB bytes, which a slot keeping the block takes
// in exchange for its own as it takes the builder's (vt_keep_slot), so a
// follower's block is not copied again on arrival (1.2% of its consensus
// thread at 270k on n4, Dec 13 2026).
var vt_skb: u64;
@span(return, VT_SLOTB) fn vt_skb_buf() -> u64 {
    vt_init();
    return vt_xbuf(1);
}

// The builder's block buffer (xe/xe_pipe.tl xpp_buf): one more buffer of
// VT_SLOTB bytes, mapped with the others (vt_init). A block the
// builder wrote there is kept by swapping it with the slot's buffer
// (vt_keep_slot), not copied (~2.3 ms of each seal at ~32k transactions a
// block); the builder takes the buffer again at its next proposal
// (vt_bld_buf), so the bytes it sealed stay where it left them until then.
var vt_bld: u64;
// The builder's buffer (k 0, vt_bld_buf) or the stream rebuild's (k 1,
// vt_skb_buf).
@trusted("vt_init maps vt_bld and vt_skb as two more buffers of VT_SLOTB bytes each (nd_mmap, never unmapped, which halts rather than return 0), and both callers (vt_bld_buf, vt_skb_buf) run vt_init first; a buffer only moves between vt_raw[i], vt_tip_raw, vt_spare, vt_bld and vt_skb (vt_set_tip, vt_keep_slot, vt_keep_tip), so vt_bld and vt_skb each map VT_SLOTB bytes") @span(return, VT_SLOTB) fn vt_xbuf(k: u64) -> u64 {
    if k == 1 { return vt_skb; }
    return vt_bld;
}
@span(return, VT_SLOTB) fn vt_bld_buf() -> u64 {
    vt_init();
    return vt_xbuf(0);
}

// Copies n bytes at p into slot s's buffer (vt_raw, vt_cap), or the
// finalized tip's (vt_tip_raw, vt_tip_cap), which vt_init maps at
// VT_SLOTB, a block's bytes at most; returns the buffer (nothing to copy
// when p is that buffer already: vt_node_block's; nor when p is the
// builder's, vt_bld, which the slot takes in exchange for its own). Nothing grows on the
// block path: a block past VT_SLOTB (vt_node_block refuses one) is not
// copied, and p itself is returned.
// node/pipe_cand.tl's asynchronous keep (ppc_keep_start): while its
// writes read slot buffers, vt_io_fd is its io_uring + 1 and vt_io_n the
// completions that end them (0: none in flight). vt_keep_slot and
// vt_keep_tip, the one place a slot's or the tip's buffer is written or
// replaced, wait for them first: the bytes a write reads stay the block's
// until it completes.
var vt_io_fd: u64;
var vt_io_n: u64;
world voter_io { disk: vt_io_enter; }
@trusted("raw syscall: io_uring_enter(fd, 0, n, IORING_ENTER_GETEVENTS) with no signal mask: submits nothing, waits for n completions of node/pipe_cand.tl's ring; the kernel reads and writes no memory of this process but the ring mapping") fn vt_io_enter(fd: u64, n: u64) -> u64 {
    return syscall6(426, fd, 0, n, 1, 0, 0);
}
fn vt_io_quiesce() -> u64 {
    if vt_io_fd == 0 {
        return 0;
    }
    let k = 0;
    while k < 1048576 fuel 1048576 {
        let r = vt_io_enter(vt_io_fd - 1, vt_io_n);
        if slt(r, 0) == 0 {
            break;
        }
        if r != wsub(0, 4) && r != wsub(0, 11) && r != wsub(0, 16) {
            rt_fatal(70);
            return 0;
        }
        k = k + 1;
    }
    vt_io_fd = 0;
    return 0;
}

fn vt_keep_slot(s: u64, p: u64, n: u64) -> u64 {
    if s >= VT_N || n > VT_NONE - 64 {
        rt_fatal(70);
        return 0;
    }
    vt_init();
    vt_io_quiesce();
    mem_st64(bufaddr(vt_lgen), VT_N, s, wadd(mem_ld64(bufaddr(vt_lgen), VT_N, s), 1));
    if vt_tip_sl1 == s + 1 && vt_spare != 0 {
        // the tip keeps the slot's buffer (its bytes), the slot takes the
        // spare (there is one whenever vt_tip_sl1 is set: vt_set_tip)
        vt_raw[s] = vt_spare;
        vt_spare = 0;
        vt_tip_sl1 = 0;
    }
    if p != 0 && p == vt_raw[s] && n <= vt_cap[s] {
        return p;
    }
    if vt_cap[s] < n || vt_raw[s] == 0 {
        return p;               // never: n <= VT_SLOTB (vt_node_block)
    }
    if p != 0 && p == vt_bld {
        // the builder's buffer becomes the slot's, the slot's the builder's
        let t = vt_raw[s];
        vt_raw[s] = vt_bld;
        vt_bld = t;
        return vt_raw[s];
    }
    if p != 0 && p == vt_skb {
        // the rebuild's likewise (vt_skb_buf)
        let t2 = vt_raw[s];
        vt_raw[s] = vt_skb;
        vt_skb = t2;
        return vt_raw[s];
    }
    mem_copy(vt_raw[s], p, n);
    return vt_raw[s];
}

fn vt_keep_tip(p: u64, n: u64) -> u64 {
    if n > VT_NONE - 64 {
        rt_fatal(70);
        return 0;
    }
    vt_init();
    vt_io_quiesce();
    if vt_tip_sl1 != 0 && vt_spare != 0 {
        // the tip's bytes are a slot's: the tip takes the spare back
        vt_tip_raw = vt_spare;
        vt_spare = 0;
        vt_tip_sl1 = 0;
    }
    if vt_tip_cap < n || vt_tip_raw == 0 {
        return p;               // never: a kept block's n <= VT_SLOTB
    }
    mem_copy(vt_tip_raw, p, n);
    return vt_tip_raw;
}

// ---- hooks ----

@grant(decode) @span(digest, 32) fn vt_node_block(digest: u64, bytes: u64, len: Len) -> u64 {
    vt_init();
    vt_n_block = wadd(vt_n_block, 1);
    if len > VT_SLOTB {
        // past every slot's buffer: far over a block's RLP limit (PR_CAP),
        // so no node takes it; not kept, as a block that does not decode
        vt_n_baddig = wadd(vt_n_baddig, 1);
        return 0;
    }
    if vt_find(digest) != VT_NONE {
        return 0;
    }
    // the bytes go into the free slot vt_node_keep takes and are decoded
    // there, so node/vpx.tl vpx_hand and vt_apply keep the decode
    // (vt_decode_kept) instead of decoding the block again
    let b = bytes;
    let f = VT_NONE;
    if vt_used < VT_N {
        f = vt_free_slot();
    }
    if f < VT_N {
        b = vt_keep_slot(f, bytes, len);
    }
    // with xe's verify (src-tl/xe/xe_x3v.tl xe_vfy_lazy) its transactions
    // are kept as their bytes (codec.tl dec_lazy 1): the kernel copies the
    // leading hot run's raw bytes and the generic rest decodes each one
    // where it runs (exec_tx's dec_txl), so the arrival walks only their
    // headers instead of decoding every field of every transaction here
    let dl = dec_lazy;
    if xe_vfy_lazy() == 1 {
        dec_lazy = 1;
    }
    let de = vt_decode(b, len);
    dec_lazy = dl;
    if de != 0 || mem_eq(bufaddr(imp_hash), digest, 32) == 0 {
        vt_n_baddig = wadd(vt_n_baddig, 1);
        return 0;
    }
    if f < VT_N {
        vt_dc_arm(b, len);
    }
    let hdr = fld(0, 0);
    let r = vt_node_keep(digest, b, len, imp_u(hdr, I_NUMBER), imp_ms(hdr), vtx_po(fld(imp_inner(hdr), I_PARENT)));
    vt_vs_block();
    return r;
}

// vt_node_block for a block a store replay read ahead (node/val_glue.tl
// vg_sr_ahead: block h + 1, kept while h imports): its header alone is
// decoded (vt_decode_hdr: its number, time, parent and digest), its
// transactions are found by their RLP headers, hashed (keccak256_many,
// into a bank of vt_vs_hx that vt_vs_hints takes instead of hashing them
// again) and each posted to the sender workers (vs_post). Its import
// decodes it once (vt_apply's vt_decode: the full decode vt_node_block
// made here was lost to the parent's import anyway, 0.32 us a transaction
// on the bench box). Only without a live pool (a replay: every
// transaction posted); otherwise, or when its list does not scan, it is
// vt_node_block's.
var vt_ah_src: [u8; 2048];         // keccak256_many's arrays: VT_AHB words each
var vt_ah_len: [u8; 2048];
var vt_ah_dst: [u8; 2048];
var vt_ah_sp: [u64; 256];          // and each batch item's bytes (EIP-2718) and length
var vt_ah_sn: [u64; 256];
const VT_AHB = 256;
@grant(decode) @span(digest, 32, bytes, len) fn vt_node_block_ahead(digest: u64, bytes: u64, len: Len) -> u64 {
    vt_init();
    if vs_n == 0 || vt_vs_own() == 0 || len > VT_SLOTB || vt_used >= VT_N || (mp_on == MpWatch.On && mp_live != 0 && pr_ready == PrReady.Ready) {
        return vt_node_block(digest, bytes, len);
    }
    if vt_find(digest) != VT_NONE {
        vt_n_block = wadd(vt_n_block, 1);
        return 0;
    }
    let f = vt_free_slot();
    if f >= VT_N {
        return vt_node_block(digest, bytes, len);
    }
    let b = vt_bytes(vt_keep_slot(f, bytes, len), len);
    if vt_decode_hdr(b, len) != 0 {
        return vt_node_block(digest, b, len);
    }
    keccak256(mem_sl(b, len, wsub(vt_dh_p, b), vt_dh_n), vt_dh_n, bufaddr(imp_hash));
    if mem_eq(bufaddr(imp_hash), digest, 32) == 0 {
        return vt_node_block(digest, b, len);
    }
    let t0 = imp_now_us();
    // the transactions: hashed and posted a batch at a time
    let bk = vt_vs_w % VT_VSB;
    vt_vs_w = wadd(vt_vs_w, 1);
    vt_vs_nb[bk] = 0;
    vt_vs_hk[bk] = 0;
    let q = vt_dh_to;
    let tend = wadd(vt_dh_to, vt_dh_tn);
    let k = 0;
    let np = 0;
    let bad = 0;
    let it = 0;
    while q < tend && bad == 0 && it < 257 fuel 257 {     // 256 batches: IMP_MAX_TX
        it = it + 1;
        let k0 = k;
        let m = 0;
        while q < tend && m < VT_AHB && bad == 0 fuel VT_AHB {
            if k >= IMP_MAX_TX || q < b || tend > wadd(b, len) {
                bad = 1;
                break;
            }
            let rem = wsub(tend, q);
            let qq = mem_sl(b, len, wsub(q, b), rem);
            if rlp_hdr(qq, wadd(qq, rem)) != 0 {
                bad = 1;
                break;
            }
            let sp = q;                 // a legacy transaction: its list
            let sn = wsub(rd_end, q);
            if rd_list == 0 {
                sp = rd_off;            // a typed one: its string's payload
                sn = wsub(rd_end, rd_off);
            }
            q = rd_end;
            vt_ah_sp[m] = sp;
            vt_ah_sn[m] = sn;
            mem_st64(bufaddr(vt_ah_src), VT_AHB, m, sp);
            mem_st64(bufaddr(vt_ah_len), VT_AHB, m, sn);
            mem_st64(bufaddr(vt_ah_dst), VT_AHB, m, vt_vs_hxp(bk, k));
            m = m + 1;
            k = k + 1;
        }
        if bad == 1 {
            break;
        }
        if m > 0 {
            keccak256_many(m, bufaddr(vt_ah_src), bufaddr(vt_ah_len), bufaddr(vt_ah_dst));
        }
        let j = 0;
        while j < m && j < VT_AHB fuel VT_AHB {
            let kk = wadd(k0, j);
            vt_vs_jset(bk, kk, 0);
            let sn = vt_ah_sn[j];
            if sn > 0 && sn <= VS_MAXB {
                let sm = sn % (VS_MAXB + 1);    // sn (at most VS_MAXB), bounded for the checker
                let src = mem_sl(b, len, wsub(vt_ah_sp[j], b), sm);
                let hp = vt_vs_hxp(bk, kk);
                let p1 = vs_post(hp, src, sm);
                vt_vs_jset(bk, kk, p1);
                if p1 != 0 {
                    np = wadd(np, 1);
                }
            }
            j = j + 1;
        }
    }
    vs_wake();
    if bad == 1 || k == 0 {
        vt_vs_prep = wsub(imp_now_us(), t0);
        return vt_node_block(digest, b, len);
    }
    let r = vt_node_keep(digest, b, len, imp_u(0, I_NUMBER), imp_ms(0), vtx_po(fld(imp_inner(0), I_PARENT)));
    vt_n_block = wadd(vt_n_block, 1);
    vt_n_ahead = wadd(vt_n_ahead, 1);
    mem_copy(mem_sl(bufaddr(vt_vs_d), 128, 32 * bk, 32), bufaddr(imp_hash), 32);
    vt_vs_nb[bk] = k;
    vt_vs_hk[bk] = k;
    vt_vs_np = np;
    vt_vs_prep = wsub(imp_now_us(), t0);
    return r;
}

// At a kept block's arrival (vt_node_block, its decode in pool slot 0):
// hashes its transactions (mempool.tl mp_txh, kept for its hints and its
// finalization) and posts each one neither the pool nor the sender cache
// knows to the sender workers (vs_post), so its sender is recovered off
// this thread while the block waits for node_verify and its body is
// checked; vt_mp_hints takes the senders (vs_take).
const VT_VS_WAIT_US = 8000;        // vt_mp_hints waits at most this long for them
// VT_VSB blocks' jobs at once (a bank each, reused round-robin), so a block
// that arrives before its parent is imported (the next height while this
// one verifies, a replay's block posted ahead) does not take the parent's
const VT_VSB = 4;
var vt_vs_jp: [u64; 262144];       // bank b's transaction k at b * IMP_MAX_TX + k: its job's position + 1, 0 none
var vt_vs_d: [u8; 128];            // the block bank b is for, at 32 b
var vt_vs_nb: [u64; 4];            // and its transactions (0: none)
var vt_vs_hk: [u64; 4];            // the transactions whose hashes bank b holds in vt_vs_hx (0: none)
var vt_vs_hx: [u8; 8388608];       // bank b's transaction k's hash at 32 (b * IMP_MAX_TX + k)
var vt_vs_w: u64;                  // banks taken (the next one: vt_vs_w % VT_VSB)
var vt_vs_np: u64;                 // the last block's: jobs posted (node/val_glue.tl's vx line)
var vt_vs_prep: u64;               // and vt_vs_block's time
var vt_vs_took: u64;               // the last hints': senders taken from the workers
var vt_vs_late: u64;               // jobs not done by the deadline
var vt_vs_wus: u64;                // and the time spent waiting for jobs

// --- the sender workers ---
// A peer's block carries transactions this validator never pooled (17-34%
// of a 13,400-transaction block on 4 AWS validators); execution recovered
// each of those senders on this thread, ~2,300-3,500 a block, ~30 ms
// between the block's arrival and its verdict. vt_vs_start forks vs_n
// workers (TL_VSW, default half the CPUs, at most VS_MAXW) over a shared
// ring of VS_N jobs: vt_vs_block posts the bytes of each missing
// transaction (vs_post), worker w takes positions w, w + vs_n, ... in
// batches of up to VS_B, decodes each one alone (vt_decode_tx) and
// recovers its sender (recover_sender, queued: crypto/hooks.tl srq_arm,
// one srq_flush a batch), and sleeps on the ring's wake word (futex)
// between blocks. vs_take gives a done job's sender when the job still
// holds the transaction's hash; the job's bytes are the ones that hash
// names, copied from the block. A job not done by the caller's deadline,
// or whose recovery failed, is left to execution, which recovers (and
// rejects) it as before. Job layout: 0 posted (position + 1), 8 done
// (position + 1, stored only by the job's worker: a reused slot's word
// still names the earlier job until then, which vs_take and vs_post's reuse
// check never take for this one), 16 the item's length, 24 the code (IF_*), 32 the sender
// (20), 64 the transaction's hash (32), VS_XK the sender's keys-cache entry
// and VS_XK2 the TIP-20 transfer recipient's (xe/xe_idx.tl xic_make: the
// hashes xi_fill would make on the address's first sight, made here with
// TL_XK=1, the default; vs_take and vs_peek hand them to xic_put), from
// VS_ITEM the transaction as a block's list item (a typed one inside its
// string header).
const VS_N = 65536;                // three blocks of ~21,000 (one verifying, one posted ahead, one arriving)
const VS_JOB = 1024;
const VS_XK = 96;                  // XIC_E bytes
const VS_XK2 = 224;                // VS_XK + XIC_E
const VS_RC = 352;                 // VS_XK2 + XIC_E: the replay-cache entry (xe/xe_idx.tl XRC_E bytes)
const VS_ITEM = 512;               // VS_RC + XRC_E
const VS_MAXB = 509;               // VS_JOB - VS_ITEM - 3: its bytes after a 3-byte header
const VS_ROOM = 512;               // VS_JOB - VS_ITEM: a job's bytes from VS_ITEM
const VS_RING = 67112960;          // VS_N * VS_JOB + 4096: the ring, then the wake word
const VS_MAXW = 32;
const VS_B = 64;
var vs_k: [u8; 8] = "TL_VSW=";
var vs_xk_k: [u8; 8] = "TL_XK=";
var vs_xk: u64;                    // 1: the workers make each sender's keys-cache entry (TL_XK, default 1)
var vs_ring: u64;                  // the shared ring (nd_mmap_shared)
var vs_n: u64;                     // workers (0: none, nothing posted)
var vs_ppid: u64;                  // the process that posts (forked them)
var vs_p: u64;                     // next position to post at
var vs_pos: [u64; VS_B];           // a worker's batch: queue position + 1
var vt_n_vsw_post: u64;            // jobs posted
var vt_n_vsw_take: u64;            // senders taken
var vt_n_vsw_full: u64;            // not posted: the ring's job still with its worker
var vt_n_vsw_late: u64;            // not taken: not done by the deadline
var vt_n_vsw_wus: u64;             // time vs_take waited for jobs (us)
var vt_n_vshx: u64;                // blocks whose hashes came from their bank (vt_vs_hx_use)
var vt_n_vsskip: u64;              // streamed blocks vt_vs_block posted nothing for
var vt_n_ahead: u64;               // blocks kept ahead with their header alone decoded (vt_node_block_ahead)

// The job at ring position p, and the wake word. Budgets (@insns): today's
// static bounds, ratchets that only go down (target: the mem_sl call's).
@insns(61) @halts("unreviewed") @span(return, VS_JOB) fn vs_job(p: u64) -> u64 {
    if vs_ring == 0 {
        rt_fatal(93);
    }
    return mem_sl(vs_ring, VS_RING, (p % VS_N) * VS_JOB, VS_JOB);
}
@insns(59) @halts("unreviewed") @span(return, 8) fn vs_wakew() -> u64 {
    if vs_ring == 0 {
        rt_fatal(93);
    }
    return mem_sl(vs_ring, VS_RING, VS_N * VS_JOB, 8);
}

// Forks the workers (TL_VSW of them; unset: half this process's CPUs, at
// least 1), once, from the validator's process: how many, 0 when none.
fn vt_vs_start() -> u64 {
    if vs_n != 0 || vs_ring != 0 {
        return 0;
    }
    // half the CPUs, 1 to 32 (lib/layout.tl)
    let n = ly_use(LY_VSW, imp_env(bufaddr(vs_k), 7, ly_count(LY_VSW)));     // TL_VSW=0: none
    if n == 0 {
        return 0;
    }
    if n > VS_MAXW {
        n = VS_MAXW;
    }
    vs_xk = imp_env(bufaddr(vs_xk_k), 6, 1);
    vs_ring = nd_mmap_shared(VS_RING);
    vs_ppid = nd_getpid();
    let w = 0;
    while w < n fuel VS_MAXW {
        let pid = nd_fork();
        if pid == 0 {
            ly_child();
            vs_worker(w, n, imp_pdeath_lfd(vs_ppid));
        }
        if pid > 18446744073709547520 {
            return 0;                // a worker short: its positions would go unserved; post none
        }
        w = w + 1;
    }
    vs_n = n;
    return n;
}

// Worker w of n: recovers the senders of its positions' jobs until the
// validator exits.
@run(report) @grant(decode) fn vs_worker(w: u64, n: u64, armed: PdArmed) -> ! {
    let p = w;
    let idle = 0;
    let live = 1;
    while n > 0 && live == 1 fuel 18446744073709551615 {
        let g = load64(vs_wakew());
        if load64(vs_job(p)) != wadd(p, 1) {
            imp_px_futex(vs_wakew(), 0, g, 50000000);   // 50 ms, then the parent check
            idle = wadd(idle, 1);
            if idle % 64 == 0 && nd_getppid() != vs_ppid {
                live = 0;                // the validator is gone: exit below
            }
        } else {
            idle = 0;
            let m = 0;
            let q = p;
            while m < VS_B && load64(vs_job(q)) == wadd(q, 1) fuel VS_B {
                let j = vs_job(q);
                vs_pos[m] = 0;
                let pos = srq_arm(mem_sl(j, VS_JOB, 32, 20));
                let rc = vs_one(j);
                srq_disarm();
                if srq_n > pos && pos < 256 {
                    vs_pos[m] = pos + 1;
                } else {
                    store64(j + 24, rc);
                }
                m = m + 1;
                q = wadd(q, n);
            }
            srq_flush();
            let k = 0;
            q = p;
            while k < m && k < VS_B fuel VS_B {
                let jk = vs_job(q);
                let qp = vs_pos[k];
                if qp != 0 && qp <= 256 {
                    store64(jk + 24, srq_rc[qp - 1]);
                }
                store8(jk + VS_XK + 20, 0);
                store8(jk + VS_XK2 + 20, 0);
                store8(jk + VS_RC + 84, 0);
                if load64(jk + 24) != IfRes.Ok {
                    store8(jk + VS_XK + 20, 0);  // no sender: no entries
                } else if vs_xk == 1 {
                    xic_make(mem_sl(jk, VS_JOB, 32, 20), mem_sl(jk, VS_JOB, VS_XK, XIC_E));
                    vs_recip_xk(jk);
                    vs_rc_make(jk);
                }
                store64(jk + 8, wadd(q, 1));
                k = k + 1;
                q = wadd(q, n);
            }
            p = q;
        }
    }
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Worker: job j's VS_XK2 entry for the recipient of the TIP-20 transfer
// its bytes hold (the 20 bytes after transfer's selector 0xa9059cbb or
// transferWithMemo's 0x95777d59 and 12 zero bytes, its first such run): 1,
// or 0 when none. Any 20 bytes would do: an entry names its address, and
// its hashes are that address's, so a wrong pick is only a cache miss.
@span(j, VS_JOB) fn vs_recip_xk(j: u64) -> u64 {
    let len = load64(j + 16);
    if len < 36 || len > VS_JOB - VS_ITEM {
        return 0;
    }
    let it = mem_sl(j, VS_JOB, VS_ITEM, VS_JOB - VS_ITEM);
    let o = 0;
    while o < len && len - o >= 36 fuel 1024 {
        let w = mem_sl(it, VS_JOB - VS_ITEM, o, 36);
        let c = load8(w);
        if (c == 0xa9 && load8(w + 1) == 0x05 && load8(w + 2) == 0x9c && load8(w + 3) == 0xbb) || (c == 0x95 && load8(w + 1) == 0x77 && load8(w + 2) == 0x7d && load8(w + 3) == 0x59) {
            if load64(w + 4) == 0 && load8(w + 12) == 0 && load8(w + 13) == 0 && load8(w + 14) == 0 && load8(w + 15) == 0 {
                xic_make(mem_sl(w, 36, 16, 20), mem_sl(j, VS_JOB, VS_XK2, XIC_E));
                return 1;
            }
        }
        o = o + 1;
    }
    return 0;
}

// Worker: job j's transaction decoded alone and its sender recovered into
// the job (or queued, srq_arm): recover_sender's code, 2 when it does not
// decode.
@grant(decode) @span(j, VS_JOB) fn vs_one(j: u64) -> u64 {
    let len = load64(j + 16);
    if len == 0 || len > VS_JOB - VS_ITEM {
        return 2;
    }
    let t = vt_decode_tx(mem_sl(j, VS_JOB, VS_ITEM, len), len);
    if t == 0 {
        return 2;
    }
    let rc = recover_sender(t, mem_sl(j, VS_JOB, 32, 20));
    store64(j + VS_RC + 88, 0);
    if vs_xk == 1 {
        vs_rc_keep(j, t, len);
    }
    return rc;
}

// Worker, after recover_sender over job j's transaction t (len bytes):
// the signing payload it hashed (tx_sigenc's, still at wb) kept past the
// transaction's bytes, and its signature's r and s in the job's replay-cache
// entry, for vs_rc_make once the sender is known. Only a 0x76 transaction
// with a 65-byte signature (a primitive secp256k1 one: x3_prep's hot shape)
// whose payload hashes to the signing hash and fits: 1, else 0.
var vs_rch: [u8; 32];
unitless vs_rc_keep.len "a byte count the caller bounds by VS_ROOM: the job slot arithmetic below mixes it with VS_* offsets";
@grant(decode) @span(j, VS_JOB) @pre(len <= VS_ROOM) fn vs_rc_keep(j: u64, t: u64, len: u64) -> u64 {
    if wb == 0 || TxType(pool_o(t)) != TxType.Tempo {
        return 0;
    }
    let f = fld(pool_v(t), T_SIG);
    let n = pool_l(f);
    if n != 65 {
        return 0;
    }
    let pn = wp;
    let room = VS_JOB - VS_ITEM - len;
    if pn == 0 || pn > ENC_CAP || room < 20 || pn > room - 20 {
        return 0;
    }
    let a = pool_span(f, n);
    hd_copy(mem_sl(j, VS_JOB, VS_RC, 32), a, 32);
    hd_copy(mem_sl(j, VS_JOB, VS_RC + 32, 32), mem_sl(a, 65, 32, 32), 32);
    let sc = mem_sl(j, VS_JOB, VS_ITEM + len, pn);
    mem_copy(sc, mem_sl(wb, ENC_CAP, 0, pn), pn);
    keccak256(sc, pn, bufaddr(vs_rch));
    if mem_eq(bufaddr(vs_rch), bufaddr(sh_hash), 32) == 0 {
        return 0;
    }
    store64(j + VS_RC + 88, pn);
    return 1;
}

// Worker: job j's replay-cache entry (xe/xe_idx.tl xrc_make) from the
// payload vs_rc_keep kept and the sender recovered: 1, or 0 when none kept.
@span(j, VS_JOB) fn vs_rc_make(j: u64) -> u64 {
    let pn = load64(j + VS_RC + 88);
    let len = load64(j + 16);
    if pn == 0 || pn > VS_ROOM || len > VS_ROOM {
        return 0;
    }
    let n2 = pn + 20;
    let room = VS_ROOM - len;
    if n2 > room {
        return 0;
    }
    let sc = mem_sl(j, VS_JOB, VS_ITEM + len, n2);
    hd_copy(mem_sl(sc, n2, pn, 20), mem_sl(j, VS_JOB, 32, 20), 20);
    xrc_make(mem_sl(j, VS_JOB, VS_RC, XRC_E), sc, n2);
    return 1;
}

// Posts the n bytes at src (a transaction's EIP-2718 bytes, its hash h32)
// to the workers: its position + 1, 0 when not posted (no workers, too
// long, or the ring's job still with its worker).
@span(h32, 32, src, n) fn vs_post(h32: u64, src: u64, n: u64) -> u64 {
    if vs_n == 0 || n == 0 || n > VS_MAXB {
        return 0;
    }
    let p = vs_p;
    let j = vs_job(p);
    if p >= VS_N && load64(j + 8) != wadd(p - VS_N, 1) {
        vt_n_vsw_full = wadd(vt_n_vsw_full, 1);
        return 0;
    }
    // as a block's list item: a legacy one is its own list, a typed one
    // (its type byte below 0x80) goes inside a string header
    let it = mem_sl(j, VS_JOB, VS_ITEM, VS_JOB - VS_ITEM);
    let hl = 0;
    if load8(src) < 192 {
        if n < 56 {
            store8(it, 128 + n);
            hl = 1;
        } else if n < 256 {
            store8(it, 184);
            store8(it + 1, n);
            hl = 2;
        } else {
            store8(it, 185);
            store8(it + 1, n / 256);
            store8(it + 2, n % 256);
            hl = 3;
        }
    }
    mem_copy(it + hl, src, n);
    store64(j + 16, hl + n);
    store64(j + 24, 2);
    mem_copy(mem_sl(j, VS_JOB, 64, 32), h32, 32);
    store64(j, wadd(p, 1));          // posted last
    vs_p = wadd(p, 1);
    vt_n_vsw_post = wadd(vt_n_vsw_post, 1);
    if vs_p % 32 == 0 {
        vs_wake();                   // the workers start while the rest are posted
    }
    return vs_p;
}

// Wakes the workers sleeping on the wake word. Budget: today's static
// bound, ratchets down (target: the futex call's).
@insns(107) fn vs_wake() -> u64 {
    if vs_n == 0 {
        return 0;
    }
    let w = vs_wakew();
    store64(w, wadd(load64(w), 1));
    imp_px_futex(w, 1, 2147483647, 0);
    return 0;
}

// Prefetches the keys-cache slots of the job VS_XPF positions after p1 - 1
// when its worker is done with it (xe_idx.tl xic_pf).
const VS_XPF = 8;
fn vs_xic_ahead(p1: u64) -> u64 {
    let q = wadd(p1, VS_XPF);
    if q == 0 || q > vs_p {
        return 0;
    }
    let j = vs_job(q - 1);
    if load64(j + 8) != q {
        return 0;
    }
    xic_pf(mem_sl(j, VS_JOB, VS_XK, XIC_E));
    xic_pf(mem_sl(j, VS_JOB, VS_XK2, XIC_E));
    xrc_pf(mem_sl(j, VS_JOB, VS_RC, XRC_E));
    return 1;
}

// The sender of the job at position p1 - 1 (vs_post's) into out20 when the
// job still holds the transaction with hash h32 and its recovery
// succeeded: 1, else 0. Waits for the job until imp_now_us() reaches until
// (0 when it was not done by then).
@span(h32, 32, out20, 20) fn vs_take(p1: u64, h32: u64, out20: u64, until: u64) -> u64 {
    if vs_n == 0 || p1 == 0 || p1 > vs_p || wadd(p1, VS_N) <= vs_p {
        return 0;
    }
    let j = vs_job(p1 - 1);
    if load64(j) != p1 || mem_eq(mem_sl(j, VS_JOB, 64, 32), h32, 32) == 0 {
        return 0;
    }
    if load64(j + 8) != p1 {
        let t0 = imp_now_us();
        let t = t0;
        while load64(j + 8) != p1 && t < until fuel 18446744073709551615 {
            t = imp_now_us();
        }
        vt_n_vsw_wus = wadd(vt_n_vsw_wus, wsub(t, t0));
        if load64(j + 8) != p1 {
            vt_n_vsw_late = wadd(vt_n_vsw_late, 1);
            return 0;
        }
    }
    if load64(j + 24) != IfRes.Ok {
        return 0;
    }
    mem_copy(out20, mem_sl(j, VS_JOB, 32, 20), 20);
    vs_xic_ahead(p1);
    xic_put(mem_sl(j, VS_JOB, VS_XK, XIC_E));
    xic_put(mem_sl(j, VS_JOB, VS_XK2, XIC_E));
    xrc_put(mem_sl(j, VS_JOB, VS_RC, XRC_E));
    vt_n_vsw_take = wadd(vt_n_vsw_take, 1);
    return 1;
}

// The job at position p1 - 1 for the transaction of hash h32, without
// waiting: 0 still with its worker, 1 done with a sender (copied to out20),
// 2 none (no job, reused by now, or its recovery failed).
@span(h32, 32, out20, 20) fn vs_peek(p1: u64, h32: u64, out20: u64) -> u64 {
    if vs_n == 0 || p1 == 0 || p1 > vs_p || wadd(p1, VS_N) <= vs_p {
        return 2;
    }
    let j = vs_job(p1 - 1);
    if load64(j) != p1 || mem_eq(mem_sl(j, VS_JOB, 64, 32), h32, 32) == 0 {
        return 2;
    }
    if load64(j + 8) != p1 {
        return 0;
    }
    if load64(j + 24) != IfRes.Ok {
        return 2;
    }
    mem_copy(out20, mem_sl(j, VS_JOB, 32, 20), 20);
    vs_xic_ahead(p1);
    xic_put(mem_sl(j, VS_JOB, VS_XK, XIC_E));
    xic_put(mem_sl(j, VS_JOB, VS_XK2, XIC_E));
    xrc_put(mem_sl(j, VS_JOB, VS_RC, XRC_E));
    vt_n_vsw_take = wadd(vt_n_vsw_take, 1);
    return 1;
}


// --- the transactions root's worker (TL_VTR) ---
// A peer block's transactions root (import.tl imp_body: imp_list_root, a
// trie of every transaction's bytes) cost the verifying thread ~0.5 us a
// transaction before execution started. With TL_VTR=1 (the default;
// TL_VTR=0 keeps it inline) vt_vtr_start forks
// one worker beside the sender workers; vt_apply copies the block's bytes
// into the worker's shared region (vtr_post: one copy, ~0.02 us a
// transaction), and imp_body leaves the root to it (imp_txr_defer); the
// worker decodes the block itself (vt_decode_s, its own pool) and roots it
// with the same imp_list_root while this thread recovers senders and
// executes. After imp_execute vtr_finish takes the answer and compares it
// with the header's root (imp_txr_want): a mismatch refuses the block
// (ImpErr.TxRoot) before xe_vfy_end and imp_advance, as the inline check
// did before execution. A worker that died or did not decode the block
// leaves the root to this thread then (imp_list_root on the block, still
// pool slot 0). TL_VTR=2: as 1, and this thread roots it too, a difference
// refusing the block (vt_vtr_bad). Blocks of fewer than VTR_MIN transactions keep the inline
// root. Region: 0 the request (its sequence number, the futex word), 8 the
// answer's sequence number, 16 the block's length, 24 the answer's code
// (0 rooted), 32 the root, 64 the request's hash flag (1: the
// transactions' hashes wanted too, vtr_post_at's hx), 72 the hashes given
// (their count, 0 none), from VTR_DATA the block's bytes, from VTR_HX the
// hashes (mempool.tl mp_txh's, 32 bytes each).
const VTR_DATA = 4096;
const VTR_HX = 134221824;          // VTR_DATA + VT_SLOTB
const VTR_SH = 136318976;          // VTR_HX + MP_HXBYTES
const VTR_MIN = 64;
var vtr_k: [u8; 8] = "TL_VTR=";
var vtr_mode: u64;                 // TL_VTR (0: off)
var vtr_sh: u64;                   // the shared region (0: no worker)
var vtr_pid: u64;
// TL_VTR read once (vt_vtr_start): Unread until then.
machine VtrRead {
    Unread, Read = 1;
    Unread -> Read;
}
var vtr_read: VtrRead;
var vtr_q: u64;                    // the last request's sequence number
var vt_vtr_n: u64;                 // blocks the worker rooted
var vt_vtr_l: u64;                 // blocks posted that this thread rooted after (worker gone or failed)
var vt_vtr_bad: u64;               // TL_VTR=2: blocks whose two roots differed
var vt_vtr_wus: u64;               // the last block's wait for the answer (us)

// The region's n bytes at o: the one halt site of its readers.
@halts("unreviewed") @span(return, n) fn vtr_sl(o: u64, n: u64) -> u64 {
    if vtr_sh == 0 {
        rt_fatal(93);
    }
    return mem_sl(vtr_sh, VTR_SH, o, n);
}
@halts("unreviewed") @span(return, 8) fn vtr_w(o: u64) -> u64 {
    return vtr_sl(o, 8);
}

// The region's first n bytes of the block, and its root.
@halts("unreviewed") @span(return, n) fn vtr_data(n: u64) -> u64 {
    return vtr_sl(VTR_DATA, n);
}
@halts("unreviewed") @span(return, 32) fn vtr_root() -> u64 {
    return vtr_sl(32, 32);
}

// Forks the worker (TL_VTR unset or nonzero), once: 1 when it runs, else 0.
fn vt_vtr_start() -> u64 {
    if vtr_sh != 0 || vtr_read == VtrRead.Read {
        return 0;
    }
    vtr_read = VtrRead.Read;
    let m = imp_env(bufaddr(vtr_k), 7, 1);
    if m == 0 {
        return 0;
    }
    vtr_sh = nd_mmap_shared(VTR_SH);
    store64(vtr_w(0), 0);
    store64(vtr_w(8), 0);
    let me = nd_getpid();
    let pid = nd_fork();
    if pid == 0 {
        ly_child();
        vtr_worker(me, imp_pdeath_lfd(me));
    }
    if pid > 18446744073709547520 {
        vtr_sh = 0;
        return 0;
    }
    vtr_pid = pid;
    vtr_mode = m;
    return 1;
}

// The worker: each request's block decoded and its transactions rooted,
// until the validator exits.
@run(report) @grant(decode) fn vtr_worker(pp: u64, armed: PdArmed) -> ! {
    let done = 0;
    let idle = 0;
    let live = 1;
    while live == 1 fuel 18446744073709551615 {
        let q = load64(vtr_w(0));
        if q == done {
            imp_px_futex(vtr_w(0), 0, q, 50000000);    // 50 ms, then the parent check
            idle = wadd(idle, 1);
            if idle % 64 == 0 && nd_getppid() != pp {
                live = 0;                // the validator is gone: exit below
            }
        } else {
            idle = 0;
            let n = load64(vtr_w(16));
            let rc = 1;
            if n > 0 && n <= VT_SLOTB {
                if vt_decode_s(vtr_data(n), n, 0) == 0 {
                    let txs = fld(0, B_TXS);
                    if pool_l(txs) > 0 {
                        if imp_list_root(txs, 1, vtr_root()) == IfRes.Ok {
                            rc = 0;
                        } else {
                            rc = 1;          // this thread roots it (vtr_finish)
                        }
                    }
                }
            }
            store64(vtr_w(72), 0);
            if rc == 0 && load64(vtr_w(64)) == 1 {
                vtr_hashes();
            }
            store64(vtr_w(24), rc);
            store64(vtr_w(8), q);        // answered last
            imp_px_futex(vtr_w(8), 1, 2147483647, 0);
            done = q;
        }
    }
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// In the worker, its decoded block's transaction hashes (mempool.tl
// mp_txh, into its own copy of the ring) copied to VTR_HX, their count at
// 72 (left 0 when they do not fit).
@grant(decode) fn vtr_hashes() -> u64 {
    let n = pool_l(fld(0, B_TXS));
    if n == 0 || n > MP_HXN {
        return 0;
    }
    if mp_txh(0) != n {
        return 0;
    }
    mem_copy(vtr_sl(VTR_HX, n * 32), mp_hxw(n * 32), n * 32);
    store64(vtr_w(72), n);
    return 0;
}

// The hashes of the block the worker answered last (vtr_hq: the request
// that asked for them, after vtr_finish took it), as the current slot of
// mempool.tl's ring keyed to digest d32: 1, else 0 (none, another
// request's, or not n).
var vtr_hq: u64;
@span(d32, 32) fn vtr_hx_use(d32: u64, n: u64) -> u64 {
    if vtr_sh == 0 || vtr_hq == 0 || n == 0 || n > MP_HXN {
        return 0;
    }
    let q = vtr_hq;
    vtr_hq = 0;
    if load64(vtr_w(8)) != q || load64(vtr_w(24)) != 0 || load64(vtr_w(72)) != n {
        return 0;
    }
    mp_hx_open();
    mem_copy(mp_hxw(n * 32), vtr_sl(VTR_HX, n * 32), n * 32);
    mp_hx_set(d32, n);
    vt_n_vtrhx = wadd(vt_n_vtrhx, 1);
    return 1;
}
var vt_n_vtrhx: u64;               // streamed blocks marked from the worker's hashes

// 1 when the worker is still running (not reaped as dead), else 0 and the
// worker forgotten.
fn vtr_alive() -> u64 {
    if vtr_sh == 0 {
        return 0;
    }
    if imp_px_wait4(vtr_pid, 1) == vtr_pid {     // WNOHANG: it exited
        vtr_sh = 0;
        return 0;
    }
    return 1;
}

// Waits until the worker answered request q (or died): 1 answered, 0 not.
fn vtr_wait(q: u64) -> u64 {
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        if vtr_sh == 0 {
            return 0;
        }
        let d = load64(vtr_w(8));
        if d == q {
            return 1;
        }
        if it > 256 {
            imp_px_futex(vtr_w(8), 0, d, 1000000);     // 1 ms, then the worker checked every 8th
            if it % 8 == 0 && vtr_alive() == 0 {
                return 0;
            }
        }
        it = it + 1;
    }
    return 0;
}

// Slot s's block (decoded in pool slot 0, n transactions) posted to the
// worker: its request's sequence number, 0 when not posted (no worker, a
// small block). The last request is answered first, so its bytes are not
// overwritten under the worker.
fn vtr_post(s: VtLink, n: u64) -> u64 {
    return vtr_post_at(s, n, 0);
}
// vtr_post for any slot s holding a block's bytes (node/val_glue.tl
// vg_sv_take's streamed block, not a VtLink of vt_path's chain); hx 1
// asks for its transactions' hashes too (vtr_hx_use).
fn vtr_post_at(s: u64, n: u64, hx: u64) -> u64 {
    if vtr_sh == 0 || s >= VT_N || n < VTR_MIN {
        return 0;
    }
    let len = vt_len[s];
    if len == 0 || len > VT_SLOTB || vt_raw[s] == 0 {
        return 0;
    }
    if vtr_q != 0 && vtr_wait(vtr_q) == 0 {
        return 0;
    }
    mem_copy(vtr_data(len), vt_bytes(vt_raw[s], len), len);
    store64(vtr_w(16), len);
    store64(vtr_w(64), hx & 1);
    let q = wadd(vtr_q, 1);
    if q == 0 {
        q = 1;
    }
    vtr_q = q;
    store64(vtr_w(0), q);            // the bytes and length before the request
    imp_px_futex(vtr_w(0), 1, 2147483647, 0);
    return q;
}

// After imp_execute of a block whose root imp_body left to the worker
// (request q): 0 when the worker's root (or, the worker gone or failed,
// this thread's) is the header's (imp_txr_want), else ImpErr.TxRoot.
fn vtr_finish(q: u64) -> u64 {
    let t0 = imp_now_us();
    let got = vtr_wait(q);
    vt_vtr_wus = wsub(imp_now_us(), t0);
    let ok = 0;
    if got == 1 && load64(vtr_w(24)) == 0 {
        mem_copy(imp_root_m(), vtr_root(), 32);
        ok = 1;
        vt_vtr_n = wadd(vt_vtr_n, 1);
    }
    if ok == 0 || vtr_mode >= 2 {
        let own = bufaddr(vt_vtr_own);
        if imp_list_root(fld(0, B_TXS), 1, own) != IfRes.Ok {
            return ImpErr.TxRoot;
        }
        if ok == 1 && mem_eq(own, imp_root_m(), 32) == 0 {
            vt_vtr_bad = wadd(vt_vtr_bad, 1);
            return ImpErr.TxRoot;        // TL_VTR=2: a difference refuses the block, loudly
        }
        if ok == 0 {
            mem_copy(imp_root_m(), own, 32);
            vt_vtr_l = wadd(vt_vtr_l, 1);
        }
    }
    if mem_eq(bufaddr(imp_txr_want), imp_root_m(), 32) == 0 {
        return ImpErr.TxRoot;
    }
    imp_tx_root_checked = 1;
    return 0;
}
var vt_vtr_own: [u8; 32];
// The senders of the decoded block's n transactions (list txs) when no
// pool gives any: vt_vs_block posted each one to the sender workers at the
// block's arrival; this thread takes the jobs they finished from the near
// end and recovers batches from the far end itself until the two meet (a
// job it overtook is not read). Each sender taken becomes a hint
// (imp_hint_n set); a transaction neither gave (its job failed, or none
// was posted) is left to execution, which recovers it and reports a
// failure in order. The senders taken (0: no jobs for this block).
@grant(decode) fn vt_vs_hints(txs: u64, n: u64) -> u64 {
    let bk = vt_vs_find(bufaddr(imp_hash), n);
    if vs_n == 0 || n == 0 || n > IMP_MAX_TX || n > MP_HXN || bk >= VT_VSB {
        return 0;
    }
    if imp_hint_n == n && mem_eq(bufaddr(vt_hint_d), bufaddr(imp_hash), 32) == 1 {
        return 0;               // hinted already
    }
    if vt_vs_hx_use(bufaddr(imp_hash), n) == 0 {
        mp_hx_for(bufaddr(imp_hash));
        if mp_txh(0) != n {
            return 0;
        }
    }
    // its hashes marked for xe's selection (node/pr_held.tl mh_xblock)
    let vn = vt_find(bufaddr(imp_hash));
    if vn < VT_N {
        mh_xblock(bufaddr(imp_hash), vt_num[vn], n);
    }
    let t0 = vtx_pv(txs);
    let k = 0;
    while k < n fuel IMP_MAX_TX {
        vtx_hint_flag(k, 1);
        k = k + 1;
    }
    let nb = imp_sigbatch();
    if nb > 256 {
        nb = 256;
    }
    let qok = 1;
    if nb < 2 || srq_n != 0 {
        qok = 0;
        nb = 1;
    }
    // the list (vt_rw_k): the transactions with a job, in block order, then
    // those without one (the ring was full), which this thread takes first
    let u = 0;
    let pass = 0;
    while pass < 2 fuel 2 {
        let i = 0;
        while i < n && i < IMP_MAX_TX && u < IMP_MAX_TX fuel IMP_MAX_TX {
            let has = 0;
            if vt_vs_jpk(bk, i) != 0 {
                has = 1;
            }
            if (pass == 0 && has == 1) || (pass == 1 && has == 0) {
                vt_rw_k[u] = i;
                u = u + 1;
            }
            i = i + 1;
        }
        pass = pass + 1;
    }
    let got = 0;
    let lo = 0;
    let hi = u;
    let it = 0;
    while lo < hi && it < IMP_MAX_TX fuel IMP_MAX_TX {          // each step takes lo up or hi down
        it = it + 1;
        if lo >= IMP_MAX_TX {
            break;                       // (never: lo < hi <= u)
        }
        let kl = vt_rw_k[lo];
        if kl >= MP_HXN || kl >= IMP_MAX_TX {
            break;                       // (never: each listed k < n)
        }
        let st = vs_peek(vt_vs_jpk(bk, kl), mp_hxp(kl), vtx_hint_from(kl));
        if st == 1 {
            vtx_hint_flag(kl, 0);
            got = wadd(got, 1);
            vt_vs_took = wadd(vt_vs_took, 1);
            lo = lo + 1;
        } else if st == 2 {
            lo = lo + 1;
        } else {
            let c = wsub(hi, lo);
            if c > nb {
                c = nb;
            }
            let b = wsub(hi, c);
            let j = 0;
            while j < c && j < 256 fuel 256 {
                let ix = wadd(b, j);
                let ki = IMP_MAX_TX;
                if ix < IMP_MAX_TX {
                    ki = vt_rw_k[ix];
                }
                if ki >= IMP_MAX_TX {
                    break;               // (never: b + j < hi <= u, each listed k < n)
                }
                let pos = srq_n;
                if qok == 1 {
                    pos = srq_arm(vtx_hint_from(ki));
                }
                let s = recover_sender(wadd(t0, ki), vtx_hint_from(ki));
                srq_disarm();
                if qok == 1 && srq_n > pos {
                    vt_rw_qk[pos % 256] = ki;
                } else if s == IfRes.Ok {
                    vtx_hint_flag(ki, 0);
                    got = wadd(got, 1);
                }
                j = j + 1;
            }
            let qm = 0;
            if qok == 1 {
                qm = srq_flush();
            }
            let q = 0;
            while q < qm && q < 256 fuel 256 {
                if srq_rc[q] == 0 {
                    vtx_hint_flag(vt_rw_qk[q], 0);
                    got = wadd(got, 1);
                }
                q = q + 1;
            }
            hi = b;
        }
    }
    vt_rw_got = got;
    if got > 0 {
        imp_hint_n = n;
        mem_copy(bufaddr(vt_hint_d), bufaddr(imp_hash), 32);
        vt_n_mphint = wadd(vt_n_mphint, got);
    }
    return got;
}

// 1 when this process posts to the sender workers: they were forked from
// it (vt_vs_start), not from a process it forked, whose ring and positions
// are its parent's. Budget: today's static bound, ratchets down (target:
// the getpid call's).
@insns(54) fn vt_vs_own() -> u64 {
    if vs_n == 0 || nd_getpid() != vs_ppid {
        return 0;
    }
    return 1;
}
// The bank holding the jobs of the block with digest d32 and n
// transactions, VT_VSB when none does.
@span(d32, 32) fn vt_vs_find(d32: u64, n: u64) -> u64 {
    let b = 0;
    while b < VT_VSB fuel VT_VSB {
        if vt_vs_nb[b] != 0 && vt_vs_nb[b] == n && mem_eq(mem_sl(bufaddr(vt_vs_d), 128, 32 * b, 32), d32, 32) == 1 {
            return b;
        }
        b = b + 1;
    }
    return VT_VSB;
}
// Bank b's job position + 1 for transaction k (0: none).
fn vt_vs_jpk(b: u64, k: u64) -> u64 {
    if b >= VT_VSB || k >= IMP_MAX_TX {
        return 0;
    }
    return vt_vs_jp[b * IMP_MAX_TX + k];
}
// Sets bank b's job position + 1 for transaction k.
fn vt_vs_jset(b: u64, k: u64, v: u64) -> u64 {
    if b >= VT_VSB || k >= IMP_MAX_TX {
        return 0;               // (never: the callers' k < IMP_MAX_TX, b < VT_VSB)
    }
    vt_vs_jp[b * IMP_MAX_TX + k] = v;
    return 0;
}
// Bank b's hash of transaction k (vt_vs_hx); past the banks mem_sl halts.
@span(return, 32) fn vt_vs_hxp(b: u64, k: u64) -> u64 {
    let o = 8388608;
    if b < VT_VSB && k < IMP_MAX_TX {
        o = 32 * (b * IMP_MAX_TX + k);
    }
    return mem_sl(bufaddr(vt_vs_hx), 8388608, o, 32);
}
// The hashes of the block with digest d32 and n transactions into mp_hx
// from the bank that kept them (vt_vs_block's, vt_node_block_ahead's)
// instead of hashing them again (mempool.tl mp_txh: the bank's block was
// posted ahead, and mp_hx now holds a later block's): 1 when the bank had
// them, else 0.
@span(d32, 32) fn vt_vs_hx_use(d32: u64, n: u64) -> u64 {
    let b = vt_vs_find(d32, n);
    if b >= VT_VSB || vt_vs_hk[b] != n || n == 0 || n > MP_HXN {
        return 0;
    }
    mp_hx_open();                    // a slot of the kept-hashes ring for them
    let k = 0;
    while k < n && k < MP_HXN fuel IMP_MAX_TX {
        mem_copy(mp_hxp(k), vt_vs_hxp(b, k), 32);
        k = k + 1;
    }
    mp_hx_set(d32, n);
    vt_n_vshx = wadd(vt_n_vshx, 1);
    return 1;
}
fn vt_vs_block() -> u64 {
    if vs_n == 0 || vt_find(bufaddr(imp_hash)) >= VT_N {
        return 0;
    }
    // with a live pool, skip arrival pre-recovery: almost every transaction
    // is already hinted from the mempool/sc cache by verify time, and any
    // genuine misses are recovered on demand by vt_rw_early/vt_rw_help (with
    // full keychain/fee-payer hints). Without a live pool (catch-up replay or
    // an unfed validator), every transaction is posted here.
    if mp_on == MpWatch.On && mp_live != 0 && pr_ready == PrReady.Ready {
        return 0;
    }
    // a block rebuilt from the open stream's parts (node/val_glue.tl
    // vgb_bp_skbuild, which kept its hashes): the stream's own hints carry
    // its senders, so none is posted (a stream that falls back leaves the
    // whole-block verify to recover what the sender cache lacks). At 32k
    // transactions a block this was ~11 ms of the final part's handling,
    // ahead of node_verify, and 32k recoveries for the sender workers.
    if vt_sv_live == VtSvLive.On && mp_hx_find(bufaddr(imp_hash)) < MP_HXR {
        vt_n_vsskip = wadd(vt_n_vsskip, 1);
        return 0;
    }
    if vt_vs_own() == 0 {
        return 0;
    }
    let txs = fld(0, B_TXS);
    let n = vtx_pl(txs);
    if n == 0 || n > IMP_MAX_TX {
        return 0;
    }
    let t0 = imp_now_us();
    if vt_vs_find(bufaddr(imp_hash), n) < VT_VSB {
        return 0;           // posted already
    }
    let bk = vt_vs_w % VT_VSB;
    vt_vs_w = wadd(vt_vs_w, 1);
    vt_vs_nb[bk] = 0;
    vt_vs_hk[bk] = 0;
    let o = bk * IMP_MAX_TX;
    mp_hx_for(bufaddr(imp_hash));
    if mp_txh(0) != n {
        rt_fatal(70);       // the same block's transaction list
        return 0;
    }
    let hk = 0;
    while hk < n && hk < MP_HXN fuel IMP_MAX_TX {
        mem_copy(vt_vs_hxp(bk, hk), mp_hxp(hk), 32);
        hk = hk + 1;
    }
    let base = vtx_pv(txs);
    let np = 0;
    let k = 0;
    while k < n && k < MP_HXN fuel IMP_MAX_TX {
        vt_vs_jp[o + k] = 0;
        let h = mp_hxp(k);
        let t = wadd(base, k);
        let r = dec_tx_raw(t);     // the bytes mp_txh hashed
        let p1 = 0;
        if r < POOL {
            let rn = pool_l(r);
            p1 = vs_post(h, pool_span(r, rn), rn);
        } else if pool_k(t) == FieldKind.TxL {
            p1 = vt_vs_post_txl(h, t);
        }
        vt_vs_jp[o + k] = p1;
        if p1 != 0 {
            np = wadd(np, 1);
        }
        k = k + 1;
    }
    vs_wake();                       // for the rest
    mem_copy(mem_sl(bufaddr(vt_vs_d), 128, 32 * bk, 32), bufaddr(imp_hash), 32);
    vt_vs_nb[bk] = n;
    vt_vs_hk[bk] = n;
    vt_vs_np = np;
    vt_vs_prep = wsub(imp_now_us(), t0);
    return 0;
}

// vs_post of slot t, a transaction kept as its bytes (codec.tl dec_lazy):
// its EIP-2718 bytes, a typed one's string payload or a legacy list whole.
@span(h, 32) fn vt_vs_post_txl(h: u64, t: u64) -> u64 {
    let m = pool_l(t);
    let q = pool_span(t, m);
    if rlp_hdr(q, wadd(q, m)) != 0 || rd_off < q {
        return 0;
    }
    if rd_list == 1 {
        return vs_post(h, q, m);
    }
    let hl = rd_off - q;
    if hl >= m {
        return 0;
    }
    let n1 = m - hl;
    return vs_post(h, mem_sl(q, m, hl, n1), n1);
}

// vt_node_block's slot for a block whose bytes were decoded and checked
// against digest already (its number, header ms and parent digest at
// par32 given): a build's seal, the forked child's block (propose.tl).
@span(digest, 32) fn vt_node_keep(digest: u64, bytes: u64, len: Len, num: BlockNum, ms: Millis, par32: u64) -> u64 {
    if vt_find(digest) != VT_NONE || (vt_have_tip == 1 && num <= vt_tip_num) {
        return 0;
    }
    let s = VT_NONE;
    if vt_used < VT_N {
        s = vt_free_slot();
    }
    if s >= VT_N {
        // every slot taken: the highest block above num makes room
        s = vt_evict(num);
        if s >= VT_N {
            vt_n_full = wadd(vt_n_full, 1);
            return 0;
        }
        if vt_used > 0 {
            vt_used = vt_used - 1;
        }
    }
    if vt_used >= VT_N {
        rt_fatal(97);
        return 0;
    }
    vt_used = vt_used + 1;
    let b = vt_keep_slot(s, bytes, len);
    vt_len[s] = len;
    vt_num[s] = num;
    vt_ms[s] = ms;
    mem_copy(bufaddr(vt_dig) + s * 32, digest, 32);
    mem_copy(bufaddr(vt_par) + s * 32, par32, 32);
    let fr = vt_free_of(s);
    if fr == 0 {
        rt_fatal(97);           // vt_free_slot and vt_evict give a free slot
        return 0;
    }
    vt_hold(fr);
    vt_code[s] = 0;
    return 0;
}

// Rewinds the state to the finalized tip and makes the tip the import's
// parent record.
fn vt_rewind() -> u64 {
    return vt_rewind_to(0, 0);
}

// vt_rewind for the voter's own paths, whose next import decodes its block
// first: the tip's parent record kept from its last advance (vt_ad_take)
// instead of decoding the tip into pool slot 0 again. (vt_rewind's other
// callers may read the tip's decoded block or imp_hash after it.)
fn vt_rewind_rec() -> u64 {
    return vt_rewind_to(1, 0);
}

// vt_rewind_rec after a block was sealed (xe/xe_pipe.tl xe_seal_block's
// own build, vt_settle's and vt_node_verify's verified ones): the state at
// the tip lazily (node/state_full.tl ovl_home_lazy), the sealed overlays'
// records left applied, since the next proposal on the block or its
// finalization starts from there; a reader of the head in between
// positions it first (ovl_settle). Disk3's ovl_home_lazy is its ovl_home.
fn vt_rewind_lazy() -> u64 {
    return vt_rewind_to(1, 1);
}

@grant(decode) fn vt_rewind_to(rec: u64, lazy: u64) -> u64 {
    state_abort();
    if lazy == 1 {
        ovl_home_lazy();
    } else {
        ovl_home();
    }
    if vt_have_tip == 0 {
        imp_have_parent = 0;
        return 0;
    }
    if rec == 1 && vt_ad_take(bufaddr(vt_tip)) == 1 {
        return 0;
    }
    if vt_decode(vt_tip_raw, vt_tip_len) != 0 {
        imp_have_parent = 0;
        return 0;
    }
    imp_advance(0);
    vt_ad_save();
    return 0;
}

var vt_ctx_pk: [u8; 32];         // vt_ctx_ok: the block's proposer key

// The consensus context in the decoded header (pool slot 0) against the
// one the voter expects. 1 when it matches or is not checked.
fn vt_ctx_ok() -> u64 {
    if vt_ctx_on == 0 {
        return 1;
    }
    return vt_ctx_ok_at(fld(0, 0));
}

// vt_ctx_ok of the TempoHeader in pool slot hdr (vt_decode_hdr's: slot 0).
fn vt_ctx_ok_at(hdr: u64) -> u64 {
    if vt_ctx_on == 0 {
        return 1;
    }
    if vtx_pl(hdr) < 5 {
        return 0;
    }
    let c = fld(hdr, 4);
    if vtx_pv(fld(c, 0)) != vt_ctx_epoch || vtx_pv(fld(c, 1)) != vt_ctx_view || vtx_pv(fld(c, 2)) != vt_ctx_pview {
        return 0;
    }
    let pkf = fld(c, 3);
    if vtx_pl(pkf) != 32 {
        return 0;
    }
    mem_copy(bufaddr(vt_ctx_pk), vtx_po(pkf), 32);
    if mem_eq(bufaddr(vt_ctx_pk), bufaddr(vt_ctx_leader), 32) == 0 {
        return 0;
    }
    return 1;
}

// Imports slot s's block on the current parent record and state (applied,
// not committed). 0 when every check and root matches.
@run(report) @grant(decode) @roots(report) fn vt_apply(s: VtLink, check_ctx: u64) -> u64 {
    if s >= VT_N {
        px_exit(70);
        return 0;
    }
    let q = imp_now_us();
    imp_st_mark(ST_IO);
    let e = vt_decode_kept(vt_raw[s], vt_len[s], mem_sl(bufaddr(vt_dig), VT_N * 32, s * 32, 32));
    imp_st_mark(ST_DEC);
    q = vt_nv(6, q);
    if e == ImpErr.UnavCap {
        return ImpErr.UnavCap;
    }
    if e != 0 {
        return ImpErr.TxInvalid;
    }
    if mem_eq(bufaddr(imp_hash), bufaddr(vt_dig) + s * 32, 32) == 0 {
        return ImpErr.ParentHash;
    }
    let hdr = fld(0, 0);
    vt_ap_ntx = vtx_pl(fld(0, B_TXS));   // its transactions (vt_vx_note; the pool is reused past here)
    if check_ctx == 1 && vt_ctx_ok() == 0 {
        return ImpErr.Extra;
    }
    e = imp_header_alone(hdr);
    if e != 0 {
        return e;
    }
    if imp_have_parent == 1 {
        e = imp_header_parent(hdr);
        if e != 0 {
            return e;
        }
    }
    imp_st_mark(ST_HDR);
    q = vt_nv(7, q);
    // the senders the mempool cannot give go to the recovery workers now,
    // so they recover while this thread checks the body
    // (not those the sender workers have from its arrival: vt_vs_block)
    if vt_vs_find(bufaddr(imp_hash), vtx_pl(fld(0, B_TXS))) >= VT_VSB {
        vt_rw_early(bufaddr(imp_hash), hdr);
    }
    // TL_VTR: the transactions root on its worker while this one executes
    let tq = vtr_post(s, vt_ap_ntx);
    imp_txr_defer = ImpTxr.Inline;
    if tq != 0 {
        imp_txr_defer = ImpTxr.Defer;
    }
    e = imp_body(0);
    imp_txr_defer = ImpTxr.Inline;
    imp_st_mark(ST_BODY);
    q = vt_nv(8, q);
    if e != 0 {
        return e;
    }
    // a body imp_body passed has its tx root checked (imp_tx_root_checked),
    // or left to the worker (imp_txr_left: vtr_finish checks it after the execution)
    if imp_tx_root_checked != 1 && (imp_txr_left != ImpTxl.Left || tq == 0) {
        return ImpErr.TxRoot;
    }
    if imp_tx_root_checked == 1 {
        tq = 0;                  // checked here (an empty list), nothing to take
    }
    vt_mempool_hints(hdr);
    q = vt_nv(9, q);
    xe_vfy_begin(hdr);           // TL_XE_VERIFY: the block's leading hot run on xe's kernel (src-tl/xe/xe_x3v.tl; a no-op without xe)
    e = imp_execute(0);
    if tq != 0 {
        let te = vtr_finish(tq);     // the worker's root against the header's
        if e == 0 {
            e = te;
        }
    }
    xe_vfy_end(e);               // and xe's cache then reflects the block (or is dropped)
    q = vt_nv(10, q);
    if e != 0 {
        return e;
    }
    imp_advance(0);
    q = vt_nv(11, q);
    vt_ad_save();
    imp_st_mark(ST_COMMIT);
    vt_nv(12, q);
    return 0;
}

// Senders from the mempool for the decoded block (slot 0, header hdr): a
// transaction whose bytes match a live entry the builder classified under
// the block's fork (node/propose.tl pr_classify recovered its sender from
// those same bytes) takes that sender as a hint (import.tl imp_hint), so
// execution does not recover it again. An entry not classified yet whose
// sender a recovery worker recovered at admission (propose.tl rcw_worker,
// from the same bytes) gives it too, so a proposal of transactions this
// validator admitted recovers none of them again; the senders of the rest
// come from the recovery workers' jobs and this thread (vt_rw_help below)
// when there are enough of them, else execution recovers them as before.
// Hints already made for this block (node/vpx.tl, handing it to its
// workers) are kept.
var vt_n_mphint: u64;              // senders taken from the mempool
var vt_hx_got: u64;                // the last block's: senders it took (node/val_glue.tl's vx line)
var vt_hx_us: u64;                 // and its hints' time
var vt_n_rwhint: u64;              // of those, from a recovery worker's job
var vt_hint_d: [u8; 32];           // the block the hints were made for
// The vx line's hm= (node/val_glue.tl vg_vx_more), since its snapshot:
// senders taken 0 classified under the block's fork, 1 from the sender
// cache, 2 from a recovery worker's job; not taken 3 not in the pool
// (mp_find), 4 classified under another fork, 5 in the pool neither new nor
// MpState.Ok, 6 not classified and no worker job (none posted, or its ring slot
// reused), 7 its job not done yet, 8 its job failed; 9 transactions of
// blocks the hints did not look at (pool off, empty or not ready).
var vt_hm: [u64; 10];
@total @pre(i < 10) fn vt_hm_n(i: u64, n: u64) -> u64 {
    vt_hm[i] = wadd(vt_hm[i], n);
    return 0;
}
fn vtx_hint_flag(k: u64, v: u64) -> u64 {
    if imp_hint == 0 || k >= IMP_MAX_TX || v > 255 { rt_fatal(70); return 0; }
    store8(imp_hint + k * 21, v);
    return 0;
}
@span(return, 20) fn vtx_hint_from(k: u64) -> u64 {
    if imp_hint == 0 || k >= IMP_MAX_TX { rt_fatal(70); return 0; }
    return imp_hint + k * 21 + 1;
}
@trusted("e is a nonzero sc_get result (node/mempool.tl): an SC_SZ-byte entry of the sender cache sc_tab, whose bytes 32..52 hold the sender; halts on 0") @span(return, 20) fn vtx_sc_from(e: u64) -> u64 {
    if e == 0 { rt_fatal(70); return 0; }
    return e + 32;
}
fn vt_mempool_hints(hdr: u64) -> u64 {
    let t0 = imp_now_us();
    let r = vt_mp_hints(hdr);
    vt_hx_us = wsub(imp_now_us(), t0);
    return r;
}
fn vt_mp_hints(hdr: u64) -> u64 {
    let txs = fld(0, B_TXS);
    let n = vtx_pl(txs);
    vt_vs_took = 0;
    vt_vs_late = 0;
    vt_vs_wus = 0;
    if mp_on == MpWatch.Off || mp_live == 0 || pr_ready == PrReady.Unset {
        // no pool: the sender workers' jobs for the block (vt_vs_block
        // posted every transaction at its arrival), and this thread
        vt_hx_got = vt_vs_hints(txs, n);
        if vt_hx_got == 0 {
            vt_hm_n(9, n);
        }
        return 0;
    }
    if n == 0 || n > IMP_MAX_TX {
        return 0;
    }
    if imp_hint_n == n && mem_eq(bufaddr(vt_hint_d), bufaddr(imp_hash), 32) == 1 {
        return 0;
    }
    let t0 = vtx_pv(txs);     // the first transaction's pool slot
    if t0 >= POOL {
        rt_fatal(70);
        return 0;
    }
    let hf1 = imp_hf_at(imp_u(hdr, I_TIMESTAMP)) + 1;
    // the transactions' hashes, batched and kept for the finalization's
    // mp_seen (mempool.tl mp_txh)
    mh_begin(bufaddr(imp_hash), imp_u(hdr, I_NUMBER));   // its entries marked as found: node/pr_held.tl
    if vt_vs_hx_use(bufaddr(imp_hash), n) == 0 {
        mp_hx_for(bufaddr(imp_hash));
        if mp_txh(0) != n {
            rt_fatal(70);       // the same block's transaction list
            return 0;
        }
    }
    mh_xblock(bufaddr(imp_hash), imp_u(hdr, I_NUMBER), n);
    let got = 0;
    let m = 0;                // the unhinted, listed in vt_rw_u
    // the senders vt_vs_block's workers recovered, waited for until vsu
    let vs = 0;
    let vbk = vt_vs_find(bufaddr(imp_hash), n);
    if vbk < VT_VSB {
        vs = 1;
    }
    let vl0 = vt_n_vsw_late;
    let vw0 = vt_n_vsw_wus;
    let vsu = wadd(imp_now_us(), VT_VS_WAIT_US);
    imp_hx_n = 0;
    let k = 0;
    while k < n && k < MP_HXN fuel IMP_MAX_TX {
        vtx_hint_flag(k, 1);
        if imp_hx != 0 {
            hd_hx_none(mem_sl(imp_hx_m(), IMP_HX_BYTES, k * HD_HX, HD_HX));
        }
        let h = mp_hxp(k);
        let s = mp_find(h);
        mh_mark(s);
        if s < MP_N && mp_st[s] == MpState.Ok && pr_hf[s] == hf1 && pr_hs[s] == 1 {
            vtx_hint_flag(k, 0);
            mem_copy(vtx_hint_from(k), pr_from_at(s), 20);
            if imp_hx != 0 {
                let rec = mem_sl(imp_hx_m(), IMP_HX_BYTES, k * HD_HX, HD_HX);
                if pr_haskc[s] == 1 {
                    mem_st8(rec, HD_HX, 0, 0);
                    mem_copy(mem_sl(rec, HD_HX, 1, 20), pr_kid_at(s), 20);
                }
                if mem_eq(pr_payer_at(s), pr_from_at(s), 20) == 0 {
                    mem_st8(rec, HD_HX, 21, 0);
                    mem_copy(mem_sl(rec, HD_HX, 22, 20), pr_payer_at(s), 20);
                }
            }
            got = wadd(got, 1);
            vt_hm_n(0, 1);
        } else {
            // not classified (yet): the sender cache's (mempool.tl sc_get),
            // else the recovery worker's job for the entry
            let e = sc_get(h);
            if e != 0 {
                vtx_hint_flag(k, 0);
                mem_copy(vtx_hint_from(k), vtx_sc_from(e), 20);
                if imp_hx != 0 {
                    let rec = mem_sl(imp_hx_m(), IMP_HX_BYTES, k * HD_HX, HD_HX);
                    let es = sc_slot(h);
                    if mem_ld8(es, SC_SZ, 52) == 1 {
                        mem_st8(rec, HD_HX, 0, 0);
                        mem_copy(mem_sl(rec, HD_HX, 1, 20), mem_sl(es, SC_SZ, 56, 20), 20);
                    }
                    if mem_ld8(es, SC_SZ, 54) == 1 {
                        mem_st8(rec, HD_HX, 21, 0);
                        mem_copy(mem_sl(rec, HD_HX, 22, 20), mem_sl(es, SC_SZ, 76, 20), 20);
                    }
                }
                got = wadd(got, 1);
                vt_hm_n(1, 1);
            } else {
                let rs = 0;
                let took = 0;
                if s < MP_N {
                    rs = rcw_state(s);
                }
                @ignore("a job's stored result word: a failed job gives no hint") if rs == 1 && mem_ld64(rcw_job(rcw_rp), VT_RW_W, 3) == IfRes.Ok {
                    vtx_hint_flag(k, 0);
                    let rcj = rcw_job(rcw_rp);
                    rlp_copy(vtx_hint_from(k), mem_sl(rcj, RCW_SZ, 32, 20), 20);
                    if imp_hx != 0 {
                        let rec = mem_sl(imp_hx_m(), IMP_HX_BYTES, k * HD_HX, HD_HX);
                        if mem_ld8(rcj, RCW_SZ, 56) == 1 {
                            mem_st8(rec, HD_HX, 0, 0);
                            mem_copy(mem_sl(rec, HD_HX, 1, 20), mem_sl(rcj, RCW_SZ, 64, 20), 20);
                        }
                        if mem_ld8(rcj, RCW_SZ, 60) == 1 {
                            mem_st8(rec, HD_HX, 21, 0);
                            mem_copy(mem_sl(rec, HD_HX, 22, 20), mem_sl(rcj, RCW_SZ, RCW_A_PAY, 20), 20);
                        }
                    }
                    got = wadd(got, 1);
                    vt_n_rwhint = wadd(vt_n_rwhint, 1);
                    vt_hm_n(2, 1);
                    took = 1;
                    rs = 3;
                } else if vs == 1 && vt_vs_jpk(vbk, k) != 0 && vs_take(vt_vs_jpk(vbk, k), h, vtx_hint_from(k), vsu) == 1 {
                    // (still counted below by why the pool had none)
                    vtx_hint_flag(k, 0);
                    got = wadd(got, 1);
                    vt_vs_took = wadd(vt_vs_took, 1);
                    took = 1;
                }
                if rs == 3 {
                } else if s >= MP_N {
                    vt_hm_n(3, 1);
                } else if mp_st[s] == MpState.Ok && pr_hs[s] == 1 {
                    vt_hm_n(4, 1);
                } else if mp_st[s] != MpState.Ok && mp_st[s] != MpState.New {
                    vt_hm_n(5, 1);
                } else if rs == 0 {
                    vt_hm_n(6, 1);
                } else if rs == 2 {
                    vt_hm_n(7, 1);
                } else {
                    vt_hm_n(8, 1);
                }
                if took == 0 {
                    // the rest: listed for vt_rw_help
                    if m < IMP_MAX_TX {
                        vt_rw_u[m] = k;
                        m = m + 1;
                    }
                }
            }
        }
        k = k + 1;
    }
    // the rest: this process's recovery workers and this thread at once
    got = wadd(got, vt_rw_help(txs, m));
    vt_hx_got = got;
    vt_vs_late = wsub(vt_n_vsw_late, vl0);
    vt_vs_wus = wsub(vt_n_vsw_wus, vw0);
    if got > 0 {
        imp_hint_n = n;
        if imp_hx != 0 {
            imp_hx_n = n;
        }
        mem_copy(bufaddr(vt_hint_d), bufaddr(imp_hash), 32);
        vt_n_mphint = wadd(vt_n_mphint, got);
    }
    return 0;
}

// Senders the mempool could not give (vt_rw_*). A peer's block holds
// transactions this validator has not admitted yet (they reached the
// leader just before its build: about a fifth of a full block on a
// four-validator network), whose senders the import's sender loop
// recovered a TL_SIGBATCH batch at a time on this thread, ~13 us each.
// This process's recovery workers (node/propose.tl rcw_start) take them
// instead, as jobs holding the transaction's own bytes (what a worker's
// recover_sender returns is a function of those bytes, as for a mempool
// entry's job):
//  - before the body check (vt_apply, vt_rw_early), every transaction of
//    a block of at least VT_RW_MIN that the mempool cannot hint yet is
//    posted, and its job's position kept by its hash (vt_rwt), so the
//    workers recover while this thread checks the body (node_verify runs
//    as the block arrives: on the AWS bench 0.7 ms after it, so posting at
//    arrival would gain nothing more);
//  - with the hints (vt_mp_hints, vt_rw_help), the transactions still
//    unhinted take their job's sender when it is done; the rest are posted
//    now, and this thread recovers from the far end of the list in batches
//    while the workers finish the near end, until they meet (a job this
//    thread overtook is simply not read).
// Each sender taken becomes a hint. A job that failed or was reused leaves
// its transaction unhinted, so the sender loop recovers it and reports a
// failure in order as before.
const VT_RW_MIN = 32;
const VT_RWT = 65536;              // the early table's slots (a power of two)
const VT_RW_W = 168;               // RCW_SZ / 8: a job's words
var vt_rwt: [u64; 65536];          // a transaction hash's slot: its job's position + 1
var vt_rw_u: [u64; 65536];         // vt_mp_hints' unhinted transactions (IMP_MAX_TX entries)
var vt_rw_k: [u64; 65536];         // vt_rw_help's list: transaction index
var vt_rw_j: [u64; 65536];         // and its job's position + 1 (0: none)
var vt_rw_qk: [u64; 256];          // this thread's batch: the index by queue position
var vt_rw_got: u64;                // the last block's senders taken so
var vt_rw_jobs: u64;               // and of those, from the workers' jobs
var vt_n_rw: u64;                  // all blocks' (the summary)
var vt_n_rwpost: u64;              // jobs posted before the body check
// This process's recovery workers, 0 when there are none. Budget: today's
// static bound, ratchets down.
@insns(22)
fn vt_rw_workers() -> u64 {
    if rcw_base == 0 || rcw_ro == RcwRo.On {
        return 0;
    }
    return rcw_n;
}
// Posts transaction slot t (hash h32) as the next job of the recovery
// workers' ring (node/propose.tl rcw_dispatch's layout: the bytes at
// RCW_HDR, their length at 16, the hash at 96, 58 cleared so the worker
// recovers, the posted word last): its position + 1, 0 when its bytes are
// not kept, do not fit a job, or its job is still a ring behind.
// Budget: today's static bound, ratchets down (rlp_copy_s at its fuel; target
// ~400: two copies of at most RCW_PAY bytes and five word stores).
@insns(5787829221065125)
@span(h32, 32) fn vt_rw_post(t: u64, h32: u64) -> u64 {
    let r = dec_tx_raw(t);
    if r >= POOL {
        return 0;
    }
    let rn = pool_l(r);
    if rn == 0 || rn > RCW_PAY {
        return 0;
    }
    let p = rcw_post;
    let j = rcw_job(p);
    if p >= RCW_N && mem_ld64(j, VT_RW_W, 1) != wadd(p - RCW_N, 1) {
        return 0;
    }
    mem_st64(j, VT_RW_W, 1, 0);
    rlp_copy(mem_sl(j, RCW_SZ, RCW_HDR, rn), pool_span(r, rn), rn);
    mem_st64(j, VT_RW_W, 2, rn);
    rlp_copy(mem_sl(j, RCW_SZ, 96, 32), h32, 32);
    hd_zero(mem_sl(j, RCW_SZ, 58, 1), 1);
    mem_st64(j, VT_RW_W, 0, wadd(p, 1));
    rcw_wake(p);
    rcw_post = wadd(p, 1);
    return wadd(p, 1);
}
// Job p1 - 1's state for the transaction of hash h32: 0 still with its
// worker, 1 done with a sender (copied to out20), 2 done without one, or
// not this transaction's job (reused by now).
// Budget: today's static bound, ratchets down (target ~100: three loads,
// a 32-byte compare, a 20-byte copy).
@insns(2893927019446516)
@span(h32, 32, out20, 20) fn vt_rw_state(p1: u64, h32: u64, out20: u64) -> u64 {
    if p1 == 0 {
        return 2;
    }
    let j = rcw_job(p1 - 1);
    if mem_ld64(j, VT_RW_W, 0) != p1 || mem_eq(mem_sl(j, RCW_SZ, 96, 32), h32, 32) == 0 {
        return 2;
    }
    if mem_ld64(j, VT_RW_W, 1) != p1 {
        return 0;
    }
    if mem_ld64(j, VT_RW_W, 3) != IfRes.Ok {
        return 2;
    }
    rlp_copy(out20, mem_sl(j, RCW_SZ, 32, 20), 20);
    return 1;
}
// The early table's slot of hash h32.
// Budget: today's static bound, ratchets down.
@insns(19)
@span(h32, 32) fn vt_rwt_at(h32: u64) -> u64 {
    return mem_ld64(h32, 4, 0) & (VT_RWT - 1);
}
// 1 when the mempool gives transaction k's sender (vt_mp_hints' sources,
// hf1 the block's fork + 1): a live entry classified under it, the sender
// cache, or a recovery job for the entry (done or not).
// Budget: today's static bound, ratchets down (mp_find and sc_get at their
// fuel; target ~300: a probe of each table).
@insns(4068106139538322)
@pre(k < MP_HXN) fn vt_rw_pooled(k: u64, hf1: u64) -> u64 {
    let h = mp_hxp(k);
    let s = mp_find(h);
    if s < MP_N && mp_st[s] == MpState.Ok && pr_hf[s] == hf1 && pr_hs[s] == 1 {
        return 1;
    }
    if sc_get(h) != 0 {
        return 1;
    }
    if s < MP_N && rcw_state(s) != 0 {
        return 1;
    }
    return 0;
}

// vt_apply, the block decoded in slot 0 (header hdr, hash d32): its
// transactions the mempool cannot hint yet go to the workers.
@span(d32, 32) fn vt_rw_early(d32: u64, hdr: u64) -> u64 {
    if vt_rw_workers() == 0 || mp_on == MpWatch.Off || mp_live == 0 || pr_ready == PrReady.Unset {
        return 0;
    }
    let txs = fld(0, B_TXS);
    let n = vtx_pl(txs);
    if n < VT_RW_MIN || n > IMP_MAX_TX || n > MP_HXN {
        return 0;
    }
    if imp_hint_n == n && mem_eq(bufaddr(vt_hint_d), d32, 32) == 1 {
        return 0;               // hinted already (node/vpx.tl)
    }
    let t0 = vtx_pv(txs);
    let hf1 = wadd(imp_hf_at(imp_u(hdr, I_TIMESTAMP)), 1);
    mp_hx_for(d32);
    if mp_txh(0) != n {
        return 0;
    }
    let k = 0;
    while k < n && k < MP_HXN fuel IMP_MAX_TX {
        if vt_rw_pooled(k, hf1) == 0 {
            let p1 = vt_rw_post(wadd(t0, k), mp_hxp(k));
            if p1 != 0 {
                vt_rwt[vt_rwt_at(mp_hxp(k))] = p1;
                vt_n_rwpost = wadd(vt_n_rwpost, 1);
            }
        }
        k = k + 1;
    }
    return 0;
}

// The senders it took for the block's m unhinted transactions (vt_rw_u;
// list txs, the decoded block's slot; their hashes in mp_hx), each now a
// hint.
@grant(decode) fn vt_rw_help(txs: u64, m: u64) -> u64 {
    vt_rw_got = 0;
    vt_rw_jobs = 0;
    if vt_rw_workers() == 0 || m < VT_RW_MIN || m > IMP_MAX_TX {
        return 0;
    }
    let t0 = vtx_pv(txs);
    // the list: jobs posted early first, then jobs posted now, then
    // the transactions no job holds (their bytes not kept: this thread's)
    let u = 0;
    let pass = 0;
    while pass < 3 fuel 3 {
        let i = 0;
        while i < m && i < IMP_MAX_TX && u < IMP_MAX_TX fuel IMP_MAX_TX {
            let k = vt_rw_u[i];
            if k < MP_HXN {
                let h = mp_hxp(k);
                let p1 = vt_rwt[vt_rwt_at(h)];
                if pass == 0 && p1 != 0 && vt_rw_state(p1, h, vtx_hint_from(k)) != 2 {
                    vt_rw_k[u] = k;
                    vt_rw_j[u] = p1;
                    u = u + 1;
                    vt_rw_u[i] = MP_HXN;     // listed
                } else if pass == 1 {
                    let q1 = vt_rw_post(wadd(t0, k), h);
                    if q1 != 0 {
                        vt_rwt[vt_rwt_at(h)] = q1;
                        vt_rw_k[u] = k;
                        vt_rw_j[u] = q1;
                        u = u + 1;
                        vt_rw_u[i] = MP_HXN;
                    }
                } else if pass == 2 {
                    vt_rw_k[u] = k;
                    vt_rw_j[u] = 0;
                    u = u + 1;
                }
            }
            i = i + 1;
        }
        pass = pass + 1;
    }
    // this thread's batches through crypto/hooks.tl srq_* when nothing
    // else is queued, else one at a time
    let nb = imp_sigbatch();
    if nb > 256 {
        nb = 256;
    }
    let qok = 1;
    if nb < 2 || srq_n != 0 {
        qok = 0;
        nb = 1;
    }
    let got = 0;
    let lo = 0;
    let hi = u;
    let it = 0;
    while lo < hi && it < IMP_MAX_TX fuel IMP_MAX_TX {
        it = it + 1;
        // the near end: the jobs the workers finished
        let st = 0;
        let kl = IMP_MAX_TX;
        let jl = 0;
        if lo < IMP_MAX_TX {
            kl = vt_rw_k[lo];
            jl = vt_rw_j[lo];
        }
        if kl >= MP_HXN || kl >= IMP_MAX_TX {
            rt_fatal(70);                // lo < hi <= u <= m, each listed k < MP_HXN
            return got;
        }
        if jl != 0 {
            st = vt_rw_state(jl, mp_hxp(kl), vtx_hint_from(kl));
        }
        if st == 1 {
            vtx_hint_flag(kl, 0);
            got = wadd(got, 1);
            vt_rw_jobs = wadd(vt_rw_jobs, 1);
            lo = lo + 1;
        } else if st == 2 {
            lo = lo + 1;
        } else {
            // this thread: up to nb from the far end
            let c = wsub(hi, lo);
            if c > nb {
                c = nb;
            }
            let b = wsub(hi, c);
            let j = 0;
            while j < c && j < 256 fuel 256 {
                let ix = wadd(b, j);
                let ki = IMP_MAX_TX;
                if ix < IMP_MAX_TX {
                    ki = vt_rw_k[ix];
                }
                if ki >= IMP_MAX_TX {
                    rt_fatal(70);        // b + j < hi <= u <= m, each listed k < n
                    return got;
                }
                let pos = srq_n;
                if qok == 1 {
                    pos = srq_arm(vtx_hint_from(ki));
                }
                let s = recover_sender(wadd(t0, ki), vtx_hint_from(ki));
                srq_disarm();
                if qok == 1 && srq_n > pos {
                    vt_rw_qk[pos % 256] = ki;
                } else if s == IfRes.Ok {
                    vtx_hint_flag(ki, 0);
                    got = wadd(got, 1);
                }
                j = j + 1;
            }
            let qm = 0;
            if qok == 1 {
                qm = srq_flush();
            }
            let q = 0;
            while q < qm && q < 256 fuel 256 {
                if srq_rc[q] == 0 {
                    vtx_hint_flag(vt_rw_qk[q], 0);
                    got = wadd(got, 1);
                }
                q = q + 1;
            }
            hi = b;
        }
    }
    vt_rw_got = got;
    vt_n_rw = wadd(vt_n_rw, got);
    return got;
}

// The 32-byte digest of slot c of vt_dig (halts unless c < VT_N).
@span(return, 32) fn vt_dg(c: u64) -> u64 {
    if c >= VT_N {
        rt_fatal(70);
        return bufaddr(vt_tip);
    }
    return bufaddr(vt_dig) + c * 32;
}

// Slot i of vt_chain (vt_path's chain): below VT_N (halts otherwise).
// A VtLink is minted only here: a slot on the chain vt_path filled from
// the tip's child up to the block asked for, in order, so its ancestors
// below it are on the chain too. Only such a slot is executed (vt_apply)
// or made the finalized tip (vt_set_tip, @effect(final)): executing or
// finalizing a slot found any other way (vt_find's, a held slot), which
// skips its unexecuted ancestors, does not compile (115).
unit VtLink = vt_link;
fn vt_link(i: u64) -> VtLink {
    if i >= VT_DEPTH {
        rt_fatal(70);
        return 0;
    }
    let c = vt_chain[i];
    if c >= VT_N {
        rt_fatal(70);
        return 0;
    }
    return c;
}

// Fills vt_chain with the slots from the tip's child up to slot s (in
// order); returns its length, VT_NONE when an ancestor is missing (or the
// chain is deeper than VT_DEPTH), VtSt.Invalid + VT_DEPTH when an ancestor
// is known invalid.
fn vt_path(s: u64) -> u64 {
    if s >= VT_N {
        rt_fatal(70);
        return 0;
    }
    let n = 0;
    let cur = s;
    let top = 0;        // reached the tip's child
    while top == 0 && n < VT_DEPTH fuel VT_DEPTH {
        vt_chain[n] = cur;
        n = n + 1;
        if vt_st[cur] == VtSt.Invalid {
            return VT_DEPTH + VtSt.Invalid;
        }
        let pd = bufaddr(vt_par) + cur * 32;
        if vt_have_tip == 0 || mem_eq(pd, bufaddr(vt_tip), 32) == 1 {
            top = 1;
        } else {
            let p = vt_find(pd);
            if p >= VT_N {
                return VT_NONE;
            }
            cur = p;
        }
    }
    if top == 0 {
        return VT_NONE;     // deeper than VT_DEPTH
    }
    if n == 0 || n > VT_DEPTH {
        rt_fatal(70);       // the loop stores at least one slot, at most VT_DEPTH
        return 0;
    }
    // reversed: slot i swaps with slot n - 1 - i for i < n / 2
    let i = 0;
    let j = n - 1;
    while i < j fuel VT_DEPTH {
        let t = vt_chain[i];
        vt_chain[i] = vt_chain[j];
        vt_chain[j] = t;
        i = i + 1;
        j = j - 1;
    }
    return n;
}

// The parent records (node/import.tl imp_advance's imp_p_*) of the last
// VT_ADN blocks advanced past, by block hash: vt_parent_at takes one instead
// of decoding the parent again (a whole block, only for its header).
const VT_ADN = 8;
var vt_ad_d: [u8; 256];          // VT_ADN * 32: the blocks' hashes
var vt_ad_sr: [u8; 256];         // their state roots
var vt_ad_ok: [u64; VT_ADN];
var vt_ad_num: [BlockNum; VT_ADN];
var vt_ad_ms: [Millis; VT_ADN];
var vt_ad_gl: [Gas; VT_ADN];
var vt_ad_gu: [Gas; VT_ADN];
var vt_ad_bf: [GasPrice; VT_ADN];
var vt_ad_ex: [u64; VT_ADN];
var vt_ad_bu: [u64; VT_ADN];
var vt_ad_next: u64;
var vt_n_adhit: u64;             // vt_parent_at calls that decoded nothing

// After imp_advance(0): keeps the parent record it set.
fn vt_ad_save() -> u64 {
    let i = vt_ad_next % VT_ADN;
    vt_ad_next = wadd(vt_ad_next, 1);
    vt_ad_ok[i] = 0;
    mem_copy(bufaddr(vt_ad_d) + 32 * i, imp_p_hash, 32);
    mem_copy(bufaddr(vt_ad_sr) + 32 * i, imp_p_state_root, 32);
    vt_ad_num[i] = imp_p_number;
    vt_ad_ms[i] = imp_p_ms;
    vt_ad_gl[i] = imp_p_gas_limit;
    vt_ad_gu[i] = imp_p_gas_used;
    vt_ad_bf[i] = imp_p_base_fee;
    vt_ad_ex[i] = imp_p_excess;
    vt_ad_bu[i] = imp_p_blob_used;
    vt_ad_ok[i] = 1;
    return 0;
}

// The parent record a block this node built and sealed itself leaves (as
// vt_ad_save keeps after imp_advance(0) decoded it): hash d32, state root
// sr, number, header ms, gas limit, gas used and base fee from the header
// its builder wrote (no blob gas: both blob fields 0). xe's seal
// (xe/xe_pipe.tl xe_seal_block), so neither the next proposal on it nor
// its finalization decodes the block for its header.
@span(d32, 32, sr, 32) fn vt_ad_built(d32: u64, sr: u64, num: BlockNum, ms: Millis, gl: Gas, gu: Gas, bf: GasPrice) -> u64 {
    let i = vt_ad_next % VT_ADN;
    vt_ad_next = wadd(vt_ad_next, 1);
    mem_copy(bufaddr(vt_ad_d) + 32 * i, d32, 32);
    mem_copy(bufaddr(vt_ad_sr) + 32 * i, sr, 32);
    vt_ad_num[i] = num;
    vt_ad_ms[i] = ms;
    vt_ad_gl[i] = gl;
    vt_ad_gu[i] = gu;
    vt_ad_bf[i] = bf;
    vt_ad_ex[i] = 0;
    vt_ad_bu[i] = 0;
    vt_ad_ok[i] = 1;
    return 0;
}

// The parent record of the block with hash d32 made current as
// imp_advance(0) would after decoding it: 1, else 0 (not kept).
@span(d32, 32) fn vt_ad_take(d32: u64) -> u64 {
    let i = 0;
    while i < VT_ADN fuel VT_ADN {
        if vt_ad_ok[i] == 1 && mem_eq(bufaddr(vt_ad_d) + 32 * i, d32, 32) == 1 {
            imp_have_parent = 1;
            mem_copy(imp_p_hash, d32, 32);
            if imp_b_defer == 0 {
                if_bh_put(vt_ad_num[i], d32);
            }
            mem_copy(imp_p_state_root, bufaddr(vt_ad_sr) + 32 * i, 32);
            imp_p_number = vt_ad_num[i];
            imp_p_ms = vt_ad_ms[i];
            imp_p_gas_limit = vt_ad_gl[i];
            imp_p_gas_used = vt_ad_gu[i];
            imp_p_base_fee = vt_ad_bf[i];
            imp_p_excess = vt_ad_ex[i];
            imp_p_blob_used = vt_ad_bu[i];
            vt_n_adhit = wadd(vt_n_adhit, 1);
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The parent record at block vt_chain[k - 1] (k == 0: the tip) without
// executing: the block hashes of the chain below it, then its header.
@grant(decode) fn vt_parent_at(k: u64) -> u64 {
    if k > VT_DEPTH {
        rt_fatal(70);
        return 0;
    }
    let i = 0;
    while i + 1 < k && i < VT_DEPTH fuel VT_DEPTH {
        let c = vt_link(i);
        if imp_b_defer == 0 {
            if_bh_put(vt_num[c], bufaddr(vt_dig) + c * 32);    // provisional under deferred sealing
        }
        i = i + 1;
    }
    // the parent's record as its last advance left it, else decoded again
    if k == 0 && vt_have_tip == 1 && vt_ad_take(bufaddr(vt_tip)) == 1 {
        return 0;
    }
    if k > 0 && vt_ad_take(bufaddr(vt_dig) + vt_link(k - 1) * 32) == 1 {
        return 0;
    }
    let e = 0;
    if k == 0 {
        e = vt_decode(vt_tip_raw, vt_tip_len);
    } else {
        e = vt_decode(vt_raw[vt_link(k - 1)], vt_len[vt_link(k - 1)]);
    }
    if e != 0 {
        return e;
    }
    imp_advance(0);
    vt_ad_save();
    return 0;
}

// The open block's seal (vt_ds), at site (a VtSite below: the hook or
// entry that ran it): its receipts kept, its overlay sealed, the state
// rewound to the tip (vt_ds_us its time). A block whose slot left meanwhile is dropped, not
// sealed (an overlay no slot names would never be pruned); that and a seal
// that fails count in vt_n_dsfail. 1 when a block was open.
fn vt_settle(site: VtSite) -> u64 {
    vt_sv_guard(site);               // a streamed block open (TL_SVER): ended first unless site leaves it
    if vt_ds == VtDs.None {
        return 0;
    }
    vt_ds = VtDs.None;
    let t0 = imp_now_us();
    vt_ds_gap = wsub(t0, vt_ds_t);
    vt_ds_site = site;
    vt_ds_rx = 0;
    vt_ds_sl = 0;
    if vt_find(bufaddr(vt_ds_d)) == VT_NONE {
        vt_n_dsfail = wadd(vt_n_dsfail, 1);
    } else {
        vt_rx_save(bufaddr(vt_ds_d), vt_ds_reached);
        vt_rx_bld_end();             // a streamed verify's entry (node/val_glue.tl vg_sv_open) filed
        let t1 = imp_now_us();
        vt_ds_rx = wsub(t1, t0);
        if ovl_seal(bufaddr(vt_ds_d)) != IfRes.Ok {
            vt_n_dsfail = wadd(vt_n_dsfail, 1);
        }
        vt_ds_sl = wsub(imp_now_us(), t1);
        vt_dsh_run();
    }
    vt_dsh_n = 0;
    vt_rewind_lazy();               // the overlay stays applied for its finalization
    vt_ds_us = wsub(imp_now_us(), t0);
    return 1;
}

// ---- streamed verify (TL_SVER: node/val_glue.tl vg_sv_*) ----
// A peer's block executes as its parts arrive (net/bparts.tl), open in the
// state from vt_sv_at until node_verify finishes it (vt_sv_finish) or it
// ends. The hooks that only take bytes, transactions or the state's reads
// (VtSite Dl, Intake, Txin, Gossip, Dwtx, Idle, Sload, Block, Bound,
// Sync: node_boundary and node_sync only read what the glue keeps) and the
// verdicts (Nverify, Verify: the glue finishes the stream there, and a
// verification of another block that must execute reaches vt_at) leave it
// open; any other site (At: an execution, Fin: a finalization's commit, a
// proposal, a boundary, a sync or the stop) ends it first (vt_sv_guard: xe's
// run unkept, the block dropped, the state rewound to the tip) and the block
// is then verified whole. A finalization that comes while it is open waits
// (vt_sv_defer, node/val_fin.tl node_finalized) until it ends.
machine VtSvLive {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var vt_sv_live: VtSvLive;          // a streamed block is open in the state
machine VtSvGone {
    No, Gone = 1;
    * -> No;
    * -> Gone;
}
var vt_sv_gone: VtSvGone;          // a hook ended the last one (the glue clears it)
var vt_n_sv_gone: u64;             // streamed blocks a hook ended
var vt_n_sv_site: [u64; 32];       // and by the hook's VtSite
const VT_SVC = 8192;               // a waiting finalization's certificate bytes at most
machine VtSvfOn {
    Off, On = 1;
    * -> Off;
    * -> On;
}
var vt_svf_on: VtSvfOn;            // a finalization waits (vt_sv_defer)
var vt_svf_d: [u8; 32];
var vt_svf_ep: Epoch;
var vt_svf_v: View;
machine VtSvfCp {
    None, Cert = 1;
    * -> None;
    * -> Cert;
}
var vt_svf_cp: VtSvfCp;            // it came with a certificate (vt_svf_c, vt_svf_cn bytes)
var vt_svf_cn: u64;
var vt_svf_c: [u8; 8192];
var vt_n_svf: u64;                 // finalizations that waited

fn vt_sv_guard(site: VtSite) -> u64 {
    if vt_sv_live == VtSvLive.Off {
        return 0;
    }
    if site == VtSite.Dl || site == VtSite.Intake || site == VtSite.Txin || site == VtSite.Gossip || site == VtSite.Dwtx || site == VtSite.Idle || site == VtSite.Sload || site == VtSite.Block || site == VtSite.Nverify || site == VtSite.Verify || site == VtSite.Bound || site == VtSite.Sync {
        return 0;
    }
    vt_sv_drop();
    vt_sv_gone = VtSvGone.Gone;
    vt_n_sv_gone = wadd(vt_n_sv_gone, 1);
    let si: u64 = site;
    if si < 32 {
        vt_n_sv_site[si] = wadd(vt_n_sv_site[si], 1);
    }
    return 1;
}

// The open streamed block dropped: xe's run unkept, the state rewound to
// the tip.
fn vt_sv_drop() -> u64 {
    if vt_sv_live == VtSvLive.Off {
        return 0;
    }
    vt_sv_live = VtSvLive.Off;
    xe_sv_abort();
    vt_rewind();
    return 0;
}

// The state at the post-state of the streamed block's parent par (the tip,
// or a verified block whose chain to the tip is kept as overlays), nothing
// open yet, the parent record (imp_p_*) loaded: 1 (vt_sv_live), else 0.
@span(par, 32) fn vt_sv_at(par: u64) -> u64 {
    vt_init();
    vt_settle(VtSite.Idle);          // a verified block's seal first (vt_ds): usually par
    if vt_sv_live == VtSvLive.On || ovl_on() == 0 || vt_have_tip == 0 {
        return 0;
    }
    let k = 0;
    if mem_eq(par, bufaddr(vt_tip), 32) == 0 {
        let s = vt_find(par);
        if s >= VT_N || vt_st[s] != VtSt.Valid {
            return 0;
        }
        let n = vt_path(s);
        if n == VT_NONE || n == 0 || n > VT_DEPTH {
            return 0;
        }
        if ovl_has(vt_dg(vt_link(n - 1))) == 0 {
            return 0;
        }
        k = n;
    }
    state_abort();
    let op = 0;
    if k > 0 {
        op = ovl_open(vt_dg(vt_link(k - 1)));
    } else {
        op = ovl_open(bufaddr(vt_tip));
    }
    if op != IfRes.Ok || vt_parent_at(k) != 0 {
        vt_rewind_rec();
        return 0;
    }
    vt_sv_live = VtSvLive.On;
    return 1;
}

// TL_SV_HELD (on by default, TL_SV_HELD=0 turns it off): a streamed
// block's pool entries marked with it
// (node/pr_held.tl), as vt_mp_hints marks a whole block's, so the next
// selection skips them while it is unfinalized instead of taking them
// again (with every pool holding the same transactions, a builder on top of
// a streamed parent selected the parent's own transactions, executed them
// as replays and sealed an empty block). The hashes it keys (mp_txh) are the
// ones the finalization's mp_seen_kept then reuses.
var vt_svh_k: [u8; 16] = "TL_SV_HELD=";
var vt_svh_on: u64;               // 0 until TL_SV_HELD is read, then its value + 1
var vt_n_svh: u64;                 // streamed blocks whose entries were marked
@grant(decode) @span(dg, 32) fn vt_sv_held(dg: u64) -> u64 {
    if vt_svh_on == 0 {
        vt_svh_on = mp_env_flag_d(bufaddr(vt_svh_k), 11, 1) + 1;
    }
    // (with xe's intake on the mempool file, pr_held.tl mh_xon, the pool
    // is empty and the marks are by hash: mh_xblock)
    if vt_svh_on == 1 || mh_enabled() == 0 || mp_on == MpWatch.Off || (mp_live == 0 && mh_xon != MhX.On) {
        return 0;
    }
    let n = vtx_pl(fld(0, B_TXS));
    if n == 0 || n > MP_HXN {
        return 0;
    }
    let num = imp_u(fld(0, 0), I_NUMBER);
    mh_begin(dg, num);
    if vtr_hx_use(dg, n) == 0 && vt_vs_hx_use(dg, n) == 0 {
        mp_hx_for(dg);
        if mp_txh(0) != n {
            return 0;
        }
    }
    let k = 0;
    while k < n && k < MP_HXN && mp_live > 0 fuel IMP_MAX_TX {
        mh_mark(mp_find(mp_hxp(k)));
        k = k + 1;
    }
    mh_xblock(dg, num, n);
    vt_n_svh = wadd(vt_n_svh, 1);
    return 0;
}

// With xe's intake on the mempool file (the pool empty, the marks by hash:
// pr_held.tl mh_xblock, ~32k entries a full block) a streamed block whose
// seal waits for its vote (vt_ds) is marked then too: vt_sv_finish keeps
// its transactions and number (vt_dsh_n, vt_dsh_num) and vt_settle marks
// them from the hashes kept for it (mempool.tl mp_hx: its parts', its
// transactions root worker's or its arrival's), so the marks, which only
// this validator's next selection reads, leave the time to its vote.
var vt_dsh_n: u64;                 // 0: none pending
var vt_dsh_num: u64;
var vt_n_dshx: u64;                // pending marks whose hashes were not kept (left unmarked)
fn vt_dsh_can() -> u64 {
    if vt_svh_on == 0 {
        vt_svh_on = mp_env_flag_d(bufaddr(vt_svh_k), 11, 1) + 1;
    }
    if vt_svh_on == 1 || mh_enabled() == 0 || mp_on == MpWatch.Off || mp_live != 0 || mh_xon != MhX.On {
        return 0;
    }
    return 1;
}
fn vt_dsh_run() -> u64 {
    let n = vt_dsh_n;
    vt_dsh_n = 0;
    if n == 0 || n > MP_HXN {
        return 0;
    }
    let d = bufaddr(vt_ds_d);
    let f = mp_hx_find(d);
    if f < MP_HXR && mp_hx_n[f & 7] == n {
        mp_hx_c = f;
    } else if vtr_hx_use(d, n) == 0 && vt_vs_hx_use(d, n) == 0 {
        vt_n_dshx = wadd(vt_n_dshx, 1);
        return 0;
    }
    mh_begin(d, vt_dsh_num);
    mh_xblock(d, vt_dsh_num, n);
    vt_n_svh = wadd(vt_n_svh, 1);
    return 0;
}

// node_verify's streamed block, slot s holding its bytes, its n
// transactions run into the open block (node/val_glue.tl vg_sv_take):
// vt_apply's checks on the bytes, then the open block's epilogue (xe_sv_end,
// node/import.tl imp_sv_end against its header, xe_vfy_end). Verified: the
// slot Valid, the block left open for its seal after the vote (vt_ds) as
// vt_at leaves one, 0. Else the code, the block dropped (the glue verifies
// it whole). tq: the TL_VTR worker's request for slot s's transactions
// root (vtr_post at the take, so it roots them while the tail runs), 0 to
// root them here.
@grant(decode) fn vt_sv_finish(s: u64, n: u64, tq: u64) -> u64 {
    if vt_sv_live == VtSvLive.Off || s >= VT_N {
        return ImpErr.UnavExec;
    }
    let t0 = imp_now_us();
    let dg = mem_sl(bufaddr(vt_dig), VT_N * 32, s * 32, 32);
    let e = vt_decode_kept(vt_raw[s], vt_len[s], dg);
    if e != 0 {
        e = ImpErr.TxInvalid;
    } else if mem_eq(bufaddr(imp_hash), dg, 32) == 0 {
        e = ImpErr.ParentHash;
    }
    let hdr = fld(0, 0);
    if e == 0 {
        vt_ap_ntx = vtx_pl(fld(0, B_TXS));
        e = imp_header_alone(hdr);
    }
    if e == 0 && imp_have_parent == 1 {
        e = imp_header_parent(hdr);
    }
    if e == 0 {
        imp_txr_defer = ImpTxr.Inline;
        if tq != 0 {
            imp_txr_defer = ImpTxr.Defer;
        }
        e = imp_body(0);
        imp_txr_defer = ImpTxr.Inline;
    }
    if e == 0 && imp_tx_root_checked != 1 && (imp_txr_left != ImpTxl.Left || tq == 0) {
        e = ImpErr.TxRoot;
    }
    let h = xe_sv_end();
    if e == 0 && h != n {
        e = ImpErr.UnavExec;
    }
    if e == 0 {
        e = imp_sv_end(n);
    }
    // the worker's root against the header's, after imp_sv_end's roots
    // (vtr_finish uses imp_root_m too); always taken once posted, so the
    // next request does not overwrite bytes under the worker
    vtr_hq = 0;
    if tq != 0 && imp_txr_left == ImpTxl.Left && imp_tx_root_checked != 1 {
        let te = vtr_finish(tq);
        if e == 0 {
            e = te;
        }
        vtr_hq = tq;             // its hashes for vt_sv_held (vtr_hx_use)
    }
    if e != 0 {
        // not this block's verdict: the whole-block verify gives it (its
        // XV and X lines), so nothing here counts or prints a refusal
        vt_sv_drop();
        return e;
    }
    xe_sv_close(0);
    imp_advance(0);
    vt_ad_save();
    vt_sv_live = VtSvLive.Off;
    vt_code[s] = 0;
    vt_mark_ok(s);
    if vt_ds_want == 1 && vt_ds == VtDs.None && vt_dsh_can() == 1 {
        vt_dsh_n = vt_ap_ntx;        // its marks after the vote too (vt_dsh_run)
        vt_dsh_num = imp_u(hdr, I_NUMBER);
    } else {
        vt_sv_held(dg);
    }
    if vt_ds_want == 1 && vt_ds == VtDs.None {
        vt_ds = VtDs.Open;           // sealed after the vote (vt_settle)
        mem_copy(bufaddr(vt_ds_d), dg, 32);
        vt_ds_reached = imp_reach_word();
        vt_ds_t = imp_now_us();
        vt_n_ds = wadd(vt_n_ds, 1);
    } else {
        vt_rx_save(dg, imp_reach_word());
        vt_rx_bld_end();
        if ovl_seal(dg) == IfRes.Ok {
            ovl_open(dg);
        } else {
            vt_n_dsfail = wadd(vt_n_dsfail, 1);
        }
    }
    let t1 = imp_now_us();
    vt_vx_note(0, wsub(t1, t0));
    vt_n_exec = wadd(vt_n_exec, 1);
    return 0;
}

// vt_node_verify's answer for a block vt_sv_finish just verified (no
// vt_settle: its block stays open for the seal after the vote): the parent,
// then the consensus context. 1, 0, or 2 (no slot).
@grant(decode) @span(parent, 32, digest, 32) fn vt_sv_verdict(parent: u64, digest: u64) -> u64 {
    vt_n_verify = wadd(vt_n_verify, 1);
    let s = vt_find(digest);
    if s >= VT_N {
        vt_n_pending = wadd(vt_n_pending, 1);
        return 2;
    }
    if mem_eq(bufaddr(vt_par) + s * 32, parent, 32) == 0 || vt_st[s] != VtSt.Valid {
        vt_n_invalid = wadd(vt_n_invalid, 1);
        return 0;
    }
    let ok = 1;
    if vt_ctx_on == 1 {
        ok = 0;
        vt_n_ctxdec = wadd(vt_n_ctxdec, 1);
        if vt_decode_hdr(vt_raw[s], vt_len[s]) == 0 && vt_ctx_ok_at(0) == 1 {
            ok = 1;
        }
    }
    if ok == 1 {
        vt_last_code = 0;
        vt_n_valid = wadd(vt_n_valid, 1);
        return 1;
    }
    vt_last_code = ImpErr.Extra;
    vt_n_invalid = wadd(vt_n_invalid, 1);
    return 0;
}

// node/val_fin.tl node_finalized while a streamed block is open: the
// finalization kept (its digest, epoch, view and certificate) for
// node_fin_late once the block ends, 1. A second one, or a certificate past
// VT_SVC bytes, ends the stream instead (both commit then, in order), 0;
// none open, 0.
@span(d, 32, cert, cn) fn vt_sv_defer(d: u64, ep: Epoch, v: View, cert: u64, cn: u64) -> u64 {
    if vt_sv_live == VtSvLive.Off {
        return 0;
    }
    if vt_svf_on == VtSvfOn.On || cn > VT_SVC {
        vt_sv_guard(VtSite.Final);
        return 0;
    }
    mem_copy(bufaddr(vt_svf_d), d, 32);
    vt_svf_ep = ep;
    vt_svf_v = v;
    vt_svf_cp = VtSvfCp.None;
    vt_svf_cn = 0;
    if cert != 0 {
        vt_svf_cp = VtSvfCp.Cert;
        if cn > 0 {
            mem_copy(mem_sl(bufaddr(vt_svf_c), VT_SVC, 0, cn), cert, cn);
        }
        vt_svf_cn = cn;
    }
    vt_svf_on = VtSvfOn.On;
    vt_n_svf = wadd(vt_n_svf, 1);
    return 1;
}

// Positions the state and the parent record at the post-state of
// vt_chain[0..n) (n == 0: the tip), with a block open on it for the next
// execution. On the full state the blocks below the deepest one with an
// overlay are not executed, and each block executed is kept as its
// overlay. mark 1: each executed block's verdict goes to vt_st / vt_code
// (vt_node_verify); ctx 1: the last one's consensus context is checked.
// 0, else the import code of the block that failed (index vt_at_i) with
// the state rewound to the tip.
@drain(VT_DEPTH) fn vt_at(n: u64, mark: u64, ctx: u64) -> u64 {
    if n > VT_DEPTH {
        px_exit(70);
        return 0;
    }
    vt_settle(VtSite.At);
    let k = 0;
    let ov = 0;
    let q = imp_now_us();
    if ovl_on() == 1 && vt_have_tip == 1 {
        k = n;
        while k > 0 && ovl_has(vt_dg(vt_link(k - 1))) == 0 fuel VT_DEPTH {
            k = k - 1;
        }
        state_abort();
        q = vt_nv(2, q);
        let op = 0;
        if k > 0 {
            op = ovl_open(vt_dg(vt_link(k - 1)));
        } else {
            op = ovl_open(bufaddr(vt_tip));
        }
        q = vt_nv(3, q);
        if op == IfRes.Ok && vt_parent_at(k) == 0 {
            ov = 1;
            vt_n_cached = wadd(vt_n_cached, k);
        } else {
            k = 0;
        }
        q = vt_nv(4, q);
    }
    if ov == 0 {
        vt_rewind_rec();
        vt_nv(5, q);
    }
    let i = k;
    while i < n fuel VT_DEPTH {
        let c = vt_link(i);
        let cx = 0;
        if ctx == 1 && i + 1 == n {
            cx = 1;
        }
        let t0 = imp_now_us();
        // TL_PIPE_VERIFY: the last block's state root left to the glue, on
        // the vt_ds path only (the block stays open below)
        if ov == 1 && mark == 1 && vt_ds_want == 1 && vt_vr_want == 1 && i + 1 == n && vt_ds == VtDs.None && x4s_on() == 0 {
            imp_v_post = ImpVp.On;
        }
        imp_v_posted = ImpVp.Off;
        let e = vt_apply(c, cx);
        imp_v_post = ImpVp.Off;
        let t1 = imp_now_us();
        if t1 < t0 {
            px_exit(70);       // imp_now_us went back
            return 0;
        }
        vt_vx_note(e, t1 - t0);
        vt_n_exec = wadd(vt_n_exec, 1);
        if mark == 1 {
            vt_code[c] = e;
            let v = vt_verdict(e);
            if v == 0 {
                vt_mark_bad(c);
            } else if v == 1 && imp_v_posted == ImpVp.Off {
                // (a block whose root was left to the glue stays held: no
                // verdict before its root compares)
                vt_mark_ok(c);
            }
        }
        if e != 0 {
            vt_at_i = i;
            vt_rewind();
            return e;
        }
        let q2 = vt_nv(13, t1);
        if ov == 1 && mark == 1 && vt_ds_want == 1 && i + 1 == n && vt_ds == VtDs.None {
            // sealed after the vote (vt_settle; never with one open: every
            // reader of the state settles first)
            vt_ds = VtDs.Open;
            mem_copy(bufaddr(vt_ds_d), vt_dg(c), 32);
            vt_ds_reached = imp_reach_word();
            vt_ds_t = imp_now_us();
            vt_n_ds = wadd(vt_n_ds, 1);
        } else {
            vt_rx_save(bufaddr(vt_dig) + c * 32, imp_reach_word());
            q2 = vt_nv(14, q2);
            if ov == 1 {
                if ovl_seal(vt_dg(c)) == IfRes.Ok {
                    q2 = vt_nv(15, q2);
                    ovl_open(vt_dg(c));
                    vt_nv(16, q2);
                } else {
                    ov = 0;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// The timing of a block vt_apply just ran (e its code, us its time).
fn vt_vx_note(e: u64, us: u64) -> u64 {
    let n = 0;
    if e == 0 {
        n = vt_ap_ntx;
    }
    vt_vx_n = wadd(vt_vx_n, 1);
    vt_vx_us = wadd(vt_vx_us, us);
    vt_vx_tx = wadd(vt_vx_tx, n);
    vt_vx_last = us;
    vt_vx_ltx = n;
    return 0;
}

// Drops the overlays whose block left the slots (evicted, or a fork below
// the tip) or never verified.
var vt_pd: [u8; 32];             // vt_prune: an overlay digest
@drain(65536) fn vt_prune() -> u64 {
    let m = ovl_max();
    let i = 0;
    while i < m fuel 65536 {
        let d = ovl_nth(i);
        if d != 0 {
            mem_copy(bufaddr(vt_pd), d, 32);
            let s = vt_find(bufaddr(vt_pd));
            if s >= VT_N || vt_st[s] != VtSt.Valid {
                ovl_drop(bufaddr(vt_pd));
            }
        }
        i = i + 1;
    }
    return 0;
}

@total fn vt_verdict(e: u64) -> u64 {
    if e == 0 {
        return 1;
    }
    if e > 100 {
        return 2;
    }
    return 0;
}

@grant(decode) @span(parent, 32, digest, 32) fn vt_node_verify(parent: u64, digest: u64) -> u64 {
    let q = imp_now_us();
    vt_init();
    vt_settle(VtSite.Verify);
    vt_n_verify = wadd(vt_n_verify, 1);
    let s = vt_find(digest);
    if s >= VT_N {
        vt_n_pending = wadd(vt_n_pending, 1);
        return 2;
    }
    if mem_eq(bufaddr(vt_par) + s * 32, parent, 32) == 0 {
        vt_n_invalid = wadd(vt_n_invalid, 1);
        return 0;
    }
    if vt_st[s] == VtSt.Invalid {
        vt_n_invalid = wadd(vt_n_invalid, 1);
        return 0;
    }
    // its state root still being compared (TL_PIPE_VERIFY: the glue builds
    // on it): pending, never verified by its kept overlay
    if vt_pv_is(digest) == 1 {
        vt_n_pending = wadd(vt_n_pending, 1);
        return 2;
    }
    // executed already (verified, kept as an overlay, or our own build):
    // only the consensus context is left to check
    if vt_st[s] == VtSt.Valid || ovl_has(digest) == 1 {
        let ok = 1;
        if vt_ctx_on == 1 {
            // only the header's context is read: its header decoded alone
            // (the block decoded whole when it executed)
            ok = 0;
            vt_n_ctxdec = wadd(vt_n_ctxdec, 1);
            if vt_decode_hdr(vt_raw[s], vt_len[s]) == 0 && vt_ctx_ok_at(0) == 1 {
                ok = 1;
            }
        }
        if ok == 1 {
            vt_mark_ok(s);
            vt_n_valid = wadd(vt_n_valid, 1);
            return 1;
        }
        vt_last_code = ImpErr.Extra;
        vt_n_invalid = wadd(vt_n_invalid, 1);
        return 0;
    }
    q = vt_nv(0, q);
    let n = vt_path(s);
    q = vt_nv(1, q);
    if n == VT_NONE {
        vt_n_pending = wadd(vt_n_pending, 1);
        return 2;
    }
    if n == VT_DEPTH + VtSt.Invalid {
        vt_mark_bad(s);
        vt_n_invalid = wadd(vt_n_invalid, 1);
        return 0;
    }
    let e = vt_at(n, 1, 1);
    q = imp_now_us();
    if vt_ds == VtDs.None {
        vt_rewind_lazy();           // its overlays stay applied (vt_at rewound a failure)
    }
    vt_nv(17, q);
    vt_last_code = e;
    let r = vt_verdict(e);
    if r == 1 {
        if imp_v_posted == ImpVp.Off {
            vt_n_valid = wadd(vt_n_valid, 1);   // (else the glue counts its verdict)
        }
    } else if r == 0 {
        vt_n_invalid = wadd(vt_n_invalid, 1);
    } else {
        vt_n_pending = wadd(vt_n_pending, 1);
    }
    return r;
}

@span(digest, 32) fn vt_node_certify(digest: u64) -> u64 {
    vt_init();
    // no vt_settle: a Valid block's certification reads its slot alone, and
    // a held one is verified through vt_node_verify, which settles
    let s = vt_find(digest);
    if s >= VT_N {
        return 2;
    }
    // every state decided (no _ arm: a new or forgotten state is 80)
    match VtSt(vt_st[s]) {
        VtSt.Invalid => {
            return 0;
        }
        VtSt.Have => {
            // held, never verified (notarized by others while our own
            // notarize vote came from the journal): verify it on its
            // parent now
            mem_copy(bufaddr(vt_h), bufaddr(vt_par) + s * 32, 32);
            let r = vt_node_verify(bufaddr(vt_h), digest);
            if r != 1 {
                return r;
            }
        }
        VtSt.Valid => {
        }
        VtSt.Empty => {
            return 2;               // vt_find takes no empty slot
        }
    }
    if vt_st[s] != VtSt.Valid {
        return 2;
    }
    if vt_ms[s] > vt_now_ms() {
        return 2;
    }
    return 1;
}

// Makes the decoded block in slot s the finalized tip.
@effect(final) fn vt_set_tip(s: VtLink) -> u64 {
    if s >= VT_N {
        rt_fatal(70);
        return 0;
    }
    // the tip's bytes become the slot's own (vt_tip_sl1), not a copy (an
    // 8 MiB block took ~2.2 ms of each finalize on the leader at 300k tx/s
    // offered); a buffer the tip held of its own is the spare
    if vt_tip_sl1 == 0 {
        vt_spare = vt_tip_raw;
    }
    vt_tip_raw = vt_raw[s];
    vt_tip_sl1 = s + 1;
    vt_tip_len = vt_len[s];
    vt_tip_num = vt_num[s];
    vt_tip_ms = vt_ms[s];
    mem_copy(bufaddr(vt_tip), bufaddr(vt_dig) + s * 32, 32);
    vt_have_tip = 1;
    return 0;
}

// Anchors the node at a block known final (genesis, or the first block of
// a follow run) without executing it: its bytes become the tip.
@grant(decode) fn vt_anchor(bytes: u64, len: Len) -> u64 {
    vt_init();
    if len > VT_SLOTB || vt_decode(bytes, len) != 0 {
        return 1;               // past the tip's buffer (vt_keep_tip), or no block
    }
    let b = vt_keep_tip(bytes, len);
    vt_tip_len = len;
    vt_tip_num = imp_u(fld(0, 0), I_NUMBER);
    vt_tip_ms = imp_ms(fld(0, 0));
    mem_copy(bufaddr(vt_tip), bufaddr(imp_hash), 32);
    vt_have_tip = 1;
    state_commit();
    ovl_head(bufaddr(vt_tip));
    imp_advance(0);
    return 0;
}

// Frees every slot at or below the new tip.
@total @drain(VT_N) fn vt_free_below() -> u64 {
    let k = 0;
    while k < VT_N fuel VT_N {
        if vt_st[k] != VtSt.Empty && vt_num[k] <= vt_tip_num {
            let o = vt_occ_of(k);
            if o != 0 {
                vt_drop(o);
            }
            if vt_used > 0 {
                vt_used = vt_used - 1;
            }
        }
        k = k + 1;
    }
    return 0;
}

// Receipts of executed blocks for the JSON-RPC (vt_wants_receipts): a block
// executed while verified (vt_at) or built here (node/propose.tl pr_seal,
// xe/xe_pipe.tl xe_seal_block) keeps, by digest, what node/rpc.tl
// rpc_after_block takes from its execution (the senders, imp_kept and its
// logs, how far it got), so vt_fin_ovl commits it from its overlay without
// executing it a second time for its receipts. Execution is a function of
// the parent state and the block, so they are the receipts that execution
// would give. VT_RXN entries keyed by digest: a save takes the entry that
// already holds its block, else a free one (the lowest, so the few a
// pipeline keeps busy are the ones whose pages are warm), else the one of
// the lowest block number (vt_n_rxevict); finalization frees its block's
// entry (vt_rx_commit). An entry is one mapping made at start-up (vt_init)
// holding import.tl's buffers in a row: the
// senders at 0, the kept words at IMP_KEPT_REC, the fee payers at
// 2 * IMP_KEPT_REC, the logs at 3 * IMP_KEPT_REC. VT_RX 0 executes again as before.
// vt_n_rx (finalized blocks executed again for their receipts) and
// vt_n_rxhit go on the F and XP lines.
const VT_RX = 1;
const VT_RXN = 32;
var vt_rx_dig: [u8; 1024];         // VT_RXN * 32
var vt_rx_ok: [u64; 32];
var vt_rx_mem: [u64; 32];
var vt_rx_cap: [u64; 32];
var vt_rx_num: [u64; 32];
var vt_rx_n: [u64; 32];
var vt_rx_used: [u64; 32];
var vt_rx_reached: [u64; 32];
var vt_rx_next: u64;               // unused: kept for the line printers' layout
var vt_n_rxsave: u64;
var vt_n_rxhit: u64;
var vt_n_rxevict: u64;             // saves that took an unfinalized block's entry
// xe's filer (src-tl/xe/xe_fin.tl, TL_XE_FIN_W=1): vt_init maps every
// entry shared before the filer's fork (vt_rx_pid: the process that mapped
// them, 0 when private), so a committed block's job names its entry
// instead of carrying its receipts; the entry is held (vt_rx_pin: the job
// ring's position the filer must release, 0 none) until the filer took
// that job.
var vt_rx_pid: u64;
var vt_k_fw: [u8; 16] = "TL_XE_FIN_W=";
var vt_rx_pin: [u64; 32];
var vt_rx_cur: u64;                // vt_rx_commit's entry + 1 while it files (0 none)
var vt_n_rxwait: u64;              // saves skipped: every entry held for the filer
// The entry a build executes straight into (vt_rx_bld_on), + 1: 0 none.
// vt_rx_pick never hands it out while it is.
var vt_rx_bld1: u64;
var vt_n_rxdir: u64;               // saves whose receipts the build wrote in place (no copy)

// An entry's mapping: import.tl's buffers in a row (3 * IMP_KEPT_REC +
// IMP_KEPT_CAP: the senders, the kept words, the fee payers, the logs) and
// 8 bytes; its pages are touched only as used.
const VT_RXCAP = 73400328;
@trusted("vt_rx_mem[e] / vt_rx_cap[e] are assigned together only in vt_init, to nd_mmap(VT_RXCAP) or nd_mmap_shared(VT_RXCAP) (each halts when the mapping fails) / VT_RXCAP, and never unmapped, so vt_rx_mem[e] maps vt_rx_cap[e] bytes; halts unless e < VT_RXN, vt_rx_mem[e] != 0 and off + k <= vt_rx_cap[e]") @span(return, k) fn vtx_rxm(e: u64, off: u64, k: u64) -> u64 {
    if e >= VT_RXN || vt_rx_mem[e] == 0 || off > vt_rx_cap[e] || k > vt_rx_cap[e] - off { rt_fatal(70); return 0; }
    return vt_rx_mem[e] + off;
}
// The first n bytes of src (a span of sn bytes) into dst: by x86_jit.tl's
// rep movsb (xj_copy) from 4 KiB on, a few times faster than rlp_copy on
// the megabytes of a block's receipts.
@span(dst, n, src, sn) fn vt_copy(dst: u64, src: u64, sn: u64, n: u64) -> u64 {
    if n < 4096 || xj_cpf == 0 {
        return rlp_copy_from(dst, n, 0, src, sn, 0, n);
    }
    return xj_copy(dst, mem_sl(src, sn, 0, n), n);
}

// The entry keeping block d32's receipts, else VT_RXN.
@span(d32, 32) fn vt_rx_find(d32: u64) -> u64 {
    let e = 0;
    while e < VT_RXN fuel VT_RXN {
        if vt_rx_ok[e] == 1 && mem_eq(bufaddr(vt_rx_dig) + 32 * e, d32, 32) == 1 {
            return e;
        }
        e = e + 1;
    }
    return VT_RXN;
}

// The entry a save of block d32 takes: its own, else the lowest free one,
// else the one of the lowest block number (counted: vt_n_rxevict).
@span(d32, 32) fn vt_rx_pick(d32: u64) -> u64 {
    let f = vt_rx_find(d32);
    if f < VT_RXN {
        return f;
    }
    let low = VT_RXN;
    let held = VT_RXN;
    let e = 0;
    while e < VT_RXN fuel VT_RXN {
        if e + 1 == vt_rx_bld1 {
            held = e;           // the running build's (vt_rx_bld_on)
        } else if vt_rx_ok[e] == 0 {
            if vt_rx_pin[e] == 0 {
                return e;
            }
            held = e;           // the filer's still (xe/xe_fin.tl xfw_rx_release frees it)
        } else if low >= VT_RXN || vt_rx_num[e] < vt_rx_num[low] {
            low = e;
        }
        e = e + 1;
    }
    if low >= VT_RXN && held < VT_RXN {
        // every entry free but still the filer's (xfw_post): none kept
        // (never at the filer's lag; its block executes again at its
        // finalization, vt_fin_ovl, as one evicted would)
        vt_n_rxwait = wadd(vt_n_rxwait, 1);
        return VT_RXN;
    }
    vt_n_rxevict = wadd(vt_n_rxevict, 1);
    return low;
}

// xe/xe_fin.tl xfw_post: entry e1 - 1 (vt_rx_commit's) when the receipts
// it files are that shared entry's rows in place (vt_rx_alias), else
// VT_RXN.
fn vt_rx_inplace() -> u64 {
    if vt_rx_pid == 0 || vt_rx_cur == 0 || vt_rx_cur > VT_RXN || imp_kv == 0 {
        return VT_RXN;
    }
    let e = vt_rx_cur - 1;
    if imp_kv != vtx_rxm(e, IMP_KEPT_REC, IMP_KEPT_REC) || imp_kvl != vtx_rxm(e, 3 * IMP_KEPT_REC, IMP_KEPT_CAP) || imp_senders != vtx_rxm(e, 0, IMP_KEPT_REC) {
        return VT_RXN;
    }
    if vt_rx_n[e] != imp_kept_n || vt_rx_used[e] != imp_kept_used {
        return VT_RXN;
    }
    return e;
}

@span(d32, 32) fn vt_rx_save(d32: u64, reached: u64) -> u64 {
    if VT_RX == 0 || vt_wants_receipts() == 0 || imp_kept_over == 1 || imp_exec_reached == ImpReach.None || imp_exec_reached == ImpReach.Senders {
        return 0;
    }
    if vt_rx_pid != 0 && nd_getpid() != vt_rx_pid {
        return 0;           // a child of the process that mapped the entries shared (vt_init): its writes would be theirs
    }
    let n = imp_kept_n;
    let u = imp_kept_used;
    // the build's own entry, when its execution wrote there (vt_rx_bld_on)
    let dir = 0;
    let e = VT_RXN;
    if vt_rx_bld1 != 0 && vt_rx_bld1 <= VT_RXN && vt_rx_find(d32) == VT_RXN && vt_rx_bld_aimed(vt_rx_bld1 - 1) == 1 {
        e = vt_rx_bld1 - 1;
        dir = 1;
    } else {
        e = vt_rx_pick(d32);
    }
    if e == VT_RXN && vt_rx_pid != 0 {
        return 0;           // every entry the filer's (vt_rx_pick)
    }
    if n > IMP_MAX_TX || u > IMP_KEPT_CAP || e >= VT_RXN {
        rt_fatal(70);       // past imp_kept's and imp_kept_logs' mappings (node/import.tl), or vt_rx_*'s
        return 0;
    }
    vt_rx_ok[e] = 0;
    if VT_RXCAP > vt_rx_cap[e] {
        return 0;           // never: vt_init maps every entry at VT_RXCAP
    }
    let k = n * 32;
    if dir == 1 {
        vt_n_rxdir = wadd(vt_n_rxdir, 1);
    } else {
        vt_copy(vtx_rxm(e, 0, k), imp_senders_m(), IMP_KEPT_REC, k);
        vt_copy(vtx_rxm(e, IMP_KEPT_REC, k), imp_kept_m(), IMP_KEPT_REC, k);
        vt_copy(vtx_rxm(e, 3 * IMP_KEPT_REC, u), imp_kept_logs_m(), IMP_KEPT_CAP, u);
    }
    if imp_kept_fp != ImpFp.Off {
        vt_copy(vtx_rxm(e, 2 * IMP_KEPT_REC, k), bufaddr(imp_kept_fpb), IMP_KEPT_REC, k);   // the fee payers (node/import.tl imp_kept_fp)
    }
    mem_copy(bufaddr(vt_rx_dig) + 32 * e, d32, 32);
    vt_rx_num[e] = imp_kept_num;
    vt_rx_n[e] = n;
    vt_rx_used[e] = u;
    vt_rx_reached[e] = reached;
    vt_rx_ok[e] = 1;
    vt_n_rxsave = wadd(vt_n_rxsave, 1);
    return 1;
}

// A forked build's receipts for the validator (node/propose.tl
// pr_fx_child, pr_fx_take), in the n-byte mapping q: block d32's kept
// receipts (vt_rx_load) at offset ro (their count, log bytes and block
// number, then the senders, the kept words and the logs) and ro at offset
// at; 1 when written.
var vt_rxh: [u8; 24];
@span(d32, 32, q, n) fn vt_rx_put(d32: u64, q: u64, n: u64, ro: u64, at: u64) -> u64 {
    if VT_RX == 0 || imp_keep == 0 || n < 8 || at > n - 8 || ro < 8 || ro > n {
        return 0;
    }
    let e = vt_rx_find(d32);
    if e >= VT_RXN {
        return 0;
    }
    let m = n - ro;
    let kn = vt_rx_n[e];
    let ku = vt_rx_used[e];
    if kn > IMP_MAX_TX || ku > IMP_KEPT_CAP || m < 24 || kn * 64 + ku > m - 24 {
        return 0;
    }
    vt_n_rxhit = wadd(vt_n_rxhit, 1);
    store64(bufaddr(vt_rxh), kn);
    store64(bufaddr(vt_rxh) + 8, ku);
    store64(bufaddr(vt_rxh) + 16, vt_rx_num[e]);
    let r = q + ro;
    let k = kn * 32;
    mem_copy(r, bufaddr(vt_rxh), 24);
    vt_copy(mem_sl(q, n, ro + 24, k), vtx_rxm(e, 0, k), k, k);
    vt_copy(mem_sl(q, n, ro + 24 + k, k), vtx_rxm(e, IMP_KEPT_REC, k), k, k);
    vt_copy(mem_sl(q, n, ro + 24 + 2 * k, ku), vtx_rxm(e, 3 * IMP_KEPT_REC, ku), ku, ku);
    store64(q + at, ro);
    return 1;
}

// The receipts vt_rx_put wrote in q (n bytes, their offset at offset at,
// 0 none), kept for block d32 as its own execution's would be
// (vt_rx_save); 1 when kept.
@span(d32, 32, q, n) fn vt_rx_take(d32: u64, q: u64, n: u64, at: u64) -> u64 {
    if imp_keep == 0 || n < 8 || at > n - 8 {
        return 0;
    }
    let ro = load64(q + at);
    if ro < 8 || ro > n {
        return 0;
    }
    let m = n - ro;
    if m < 24 {
        return 0;
    }
    let r = q + ro;
    mem_copy(bufaddr(vt_rxh), r, 24);
    let kn = load64(bufaddr(vt_rxh));
    let ku = load64(bufaddr(vt_rxh) + 8);
    if kn > IMP_MAX_TX || ku > IMP_KEPT_CAP || kn * 64 + ku > m - 24 {
        return 0;
    }
    mem_copy(imp_senders, r + 24, kn * 32);
    mem_copy(imp_kept, r + 24 + kn * 32, kn * 32);
    mem_copy(imp_kept_logs, r + 24 + kn * 64, ku);
    imp_kept_n = kn;
    imp_kept_used = ku;
    imp_kept_num = load64(bufaddr(vt_rxh) + 16);
    imp_kept_over = 0;
    imp_reach_set(2);
    return vt_rx_save(d32, 3);
}

// The kept receipts of block d32 back where rpc_after_block reads them;
// its entry + 1, 0 none.
@span(d32, 32) fn vt_rx_load(d32: u64) -> u64 {
    if VT_RX == 0 {
        return 0;
    }
    let e = vt_rx_find(d32);
    if e >= VT_RXN {
        return 0;
    }
    let n = vt_rx_n[e];
    let u = vt_rx_used[e];
    if n > IMP_MAX_TX || u > IMP_KEPT_CAP {
        rt_fatal(70);   // vt_rx_save keeps n <= IMP_MAX_TX, u <= IMP_KEPT_CAP
        return 0;
    }
    let k = n * 32;
    vt_copy(mem_sl(imp_senders_m(), IMP_KEPT_REC, 0, k), vtx_rxm(e, 0, k), k, k);
    vt_copy(mem_sl(imp_kept_m(), IMP_KEPT_REC, 0, k), vtx_rxm(e, IMP_KEPT_REC, k), k, k);
    vt_copy(mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, 0, u), vtx_rxm(e, 3 * IMP_KEPT_REC, u), u, u);
    if imp_kept_fp != ImpFp.Off {
        vt_copy(mem_sl(bufaddr(imp_kept_fpb), IMP_KEPT_REC, 0, k), vtx_rxm(e, 2 * IMP_KEPT_REC, k), k, k);
    }
    imp_kept_num = vt_rx_num[e];
    imp_kept_n = n;
    imp_kept_used = u;
    imp_kept_over = 0;
    imp_reach_set(vt_rx_reached[e]);
    vt_n_rxhit = wadd(vt_n_rxhit, 1);
    return e + 1;
}

// vt_rx_load without the copy, for vt_fin_ovl's commit: node/import.tl's
// senders pointer (imp_senders) and its kept words' and logs' getters
// (imp_kv, imp_kvl under imp_kept_m, imp_kept_logs_m) aimed at entry e's own
// rows (vtx_rxm) until vt_rx_unalias puts them back (the fee payers, a
// static buffer, are copied); imp_kv != 0 while they are. The copy-in was
// ~2.2 ms of each finalize on the leader at 300k tx/s offered; nothing
// between the two writes those rows (the next build starts after the
// commit), and vt_rx_commit frees the entry. Its entry + 1, 0 none.
var vt_rxv_s: u64;                 // the senders pointer vt_rx_unalias puts back
@span(d32, 32) fn vt_rx_alias(d32: u64) -> u64 {
    if VT_RX == 0 || imp_senders == 0 || imp_kept == 0 || imp_kept_logs == 0 {
        return vt_rx_load(d32);
    }
    let e = vt_rx_find(d32);
    if e >= VT_RXN {
        return 0;
    }
    let n = vt_rx_n[e];
    let u = vt_rx_used[e];
    if n > IMP_MAX_TX || u > IMP_KEPT_CAP {
        return vt_rx_load(d32);   // vt_rx_save keeps n <= IMP_MAX_TX, u <= IMP_KEPT_CAP; its checks
    }
    vt_rx_unalias();
    vt_rxv_s = imp_senders;
    imp_senders = vtx_rxm(e, 0, IMP_KEPT_REC);
    imp_kv = vtx_rxm(e, IMP_KEPT_REC, IMP_KEPT_REC);
    imp_kvl = vtx_rxm(e, 3 * IMP_KEPT_REC, IMP_KEPT_CAP);
    let k = n * 32;
    if imp_kept_fp != ImpFp.Off {
        vt_copy(mem_sl(bufaddr(imp_kept_fpb), IMP_KEPT_REC, 0, k), vtx_rxm(e, 2 * IMP_KEPT_REC, k), k, k);
    }
    imp_kept_num = vt_rx_num[e];
    imp_kept_n = n;
    imp_kept_used = u;
    imp_kept_over = 0;
    imp_reach_set(vt_rx_reached[e]);
    vt_n_rxhit = wadd(vt_n_rxhit, 1);
    return e + 1;
}

// node/import.tl's own rows back after vt_rx_alias.
// While vt_rx_bld_on's entry is reserved (vt_rx_bld1) the rows go back to
// it instead, so a commit's alias between a follower's verify and its
// vt_rx_save (vt_settle) leaves its receipts where they are written.
@total fn vt_rx_unalias() -> u64 {
    if imp_kv != 0 {
        if vt_rxv_s != 0 {
            imp_senders = vt_rxv_s;
        }
        imp_kv = 0;
        imp_kvl = 0;
    }
    let b = vt_rx_bld1;
    if b != 0 && b <= VT_RXN && imp_senders != 0 && vt_rx_mem[b - 1] != 0 && vt_rx_cap[b - 1] >= VT_RXCAP {
        vt_rxv_s = imp_senders;
        imp_senders = vtx_rxm(b - 1, 0, IMP_KEPT_REC);
        imp_kv = vtx_rxm(b - 1, IMP_KEPT_REC, IMP_KEPT_REC);
        imp_kvl = vtx_rxm(b - 1, 3 * IMP_KEPT_REC, IMP_KEPT_CAP);
    }
    return 0;
}

// A build's receipts written straight into a kept entry (xe/xe_pipe.tl
// xg_propose1, TL_XE=4 with the filer's shared entries): before its
// execution, a free entry is reserved (vt_rx_bld1; vt_rx_pick skips it)
// and node/import.tl's senders pointer and kept words' and logs' getters
// aimed at its rows, as vt_rx_alias aims them for a commit (the sealer Z
// reads the kept rows there too: xe/xe_x4.tl x4_zrx); vt_rx_save then
// files the block in that entry without copying its receipts (~10 MB at
// a full block: ~2.2 ms of each seal on the leader), and vt_rx_bld_end
// puts the import's own rows back. Its entry + 1, 0 none (the build
// writes the import's own rows and vt_rx_save copies, as before).
@total fn vt_rx_bld_on() -> u64 {
    vt_rx_bld_end();
    if VT_RX == 0 || vt_rx_pid == 0 || imp_kv != 0 || imp_senders == 0 || imp_kept == 0 || imp_kept_logs == 0 {
        return 0;
    }
    if nd_getpid() != vt_rx_pid {
        return 0;
    }
    let e = 0;
    let f = VT_RXN;
    while e < VT_RXN fuel VT_RXN {
        if f == VT_RXN && vt_rx_ok[e] == 0 && vt_rx_pin[e] == 0 && vt_rx_mem[e] != 0 && vt_rx_cap[e] >= VT_RXCAP {
            f = e;
        }
        e = e + 1;
    }
    if f >= VT_RXN {
        return 0;
    }
    vt_rx_bld1 = f + 1;
    vt_rxv_s = imp_senders;
    imp_senders = vtx_rxm(f, 0, IMP_KEPT_REC);
    imp_kv = vtx_rxm(f, IMP_KEPT_REC, IMP_KEPT_REC);
    imp_kvl = vtx_rxm(f, 3 * IMP_KEPT_REC, IMP_KEPT_CAP);
    return f + 1;
}

// 1 while node/import.tl's rows are still entry e's (vt_rx_bld_on's aim:
// a commit's vt_rx_alias in between puts them back).
@total fn vt_rx_bld_aimed(e: u64) -> u64 {
    if e >= VT_RXN || vt_rx_mem[e] == 0 || vt_rx_cap[e] < VT_RXCAP {
        return 0;
    }
    if imp_kv != vtx_rxm(e, IMP_KEPT_REC, IMP_KEPT_REC) || imp_kvl != vtx_rxm(e, 3 * IMP_KEPT_REC, IMP_KEPT_CAP) || imp_senders != vtx_rxm(e, 0, IMP_KEPT_REC) {
        return 0;
    }
    return 1;
}

// vt_rx_bld_on undone: the import's own rows back, the entry no longer
// reserved (kept if vt_rx_save filed it, free otherwise).
@total fn vt_rx_bld_end() -> u64 {
    let b = vt_rx_bld1;
    if b != 0 {
        vt_rx_bld1 = 0;
        if b <= VT_RXN && vt_rx_bld_aimed(b - 1) == 1 {
            vt_rx_unalias();
        }
    }
    return 0;
}

// The RPC store's time in vt_committed since node/val_fin.tl vg_commit
// zeroed it (us): the F line's rpc_us, taken out of its st_us.
var vt_fus_rpc: u64;

// vt_committed(c), then the receipts entry e1 - 1 vt_rx_load took (0 none)
// freed: its block is final.
@effect(final) fn vt_rx_commit(c: u64, e1: u64) -> u64 {
    let t = imp_now_us();
    vt_rx_cur = e1;
    let r = vt_committed(c);
    vt_rx_cur = 0;
    vt_rx_unalias();
    vt_fus_rpc = wadd(vt_fus_rpc, wsub(imp_now_us(), t));
    if e1 > 0 && e1 <= VT_RXN {
        vt_rx_ok[e1 - 1] = 0;
    }
    return r;
}

// vt_node_finalized on the full state: the n blocks of vt_chain are committed
// from their overlays (executing those that have none), each executed once
// more on the committed state when the RPC wants its receipts and its own
// execution's were not kept (vt_rx_load).
// 1 when each of the n blocks vt_fin_ovl finalizes has its overlay (ovl_on,
// a tip): none is executed to be finalized.
var vt_n_fkeep: u64;
@drain(VT_DEPTH) fn vt_fin_kept(n: u64) -> u64 {
    if n == 0 || n > VT_DEPTH || ovl_keeps() != 1 || vt_have_tip != 1 {
        return 0;
    }
    let i = 0;
    while i < n && i < VT_DEPTH fuel VT_DEPTH {
        if ovl_has(vt_dg(vt_link(i))) == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@grant(decode) @effect(final) @drain(VT_DEPTH) fn vt_fin_ovl(n: u64) -> u64 {
    if n > VT_DEPTH {
        px_exit(70);
        return 0;
    }
    // each block with its overlay: committed where the tables are (state_full
    // ovl_commit keeps the overlays sealed since applied), not positioned at
    // the last of them first only to put the next build's parent back; a
    // block executed again below positions itself
    let e = 0;
    let fk = vt_fin_kept(n);
    if fk == 1 {
        vt_settle(VtSite.At);
        state_abort();
        vt_n_fkeep = wadd(vt_n_fkeep, 1);
    } else {
        e = vt_at(n, 0, 0);
    }
    let rx = vt_wants_receipts();
    let i = 0;
    while e == 0 && i < n fuel VT_DEPTH {
        let c = vt_link(i);
        let d = vt_dg(c);
        // receipts from the execution that made its overlay, if kept
        let kept = 0;               // its entry + 1 (vt_rx_commit)
        if rx == 1 && ovl_has(d) == 1 {
            kept = vt_rx_alias(d);
        }
        if kept == 0 && (rx == 1 || ovl_has(d) == 0) {
            // on the committed state: kept again when it had no overlay
            // (none was free), else executed for its receipts only
            state_abort();
            if ovl_open(bufaddr(vt_tip)) != IfRes.Ok {
                e = ImpErr.UnavCap;
            } else {
                e = vt_parent_at(0);
            }
            if e == 0 {
                e = vt_apply(c, 0);
                vt_n_rx = wadd(vt_n_rx, 1);
            }
            if e == 0 && ovl_has(d) == 0 && ovl_seal(d) != IfRes.Ok {
                e = ImpErr.UnavCap;
            }
            state_abort();
        }
        if e == 0 && ovl_commit(d) != IfRes.Ok {
            e = ImpErr.UnavCap;
        }
        if e != 0 {
            break;
        }
        vt_code[c] = 0;
        // its transactions leave the mempool: by the hashes its
        // verification kept (mempool.tl mp_seen_kept), else decoded again
        if mp_on == MpWatch.On {
            mp_tr_num = vt_num[c];
            mp_hx_for(d);
            if mp_seen_kept() == 0 {
                if xe_fin_hx(d) == 1 {
                    // xe's sealed block: its hashes from its records
                    mp_hx_for(d);
                    mp_seen_kept();
                } else if vt_decode(vt_raw[c], vt_len[c]) == 0 {
                    mp_seen(0);
                }
            }
        }
        if mp_on == MpWatch.On {
            mh_xfinal(d, vt_num[c]);     // its hashes final for xe's selection (node/pr_held.tl)
        }
        xe_fin_note(d);              // xe's sealed blocks (src-tl/xe/xe_pipe.tl; a no-op without xe)
        vt_set_tip(c);
        vt_mark_ok(c);
        vt_n_final = wadd(vt_n_final, 1);
        vt_rx_commit(c, kept);
        mp_hx_free(d);               // the store has its hashes (node/val_rpc.tl rs_hx_has)
        i = i + 1;
    }
    if e != 0 {
        // a finalized block that does not import here: the node has
        // diverged (or lacks a hook); keep the tip and report it
        vt_last_code = e;
        vt_n_finfail = wadd(vt_n_finfail, 1);
    }
    vt_rx_unalias();
    vt_free_below();
    vt_prune();
    // committed where the tables were: the head lazily, the overlays
    // sealed since left applied for the next build (vt_rewind_lazy)
    if fk == 1 {
        vt_rewind_lazy();
    } else {
        vt_rewind_rec();
    }
    return 0;
}

@grant(final) @span(digest, 32) @drain(VT_DEPTH) fn vt_node_finalized(digest: u64, epoch: Epoch, view: View, cert: u64, certlen: u64) -> u64 {
    vt_init();
    vt_settle(VtSite.Fin);
    if cert != 0 && vt_cert_ok(digest, epoch, view, cert, certlen) == 0 {
        vt_n_certbad = wadd(vt_n_certbad, 1);
        return 0;
    }
    if vt_have_tip == 1 && mem_eq(digest, bufaddr(vt_tip), 32) == 1 {
        return 0;
    }
    let s = vt_find(digest);
    if s >= VT_N {
        vt_n_finfail = wadd(vt_n_finfail, 1);
        return 0;
    }
    let n = vt_path(s);
    if n == VT_NONE || n == VT_DEPTH + VtSt.Invalid {
        vt_n_finfail = wadd(vt_n_finfail, 1);
        return 0;
    }
    if n > VT_DEPTH {
        px_exit(70);       // vt_path's chain is at most VT_DEPTH long
        return 0;
    }
    if ovl_on() == 1 {
        return vt_fin_ovl(n);
    }
    vt_rewind();
    let i = 0;
    while i < n fuel VT_DEPTH {
        let c = vt_link(i);
        let e = vt_apply(c, 0);
        vt_code[c] = e;
        if e != 0 {
            // A finalized block that does not import here: the node has
            // diverged (or lacks a hook); keep the tip and report it.
            vt_last_code = e;
            vt_n_finfail = wadd(vt_n_finfail, 1);
            vt_rewind();
            return 0;
        }
        // finalized: its transactions leave the mempool (a block only
        // verified or proposed may still be nullified, and its
        // transactions must stay to be proposed again)
        mp_tr_num = vt_num[c];
        mp_hx_for(bufaddr(vt_dig) + c * 32);
        mp_seen(0);
        state_commit();
        mh_xfinal(bufaddr(vt_dig) + c * 32, vt_num[c]);     // node/pr_held.tl
        xe_fin_note(bufaddr(vt_dig) + c * 32);
        vt_set_tip(c);
        vt_mark_ok(c);
        vt_n_final = wadd(vt_n_final, 1);
        // committed: the JSON-RPC's head moves (node/val_rpc.tl; no-op in
        // node/val_rpc_none.tl)
        let rt = imp_now_us();
        vt_committed(c);
        vt_fus_rpc = wadd(vt_fus_rpc, wsub(imp_now_us(), rt));
        mp_hx_free(bufaddr(vt_dig) + c * 32);
        i = i + 1;
    }
    vt_free_below();
    vt_rewind_rec();
    return 0;
}

unitless vtx_rxm.off "a byte offset in a saved receipt block, kept u64: callers pass 0 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
