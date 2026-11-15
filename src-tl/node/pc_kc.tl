// node pc_kc.tl: the AccountKeychain precompile 0xaaaaaaaa00.. as a callable
// contract at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/account_keychain/{mod.rs,dispatch.rs},
// crates/contracts/src/precompiles/account_keychain.rs (IAccountKeychain).
//
// Selectors and the forks they are dispatched in (dispatch.rs #[schedule]):
//   authorizeKey legacy 0x54063a55   all; from T3 reverts
//                                    LegacyAuthorizeKeySelectorChanged(0x980a6025)
//   authorizeKey 0x980a6025          T3+
//   authorizeKey +witness 0xe3c154d2 T5+
//   authorizeAdminKey 0x9a424307     T6..T14
//   burnKeyAuthorizationWitness      T5+
//   revokeKey, updateSpendingLimit, getKey, getTransactionKey   all
//   setAllowedCalls, removeAllowedCalls, getAllowedCalls        T3+
//   getRemainingLimit                until T3
//   getRemainingLimitWithPeriod      T3+
//   isKeyAuthorizationWitnessBurned  T5+
//   isAdminKey                       T6+
// A selector outside its window reverts UnknownFunctionSelector. Not
// modelled (NP_UNS): call-scope rows left over from earlier keys or targets,
// and T14 (TIP-1113 retired roots, TIP-1137, ConfigurableAccount grants).
//
// Storage (#[contract] field order):
//   0 keys[account][key] = AuthorizedKey, one word right-aligned: byte 31
//     signature type, 23..30 expiry, 22 enforce_limits, 21 is_revoked,
//     20 is_admin
//   1 spending_limits[keccak(account || key)][token] = { remaining (+0),
//     max u128 | period u64 << 128 | period_end u64 << 192 (+1) }
//   2 key_scopes[keccak(account || key)] = { is_scoped (+0), targets Set
//     (+1 values, +2 positions), target_scopes (+3) }
//   3 key_authorization_witnesses[account][witness] = bool
//   transient: transaction_key 4, tx_origin 5.
// Before T4 every struct store loads its packed slot group first
// (np_group_load): AuthorizedKey and the second SpendingLimitState word.

const KC_E_UNAUTHORIZED = 0x5c427cd9;    // UnauthorizedCaller()
const KC_E_NOT_FOUND = 0x5f3f479c;       // KeyNotFound()
const KC_E_EXISTS = 0xaa1ba2f8;          // KeyAlreadyExists()
const KC_E_REVOKED = 0xcdf0b34f;         // KeyAlreadyRevoked()
const KC_E_EXPIRED = 0x2572e3a9;         // KeyExpired()
const KC_E_BAD_LIMIT = 0x1761dd33;       // InvalidSpendingLimit()
const KC_E_BAD_SIGTYPE = 0x60cd402d;     // InvalidSignatureType()
const KC_E_ZERO_KEY = 0xb1eddc82;        // ZeroPublicKey()
const KC_E_PAST = 0x79955a10;            // ExpiryInPast()
const KC_E_BAD_SCOPE = 0x457cabe6;       // InvalidCallScope()
const KC_E_BAD_KEY_ID = 0xb0aeb53e;      // InvalidKeyId()
const KC_E_BURNED = 0xc96f8deb;          // KeyAuthorizationWitnessAlreadyBurned()
const KC_E_LEGACY_SEL = 0x5806c0fd;      // LegacyAuthorizeKeySelectorChanged(bytes4)

var kc_inited: u64;
var kc_b: u64;           // 24 scratch words
var kc_t_revoked: u64;   // KeyRevoked(address,address)
var kc_t_auth: u64;      // KeyAuthorized(address,address,uint8,uint64)
var kc_t_admin: u64;     // AdminKeyAuthorized(address,address)
var kc_t_limit: u64;     // SpendingLimitUpdated(address,address,address,uint256)
var kc_t_wit: u64;       // KeyAuthorizationWitness(address,bytes32)
var kc_t_burn: u64;      // KeyAuthorizationWitnessBurned(address,bytes32)
var kc_len: u64;         // array length of the last kc_arr
var kc_ka_limits: u64;   // decoded authorizeKey: limits array (length word), 0 = none
var kc_ka_lw: u64;       //   words per limit (2 legacy, 3 TokenLimit)
var kc_ka_calls: u64;    //   number of allowedCalls
var kc_ka_any: u64;      //   allowAnyCalls
var kc_ka_wit: u64;      //   witness (32 bytes) or 0
var kc_ka_cptr: u64;     //   allowedCalls (length word)
var kc_ka_end: u64;      //   end of the calldata

@once fn kc_init() -> u64 {
    if kc_inited == 1 {
        return 0;
    }
    kc_inited = 1;
    kc_b = nd_alloc(32 * 24);
    kc_t_revoked = np_c32(0x14ce4f0c8c129364, 0x36b733974fb13d10, 0xfc13e8c41c06dc8e, 0x19d82001c93d7989);
    kc_t_auth = np_c32(0x7c46af0758d3eca5, 0xe8195833bff1e515, 0x3f6249fc0f2968a8, 0x78fd28544315a03c);
    kc_t_admin = np_c32(0x493bc0240c1da6c7, 0x92754dc5247d39ed, 0x76c71c99a43e1677, 0x7538687f8d05e88e);
    kc_t_limit = np_c32(0x2ed96330c6ac81a9, 0x996d367bd5d4a227, 0xc02b9b3ca4c2b077, 0xcb943abc6342d00d);
    kc_t_wit = np_c32(0x1f09d8956d18ea18, 0x5372a3f7f40aca24, 0xbb45f303920c37c5, 0xf0605f4871da41f6);
    kc_t_burn = np_c32(0x90c05384a0773712, 0xc636a71fde10916a, 0xbfd2af82c26066b3, 0x3f082119b47786c2);
    return 0;
}

@trusted("word k of kc_b, kc_init: nd_alloc(32 * 24); k <= 23; before the init kc_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 23) fn kc_w(k: u64) -> u64 {
    return kc_b + 32 * k;
}

fn kc_now() -> u64 {
    return load64(np_env + BE_TIMESTAMP);
}

// keys[account][key] slot into out32.
fn kc_key_slot(acct20: u64, key20: u64, out32: u64) -> u64 {
    let s0 = kc_w(23);
    hd_map(s0, acct20, 20, 0);
    hd_map2(out32, key20, 20, s0);
    return 0;
}

// keccak(account || key) into out32 (spending_limit_key).
fn kc_ak(acct20: u64, key20: u64, out32: u64) -> u64 {
    let b = kc_w(21);
    hd_copy(b, acct20, 20);
    hd_copy(b + 20, key20, 20);
    keccak256(b, 40, out32);
    return 0;
}

// spending_limits[keccak(account || key)][token] slot into out32.
fn kc_limit_slot(acct20: u64, key20: u64, tok20: u64, out32: u64) -> u64 {
    let ak = kc_w(20);
    kc_ak(acct20, key20, ak);
    let s0 = kc_w(23);
    hd_map(s0, ak, 32, 1);
    hd_map2(out32, tok20, 20, s0);
    return 0;
}

// d32 = a32 + k (256-bit big-endian, k small).
@total fn kc_add(d32: u64, a32: u64, k: u64) -> u64 {
    let w = np_tw(58);
    let t = np_tw(59);
    w_from_be(w, a32, 0, 32);
    w_set64(t, k);
    w_add(w, w, t);
    w_to_be(d32, 0, w);
    return 0;
}

// Struct store of one packed word: the pre-T4 group load, then SSTORE.
fn kc_put_group(k32: u64, v32: u64) -> u64 {
    let r = np_group_load(np_a_kc, k32);
    if r != NP_OK {
        return r;
    }
    return np_sstore(np_a_kc, k32, v32);
}

