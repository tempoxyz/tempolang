// node_propose: builds this validator's block on a parent (node lane).
//
//   node_propose(parent, view, ts_ms, out) -> 1 wrote the new block's
//   32-byte digest at out (its bytes are kept as a verified candidate, so
//   node_block / node_verify / node_finalized find them), 0 none.
//
// It follows tempo's payload builder (crates/consensus/src/consensus/
// application/impl.rs build, crates/payload/builder): the header timestamp
// is ts_ms (at least the parent's + 1 ms), split into seconds and the
// millisecond part; gas limit the parent's; general / shared gas limits by
// the fork rules (imp_header_alone); base fee imp_next_base_fee;
// beneficiary vt_fee_recipient; extra data vt_extra (vt_extra_n bytes: the
// DKG dealer log or outcome the validator glue sets, empty when 0); zero
// mix hash, nonce and parent beacon root; empty withdrawals; requests hash
// of no requests (sha256 of the empty string); consensus context
// (vt_ctx_epoch, view, vt_ctx_pview, vt_ctx_leader = this validator's key).
// No subblock section: tempo removed subblocks (tempo #7449), and from T4
// its executor refuses the subblocks metadata system tx and every tx on a
// subblock nonce key, so the mempool refuses those too.
//
// Selection (pr_select), one pass over the mempool in arrival order. Each
// new entry is decoded once on its own (pr_classify: one transaction whose
// EIP-2718 encoding is its bytes, neither a system nor a subblock tx); its
// sender is recovered once and handed to the execution as an import.tl
// sender hint. An entry is taken while the block's gas fits as tempo's
// builder checks it: the sum of the taken transactions' gas limits within
// the block gas limit, that of the non-payments (is_payment v1, v2 from
// T5, v3 from T15) within the general gas limit, and the block under
// PR_CAP bytes. Before that, the checks tempo's pool makes from state, read
// at the parent, so such an entry is never executed:
//   nonce lanes: the account nonce (any tx but a 0x76 one with a nonce
//     key) or a 2D nonce (0x76 with a nonce key: NonceManager
//     nonces[sender][key]). An entry is taken at its lane's nonce plus the
//     lane's entries taken before it; one below the lane's nonce in the
//     parent state is skipped (used), and dropped only when the parent is
//     the finalized tip (an unfinalized ancestor that used it may still be
//     nullified, and then it is needed again), one ahead is parked on its lane,
//     sorted by nonce, and taken right after the entry before it (so
//     entries that arrive in any order go in in nonce order, in one pass);
//   expiring nonces (0x76, nonce key 2^256-1, from T1): valid_before set,
//     after the block's timestamp and at most 30 s (300 s from T11) ahead
//     (else held), nonce 0 before T12, and the replay hash not seen in
//     NonceManager (else skipped, dropped as above); any 0x76 tx: held before valid_after,
//     dropped from valid_before;
//   the fee: the fee payer's balance in the fee token covers max_fee =
//     ceil(gas_limit * max_fee_per_gas / 1e12) (handler.tl hd_fee_check),
//     the token resolved as hd_resolve_token does where that needs no
//     calldata of the fee manager or the DEX: the 0x76 fee_token, else the
//     payer's stored token, else the TIP-20 its transfers name, else
//     pathUSD (from T13 pathUSD or OUSD, whichever covers). An entry that
//     fails is held. A sponsored 0x76 tx and calls to the fee manager or
//     the DEX are not checked here.
//
// Build (pr_build): the block is executed once over the parent's overlay
// (vt_rewind, then the unfinalized ancestors) in build mode (import.tl
// imp_build with imp_b_skip): a transaction that does not import is left
// out (struck in the mempool, mp_strike) and execution goes on, as tempo's
// builder skips one; from the first transaction that starts after the
// build deadline (vt_build_ms after node_propose began, 0 none) the rest
// wait for a later block. The block is sealed with the transactions that
// executed and the gas used, receipts root, logs bloom and state root of
// that execution, and goes through node_verify like a peer's. Should a
// block with skipped transactions not verify, or the execution fail, it is
// built again the old way (pr_build_retry: strike the bad tx and execute
// again without it, up to PR_TRIES times, then empty; vt_n_build_fallback).
// pr_ms is the last build's time in ms.

