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
//
// Transactions come from the mempool (node/mempool.tl), in arrival order.
// Each new entry is decoded once on its own (it must be one transaction
// whose EIP-2718 encoding is its bytes, neither a system nor a subblock
// tx). An entry is taken while the block's gas fits as tempo's builder
// checks it: the sum of the taken transactions' gas limits stays within
// the block gas limit, and that of the non-payments (is_payment v1, v2
// from T5, v3 from T15) within the general gas limit, so no transaction
// can spill into the incentive section; and the block stays under PR_CAP
// bytes. The block is then executed over the parent's overlay (vt_rewind,
// then the unfinalized ancestors) in build mode (import.tl imp_build): a
// transaction that does not import (bad signature, nonce, fee, a tx the
// node cannot execute) is struck (mp_strike) and left out, and the block
// is executed again without it, up to PR_TRIES times (then the block is
// built empty). As tempo's pool offers only a sender's next nonce, an
// entry on the account nonce (any tx but a 0x76 one with a nonce key) is
// taken only at the nonce its sender's account has in the parent state
// plus the sender's entries taken before it: one below the account's is
// dropped (its nonce was used), one ahead waits for a later block, and a
// selection takes up to PR_PASSES passes so an entry that arrived before
// the one at its sender's nonce is taken after it; a struck entry is left
// out of the selection made again, so another entry at its nonce (a
// replacement) is taken. Each entry's sender is
// recovered once (pr_classify) and handed to the executions as import.tl
// sender hints, so a retry recovers no signature again. The transactions root, gas used, receipts root, logs bloom
// and state root of the last execution are sealed into the header, and the
// block goes through node_verify like a peer's.

var vt_fee_recipient: u64;  // 20 bytes (zero by default)
var vt_extra: u64;          // extra data of the next proposal (set by the glue)
var vt_extra_n: u64;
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
var pr_nsel: u64;
var pr_g: [u64; MP_N];             // per mempool slot: gas limit,
var pr_pay: [u64; MP_N];           // is_payment and the fork it was
var pr_hf: [u64; MP_N];            // classified under (+ 1)
var pr_txroot: u64;                // 32
var pr_sr: u64;                    // 32: built state root
var pr_rr: u64;                    // 32: built receipts root
var pr_bl: u64;                    // 256: built logs bloom
var pr_gas: u64;
var vt_n_prop_tx: u64;             // transactions in blocks built
var vt_n_prop_txblk: u64;          // blocks built with transactions
var vt_n_build_retry: u64;         // executions repeated without a struck tx
var vt_n_build_empty: u64;         // builds that fell back to an empty block
var vt_n_build_gas: u64;           // entries left out for gas (per build)
var vt_n_build_stale: u64;         // dropped: nonce below the sender's account
var vt_n_build_gap: u64;           // entries left for a later block: nonce ahead
// Per mempool slot (pr_classify): its sender (pr_hs 1: recovered) and, on
// the account nonce, its nonce (pr_nchk 1); pr_mark: pr_bid when taken.
var pr_from: u64;                  // MP_N * 32
var pr_hs: [u64; MP_N];
var pr_nchk: [u64; MP_N];
var pr_non: [u64; MP_N];
var pr_mark: [u64; MP_N];
var pr_gapc: [u64; MP_N];          // 1: counted in vt_n_build_gap
var pr_bid: u64;                   // selections made
var pr_out: [u64; MP_N];           // pr_pid when struck while building it
var pr_pid: u64;                   // proposals built
// The senders of one selection (open addressing; pr_hg == pr_bid: in use):
// the slot of an entry of theirs, the account nonce in the parent state
// (MP_NONE: not readable) and the next nonce the block takes.
const PR_HN = 8192;
const PR_PASSES = 8;
var pr_hk: [u64; PR_HN];
var pr_hst: [u64; PR_HN];
var pr_hv: [u64; PR_HN];
var pr_hg: [u64; PR_HN];
var pr_acct: u64;                  // 64 scratch (state_account)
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