// is_admin_key(account, key) into np_flag: the root key itself (no retired
// roots before T14), else an active stored key with is_admin (none from T14).
fn kc_is_admin(acct20: u64, key20: u64) -> u64 {
    if hd_eq(key20, acct20, 20) {
        let r0 = np_retired_root(acct20);
        if r0 != NP_OK {
            return r0;
        }
        if np_flag == 0 {
            np_flag = 1;
            return NP_OK;
        }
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
    if load8(v + 21) != 0 || expiry == 0 || kc_now() >= expiry {
        return NP_OK;
    }
    if gas_tempo >= Fork.T14 {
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
        if gas_tempo < Fork.T6 {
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
    if gas_tempo >= Fork.T2 {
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

// load_active_key(account, key, now): the row into v32 (slot ks32), or the
// revert KeyAlreadyRevoked / KeyNotFound / KeyExpired. From T14 (TIP-1137)
// the loaded copy has is_admin cleared, and update_spending_limit writes
// that copy back.
fn kc_active(acct20: u64, key20: u64, ks32: u64, v32: u64) -> u64 {
    kc_key_slot(acct20, key20, ks32);
    let r = np_sload(np_a_kc, ks32, v32);
    if r != NP_OK {
        return r;
    }
    if load8(v32 + 21) != 0 {
        return np_rev(KC_E_REVOKED);
    }
    if gas_tempo >= Fork.T14 {
        store8(v32 + 20, 0);
    }
    let expiry = np_be(v32 + 23, 8);
    if expiry == 0 {
        return np_rev(KC_E_NOT_FOUND);
    }
    if kc_now() >= expiry {
        return np_rev(KC_E_EXPIRED);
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
    r = kc_put_group(ks, v);
    if r != NP_OK {
        return r;
    }
    // KeyRevoked(account indexed, publicKey indexed)
    let tp = kc_w(6);
    hd_copy(tp, kc_t_revoked, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 76, key20, 20);
    r = np_emit(np_a_kc, 3, tp, tp, 0);
    np_out_len = 0;
    return r;
}

// update_spending_limit(msg_sender, keyId, token, newLimit).
fn kc_update_limit(caller20: u64, key20: u64, tok20: u64, lim32: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    let ks = kc_w(3);
    let v = kc_w(5);
    r = kc_active(caller20, key20, ks, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 20) != 0 && gas_tempo < Fork.T14 {
        return np_rev(KC_E_BAD_KEY_ID);
    }
    if load8(v + 22) == 0 {
        store8(v + 22, 1);
        r = kc_put_group(ks, v);
        if r != NP_OK {
            return r;
        }
    }
    let ls = kc_w(6);
    kc_limit_slot(caller20, key20, tok20, ls);
    if gas_tempo >= Fork.T3 {
        let l0 = kc_w(7);
        r = np_sload(np_a_kc, ls, l0);
        if r != NP_OK {
            return r;
        }
        let ls1 = kc_w(8);
        kc_add(ls1, ls, 1);
        let l1 = kc_w(9);
        r = np_sload(np_a_kc, ls1, l1);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(lim32, 16) == 0 {
            return np_rev(KC_E_BAD_LIMIT);      // t3_spending_limit_cap
        }
        r = np_sstore(np_a_kc, ls, lim32);
        if r != NP_OK {
            return r;
        }
        hd_copy(l1 + 16, lim32 + 16, 16);
        r = kc_put_group(ls1, l1);
    } else {
        r = np_sstore(np_a_kc, ls, lim32);
    }
    if r != NP_OK {
        return r;
    }
    // SpendingLimitUpdated(account, publicKey, token indexed; newLimit)
    let tp = kc_w(10);
    hd_copy(tp, kc_t_limit, 32);
    hd_zero(tp + 32, 96);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 76, key20, 20);
    hd_copy(tp + 108, tok20, 20);
    r = np_emit(np_a_kc, 4, tp, lim32, 32);
    np_out_len = 0;
    return r;
}

// key_authorization_witnesses[account][witness] slot into out32.
fn kc_wit_slot(acct20: u64, wit32: u64, out32: u64) -> u64 {
    let s0 = kc_w(23);
    hd_map(s0, acct20, 20, 3);
    hd_map2(out32, wit32, 32, s0);
    return 0;
}

// ensure_key_authorization_witness_not_burned; leaves the slot in kc_w(11).
fn kc_wit_check(acct20: u64, wit32: u64) -> u64 {
    let ws = kc_w(11);
    kc_wit_slot(acct20, wit32, ws);
    let wv = kc_w(12);
    let r = np_sload(np_a_kc, ws, wv);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(wv, 32) == 0 {
        return np_rev(KC_E_BURNED);
    }
    return NP_OK;
}

// burn_key_authorization_witness(msg_sender, witness).
fn kc_burn(caller20: u64, wit32: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    r = kc_wit_check(caller20, wit32);
    if r != NP_OK {
        return r;
    }
    let one = kc_w(12);
    np_u64_32(one, 1);
    r = np_sstore(np_a_kc, kc_w(11), one);
    if r != NP_OK {
        return r;
    }
    let tp = kc_w(13);
    hd_copy(tp, kc_t_burn, 32);
    hd_zero(tp + 32, 32);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 64, wit32, 32);
    r = np_emit(np_a_kc, 3, tp, tp, 0);
    np_out_len = 0;
    return r;
}

// ---- ABI decoding of the authorize calls -----------------------------------

// Value words before T11 decode laxly (dispatch.rs: alloy without
// validation): an address keeps its low 20 bytes, a uint64 its low 8, a
// uint8 its low byte, a bytes4 its first 4, a bool is any nonzero word.
// From T11 strict decoding rejects a dirty word (empty revert). Offsets
// and lengths are checked at every fork (as_offset).
@total fn kc_strict() -> u64 {
    return gas_tempo >= Fork.T11;
}

// A bool word: 1 when any byte is nonzero.
@total @span(p, 32) fn kc_boolw(p: u64) -> u64 {
    return hd_iszero(p, 32) == 0;
}

// 1 when the bool word at p decodes (any word before T11, 0 or 1 from T11).
@total @span(p, 32) fn kc_bool_ok(p: u64) -> u64 {
    return kc_strict() == 0 || (hd_iszero(p, 31) && load8(p + 31) <= 1);
}

// 1 when the word at p decodes as a value of its low n bytes.
fn kc_val_ok(p: u64, n: u64) -> u64 {
    return kc_strict() == 0 || hd_iszero(p, 32 - n);
}

// The u64 of word p, or ~0 when its upper 24 bytes are not zero.
@total @span(p, 32) fn kc_u64w(p: u64) -> u64 {
    if hd_iszero(p, 24) == 0 {
        return 0xffffffffffffffff;
    }
    return np_be(p + 24, 8);
}

// Array at offset word w (relative to head base) inside [.., end): the
// pointer to its length word with kc_len set, or 0 when out of bounds.
fn kc_arr(base: u64, end: u64, w: u64, elw: u64) -> u64 {
    let off = kc_u64w(w);
    if off > end - base || end - base - off < 32 {
        return 0;
    }
    let a = base + off;
    let len = kc_u64w(a);
    if len > (end - a - 32) / 32 {
        return 0;
    }
    if elw > 0 && len * elw > (end - a - 32) / 32 {
        return 0;
    }
    kc_len = len;
    return a;
}

// The KeyRestrictions tuple at offset word w of head base: sets kc_ka_*;
// returns its pointer, or 0 when malformed.
fn kc_restrictions(base: u64, end: u64, w: u64) -> u64 {
    let off = kc_u64w(w);
    if off > end - base || end - base - off < 160 {
        return 0;
    }
    let c = base + off;
    if kc_val_ok(c, 8) == 0 || kc_bool_ok(c + 32) == 0 || kc_bool_ok(c + 96) == 0 {
        return 0;
    }
    let lim = kc_arr(c, end, c + 64, 3);
    if lim == 0 {
        return 0;
    }
    let i = 0;
    while i < kc_len fuel KC_FUEL {
        let e = lim + 32 + 96 * i;
        if kc_val_ok(e, 20) == 0 || kc_val_ok(e + 64, 8) == 0 {
            return 0;
        }
        i = i + 1;
    }
    kc_ka_limits = lim;
    kc_ka_lw = 3;
    let calls = kc_arr(c, end, c + 128, 0);
    if calls == 0 {
        return 0;
    }
    kc_ka_calls = kc_len;
    kc_ka_any = kc_boolw(c + 96);
    if kc_scopes_ok(calls, end) == 0 {
        return 0;
    }
    kc_ka_cptr = calls;
    kc_ka_end = end;
    return c;
}

var kc_efh: u64;         // keccak256([0xef]) (32), then the preimage byte

// kc_efh and the buffers made with it, on first use.
@once fn kc_efh_once() -> u64 {
    if kc_efh == 0 {
        kc_efh = nd_alloc(33);
        store8(kc_efh + 32, 0xef);
        keccak256(kc_efh + 32, 1, kc_efh);
    }
    return 0;
}

// valid_account_code(code_hash, commitment) of slot i: no code without a
// commitment, else exactly [0xef]; for code the witness left out (its code
// hash is never the empty one), that hash against keccak256([0xef]). Shared
// with pc_ca.tl.
fn kc_code_ok(i: u64) -> u64 {
    if tp_cmiss[i] == 1 {
        if hd_iszero(tp_cc_ptr(i), 32) {
            return 0;
        }
        kc_efh_once();
        return hd_eq(kc_efh, tp_cmiss_h + 32 * i, 32);
    }
    if hd_iszero(tp_cc_ptr(i), 32) {
        return acct_code_len(i) == 0;
    }
    return acct_code_len(i) == 1 && load8(acct_code(i)) == 0xef;
}

// authorize_key_internal(msg_sender, keyId, signatureType, expiry,
// enforceLimits, limits / allowedCalls in kc_ka_*, witness, is_admin).
fn kc_authorize(caller20: u64, key20: u64, sigty: u64, expiry: u64, enforce: u64, is_admin: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= Fork.T14 {
        // with_warm_caller_info (no gas): a caller with a configuration
        // commitment must carry the configurable account code [0xef]
        let cw = kc_w(6);
        w_from_be(cw, caller20, 0, 20);
        let ci = sx_slot(cw);
        if tp_root_key_retired(ci) && kc_code_ok(ci) == 0 {
            return np_rev(KC_E_BAD_KEY_ID);
        }
    }
    // TIP-1111 delegate grant: a ConfigurableAccount keyId from T14
    let deleg = sigty == 3 && gas_tempo >= Fork.T14;
    if hd_iszero(key20, 20) {
        return np_rev(KC_E_ZERO_KEY);
    }
    if (is_admin == 1 || deleg) && hd_eq(key20, caller20, 20) {
        return np_rev(KC_E_BAD_KEY_ID);
    }
    if deleg {
        // valid_account (no read), then with_account_info's gas and
        // valid_account_code(code_hash, commitment)
        let dw = kc_w(6);
        w_from_be(dw, key20, 0, 20);
        if tp_valid_native_account(dw, gas_tempo) == 0 {
            return np_rev(KC_E_BAD_KEY_ID);
        }
        r = np_acct_code(key20);
        if r != NP_OK {
            return r;
        }
        if kc_code_ok(sx_slot(dw)) == 0 {
            return np_rev(KC_E_BAD_KEY_ID);
        }
    }
    // is_t0(): not under Genesis (gas_genesis), where an expiry of 0 or in
    // the past is stored as given
    if gas_tempo >= Fork.T0 && gas_genesis == 0 && expiry <= kc_now() {
        return np_rev(KC_E_PAST);
    }
    let ks = kc_w(3);
    kc_key_slot(caller20, key20, ks);
    let v = kc_w(5);
    r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v + 23, 8) == 0 {
        return np_rev(KC_E_EXISTS);
    }
    if load8(v + 21) != 0 {
        return np_rev(KC_E_REVOKED);
    }
    // TIP-1111: a migrated (retired) key only takes ConfigurableAccount grants
    if deleg == 0 {
        r = np_retired_root(key20);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(KC_E_BAD_SIGTYPE);
        }
    }
    if sigty > 3 || (sigty == 3 && gas_tempo < Fork.T14) {
        return np_rev(KC_E_BAD_SIGTYPE);        // try_from / ConfigurableAccount before T14
    }
    let lim = kc_ka_limits;
    let nlim = 0;
    if lim != 0 {
        nlim = np_be(lim + 24, 8);
    }
    let lw = 32 * kc_ka_lw;
    if gas_tempo >= Fork.T3 {
        if enforce == 1 && kc_first_dup(lim + 44, nlim, lw, 20) < nlim {
            return np_rev(KC_E_BAD_LIMIT);      // a token twice (HashSet)
        }
        if kc_ka_any == 1 {
            if gas_tempo >= Fork.T5 && kc_ka_calls != 0 {
                return np_rev(KC_E_BAD_SCOPE);
            }
        }
    } else {
        let i2 = 0;
        while i2 < nlim fuel KC_FUEL {
            if kc_ka_lw == 3 && hd_iszero(lim + 32 + lw * i2 + 88, 8) == 0 {
                return np_rev(KC_E_BAD_LIMIT);
            }
            i2 = i2 + 1;
        }
        if kc_ka_any == 0 || kc_ka_calls != 0 {
            return np_rev(KC_E_BAD_SCOPE);
        }
    }
    if kc_ka_wit != 0 {
        r = kc_wit_check(caller20, kc_ka_wit);
        if r != NP_OK {
            return r;
        }
    }
    let row = kc_w(13);
    hd_zero(row, 32);
    store8(row + 31, sigty);
    hd_put64be(row + 23, expiry);
    store8(row + 22, enforce);
    store8(row + 20, is_admin);
    r = kc_put_group(ks, row);
    if r != NP_OK {
        return r;
    }
    if is_admin == 0 {
        let now = kc_now();
        if enforce == 1 {
            let i3 = 0;
            while i3 < nlim fuel KC_FUEL {
                let e = lim + 32 + lw * i3;
                let ls = kc_w(6);
                kc_limit_slot(caller20, key20, e + 12, ls);
                if gas_tempo >= Fork.T3 {
                    if hd_iszero(e + 32, 16) == 0 {
                        return np_rev(KC_E_BAD_LIMIT);
                    }
                    let period = np_be(e + 88, 8);
                    let pend = 0;
                    if period != 0 {
                        pend = 0xffffffffffffffff;
                        if now <= 0xffffffffffffffff - period {
                            pend = now + period;
                        }
                    }
                    r = np_sstore(np_a_kc, ls, e + 32);
                    if r != NP_OK {
                        return r;
                    }
                    let ls1 = kc_w(8);
                    kc_add(ls1, ls, 1);
                    let l1 = kc_w(9);
                    hd_copy(l1, e + 32, 32);
                    hd_put64be(l1, pend);
                    hd_put64be(l1 + 8, period);
                    r = kc_put_group(ls1, l1);
                } else {
                    r = np_sstore(np_a_kc, ls, e + 32);
                }
                if r != NP_OK {
                    return r;
                }
                i3 = i3 + 1;
            }
        }
        if gas_tempo >= Fork.T3 {
            // replace_allowed_calls: clear_all_target_scopes (targets.read,
            // targets.delete), then is_scoped.write
            let ak = kc_w(14);
            kc_ak(caller20, key20, ak);
            let base = kc_w(15);
            hd_map(base, ak, 32, 2);
            kc_sw(0);
            hd_copy(kc_sbase, base, 32);
            r = kc_clear_all();
            if r != NP_OK {
                return r;
            }
            let sv = kc_w(18);
            r = np_sload(np_a_kc, base, sv);
            if r != NP_OK {
                return r;
            }
            store8(sv + 31, 1 - kc_ka_any);
            r = np_sstore(np_a_kc, base, sv);
            if r != NP_OK {
                return r;
            }
            if kc_ka_any == 0 && kc_ka_calls != 0 {
                kc_sw(0);
                hd_copy(kc_sbase, base, 32);
                r = kc_validate_scopes(kc_ka_cptr, kc_ka_end);
                if r != NP_OK {
                    return r;
                }
                let si = 0;
                while si < kc_ka_calls fuel KC_FUEL {
                    r = kc_upsert(kc_scope(kc_ka_cptr, kc_ka_end, si));
                    if r != NP_OK {
                        return r;
                    }
                    si = si + 1;
                }
            }
        }
    }
    let tp = kc_w(19);
    if kc_ka_wit != 0 {
        hd_copy(tp, kc_t_wit, 32);
        hd_zero(tp + 32, 32);
        hd_copy(tp + 44, caller20, 20);
        hd_copy(tp + 64, kc_ka_wit, 32);
        r = np_emit(np_a_kc, 3, tp, tp, 0);
        if r != NP_OK {
            return r;
        }
    }
    // KeyAuthorized(account, publicKey indexed; signatureType, expiry)
    hd_copy(tp, kc_t_auth, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, caller20, 20);
    hd_copy(tp + 76, key20, 20);
    let d = kc_w(22);
    np_u64_32(d, sigty);
    np_u64_32(kc_w(23), expiry);
    r = np_emit(np_a_kc, 3, tp, d, 64);
    if r != NP_OK {
        return r;
    }
    if is_admin == 1 {
        hd_copy(tp, kc_t_admin, 32);
        r = np_emit(np_a_kc, 3, tp, tp, 0);
    }
    np_out_len = 0;
    return r;
}

// ---- views -----------------------------------------------------------------

// getKey(account, keyId): KeyInfo (signatureType, keyId, expiry,
// enforceLimits, isRevoked); blank for a missing or revoked key.
fn kc_get_key(acct20: u64, key20: u64) -> u64 {
    let ks = kc_w(3);
    kc_key_slot(acct20, key20, ks);
    let v = kc_w(5);
    let r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    let npo1 = np_o();
    hd_zero(npo1, 160);
    let expiry = np_be(v + 23, 8);
    let revoked = load8(v + 21) != 0;
    if expiry != 0 && revoked == 0 {
        let npo2 = np_o();
        store8(npo2 + 31, load8(v + 31));
        hd_copy(npo2 + 44, key20, 20);
        hd_put64be(npo2 + 88, expiry);
        store8(npo2 + 127, load8(v + 22) != 0);
    }
    store8(npo1 + 159, revoked);
    np_out_len = 160;
    return NP_OK;
}

// effective_limit_state(account, keyId, token, now) into np_out (remaining,
// periodEnd).
fn kc_limit_state(acct20: u64, key20: u64, tok20: u64) -> u64 {
    let npo1 = np_o();
    hd_zero(npo1, 64);
    if gas_tempo >= Fork.T3 && hd_iszero(key20, 20) {
        return NP_OK;
    }
    let ks = kc_w(3);
    kc_key_slot(acct20, key20, ks);
    let v = kc_w(5);
    let r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    let expiry = np_be(v + 23, 8);
    let now = kc_now();
    if load8(v + 21) != 0 || expiry == 0 {
        return NP_OK;
    }
    if gas_tempo >= Fork.T3 && now >= expiry {
        return NP_OK;
    }
    let ls = kc_w(6);
    kc_limit_slot(acct20, key20, tok20, ls);
    let rem = kc_w(7);
    r = np_sload(np_a_kc, ls, rem);
    if r != NP_OK {
        return r;
    }
    if gas_tempo < Fork.T3 {
        hd_copy(np_o(), rem, 32);
        return NP_OK;
    }
    let ls1 = kc_w(8);
    kc_add(ls1, ls, 1);
    let l1 = kc_w(9);
    r = np_sload(np_a_kc, ls1, l1);
    if r != NP_OK {
        return r;
    }
    let period = np_be(l1 + 8, 8);
    if period == 0 {
        hd_copy(np_o(), rem, 32);
        return NP_OK;
    }
    let sentinel = 1;
    let i = 0;
    while i < 32 fuel 32 {
        if load8(rem + i) != 255 {
            sentinel = 0;
        }
        i = i + 1;
    }
    if gas_tempo >= Fork.T7 && sentinel == 1 {
        hd_zero(rem, 32);
    }
    r = np_sload(np_a_kc, ls1, l1);
    if r != NP_OK {
        return r;
    }
    let pend = np_be(l1, 8);
    if now < pend {
        let npo2 = np_o();
        hd_copy(npo2, rem, 32);
        hd_put64be(npo2 + 56, pend);
        return NP_OK;
    }
    let elapsed = now - pend;
    let pe = elapsed / period;
    if pe != 0xffffffffffffffff {
        pe = pe + 1;
    }
    let adv = 0xffffffffffffffff;
    if pe <= 0xffffffffffffffff / period {
        adv = wmul(period, pe);       // no wrap: pe <= max / period
    }
    let next = 0xffffffffffffffff;
    if pend <= 0xffffffffffffffff - adv {
        next = wadd(pend, adv);       // no wrap: pend <= max - adv
    }
    r = np_sload(np_a_kc, ls1, l1);
    if r != NP_OK {
        return r;
    }
    hd_copy(npo1 + 16, l1 + 16, 16);
    hd_put64be(npo1 + 56, next);
    return NP_OK;
}

// The fork window of each IAccountKeychain selector: 1 when dispatched now,
// 0 when outside it, 2 when not a selector of it.
@total fn kc_scheduled(sel: u64) -> u64 {
    let t = gas_tempo;
    if sel == 0x54063a55 || sel == 0x5ae7ab32 || sel == 0xcbbb4480 || sel == 0xbc298553 || sel == 0xb07fbc1a {
        return 1;
    }
    if sel == 0x980a6025 || sel == 0xf5456703 || sel == 0xf3941811 || sel == 0xa7f72cab || sel == 0x0163e7ec {
        return t >= Fork.T3;
    }
    if sel == 0xe3c154d2 || sel == 0xcff31c46 || sel == 0x8e6c7e11 {
        return t >= Fork.T5;
    }
    if sel == 0x9a424307 {
        return t >= Fork.T6 && t < Fork.T14;
    }
    if sel == 0x9009a18d {
        return t >= Fork.T6;
    }
    if sel == 0x63b4290d {
        return t < Fork.T3;
    }
    return 2;
}

fn np_keychain(caller20: u64, inp: u64, n: u64) -> u64 {
    kc_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    let isauth = sel == 0x54063a55 || sel == 0x980a6025 || sel == 0xe3c154d2 || sel == 0x9a424307;
    if isauth && gas_tempo >= Fork.T11 && gas_tempo < Fork.T14 && n >= 68 {
        // rejects_configurable_account_type: signatureType word == 3
        if hd_iszero(inp + 36, 31) && load8(inp + 67) == 3 {
            return np_rev_empty();
        }
    }
    let sch = kc_scheduled(sel);
    if sch != 1 {
        return np_unknown_sel(sel);
    }
    if np_abi_ok(PA_KC, inp, n) == 0 {
        return np_rev_empty();
    }
    let end = inp + n;
    let a = inp + 4;
    if isauth {
        kc_ka_limits = 0;
        kc_ka_lw = 2;
        kc_ka_calls = 0;
        kc_ka_any = 1;
        kc_ka_wit = 0;
        let nh = 3;
        if sel == 0x54063a55 {
            nh = 5;
        } else if sel == 0xe3c154d2 {
            nh = 4;
        }
        if np_need(n, nh) == 0 || np_arg_addr_ok(inp, 0) == 0 || kc_val_ok(np_arg(inp, 1), 1) == 0 {
            return np_rev_empty();
        }
        // before T11 the low byte; above 3 it is __Invalid, which reverts
        // InvalidSignatureType at try_from in kc_authorize
        let sigty = load8(np_arg(inp, 1) + 31);
        if gas_tempo >= Fork.T11 && sigty > 3 {
            return np_rev_empty();              // strict enum decoding
        }
        let expiry = 0xffffffffffffffff;
        let enforce = 0;
        let is_admin = 0;
        if sel == 0x54063a55 {
            expiry = np_be(np_arg(inp, 2) + 24, 8);
            if kc_val_ok(np_arg(inp, 2), 8) == 0 || kc_bool_ok(np_arg(inp, 3)) == 0 {
                return np_rev_empty();
            }
            enforce = kc_boolw(np_arg(inp, 3));
            let lim = kc_arr(a, end, np_arg(inp, 4), 2);
            if lim == 0 {
                return np_rev_empty();
            }
            let i = 0;
            while i < kc_len fuel KC_FUEL {
                if kc_val_ok(lim + 32 + 64 * i, 20) == 0 {
                    return np_rev_empty();
                }
                i = i + 1;
            }
            kc_ka_limits = lim;
            if gas_tempo >= Fork.T3 {
                r = np_rev(KC_E_LEGACY_SEL);
                let npo1 = np_o();
                hd_zero(npo1 + 4, 32);
                store8(npo1 + 4, 0x98);
                store8(npo1 + 5, 0x0a);
                store8(npo1 + 6, 0x60);
                store8(npo1 + 7, 0x25);
                np_out_len = 36;
                return r;
            }
        } else if sel == 0x9a424307 {
            kc_ka_wit = np_arg(inp, 2);
            is_admin = 1;
        } else {
            let c = kc_restrictions(a, end, np_arg(inp, 2));
            if c == 0 {
                return np_rev_empty();
            }
            expiry = np_be(c + 24, 8);
            enforce = kc_boolw(c + 32);
            if sel == 0xe3c154d2 {
                kc_ka_wit = np_arg(inp, 3);
            }
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return kc_authorize(caller20, np_arg_addr(inp, 0), sigty, expiry, enforce, is_admin);
    }
    if sel == 0x5ae7ab32 {
        // revokeKey(address keyId)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return kc_revoke(caller20, np_arg_addr(inp, 0));
    }
    if sel == 0xcbbb4480 {
        // updateSpendingLimit(address keyId, address token, uint256 newLimit)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return kc_update_limit(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), np_arg(inp, 2));
    }
    if sel == 0xcff31c46 {
        // burnKeyAuthorizationWitness(bytes32 witness)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return kc_burn(caller20, np_arg(inp, 0));
    }
    if sel == 0xb07fbc1a {
        // getTransactionKey()
        let k = kc_w(0);
        np_u64_32(k, 4);
        let tk = kc_w(1);
        r = np_tload(np_a_kc, k, tk);
        if r != NP_OK {
            return r;
        }
        return np_ret32(tk);
    }
    if sel == 0xbc298553 || sel == 0x9009a18d || sel == 0x0163e7ec {
        // getKey / isAdminKey / getAllowedCalls (address account, address keyId)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        if sel == 0xbc298553 {
            return kc_get_key(np_arg_addr(inp, 0), np_arg_addr(inp, 1));
        }
        if sel == 0x9009a18d {
            r = kc_is_admin(np_arg_addr(inp, 0), np_arg_addr(inp, 1));
            if r != NP_OK {
                return r;
            }
            return np_ret64(np_flag);
        }
        return kc_get_allowed(np_arg_addr(inp, 0), np_arg_addr(inp, 1));
    }
    if sel == 0x63b4290d || sel == 0xa7f72cab {
        // getRemainingLimit / getRemainingLimitWithPeriod (account, keyId, token)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 {
            return np_rev_empty();
        }
        if sel == 0x63b4290d && gas_tempo < Fork.T2 {
            // pre-T2: the raw stored remaining amount
            let ls = kc_w(6);
            kc_limit_slot(np_arg_addr(inp, 0), np_arg_addr(inp, 1), np_arg_addr(inp, 2), ls);
            let rem = kc_w(7);
            r = np_sload(np_a_kc, ls, rem);
            if r != NP_OK {
                return r;
            }
            return np_ret32(rem);
        }
        r = kc_limit_state(np_arg_addr(inp, 0), np_arg_addr(inp, 1), np_arg_addr(inp, 2));
        if r != NP_OK {
            return r;
        }
        np_out_len = 64;
        if sel == 0x63b4290d {
            np_out_len = 32;
        }
        return NP_OK;
    }
    if sel == 0x8e6c7e11 {
        // isKeyAuthorizationWitnessBurned(address account, bytes32 witness)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let ws = kc_w(11);
        kc_wit_slot(np_arg_addr(inp, 0), np_arg(inp, 1), ws);
        let wv = kc_w(12);
        r = np_sload(np_a_kc, ws, wv);
        if r != NP_OK {
            return r;
        }
        return np_ret64(hd_iszero(wv, 32) == 0);
    }
    if sel == 0xf5456703 {
        // setAllowedCalls(address keyId, CallScope[] scopes)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let l = kc_arr(a, end, np_arg(inp, 1), 0);
        if l == 0 || kc_scopes_ok(l, end) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return kc_set_allowed(caller20, np_arg_addr(inp, 0), l, end);
    }
    // removeAllowedCalls(address keyId, address target)
    if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
        return np_rev_empty();
    }
    r = np_mut();
    if r != NP_OK {
        return r;
    }
    return kc_remove_allowed(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1));
}

