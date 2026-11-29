// xe_x3.tl: TL_XE=3, the node pipeline's hot segment on the xe kernel over
// the pipeline's XR slab refs (docs/engine/xe_x3.md). Prefix x3_.
//
// Per proposal (xe_pipe.tl xg_propose), on the leader L:
//   x3_hot     the block's leading hot segment: each selected ref's record
//              (xe_src.tl's slab) is completed once as admission would
//              (x3_prep: one walk of its raw bytes, xe_fe.tl xfe_t76, the
//              replay hash and seen key, account indexes and token columns
//              from xe_idx.tl), up to the first that is not the kernel's
//              shape; every cold cell those transactions read is filled from
//              the node state (x3_acc, x3_bal); then the kernel (xe_kern.tl
//              xe_tx) runs them in block order until the first that is not a
//              plain success (XE_SLOW, invalid, or a revert, which is taken
//              back out of the arenas: the kernel's revert rows are not yet
//              checked against the generic path) or whose gas limit no
//              longer fits the block (the import's gas cut: the block ends
//              there, the rest back to the queue's head, as imp_execute1's).
//   the general segment: xe_pipe.tl's seam executes the rest (build-mode
//              imp_execute on a block of just those refs); at its start,
//              after exec_block_begin, node/import.tl asks xe_hot_put, which
//              writes the hot segment's final values into the node state
//              (each key once: every balance cell the kernel wrote, the fee
//              manager's balance and collected_fees per fee token, the
//              evicted seen entries zeroed, each transaction's seen entry
//              and ring slot, the ring pointer), puts its receipts into the
//              open receipts trie (keys 0 .. h - 1, cumulative gas, bloom,
//              lanes, the RPC's kept receipts) and returns h, the general
//              segment's first receipt index; imp_gas_sum starts at the hot
//              segment's gas. Roots, receipts root and the seal stay the
//              node's.
//   x3_after   once the execution is final: the cache follows what the
//              general segment and the block's end wrote: the ring and seen
//              table catch up with the node's ring from the kernel's pointer
//              to the node's (x3_ring_sync), and every account the open
//              block's journal shows written after the hot segment's writes
//              (an account record, a balance in a token xe knows, a receive
//              policy) loses its cells (x3_kill: its fill epoch back to 0).
//   x3_sealed  the block sealed: the cache now reflects it (x3_tag).
//
// The cache: the kernel's arenas (xe_nb.tl xe_mm: balances per token
// column, flags, ring, seen, misc) stay valid across blocks as a cache of
// the node state. An account's facts (its flags byte) and its balance per
// token are filled on first touch and tagged with the fill epoch x3_ep (its
// cache record, x3_ar). The ring and seen table are filled once from the
// node state (the NonceManager ring from its pointer, oldest first, and
// each hash's seen value) and then kept by the kernel and x3_ring_sync. The
// fee manager's balances, collected fees and the tokens' configs are read
// again every block (xe_nb.tl xe_tcfg, xe_fee, keyed by xe_run). A proposal
// whose parent is not the block the cache reflects (a decoy, a rewind, a
// failed or never-sealed proposal) drops the cache first (x3_drop: a new
// epoch, the ring and seen table emptied and filled again): correctness
// first; x3_drop counts them.
//
// xe_ser_block is not used: it runs a whole block on xe_par.tl's own state
// and does not stop at the first transaction that is not a success; this
// loop is xe_batch's (the same prefetches) over xe_tx on xe_mm, stopping
// there with nothing after it applied.
//
// TL_XE3_CANARY=1 skips the general segment's invalidation (x3_after), so a
// mixed load's chain must differ (tests/node/xe_x3/run.sh).

const X3_AR = 128;                 // an account's cache record
const X3_ARB = 134217728;          // XI_MAX * X3_AR
const X3_AFE = 0;                  // the epoch its facts (flags byte) were filled in, 0 none
const X3_ABE = 8;                  // + 8 t: the epoch its balance in token t was filled in
const X3_ADS = 40;                 // + 8 t: the block serial that listed the cell as written
const X3_ARM = 72;                 // 1: its keys are in the reverse map
const X3_AUE = 80;                 // the epoch user_tokens[account] was read in (0 none)
const X3_AUN = 88;                 // 1: it was nonzero (a stored fee token preference)
const X3_TS = 256;                 // per position of the hot segment
const X3_TSB = 8388608;            // PR_MAXTX * X3_TS
const X3_TOLD = 0;                 // the ring slot's hash before the transaction (the one it evicts)
const X3_TRK = 32;                 // the ring slot's key
const X3_TOK = 64;                 // the evicted hash's seen key
const X3_TEXP = 96;                // exp[pos] before
const X3_TPOS = 104;               // the ring position
const X3_TFL = 112;                // 1: the slot held a hash
const X3_TPRE = 128;               // a keccak preimage (64)
const X3_TSTR = 192;               // the trie key of its seen entry's slot (keccak256 of the seen key)
const X3_TRTR = 224;               // the trie key of its ring slot (when the slot was empty: a new record)
const X3_RESB = 262144;            // PR_MAXTX * XE_RES: the result cells
const X3_RMN = 4194304;            // reverse map cells: a slot key -> account index + 1
const X3_RMASK = 4194303;
const X3_RMB = 33554432;           // X3_RMN * 8
const X3_DLN = 98304;              // dirty cells a block (3 a transaction)
const X3_DLB = 786432;             // X3_DLN * 8
const X3_SB = 512;
const X3_SV = 0;                   // scratch: a value
const X3_SK = 32;                  // a zero word
const X3_SA = 64;                  // an address (20)
const X3_SK2 = 96;                 // a slot key (32)
const X3_SP = 128;                 // a preimage (64)
const X3_SACC = 192;               // an account's balance and code hash (64)
const X3_SCN = 256;                // the coinbase, pad32
const X3_SKP = 288;                // the ring pointer's key
const X3_SCH = 320;                // the rest unused
const X3_U32 = 4294967295;

var x3_k1: [u8; 16] = "TL_XE3_CANARY=";
var x3_ready: u64;
var x3_can: u64;                   // TL_XE3_CANARY
var x3_accm_p: u64;
var x3_tsm_p: u64;
var x3_rmm_p: u64;
var x3_dlm_p: u64;
var x3_sbm_p: u64;
var x3_resm_p: u64;
var x3_tmpm_p: u64;                // XR_SZ: a record decoded

// The cache.
var x3_ep: u64;                    // the fill epoch (1 after the first fill)
var x3_valid: u64;                 // 1: the arenas reflect the post-state of block x3_tag
var x3_tag: [u8; 32];
var x3_live: u64;                  // 1: this proposal keeps the cache (x3_hot to x3_sealed)
var x3_rhi: u64;                   // ring slots at or past it are zero in the cache (filled, caught up or the kernel's)
var x3_ser: u64;                   // block serial (dirty marks)
var x3_fk: u64;                    // the Tempo fork the cache's facts were read under (a change drops it)

// The proposal.
var x3_m: u64;                     // hot candidates
var x3_h: u64;                     // the hot segment's transactions
var x3_cut: u64;                   // 1: the block ended in it (gas)
var x3_gas: u64;                   // its gas
var x3_now: u64;
var x3_bf: u64;
var x3_gl: u64;
var x3_ptr0: u64;
var x3_ptr1: u64;
var x3_dn: u64;
var x3_fu: [u64; 4];               // per fee token: 1 the segment paid in it
var x3_arm: u64;                   // 1: the next import's xe_hot_put writes the segment
var x3_hb: u64;                    // xe_hot_base: the receipts xe_hot_put put
var x3_jm: u64;                    // the journal's length after the segment's writes
var x3_jset: u64;                  // 1: xe_hot_put ran in the last execution

// Counters: the last proposal's, then totals.
var x3_l_hot: u64;
var x3_l_gen: u64;
var x3_l_fill: u64;
var x3_l_inv: u64;
var x3_l_ring: u64;
var x3_l_pus: u64;                 // us: the records' completion (walk, sender recovery, hashes)
var x3_l_fus: u64;                 // us: fill (the records' completion and the cold cells), kernel, emit, general
var x3_l_kus: u64;
var x3_l_eus: u64;
var x3_l_rus: u64;                 // us: emit's receipts (in x3_l_eus)
var x3_l_xus: u64;                 // the imports (emit included), then the general segment's
var x3_n_hot: u64;
var x3_n_gen: u64;
var x3_n_fill: u64;
var x3_n_inv: u64;
var x3_n_drop: u64;
var x3_n_rfill: u64;               // ring fills (the first one, then the drops')
var x3_n_rev: u64;
var x3_n_cut: u64;
var x3_n_ring: u64;                // ring slots caught up from general transactions
var x3_n_blk: u64;                 // proposals with a hot segment
var x3_u_prep: u64;
var x3_u_fill: u64;
var x3_u_k: u64;
var x3_u_e: u64;
var x3_u_r: u64;
var x3_u_g: u64;

// ---- memory --------------------------------------------------------------------

@span(return, X3_ARB) fn x3_accm() -> u64 {
    if x3_accm_p == 0 {
        x3_accm_p = nd_mmap(X3_ARB);
    }
    if x3_accm_p == 0 { exit(99); }
    return x3_accm_p;
}

