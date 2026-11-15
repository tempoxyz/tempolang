// The account keychain's checked tl-ledger program
// (examples/precompiles/account_keychain.tl) in the node: the module gen0
// generates from it (node/pc_lg_account_keychain.tl, prefix
// tlg_account_keychain) runs revokeKey, burnKeyAuthorizationWitness and
// updateSpendingLimit from T14 (the fork the program models: TIP-1137, so
// ensure_admin_caller accepts only the caller's own unretired root key as
// the transaction key), with its cells on the keychain's storage (pc_kc.tl's
// layout) and its externs on the node's own checks.
//
// Cells: the five key_* fields are one packed word (keys[account][key]);
// limit_remaining is the first SpendingLimitState word, limit_max the low
// 128 bits of the second; witnesses is one word. A get loads (and charges)
// a word once per op; later gets of any field of it are free, as the
// reference loads the row once. Puts are buffered: a put of a key field
// marks the row dirty only when it changes the loaded copy (from T14 the
// copy has is_admin cleared, as load_active_key's), and the embedder stores
// the dirty words after the module returns, in the reference's order. The
// checker proved every require precedes every write, so a failing op wrote
// nothing.
//
// Externs: transaction_key's read runs the reference's is_admin_key
// (kc_is_admin, metered as it is) when the key is nonzero, so its retired
// root check (np_retired_root) and, for any other key, its stored row load
// are charged where the reference charges them; retired_root[sender] then
// reads that verdict free. tx_origin is one tload. A node check that halts
// or reverts in a hook aborts the module: later gets read zero, puts do
// nothing, and the embedder returns the check's own result.

const LG_KC_NC = 6;         // cache entries (an op touches at most 4 words)
const LG_KC_ES = 152;       // entry: kind, loaded, dirty, k0, k1, value (BE), slot
const LG_KC_ROW = 0;        // kinds: the key row, limit word 0 and 1, a witness
const LG_KC_L0 = 5;
const LG_KC_L1 = 6;
const LG_KC_WIT = 11;

var lg_kc_b: u64;           // scratch: 4 words, then the cache
var lg_kc_a: u64;           // the op's argument words
var lg_kc_caller: u64;
var lg_kc_abort: u64;
var lg_kc_n: u64;
var lg_kc_tk: u64;          // the transaction key (32 bytes), loaded once
var lg_kc_tkd: u64;
var lg_kc_org: u64;         // tx.origin (32 bytes), loaded once
var lg_kc_orgd: u64;
var lg_kc_ret: u64;         // retired_root[caller] when the key is the caller
var lg_kc_hd: u64;          // 1: the fee path's unmetered reads and writes (handler.tl)
var lg_kc_now: u64;         // block_timestamp
var lg_kc_wa: u64;          // the op's next_end argument word, filled at the limit's load

fn lg_kc_ent(i: u64) -> u64 {
    return lg_kc_b + 128 + LG_KC_ES * i;
}

fn lg_kc_init(caller20: u64) -> u64 {
    kc_init();
    if lg_kc_b == 0 {
        lg_kc_b = arena_alloc(128 + LG_KC_ES * LG_KC_NC);
        lg_kc_a = arena_alloc(32 * 6);
        lg_kc_tk = arena_alloc(32);
        lg_kc_org = arena_alloc(32);
    }
    lg_kc_caller = caller20;
    lg_kc_abort = 0;
    lg_kc_n = 0;
    lg_kc_tkd = 0;
    lg_kc_orgd = 0;
    lg_kc_ret = 0;
    lg_kc_hd = 0;
    lg_kc_wa = 0;
    lg_kc_now = 0;
    if np_env != 0 {
        lg_kc_now = kc_now();
    }
    return 0;
}

// Argument word i = the 20-byte address at p.
fn lg_kc_arga(i: u64, p: u64) -> u64 {
    hd_zero(lg_kc_b, 12);
    hd_copy(lg_kc_b + 12, p, 20);
    w_from_be(lg_kc_a + 32 * i, lg_kc_b, 0, 32);
    return 0;
}