// Decodes mempool entry s alone (a block holding only it) and classifies
// it under fork hf: 1 usable, 0 refused (and dropped).
fn pr_classify(s: u64, ts: u64, view: u64, hf: u64) -> u64 {
    if mp_st[s] == MP_OK && pr_hf[s] == hf + 1 {
        return 1;
    }
    // (pr_select is filling pr_sel: keep its first entry)
    let keep = pr_sel[0];
    pr_sel[0] = s;
    pr_nsel = 1;
    let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
    pr_nsel = 0;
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
    if po[t] == TX_TEMPO {
        let nk = fld(pv[t], T_NONCE_KEY);
        if pl[nk] == 32 && load8(po[nk]) == SUBBLOCK_NONCE_PREFIX {
            mp_reject(s);
            return 0;
        }
    }
    pr_g[s] = pr_tx_gas(t);
    pr_pay[s] = imp_is_payment(t, hf);
    pr_hf[s] = hf + 1;
    pr_hs[s] = 0;
    pr_nchk[s] = 0;
    pr_gapc[s] = 0;
    if recover_sender(t, pr_from + s * 32) == IF_OK {
        pr_hs[s] = 1;
        let nf = 1;
        let acct = 1;
        if po[t] == TX_LEGACY {
            nf = 0;
        } else if po[t] == TX_TEMPO {
            nf = 7;
            if pl[fld(pv[t], T_NONCE_KEY)] != 0 {
                acct = 0;
            }
        }
        let f = fld(pv[t], nf);
        if acct == 1 && pl[f] <= 8 {
            pr_nchk[s] = 1;
            pr_non[s] = pv[f];
        }
    }
    mp_st[s] = MP_OK;
    return 1;
}

// The selection's record of entry s's sender (made on first sight, with
// the account nonce read from the state at the parent).
fn pr_sender(s: u64) -> u64 {
    let a = pr_from + s * 32;
    let h = (load64(a) ^ load64(a + 8) ^ load8(a + 19)) % PR_HN;
    while pr_hg[h] == pr_bid fuel PR_HN {
        if mem_eq(pr_from + pr_hk[h] * 32, a, 20) == 1 {
            return h;
        }
        h = (h + 1) % PR_HN;
    }
    pr_hg[h] = pr_bid;
    pr_hk[h] = s;
    pr_hst[h] = MP_NONE;
    if state_account(a, pr_acct, pr_acct + 32) == IF_OK {
        pr_hst[h] = if_nonce;
    }
    pr_hv[h] = pr_hst[h];
    return h;
}

// Picks the block's transactions from the mempool into pr_sel.
fn pr_select(ts_ms: u64, view: u64) -> u64 {
    pr_nsel = 0;
    if mp_live == 0 {
        return 0;
    }
    let hf = imp_hf_at(ts_ms / 1000);
    let gl = imp_p_gas_limit;
    let general = T1_GENERAL_GAS;
    if hf < HF_T1 {
        let shared = gl / 10;
        if hf >= HF_T4 {
            shared = 0;
        }
        general = (gl - shared) / 2;
    }
    let budget = PR_CAP - 65536 - vt_extra_n;
    let sum = 0;
    let npsum = 0;
    let bytes = 0;
    let sel = 0;
    pr_bid = pr_bid + 1;
    let pass = 0;
    let more = 1;
    while more == 1 && pass < PR_PASSES fuel PR_PASSES {
        more = 0;
        let took = 0;
        let gap = 0;
        let q = mp_head;
        while q < mp_tail && sel < PR_MAXTX fuel MP_N {
            let s = mp_slot(q);
            q = q + 1;
            if mp_st[s] == MP_FREE || pr_mark[s] == pr_bid || pr_out[s] == pr_pid || pr_classify(s, ts_ms, view, hf) == 0 {
                continue;
            }
            let h = PR_HN;
            if pr_nchk[s] == 1 {
                h = pr_sender(s);
                if pr_hst[h] == MP_NONE {
                    h = PR_HN;
                } else if pr_non[s] < pr_hst[h] {
                    vt_n_build_stale = vt_n_build_stale + 1;
                    mp_drop(s);
                    continue;
                } else if pr_non[s] != pr_hv[h] {
                    if pr_non[s] > pr_hv[h] {
                        gap = gap + 1;
                        if pr_gapc[s] == 0 {
                            pr_gapc[s] = 1;
                            vt_n_build_gap = vt_n_build_gap + 1;
                        }
                    }
                    continue;
                }
            }
            let g = pr_g[s];
            if g > gl || sum + g > gl || (pr_pay[s] == 0 && npsum + g > general) || bytes + mp_len[s] + 8 > budget {
                if pass == 0 {
                    vt_n_build_gas = vt_n_build_gas + 1;
                }
                continue;
            }
            sum = sum + g;
            if pr_pay[s] == 0 {
                npsum = npsum + g;
            }
            bytes = bytes + mp_len[s] + 8;
            pr_sel[sel] = s;
            sel = sel + 1;
            pr_mark[s] = pr_bid;
            if h != PR_HN {
                pr_hv[h] = pr_hv[h] + 1;
            }
            took = took + 1;
        }
        // a taken entry may be the nonce an entry ahead waited for
        if gap > 0 && took > 0 && sel < PR_MAXTX {
            more = 1;
        }
        pass = pass + 1;
    }
    pr_nsel = sel;
    return sel;
}

