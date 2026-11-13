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
// modelled (NP_UNS): non-empty call scopes (authorizeKey with allowedCalls,
// setAllowedCalls, removeAllowedCalls, getAllowedCalls of a scoped key),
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

fn kc_init() -> u64 {
    if kc_inited == 1 {
        return 0;
    }
    kc_inited = 1;
    kc_b = arena_alloc(32 * 24);
    kc_t_revoked = np_c32(0x14ce4f0c8c129364, 0x36b733974fb13d10, 0xfc13e8c41c06dc8e, 0x19d82001c93d7989);
    kc_t_auth = np_c32(0x7c46af0758d3eca5, 0xe8195833bff1e515, 0x3f6249fc0f2968a8, 0x78fd28544315a03c);
    kc_t_admin = np_c32(0x493bc0240c1da6c7, 0x92754dc5247d39ed, 0x76c71c99a43e1677, 0x7538687f8d05e88e);
    kc_t_limit = np_c32(0x2ed96330c6ac81a9, 0x996d367bd5d4a227, 0xc02b9b3ca4c2b077, 0xcb943abc6342d00d);
    kc_t_wit = np_c32(0x1f09d8956d18ea18, 0x5372a3f7f40aca24, 0xbb45f303920c37c5, 0xf0605f4871da41f6);
    kc_t_burn = np_c32(0x90c05384a0773712, 0xc636a71fde10916a, 0xbfd2af82c26066b3, 0x3f082119b47786c2);
    return 0;
}