// The address in key word k, as 20 bytes at d.
fn lg_kc_addr(d: u64, k: u64) -> u64 {
    w_to_be(lg_kc_b + 96, 0, k);
    hd_copy(d, lg_kc_b + 108, 20);
    return d;
}

fn lg_kc_kind(s: u64) -> u64 {
    if s <= tlg_account_keychain_S_key_admin {
        return LG_KC_ROW;
    }
    if s == tlg_account_keychain_S_limit_remaining {
        return LG_KC_L0;
    }
    if s <= tlg_account_keychain_S_limit_period_end {
        return LG_KC_L1;
    }
    if s == tlg_account_keychain_S_witnesses {
        return LG_KC_WIT;
    }
    return 99;
}

// The entry of word (kind, k0, k1), with its slot.
fn lg_kc_find(kind: u64, k0: u64, k1: u64) -> u64 {
    let i = 0;
    while i < lg_kc_n fuel 8 {
        let e = lg_kc_ent(i);
        if load64(e) == kind && lr_cmp(e + 24, k0) == 1 && lr_cmp(e + 56, k1) == 1 {
            return e;
        }
        i = i + 1;
    }
    let e = lg_kc_ent(lg_kc_n);
    lg_kc_n = lg_kc_n + 1;
    store64(e, kind);
    store64(e + 8, 0);
    store64(e + 16, 0);
    lr_copy(e + 24, k0);
    lr_copy(e + 56, k1);
    hd_zero(e + 88, 32);
    let a = lg_kc_addr(lg_kc_b + 32, k0);
    if kind == LG_KC_ROW {
        let b = lg_kc_b + 64;
        w_to_be(b, 0, k1);
        kc_key_slot(a, b + 12, e + 120);
    } else if kind == LG_KC_WIT {
        let b = lg_kc_b + 64;
        w_to_be(b, 0, k1);
        kc_wit_slot(a, b, e + 120);
    } else {
        // spending_limits[limit_key][token] (+1 for the second word)
        let b = lg_kc_b + 64;
        w_to_be(b, 0, k0);
        let s0 = kc_w(22);
        hd_map(s0, b, 32, 1);
        hd_map2(e + 120, lg_kc_addr(lg_kc_b + 32, k1), 20, s0);
        if kind == LG_KC_L1 {
            kc_add(e + 120, e + 120, 1);
        }
    }
    return e;
}

// The entry of word (kind, k0, k1), loaded (and charged) once per op.
fn lg_kc_load(kind: u64, k0: u64, k1: u64) -> u64 {
    let e = lg_kc_find(kind, k0, k1);
    if load64(e + 8) == 0 {
        if lg_kc_hd == 1 {
            hd_sload(hd_a_kc, e + 120, e + 88);
        } else {
            let r = np_sload(np_a_kc, e + 120, e + 88);
            if r != NP_OK {
                lg_kc_abort = r;
                return e;
            }
        }
        if kind == LG_KC_ROW && gas_tempo >= TEMPO_T14 {
            store8(e + 88 + 20, 0);
        }
        store64(e + 8, 1);
    }
    return e;
}

// Key row field s of the packed word at v: byte 31 signature type, 23..30
// expiry, 22 enforce_limits, 21 is_revoked, 20 is_admin.
fn lg_kc_field(v: u64, s: u64) -> u64 {
    if s == tlg_account_keychain_S_key_sig_type {
        return load8(v + 31);
    }
    if s == tlg_account_keychain_S_key_expiry {
        return np_be(v + 23, 8);
    }
    if s == tlg_account_keychain_S_key_enforce {
        return load8(v + 22) != 0;
    }
    if s == tlg_account_keychain_S_key_revoked {
        return load8(v + 21) != 0;
    }
    return load8(v + 20) != 0;
}