var vt_fee_recipient: u64;  // 20 bytes (zero by default)
var vt_extra: u64;          // extra data of the next proposal (set by the glue)
var vt_extra_n: u64;
var vt_build_ms: u64;       // build deadline in ms (0: none; set by the glue)
var vt_build_maxtx: u64;    // seal after this many executed txs (0: no cap; drivers)
var vt_self_check: u64;     // 1: verify each own block as a peer's (drivers)
var pr_buf: u64;
var pr_p: u64;
var pr_stk: [u64; 16];
var pr_sp: u64;
var pr_ready: u64;
var pr_zero: u64;           // 256 zero bytes
var pr_rh: u64;             // 32: sha256("")
var pr_eroot: u64;          // 32: keccak(0x80)
var pr_eomm: u64;           // 32: keccak(0xc0)
var vt_n_propose: u64;
var vt_n_propose_fail: u64;
var vt_propose_code: u64;
const PR_CAP = 4194304;            // block bytes (reth's MAX_RLP_BLOCK_SIZE is larger)
const PR_MAXTX = 4096;
const PR_TRIES = 24;
const PR_FUEL = 26;
var pr_sel: [u64; PR_MAXTX];       // the block's mempool slots, in order
var pr_sel2: [u64; PR_MAXTX];      // the last build's, to compare
const PR_ROUNDS = 3;               // builds again after struck txs
var pr_nsel: u64;
var pr_g: [u64; MP_N];             // per mempool slot: gas limit,
var pr_pay: [u64; MP_N];           // is_payment and the fork it was
var pr_hf: [u64; MP_N];            // classified under (+ 1)
var pr_txroot: u64;                // 32
var pr_sr: u64;                    // 32: built state root
var pr_rr: u64;                    // 32: built receipts root
var pr_bl: u64;                    // 256: built logs bloom
var pr_gas: u64;
var pr_t0: u64;                    // node_propose's start (imp_now_ms)
var pr_ms: u64;                    // the last build's time (ms)
var pr_skipped: u64;               // txs the last execution struck
var vt_n_prop_tx: u64;             // transactions in blocks built
var vt_n_prop_txblk: u64;          // blocks built with transactions
var vt_n_build_retry: u64;         // executions repeated without a struck tx
var vt_n_build_empty: u64;         // builds that fell back to an empty block
var vt_n_build_gas: u64;           // entries left out for gas (per build)
var vt_n_build_stale: u64;         // dropped: nonce below its lane's
var vt_n_build_gap: u64;           // entries parked for a nonce ahead (once each)
var vt_n_build_skip: u64;          // left out by the execution (struck)
var vt_n_build_cut: u64;           // left for a later block by the deadline
var vt_n_build_fee: u64;           // held: the fee token balance (once each)
var vt_n_build_time: u64;          // held: valid_after / expiring window (once each)
var vt_n_build_expired: u64;       // dropped: valid_before passed, expiring replay
var vt_n_build_fallback: u64;      // builds done again by re-execution
var vt_build_ms_max: u64;          // the slowest build (ms)
// Per mempool slot (pr_classify): its sender (pr_hs 1: recovered), its
// nonce lane (pr_nchk PR_N_*, pr_non the nonce, pr_nkey a 2D key), the 0x76
// validity window, an expiring nonce's replay hash and the fee check
// (pr_fk PR_F_*, pr_ftok, pr_maxw); pr_mark: pr_bid when taken.
const PR_N_NONE = 0;
const PR_N_ACCT = 1;
const PR_N_2D = 2;
const PR_N_EXP = 3;
const PR_F_NONE = 0;               // not checked
const PR_F_FIXED = 1;              // the token in pr_ftok
const PR_F_INFER = 2;              // the stored token, else pr_ftok, else the fallback
const PR_F_FALL = 3;               // the stored token, else the fallback
var pr_from: u64;                  // MP_N * 32
var pr_hs: [u64; MP_N];
var pr_nchk: [u64; MP_N];
var pr_non: [u64; MP_N];
var pr_nkey: u64;                  // MP_N * 32
var pr_va: [u64; MP_N];
var pr_vb: [u64; MP_N];
var pr_xh: u64;                    // MP_N * 32
var pr_fk: [u64; MP_N];
var pr_ftok: u64;                  // MP_N * 32
var pr_maxw: u64;                  // MP_N * 32: a word
var pr_mark: [u64; MP_N];
var pr_gapc: [u64; MP_N];          // 1: counted in vt_n_build_gap
var pr_feec: [u64; MP_N];          // 1: counted in vt_n_build_fee
var pr_timec: [u64; MP_N];         // 1: counted in vt_n_build_time
var pr_nxt: [u64; MP_N];           // the next entry parked on its lane
var pr_bid: u64;                   // selections made
var pr_out: [u64; MP_N];           // pr_pid when struck while building it
var pr_pid: u64;                   // proposals built
// The nonce lanes of one selection (open addressing; pr_hg == pr_bid: in
// use): the slot of an entry of theirs, the kind, the nonce in the parent
// state (MP_NONE: not readable), the next nonce the block takes and the
// entries parked ahead (MP_NONE: none).
const PR_HN = 8192;
var pr_hk: [u64; PR_HN];
var pr_hkd: [u64; PR_HN];
var pr_hst: [u64; PR_HN];
var pr_hv: [u64; PR_HN];
var pr_hg: [u64; PR_HN];
var pr_hpk: [u64; PR_HN];
var pr_acct: u64;                  // 64 scratch (state_account)
var pr_xbuf: u64;                  // MP_MAXTX + 64 scratch
var pr_k: u64;                     // 32 scratch
var pr_v: u64;                     // 32 scratch
var pr_tok: u64;                   // 32 scratch
var pr_w: u64;                     // word scratch
var pr_bw: u64;                    // word scratch
// One selection's limits and sums.
var pr_now: u64;                   // the block's timestamp (s)
var pr_nanc: u64;                  // unfinalized ancestors under the parent (0: the tip)
var pr_shf: u64;                   // its fork
var pr_glim: u64;
var pr_gen: u64;
var pr_budget: u64;
var pr_sum: u64;
var pr_npsum: u64;
var pr_bytes: u64;
// vt_propose_code when no block was built (import codes otherwise):
// the parent is not held, held but its chain to the tip is incomplete
// (pending), invalid, or an ancestor is missing.
const PR_NOPARENT = 201;
const PR_UNVERIFIED = 202;
const PR_INVALID = 203;
const PR_NOPATH = 204;