@span(return, X3_TSB) fn x3_tsm() -> u64 {
    if x3_tsm_p == 0 {
        x3_tsm_p = nd_mmap(X3_TSB);
    }
    if x3_tsm_p == 0 { exit(99); }
    return x3_tsm_p;
}

@span(return, X3_RMB) fn x3_rmm() -> u64 {
    if x3_rmm_p == 0 {
        x3_rmm_p = nd_mmap(X3_RMB);
    }
    if x3_rmm_p == 0 { exit(99); }
    return x3_rmm_p;
}

@span(return, X3_DLB) fn x3_dlm() -> u64 {
    if x3_dlm_p == 0 {
        x3_dlm_p = nd_mmap(X3_DLB);
    }
    if x3_dlm_p == 0 { exit(99); }
    return x3_dlm_p;
}

@span(return, X3_SB) fn x3_sbm() -> u64 {
    if x3_sbm_p == 0 {
        x3_sbm_p = nd_alloc(X3_SB);
    }
    if x3_sbm_p == 0 { exit(99); }
    return x3_sbm_p;
}

@span(return, X3_RESB) fn x3_resm() -> u64 {
    if x3_resm_p == 0 {
        x3_resm_p = nd_mmap(X3_RESB);
    }
    if x3_resm_p == 0 { exit(99); }
    return x3_resm_p;
}

@span(return, XR_SZ) fn x3_tmpm() -> u64 {
    if x3_tmpm_p == 0 {
        x3_tmpm_p = nd_alloc(XR_SZ);
    }
    if x3_tmpm_p == 0 { exit(99); }
    return x3_tmpm_p;
}

// The walks' staging (XE_KB slots): signing payloads, signatures and
// hashes (xe_fe.tl's XFS_* layout), keccak256_many's arrays.
const X3_STPB = 540672;            // XE_KB * XFE_PBS
const X3_STSB = 65536;             // XE_KB * XFE_SLS
var x3_stpb_p: u64;
var x3_stsl_p: u64;
var x3_sref: [u64; 256];
var x3_spn: [u64; 256];            // the signing payload's length, 0: nothing to hash
var x3_spar: [u64; 256];
var x3_sq: [u64; 256];             // the recovery's queue position

@pre(c < XE_KB) @span(return, XFE_PBS) fn x3_stpb(c: u64) -> u64 {
    if x3_stpb_p == 0 {
        x3_stpb_p = nd_mmap(X3_STPB);
    }
    if x3_stpb_p == 0 { exit(99); }
    return mem_sl(x3_stpb_p, X3_STPB, XFE_PBS * c, XFE_PBS);
}

@pre(c < XE_KB) @span(return, XFE_SLS) fn x3_stsl(c: u64) -> u64 {
    if x3_stsl_p == 0 {
        x3_stsl_p = nd_mmap(X3_STSB);
    }
    if x3_stsl_p == 0 { exit(99); }
    return mem_sl(x3_stsl_p, X3_STSB, XFE_SLS * c, XFE_SLS);
}

@span(return, XE_KAB) fn x3_kam() -> u64 {
    return xe_kam();
}

// Account i's cache record.
@span(return, X3_AR) @pre(i < XI_MAX) fn x3_ar(i: u64) -> u64 {
    return mem_sl(x3_accm(), X3_ARB, X3_AR * i, X3_AR);
}

// Hot position i's scratch and result cell.
@span(return, X3_TS) @pre(i < PR_MAXTX) fn x3_tsp(i: u64) -> u64 {
    return mem_sl(x3_tsm(), X3_TSB, X3_TS * i, X3_TS);
}

@span(return, XE_RES) @pre(i < PR_MAXTX) fn x3_cell(i: u64) -> u64 {
    return mem_sl(x3_resm(), X3_RESB, XE_RES * i, XE_RES);
}

@span(return, 32) @pre(o < X3_SCH) fn x3_s(o: u64) -> u64 {
    return mem_sl(x3_sbm(), X3_SB, o, 32);
}

// The record at block position k of the selection (xpp_refs).
@span(return, XR_SZ) fn x3_rec(k: u64) -> u64 {
    if k >= PR_MAXTX {
        rt_fatal(98);
    }
    return xe_src_rec(xpp_ref(k));
}

fn x3_init() -> u64 {
    if x3_ready == 1 {
        return 0;
    }
    x3_ready = 1;
    x3_can = 0;
    if xe_getenv(bufaddr(x3_k1), 14) == 1 {
        x3_can = 1;
    }
    x3_ep = 0;
    x3_valid = 0;
    x3_rhi = 0;
    let s = x3_sbm();
    hd_zero(s, X3_SB);
    hd_u64_32(mem_sl(s, X3_SB, X3_SKP, 32), HD_RING_PTR);
    return 0;
}

// ---- the record --------------------------------------------------------------

// The leader's mark on a record (bits 32-63 of its last word, XR_SEEN_KID,
// unused by the v0 feed): 0 not looked at, else (hardfork + 1) << 8 |
// X3_MNOFT when it names no fee token | 1 not the kernel's shape, or 2
// completed for the kernel under that hardfork.
const X3_MNOFT = 16;
@span(x, XR_SZ) fn x3_mark(x: u64) -> u64 {
    return load64(x + 248) >> 32;
}

@span(x, XR_SZ) fn x3_set_mark(x: u64, v: u64) -> u64 {
    store64(x + 248, (load64(x + 248) & X3_U32) | ((v & X3_U32) << 32));
    return 0;
}

// Positions k0 .. of the selection completed as admission leaves their
// records for the kernel, XE_KB at a time (once a fork: the mark): the hot
// shape's fields from one walk of the raw bytes (xfe_t76, whose fee token
// is pathUSD), the sender when the record has none (the signing hashes in
// one keccak256_many, one batched recovery: xe_fe.tl's xe_fe_batch_recover),
// the replay hashes keccak256(signing payload || sender) and seen keys
// keccak256(replay hash || u(1)) in one keccak256_many each, the account
// indexes and token columns, flags hot, sender and admitted. Returns how
// many from k0 on are the kernel's shape, in a row.
fn x3_prep(k0: u64, n: u64, hf: u64) -> u64 {
    if k0 >= n || n > PR_MAXTX {
        return 0;
    }
    let c = 0;
    // pass 1: the walks
    while c < XE_KB && wadd(k0, c) < n fuel XE_KB {
        let ref = xpp_ref(wadd(k0, c));
        x3_sref[c] = ref;
        x3_spn[c] = 0;
        x3_sq[c] = XE_U64;
        let x = xe_src_rec(ref);
        let mk = x3_mark(x);
        if (mk >> 8) == wadd(hf, 1) {
            if (mk & 15) != 2 {
                break;
            }
        } else if x3_walk(c, ref, hf) == 0 {
            break;
        }
        c = c + 1;
    }
    // pass 2: the signing hashes of those without a sender
    let a = x3_kam();
    let m = 0;
    let j = 0;
    while j < c && j < XE_KB fuel XE_KB {
        let x2 = xe_src_rec(x3_sref[j]);
        if x3_spn[j] != 0 && (xr_flags(x2) & XR_F_SENDER) == 0 && m < XE_KB {
            xe_kput(m, x3_stpb(j), x3_spn[j], x3_stsl(j) + XFS_SH);
            m = m + 1;
        }
        j = j + 1;
    }
    xe_kmany(m);
    // pass 3: their senders, one batched recovery
    let queue = 0;
    if srq_n == 0 {
        queue = 1;
    }
    let j3 = 0;
    while j3 < c && j3 < XE_KB fuel XE_KB {
        let x3 = xe_src_rec(x3_sref[j3]);
        if x3_spn[j3] != 0 && (xr_flags(x3) & XR_F_SENDER) == 0 {
            let sl = x3_stsl(j3);
            let d = mem_sl(x3, XR_SZ, XR_SENDER, 20);
            let pos = XE_U64;
            if queue == 1 {
                pos = srq_arm(d);
            }
            let rc = secp256k1_recover(mem_sl(sl, XFE_SLS, XFS_SH, 32), x3_spar[j3], mem_sl(sl, XFE_SLS, XFS_R, 32), mem_sl(sl, XFE_SLS, XFS_S, 32), d);
            if queue == 1 {
                srq_disarm();
            }
            if queue == 1 && srq_n > pos {
                x3_sq[j3] = pos;
            } else if rc == 0 {
                xfe_flag(x3, XR_F_SENDER);
            }
        }
        j3 = j3 + 1;
    }
    if queue == 1 {
        srq_flush();
        let j4 = 0;
        while j4 < c && j4 < XE_KB fuel XE_KB {
            let ps = x3_sq[j4];
            if ps < 256 && srq_rc[ps] == 0 {
                xfe_flag(xe_src_rec(x3_sref[j4]), XR_F_SENDER);
            }
            j4 = j4 + 1;
        }
    }
    // pass 4: replay hashes, then seen keys
    m = 0;
    let j5 = 0;
    while j5 < c && j5 < XE_KB fuel XE_KB {
        let x5 = xe_src_rec(x3_sref[j5]);
        let pn = x3_spn[j5];
        if pn != 0 && (xr_flags(x5) & XR_F_SENDER) != 0 && pn <= XFE_PBS - 20 && m < XE_KB {
            let pb = x3_stpb(j5);
            hd_copy(mem_sl(pb, XFE_PBS, pn, 20), mem_sl(x5, XR_SZ, XR_SENDER, 20), 20);
            xe_kput(m, pb, pn + 20, x5 + XR_REPLAY);
            m = m + 1;
        }
        j5 = j5 + 1;
    }
    xe_kmany(m);
    m = 0;
    let j6 = 0;
    while j6 < c && j6 < XE_KB fuel XE_KB {
        let x6 = xe_src_rec(x3_sref[j6]);
        if x3_spn[j6] != 0 && (xr_flags(x6) & XR_F_SENDER) != 0 && m < XE_KB {
            let sl6 = x3_stsl(j6);
            hd_copy(mem_sl(sl6, XFE_SLS, XFS_SEEN, 32), x6 + XR_REPLAY, 32);
            hd_u64_32(mem_sl(sl6, XFE_SLS, XFS_SEEN + 32, 32), HD_SEEN);
            xe_kput(m, sl6 + XFS_SEEN, 64, x6 + XR_SEEN);
            m = m + 1;
        }
        j6 = j6 + 1;
    }
    xe_kmany(m);
    // pass 5: indexes, columns, flags, marks
    let good = 0;
    let run = 1;
    let j7 = 0;
    while j7 < c && j7 < XE_KB fuel XE_KB {
        let x7 = xe_src_rec(x3_sref[j7]);
        if x3_spn[j7] != 0 {
            let f7 = xr_flags(x7);
            let si = XI_NONE;
            if (f7 & XR_F_SENDER) != 0 {
                si = xi_get(x7 + XR_SENDER);
            }
            let ti = xi_get(x7 + XR_TO);
            let tok = xi_tokid(x7 + XR_TOKEN);
            let ftk = tok;           // no fee token named: the call's (user_tokens[sender] zero: x3_hot checks it every block)
            if (x3_mark(x7) & X3_MNOFT) == 0 {
                ftk = xi_tokid(xi_fixa(XFA_PATH) + 12);
            }
            if si < XI_MAX && ti < XI_MAX && tok < XE_NTOK && ftk < XE_NTOK {
                xr_set_idx(x7, si, ti);
                xr_set_colf(x7, tok, ftk, f7 | XR_F_ADMIT);
                x3_set_mark(x7, (wadd(hf, 1) << 8) | (x3_mark(x7) & X3_MNOFT) | 2);
            } else {
                run = 0;
            }
        }
        if run == 1 {
            good = wadd(good, 1);
        }
        j7 = j7 + 1;
    }
    return good;
}