// The transaction key, and the reference's is_admin_key on it.
fn lg_kc_txkey() -> u64 {
    if lg_kc_tkd == 1 {
        return 0;
    }
    lg_kc_tkd = 1;
    let k = lg_kc_b + 64;
    np_u64_32(k, 4);
    let r = np_tload(np_a_kc, k, lg_kc_tk);
    if r != NP_OK {
        lg_kc_abort = r;
        return 0;
    }
    if hd_iszero(lg_kc_tk, 32) == 0 {
        r = kc_is_admin(lg_kc_caller, lg_kc_tk + 12);
        if r != NP_OK {
            lg_kc_abort = r;
            return 0;
        }
        lg_kc_ret = np_flag == 0;
    }
    return 0;
}

// An extern's verdict, from the node's own check (metered as it is).
fn lg_kc_extern(d: u64, s: u64, k0: u64) -> u64 {
    if s == tlg_account_keychain_S_transaction_key {
        lg_kc_txkey();
        if lg_kc_abort != 0 {
            return lr_zero(d);
        }
        return w_from_be(d, lg_kc_tk, 0, 32);
    }
    if s == tlg_account_keychain_S_tx_origin {
        if lg_kc_orgd == 0 {
            lg_kc_orgd = 1;
            let k = lg_kc_b + 64;
            np_u64_32(k, 5);
            let r = np_tload(np_a_kc, k, lg_kc_org);
            if r != NP_OK {
                lg_kc_abort = r;
                return lr_zero(d);
            }
        }
        return w_from_be(d, lg_kc_org, 0, 32);
    }
    if s == tlg_account_keychain_S_block_timestamp {
        return lr_set(d, lg_kc_now, 0, 0, 0);
    }
    if s == tlg_account_keychain_S_retired_root && lg_kc_tkd == 1 {
        // read only after transaction_key == sender, which is the caller
        let a = lg_kc_addr(lg_kc_b + 32, k0);
        if hd_eq(a, lg_kc_caller, 20) && hd_eq(lg_kc_tk + 12, lg_kc_caller, 20) {
            return lr_set(d, lg_kc_ret, 0, 0, 0);
        }
    }
    lg_kc_abort = NP_OOG;           // no other extern is linked here
    return lr_zero(d);
}

// A limit field: the reference loads both words of the row (remaining,
// then max | period | period_end) before it looks at either, so the first
// read of either loads both, in that order. The second word's load also
// fills the op's next_end witness (lg_kc_wa) with compute_next_period_end
// (now): the module checks it lies in (now, now + period].
fn lg_kc_limit(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    let e0 = lg_kc_load(LG_KC_L0, k0, k1);
    if lg_kc_abort != 0 {
        return lr_zero(d);
    }
    let e1 = lg_kc_find(LG_KC_L1, k0, k1);
    if load64(e1 + 8) == 0 {
        lg_kc_load(LG_KC_L1, k0, k1);
        if lg_kc_abort != 0 {
            return lr_zero(d);
        }
        if lg_kc_wa != 0 {
            lr_set(lg_kc_wa, lg_kc_next_end(np_be(e1 + 88, 8), np_be(e1 + 96, 8)), 0, 0, 0);
        }
    }
    if s == tlg_account_keychain_S_limit_remaining {
        return w_from_be(d, e0 + 88, 0, 32);
    }
    if s == tlg_account_keychain_S_limit_max {
        lr_zero(d);
        return w_from_be(d, e1 + 88, 16, 16);
    }
    if s == tlg_account_keychain_S_limit_period {
        return lr_set(d, np_be(e1 + 96, 8), 0, 0, 0);
    }
    return lr_set(d, np_be(e1 + 88, 8), 0, 0, 0);
}