var pr_rhx: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn pr_init() -> u64 {
    if pr_ready == 1 {
        return 0;
    }
    pr_buf = arena_alloc(PR_CAP);
    pr_zero = arena_alloc(256);
    pr_rh = arena_alloc(32);
    pr_eroot = arena_alloc(32);
    pr_eomm = arena_alloc(32);
    pr_txroot = arena_alloc(32);
    pr_sr = arena_alloc(32);
    pr_rr = arena_alloc(32);
    pr_bl = arena_alloc(256);
    pr_from = arena_alloc(MP_N * 32);
    pr_acct = arena_alloc(64);
    pr_nkey = arena_alloc(MP_N * 32);
    pr_xh = arena_alloc(MP_N * 32);
    pr_ftok = arena_alloc(MP_N * 32);
    pr_maxw = arena_alloc(MP_N * 32);
    pr_xbuf = arena_alloc(MP_MAXTX + 64);
    pr_k = arena_alloc(32);
    pr_v = arena_alloc(32);
    pr_tok = arena_alloc(32);
    pr_w = arena_alloc(64);
    pr_bw = arena_alloc(64);
    hd_aa_init();
    mp_init();
    if vt_fee_recipient == 0 {
        vt_fee_recipient = arena_alloc(32);
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(pr_rh + i, hex_val(pr_rhx[2 * i]) * 16 + hex_val(pr_rhx[2 * i + 1]));
        i = i + 1;
    }
    store8(pr_zero, 0x80);
    keccak256(pr_zero, 1, pr_eroot);
    store8(pr_zero, 0xc0);
    keccak256(pr_zero, 1, pr_eomm);
    store8(pr_zero, 0);
    pr_ready = 1;
    return 0;
}

fn pr_b(x: u64) -> u64 {
    store8(pr_buf + pr_p, x);
    pr_p = pr_p + 1;
    return 0;
}

// RLP length header with base 0x80 (string) or 0xc0 (list).
fn pr_hdr(base: u64, n: u64) -> u64 {
    if n < 56 {
        return pr_b(base + n);
    }
    let k = 0;
    let t = n;
    while t > 0 fuel 8 {
        k = k + 1;
        t = t >> 8;
    }
    pr_b(base + 55 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        pr_b((n >> (8 * k)) & 255);
    }
    return 0;
}