// Position c's walk: ref's raw bytes through xfe_t76 into the scratch
// record (a 0x76 naming no fee token taken too: the call's token pays,
// marked X3_MNOFT), its hot fields copied into ref's record (its v0
// fields, the sender among them, kept), its signing payload and signature
// staged in slot c. 1 when it is a hot transfer or transferWithMemo, else
// 0 (marked not hot).
@pre(c < XE_KB) fn x3_walk(c: u64, ref: u64, hf: u64) -> u64 {
    let x = xe_src_rec(ref);
    x3_set_mark(x, (wadd(hf, 1) << 8) | 1);
    let n = xr_raw_len(x);
    if n < 2 || n > XFE_MAXRAW || n > XSV_RAWC {
        return 0;
    }
    let raw = xe_src_raw(ref, n);
    if load8(raw) != 0x76 {
        return 0;
    }
    let t = x3_tmpm();
    let pb = x3_stpb(c);
    xfe_okft = 1;
    let wr = xfe_t76(raw, n, t, pb, x3_stsl(c));
    xfe_okft = 0;
    if wr != 0 {
        return 0;
    }
    let tf = xr_flags(t);
    let kind = (tf >> XR_K_SHIFT) & 15;
    let pn = xfe_pn_set;
    if (tf & XR_F_HOT) == 0 || (kind != XR_K_TRANSFER && kind != XR_K_MEMO) || pn == 0 || pn > XFE_PBS - 20 || xfe_par_set > 1 {
        return 0;
    }
    if xfe_noft == 1 {
        x3_set_mark(x, x3_mark(x) | X3_MNOFT);
    }
    store64(x + XR_GAS, load64(t + XR_GAS));
    store64(x + XR_VB, load64(t + XR_VB));
    store64(x + XR_MAXFEE, load64(t + XR_MAXFEE));
    store64(x + XR_PRIO, load64(t + XR_PRIO));
    store64(x + XR_AMT, load64(t + XR_AMT));
    store64(x + XR_AMT + 8, load64(t + XR_AMT + 8));
    store64(x + XR_VA, load64(t + XR_VA));
    hd_copy(x + XR_TO, t + XR_TO, 20);
    hd_copy(x + XR_TOKEN, t + XR_TOKEN, 20);
    xr_set_len(x, n, xr_igas(t));
    // the flags: the walk's (hot, kind, calldata offset) and the sender bit the feed set
    xr_set_colf(x, XR_NOCOL, XR_NOCOL, tf | (xr_flags(x) & XR_F_SENDER));
    x3_spn[c] = pn;
    x3_spar[c] = xfe_par_set;
    return 1;
}

// ---- the reverse map: a balance, receive-policy or user-token slot key -> its account ----

@span(k32, 32) fn x3_rm_put(k32: u64, i: u64) -> u64 {
    let tb = x3_rmm();
    let j = load64(k32) & X3_RMASK;
    let n = 0;
    while n < X3_RMN fuel X3_RMN {
        let c = mem_sl(tb, X3_RMB, 8 * j, 8);
        let v = load64(c);
        if v == 0 {
            store64(c, wadd(i, 1));
            return 1;
        }
        if v == wadd(i, 1) {
            let r = xi_rec(i);
            if xe_eq32(r + XA_BKEY, k32) == 1 || xe_eq32(r + XA_PKEY, k32) == 1 || xe_eq32(r + XA_UKEY, k32) == 1 {
                return 1;
            }
        }
        j = (j + 1) & X3_RMASK;
        n = n + 1;
    }
    return 0;
}

// The account whose balance or receive-policy key is k32, else XI_MAX.
@span(k32, 32) fn x3_rm_find(k32: u64) -> u64 {
    let tb = x3_rmm();
    let j = load64(k32) & X3_RMASK;
    let n = 0;
    while n < X3_RMN fuel X3_RMN {
        let v = load64(mem_sl(tb, X3_RMB, 8 * j, 8));
        if v == 0 {
            return XI_MAX;
        }
        let i = v - 1;
        if i < XI_MAX {
            let r = xi_rec(i);
            if xe_eq32(r + XA_BKEY, k32) == 1 || xe_eq32(r + XA_PKEY, k32) == 1 || xe_eq32(r + XA_UKEY, k32) == 1 {
                return i;
            }
        }
        j = (j + 1) & X3_RMASK;
        n = n + 1;
    }
    return XI_MAX;
}

// The index of the address at a20 when it has one (no insert), else XI_MAX.
@span(a20, 20) fn x3_find(a20: u64) -> u64 {
    let tb = xi_tabm();
    let j = xi_home(a20);
    let n = 0;
    while n < XI_TCAP fuel XI_TCAP {
        let v = load64(mem_sl(tb, XI_TB, 8 * j, 8));
        if v == 0 {
            return XI_MAX;
        }
        let i = v - 1;
        if i < XI_MAX {
            let r = xi_rec(i);
            if load64(r + 12) == load64(a20) && load64(r + 20) == load64(a20 + 8) && load64(r + 24) == load64(a20 + 12) {
                return i;
            }
        }
        j = (j + 1) & XI_TMASK;
        n = n + 1;
    }
    return XI_MAX;
}

// ---- fills -------------------------------------------------------------------