// compute_next_period_end(now) of a period ending at pend (saturating), the
// reference's rollover; 0 when there is no rollover to witness.
fn lg_kc_next_end(pend: u64, period: u64) -> u64 {
    let now = lg_kc_now;
    if period == 0 || now < pend {
        return 0;
    }
    let np = (now - pend) / period;
    if np < TP_MAX {
        np = np + 1;
    }
    let adv = TP_MAX;
    if np <= TP_MAX / period {
        adv = period * np;
    }
    if adv <= TP_MAX - pend {
        return pend + adv;
    }
    return TP_MAX;
}

@trusted("hook: the keychain storage word or extern a checked account_keychain.tl module reads, with its gas (gen0 module)") fn tlg_account_keychain_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if lg_kc_abort != 0 {
        return lr_zero(d);
    }
    let kind = lg_kc_kind(s);
    if kind == 99 {
        return lg_kc_extern(d, s, k0);
    }
    if kind == LG_KC_L0 || kind == LG_KC_L1 {
        return lg_kc_limit(d, s, k0, k1);
    }
    let e = lg_kc_load(kind, k0, k1);
    if lg_kc_abort != 0 {
        return lr_zero(d);
    }
    if kind == LG_KC_WIT {
        return lr_set(d, hd_iszero(e + 88, 32) == 0, 0, 0, 0);
    }
    return lr_set(d, lg_kc_field(e + 88, s), 0, 0, 0);
}

@trusted("hook: the keychain storage word a checked account_keychain.tl module writes, buffered for its embedder (gen0 module)") fn tlg_account_keychain_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if lg_kc_abort != 0 {
        return 0;
    }
    let kind = lg_kc_kind(s);
    let t = lg_kc_b;
    w_to_be(t, 0, v);
    if kind == LG_KC_ROW {
        let e = lg_kc_load(kind, k0, k1);
        if lg_kc_abort != 0 {
            return 0;
        }
        let p = e + 88;
        let off = 20 + tlg_account_keychain_S_key_admin - s;
        let n = 1;
        if s == tlg_account_keychain_S_key_sig_type {
            off = 31;
        } else if s == tlg_account_keychain_S_key_expiry {
            off = 23;
            n = 8;
        }
        if hd_iszero(t, 32 - n) == 0 {
            lg_kc_abort = NP_OOG;   // wider than its field: unreachable
            return 0;
        }
        if hd_eq(p + off, t + 32 - n, n) == 0 {
            hd_copy(p + off, t + 32 - n, n);
            store64(e + 16, 1);
        }
        return 0;
    }
    if kind == LG_KC_WIT || kind == LG_KC_L0 || s == tlg_account_keychain_S_limit_max {
        // limit_max: the low 128 bits of the second word, which the
        // embedder merges into the loaded word
        let e1 = lg_kc_find(kind, k0, k1);
        hd_copy(e1 + 88, t, 32);
        store64(e1 + 16, 1);
        return 0;
    }
    if s == tlg_account_keychain_S_limit_period_end {
        // the high 8 bytes of the loaded second word
        let e2 = lg_kc_find(kind, k0, k1);
        if load64(e2 + 8) == 0 || hd_iszero(t, 24) == 0 {
            lg_kc_abort = NP_OOG;   // read before it is written, and a u64: unreachable
            return 0;
        }
        hd_copy(e2 + 88, t + 24, 8);
        store64(e2 + 16, 1);
        return 0;
    }
    lg_kc_abort = NP_OOG;           // the linked ops write no other word
    return 0;
}

// The dirty entry of kind, or 0.
fn lg_kc_dirty(kind: u64) -> u64 {
    let i = 0;
    while i < lg_kc_n fuel 8 {
        let e = lg_kc_ent(i);
        if load64(e) == kind && load64(e + 16) == 1 {
            return e;
        }
        i = i + 1;
    }
    return 0;
}