// ---- call scopes (TIP-1011: replace_allowed_calls, set_allowed_calls) ------
// key_scopes[ak] at base: is_scoped (+0, bool byte 31), targets Set (values
// length +1, positions +2), target_scopes (+3): ts = map(target, base + 3)
// = { selectors Set (length ts, positions ts + 1), selector_scopes ts + 2 }:
// ss = map(selector, ts + 2) = { recipients Set (length ss, positions
// ss + 1) }. Set values sit at keccak(length slot) + i, bytes4 packed eight
// to a word from the right, addresses one per word.

var kc_s: u64;           // 16 scratch words for the scope tree
var kc_sbase: u64;       // key_scopes[ak] base slot (32 bytes)

@once @trusted("word k of kc_s, allocated here on first use (nd_alloc(32 * 16)); k <= 15") @span(return, 32) @pre(k <= 15) fn kc_sw(k: u64) -> u64 {
    if kc_s == 0 {
        kc_s = nd_alloc(32 * 16);
        kc_sbase = nd_alloc(32);
    }
    return kc_s + 32 * k;
}

// The i-th element of an array of dynamic tuples (length word at arr) with
// at least hw head words, inside [.., end); 0 when out of bounds.
fn kc_elem(arr: u64, end: u64, i: u64, hw: u64) -> u64 {
    let base = arr + 32;
    let off = kc_u64w(base + 32 * i);
    if off > end - base || end - base - off < 32 * hw {
        return 0;
    }
    return base + off;
}