// Account i's facts (xe_nb.tl xe_acc's: its static flags, XF_SLOW for code or
// an existing account with nonce 0, from T14 for a configuration
// commitment, XF_POLICY for a receive policy) into its
// kernel flags byte, once an epoch; its balances are then filled again (a
// balance fill ORs XF_WIDE into the byte). 1 when the state answered.
@pre(i < XI_MAX) fn x3_acc(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AFE) == x3_ep {
        return 1;
    }
    let r = xi_rec(i);
    let fl = load64(r + XA_SFL) & 255;
    if fl == 0 {
        let cd = xn_acct(r + 12, mem_sl(x3_sbm(), X3_SB, X3_SACC, 64));
        if cd == XE_U64 {
            return 0;
        }
        // code, or an existing empty account (nonce 0): the generic path's;
        // an account with no record (a storage-only holder) is the kernel's
        // (xe_nb.tl xe_acc's rule)
        if (cd & 1) != 0 {
            fl = XF_SLOW;
        } else if (cd >> 1) == 0 && xn_exists(r + 12) == 1 {
            fl = XF_SLOW;
        }
        let v = x3_s(X3_SV);
        let h = load64(r + XA_HP);
        if h == 0 {
            h = xn_find(xi_fixa(XFA_REG) + 12, r + XA_PKEY);
            store64(r + XA_HP, h);
        }
        if xn_rd(xi_fixa(XFA_REG) + 12, r + XA_PKEY, h, v) == 0 {
            return 0;
        }
        if load8(v + 31) != 0 {
            fl = fl | XF_POLICY;
        }
        // from T14 an account with a configuration commitment has its root
        // key retired (xe_nb.tl xe_acc's): the generic path's
        if x3_fk >= Fork.T14 {
            if xn_cc(r + 12, v) == 0 {
                return 0;
            }
            if xe_w32z(v) == 0 {
                fl = fl | XF_SLOW;
            }
        }
    }
    store8(xe_flg(i), fl);
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        store64(a + X3_ABE + 8 * t, 0);
        t = t + 1;
    }
    store64(a + X3_AUE, 0);
    if load64(a + X3_ARM) == 0 {
        if x3_rm_put(r + XA_BKEY, i) == 0 || x3_rm_put(r + XA_PKEY, i) == 0 || x3_rm_put(r + XA_UKEY, i) == 0 {
            rt_fatal(99);
            return 0;
        }
        store64(a + X3_ARM, 1);
    }
    store64(a + X3_AFE, x3_ep);
    x3_l_fill = wadd(x3_l_fill, 1);
    return 1;
}

// Account i's balance in token t into its kernel cell, once an epoch (after
// x3_acc(i)): 2^128 or more marks it XF_WIDE (the generic path). The fee
// manager's are xe_fee's, every block. 1 when the state answered.
@pre(t < XE_NTOK && i < XI_MAX) fn x3_bal(t: u64, i: u64) -> u64 {
    if i == xi_fm {
        return 1;
    }
    let a = x3_ar(i);
    if load64(a + X3_ABE + 8 * t) == x3_ep {
        return 1;
    }
    let r = xi_rec(i);
    let tr = xi_trec(t);
    let v = x3_s(X3_SV);
    let h = load64(r + XA_HB + 8 * t);
    if h == 0 {
        h = xn_find(tr + 12, r + XA_BKEY);
        store64(r + XA_HB + 8 * t, h);
    }
    if xn_rd(tr + 12, r + XA_BKEY, h, v) == 0 {
        return 0;
    }
    let lo = bswap(load64(v + 24));
    let hi = bswap(load64(v + 16));
    if (load64(v) | load64(v + 8)) != 0 {
        lo = 0;
        hi = 0;
        let f = xe_flg(i);
        store8(f, load8(f) | XF_WIDE);
    }
    let c = xe_cell(t, i);
    store64(c, lo);
    store64(c + 8, hi);
    store64(a + X3_ABE + 8 * t, x3_ep);
    x3_l_fill = wadd(x3_l_fill, 1);
    return 1;
}

// FeeManager user_tokens[account i] is zero (a transaction naming no fee
// token pays in its call's token), read once an epoch (after x3_acc(i)):
// 1, else 0 (or the state did not answer).
@pre(i < XI_MAX) fn x3_utok(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AUE) != x3_ep {
        let r = xi_rec(i);
        let v = x3_s(X3_SV);
        let fma = xi_fixa(XFA_FM) + 12;
        let h = load64(r + XA_HU);
        if h == 0 {
            h = xn_find(fma, r + XA_UKEY);
            store64(r + XA_HU, h);
        }
        if xn_rd(fma, r + XA_UKEY, h, v) == 0 {
            return 0;
        }
        store64(a + X3_AUN, 1 - xe_w32z(v));
        store64(a + X3_AUE, x3_ep);
        x3_l_fill = wadd(x3_l_fill, 1);
    }
    if load64(a + X3_AUN) != 0 {
        return 0;
    }
    return 1;
}

// Account i's cells stale: filled again on its next touch.
@pre(i < XI_MAX) fn x3_kill(i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_AFE) != 0 {
        store64(a + X3_AFE, 0);
        x3_l_inv = wadd(x3_l_inv, 1);
    }
    return 0;
}

// ---- the ring and the seen table ------------------------------------------------

// The NonceManager's u64 at slot key k32 (its top 24 bytes zero) into the
// scratch value; 1 when the state answered with a u64.
@span(k32, 32) fn x3_nm_u64(k32: u64) -> u64 {
    let v = x3_s(X3_SV);
    if xn_rd(xe_fixa_nm(), k32, 0, v) == 0 || hd_iszero(v, 24) == 0 {
        return 0;
    }
    return 1;
}

// The cache's ring slots p0 .. p0 + cnt - 1 (mod XE_RN) set from the node's
// ring, oldest first: the hash a slot held in the cache leaves the seen
// table (the node zeroed its seen entry when it evicted it), the node's
// hash takes the slot and, when its seen value is nonzero, a seen cell
// naming the slot. XE_KB slots a step: their keys, then the seen keys,
// through keccak256_many. 1, else 0 when a value did not read or fit.
fn x3_ring_sync(p0: u64, cnt: u64) -> u64 {
    if p0 >= XE_RN || cnt > XE_RN {
        return 0;
    }
    let mm = xe_mm();
    let nm = xe_fixa_nm();
    let done = 0;
    let p = p0;
    let step = 0;
    while step < 11720 && done < cnt fuel 11720 {
        step = step + 1;
        let k = cnt - done;
        if k > XE_KB {
            k = XE_KB;
        }
        let j = 0;
        let q = p;
        while j < k fuel XE_KB {
            let x = x3_tsp(j);
            store64(x + X3_TPOS, q);
            hd_u64_32(x + X3_TPRE, q);
            hd_u64_32(x + X3_TPRE + 32, HD_RING);
            xe_kput(j, x + X3_TPRE, 64, x + X3_TRK);
            q = wadd(q, 1);
            if q >= XE_RN {
                q = 0;
            }
            j = j + 1;
        }
        xe_kmany(k);
        let m2 = 0;
        let j2 = 0;
        while j2 < k fuel XE_KB {
            let x2 = x3_tsp(j2);
            if xn_rd(nm, x2 + X3_TRK, 0, x2 + X3_TOLD) == 0 {
                return 0;
            }
            store64(x2 + X3_TFL, 0);
            if xe_w32z(x2 + X3_TOLD) == 0 && m2 < XE_KB {
                store64(x2 + X3_TFL, 1);
                hd_copy(x2 + X3_TPRE, x2 + X3_TOLD, 32);
                hd_u64_32(x2 + X3_TPRE + 32, HD_SEEN);
                xe_kput(m2, x2 + X3_TPRE, 64, x2 + X3_TOK);
                m2 = m2 + 1;
            }
            j2 = j2 + 1;
        }
        xe_kmany(m2);
        let j3 = 0;
        while j3 < k fuel XE_KB {
            let x3 = x3_tsp(j3);
            let ps = load64(x3 + X3_TPOS);
            if ps >= XE_RN {
                return 0;
            }
            let rs = xe_ring(ps);
            if xe_w32z(rs) == 0 {
                let c = xe_seen_find(mm, rs);
                if c != 0 && c <= XE_SCAP {
                    xe_seen_del(mm, c - 1);
                }
            }
            hd_copy(rs, x3 + X3_TOLD, 32);
            if load64(x3 + X3_TFL) == 1 {
                if x3_nm_u64(x3 + X3_TOK) == 0 {
                    return 0;
                }
                let e = bswap(load64(x3_s(X3_SV) + 24));
                if e != 0 {
                    xe_seen_put(mm, rs, ps, e);
                }
                if ps >= x3_rhi {
                    x3_rhi = ps + 1;
                }
            }
            j3 = j3 + 1;
        }
        done = done + k;
        p = q;
    }
    return 1;
}

// The node's ring pointer, XE_RN when it did not read.
fn x3_node_ptr() -> u64 {
    let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
    let v = x3_s(X3_SV);
    if xn_rd(xe_fixa_nm(), kp, xe_hptr, v) == 0 || hd_iszero(v, 24) == 0 {
        return XE_RN;
    }
    xe_hptr = xn_find(xe_fixa_nm(), kp);
    let p = bswap(load64(v + 24));
    if p >= XE_RN {
        return XE_RN;
    }
    return p;
}

// The cache's ring and seen table emptied (every slot below x3_rhi), then
// filled from the node's: from its pointer, the slot it evicts next, when
// that slot holds a hash (the ring has wrapped), else from slot 0 to the
// pointer. 1, else 0 (the cache stays invalid).
fn x3_ring_fill() -> u64 {
    let mm = xe_mm();
    let p = 0;
    let lim = x3_rhi;
    if lim > XE_RN {
        lim = XE_RN;
    }
    while p < lim fuel XE_RN {
        let rs = xe_ring(p);
        if xe_w32z(rs) == 0 {
            let c = xe_seen_find(mm, rs);
            if c != 0 && c <= XE_SCAP {
                xe_seen_del(mm, c - 1);
            }
            hd_zero(rs, 32);
        }
        p = p + 1;
    }
    x3_rhi = 0;
    let np = x3_node_ptr();
    if np >= XE_RN {
        return 0;
    }
    if x3_ring_sync(np, 1) == 0 {
        return 0;
    }
    let ok = 0;
    if xe_w32z(xe_ring(np)) == 0 {
        // wrapped: every slot, oldest (np) first
        ok = x3_ring_sync(np, XE_RN);
    } else {
        ok = x3_ring_sync(0, np);
    }
    store64(xe_misc() + XM_PTR, np);
    return ok;
}