// The module's result: its abort, its error's reference revert, or NP_OK.
fn lg_kc_result(e: u64) -> u64 {
    if lg_kc_abort != 0 {
        return lg_kc_abort;
    }
    if e == 0 {
        return NP_OK;
    }
    if e == tlg_account_keychain_E_UnauthorizedCaller {
        return np_rev(KC_E_UNAUTHORIZED);
    }
    if e == tlg_account_keychain_E_KeyNotFound {
        return np_rev(KC_E_NOT_FOUND);
    }
    if e == tlg_account_keychain_E_KeyAlreadyRevoked {
        return np_rev(KC_E_REVOKED);
    }
    if e == tlg_account_keychain_E_KeyExpired {
        return np_rev(KC_E_EXPIRED);
    }
    if e == tlg_account_keychain_E_KeyAuthorizationWitnessAlreadyBurned {
        return np_rev(KC_E_BURNED);
    }
    return NP_OOG;                  // no other error is reachable here
}

// revoke_key(msg_sender, keyId) from T14, without its event.
fn np_kc_revoke_lg(caller20: u64, key20: u64) -> u64 {
    lg_kc_init(caller20);
    lg_kc_arga(0, caller20);
    lg_kc_arga(1, key20);
    let r = lg_kc_result(tlg_account_keychain_revoke_key(lg_kc_a));
    if r != NP_OK {
        return r;
    }
    let e = lg_kc_dirty(LG_KC_ROW);
    if e == 0 {
        return NP_OOG;              // revoking a found key changes its row
    }
    return kc_put_group(e + 120, e + 88);
}

// burn_key_authorization_witness(msg_sender, witness) from T14, without its
// event.
fn np_kc_burn_lg(caller20: u64, wit32: u64) -> u64 {
    lg_kc_init(caller20);
    lg_kc_arga(0, caller20);
    w_from_be(lg_kc_a + 32, wit32, 0, 32);
    let r = lg_kc_result(tlg_account_keychain_burn_key_authorization_witness(lg_kc_a));
    if r != NP_OK {
        return r;
    }
    let e = lg_kc_dirty(LG_KC_WIT);
    if e == 0 {
        return NP_OOG;
    }
    return np_sstore(np_a_kc, e + 120, e + 88);
}

// update_spending_limit(msg_sender, keyId, token, newLimit) from T14 for a
// new limit within u128 (t3_spending_limit_cap's revert, which the
// reference reaches after loading the limit, stays hand-written), without
// its event: the row's store when enforce_limits changed, then the limit's
// two loads and stores, in the reference's order.
fn np_kc_update_limit_lg(caller20: u64, key20: u64, tok20: u64, lim32: u64) -> u64 {
    lg_kc_init(caller20);
    lg_kc_arga(0, caller20);
    lg_kc_arga(1, key20);
    kc_ak(caller20, key20, lg_kc_b + 32);
    w_from_be(lg_kc_a + 64, lg_kc_b + 32, 0, 32);
    lg_kc_arga(3, tok20);
    w_from_be(lg_kc_a + 128, lim32, 0, 32);
    let r = lg_kc_result(tlg_account_keychain_update_spending_limit(lg_kc_a));
    if r != NP_OK {
        return r;
    }
    let er = lg_kc_dirty(LG_KC_ROW);
    if er != 0 {
        r = kc_put_group(er + 120, er + 88);
        if r != NP_OK {
            return r;
        }
    }
    let e0 = lg_kc_dirty(LG_KC_L0);
    let e1 = lg_kc_dirty(LG_KC_L1);
    if e0 == 0 || e1 == 0 {
        return NP_OOG;
    }
    let l0 = kc_w(7);
    r = np_sload(np_a_kc, e0 + 120, l0);
    if r != NP_OK {
        return r;
    }
    let l1 = kc_w(9);
    r = np_sload(np_a_kc, e1 + 120, l1);
    if r != NP_OK {
        return r;
    }
    r = np_sstore(np_a_kc, e0 + 120, e0 + 88);
    if r != NP_OK {
        return r;
    }
    hd_copy(l1 + 16, e1 + 88 + 16, 16);
    return kc_put_group(e1 + 120, l1);
}