// The state at the parent again: the tip, then the n ancestors in vt_chain.
fn pr_reapply(n: u64) -> u64 {
    vt_rewind();
    let i = 0;
    while i < n fuel VT_DEPTH {
        let ae = vt_apply(vt_chain[i], 0);
        if ae != 0 {
            vt_rewind();
            return ae;
        }
        i = i + 1;
    }
    return 0;
}

// Executes the block of pr_sel in build mode until it imports, leaving
// out each transaction that does not. 0 with the roots in pr_*, else the
// import code (the state rewound).
fn pr_build(ts: u64, view: u64, n: u64) -> u64 {
    let tries = 0;
    while 1 fuel PR_FUEL {
        let len = pr_block(ts, view, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
        let e = vt_decode(pr_buf, len);
        if e == 0 && pr_nsel > 0 {
            e = imp_list_root(fld(0, B_TXS), 1, pr_txroot);
            if e != IF_OK {
                e = U_TRIE;
            }
        }
        if e == 0 {
            if pr_nsel == 0 {
                mem_copy(pr_txroot, pr_eroot, 32);
            }
            // the senders pr_classify recovered (import.tl sender hints)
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

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    vt_init();
    pr_init();
    vt_n_propose = vt_n_propose + 1;
    // State and parent record at parent: the tip, or a verified candidate
    // with its unfinalized ancestors applied.
    let n = 0;
    if vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0 {
        let s = vt_find(parent);
        if s == VT_NONE {
            vt_propose_code = PR_NOPARENT;
            vt_n_propose_fail = vt_n_propose_fail + 1;
            return 0;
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
                vt_propose_code = PR_UNVERIFIED;
                if pv == 0 {
                    vt_propose_code = PR_INVALID;
                }
                vt_n_propose_fail = vt_n_propose_fail + 1;
                return 0;
            }
        }
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
            vt_propose_code = PR_NOPATH;
            vt_n_propose_fail = vt_n_propose_fail + 1;
            return 0;
        }
    }
    let ae = pr_reapply(n);
    if ae != 0 {
        vt_propose_code = ae;
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = imp_p_ms + 1;
    }
    // The transactions (the ancestors just applied dropped the ones they
    // include), then execute to learn the roots, and seal them in.
    pr_pid = pr_pid + 1;
    pr_select(ts, view);
    let e = pr_build(ts, view, n);
    vt_propose_code = e;
    if e != 0 {
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    let len = pr_block(ts, view, pr_sr, pr_txroot, pr_rr, pr_bl, pr_gas);
    let ntx = pr_nsel;
    vt_rewind();
    let de = vt_decode(pr_buf, len);
    if de != 0 {
        vt_propose_code = de;
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    mem_copy(out, imp_hash, 32);
    node_block(out, pr_buf, len);
    // Our own block goes through the same verification as a peer's.
    let save = vt_ctx_on;
    vt_ctx_on = 0;
    let v = node_verify(parent, out);
    vt_ctx_on = save;
    if v != 1 {
        vt_propose_code = vt_last_code;
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    if ntx > 0 {
        vt_n_prop_tx = vt_n_prop_tx + ntx;
        vt_n_prop_txblk = vt_n_prop_txblk + 1;
    }
    return 1;
}