// The cache dropped and filled again: a new epoch (every account's cells
// stale), the ring and seen table from the node. 1, else 0.
fn x3_drop() -> u64 {
    x3_ep = wadd(x3_ep, 1);
    x3_n_rfill = wadd(x3_n_rfill, 1);
    if x3_n_rfill > 1 {
        x3_n_drop = wadd(x3_n_drop, 1);
    }
    return x3_ring_fill();
}

// ---- the block -----------------------------------------------------------------

// This block's facts in the kernel's misc words and the coinbase's keys
// (xe_nb.tl xe_block_begin's), the per-block reads (token configs, fee
// sides) due again.
fn x3_blk(ts: u64) -> u64 {
    let s = xe_sbm();
    let cb = mem_sl(s, XE_SB, XB_CB, 32);
    let cn = x3_s(X3_SCN);
    hd_zero(cn, 32);
    if vt_fee_recipient != 0 {
        mem_copy(cn + 12, vt_fee_recipient, 20);
    }
    if xi_eqw(cn, cb) == 0 || xe_hvt == 0 {
        hd_copy(cb, cn, 32);
        xi_map(mem_sl(s, XE_SB, XB_VTK, 32), cb, HD_FM_VALIDATOR);
        xi_map(mem_sl(s, XE_SB, XB_CK, 32), cb, HD_FM_COLLECTED);
        xe_hvt = 0;
        let t = 0;
        while t < XE_NTOK fuel XE_NTOK {
            store64(xi_trec(t) + XT_CBOK, 0);
            t = t + 1;
        }
    }
    x3_now = ts;
    x3_bf = imp_next_base_fee(ts);
    x3_gl = imp_p_gas_limit;
    let mi = xe_misc();
    store64(mi + XM_NOW, x3_now);
    store64(mi + XM_BASEFEE, x3_bf);
    store64(mi + XM_GASLIM, x3_gl);
    xe_run = wadd(xe_run, 1);
    xe_gn = 0;
    return 0;
}

// Tokens tok and ftk usable this block (their configs and the fee token's
// side read, once a block): 1, else 0.
@pre(tok < XE_NTOK && ftk < XE_NTOK) fn x3_toks(tok: u64, ftk: u64) -> u64 {
    xe_tcfg(tok);
    xe_tcfg(ftk);
    return xe_fee(ftk);
}

// Cell (t, i) written by the segment: listed once a block.
@pre(t < XE_NTOK && i < XI_MAX) fn x3_dirty(t: u64, i: u64) -> u64 {
    let a = x3_ar(i);
    if load64(a + X3_ADS + 8 * t) == x3_ser {
        return 0;
    }
    store64(a + X3_ADS + 8 * t, x3_ser);
    let n = x3_dn;
    if n >= X3_DLN {
        rt_fatal(99);
        return 0;
    }
    store64(mem_sl(x3_dlm(), X3_DLB, 8 * n, 8), t | (i << 8));
    x3_dn = n + 1;
    return 0;
}

// A reverted transaction (record r, its result cell c, the write set its
// xe_tx call left at w, its position's scratch x) taken back out of the
// arenas: its seen cell, the ring slot's hash and expiry, the pointer, and
// its fee (the payer's fee-token balance, the fee manager's, collected
// fees). The evicted hash gets its cell back with the expiry the slot had
// (at most now: the kernel refuses to evict a live one; a hash with no
// cell then has one that is not live, which reads the same). 1, else 0
// (the cache must be dropped).
@span(r, XR_SZ, c, XE_RES, w, XE_WSB, x, X3_TS) fn x3_undo(r: u64, c: u64, w: u64, x: u64) -> u64 {
    let mm = xe_mm();
    let e0 = load64(w);
    let p = e0 >> 32;
    if (e0 & 255) != XW_NONCE || p >= XE_RN || p != load64(x + X3_TPOS) {
        return 0;
    }
    let hc = xe_seen_find(mm, r + XR_REPLAY);
    if hc != 0 && hc <= XE_SCAP {
        xe_seen_del(mm, hc - 1);
    }
    let rs = xe_ring(p);
    hd_copy(rs, x + X3_TOLD, 32);
    let ex = load64(x + X3_TEXP);
    if ((e0 >> 8) & 1) == 1 && ex != 0 {
        if ex > x3_now {
            return 0;
        }
        xe_seen_put(mm, rs, p, ex);
    }
    store64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8), ex);
    let mi = xe_misc();
    store64(mi + XM_PTR, p);
    let fee = xe_res_fee(mm, r, load64(c));
    let s = xr_sender_idx(r);
    let ftk = xr_fee_col(r);
    let fm = xi_fm;
    if s >= XE_MAXA || ftk >= XE_NTOK || fm >= XE_MAXA {
        return 0;
    }
    let pb = xe_cell(ftk, s);
    let lo = adc(load64(pb), fee, 0);
    let hi = adc(load64(pb + 8), 0, carry());
    store64(pb, lo);
    store64(pb + 8, hi);
    let fb = xe_cell(ftk, fm);
    let flo = sbb(load64(fb), fee, 0);
    let fhi = sbb(load64(fb + 8), 0, carry());
    store64(fb, flo);
    store64(fb + 8, fhi);
    let cl = mem_sl(mi, 512, XM_COLL + 16 * ftk, 16);
    let clo = sbb(load64(cl), fee, 0);
    let chi = sbb(load64(cl + 8), 0, carry());
    store64(cl, clo);
    store64(cl + 8, chi);
    return 1;
}

// The hot segment's keys for its writes: each position's ring slot key
// (keccak256(u(pos) . u(2))) and the evicted hash's seen key
// (keccak256(old . u(1))), XE_KB at a time.
fn x3_keys(h: u64) -> u64 {
    if h > PR_MAXTX {
        return 0;
    }
    let i = 0;
    let j = 0;
    while i < h fuel PR_MAXTX {
        if j >= XE_KB {
            xe_kmany(XE_KB);
            j = 0;
        }
        let x = x3_tsp(i);
        hd_u64_32(x + X3_TPRE, load64(x + X3_TPOS));
        hd_u64_32(x + X3_TPRE + 32, HD_RING);
        xe_kput(j, x + X3_TPRE, 64, x + X3_TRK);
        j = j + 1;
        i = i + 1;
    }
    if j <= XE_KB {
        xe_kmany(j);
    }
    let i2 = 0;
    let j2 = 0;
    while i2 < h fuel PR_MAXTX {
        let x2 = x3_tsp(i2);
        store64(x2 + X3_TFL, 0);
        if xe_w32z(x2 + X3_TOLD) == 0 {
            if j2 >= XE_KB {
                xe_kmany(XE_KB);
                j2 = 0;
            }
            store64(x2 + X3_TFL, 1);
            hd_copy(x2 + X3_TPRE, x2 + X3_TOLD, 32);
            hd_u64_32(x2 + X3_TPRE + 32, HD_SEEN);
            xe_kput(j2, x2 + X3_TPRE, 64, x2 + X3_TOK);
            j2 = j2 + 1;
        }
        i2 = i2 + 1;
    }
    if j2 <= XE_KB {
        xe_kmany(j2);
    }
    // the trie keys of the records the writes make (xe_nb.tl xe_gnonce's:
    // each seen entry's, and the ring slot's where it was empty), offered
    // to the state at the write (xn_offer) so it hashes none of them alone
    let i3 = 0;
    let j3 = 0;
    while i3 < h fuel PR_MAXTX {
        if j3 >= XE_KB - 1 {
            xe_kmany(j3);
            j3 = 0;
        }
        let x3 = x3_tsp(i3);
        xe_kput(j3, x3_rec(i3) + XR_SEEN, 32, x3 + X3_TSTR);
        j3 = j3 + 1;
        if load64(x3 + X3_TFL) == 0 && j3 < XE_KB {
            xe_kput(j3, x3 + X3_TRK, 32, x3 + X3_TRTR);
            j3 = j3 + 1;
        }
        i3 = i3 + 1;
    }
    if j3 <= XE_KB {
        xe_kmany(j3);
    }
    return 0;
}