// ---- the TIP-20 spending-limit path from T14 ------------------------------
// authorize_transfer / authorize_approve (the precompiles' verify_and_update
// spending, np_kc_authorize and np_kc_approve, metered) and the fee path's
// spend and refund_spending_limit (handler.tl, unmetered) run the module's
// ops; the caller has checked the transaction key is set and the account is
// tx.origin, which the externs then read as given. The embedder stores what
// the reference stores, in its order, and emits AccessKeySpend. Routed while
// now < 2^62, where compute_next_period_end's witness always lies in
// (now, now + period].

// The loaded entry of kind, or 0.
fn lg_kc_loaded(kind: u64) -> u64 {
    let i = 0;
    while i < lg_kc_n fuel 8 {
        let e = lg_kc_ent(i);
        if load64(e) == kind && load64(e + 8) == 1 {
            return e;
        }
        i = i + 1;
    }
    return 0;
}

fn lg_kc_routed(now: u64) -> u64 {
    return gas_tempo >= TEMPO_T14 && now < 4611686018427387904;
}

// Arguments account, limit_key, token for (acct20, key20, tok20), with the
// transaction key and origin the caller found.
fn lg_kc_spend_args(acct20: u64, key20: u64, tok20: u64, hd: u64, now: u64) -> u64 {
    lg_kc_init(acct20);
    lg_kc_hd = hd;
    lg_kc_now = now;
    hd_zero(lg_kc_tk, 12);
    hd_copy(lg_kc_tk + 12, key20, 20);
    lg_kc_tkd = 1;
    hd_zero(lg_kc_org, 12);
    hd_copy(lg_kc_org + 12, acct20, 20);
    lg_kc_orgd = 1;
    lg_kc_arga(0, acct20);
    kc_ak(acct20, key20, lg_kc_b + 32);
    w_from_be(lg_kc_a + 32, lg_kc_b + 32, 0, 32);
    lg_kc_arga(2, tok20);
    return 0;
}

// The spend op (approve: authorize_approve with old and new words, else
// authorize_transfer of amt); 0, 1 = SpendingLimitExceeded, else the
// module's other error or abort (+ 2).
fn lg_kc_spend_op(approve: u64, amt: u64, old: u64) -> u64 {
    let e = 0;
    if approve == 1 {
        w_copy(lg_kc_a + 96, old);
        w_copy(lg_kc_a + 128, amt);
        lr_zero(lg_kc_a + 160);
        lg_kc_wa = lg_kc_a + 160;
        e = tlg_account_keychain_authorize_approve(lg_kc_a);
    } else {
        w_copy(lg_kc_a + 96, amt);
        lr_zero(lg_kc_a + 128);
        lg_kc_wa = lg_kc_a + 128;
        e = tlg_account_keychain_authorize_transfer(lg_kc_a);
    }
    lg_kc_wa = 0;
    if lg_kc_abort != 0 {
        return 2;
    }
    if e == tlg_account_keychain_E_SpendingLimitExceeded {
        return 1;
    }
    if e != 0 {
        return e + 2;
    }
    return 0;
}

// AccessKeySpend's data: amount, then the remaining limit as computed
// (before the T7 sentinel of a periodic limit's empty remainder).
fn lg_kc_ev_data(d: u64, amount: u64, e0: u64, e1: u64) -> u64 {
    w_to_be(d, 0, amount);
    hd_copy(d + 32, e0 + 88, 32);
    if hd_iszero(e1 + 96, 8) == 0 && hd_is_max32(e0 + 88) {
        hd_zero(d + 32, 32);
    }
    return 0;
}