fn kc_w(k: u64) -> u64 {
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
fn kc_add(d32: u64, a32: u64, k: u64) -> u64 {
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
    if load8(v + 21) != 0 || expiry == 0 || kc_now() >= expiry {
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

// load_active_key(account, key, now): the row into v32 (slot ks32), or the
// revert KeyAlreadyRevoked / KeyNotFound / KeyExpired.
fn kc_active(acct20: u64, key20: u64, ks32: u64, v32: u64) -> u64 {
    kc_key_slot(acct20, key20, ks32);
    let r = np_sload(np_a_kc, ks32, v32);
    if r != NP_OK {
        return r;
    }
    if load8(v32 + 21) != 0 {
        return np_rev(KC_E_REVOKED);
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
    if load8(v + 20) != 0 && gas_tempo < TEMPO_T14 {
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
    if gas_tempo >= TEMPO_T3 {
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

// The u64 of word p, or ~0 when its upper 24 bytes are not zero.
fn kc_u64w(p: u64) -> u64 {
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
    if kc_u64w(c) == 0xffffffffffffffff && hd_iszero(c + 24, 8) == 0 {
        return 0;
    }
    if hd_iszero(c, 24) == 0 || hd_iszero(c + 32, 31) == 0 || load8(c + 63) > 1 || hd_iszero(c + 96, 31) == 0 || load8(c + 127) > 1 {
        return 0;
    }
    let lim = kc_arr(c, end, c + 64, 3);
    if lim == 0 {
        return 0;
    }
    let i = 0;
    while i < kc_len fuel 65536 {
        let e = lim + 32 + 96 * i;
        if hd_iszero(e, 12) == 0 || hd_iszero(e + 64, 24) == 0 {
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
    kc_ka_any = load8(c + 127);
    return c;
}

// authorize_key_internal(msg_sender, keyId, signatureType, expiry,
// enforceLimits, limits / allowedCalls in kc_ka_*, witness, is_admin).
fn kc_authorize(caller20: u64, key20: u64, sigty: u64, expiry: u64, enforce: u64, is_admin: u64) -> u64 {
    let r = kc_admin_caller(caller20);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= TEMPO_T14 {
        return np_uns(93);                      // TIP-1113 parent check
    }
    if hd_iszero(key20, 20) {
        return np_rev(KC_E_ZERO_KEY);
    }
    if is_admin == 1 && hd_eq(key20, caller20, 20) {
        return np_rev(KC_E_BAD_KEY_ID);
    }
    if gas_tempo >= TEMPO_T0 && expiry <= kc_now() {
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
    if sigty >= 3 {
        return np_rev(KC_E_BAD_SIGTYPE);        // try_from / ConfigurableAccount before T14
    }
    let lim = kc_ka_limits;
    let nlim = 0;
    if lim != 0 {
        nlim = np_be(lim + 24, 8);
    }
    let lw = 32 * kc_ka_lw;
    if gas_tempo >= TEMPO_T3 {
        if enforce == 1 {
            let i = 0;
            while i < nlim fuel 65536 {
                let j = i + 1;
                while j < nlim fuel 65536 {
                    if hd_eq(lim + 44 + lw * i, lim + 44 + lw * j, 20) {
                        return np_rev(KC_E_BAD_LIMIT);
                    }
                    j = j + 1;
                }
                i = i + 1;
            }
        }
        if kc_ka_any == 1 {
            if gas_tempo >= TEMPO_T5 && kc_ka_calls != 0 {
                return np_rev(KC_E_BAD_SCOPE);
            }
        } else if kc_ka_calls != 0 {
            return np_uns(94);                  // call scopes
        }
    } else {
        let i2 = 0;
        while i2 < nlim fuel 65536 {
            if kc_ka_lw == 3 && hd_iszero(lim + 32 + lw * i2 + 64, 32) == 0 {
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
            while i3 < nlim fuel 65536 {
                let e = lim + 32 + lw * i3;
                let ls = kc_w(6);
                kc_limit_slot(caller20, key20, e + 12, ls);
                if gas_tempo >= TEMPO_T3 {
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
        if gas_tempo >= TEMPO_T3 {
            // replace_allowed_calls: clear_all_target_scopes (targets.read,
            // targets.delete), then is_scoped.write
            let ak = kc_w(14);
            kc_ak(caller20, key20, ak);
            let base = kc_w(15);
            hd_map(base, ak, 32, 2);
            let tl = kc_w(16);
            kc_add(tl, base, 1);
            let tv = kc_w(17);
            r = np_sload(np_a_kc, tl, tv);
            if r != NP_OK {
                return r;
            }
            if hd_iszero(tv, 32) == 0 {
                return np_uns(95);              // stale scope rows
            }
            r = np_sload(np_a_kc, tl, tv);
            if r != NP_OK {
                return r;
            }
            r = np_sload(np_a_kc, tl, tv);
            if r != NP_OK {
                return r;
            }
            r = np_sstore(np_a_kc, tl, tv);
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
    hd_zero(np_out, 160);
    let expiry = np_be(v + 23, 8);
    let revoked = load8(v + 21) != 0;
    if expiry != 0 && revoked == 0 {
        store8(np_out + 31, load8(v + 31));
        hd_copy(np_out + 44, key20, 20);
        hd_put64be(np_out + 88, expiry);
        store8(np_out + 127, load8(v + 22) != 0);
    }
    store8(np_out + 159, revoked);
    np_out_len = 160;
    return NP_OK;
}

// effective_limit_state(account, keyId, token, now) into np_out (remaining,
// periodEnd).
fn kc_limit_state(acct20: u64, key20: u64, tok20: u64) -> u64 {
    hd_zero(np_out, 64);
    if gas_tempo >= TEMPO_T3 && hd_iszero(key20, 20) {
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
    if gas_tempo >= TEMPO_T3 && now >= expiry {
        return NP_OK;
    }
    let ls = kc_w(6);
    kc_limit_slot(acct20, key20, tok20, ls);
    let rem = kc_w(7);
    r = np_sload(np_a_kc, ls, rem);
    if r != NP_OK {
        return r;
    }
    if gas_tempo < TEMPO_T3 {
        hd_copy(np_out, rem, 32);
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
        hd_copy(np_out, rem, 32);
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
    if gas_tempo >= TEMPO_T7 && sentinel == 1 {
        hd_zero(rem, 32);
    }
    r = np_sload(np_a_kc, ls1, l1);
    if r != NP_OK {
        return r;
    }
    let pend = np_be(l1, 8);
    if now < pend {
        hd_copy(np_out, rem, 32);
        hd_put64be(np_out + 56, pend);
        return NP_OK;
    }
    let elapsed = now - pend;
    let pe = elapsed / period;
    if pe != 0xffffffffffffffff {
        pe = pe + 1;
    }
    let adv = 0xffffffffffffffff;
    if pe <= 0xffffffffffffffff / period {
        adv = period * pe;
    }
    let next = 0xffffffffffffffff;
    if pend <= 0xffffffffffffffff - adv {
        next = pend + adv;
    }
    r = np_sload(np_a_kc, ls1, l1);
    if r != NP_OK {
        return r;
    }
    hd_copy(np_out + 16, l1 + 16, 16);
    hd_put64be(np_out + 56, next);
    return NP_OK;
}

// The fork window of each IAccountKeychain selector: 1 when dispatched now,
// 0 when outside it, 2 when not a selector of it.
fn kc_scheduled(sel: u64) -> u64 {
    let t = gas_tempo;
    if sel == 0x54063a55 || sel == 0x5ae7ab32 || sel == 0xcbbb4480 || sel == 0xbc298553 || sel == 0xb07fbc1a {
        return 1;
    }
    if sel == 0x980a6025 || sel == 0xf5456703 || sel == 0xf3941811 || sel == 0xa7f72cab || sel == 0x0163e7ec {
        return t >= TEMPO_T3;
    }
    if sel == 0xe3c154d2 || sel == 0xcff31c46 || sel == 0x8e6c7e11 {
        return t >= TEMPO_T5;
    }
    if sel == 0x9a424307 {
        return t >= TEMPO_T6 && t < TEMPO_T14;
    }
    if sel == 0x9009a18d {
        return t >= TEMPO_T6;
    }
    if sel == 0x63b4290d {
        return t < TEMPO_T3;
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
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    let isauth = sel == 0x54063a55 || sel == 0x980a6025 || sel == 0xe3c154d2 || sel == 0x9a424307;
    if isauth && gas_tempo >= TEMPO_T11 && gas_tempo < TEMPO_T14 && n >= 68 {
        // rejects_configurable_account_type: signatureType word == 3
        if hd_iszero(inp + 36, 31) && load8(inp + 67) == 3 {
            return np_rev_empty();
        }
    }
    let sch = kc_scheduled(sel);
    if sch != 1 {
        return np_unknown_sel(sel);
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
        if np_need(n, nh) == 0 || np_arg_addr_ok(inp, 0) == 0 || hd_iszero(np_arg(inp, 1), 31) == 0 {
            return np_rev_empty();
        }
        let sigty = load8(np_arg(inp, 1) + 31);
        if gas_tempo >= TEMPO_T11 && sigty > 3 {
            return np_rev_empty();              // strict enum decoding
        }
        let expiry = 0xffffffffffffffff;
        let enforce = 0;
        let is_admin = 0;
        if sel == 0x54063a55 {
            expiry = kc_u64w(np_arg(inp, 2));
            if hd_iszero(np_arg(inp, 2), 24) == 0 || np_arg_bool_ok(inp, 3) == 0 {
                return np_rev_empty();
            }
            enforce = load8(np_arg(inp, 3) + 31);
            let lim = kc_arr(a, end, np_arg(inp, 4), 2);
            if lim == 0 {
                return np_rev_empty();
            }
            let i = 0;
            while i < kc_len fuel 65536 {
                if hd_iszero(lim + 32 + 64 * i, 12) == 0 {
                    return np_rev_empty();
                }
                i = i + 1;
            }
            kc_ka_limits = lim;
            if gas_tempo >= TEMPO_T3 {
                r = np_rev(KC_E_LEGACY_SEL);
                hd_zero(np_out + 4, 32);
                store8(np_out + 4, 0x98);
                store8(np_out + 5, 0x0a);
                store8(np_out + 6, 0x60);
                store8(np_out + 7, 0x25);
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
            enforce = load8(c + 63);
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
        return np_uns(96);                      // getAllowedCalls
    }
    if sel == 0x63b4290d || sel == 0xa7f72cab {
        // getRemainingLimit / getRemainingLimitWithPeriod (account, keyId, token)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 {
            return np_rev_empty();
        }
        if sel == 0x63b4290d && gas_tempo < TEMPO_T2 {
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
    return np_uns(90);                          // setAllowedCalls / removeAllowedCalls
}