// The proposal on parent (its selection in xpp_refs, xpp_n) at ts_ms: the
// cache checked against parent, the leading hot segment completed, filled
// and run on the kernel (x3_h transactions, their results in xpp_res; a gas
// cut ends the block there, its rest back to the queue's head), and the
// next import armed to write it. Nothing with TL_XE other than 3.
// budget: fill 300 ns/tx with a warm cache, kernel 250 ns/tx (5 shared vCPUs, direction only)
@span(parent, 32) fn x3_hot(parent: u64, ts_ms: u64) -> u64 {
    x3_h = 0;
    x3_m = 0;
    x3_cut = 0;
    x3_gas = 0;
    x3_arm = 0;
    x3_live = 0;
    x3_jset = 0;
    x3_l_hot = 0;
    x3_l_gen = 0;
    x3_l_fill = 0;
    x3_l_inv = 0;
    x3_l_ring = 0;
    x3_l_pus = 0;
    x3_l_fus = 0;
    x3_l_kus = 0;
    x3_l_eus = 0;
    x3_l_rus = 0;
    x3_l_xus = 0;
    if xe_mode != 3 {
        return 0;
    }
    xe_init();
    x3_init();
    let ok = 0;
    if x3_valid == 1 && mem_eq(bufaddr(x3_tag), parent, 32) == 1 {
        ok = 1;
    }
    x3_valid = 0;                    // the arenas change from here until a seal
    let n = xpp_n;
    if n > PR_MAXTX || imp_px_w != 0 || imp_pa_on != 0 {
        return 0;                    // (TL_PAR workers would read the state before the segment's writes)
    }
    let t0 = imp_now_us();
    let ts = ts_ms / 1000;
    let hf = imp_hf_at(ts);
    let fk = na_tempo(hf);
    let m = 0;
    if n > 0 && fk >= Fork.T12 && fk <= Fork.T15 && gas_zone == 0 && hf < 4294967296 {
        if fk != x3_fk {
            ok = 0;                  // the facts depend on the fork (T14's root-key retirement)
            x3_fk = fk;
        }
        gas_set_fork(FORK_OSAKA, fk);
        xe_fe_cfg(imp_chain, gp(GP_TX), gp(GP_TX_DATA_ZERO), gp(GP_TX_FLOOR_PER_TOKEN), HD_EXP_GAS);
        x3_blk(ts);
        x3_ser = wadd(x3_ser, 1);
        x3_dn = 0;
        let t = 0;
        while t < 4 fuel 4 {
            x3_fu[t] = 0;
            t = t + 1;
        }
        let more = 1;
        let step = 0;
        while step < 129 && m < n && m < PR_MAXTX && more == 1 fuel 129 {
            step = step + 1;
            let g = x3_prep(m, n, hf);
            let e = wadd(m, g);
            if g < XE_KB {
                more = 0;
            }
            let u = 0;
            while u < XE_KB && m < e && m < PR_MAXTX fuel XE_KB {
                u = u + 1;
                let xc = x3_rec(m);
                let tok = xr_token_col(xc);
                let ftk = xr_fee_col(xc);
                if tok >= XE_NTOK || ftk >= XE_NTOK {
                    more = 0;
                    break;
                }
                if x3_toks(tok, ftk) == 0 {
                    more = 0;
                    break;
                }
                m = m + 1;
            }
            if g == 0 {
                more = 0;
            }
        }
    }
    x3_l_pus = wsub(imp_now_us(), t0);
    if m > 0 && ok == 0 {
        ok = x3_drop();
    }
    if m > 0 && ok == 1 && x3_node_ptr() != load64(xe_misc() + XM_PTR) {
        // (never: the cache follows the node's ring) dropped and filled again
        ok = x3_drop();
    }
    if ok == 0 {
        x3_l_fus = wsub(imp_now_us(), t0);
        return 0;                    // no cache this proposal: the seam runs every transaction
    }
    x3_live = 1;
    // the cold cells
    let i = 0;
    while i < m && i < PR_MAXTX fuel PR_MAXTX {
        let r = x3_rec(i);
        let s = xr_sender_idx(r);
        let d = xr_recip_idx(r);
        let tk = xr_token_col(r);
        let fc = xr_fee_col(r);
        if s >= XI_MAX || d >= XI_MAX || tk >= XE_NTOK || fc >= XE_NTOK {
            break;
        }
        if x3_acc(s) == 0 || x3_acc(d) == 0 {
            break;
        }
        if (x3_mark(r) & X3_MNOFT) != 0 && x3_utok(s) == 0 {
            break;                   // a stored fee token preference: the generic path's
        }
        if x3_bal(fc, s) == 0 || x3_bal(tk, s) == 0 || x3_bal(tk, d) == 0 {
            break;
        }
        i = i + 1;
    }
    m = i;
    x3_m = m;
    let t1 = imp_now_us();
    // the kernel: block order, until the first that is not a plain success
    // or whose gas limit no longer fits (imp_execute1's gas cut)
    let mm = xe_mm();
    let w = xe_wsm();
    let gl = imp_p_gas_limit;
    let shared = gl / 10;
    if hf >= HF_T4 {
        shared = 0;
    }
    let left = wsub(gl, shared);
    x3_ptr0 = load64(xe_misc() + XM_PTR);
    let gas = 0;
    let k = 0;
    while k < m && k < PR_MAXTX fuel PR_MAXTX {
        let r2 = x3_rec(k);
        if load64(r2 + XR_GAS) > left {
            x3_cut = 1;
            break;
        }
        let j1 = k + 8;
        if j1 < m {
            xe_pf_tx(mm, x3_rec(j1));
        }
        let j2 = k + 24;
        if j2 < m {
            xe_pf_rec(x3_rec(j2));
        }
        let p = load64(xe_misc() + XM_PTR);
        if p >= XE_RN {
            rt_fatal(92);
            return 0;
        }
        let pq = p + 8;
        if pq >= XE_RN {
            pq = pq - XE_RN;
        }
        if pq < XE_RN {
            xe_pf_ring(mm, pq);
        }
        let x = x3_tsp(k);
        hd_copy(x + X3_TOLD, xe_ring(p), 32);
        store64(x + X3_TEXP, load64(mem_sl(mm, XE_BYTES, XE_EXP + 8 * p, 8)));
        store64(x + X3_TPOS, p);
        let c = x3_cell(k);
        xe_tx1(mm, r2, c, w, 0);
        let st = load64(c) & 255;
        if st != XE_OK {
            if st == XE_REVERT {
                x3_n_rev = wadd(x3_n_rev, 1);
                if x3_undo(r2, c, w, x) == 0 {
                    x3_live = 0;     // the arenas are not the node's: dropped next time
                    return 0;
                }
            }
            break;
        }
        let used = load64(c) >> 8;
        left = wsub(left, used);
        gas = wadd(gas, used);
        let s2 = xr_sender_idx(r2);
        let d2 = xr_recip_idx(r2);
        let tk2 = xr_token_col(r2);
        let fc2 = xr_fee_col(r2);
        if s2 < XI_MAX && d2 < XI_MAX && tk2 < XE_NTOK && fc2 < XE_NTOK {
            x3_dirty(fc2, s2);
            x3_dirty(tk2, d2);
            if tk2 != fc2 {
                x3_dirty(tk2, s2);
            }
            x3_fu[fc2] = 1;
        }
        k = k + 1;
    }
    let h = k;
    if xe_can == 1 && h > 0 {
        // TL_XE_CANARY: the first recipient's balance one higher
        let r3 = x3_rec(0);
        let ti = xr_recip_idx(r3);
        let tok3 = xr_token_col(r3);
        if ti < XE_MAXA && tok3 < XE_NTOK {
            let cc = xe_cell(tok3, ti);
            store64(cc, wadd(load64(cc), 1));
            xe_can = 2;
        }
    }
    x3_h = h;
    x3_gas = gas;
    x3_ptr1 = load64(xe_misc() + XM_PTR);
    // the slots the kernel wrote are below x3_rhi too (x3_ring_fill empties them on a drop)
    if h > 0 {
        if x3_ptr1 <= x3_ptr0 {
            x3_rhi = XE_RN;
        } else if x3_ptr1 > x3_rhi {
            x3_rhi = x3_ptr1;
        }
    }
    let q = 0;
    while q < h && q < PR_MAXTX fuel PR_MAXTX {
        xpp_res[q] = 1 | (((load64(x3_cell(q)) >> 8) & X3_U32) << 32);
        q = q + 1;
    }
    if x3_cut == 1 {
        // the block ends here, as the import's gas cut: the rest back to
        // the queue's head, last first
        let z = n;
        while z > h fuel PR_MAXTX {
            z = z - 1;
            xe_src_requeue(xpp_ref(z));
            xpp_l_cut = wadd(xpp_l_cut, 1);
        }
        xpp_n = h;
        x3_n_cut = wadd(x3_n_cut, 1);
    }
    x3_keys(h);
    let t2 = imp_now_us();
    x3_l_hot = h;
    x3_l_fus = wsub(t1, t0);
    x3_l_kus = wsub(t2, t1);
    x3_u_fill = wadd(x3_u_fill, x3_l_fus);
    x3_u_prep = wadd(x3_u_prep, x3_l_pus);
    x3_u_k = wadd(x3_u_k, x3_l_kus);
    x3_n_hot = wadd(x3_n_hot, h);
    if h > 0 {
        x3_n_blk = wadd(x3_n_blk, 1);
    }
    x3_n_fill = wadd(x3_n_fill, x3_l_fill);
    return h;
}

// The hot transactions ahead of the general segment (xe_pipe.tl assembles
// and executes the block from this position on).
@total fn x3_base() -> u64 {
    if x3_live == 1 {
        return x3_h;
    }
    return 0;
}