// verify_and_update_spending through the module (np_kc_spend's I/O): the
// remaining word's store, then for a periodic limit the second word's
// (after the pre-T4 group load), then the event.
fn np_kc_spend_lg(acct20: u64, key20: u64, tok20: u64, amt: u64, old: u64, approve: u64) -> u64 {
    lg_kc_spend_args(acct20, key20, tok20, 0, kc_now());
    let v = lg_kc_spend_op(approve, amt, old);
    if v == 2 {
        return lg_kc_abort;
    }
    if v == 1 {
        return np_rev(0x8a9e71ea);           // SpendingLimitExceeded()
    }
    if v != 0 {
        return lg_kc_result(v - 2);
    }
    let e0 = lg_kc_loaded(LG_KC_L0);
    let e1 = lg_kc_loaded(LG_KC_L1);
    if e1 == 0 {
        return NP_OK;                        // no limit enforced
    }
    let r = np_sstore(np_a_kc, e0 + 120, e0 + 88);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(e1 + 96, 8) == 0 {
        r = np_group_load(np_a_kc, e1 + 120);
        if r != NP_OK {
            return r;
        }
        r = np_sstore(np_a_kc, e1 + 120, e1 + 88);
        if r != NP_OK {
            return r;
        }
    }
    let spent = kc_w(10);
    w_copy(spent, amt);
    if approve == 1 {
        w_sub(spent, amt, old);
    }
    lg_kc_ev_data(np_evd, spent, e0, e1);
    let tp = np_ev;
    hd_copy(tp, np_t_spend, 32);
    hd_zero(tp + 32, 96);
    hd_copy(tp + 44, acct20, 20);
    hd_copy(tp + 76, key20, 20);
    hd_copy(tp + 108, tok20, 20);
    return np_emit(np_a_kc, 4, tp, np_evd, 64);
}

// The fee path's spend (hd_kc_spend) through the module: 0, or 1 when the
// limit is exceeded. Stores the second word only when a rollover changed
// it, then the remaining word; the event goes in hd's log.
fn hd_kc_spend_lg(sender20: u64, key20: u64, tok20: u64, amount: u64, d: u64, tp: u64) -> u64 {
    lg_kc_spend_args(sender20, key20, tok20, 1, load64(hd_env + BE_TIMESTAMP));
    let v = lg_kc_spend_op(0, amount, 0);
    if v != 0 {
        return 1;                            // only SpendingLimitExceeded is reachable
    }
    let e0 = lg_kc_loaded(LG_KC_L0);
    let e1 = lg_kc_loaded(LG_KC_L1);
    if e1 == 0 {
        return 0;
    }
    if load64(e1 + 16) == 1 {
        hd_sstore(hd_a_kc, e1 + 120, e1 + 88);
    }
    hd_sstore(hd_a_kc, e0 + 120, e0 + 88);
    lg_kc_ev_data(d, amount, e0, e1);
    hd_zero(tp, 128);
    hd_copy(tp, hd_kc_topic, 32);
    hd_copy(tp + 44, sender20, 20);
    hd_copy(tp + 76, key20, 20);
    hd_copy(tp + 108, tok20, 20);
    hd_lg_add(hd_a_kc, 4, tp, d, 64);
    return 0;
}

// refund_spending_limit (hd_kc_refund, the fee path, unmetered) through the
// module: the remaining word's store whenever the key enforces limits.
fn hd_kc_refund_lg(sender20: u64, key20: u64, tok20: u64, amount: u64) -> u64 {
    lg_kc_spend_args(sender20, key20, tok20, 1, load64(hd_env + BE_TIMESTAMP));
    w_copy(lg_kc_a + 96, amount);
    if tlg_account_keychain_refund_spending_limit(lg_kc_a) != 0 {
        return 0;                            // unreachable: the op only skips
    }
    let e0 = lg_kc_loaded(LG_KC_L0);
    if e0 != 0 && lg_kc_loaded(LG_KC_L1) != 0 {
        hd_sstore(hd_a_kc, e0 + 120, e0 + 88);
    }
    return 0;
}

@legacy;