fn pr_str(p: u64, n: u64) -> u64 {
    if n == 1 && load8(p) < 0x80 {
        return pr_b(load8(p));
    }
    pr_hdr(0x80, n);
    let i = 0;
    while i < n fuel PR_CAP {
        pr_b(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn pr_u64(v: u64) -> u64 {
    if v == 0 {
        return pr_b(0x80);
    }
    if v < 0x80 {
        return pr_b(v);
    }
    let k = 0;
    let t = v;
    while t > 0 fuel 8 {
        k = k + 1;
        t = t >> 8;
    }
    pr_b(0x80 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        pr_b((v >> (8 * k)) & 255);
    }
    return 0;
}

fn pr_open() -> u64 {
    pr_stk[pr_sp] = pr_p;
    pr_sp = pr_sp + 1;
    pr_p = pr_p + 9;
    return 0;
}

fn pr_close() -> u64 {
    pr_sp = pr_sp - 1;
    let s = pr_stk[pr_sp];
    let pay = pr_p - s - 9;
    pr_p = s;
    pr_hdr(0xc0, pay);
    let h = pr_p - s;
    let i = 0;
    while i < pay fuel PR_CAP {
        store8(pr_buf + s + h + i, load8(pr_buf + s + 9 + i));
        i = i + 1;
    }
    pr_p = s + h + pay;
    return 0;
}

// The block on the current parent record, its transactions the mempool
// slots in pr_sel, with the given state root, transactions root, receipts
// root, logs bloom and gas used.
fn pr_block(ts_ms: u64, view: u64, sr32: u64, txr32: u64, rr32: u64, bloom: u64, gas: u64) -> u64 {
    let ts = ts_ms / 1000;
    let gl = imp_p_gas_limit;
    let f = imp_hf_at(ts);
    let shared = gl / 10;
    if f >= HF_T4 {
        shared = 0;
    }
    let general = T1_GENERAL_GAS;
    if f < HF_T1 {
        general = (gl - shared) / 2;
    }
    pr_p = 0;
    pr_sp = 0;
    pr_open();                      // block
    pr_open();                      // TempoHeader
    pr_u64(general);
    pr_u64(shared);
    pr_u64(ts_ms % 1000);
    pr_open();                      // inner
    pr_str(imp_p_hash, 32);
    pr_str(pr_eomm, 32);
    pr_str(vt_fee_recipient, 20);
    pr_str(sr32, 32);
    pr_str(txr32, 32);              // transactions root
    pr_str(rr32, 32);               // receipts root
    pr_str(bloom, 256);             // logs bloom
    pr_u64(0);                      // difficulty
    pr_u64(imp_p_number + 1);
    pr_u64(gl);
    pr_u64(gas);                    // gas used
    pr_u64(ts);
    if vt_extra_n > 0 {
        pr_str(vt_extra, vt_extra_n);   // extra data
    } else {
        pr_str(pr_zero, 0);
    }
    pr_str(pr_zero, 32);            // mix hash
    pr_str(pr_zero, 8);             // nonce
    pr_u64(imp_next_base_fee(ts));
    pr_str(pr_eroot, 32);           // withdrawals root
    pr_u64(0);                      // blob gas used
    pr_u64(0);                      // excess blob gas
    pr_str(pr_zero, 32);            // parent beacon block root
    pr_str(pr_rh, 32);              // requests hash
    pr_close();
    pr_open();                      // consensus context
    pr_u64(vt_ctx_epoch);
    pr_u64(view);
    pr_u64(vt_ctx_pview);
    pr_str(vt_ctx_leader, 32);
    pr_close();
    pr_close();
    pr_open();                      // transactions: a legacy tx as its RLP
    let i = 0;                      // list, a typed one as a string
    while i < pr_nsel fuel PR_MAXTX {
        let s = pr_sel[i];
        let raw = mp_raw[s];
        let n = mp_len[s];
        if load8(raw) >= 0xc0 {
            let k = 0;
            while k < n fuel MP_MAXTX {
                pr_b(load8(raw + k));
                k = k + 1;
            }
        } else {
            pr_str(raw, n);
        }
        i = i + 1;
    }
    pr_close();
    pr_open();                      // ommers
    pr_close();
    pr_open();                      // withdrawals
    pr_close();
    pr_close();
    return pr_p;
}

// The gas limit field of a decoded transaction (handler.tl hd_gas_limit).
fn pr_tx_gas(t: u64) -> u64 {
    let ty = po[t];
    let c = pv[t];
    if ty == TX_LEGACY {
        return pv[fld(c, 2)];
    }
    if ty == TX_2930 || ty == TX_TEMPO {
        return pv[fld(c, 3)];
    }
    return pv[fld(c, 4)];
}
// 1 when the field (a nonce key) is 32 bytes of 0xff.
fn pr_is_max(f: u64) -> u64 {
    if pl[f] != 32 {
        return 0;
    }
    let p = po[f];
    let i = 0;
    while i < 32 fuel 32 {
        if load8(p + i) != 0xff {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The fee check of entry s (decoded tx t, its sender recovered) under hf:
// max fee into pr_maxw, how its token resolves into pr_fk / pr_ftok.
fn pr_fee_class(t: u64, s: u64, hf: u64) -> u64 {
    pr_fk[s] = PR_F_NONE;
    let ty = po[t];
    let c = pv[t];
    let pf = 3;
    if ty == TX_LEGACY {
        pf = 1;
    } else if ty == TX_2930 || ty == TX_TEMPO {
        pf = 2;
    }
    na_span(pr_w, fld(c, pf));
    hd_spend(pr_maxw + s * 32, pr_g[s], pr_w);
    let tk = pr_ftok + s * 32;
    if ty == TX_TEMPO {
        let ft = fld(c, T_FEE_TOKEN);
        if pp[ft] != 0 {
            if pl[ft] != 20 {
                return 0;
            }
            mem_copy(tk, po[ft], 20);
            pr_fk[s] = PR_F_FIXED;
            return 0;
        }
        if pp[fld(c, T_FEE_PAYER)] != 0 {
            return 0;                // sponsored: another payer
        }
    }
    hd_calls_of(t);
    if hd_ncalls == 0 {
        return 0;
    }
    // a call to the fee manager or the DEX can name the token
    let j = 0;
    while j < hd_ncalls fuel 1024 {
        let to = hd_cto[j];
        if to != 0 && (hd_eq(to, hd_a_fm, 20) || hd_eq(to, hd_a_dex, 20)) {
            return 0;
        }
        j = j + 1;
    }
    // TIP-20 transfers to one token name it
    let to0 = hd_cto[0];
    let can = 1;
    if to0 == 0 || hd_is_tip20(to0) == 0 {
        can = 0;
    }
    j = 0;
    while can == 1 && j < hd_ncalls fuel 1024 {
        let sl = hd_sel(j);
        if hd_cto[j] == 0 || hd_eq(hd_cto[j], to0, 20) == 0 {
            can = 0;
        } else if sl != 0xa9059cbb && sl != 0x95777d59 {
            if hf >= TEMPO_T7 || sl != 0x940a4e45 {
                can = 0;
            }
        }
        j = j + 1;
    }
    if can == 1 {
        mem_copy(tk, to0, 20);
        pr_fk[s] = PR_F_INFER;
        return 0;
    }
    pr_fk[s] = PR_F_FALL;
    return 0;
}

// Decodes mempool entry s alone (a block holding only it) and classifies
// it under fork hf: 1 usable, 0 refused (and dropped).
fn pr_classify(s: u64, ts: u64, view: u64, hf: u64) -> u64 {
    if mp_st[s] == MP_OK && pr_hf[s] == hf + 1 {
        return 1;
    }
    // (pr_select is filling pr_sel: keep its first entry and count)
    let keep = pr_sel[0];
    let keepn = pr_nsel;
    pr_sel[0] = s;
    pr_nsel = 1;
    let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
    pr_nsel = keepn;
    pr_sel[0] = keep;
    if vt_decode(pr_buf, len) != 0 {
        mp_reject(s);
        return 0;
    }
    let txs = fld(0, B_TXS);
    if pl[txs] != 1 {
        mp_reject(s);
        return 0;
    }
    let t = pv[txs];
    // canonical: the mempool hash is the hash of the block's encoding
    enc_init();
    enc_tx_2718(t);
    if wp != mp_len[s] || mem_eq(wb, mp_raw[s], wp) == 0 || imp_is_system(t) == 1 {
        mp_reject(s);
        return 0;
    }
    let ty = po[t];
    let c = pv[t];
    if ty == TX_TEMPO {
        let nk = fld(c, T_NONCE_KEY);
        if pl[nk] == 32 && load8(po[nk]) == SUBBLOCK_NONCE_PREFIX {
            mp_reject(s);
            return 0;
        }
    }
    pr_g[s] = pr_tx_gas(t);
    pr_pay[s] = imp_is_payment(t, hf);
    pr_hf[s] = hf + 1;
    pr_hs[s] = 0;
    pr_nchk[s] = PR_N_NONE;
    pr_fk[s] = PR_F_NONE;
    pr_va[s] = 0;
    pr_vb[s] = 0;
    pr_gapc[s] = 0;
    pr_feec[s] = 0;
    pr_timec[s] = 0;
    if ty == TX_TEMPO {
        let fb = fld(c, 8);
        let fa = fld(c, 9);
        if pl[fb] <= 8 {
            pr_vb[s] = pv[fb];
        }
        if pl[fa] <= 8 {
            pr_va[s] = pv[fa];
        }
    }
    let rs = recover_sender(t, pr_from + s * 32);
    if rs != IF_OK && rs != IF_UNAVAILABLE {
        mp_reject(s);                // no valid signature: never imports
        return 0;
    }
    if rs == IF_OK {
        pr_hs[s] = 1;
        let nf = 1;
        if ty == TX_LEGACY {
            nf = 0;
        } else if ty == TX_TEMPO {
            nf = 7;
        }
        let f = fld(c, nf);
        if pl[f] <= 8 {
            pr_non[s] = pv[f];
            pr_nchk[s] = PR_N_ACCT;
            if ty == TX_TEMPO {
                let nk = fld(c, T_NONCE_KEY);
                if pl[nk] > 32 {
                    pr_nchk[s] = PR_N_NONE;
                } else if pl[nk] != 0 && pr_is_max(nk) == 1 && hf >= TEMPO_T1 {
                    // the replay hash (handler.tl hd_aa): from T1B
                    // keccak(signing encoding || sender), before the tx hash
                    pr_nchk[s] = PR_N_EXP;
                    let o = pr_xh + s * 32;
                    if hf >= TEMPO_T1B {
                        if tx_sighash(t, o) != 0 || wp + 20 > MP_MAXTX + 64 {
                            pr_nchk[s] = PR_N_NONE;
                        } else {
                            mem_copy(pr_xbuf, wb, wp);
                            mem_copy(pr_xbuf + wp, pr_from + s * 32, 20);
                            keccak256(pr_xbuf, wp + 20, o);
                        }
                    } else {
                        mem_copy(o, mp_h + s * 32, 32);
                    }
                } else if pl[nk] != 0 {
                    pr_nchk[s] = PR_N_2D;
                    let kp = pr_nkey + s * 32;
                    hd_zero(kp, 32);
                    mem_copy(kp + 32 - pl[nk], po[nk], pl[nk]);
                }
            }
        }
        pr_fee_class(t, s, hf);
    }
    mp_st[s] = MP_OK;
    return 1;
}

// The selection's nonce lane of entry s (made on first sight, with the
// nonce read from the state at the parent).
fn pr_lane(s: u64) -> u64 {
    let a = pr_from + s * 32;
    let kd = pr_nchk[s];
    let kp = pr_nkey + s * 32;
    let x = load64(a) ^ load64(a + 8) ^ load8(a + 19) ^ kd;
    if kd == PR_N_2D {
        x = x ^ load64(kp) ^ load64(kp + 8) ^ load64(kp + 16) ^ load64(kp + 24);
    }
    let h = x % PR_HN;
    while pr_hg[h] == pr_bid fuel PR_HN {
        let o = pr_hk[h];
        if pr_hkd[h] == kd && mem_eq(pr_from + o * 32, a, 20) == 1 && (kd != PR_N_2D || mem_eq(pr_nkey + o * 32, kp, 32) == 1) {
            return h;
        }
        h = (h + 1) % PR_HN;
    }
    pr_hg[h] = pr_bid;
    pr_hk[h] = s;
    pr_hkd[h] = kd;
    pr_hpk[h] = MP_NONE;
    pr_hst[h] = MP_NONE;
    if kd == PR_N_ACCT {
        if state_account(a, pr_acct, pr_acct + 32) == IF_OK {
            pr_hst[h] = if_nonce;
        }
    } else {
        hd_nonce_slot(pr_k, a, kp);
        if state_sload(hd_a_nonce, pr_k, pr_v) == IF_OK && hd_iszero(pr_v, 24) == 1 {
            pr_hst[h] = hd_be64(pr_v);
        }
    }
    pr_hv[h] = pr_hst[h];
    return h;
}

// Parks entry s on lane h, in nonce order.
fn pr_park(h: u64, s: u64) -> u64 {
    if pr_hpk[h] == MP_NONE || pr_non[pr_hpk[h]] >= pr_non[s] {
        pr_nxt[s] = pr_hpk[h];
        pr_hpk[h] = s;
        return 0;
    }
    let p = pr_hpk[h];
    while pr_nxt[p] != MP_NONE && pr_non[pr_nxt[p]] < pr_non[s] fuel MP_N {
        p = pr_nxt[p];
    }
    pr_nxt[s] = pr_nxt[p];
    pr_nxt[p] = s;
    return 0;
}

// 1 when holder20's balance of TIP-20 tok20 at the parent covers word w.
fn pr_covers(tok20: u64, holder20: u64, w: u64) -> u64 {
    if hd_is_tip20(tok20) == 0 {
        return 1;                    // not a TIP-20: execution decides
    }
    hd_map(pr_k, holder20, 20, HD_T20_BALANCES);
    if state_sload(tok20, pr_k, pr_v) != IF_OK {
        return 1;
    }
    w_from_be(pr_bw, pr_v, 0, 32);
    return w_lt(pr_bw, w) == 0;
}

// 1 when TIP-20 tok20's currency at the parent is "USD" (hd_usd_peek).
fn pr_usd(tok20: u64) -> u64 {
    hd_zero(pr_k, 32);
    store8(pr_k + 31, HD_T20_CURRENCY);
    if state_sload(tok20, pr_k, pr_v) != IF_OK {
        return 0;
    }
    if load8(pr_v) != 0x55 || load8(pr_v + 1) != 0x53 || load8(pr_v + 2) != 0x44 || load8(pr_v + 31) != 6 {
        return 0;
    }
    return hd_iszero(pr_v + 3, 28);
}

// 1 when entry s's fee payer can pay its max fee (pr_fee_class), as far as
// the parent state tells.
fn pr_fee_ok(s: u64) -> u64 {
    let k = pr_fk[s];
    if k == PR_F_NONE {
        return 1;
    }
    let payer = pr_from + s * 32;
    let w = pr_maxw + s * 32;
    if k == PR_F_FIXED {
        return pr_covers(pr_ftok + s * 32, payer, w);
    }
    hd_map(pr_k, payer, 20, HD_FM_USER);
    if state_sload(hd_a_fm, pr_k, pr_v) != IF_OK {
        return 1;
    }
    if hd_iszero(pr_v, 32) == 0 {
        mem_copy(pr_tok, pr_v + 12, 20);
        return pr_covers(pr_tok, payer, w);
    }
    if k == PR_F_INFER && pr_usd(pr_ftok + s * 32) == 1 {
        return pr_covers(pr_ftok + s * 32, payer, w);
    }
    if pr_shf < TEMPO_T13 || w_is_zero(w) {
        return pr_covers(hd_a_path, payer, w);
    }
    if pr_covers(hd_a_path, payer, w) == 1 {
        return 1;
    }
    return pr_covers(hd_a_ousd, payer, w);
}

// 1 when expiring entry s's replay hash is marked seen at the parent
// (NonceManager expiring_nonce_seen[hash] after the block's timestamp).
fn pr_seen(s: u64) -> u64 {
    hd_map(pr_k, pr_xh + s * 32, 32, HD_SEEN);
    if state_sload(hd_a_nonce, pr_k, pr_v) != IF_OK {
        return 0;
    }
    let v = hd_be64(pr_v);
    return v != 0 && v > pr_now;
}

// Takes entry s (at its lane's nonce) into the block if it passes its
// time, expiring nonce and fee checks and fits: 1 taken.
fn pr_try(s: u64) -> u64 {
    let now = pr_now;
    if pr_vb[s] != 0 && now >= pr_vb[s] {
        vt_n_build_expired = vt_n_build_expired + 1;
        mp_drop(s);
        return 0;
    }
    let wait = 0;
    if pr_va[s] != 0 && now < pr_va[s] {
        wait = 1;
    }
    if pr_nchk[s] == PR_N_EXP {
        if pr_vb[s] == 0 || (pr_shf < TEMPO_T12 && pr_non[s] != 0) {
            vt_n_build_expired = vt_n_build_expired + 1;
            mp_drop(s);
            return 0;
        }
        if pr_seen(s) == 1 {
            // replayed: for good when the parent is the finalized tip,
            // else it may be an unfinalized ancestor's (as for nonces)
            vt_n_build_expired = vt_n_build_expired + 1;
            if pr_nanc == 0 {
                mp_drop(s);
            }
            return 0;
        }
        let maxs = 30;
        if pr_shf >= TEMPO_T11 {
            maxs = 300;
        }
        if pr_vb[s] > now + maxs {
            wait = 1;
        }
    }
    if wait == 1 {
        if pr_timec[s] == 0 {
            pr_timec[s] = 1;
            vt_n_build_time = vt_n_build_time + 1;
        }
        return 0;
    }
    if pr_fee_ok(s) == 0 {
        if pr_feec[s] == 0 {
            pr_feec[s] = 1;
            vt_n_build_fee = vt_n_build_fee + 1;
        }
        return 0;
    }
    let g = pr_g[s];
    if g > pr_glim || pr_sum + g > pr_glim || (pr_pay[s] == 0 && pr_npsum + g > pr_gen) || pr_bytes + mp_len[s] + 8 > pr_budget {
        vt_n_build_gas = vt_n_build_gas + 1;
        return 0;
    }
    pr_sum = pr_sum + g;
    if pr_pay[s] == 0 {
        pr_npsum = pr_npsum + g;
    }
    pr_bytes = pr_bytes + mp_len[s] + 8;
    pr_sel[pr_nsel] = s;
    pr_nsel = pr_nsel + 1;
    pr_mark[s] = pr_bid;
    return 1;
}

// After lane h took its next nonce: the entries parked at the nonces that
// follow, in order.
fn pr_drain(h: u64) -> u64 {
    while pr_hpk[h] != MP_NONE && pr_nsel < PR_MAXTX fuel MP_N {
        let p = pr_hpk[h];
        if pr_non[p] > pr_hv[h] {
            return 0;
        }
        pr_hpk[h] = pr_nxt[p];
        if pr_non[p] == pr_hv[h] && mp_st[p] != MP_FREE && pr_mark[p] != pr_bid {
            if pr_try(p) == 0 {
                return 0;
            }
            pr_hv[h] = pr_hv[h] + 1;
        }
    }
    return 0;
}

// Picks the block's transactions from the mempool into pr_sel.
fn pr_select(ts_ms: u64, view: u64) -> u64 {
    pr_nsel = 0;
    if mp_live == 0 {
        return 0;
    }
    let hf = imp_hf_at(ts_ms / 1000);
    pr_now = ts_ms / 1000;
    pr_shf = hf;
    let gl = imp_p_gas_limit;
    let general = T1_GENERAL_GAS;
    if hf < HF_T1 {
        let shared = gl / 10;
        if hf >= HF_T4 {
            shared = 0;
        }
        general = (gl - shared) / 2;
    }
    pr_glim = gl;
    pr_gen = general;
    pr_budget = PR_CAP - 65536 - vt_extra_n;
    pr_sum = 0;
    pr_npsum = 0;
    pr_bytes = 0;
    pr_bid = pr_bid + 1;
    let q = mp_head;
    while q < mp_tail && pr_nsel < PR_MAXTX fuel MP_N {
        let s = mp_slot(q);
        q = q + 1;
        if mp_st[s] == MP_FREE || pr_mark[s] == pr_bid || pr_out[s] == pr_pid || pr_classify(s, ts_ms, view, hf) == 0 {
            continue;
        }
        let kd = pr_nchk[s];
        if kd != PR_N_ACCT && kd != PR_N_2D {
            pr_try(s);
            continue;
        }
        let h = pr_lane(s);
        if pr_hst[h] == MP_NONE {
            pr_try(s);
            continue;
        }
        if pr_non[s] < pr_hst[h] {
            // used: for good when the parent is the finalized tip; used
            // by an unfinalized ancestor, it stays (that block may be
            // nullified, and then the entry is needed again)
            vt_n_build_stale = vt_n_build_stale + 1;
            if pr_nanc == 0 {
                mp_drop(s);
            }
            continue;
        }
        if pr_non[s] > pr_hv[h] {
            if pr_gapc[s] == 0 {
                pr_gapc[s] = 1;
                vt_n_build_gap = vt_n_build_gap + 1;
            }
            pr_park(h, s);
            continue;
        }
        if pr_non[s] < pr_hv[h] {
            continue;                // its nonce is taken already
        }
        if pr_try(s) == 1 {
            pr_hv[h] = pr_hv[h] + 1;
            pr_drain(h);
        }
    }
    return pr_nsel;
}

// The state at the parent again: the tip, then the n ancestors in vt_chain
// (on the full state from the deepest one kept as an overlay: node/voter.tl
// vt_at).
fn pr_reapply(n: u64) -> u64 {
    return vt_at(n, 0, 0);
}

// The senders pr_classify recovered, as import.tl sender hints.
fn pr_hints() -> u64 {
    let k = 0;
    while k < pr_nsel fuel PR_MAXTX {
        let s = pr_sel[k];
        if pr_hs[s] == 1 {
            store8(imp_hint + k * 21, 0);
            mem_copy(imp_hint + k * 21 + 1, pr_from + s * 32, 20);
        } else {
            store8(imp_hint + k * 21, 1);
        }
        k = k + 1;
    }
    imp_hint_n = pr_nsel;
    return 0;
}

// The transactions root of pr_sel into pr_txroot: 0, else an import code.
fn pr_root(ts: u64, view: u64) -> u64 {
    if pr_nsel == 0 {
        mem_copy(pr_txroot, pr_eroot, 32);
        return 0;
    }
    let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
    let e = vt_decode(pr_buf, len);
    if e != 0 {
        return e;
    }
    if imp_list_root(fld(0, B_TXS), 1, pr_txroot) != IF_OK {
        return U_TRIE;
    }
    return 0;
}

// Executes the block of pr_sel once in build mode, leaving out each
// transaction that does not import and, after the deadline, the rest:
// 0 with pr_sel the transactions that executed and the roots in pr_*,
// else the import code.
fn pr_build(ts: u64, view: u64) -> u64 {
    pr_skipped = 0;
    let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
    let e = vt_decode(pr_buf, len);
    if e != 0 {
        return e;
    }
    pr_hints();
    imp_build = 1;
    imp_b_skip = 1;
    imp_b_deadline = 0;
    if vt_build_ms > 0 {
        imp_b_deadline = pr_t0 + vt_build_ms;
    }
    imp_b_maxtx = vt_build_maxtx;
    e = imp_execute(0);
    imp_build = 0;
    imp_b_skip = 0;
    imp_b_deadline = 0;
    imp_b_maxtx = 0;
    if e != 0 {
        return e;
    }
    mem_copy(pr_sr, imp_root, 32);
    mem_copy(pr_rr, imp_b_rroot, 32);
    mem_copy(pr_bl, imp_bloom, 256);
    pr_gas = imp_b_gas;
    if imp_n_skip > 0 {
        let j = 0;
        let k = 0;
        while k < pr_nsel fuel PR_MAXTX {
            let s = pr_sel[k];
            if load8(imp_skip + k) == 1 {
                if k < imp_b_cut {
                    mp_strike(s);
                    pr_out[s] = pr_pid;
                    pr_skipped = pr_skipped + 1;
                    vt_n_build_skip = vt_n_build_skip + 1;
                } else {
                    vt_n_build_cut = vt_n_build_cut + 1;
                }
            } else {
                pr_sel[j] = s;
                j = j + 1;
            }
            k = k + 1;
        }
        pr_nsel = j;
    }
    return pr_root(ts, view);
}

// The fallback: executes the block of pr_sel in build mode until it
// imports, leaving out each transaction that does not, each time executing
// again. 0 with the roots in pr_*, else the import code (the state rewound).
fn pr_build_retry(ts: u64, view: u64, n: u64) -> u64 {
    let tries = 0;
    while 1 fuel PR_FUEL {
        let e = pr_root(ts, view);
        if e == 0 {
            let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
            e = vt_decode(pr_buf, len);
        }
        if e == 0 {
            pr_hints();
            imp_build = 1;
            e = imp_execute(0);
            imp_build = 0;
        }
        if e == 0 {
            mem_copy(pr_sr, imp_root, 32);
            mem_copy(pr_rr, imp_b_rroot, 32);
            mem_copy(pr_bl, imp_bloom, 256);
            pr_gas = imp_b_gas;
            return 0;
        }
        if pr_nsel == 0 {
            vt_rewind();
            return e;
        }
        // strike it and select again without it (an entry at the same
        // nonce of the same sender, left out for it, is taken now)
        let again = 0;
        if imp_bad_tx < pr_nsel && tries < PR_TRIES {
            let s = pr_sel[imp_bad_tx];
            mp_strike(s);
            pr_out[s] = pr_pid;
            vt_n_build_retry = vt_n_build_retry + 1;
            again = 1;
        } else {
            pr_nsel = 0;
            vt_n_build_empty = vt_n_build_empty + 1;
        }
        tries = tries + 1;
        let ae = pr_reapply(n);
        if ae != 0 {
            return ae;
        }
        if again == 1 {
            pr_select(ts, view);
        }
    }
    vt_rewind();
    return U_CAP;
}

// Seals the block built (pr_sel, roots in pr_*): 1 valid (digest at out),
// else 0 with vt_propose_code set. An execution that struck no transaction
// executed exactly the sealed block on the parent, so its roots are the
// block's: with the header and body checks it is kept verified (and, on
// the full state, the open block becomes its overlay), and node_verify
// of it checks the consensus context only. Else it is verified as a
// peer's.
fn pr_seal(parent: u64, ts: u64, view: u64, out: u64) -> u64 {
    let len = pr_block(ts, view, pr_sr, pr_txroot, pr_rr, pr_bl, pr_gas);
    if pr_skipped == 0 && vt_self_check == 0 && vt_decode(pr_buf, len) == 0 {
        let hdr = fld(0, 0);
        let e = imp_header_alone(hdr);
        if e == 0 && imp_have_parent == 1 {
            e = imp_header_parent(hdr);
        }
        if e == 0 {
            e = imp_body(0);
        }
        if e == 0 {
            mem_copy(out, imp_hash, 32);
            node_block(out, pr_buf, len);
            let s = vt_find(out);
            if s != VT_NONE && mem_eq(vt_par + s * 32, parent, 32) == 1 {
                if vt_st[s] != VT_VALID && ovl_on() == 1 {
                    ovl_seal(out);
                }
                vt_st[s] = VT_VALID;
                vt_code[s] = 0;
                vt_n_self = vt_n_self + 1;
                vt_rewind();
                return 1;
            }
        }
    }
    vt_rewind();
    let de = vt_decode(pr_buf, len);
    if de != 0 {
        vt_propose_code = de;
        return 0;
    }
    mem_copy(out, imp_hash, 32);
    node_block(out, pr_buf, len);
    let save = vt_ctx_on;
    vt_ctx_on = 0;
    let v = node_verify(parent, out);
    vt_ctx_on = save;
    if v != 1 {
        vt_propose_code = vt_last_code;
        return 0;
    }
    return 1;
}

fn pr_fail(code: u64) -> u64 {
    vt_rewind();
    vt_propose_code = code;
    vt_n_propose_fail = vt_n_propose_fail + 1;
    pr_ms = imp_now_ms() - pr_t0;
    return 0;
}

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    vt_init();
    pr_init();
    pr_t0 = imp_now_ms();
    vt_n_propose = vt_n_propose + 1;
    // State and parent record at parent: the tip, or a verified candidate
    // with its unfinalized ancestors applied.
    let n = 0;
    if vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0 {
        let s = vt_find(parent);
        if s == VT_NONE {
            return pr_fail(PR_NOPARENT);
        }
        if vt_st[s] != VT_VALID {
            // a parent that arrived after its view (fetched, or a block
            // the voter never asked about): verify it and its ancestors
            let save = vt_ctx_on;
            vt_ctx_on = 0;
            let pv = node_verify(vt_par + s * 32, parent);
            vt_ctx_on = save;
            s = vt_find(parent);
            if pv != 1 || s == VT_NONE || vt_st[s] != VT_VALID {
                if pv == 0 {
                    return pr_fail(PR_INVALID);
                }
                return pr_fail(PR_UNVERIFIED);
            }
        }
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
            return pr_fail(PR_NOPATH);
        }
    }
    let ae = pr_reapply(n);
    if ae != 0 {
        return pr_fail(ae);
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = imp_p_ms + 1;
    }
    // The transactions (the ancestors just applied dropped the ones they
    // include), then execute to learn the roots, and seal them in.
    pr_pid = pr_pid + 1;
    pr_nanc = n;
    pr_select(ts, view);
    let e = pr_build(ts, view);
    // A struck tx may have held back another at its nonce (a replacement):
    // select again without it, and execute again only when that changes
    // the block.
    let rounds = 0;
    while e == 0 && pr_skipped > 0 && rounds < PR_ROUNDS fuel PR_ROUNDS {
        rounds = rounds + 1;
        let n2 = pr_nsel;
        let i = 0;
        while i < n2 fuel PR_MAXTX {
            pr_sel2[i] = pr_sel[i];
            i = i + 1;
        }
        ae = pr_reapply(n);
        if ae != 0 {
            return pr_fail(ae);
        }
        pr_select(ts, view);
        let same = pr_nsel == n2;
        i = 0;
        while same && i < n2 fuel PR_MAXTX {
            if pr_sel[i] != pr_sel2[i] {
                same = 0;
            }
            i = i + 1;
        }
        if same {
            break;
        }
        vt_n_build_retry = vt_n_build_retry + 1;
        e = pr_build(ts, view);
    }
    let v = 0;
    if e == 0 {
        v = pr_seal(parent, ts, view, out);
    }
    if e != 0 || (v != 1 && pr_skipped > 0) {
        // built again by re-execution
        vt_n_build_fallback = vt_n_build_fallback + 1;
        ae = pr_reapply(n);
        if ae != 0 {
            return pr_fail(ae);
        }
        pr_select(ts, view);
        e = pr_build_retry(ts, view, n);
        if e != 0 {
            return pr_fail(e);
        }
        v = pr_seal(parent, ts, view, out);
    }
    if v != 1 {
        return pr_fail(vt_propose_code);
    }
    vt_propose_code = 0;
    if pr_nsel > 0 {
        vt_n_prop_tx = vt_n_prop_tx + pr_nsel;
        vt_n_prop_txblk = vt_n_prop_txblk + 1;
    }
    pr_ms = imp_now_ms() - pr_t0;
    if pr_ms > vt_build_ms_max {
        vt_build_ms_max = pr_ms;
    }
    return 1;
}