// Around the general segment's import (xpp_exec_once): its xe_hot_put
// writes the segment (armed while the cache is live, a segment of 0 too:
// the journal's mark is set there).
fn x3_arm_on() -> u64 {
    x3_arm = x3_live;
    x3_hb = 0;
    x3_jset = 0;
    return 0;
}

fn x3_arm_off(us: u64) -> u64 {
    x3_arm = 0;
    x3_hb = 0;
    x3_l_xus = wadd(x3_l_xus, us);
    return 0;
}

// ---- the segment into the node state -----------------------------------------------

// Every balance cell the segment wrote, its final value, then the fee
// manager's balance and collected_fees[coinbase] in each fee token it paid
// in.
fn x3_put_bal() -> u64 {
    let v = x3_s(X3_SV);
    let n = x3_dn;
    if n > X3_DLN {
        rt_fatal(99);
        return 0;
    }
    let q = 0;
    while q < n fuel X3_DLN {
        let e = load64(mem_sl(x3_dlm(), X3_DLB, 8 * q, 8));
        let t = e & 255;
        let i = e >> 8;
        if t < XE_NTOK && i < XI_MAX {
            let c = xe_cell(t, i);
            let r = xi_rec(i);
            xe_put128(v, load64(c), load64(c + 8));
            let h = xn_wr(xi_trec(t) + 12, r + XA_BKEY, load64(r + XA_HB + 8 * t), v);
            if h == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(r + XA_HB + 8 * t, h);
        }
        q = q + 1;
    }
    let fm = xi_fm;
    let fma = xi_fixa(XFA_FM) + 12;
    let t2 = 0;
    while t2 < XE_NTOK fuel XE_NTOK {
        if x3_fu[t2] == 1 && fm < XI_MAX {
            let tr = xi_trec(t2);
            let c2 = xe_cell(t2, fm);
            let fr = xi_rec(fm);
            xe_put128(v, load64(c2), load64(c2 + 8));
            let h2 = xn_wr(tr + 12, fr + XA_BKEY, load64(fr + XA_HB + 8 * t2), v);
            if h2 == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(fr + XA_HB + 8 * t2, h2);
            let cl = mem_sl(xe_misc(), 512, XM_COLL + 16 * t2, 16);
            xe_put128(v, load64(cl), load64(cl + 8));
            let h3 = xn_wr(fma, tr + XT_COLL, load64(tr + XT_HCOLL), v);
            if h3 == 0 {
                rt_fatal(99);
                return 0;
            }
            store64(tr + XT_HCOLL, h3);
        }
        t2 = t2 + 1;
    }
    return 0;
}

// The segment's nonces: every evicted hash's seen entry zeroed, then each
// transaction's seen entry (its valid_before) and ring slot, then the ring
// pointer (xe_nb.tl xe_wb's order: evictions before inserts).
fn x3_put_nonce(h: u64) -> u64 {
    if h > PR_MAXTX {
        return 0;
    }
    let nm = xe_fixa_nm();
    let v = x3_s(X3_SV);
    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    let i = 0;
    while i < h fuel PR_MAXTX {
        let x = x3_tsp(i);
        if load64(x + X3_TFL) == 1 {
            if xn_wr(nm, x + X3_TOK, 0, z) == 0 {
                rt_fatal(99);
                return 0;
            }
        }
        i = i + 1;
    }
    let i2 = 0;
    while i2 < h fuel PR_MAXTX {
        let x2 = x3_tsp(i2);
        let r = x3_rec(i2);
        hd_u64_32(v, load64(r + XR_VB));
        xn_offer(r + XR_SEEN, x2 + X3_TSTR);
        if xn_wr(nm, r + XR_SEEN, 0, v) == 0 {
            rt_fatal(99);
            return 0;
        }
        if load64(x2 + X3_TFL) == 0 {
            xn_offer(x2 + X3_TRK, x2 + X3_TRTR);
        }
        if xn_wr(nm, x2 + X3_TRK, 0, r + XR_REPLAY) == 0 {
            rt_fatal(99);
            return 0;
        }
        i2 = i2 + 1;
    }
    if h > 0 {
        hd_u64_32(v, x3_ptr1);
        let kp = mem_sl(x3_sbm(), X3_SB, X3_SKP, 32);
        let hp = xn_wr(nm, kp, xe_hptr, v);
        if hp == 0 {
            rt_fatal(99);
            return 0;
        }
        xe_hptr = hp;
    }
    return 0;
}

// Hot transaction i's receipt tail (xe_nb.tl xe_take's layouts: in xe_rt
// the bloom, Transfer(from, to, amount) by the token, Transfer(payer, fee
// manager, fee) by the fee token; transferWithMemo's in xe_rt2 with
// TransferWithMemo(from, to, memo; amount) by the token between them, its
// memo the 32 bytes at the calldata's offset + 68 of the raw bytes) and
// exec's outputs (if_success, if_gas_used, if_logs) for the RPC's kept
// receipt. The tail's address: an 8-byte length, then the bytes.
@pre(i < PR_MAXTX) fn x3_tail(i: u64) -> u64 {
    let ref = xpp_ref(i);
    let r = xe_src_rec(ref);
    let cw = load64(x3_cell(i));
    let si = xr_sender_idx(r);
    let ti = xr_recip_idx(r);
    let tok = xr_token_col(r);
    let ftk = xr_fee_col(r);
    let fm = xi_fm;
    if si >= XI_MAX || ti >= XI_MAX || tok >= XE_NTOK || ftk >= XE_NTOK || fm >= XI_MAX {
        rt_fatal(98);
        return 0;
    }
    let sr = xi_rec(si);
    let tr = xi_rec(ti);
    let fr = xi_rec(fm);
    let kr = xi_trec(tok);
    let fk = xi_trec(ftk);
    let fee = xe_res_fee(xe_mm(), r, cw);
    let fl = xr_flags(r);
    if ((fl >> XR_K_SHIFT) & 15) == XR_K_MEMO {
        let cd = (fl >> XR_CD_SHIFT) & 4095;
        let n = xr_raw_len(r);
        if n > XSV_RAWC || cd > n || n - cd < 100 {
            rt_fatal(98);
            return 0;
        }
        let memo = mem_sl(xe_src_raw(ref, n), n, cd + 68, 32);
        let md = x3_s(X3_SK2);
        keccak256(memo, 32, md);
        let b2 = xe_rt2m();
        let bl2 = b2 + 11;
        rlp_copy_s(bl2, xe_bltp(tok, ftk, 1, fm), 256);
        hd_bl_bits(bl2, load64(sr + XA_BLOOM));
        hd_bl_bits(bl2, load64(tr + XA_BLOOM));
        hd_bl_bits(bl2, xe_bl3(md));
        let p2 = b2 + 270;
        xe_cp20(p2 + 3, kr + 12);
        xe_cp32(p2 + 59, sr);
        xe_cp32(p2 + 92, tr);
        xe_put128(p2 + 125, load64(r + XR_AMT), load64(r + XR_AMT + 8));
        let m2 = b2 + 427;
        xe_cp20(m2 + 3, kr + 12);
        xe_cp32(m2 + 59, sr);
        xe_cp32(m2 + 92, tr);
        xe_cp32(m2 + 125, memo);
        xe_put128(m2 + 158, load64(r + XR_AMT), load64(r + XR_AMT + 8));
        let q2 = b2 + 617;
        xe_cp20(q2 + 3, fk + 12);
        xe_cp32(q2 + 59, sr);
        xe_cp32(q2 + 92, fr);
        xe_put128(q2 + 125, fee, 0);
        if_success = 1;
        if_gas_used = cw >> 8;
        if_logs = b2 + 267;
        if_logs_len = XE_RT2 - 267;
        return b2;
    }
    let b = xe_rtm();
    let bl = b + 11;
    rlp_copy_s(bl, xe_bltp(tok, ftk, 0, fm), 256);
    hd_bl_bits(bl, load64(sr + XA_BLOOM));
    hd_bl_bits(bl, load64(tr + XA_BLOOM));
    let p = b + 270;
    xe_cp20(p + 3, kr + 12);
    xe_cp32(p + 59, sr);
    xe_cp32(p + 92, tr);
    xe_put128(p + 125, load64(r + XR_AMT), load64(r + XR_AMT + 8));
    let q = b + 427;
    xe_cp20(q + 3, fk + 12);
    xe_cp32(q + 59, sr);
    xe_cp32(q + 92, fr);
    xe_put128(q + 125, fee, 0);
    if_success = 1;
    if_gas_used = cw >> 8;
    if_logs = b + 267;
    if_logs_len = XE_RT - 267;
    return b;
}

