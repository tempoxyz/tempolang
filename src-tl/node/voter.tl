// Validator hooks of the Simplex voter (src-tl/consensus/simplex.tl) over
// the node's block import (node/import.tl) and state hooks (node/iface.tl).
//
//   node_block(digest, bytes, len)      a block's bytes (the execution block's
//                                       RLP, as tempo's consensus Block
//                                       encodes it) arrived; kept when
//                                       keccak(header) == digest
//   node_verify(parent, digest)  -> 1   the block extends parent and imports:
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
//   node_certify(digest)         -> 1   verified and its timestamp is not
//                                       ahead of the local clock; 0 invalid;
//                                       2 not yet
//   node_finalized(digest, epoch, view, cert, certlen)
//                                       the finalization certificate (when
//                                       cert != 0) is checked (vt_cert_ok),
//                                       then every block from the finalized
//                                       tip to digest is applied for good
//                                       (state_commit) and becomes the tip
//   node_propose(parent, view, ts_ms, out) is in node/propose.tl.
//
// State. The committed state is the finalized tip's. A candidate is
// verified over a per-candidate overlay: the state is rewound to the tip
// (state_abort), each unfinalized ancestor and then the candidate are
// applied in order, and the overlay is dropped again (state_abort). So
// any number of candidates on different parents verify independently and
// committed state changes only in node_finalized.
//
// On the full state (node/state_full.tl, ovl_on() == 1) each block that
// executes is kept as an overlay keyed by its digest (its post-state as
// the records it changed), so a candidate is executed once: vt_at positions
// the state at the deepest block of its chain with an overlay (writing
// records, not executing) and executes only the blocks above it. A block
// this validator built is kept with the overlay of its build's execution
// and marked verified (node/propose.tl pr_seal), so node_verify of our own
// proposal checks its consensus context and nothing else. node_finalized
// commits the overlays (ovl_commit) instead of executing the blocks again;
// with the JSON-RPC on (vt_wants_receipts) each finalized block is
// executed once more on the committed state for its receipts. Between
// hooks the state is always the committed tip's (vt_rewind: ovl_home), as
// the RPC, the pool and the glue read it.
//
// Blocks live in VT_N slots keyed by digest; slots at or below the tip's
// number are freed when the tip moves.

const VT_N = 256;
const VT_EMPTY = 0;
const VT_HAVE = 1;     // bytes kept, not verified
const VT_VALID = 2;
const VT_INVALID = 3;
const VT_NONE = 18446744073709551615;
const VT_DEPTH = 256;

var vt_ready: u64;
var vt_dig: u64;            // VT_N * 32
var vt_par: u64;            // VT_N * 32
var vt_raw: [u64; VT_N];
var vt_cap: [u64; VT_N];
var vt_len: [u64; VT_N];
var vt_num: [u64; VT_N];
var vt_ms: [u64; VT_N];
var vt_st: [u64; VT_N];
var vt_code: [u64; VT_N];   // import code of the last verification
var vt_chain: [u64; VT_DEPTH];

var vt_have_tip: u64;
var vt_tip: u64;            // 32: the finalized tip's digest
var vt_tip_raw: u64;
var vt_tip_cap: u64;
var vt_tip_len: u64;
var vt_tip_num: u64;
var vt_tip_ms: u64;         // its header's timestamp (ms)
var vt_ts: u64;             // 16: timespec
var vt_h: u64;              // 32 scratch

// Expected consensus context of the block being verified, set by the
// voter glue before node_verify / node_certify (vt_ctx_on = 0: not checked).
var vt_ctx_on: u64;
var vt_ctx_epoch: u64;
var vt_ctx_view: u64;
var vt_ctx_pview: u64;
var vt_ctx_leader: u64;     // 32: the leader's ed25519 key

// Counters.
var vt_n_block: u64;
var vt_n_baddig: u64;
var vt_n_full: u64;
var vt_n_evict: u64;
var vt_n_verify: u64;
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
var vt_ap_ntx: u64;         // vt_apply: the decoded block's transactions

@once fn vt_init() -> u64 {
    if vt_ready == 1 {
        return 0;
    }
    vt_dig = arena_alloc(VT_N * 32);
    vt_par = arena_alloc(VT_N * 32);
    vt_tip = arena_alloc(32);
    vt_ts = arena_alloc(16);
    vt_h = arena_alloc(32);
    vt_ctx_leader = arena_alloc(32);
    vt_ready = 1;
    return 0;
}

fn vt_now_ms() -> u64 {
    syscall6(228, 0, vt_ts, 0, 0, 0, 0);
    return load64(vt_ts) * 1000 + load64(vt_ts + 8) / 1000000;
}

@total fn vt_find(d32: u64) -> u64 {
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] != VT_EMPTY && mem_eq(vt_dig + i * 32, d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return VT_NONE;
}

@total fn vt_free_slot() -> u64 {
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] == VT_EMPTY {
            return i;
        }
        i = i + 1;
    }
    return VT_NONE;
}