// Validates the ABI shape of a CallScope[] (length word at l): 1 when
// well-formed.
fn kc_scopes_ok(l: u64, end: u64) -> u64 {
    let n = kc_u64w(l);
    let i = 0;
    while i < n fuel KC_FUEL {
        let sc = kc_elem(l, end, i, 2);
        if sc == 0 || kc_val_ok(sc, 20) == 0 {
            return 0;
        }
        let rules = kc_arr(sc, end, sc + 32, 0);
        if rules == 0 {
            return 0;
        }
        let nr = kc_len;
        let j = 0;
        while j < nr fuel KC_FUEL {
            let ru = kc_elem(rules, end, j, 2);
            if ru == 0 || (kc_strict() && hd_iszero(ru + 4, 28) == 0) {
                return 0;
            }
            let rc = kc_arr(ru, end, ru + 32, 1);
            if rc == 0 {
                return 0;
            }
            let nrc = kc_len;
            let k = 0;
            while k < nrc && kc_strict() fuel KC_FUEL {
                if hd_iszero(rc + 32 + 32 * k, 12) == 0 {
                    return 0;
                }
                k = k + 1;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return 1;
}

// Accessors over a validated CallScope[] at l.
fn kc_scope(l: u64, end: u64, i: u64) -> u64 {
    return kc_elem(l, end, i, 2);
}
@total @span(sc, 64) fn kc_rules(sc: u64) -> u64 {
    return wadd(sc, kc_u64w(sc + 32));
}
@total @span(ru, 64) fn kc_recips(ru: u64) -> u64 {
    return wadd(ru, kc_u64w(ru + 32));
}

@total @span(sel4, 4) fn kc_is_constrained(sel4: u64) -> u64 {
    let s = np_be(sel4, 4);
    return s == 0xa9059cbb || s == 0x095ea7b3 || s == 0x95777d59;
}

// ---- duplicate detection: a heap sort of (key, index) entries ----------
// kc_dd_put(i, key) for i < n, then kc_dd_first(n, klen): the index of the
// first key equal to an earlier one (where the pre-T11 HashSet insert
// fails), n when all are distinct. O(n log n) over a buffer grown to the
// largest n asked for (calldata-bounded).
var kc_dd: u64;          // 16 bytes per entry: key pointer, index
var kc_ddcap: u64;
var kc_ddk: u64;         // key length (at most 32)

fn kc_dd_reserve(n: u64) -> u64 {
    if n > kc_ddcap {
        let c = n;
        if c < 2 * kc_ddcap {
            c = 2 * kc_ddcap;
        }
        if c < 256 {
            c = 256;
        }
        kc_dd = nd_alloc(16 * c);
        kc_ddcap = c;
    }
    return 0;
}

fn kc_dd_put(i: u64, key: u64) -> u64 {
    store64(kc_dd + 16 * i, key);
    store64(kc_dd + 16 * i + 8, i);
    return 0;
}

// 1 when entry a orders before entry b: key bytes, then index.
fn kc_dd_lt(a: u64, b: u64) -> u64 {
    let pa = load64(kc_dd + 16 * a);
    let pb = load64(kc_dd + 16 * b);
    let k = 0;
    while k < kc_ddk fuel 32 {
        let x = load8(pa + k);
        let y = load8(pb + k);
        if x != y {
            return x < y;
        }
        k = k + 1;
    }
    return load64(kc_dd + 16 * a + 8) < load64(kc_dd + 16 * b + 8);
}

fn kc_dd_swap(a: u64, b: u64) -> u64 {
    let x = load64(kc_dd + 16 * a);
    let y = load64(kc_dd + 16 * a + 8);
    store64(kc_dd + 16 * a, load64(kc_dd + 16 * b));
    store64(kc_dd + 16 * a + 8, load64(kc_dd + 16 * b + 8));
    store64(kc_dd + 16 * b, x);
    store64(kc_dd + 16 * b + 8, y);
    return 0;
}

fn kc_dd_sift(start: u64, end: u64) -> u64 {
    let root = start;
    while 2 * root + 1 < end fuel 64 {
        let c = 2 * root + 1;
        if c + 1 < end && kc_dd_lt(c, c + 1) {
            c = c + 1;
        }
        if kc_dd_lt(root, c) == 0 {
            return 0;
        }
        kc_dd_swap(root, c);
        root = c;
    }
    return 0;
}

fn kc_dd_first(n: u64, klen: u64) -> u64 {
    if n < 2 {
        return n;
    }
    kc_ddk = klen;
    let s = n / 2;
    while s > 0 fuel KC_FUEL {
        s = s - 1;
        kc_dd_sift(s, n);
    }
    let e = n;
    while e > 1 fuel KC_FUEL {
        e = e - 1;
        kc_dd_swap(0, e);
        kc_dd_sift(0, e);
    }
    // sorted by (key, index): an entry equal to the one before it repeats
    // an earlier key; the smallest such index is the first repeat
    let best = n;
    let i = 1;
    while i < n fuel KC_FUEL {
        if hd_eq(load64(kc_dd + 16 * i), load64(kc_dd + 16 * (i - 1)), klen) {
            let idx = load64(kc_dd + 16 * i + 8);
            if idx < best {
                best = idx;
            }
        }
        i = i + 1;
    }
    return best;
}

// The first repeat among n keys of klen bytes at p, p + stride, ...
fn kc_first_dup(p: u64, n: u64, stride: u64, klen: u64) -> u64 {
    kc_dd_reserve(n);
    let i = 0;
    while i < n fuel KC_FUEL {
        kc_dd_put(i, p + stride * i);
        i = i + 1;
    }
    return kc_dd_first(n, klen);
}

// has_duplicates_metered: T11+ 20 gas per item; np_flag = 1 on a duplicate
// among n items of klen bytes at p, p + stride, ...
fn kc_dups(p: u64, n: u64, stride: u64, klen: u64) -> u64 {
    if gas_tempo >= Fork.T11 {
        if n > KC_USE20_MAX {
            return NP_OOG;              // 20 * n past u64: out of gas
        }
        let r = np_use(20 * n);
        if r != NP_OK {
            return r;
        }
    }
    np_flag = kc_first_dup(p, n, stride, klen) < n;
    return NP_OK;
}

// validate_call_scope(scope): target != 0, then validate_selector_rules.
fn kc_validate_scope(sc: u64) -> u64 {
    if hd_iszero(sc + 12, 20) {
        return np_rev(KC_E_BAD_SCOPE);
    }
    let rules = kc_rules(sc);
    let nr = kc_u64w(rules);
    if nr == 0 {
        return NP_OK;
    }
    let r = NP_OK;
    if gas_tempo >= Fork.T11 {
        if nr > KC_USE20_MAX {
            return NP_OOG;              // 20 * nr past u64: out of gas
        }
        r = np_use(20 * nr);
        if r != NP_OK {
            return r;
        }
    }
    // the rules' selectors, through their element pointers
    kc_dd_reserve(nr);
    let i = 0;
    while i < nr fuel KC_FUEL {
        kc_dd_put(i, kc_elem(rules, 0xffffffffffffffff, i, 2));
        i = i + 1;
    }
    let fd = kc_dd_first(nr, 4);
    if fd < nr && gas_tempo >= Fork.T11 {
        return np_rev(KC_E_BAD_SCOPE);
    }
    // pre-T11: the duplicate is found when its second copy is reached
    return kc_validate_rules_upto(sc, rules, fd);
}

// The per-rule checks of validate_selector_rules for rules 0..stop-1 (stop
// = a duplicate's index: revert there; nr: none).
fn kc_validate_rules_upto(sc: u64, rules: u64, stop: u64) -> u64 {
    let nr = kc_u64w(rules);
    let tip20 = 2;                  // unknown until asked
    let i = 0;
    while i < nr fuel KC_FUEL {
        if i == stop {
            return np_rev(KC_E_BAD_SCOPE);
        }
        let ru = kc_elem(rules, 0xffffffffffffffff, i, 2);
        let rc = kc_recips(ru);
        let n = kc_u64w(rc);
        if n != 0 {
            if kc_is_constrained(ru) == 0 {
                return np_rev(KC_E_BAD_SCOPE);
            }
            if tip20 == 2 {
                tip20 = np_is_tip20(sc + 12);
                if tip20 == 1 && gas_tempo < Fork.T4 {
                    let r0 = np_acct_code(sc + 12);
                    if r0 != NP_OK {
                        return r0;
                    }
                    tip20 = np_flag;
                }
            }
            if tip20 == 0 {
                return np_rev(KC_E_BAD_SCOPE);
            }
            let k = 0;
            while k < n fuel KC_FUEL {
                if hd_iszero(rc + 44 + 32 * k, 20) {
                    return np_rev(KC_E_BAD_SCOPE);
                }
                k = k + 1;
            }
            let r = kc_dups(rc + 44, n, 32, 20);
            if r != NP_OK {
                return r;
            }
            if np_flag == 1 {
                return np_rev(KC_E_BAD_SCOPE);
            }
        }
        i = i + 1;
    }
    return NP_OK;
}

// validate_call_scopes(scopes): T11+ target duplicates then each scope;
// before T11 duplicates as they are reached, each scope validated there
// from T4 (before T4 inside upsert_target_scope).
fn kc_validate_scopes(l: u64, end: u64) -> u64 {
    let n = kc_u64w(l);
    let r = NP_OK;
    if gas_tempo >= Fork.T11 {
        if n > KC_USE20_MAX {
            return NP_OOG;              // 20 * n past u64: out of gas
        }
        r = np_use(20 * n);
        if r != NP_OK {
            return r;
        }
    }
    kc_dd_reserve(n);
    let i = 0;
    while i < n fuel KC_FUEL {
        kc_dd_put(i, kc_scope(l, end, i) + 12);
        i = i + 1;
    }
    let fd = kc_dd_first(n, 20);
    if fd < n && gas_tempo >= Fork.T11 {
        return np_rev(KC_E_BAD_SCOPE);
    }
    let i2 = 0;
    while i2 < n fuel KC_FUEL {
        let sc = kc_scope(l, end, i2);
        if i2 == fd {
            return np_rev(KC_E_BAD_SCOPE);      // pre-T11: its second copy
        }
        if gas_tempo >= Fork.T4 {
            r = kc_validate_scope(sc);
            if r != NP_OK {
                return r;
            }
        }
        i2 = i2 + 1;
    }
    return NP_OK;
}

// Set::insert(el) for the set whose length slot is len32 (klen-byte keys).
fn kc_set_insert(len32: u64, el: u64, klen: u64) -> u64 {
    let ps1 = kc_sw(10);
    kc_add(ps1, len32, 1);
    let ps = kc_sw(11);
    hd_map2(ps, el, klen, ps1);
    let v = kc_sw(12);
    let r = np_sload(np_a_kc, ps, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 32) == 0 {
        return NP_OK;                           // already present
    }
    r = np_sload(np_a_kc, len32, v);
    if r != NP_OK {
        return r;
    }
    // load_checked_len past u32, then checked_position(len): UnderOverflow
    let len = np_be(v + 28, 4);
    if hd_iszero(v, 28) == 0 || len >= 0xffffffff {
        return kc_panic11();                    // len is at most 0xffffffff
    }
    let pv = kc_sw(13);
    np_u64_32(pv, len + 1);
    r = np_sstore(np_a_kc, ps, pv);
    if r != NP_OK {
        return r;
    }
    // values.push(el)
    r = np_sload(np_a_kc, len32, v);
    if r != NP_OK {
        return r;
    }
    if klen <= 16 && len >= 0xffffffff / klen {
        // Rust's Fatal("Vec is at max capacity"), a block abort; unreachable:
        // a bytes4 set must first hold 2^30 - 1 selectors
        return np_uns(97);
    }
    let d = kc_sw(14);
    keccak256(len32, 32, d);
    let es = kc_sw(15);
    if klen <= 16 {
        let per = 32 / klen;
        kc_add(es, d, len / per);
        r = np_sload(np_a_kc, es, v);
        if r != NP_OK {
            return r;
        }
        let off = (len % per) * klen;
        if off + klen > 32 {
            return np_uns(97);                  // unreachable: off + klen <= per * klen <= 32
        }
        let at = 32 - (off + klen);
        hd_copy(v + at, el, klen);
        r = np_sstore(np_a_kc, es, v);
    } else {
        kc_add(es, d, len);
        hd_zero(v, 12);
        hd_copy(v + 12, el, 20);
        r = np_sstore(np_a_kc, es, v);
    }
    if r != NP_OK {
        return r;
    }
    return np_sstore(np_a_kc, len32, pv);
}

// upsert_target_scope(ak, scope) under kc_sbase.
fn kc_upsert(sc: u64) -> u64 {
    let r = NP_OK;
    if gas_tempo < Fork.T4 {
        r = kc_validate_scope(sc);
        if r != NP_OK {
            return r;
        }
    }
    let tl = kc_sw(0);
    kc_add(tl, kc_sbase, 1);
    r = kc_set_insert(tl, sc + 12, 20);
    if r != NP_OK {
        return r;
    }
    let t3 = kc_sw(1);
    kc_add(t3, kc_sbase, 3);
    let ts = kc_sw(2);
    hd_map2(ts, sc + 12, 20, t3);
    r = kc_clear_target(sc + 12);               // clear_target_selectors
    if r != NP_OK {
        return r;
    }
    let rules = kc_rules(sc);
    let nr = kc_u64w(rules);
    let ts2 = kc_sw(3);
    kc_add(ts2, ts, 2);
    let i = 0;
    while i < nr fuel KC_FUEL {
        let ru = kc_elem(rules, 0xffffffffffffffff, i, 2);
        r = kc_set_insert(ts, ru, 4);
        if r != NP_OK {
            return r;
        }
        let ss = kc_sw(4);
        hd_map2(ss, ru, 4, ts2);
        let rc = kc_recips(ru);
        let n = kc_u64w(rc);
        if n == 0 {
            if gas_tempo < Fork.T4 {
                r = kc_set_delete(ss, 20);
                if r != NP_OK {
                    return r;
                }
            }
        } else {
            // Set::write(recipients): the old values' positions cleared,
            // the new values and positions, the length, the stale tail
            let v = kc_sw(5);
            r = kc_vlen(ss);
            if r != NP_OK {
                return r;
            }
            let old = kc_n;
            let p1 = kc_sw(6);
            kc_add(p1, ss, 1);
            let d = kc_sw(7);
            keccak256(ss, 32, d);
            let z = kc_sw(15);
            hd_zero(z, 32);
            let k0 = 0;
            while k0 < old fuel KC_FUEL {
                r = kc_vget(ss, k0, 20, v);
                if r != NP_OK {
                    return r;
                }
                let ops = kc_sw(8);
                hd_map2(ops, v, 20, p1);
                r = np_sstore(np_a_kc, ops, z);
                if r != NP_OK {
                    return r;
                }
                k0 = k0 + 1;
            }
            let k = 0;
            while k < n fuel KC_FUEL {
                let ps = kc_sw(8);
                hd_map2(ps, rc + 44 + 32 * k, 20, p1);
                np_u64_32(v, k + 1);
                r = np_sstore(np_a_kc, ps, v);
                if r != NP_OK {
                    return r;
                }
                let es = kc_sw(9);
                kc_add(es, d, k);
                hd_zero(v, 12);                 // the address, canonical
                hd_copy(v + 12, rc + 44 + 32 * k, 20);
                r = np_sstore(np_a_kc, es, v);
                if r != NP_OK {
                    return r;
                }
                k = k + 1;
            }
            np_u64_32(v, n);
            r = np_sstore(np_a_kc, ss, v);
            if r != NP_OK {
                return r;
            }
            k = n;
            while k < old fuel KC_FUEL {
                let ts9 = kc_sw(9);
                kc_add(ts9, d, k);
                r = np_sstore(np_a_kc, ts9, z);
                if r != NP_OK {
                    return r;
                }
                k = k + 1;
            }
        }
        i = i + 1;
    }
    return NP_OK;
}

// key_scopes[ak].is_scoped.write(true).
fn kc_set_scoped() -> u64 {
    let v = kc_sw(5);
    let r = np_sload(np_a_kc, kc_sbase, v);
    if r != NP_OK {
        return r;
    }
    store8(v + 31, 1);
    return np_sstore(np_a_kc, kc_sbase, v);
}

// set_allowed_calls(msg_sender, keyId, scopes at l).
fn kc_set_allowed(caller20: u64, key20: u64, l: u64, end: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    let ks = kc_w(3);
    let v = kc_w(5);
    r = kc_active(caller20, key20, ks, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 20) != 0 && gas_tempo < Fork.T14 {
        return np_rev(KC_E_BAD_KEY_ID);
    }
    let ak = kc_w(14);
    kc_ak(caller20, key20, ak);
    kc_sw(0);
    hd_map(kc_sbase, ak, 32, 2);
    let n = kc_u64w(l);
    if n == 0 {
        return np_rev(KC_E_BAD_SCOPE);
    }
    r = kc_validate_scopes(l, end);
    if r != NP_OK {
        return r;
    }
    let i = 0;
    while i < n fuel KC_FUEL {
        r = kc_upsert(kc_scope(l, end, i));
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    r = kc_set_scoped();
    np_out_len = 0;
    return r;
}



// ---- removeAllowedCalls / getAllowedCalls (T3+) ----------------------------
// Set (storage/types/set.rs) over the slots above: len() = load_checked_len
// (u32), values[i] the packed / full element, positions u32 words.

var kc_r: u64;           // 20 scratch words
var kc_n: u64;           // length of the last kc_vlen

// Calldata and set loops: bounded by the calldata's length or by gas.
const KC_FUEL = 0xffffffffffffffff;
const KC_USE20_MAX = 922337203685477580;   // u64 max / 20

@once @trusted("word k of kc_r, allocated here on first use (nd_alloc(32 * 20)); k <= 19") @span(return, 32) @pre(k <= 19) fn kc_rw(k: u64) -> u64 {
    if kc_r == 0 {
        kc_r = nd_alloc(32 * 20);
    }
    return kc_r + 32 * k;
}

// VecHandler::len of the vector whose length slot is len32 into kc_n.
fn kc_vlen(len32: u64) -> u64 {
    let v = kc_rw(0);
    let r = np_sload(np_a_kc, len32, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 28) == 0 {
        return kc_panic11();                    // load_checked_len: past u32
    }
    kc_n = np_be(v + 28, 4);
    return NP_OK;
}

// TempoPrecompileError::under_overflow(): Panic(0x11).
fn kc_panic11() -> u64 {
    np_rev(0x4e487b71);
    hd_zero(np_out + 4, 32);
    store8(np_out + 35, 0x11);
    np_out_len = 36;
    return NP_REV;
}

// The current value of keychain slot k32 into out32, unmetered: a slot
// this call already read (a set element read again).
fn kc_peek(k32: u64, out32: u64) -> u64 {
    w_to_be(out32, 0, sx_ent(hd_ent(np_a_kc, k32)) + 40);
    return 0;
}

// kc_vget without gas, for an element kc_vget already read.
fn kc_vpeek(len32: u64, i: u64, klen: u64, out: u64) -> u64 {
    let d = kc_rw(16);
    keccak256(len32, 32, d);
    let es = kc_rw(17);
    let v = kc_rw(19);
    if klen == 4 {
        kc_add(es, d, i / 8);
        kc_peek(es, v);
        hd_copy(out, v + 28 - (i % 8) * 4, 4);
        return 0;
    }
    kc_add(es, d, i);
    kc_peek(es, v);
    hd_copy(out, v + 12, 20);
    return 0;
}

// values[i].read() of the set at len32 (klen 4: bytes4 packed eight to a
// word from the right; 20: an address per word) into out (klen bytes).
fn kc_vget(len32: u64, i: u64, klen: u64, out: u64) -> u64 {
    let d = kc_rw(1);
    keccak256(len32, 32, d);
    let es = kc_rw(2);
    let v = kc_rw(3);
    if klen == 4 {
        kc_add(es, d, i / 8);
        let r = np_sload(np_a_kc, es, v);
        if r != NP_OK {
            return r;
        }
        hd_copy(out, v + 28 - (i % 8) * 4, 4);
        return NP_OK;
    }
    kc_add(es, d, i);
    let r2 = np_sload(np_a_kc, es, v);
    if r2 != NP_OK {
        return r2;
    }
    hd_copy(out, v + 12, 20);
    return NP_OK;
}

// SetHandler::delete of the set at len32: every position cleared, then the
// vector (Vec::delete: length re-read, zeroed, data slots zeroed).
fn kc_set_delete(len32: u64, klen: u64) -> u64 {
    let r = kc_vlen(len32);
    if r != NP_OK {
        return r;
    }
    let n = kc_n;
    let p1 = kc_rw(4);
    kc_add(p1, len32, 1);
    let e = kc_rw(5);
    let ps = kc_rw(6);
    let z = kc_rw(7);
    hd_zero(z, 32);
    let i = 0;
    while i < n fuel KC_FUEL {
        r = kc_vget(len32, i, klen, e);
        if r != NP_OK {
            return r;
        }
        hd_map2(ps, e, klen, p1);
        r = np_sstore(np_a_kc, ps, z);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    r = kc_vlen(len32);
    if r != NP_OK {
        return r;
    }
    let n2 = kc_n;
    r = np_sstore(np_a_kc, len32, z);
    if r != NP_OK {
        return r;
    }
    let slots = n2;
    if klen == 4 {
        slots = wadd(n2, 7) / 8;      // n2 < 2^32: no wrap
    }
    let d = kc_rw(8);
    keccak256(len32, 32, d);
    let es = kc_rw(9);
    i = 0;
    while i < slots fuel KC_FUEL {
        kc_add(es, d, i);
        r = np_sstore(np_a_kc, es, z);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// target_scopes[target] base slot (selectors Set) under kc_sbase into ts32.
fn kc_ts_slot(target20: u64, ts32: u64) -> u64 {
    let t3 = kc_rw(10);
    kc_add(t3, kc_sbase, 3);
    hd_map2(ts32, target20, 20, t3);
    return 0;
}

// clear_target_selectors(ak, target): selectors.read(), each selector's
// recipients deleted, then the selectors set deleted.
fn kc_clear_target(target20: u64) -> u64 {
    let ts = kc_rw(11);
    kc_ts_slot(target20, ts);
    let r = kc_vlen(ts);
    if r != NP_OK {
        return r;
    }
    let n = kc_n;
    let sel = kc_rw(18);
    let i = 0;
    while i < n fuel KC_FUEL {
        r = kc_vget(ts, i, 4, sel);             // Set::read
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    let ts2 = kc_rw(12);                        // ts + 2: selector_scopes
    kc_add(ts2, ts, 2);
    let ss = kc_rw(13);
    i = 0;
    while i < n fuel KC_FUEL {
        kc_vpeek(ts, i, 4, sel);
        hd_map2(ss, sel, 4, ts2);
        r = kc_set_delete(ss, 20);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return kc_set_delete(ts, 4);
}

// clear_all_target_scopes under kc_sbase: targets.read() (length, each
// target), clear_target_selectors of each, then targets.delete().
fn kc_clear_all() -> u64 {
    let tl = kc_rw(14);
    kc_add(tl, kc_sbase, 1);
    let r = kc_vlen(tl);
    if r != NP_OK {
        return r;
    }
    let n = kc_n;
    let t = kc_rw(15);
    let i = 0;
    while i < n fuel KC_FUEL {
        r = kc_vget(tl, i, 20, t);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    i = 0;
    while i < n fuel KC_FUEL {
        kc_vpeek(tl, i, 20, t);
        r = kc_clear_target(t);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return kc_set_delete(tl, 20);
}

// remove_allowed_calls(msg_sender, keyId, target).
fn kc_remove_allowed(caller20: u64, key20: u64, target20: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    let ks = kc_w(3);
    let v = kc_w(5);
    r = kc_active(caller20, key20, ks, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 20) != 0 && gas_tempo < Fork.T14 {
        return np_rev(KC_E_BAD_KEY_ID);
    }
    np_out_len = 0;
    let ak = kc_w(14);
    kc_ak(caller20, key20, ak);
    kc_sw(0);
    hd_map(kc_sbase, ak, 32, 2);
    let sv = kc_rw(0);
    r = np_sload(np_a_kc, kc_sbase, sv);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(sv, 32) {
        return NP_OK;                           // not scoped
    }
    // targets.remove(&target): swap-and-pop
    let tl = kc_w(15);
    kc_add(tl, kc_sbase, 1);
    let tp = kc_w(16);
    kc_add(tp, kc_sbase, 2);
    let ps = kc_w(17);
    hd_map2(ps, target20, 20, tp);
    let pv = kc_w(18);
    r = np_sload(np_a_kc, ps, pv);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(pv, 32) {
        return NP_OK;
    }
    let pos = np_be(pv + 28, 4);
    r = kc_vlen(tl);
    if r != NP_OK {
        return r;
    }
    let len = kc_n;
    if len == 0 || pos > len || hd_iszero(pv, 28) == 0 {
        // a broken set invariant (Rust: a debug_assert); unreachable, only
        // this precompile writes these slots
        return np_uns(97);
    }
    if pos == 0 {
        return np_uns(97);      // unreachable: pv is nonzero and its top 28 bytes are zero
    }
    let last = len - 1;
    let d = kc_w(19);
    keccak256(tl, 32, d);
    let es = kc_w(20);
    let lv = kc_w(21);
    if pos - 1 != last {
        kc_add(es, d, last);
        r = np_sload(np_a_kc, es, lv);
        if r != NP_OK {
            return r;
        }
        let lps = kc_w(22);
        hd_map2(lps, lv + 12, 20, tp);
        r = np_sstore(np_a_kc, lps, pv);
        if r != NP_OK {
            return r;
        }
        let lcopy = kc_rw(5);
        hd_zero(lcopy, 12);
        hd_copy(lcopy + 12, lv + 12, 20);
        kc_add(es, d, pos - 1);
        r = np_sstore(np_a_kc, es, lcopy);
        if r != NP_OK {
            return r;
        }
    }
    let z = kc_rw(7);
    hd_zero(z, 32);
    kc_add(es, d, last);
    r = np_sstore(np_a_kc, es, z);
    if r != NP_OK {
        return r;
    }
    np_u64_32(lv, last);
    r = np_sstore(np_a_kc, tl, lv);
    if r != NP_OK {
        return r;
    }
    r = np_sstore(np_a_kc, ps, z);
    if r != NP_OK {
        return r;
    }
    r = kc_clear_target(target20);
    if r == NP_OK {
        np_out_len = 0;
    }
    return r;
}

// get_allowed_calls(account, keyId) -> (bool isScoped, CallScope[] scopes),
// ABI-encoded into np_out as it is read (targets, then per target its
// selectors, then per selector its recipients).
fn kc_get_allowed(acct20: u64, key20: u64) -> u64 {
    let o = np_o();
    hd_zero(o, 96);
    store8(o + 63, 0x40);
    np_out_len = 96;
    if hd_iszero(key20, 20) {
        return NP_OK;                           // (false, [])
    }
    let ks = kc_w(3);
    kc_key_slot(acct20, key20, ks);
    let v = kc_w(5);
    let r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    let expiry = np_be(v + 23, 8);
    if expiry == 0 || load8(v + 21) != 0 || kc_now() >= expiry {
        store8(o + 31, 1);                      // (true, [])
        return NP_OK;
    }
    let ak = kc_w(14);
    kc_ak(acct20, key20, ak);
    kc_sw(0);
    hd_map(kc_sbase, ak, 32, 2);
    let sv = kc_rw(0);
    r = np_sload(np_a_kc, kc_sbase, sv);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(sv, 32) {
        return NP_OK;                           // (false, [])
    }
    store8(o + 31, 1);
    let tl = kc_w(15);
    kc_add(tl, kc_sbase, 1);
    r = kc_vlen(tl);
    if r != NP_OK {
        return r;
    }
    let nt = kc_n;
    let cap = o + NP_OUTCAP;
    let heads = o + 96;
    if heads + 32 * nt > cap {
        // past the 16 MiB output buffer: unreachable, the ~524k words it
        // takes cost far more cold SLOADs than any transaction's gas
        return np_uns(99);
    }
    np_u64_32(o + 64, nt);
    // targets.read(): every target read (metered) first, each taken again
    // unmetered (kc_vpeek) as its scope is written
    let tg = kc_w(18);
    let sel = kc_w(19);
    let i = 0;
    while i < nt fuel KC_FUEL {
        r = kc_vget(tl, i, 20, tg);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    let p = heads + 32 * nt;
    let ts = kc_rw(11);
    let ts2 = kc_w(16);
    let ss = kc_w(17);
    i = 0;
    while i < nt fuel KC_FUEL {
        if p + 96 > cap {
            return np_uns(99);                  // unreachable: see above
        }
        kc_vpeek(tl, i, 20, tg);
        np_u64_32(heads + 32 * i, p - heads);
        hd_zero(p, 12);
        hd_copy(p + 12, tg, 20);
        np_u64_32(p + 32, 0x40);
        kc_ts_slot(tg, ts);
        r = kc_vlen(ts);
        if r != NP_OK {
            return r;
        }
        let m = kc_n;
        np_u64_32(p + 64, m);
        let rh = p + 96;
        if rh + 32 * m > cap {
            return np_uns(99);                  // unreachable: see above
        }
        let j = 0;
        while j < m fuel KC_FUEL {
            r = kc_vget(ts, j, 4, sel);         // selectors.read()
            if r != NP_OK {
                return r;
            }
            j = j + 1;
        }
        kc_add(ts2, ts, 2);
        let q = rh + 32 * m;
        j = 0;
        while j < m fuel KC_FUEL {
            if q + 96 > cap {
                return np_uns(99);              // unreachable: see above
            }
            kc_vpeek(ts, j, 4, sel);
            np_u64_32(rh + 32 * j, q - rh);
            hd_zero(q, 32);
            hd_copy(q, sel, 4);
            np_u64_32(q + 32, 0x40);
            hd_map2(ss, sel, 4, ts2);
            r = kc_vlen(ss);
            if r != NP_OK {
                return r;
            }
            let k = kc_n;
            np_u64_32(q + 64, k);
            if q + 96 + 32 * k > cap {
                return np_uns(99);              // unreachable: see above
            }
            let x = 0;
            while x < k fuel KC_FUEL {
                let w = q + 96 + 32 * x;
                hd_zero(w, 12);
                r = kc_vget(ss, x, 20, w + 12);
                if r != NP_OK {
                    return r;
                }
                x = x + 1;
            }
            q = q + 96 + 32 * k;
            j = j + 1;
        }
        p = q;
        i = i + 1;
    }
    np_out_len = p - o;
    return NP_OK;
}
@legacy;
