// node pc_kc.tl: the AccountKeychain precompile 0xaaaaaaaa00.. as a callable
// contract at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/account_keychain/{mod.rs,dispatch.rs}.
//
// revokeKey (all forks); the other selectors answer NP_UNS. Layout as
// node/pc_sys.tl: keys 0 (mapping account -> mapping key -> AuthorizedKey,
// right-aligned: byte 31 signature type, 23..30 expiry, 22 enforce_limits,
// 21 is_revoked, 20 is_admin), transient transaction_key 4, tx_origin 5.

const KC_E_UNAUTHORIZED = 0x5c427cd9;    // UnauthorizedCaller()
const KC_E_NOT_FOUND = 0x5f3f479c;       // KeyNotFound()

var kc_inited: u64;
var kc_b: u64;           // 8 scratch words
var kc_t_revoked: u64;   // KeyRevoked(address,address)

fn kc_init() -> u64 {
    if kc_inited == 1 {
        return 0;
    }
    kc_inited = 1;
    kc_b = arena_alloc(32 * 8);
    kc_t_revoked = np_c32(0x14ce4f0c8c129364, 0x36b733974fb13d10, 0xfc13e8c41c06dc8e, 0x19d82001c93d7989);
    return 0;
}

fn kc_w(k: u64) -> u64 {
    return kc_b + 32 * k;
}

// keys[account][key] slot into out32.
fn kc_key_slot(acct20: u64, key20: u64, out32: u64) -> u64 {
    let s0 = kc_w(7);
    hd_map(s0, acct20, 20, 0);
    hd_map2(out32, key20, 20, s0);
    return 0;
}

// is_admin_key(account, key) into np_flag: the root key itself (no retired
// roots before T14), else an active stored key with is_admin (none from T14).
fn kc_is_admin(acct20: u64, key20: u64) -> u64 {
    if hd_eq(key20, acct20, 20) {
        if gas_tempo >= TEMPO_T14 {
            return np_uns(91);                  // retired root check (TIP-1113)
        }
        np_flag = 1;
        return NP_OK;
    }
    let ks = kc_w(4);
    kc_key_slot(acct20, key20, ks);
    let v = kc_w(5);
    let r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    np_flag = 0;
    let expiry = np_be(v + 23, 8);
    if load8(v + 21) != 0 || expiry == 0 || load64(np_env + BE_TIMESTAMP) >= expiry {
        return NP_OK;
    }
    if gas_tempo >= TEMPO_T14 {
        return NP_OK;
    }
    np_flag = load8(v + 20) != 0;
    return NP_OK;
}

// ensure_admin_caller(msg_sender).
fn kc_admin_caller(caller20: u64) -> u64 {
    let k = kc_w(0);
    np_u64_32(k, 4);
    let tk = kc_w(1);
    let r = np_tload(np_a_kc, k, tk);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(tk, 32) == 0 {
        if gas_tempo < TEMPO_T6 {
            return np_rev(KC_E_UNAUTHORIZED);
        }
        r = kc_is_admin(caller20, tk + 12);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(KC_E_UNAUTHORIZED);
        }
    }
    if gas_tempo >= TEMPO_T2 {
        np_u64_32(k, 5);
        let org = kc_w(2);
        r = np_tload(np_a_kc, k, org);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(org, 32) || hd_eq(org + 12, caller20, 20) == 0 {
            return np_rev(KC_E_UNAUTHORIZED);
        }
    }
    return NP_OK;
}

// revoke_key(msg_sender, keyId).
fn kc_revoke(caller20: u64, key20: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    let ks = kc_w(3);
    kc_key_slot(caller20, key20, ks);
    let v = kc_w(5);
    r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v + 23, 8) {
        return np_rev(KC_E_NOT_FOUND);
    }
    hd_zero(v, 32);
    store8(v + 21, 1);
    r = np_sstore(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    // KeyRevoked(account indexed, publicKey indexed)
    let tp = kc_w(4);
    hd_copy(tp, kc_t_revoked, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 76, key20, 20);
    r = np_emit(np_a_kc, 3, tp, tp, 0);
    np_out_len = 0;
    return r;
}

fn np_keychain(caller20: u64, inp: u64, n: u64) -> u64 {
    kc_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    if sel == 0x5ae7ab32 {
        // revokeKey(address keyId)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        return kc_revoke(caller20, np_arg_addr(inp, 0));
    }
    return np_uns(90);                          // other keychain selectors
}