// Every slot taken: frees the one holding the greatest height when that
// is above num and returns it, else VT_NONE. A node far behind holds
// blocks near the network's tip (proposals, certificates' blocks) that
// it cannot commit yet; the blocks it commits next, from its tip up,
// must still fit. An evicted block is fetched again when it is wanted.
fn vt_evict(num: u64) -> u64 {
    let m = VT_NONE;
    let i = 0;
    while i < VT_N fuel VT_N {
        if vt_st[i] != VT_EMPTY && (m == VT_NONE || vt_num[i] > vt_num[m]) {
            m = i;
        }
        i = i + 1;
    }
    if m == VT_NONE || vt_num[m] <= num {
        return VT_NONE;
    }
    vt_st[m] = VT_EMPTY;
    vt_n_evict = vt_n_evict + 1;
    return m;
}

// Decodes n bytes at p into pool slot 0 and seals it (imp_hash). 0 ok,
// RLP_E_* or U_CAP otherwise.
fn vt_decode(p: u64, n: u64) -> u64 {
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, p, p + n);
    if e != 0 && cap_full != 0 {
        return U_CAP;
    }
    if e != 0 {
        return e;
    }
    if rd_end != p + n {
        return RLP_E_LENGTH;
    }
    imp_seal(0);
    return 0;
}

// Copies n bytes at p into slot s's buffer (vt_raw, vt_cap), or the
// finalized tip's (vt_tip_raw, vt_tip_cap), grown in the arena when too
// small; returns the buffer.
fn vt_keep_slot(s: u64, p: u64, n: u64) -> u64 {
    if vt_cap[s] < n || vt_raw[s] == 0 {
        vt_raw[s] = arena_alloc(n + 64);
        vt_cap[s] = n + 64;
    }
    mem_copy(vt_raw[s], p, n);
    return vt_raw[s];
}

fn vt_keep_tip(p: u64, n: u64) -> u64 {
    if vt_tip_cap < n || vt_tip_raw == 0 {
        vt_tip_raw = arena_alloc(n + 64);
        vt_tip_cap = n + 64;
    }
    mem_copy(vt_tip_raw, p, n);
    return vt_tip_raw;
}

// ---- hooks ----

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    vt_init();
    vt_n_block = vt_n_block + 1;
    if vt_find(digest) != VT_NONE {
        return 0;
    }
    if vt_decode(bytes, len) != 0 || mem_eq(imp_hash, digest, 32) == 0 {
        vt_n_baddig = vt_n_baddig + 1;
        return 0;
    }
    let hdr = fld(0, 0);
    let num = imp_u(hdr, I_NUMBER);
    if vt_have_tip == 1 && num <= vt_tip_num {
        return 0;
    }
    let s = vt_free_slot();
    if s == VT_NONE {
        s = vt_evict(num);
    }
    if s == VT_NONE {
        vt_n_full = vt_n_full + 1;
        return 0;
    }
    let b = vt_keep_slot(s, bytes, len);
    vt_len[s] = len;
    vt_num[s] = num;
    vt_ms[s] = imp_ms(hdr);
    mem_copy(vt_dig + s * 32, digest, 32);
    mem_copy(vt_par + s * 32, po[fld(imp_inner(hdr), I_PARENT)], 32);
    vt_st[s] = VT_HAVE;
    vt_code[s] = 0;
    return 0;
}

// Rewinds the state to the finalized tip and makes the tip the import's
// parent record.
fn vt_rewind() -> u64 {
    state_abort();
    ovl_home();
    if vt_have_tip == 0 {
        imp_have_parent = 0;
        return 0;
    }
    if vt_decode(vt_tip_raw, vt_tip_len) != 0 {
        imp_have_parent = 0;
        return 0;
    }
    imp_advance(0);
    return 0;
}

// The consensus context in the decoded header (pool slot 0) against the
// one the voter expects. 1 when it matches or is not checked.
fn vt_ctx_ok() -> u64 {
    if vt_ctx_on == 0 {
        return 1;
    }
    let hdr = fld(0, 0);
    if pl[hdr] < 5 {
        return 0;
    }
    let c = fld(hdr, 4);
    if pv[fld(c, 0)] != vt_ctx_epoch || pv[fld(c, 1)] != vt_ctx_view || pv[fld(c, 2)] != vt_ctx_pview {
        return 0;
    }
    let pkf = fld(c, 3);
    if pl[pkf] != 32 || mem_eq(po[pkf], vt_ctx_leader, 32) == 0 {
        return 0;
    }
    return 1;
}