// node/import.tl imp_execute1 (xe_nb.tl xe_block_begin with TL_XE=3),
// after exec_block_begin with the receipts trie open and the lanes begun
// (ok: 1 in the plain build branch): when
// armed, the hot segment's writes into the node state, its receipts into
// the trie (keys 0 .. h - 1), its gas into the lanes and imp_gas_sum, its
// kept receipts; returns h, the general segment's first receipt index.
// 0 when not armed.
// budget: emit 900 ns/tx (5 shared vCPUs, direction only)
@span(env, BE_SIZE) fn xe_hot_put(ok: u64, env: u64) -> u64 {
    x3_hb = 0;
    if x3_arm == 0 {
        return 0;
    }
    x3_arm = 0;
    let h = x3_h;
    if h > PR_MAXTX {
        rt_fatal(98);
        return 0;
    }
    if h > 0 && (ok == 0 || load64(env + BE_TIMESTAMP) != x3_now || load64(env + BE_BASE_FEE) != x3_bf || load64(env + BE_GAS_LIMIT) != x3_gl) {
        rt_fatal(98);                // the segment ran on other block facts, or the import is not the plain build
        return 0;
    }
    let t0 = imp_now_us();
    if h > 0 {
        x3_put_bal();
        x3_put_nonce(h);
        // exec's per-block cache reads the node state again (tempo.tl
        // tp_cache_bound's reset; it is empty here)
        let tm = tp_miss;
        tp_miss = 0;
        sx_reset();
        tp_miss = tm;
    }
    // the journal from here on: a new epoch, so a record the segment wrote
    // is journaled again when the general segment or exec's batched
    // write-back writes it (state.tl journals a record once an epoch)
    x3_jm = xn_jmark();
    x3_jset = 1;
    let t1 = imp_now_us();
    let bl = imp_bloom_m();
    let b = xe_rtm();
    let b2 = xe_rt2m();
    let cum = 0;
    let i = 0;
    while i < h fuel PR_MAXTX {
        let g = load64(x3_cell(i)) >> 8;
        cum = wadd(cum, g);
        let e = 0;
        if x3_tail(i) == xe_rtm() {
            e = imp_receipt_tail(0x76, i, 1, cum, mem_sl(b, XE_RT, 8, XE_RT - 8), XE_RT - 8, bl);
        } else {
            e = imp_receipt_tail(0x76, i, 1, cum, mem_sl(b2, XE_RT2, 8, XE_RT2 - 8), XE_RT2 - 8, bl);
        }
        if e != 0 {
            rt_fatal(98);
            return 0;
        }
        imp_lanes_tx(1, g);
        if imp_keep == 1 {
            imp_gas_sum = cum;
            x3_keep(i);
        }
        i = i + 1;
    }
    imp_gas_sum = cum;
    x3_hb = h;
    let t2 = imp_now_us();
    x3_l_eus = wadd(x3_l_eus, wsub(t2, t0));
    x3_l_rus = wadd(x3_l_rus, wsub(t2, t1));
    return h;
}

@trusted("node/import.tl's imp_keep_tx (@legacy): the RPC's kept receipt k from if_success, imp_gas_sum, if_gas_used, if_logs and if_logs_len, which x3_tail set together; halts for k >= IMP_MAX_TX") fn x3_keep(k: u64) -> u64 {
    return imp_keep_tx(k);
}

// The receipts xe_hot_put put ahead of the import's own (its kept receipt
// index base).
@total fn xe_hot_base() -> u64 {
    return x3_hb;
}

// ---- after the execution ---------------------------------------------------------

// The open block's journal from the segment's writes on: an account record
// written, or a balance slot of a token xe knows, a receive-policy slot or
// a user_tokens slot, stales its account's cells.
fn x3_inv() -> u64 {
    let jn = xn_jn();
    let a = mem_sl(x3_sbm(), X3_SB, X3_SA, 20);
    let k = x3_s(X3_SK2);
    let reg = xi_fixa(XFA_REG) + 12;
    let fma = xi_fixa(XFA_FM) + 12;
    let j = x3_jm;
    while j < jn fuel 4194304 {
        let kind = xn_jent(j, a, k);
        if kind == 1 {
            let i = x3_find(a);
            if i < XI_MAX {
                x3_kill(i);
            }
        } else if kind == 2 {
            let hit = 0;
            if hd_eqs(a, reg, 20) == 1 || hd_eqs(a, fma, 20) == 1 {
                hit = 1;
            } else {
                let t = 0;
                while t < XE_NTOK && hit == 0 fuel XE_NTOK {
                    let tr = xi_trec(t);
                    if load64(tr + XT_USED) == 1 && hd_eqs(a, tr + 12, 20) == 1 {
                        hit = 1;
                    }
                    t = t + 1;
                }
            }
            if hit == 1 {
                let i2 = x3_rm_find(k);
                if i2 < XI_MAX {
                    x3_kill(i2);
                }
            }
        }
        j = j + 1;
    }
    return 0;
}

// The execution done (ok 1, its state final; 0: it failed): the cache
// follows the general segment's ring slots and loses every account it
// wrote; then it is the parent's post-state plus this block's, valid once
// the block is sealed (x3_sealed).
fn x3_after(ok: u64) -> u64 {
    if x3_live == 0 {
        return 0;
    }
    if ok == 0 || x3_jset == 0 {
        x3_live = 0;
        return 0;
    }
    let t0 = imp_now_us();
    let np = x3_node_ptr();
    let p = load64(xe_misc() + XM_PTR);
    if np >= XE_RN || p >= XE_RN {
        x3_live = 0;
        return 0;
    }
    if np != p {
        let cnt = wsub(wadd(np, XE_RN), p);
        if np >= p {
            cnt = np - p;
        }
        if x3_ring_sync(p, cnt) == 0 {
            x3_live = 0;
            return 0;
        }
        store64(xe_misc() + XM_PTR, np);
        x3_l_ring = cnt;
        x3_n_ring = wadd(x3_n_ring, cnt);
    }
    if x3_can == 0 {
        x3_inv();
    }
    x3_n_inv = wadd(x3_n_inv, x3_l_inv);
    let g = wsub(x3_l_xus, x3_l_eus);
    x3_l_xus = wadd(g, wsub(imp_now_us(), t0));    // the general segment's, with this
    x3_u_e = wadd(x3_u_e, x3_l_eus);
    x3_u_r = wadd(x3_u_r, x3_l_rus);
    x3_u_g = wadd(x3_u_g, x3_l_xus);
    return 0;
}

// The proposal sealed (ok 1, digest out) or not.
@span(out, 32) fn x3_sealed(ok: u64, out: u64) -> u64 {
    if x3_live == 1 && ok == 1 {
        mem_copy(bufaddr(x3_tag), out, 32);
        x3_valid = 1;
        x3_l_gen = wsub(xpp_n, x3_h);
        x3_n_gen = wadd(x3_n_gen, x3_l_gen);
    }
    x3_live = 0;
    return 0;
}

// ---- counters ----------------------------------------------------------------------

var x3_w: [u8; 192] = "x3_hot x3_gen x3_fill x3_inv x3_ring x3_drop x3_rev x3_cut x3_fill_ns x3_k_ns x3_emit_ns x3_gen_ns x3_prep_ns x3_rcpt_ns x3_blk ";

// Word k of x3_w, then "=" v.
fn x3_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 192 && w <= k fuel 192 {
        let c = x3_w[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The XP line's (the last proposal): hot and general transactions, cells
// filled, accounts invalidated, ring slots caught up, cache drops (total),
// reverts undone (total), and L's ns a transaction in each phase: fill (the
// records' completion and the cold cells) and kernel a hot transaction,
// emit (the segment's writes and receipts) a hot transaction, general (the
// import less emit, with the cache's catch-up) a general one.
fn x3_summary() -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    let h = x3_l_hot;
    let g = x3_l_gen;
    x3_kv(0, h);
    x3_kv(1, g);
    x3_kv(2, x3_l_fill);
    x3_kv(3, x3_l_inv);
    x3_kv(4, x3_l_ring);
    x3_kv(5, x3_n_drop);
    x3_kv(6, x3_n_rev);
    x3_kv(7, x3_cut);
    x3_kv(8, xe_per(x3_l_fus, 1000, h));
    x3_kv(9, xe_per(x3_l_kus, 1000, h));
    x3_kv(10, xe_per(x3_l_eus, 1000, h));
    x3_kv(11, xe_per(x3_l_xus, 1000, g));
    x3_kv(12, xe_per(x3_l_pus, 1000, h));
    x3_kv(13, xe_per(x3_l_rus, 1000, h));
    return 0;
}

// The builder's RESULT line: the run's totals, the phases' ns a transaction.
fn x3_result() -> u64 {
    if xe_mode != 3 {
        return 0;
    }
    let h = x3_n_hot;
    let g = x3_n_gen;
    x3_kv(0, h);
    x3_kv(1, g);
    x3_kv(2, x3_n_fill);
    x3_kv(3, x3_n_inv);
    x3_kv(4, x3_n_ring);
    x3_kv(5, x3_n_drop);
    x3_kv(6, x3_n_rev);
    x3_kv(7, x3_n_cut);
    x3_kv(8, xe_per(x3_u_fill, 1000, h));
    x3_kv(9, xe_per(x3_u_k, 1000, h));
    x3_kv(10, xe_per(x3_u_e, 1000, h));
    x3_kv(11, xe_per(x3_u_g, 1000, g));
    x3_kv(12, xe_per(x3_u_prep, 1000, h));
    x3_kv(13, xe_per(x3_u_r, 1000, h));
    x3_kv(14, x3_n_blk);
    return 0;
}