// Imports slot s's block on the current parent record and state (applied,
// not committed). 0 when every check and root matches.
@roots(report) fn vt_apply(s: u64, check_ctx: u64) -> u64 {
    imp_st_mark(ST_IO);
    let e = vt_decode(vt_raw[s], vt_len[s]);
    imp_st_mark(ST_DEC);
    if e == U_CAP {
        return U_CAP;
    }
    if e != 0 {
        return E_TX_INVALID;
    }
    if mem_eq(imp_hash, vt_dig + s * 32, 32) == 0 {
        return E_PARENT_HASH;
    }
    let hdr = fld(0, 0);
    vt_ap_ntx = pl[fld(0, B_TXS)];   // its transactions (vt_vx_note; the pool is reused past here)
    if check_ctx == 1 && vt_ctx_ok() == 0 {
        return E_EXTRA;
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
    e = imp_body(0);
    imp_st_mark(ST_BODY);
    if e != 0 {
        return e;
    }
    vt_mempool_hints(hdr);
    e = imp_execute(0);
    if e != 0 {
        return e;
    }
    imp_advance(0);
    imp_st_mark(ST_COMMIT);
    return 0;
}

// Senders from the mempool for the decoded block (slot 0, header hdr): a
// transaction whose bytes match a live entry the builder classified under
// the block's fork (node/propose.tl pr_classify recovered its sender from
// those same bytes) takes that sender as a hint (import.tl imp_hint), so
// execution does not recover it again; any other is recovered as before.
// An entry not classified yet whose sender a recovery worker recovered at
// admission (propose.tl rcw_worker, from the same bytes) gives it too, so a
// proposal of transactions this validator admitted recovers none of them
// again. Hints already made for this block (node/vpx.tl, handing it to
// its workers) are kept.
var vt_n_mphint: u64;              // senders taken from the mempool
var vt_n_rwhint: u64;              // of those, from a recovery worker's job
var vt_n_schint: u64;              // of those, from the sender cache
var vt_n_mpmiss: u64;              // a block's txs none of them gave (recovered in the import)
var vt_hint_d: [u8; 32];           // the block the hints were made for
fn vt_mempool_hints(hdr: u64) -> u64 {
    if mp_on == 0 || mp_live == 0 || pr_ready == 0 {
        return 0;
    }
    let txs = fld(0, B_TXS);
    let n = pl[txs];
    if n == 0 || n > IMP_MAX_TX {
        return 0;
    }
    if imp_hint_n == n && mem_eq(bufaddr(vt_hint_d), imp_hash, 32) == 1 {
        return 0;
    }
    let hf1 = imp_hf_at(imp_u(hdr, I_TIMESTAMP)) + 1;
    // the block's transaction hashes: kept from an earlier pass over it,
    // else computed here and kept (mempool.tl mh_*: node_finalized's
    // mp_seen takes them)
    let mh = mh_find(imp_hash);
    if mh == 0 {
        mh_begin(imp_hash, n);
    }
    let got = 0;
    let k = 0;
    while k < n fuel IMP_MAX_TX {
        store8(imp_hint + k * 21, 1);
        if mh != 0 {
            mem_copy(mp_hh, mh_buf[mh - 1] + k * 32, 32);
        } else {
            mp_tx_hash(pv[txs] + k);
            mh_put(k, mp_hh);
        }
        let s = mp_find(mp_hh);
        if s != MP_NONE && mp_st[s] == MP_OK && pr_hf[s] == hf1 && pr_hs[s] == 1 {
            store8(imp_hint + k * 21, 0);
            mem_copy(imp_hint + k * 21 + 1, pr_from + s * 32, 20);
            got = got + 1;
        } else if sc_hint(mp_hh, imp_hint + k * 21) == 1 {
            // not classified (yet): the sender cache's (mempool.tl sc_hint,
            // by the transaction's full hash)
            got = got + 1;
            vt_n_schint = vt_n_schint + 1;
        } else if s != MP_NONE && rcw_state(s) == 1 && load64(rcw_res + 24) == IF_OK {
            // else the recovery worker's job for the entry
            store8(imp_hint + k * 21, 0);
            mem_copy(imp_hint + k * 21 + 1, rcw_res + 32, 20);
            got = got + 1;
            vt_n_rwhint = vt_n_rwhint + 1;
        }
        k = k + 1;
    }
    if mh == 0 {
        mh_end();
    }
    vt_n_mpmiss = vt_n_mpmiss + n - got;
    if got > 0 {
        imp_hint_n = n;
        mem_copy(bufaddr(vt_hint_d), imp_hash, 32);
        vt_n_mphint = vt_n_mphint + got;
    }
    return 0;
}

// Fills vt_chain with the slots from the tip's child up to slot s (in
// order); returns its length, VT_NONE when an ancestor is missing (or the
// chain is deeper than VT_DEPTH), VT_INVALID + VT_DEPTH when an ancestor
// is known invalid.
fn vt_path(s: u64) -> u64 {
    let n = 0;
    let cur = s;
    while 1 fuel VT_DEPTH {
        if n == VT_DEPTH {
            return VT_NONE;
        }
        vt_chain[n] = cur;
        n = n + 1;
        if vt_st[cur] == VT_INVALID {
            return VT_DEPTH + VT_INVALID;
        }
        let pd = vt_par + cur * 32;
        if vt_have_tip == 0 || mem_eq(pd, vt_tip, 32) == 1 {
            break;
        }
        let p = vt_find(pd);
        if p == VT_NONE {
            return VT_NONE;
        }
        cur = p;
    }
    // reverse into application order
    let i = 0;
    while i < n / 2 fuel VT_DEPTH {
        let t = vt_chain[i];
        vt_chain[i] = vt_chain[n - 1 - i];
        vt_chain[n - 1 - i] = t;
        i = i + 1;
    }
    return n;
}

// The parent record at block vt_chain[k - 1] (k == 0: the tip) without
// executing: the block hashes of the chain below it, then its header.
fn vt_parent_at(k: u64) -> u64 {
    let i = 0;
    while i + 1 < k fuel VT_DEPTH {
        let c = vt_chain[i];
        if imp_b_defer == 0 {
            if_bh_put(vt_num[c], vt_dig + c * 32);    // provisional under deferred sealing
        }
        i = i + 1;
    }
    let e = 0;
    if k == 0 {
        e = vt_decode(vt_tip_raw, vt_tip_len);
    } else {
        e = vt_decode(vt_raw[vt_chain[k - 1]], vt_len[vt_chain[k - 1]]);
    }
    if e != 0 {
        return e;
    }
    imp_advance(0);
    return 0;
}

// Positions the state and the parent record at the post-state of
// vt_chain[0..n) (n == 0: the tip), with a block open on it for the next
// execution. On the full state the blocks below the deepest one with an
// overlay are not executed, and each block executed is kept as its
// overlay. mark 1: each executed block's verdict goes to vt_st / vt_code
// (node_verify); ctx 1: the last one's consensus context is checked.
// 0, else the import code of the block that failed (index vt_at_i) with
// the state rewound to the tip.
fn vt_at(n: u64, mark: u64, ctx: u64) -> u64 {
    let k = 0;
    let ov = 0;
    if ovl_on() == 1 && vt_have_tip == 1 {
        k = n;
        while k > 0 && ovl_has(vt_dig + vt_chain[k - 1] * 32) == 0 fuel VT_DEPTH {
            k = k - 1;
        }
        let at = vt_tip;
        if k > 0 {
            at = vt_dig + vt_chain[k - 1] * 32;
        }
        state_abort();
        if ovl_open(at) == IF_OK && vt_parent_at(k) == 0 {
            ov = 1;
            vt_n_cached = vt_n_cached + k;
        } else {
            k = 0;
        }
    }
    if ov == 0 {
        vt_rewind();
    }
    let i = k;
    while i < n fuel VT_DEPTH {
        let c = vt_chain[i];
        let cx = 0;
        if ctx == 1 && i + 1 == n {
            cx = 1;
        }
        let t0 = imp_px_clk();
        let e = vt_apply(c, cx);
        vt_vx_note(e, imp_px_clk() - t0);
        vt_n_exec = vt_n_exec + 1;
        if mark == 1 {
            vt_code[c] = e;
            let v = vt_verdict(e);
            if v == 0 {
                vt_st[c] = VT_INVALID;
            } else if v == 1 {
                vt_st[c] = VT_VALID;
            }
        }
        if e != 0 {
            vt_at_i = i;
            vt_rewind();
            return e;
        }
        // kept, then the next block opens on it; a block that cannot be
        // kept (no overlay slot left) stays open and the rest stack on it
        vt_rx_save(vt_dig + c * 32, imp_exec_reached);
        if ov == 1 {
            if ovl_seal(vt_dig + c * 32) == IF_OK {
                ovl_open(vt_dig + c * 32);
            } else {
                ov = 0;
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
    vt_vx_n = vt_vx_n + 1;
    vt_vx_us = vt_vx_us + us;
    vt_vx_tx = vt_vx_tx + n;
    vt_vx_last = us;
    vt_vx_ltx = n;
    return 0;
}

// Drops the overlays whose block left the slots (evicted, or a fork below
// the tip) or never verified.
fn vt_prune() -> u64 {
    let m = ovl_max();
    let i = 0;
    while i < m fuel 65536 {
        let d = ovl_nth(i);
        if d != 0 {
            let s = vt_find(d);
            if s == VT_NONE || vt_st[s] != VT_VALID {
                ovl_drop(d);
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

fn node_verify(parent: u64, digest: u64) -> u64 {
    vt_init();
    vt_n_verify = vt_n_verify + 1;
    let s = vt_find(digest);
    if s == VT_NONE {
        vt_n_pending = vt_n_pending + 1;
        return 2;
    }
    if mem_eq(vt_par + s * 32, parent, 32) == 0 {
        vt_n_invalid = vt_n_invalid + 1;
        return 0;
    }
    if vt_st[s] == VT_INVALID {
        vt_n_invalid = vt_n_invalid + 1;
        return 0;
    }
    // executed already (verified, kept as an overlay, or our own build):
    // only the consensus context is left to check
    if vt_st[s] == VT_VALID || ovl_has(digest) == 1 {
        let ok = 1;
        if vt_ctx_on == 1 {
            ok = 0;
            if vt_decode(vt_raw[s], vt_len[s]) == 0 && vt_ctx_ok() == 1 {
                ok = 1;
            }
        }
        if ok == 1 {
            vt_st[s] = VT_VALID;
            vt_n_valid = vt_n_valid + 1;
            return 1;
        }
        vt_last_code = E_EXTRA;
        vt_n_invalid = vt_n_invalid + 1;
        return 0;
    }
    let n = vt_path(s);
    if n == VT_NONE {
        vt_n_pending = vt_n_pending + 1;
        return 2;
    }
    if n == VT_DEPTH + VT_INVALID {
        vt_st[s] = VT_INVALID;
        vt_n_invalid = vt_n_invalid + 1;
        return 0;
    }
    let e = vt_at(n, 1, 1);
    vt_rewind();
    vt_last_code = e;
    let r = vt_verdict(e);
    if r == 1 {
        vt_n_valid = vt_n_valid + 1;
    } else if r == 0 {
        vt_n_invalid = vt_n_invalid + 1;
    } else {
        vt_n_pending = vt_n_pending + 1;
    }
    return r;
}

fn node_certify(digest: u64) -> u64 {
    vt_init();
    let s = vt_find(digest);
    if s == VT_NONE {
        return 2;
    }
    if vt_st[s] == VT_INVALID {
        return 0;
    }
    // held, never verified (notarized by others while our own notarize
    // vote came from the journal): verify it on its parent now
    if vt_st[s] == VT_HAVE {
        mem_copy(vt_h, vt_par + s * 32, 32);
        let r = node_verify(vt_h, digest);
        if r != 1 {
            return r;
        }
    }
    if vt_st[s] != VT_VALID {
        return 2;
    }
    if vt_ms[s] > vt_now_ms() {
        return 2;
    }
    return 1;
}

// Makes the decoded block in slot s the finalized tip.
@effect(final) fn vt_set_tip(s: u64) -> u64 {
    let b = vt_keep_tip(vt_raw[s], vt_len[s]);
    vt_tip_len = vt_len[s];
    vt_tip_num = vt_num[s];
    vt_tip_ms = vt_ms[s];
    mem_copy(vt_tip, vt_dig + s * 32, 32);
    vt_have_tip = 1;
    return 0;
}

// Anchors the node at a block known final (genesis, or the first block of
// a follow run) without executing it: its bytes become the tip.
fn vt_anchor(bytes: u64, len: u64) -> u64 {
    vt_init();
    if vt_decode(bytes, len) != 0 {
        return 1;
    }
    let b = vt_keep_tip(bytes, len);
    vt_tip_len = len;
    vt_tip_num = imp_u(fld(0, 0), I_NUMBER);
    vt_tip_ms = imp_ms(fld(0, 0));
    mem_copy(vt_tip, imp_hash, 32);
    vt_have_tip = 1;
    state_commit();
    ovl_head(vt_tip);
    imp_advance(0);
    return 0;
}

// Frees every slot at or below the new tip.
@total fn vt_free_below() -> u64 {
    let k = 0;
    while k < VT_N fuel VT_N {
        if vt_st[k] != VT_EMPTY && vt_num[k] <= vt_tip_num {
            vt_st[k] = VT_EMPTY;
        }
        k = k + 1;
    }
    return 0;
}

// Receipts of executed blocks for the JSON-RPC (vt_wants_receipts): a block
// executed while verified (vt_at) or built here (node/propose.tl pr_seal)
// keeps, by digest, what node/rpc.tl rpc_after_block takes from its
// execution (the senders, imp_kept and its logs, how far it got), so
// vt_fin_ovl commits it from its overlay without executing it a second time
// for its receipts. Execution is a function of the parent state and the
// block, so they are the receipts that execution would give. VT_RXN
// entries, round robin; VT_RX 0 executes again as before.
// An entry the asynchronous commit (vt_af_*) holds for a committed block
// whose RPC indexing it deferred is pinned: a save takes the next entry
// that is not.
const VT_RX = 1;
const VT_RXN = 8;
var vt_rx_dig: [u8; 256];
var vt_rx_ok: [u64; 8];
var vt_rx_mem: [u64; 8];
var vt_rx_cap: [u64; 8];
var vt_rx_num: [u64; 8];
var vt_rx_n: [u64; 8];
var vt_rx_used: [u64; 8];
var vt_rx_reached: [u64; 8];
var vt_rx_pin: [u64; 8];
var vt_rx_next: u64;
var vt_n_rxsave: u64;
var vt_n_rxhit: u64;

fn vt_rx_save(d32: u64, reached: u64) -> u64 {
    if VT_RX == 0 || vt_wants_receipts() == 0 || imp_kept_over == 1 || imp_exec_reached < 2 {
        return 0;
    }
    let n = imp_kept_n;
    let need = n * 64 + imp_kept_used + 8;
    let e = vt_rx_next;
    let k = 0;
    while vt_rx_pin[e] == 1 && k < VT_RXN fuel 8 {
        e = (e + 1) % VT_RXN;
        k = k + 1;
    }
    if vt_rx_pin[e] == 1 {
        return 0;
    }
    vt_rx_ok[e] = 0;
    if need > vt_rx_cap[e] {
        if vt_rx_cap[e] > 0 {
            syscall6(11, vt_rx_mem[e], vt_rx_cap[e], 0, 0, 0, 0);
            vt_rx_cap[e] = 0;
        }
        let cap = 1048576;
        while cap < need fuel 40 {
            cap = cap * 2;
        }
        let m = mmap(cap);
        if m == 0 {
            return 0;
        }
        vt_rx_mem[e] = m;
        vt_rx_cap[e] = cap;
    }
    let m = vt_rx_mem[e];
    mem_copy(m, imp_senders, n * 32);
    mem_copy(m + n * 32, imp_kept, n * 32);
    mem_copy(m + n * 64, imp_kept_logs, imp_kept_used);
    mem_copy(bufaddr(vt_rx_dig) + 32 * e, d32, 32);
    vt_rx_num[e] = imp_kept_num;
    vt_rx_n[e] = n;
    vt_rx_used[e] = imp_kept_used;
    vt_rx_reached[e] = reached;
    vt_rx_ok[e] = 1;
    vt_rx_next = (e + 1) % VT_RXN;
    vt_n_rxsave = vt_n_rxsave + 1;
    return 1;
}

// The entry holding block d32's kept receipts, else VT_NONE.
fn vt_rx_find(d32: u64) -> u64 {
    if VT_RX == 0 {
        return VT_NONE;
    }
    let e = 0;
    while e < VT_RXN fuel 8 {
        if vt_rx_ok[e] == 1 && mem_eq(bufaddr(vt_rx_dig) + 32 * e, d32, 32) == 1 {
            return e;
        }
        e = e + 1;
    }
    return VT_NONE;
}

// The kept receipts of block d32 back where rpc_after_block reads them;
// 1 found.
fn vt_rx_load(d32: u64) -> u64 {
    if VT_RX == 0 {
        return 0;
    }
    let e = 0;
    while e < VT_RXN fuel 8 {
        if vt_rx_ok[e] == 1 && mem_eq(bufaddr(vt_rx_dig) + 32 * e, d32, 32) == 1 {
            let n = vt_rx_n[e];
            let m = vt_rx_mem[e];
            mem_copy(imp_senders, m, n * 32);
            mem_copy(imp_kept, m + n * 32, n * 32);
            mem_copy(imp_kept_logs, m + n * 64, vt_rx_used[e]);
            imp_kept_num = vt_rx_num[e];
            imp_kept_n = n;
            imp_kept_used = vt_rx_used[e];
            imp_kept_over = 0;
            imp_exec_reached = vt_rx_reached[e];
            vt_n_rxhit = vt_n_rxhit + 1;
            return 1;
        }
        e = e + 1;
    }
    return 0;
}

// Asynchronous finalization (TL_ASYNCFIN, read by node/val_glue.tl into
// vt_af). Committing a finalized block on the full state is cheap for the
// state itself (ovl_commit marks its overlay committed: the state lives in
// memory) and costly for what follows it: the mempool dropping the block's
// transactions (mp_seen, a few us each) and the JSON-RPC indexing the block
// and its receipts (vt_committed: hashes, the transaction index, the pool),
// some 100 ms on the validator's thread for a 12,000-transaction block,
// right when the next view's block and votes arrive. With vt_af on,
// node_finalized still commits the state, moves the tip and stores the
// block as before (so verification, building, the epoch logic and a
// restart see exactly what they saw), and queues those two parts: the
// block's bytes are copied and its kept receipts pinned (vt_rx_pin), at
// most vt_af_depth blocks. The validator's loop runs them when no message
// waits (vt_af_part from node_intake: one part a call, oldest block
// first); vt_af 2 (tests) runs them only past the depth, so blocks are
// always pending. A chain to commit that cannot be deferred whole (a block
// without an overlay or without kept receipts) or does not fit runs the
// queue first, so the RPC indexes blocks in order. Until the RPC indexed a
// block, the state it reads is ahead of its head: vt_rpc_lag tells it by
// how many blocks, and node/rpc.tl positions its head reads at its head
// through the state's history ring, so a block and its state stay
// consistent. Nothing queued is persistent: a restart commits the blocks
// again from the block store, these parts with them.
const VT_AF_N = 8;
var vt_af: u64;              // 0 off, 1 on (parts run when idle), 2 parts run only past the depth
var vt_af_depth: u64;        // blocks the queue holds (1 .. VT_AF_N - 1)
var vt_af_h: u64;            // the oldest entry
var vt_af_n: u64;            // entries
var vt_af_ph: u64;           // the oldest entry's next part: 0 mempool, 1 RPC
var vt_af_dig: [u8; 256];    // VT_AF_N * 32
var vt_af_num: [u64; 8];
var vt_af_raw: [u64; 8];     // the block's bytes (mmap, grown as needed)
var vt_af_cap: [u64; 8];
var vt_af_len: [u64; 8];
var vt_af_rx: [u64; 8];      // its pinned vt_rx entry + 1 (0: none, the RPC is off)
var vt_af_t: [u64; 8];       // when it was queued (us)
var vt_n_af_q: u64;          // blocks queued
var vt_n_af_sync: u64;       // blocks committed whole (not deferrable)
var vt_n_af_full: u64;       // entries run at once for room
var vt_n_af_idle: u64;       // parts run when idle
var vt_af_us: u64;           // time in queued parts
var vt_af_lag_max: u64;      // the longest a block waited for its RPC part (us)

// 1 when the n blocks of vt_chain can all be deferred.
fn vt_af_able(n: u64, rx: u64) -> u64 {
    if vt_af == 0 || n == 0 || n > vt_af_depth {
        return 0;
    }
    let i = 0;
    while i < n fuel VT_DEPTH {
        let d = vt_dig + vt_chain[i] * 32;
        if ovl_has(d) == 0 {
            return 0;
        }
        if rx == 1 && vt_rx_find(d) == VT_NONE {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Queues committed block c (its state committed, the tip moved).
fn vt_af_push(c: u64) -> u64 {
    let i = (vt_af_h + vt_af_n) % VT_AF_N;
    let len = vt_len[c];
    if len > vt_af_cap[i] {
        if vt_af_cap[i] > 0 {
            syscall6(11, vt_af_raw[i], vt_af_cap[i], 0, 0, 0, 0);
            vt_af_cap[i] = 0;
        }
        let cap = 1048576;
        while cap < len fuel 40 {
            cap = cap * 2;
        }
        let m = mmap(cap);
        if m == 0 {
            return 1;
        }
        vt_af_raw[i] = m;
        vt_af_cap[i] = cap;
    }
    mem_copy(vt_af_raw[i], vt_raw[c], len);
    vt_af_len[i] = len;
    vt_af_num[i] = vt_num[c];
    mem_copy(bufaddr(vt_af_dig) + 32 * i, vt_dig + c * 32, 32);
    vt_af_rx[i] = 0;
    let e = vt_rx_find(vt_dig + c * 32);
    if e != VT_NONE {
        vt_rx_pin[e] = 1;
        vt_af_rx[i] = e + 1;
    }
    vt_af_t[i] = imp_now_us();
    vt_af_n = vt_af_n + 1;
    vt_n_af_q = vt_n_af_q + 1;
    vt_rpc_lag(vt_af_n);
    return 0;
}

// The oldest entry's next part. Its blocks are finalized and committed
// (node_finalized queued them after ovl_commit and vt_set_tip), which is
// what dropping their transactions from the mempool and indexing them for
// the RPC need.
@grant(final) fn vt_af_part() -> u64 {
    if vt_af_n == 0 {
        return 0;
    }
    let t0 = imp_now_us();
    let i = vt_af_h;
    let d = bufaddr(vt_af_dig) + 32 * i;
    if vt_af_ph == 0 {
        vt_af_ph = 1;
        if mp_on == 1 {
            mp_tr_num = vt_af_num[i];
            // the hashes vt_mempool_hints kept, else the block decoded
            // again (then the tip decoded back: vt_rewind)
            if mp_seen_hashes(d) == 0 {
                if vt_decode(vt_af_raw[i], vt_af_len[i]) == 0 {
                    mp_seen(0);
                }
                vt_rewind();
            }
        }
    } else {
        if vt_af_rx[i] != 0 {
            let e = vt_af_rx[i] - 1;
            vt_rx_pin[e] = 0;
            vt_rx_load(d);
        }
        vt_committed_raw(vt_af_raw[i], vt_af_len[i]);
        let w = t0 - vt_af_t[i];
        if w > vt_af_lag_max {
            vt_af_lag_max = w;
        }
        vt_af_h = (vt_af_h + 1) % VT_AF_N;
        vt_af_n = vt_af_n - 1;
        vt_af_ph = 0;
        vt_rpc_lag(vt_af_n);
    }
    vt_af_us = vt_af_us + (imp_now_us() - t0);
    return 1;
}

// Runs the oldest entry whole.
fn vt_af_one() -> u64 {
    if vt_af_n == 0 {
        return 0;
    }
    let n = vt_af_n;
    while vt_af_n == n fuel 2 {
        vt_af_part();
    }
    return 1;
}

// Runs every entry.
fn vt_af_drain() -> u64 {
    while vt_af_n > 0 fuel VT_AF_N {
        vt_af_one();
    }
    return 0;
}

// From the validator's loop when no message waits: one part.
fn vt_af_idle() -> u64 {
    if vt_af != 1 || vt_af_n == 0 {
        return 0;
    }
    vt_n_af_idle = vt_n_af_idle + 1;
    return vt_af_part();
}

// node_finalized on the full state: the n blocks of vt_chain are committed
// from their overlays (executing those that have none), each executed once
// more on the committed state when the RPC wants its receipts and its own
// execution's were not kept (vt_rx_load).
@effect(final) fn vt_fin_ovl(n: u64) -> u64 {
    let rx = vt_wants_receipts();
    // deferred whole (room made by running the oldest entries) or not at
    // all (everything queued runs first: the RPC indexes in order)
    let af = vt_af_able(n, rx);
    if af == 1 {
        while vt_af_n + n > vt_af_depth fuel VT_AF_N {
            vt_af_one();
            vt_n_af_full = vt_n_af_full + 1;
        }
    } else if vt_af_n > 0 {
        vt_af_drain();
    }
    if af == 0 && vt_af != 0 {
        vt_n_af_sync = vt_n_af_sync + n;
    }
    let e = vt_at(n, 0, 0);
    let i = 0;
    while e == 0 && i < n fuel VT_DEPTH {
        let c = vt_chain[i];
        let d = vt_dig + c * 32;
        // receipts from the execution that made its overlay, if kept
        let kept = 0;
        if af == 1 {
            kept = 1;
        } else if rx == 1 && ovl_has(d) == 1 {
            kept = vt_rx_load(d);
        }
        if kept == 0 && (rx == 1 || ovl_has(d) == 0) {
            // on the committed state: kept again when it had no overlay
            // (none was free), else executed for its receipts only
            state_abort();
            if ovl_open(vt_tip) != IF_OK {
                e = U_CAP;
            } else {
                e = vt_parent_at(0);
            }
            if e == 0 {
                e = vt_apply(c, 0);
                vt_n_rx = vt_n_rx + 1;
            }
            if e == 0 && ovl_has(d) == 0 && ovl_seal(d) != IF_OK {
                e = U_CAP;
            }
            state_abort();
        }
        if e == 0 && ovl_commit(d) != IF_OK {
            e = U_CAP;
        }
        if e != 0 {
            break;
        }
        vt_code[c] = 0;
        if mp_on == 1 && af == 0 {
            mp_tr_num = vt_num[c];
            // the hashes vt_mempool_hints kept, else the block decoded again
            if mp_seen_hashes(vt_dig + c * 32) == 0 && vt_decode(vt_raw[c], vt_len[c]) == 0 {
                mp_seen(0);
            }
        }
        vt_set_tip(c);
        vt_st[c] = VT_VALID;
        vt_n_final = vt_n_final + 1;
        if af == 1 {
            if vt_af_push(c) != 0 {
                // no memory for its copy: now, after whatever is queued
                vt_af_drain();
                if mp_on == 1 && mp_seen_hashes(vt_dig + c * 32) == 0 && vt_decode(vt_raw[c], vt_len[c]) == 0 {
                    mp_seen(0);
                }
                vt_rx_load(vt_dig + c * 32);
                vt_committed(c);
            }
        } else {
            vt_committed(c);
        }
        i = i + 1;
    }
    if e != 0 {
        // a finalized block that does not import here: the node has
        // diverged (or lacks a hook); keep the tip and report it
        vt_last_code = e;
        vt_n_finfail = vt_n_finfail + 1;
    }
    vt_free_below();
    vt_prune();
    vt_rewind();
    return 0;
}

@grant(final) fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    vt_init();
    if cert != 0 && vt_cert_ok(digest, epoch, view, cert, certlen) == 0 {
        vt_n_certbad = vt_n_certbad + 1;
        return 0;
    }
    if vt_have_tip == 1 && mem_eq(digest, vt_tip, 32) == 1 {
        return 0;
    }
    let s = vt_find(digest);
    if s == VT_NONE {
        vt_n_finfail = vt_n_finfail + 1;
        return 0;
    }
    let n = vt_path(s);
    if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
        vt_n_finfail = vt_n_finfail + 1;
        return 0;
    }
    if ovl_on() == 1 {
        return vt_fin_ovl(n);
    }
    vt_af_drain();
    vt_rewind();
    let i = 0;
    while i < n fuel VT_DEPTH {
        let c = vt_chain[i];
        let e = vt_apply(c, 0);
        vt_code[c] = e;
        if e != 0 {
            // A finalized block that does not import here: the node has
            // diverged (or lacks a hook); keep the tip and report it.
            vt_last_code = e;
            vt_n_finfail = vt_n_finfail + 1;
            vt_rewind();
            return 0;
        }
        // finalized: its transactions leave the mempool (a block only
        // verified or proposed may still be nullified, and its
        // transactions must stay to be proposed again)
        mp_tr_num = vt_num[c];
        if mp_seen_hashes(vt_dig + c * 32) == 0 {
            mp_seen(0);
        }
        state_commit();
        vt_set_tip(c);
        vt_st[c] = VT_VALID;
        vt_n_final = vt_n_final + 1;
        // committed: the JSON-RPC's head moves (node/val_rpc.tl; no-op in
        // node/val_rpc_none.tl)
        vt_committed(c);
        i = i + 1;
    }
    // Free every slot at or below the new tip.
    let k = 0;
    while k < VT_N fuel VT_N {
        if vt_st[k] != VT_EMPTY && vt_num[k] <= vt_tip_num {
            vt_st[k] = VT_EMPTY;
        }
        k = k + 1;
    }
    vt_rewind();
    return 0;
}

@legacy;
