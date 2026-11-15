// SPF zone precompiles: AccountKeychain internals TIP-20 and the fee manager
// call (tempo-precompiles account_keychain/mod.rs: authorize_transfer,
// authorize_approve, refund_spending_limit, verify_and_update_spending,
// load_active_key) and the keychain's transient tx context.
//
// Layout (0xAAAAAAAA..): 0 keys[account][key_id] -> AuthorizedKey packed
// {signature_type u8 @0, expiry u64 @1, enforce_limits @9, is_revoked @10,
// is_admin @11}; 1 spending_limits[keccak(account||key_id)][token] ->
// {remaining U256 (slot+0), max u128 @0, period u64 @16, period_end u64 @24
// (slot+1)}; 2 key_scopes; 3 key_authorization_witnesses; transient:
// 4 transaction_key, 5 tx_origin.

var zk_kc: u64;       // ACCOUNT_KEYCHAIN_ADDRESS word
var zk_w: u64;        // scratch words (16)
var zk_b: u64;        // 64 scratch bytes

fn zk_init() -> u64 {
    zk_kc = arena_alloc(32);
    zc_addr3(zk_kc, 0xAAAAAAAA, 0, 0);
    zk_w = arena_alloc(32 * 16);
    zk_b = arena_alloc(64);
    zk_key = arena_alloc(32);
    zk_ss = arena_alloc(160);
    zk_a_init();
    zk_sc_init();
    return 0;
}

fn zk_tw(k: u64) -> u64 {
    return zk_w + 32 * k;
}

// Handler seams (zone EVM lane): set before execution, transient (cleared
// with the tx's transient storage).
fn zpc_keychain_set_tx_key(key_w: u64) -> u64 {
    let s = zk_tw(0);
    w_set64(s, 4);
    return zs_tstore_raw(zk_kc, s, key_w);
}

fn zpc_keychain_set_tx_origin(origin_w: u64) -> u64 {
    let s = zk_tw(0);
    w_set64(s, 5);
    return zs_tstore_raw(zk_kc, s, origin_w);
}

// spending_limit_key(account, key_id) = keccak256(account || key_id).
fn zk_limit_key(d: u64, account: u64, key: u64) -> u64 {
    zc_addr_store(zk_b, account);
    zc_addr_store(zk_b + 20, key);
    return zc_keccak_w(d, zk_b, 40);
}

// d = slot of spending_limits[limit_key][token] (struct base).
fn zk_limit_slot(d: u64, account: u64, key: u64, token: u64) -> u64 {
    let lk = zk_tw(1);
    zk_limit_key(lk, account, key);
    let s1 = zk_tw(2);
    zc_map64(s1, lk, 1);
    return zc_map(d, token, s1);
}

// load_active_key: zk_enforce = enforce_limits on success.
var zk_enforce: u64;

fn zk_load_active(account: u64, key: u64) -> u64 {
    let s1 = zk_tw(3);
    zc_map64(s1, account, 0);
    let s2 = zk_tw(4);
    zc_map(s2, key, s1);
    let v = zk_tw(5);
    let r = zs_sload(zk_kc, s2, v);
    if r != 0 {
        return r;
    }
    let lo = load64(v);
    let sig = lo & 255;
    if sig > 2 {
        return zq_panic(PANIC_ENUM);
    }
    let f = zk_tw(6);
    zc_extract(f, v, 1, 8);
    let expiry = load64(f);
    zc_extract(f, v, 9, 1);
    let enforce = load64(f);
    zc_extract(f, v, 10, 1);
    let revoked = load64(f);
    if revoked != 0 {
        return zq_sel(0xcdf0b34f);       // KeyAlreadyRevoked
    }
    if expiry == 0 {
        return zq_sel(0x5f3f479c);       // KeyNotFound
    }
    if zc_timestamp() >= expiry {
        return zq_sel(0x2572e3a9);       // KeyExpired
    }
    zk_enforce = enforce != 0;
    return 0;
}

// verify_and_update_spending(account, key_id, token, amount).
fn zk_verify_spend(account: u64, key: u64, token: u64, amount: u64) -> u64 {
    if w_is_zero(key) {
        return 0;
    }
    let r = zk_load_active(account, key);
    if r != 0 {
        return r;
    }
    if zk_enforce == 0 {
        return 0;
    }
    let base = zk_tw(7);
    zk_limit_slot(base, account, key, token);
    let rem = zk_tw(8);
    if gas_tempo < TEMPO_T3 {
        let r1 = zs_sload(zk_kc, base, rem);
        if r1 != 0 {
            return r1;
        }
        if w_gt(amount, rem) {
            return zq_sel(0x8a9e71ea);   // SpendingLimitExceeded
        }
        w_sub(rem, rem, amount);
        return zs_sstore(zk_kc, base, rem);
    }
    // struct read: remaining (slot+0), then {max, period, period_end} (slot+1)
    let r2 = zs_sload(zk_kc, base, rem);
    if r2 != 0 {
        return r2;
    }
    let s1 = zk_tw(9);
    zc_add64(s1, base, 1);
    let g = zk_tw(10);
    let r3 = zs_sload(zk_kc, s1, g);
    if r3 != 0 {
        return r3;
    }
    let period = load64(g + 16);
    let pend = load64(g + 24);
    let periodic = period != 0;
    if periodic {
        let allf = zk_tw(11);
        w_zero(allf);
        w_not(allf, allf);
        if gas_tempo >= TEMPO_T7 && w_eq(rem, allf) {
            w_zero(rem);
        }
        let now = zc_timestamp();
        if now >= pend {
            let elapsed = 0;
            if now > pend {
                elapsed = now - pend;
            }
            let pe = elapsed / period;
            if pe != ZC_MAX {
                pe = pe + 1;
            }
            // saturating period * pe, then saturating add
            let adv = ZC_MAX;
            if pe == 0 || period <= ZC_MAX / pe {
                adv = period * pe;
            }
            let ne = ZC_MAX;
            if pend <= ZC_MAX - adv {
                ne = pend + adv;
            }
            w_store4(rem, load64(g), load64(g + 8), 0, 0);   // remaining = max (u128)
            store64(g + 24, ne);
            pend = ne;
        }
    }
    if w_gt(amount, rem) {
        return zq_sel(0x8a9e71ea);
    }
    let nr = zk_tw(12);
    w_sub(nr, rem, amount);
    if periodic {
        let stored = zk_tw(13);
        w_copy(stored, nr);
        if gas_tempo >= TEMPO_T7 && w_is_zero(nr) {
            w_zero(stored);
            w_not(stored, stored);
        }
        let r4 = zs_sstore(zk_kc, base, stored);
        if r4 != 0 {
            return r4;
        }
        let gw = zk_tw(14);
        w_store4(gw, load64(g), load64(g + 8), period, pend);
        let r5 = zk_store_struct_slot(base, 1, gw);
        if r5 != 0 {
            return r5;
        }
    } else {
        let r6 = zs_sstore(zk_kc, base, nr);
        if r6 != 0 {
            return r6;
        }
    }
    // AccessKeySpend(account indexed, publicKey indexed, token indexed, amount, remainingLimit)
    let tb = zc_b;
    zc_be32c(tb, 0xe0815e3aaadddf4d, 0xd75bde97fc060f0c, 0x38afe18e87a169be, 0x86a3f5c28247f192);
    w_to_be(tb, 32, account);
    w_to_be(tb, 64, key);
    w_to_be(tb, 96, token);
    let d = zc_b + 128;
    w_to_be(d, 0, amount);
    w_to_be(d, 32, nr);
    return zs_emit(zk_kc, 4, tb, d, 64);
}

// Reads (metered tload) transaction_key into kd and tx_origin into od;
// returns status. zk_skip = 1 when no limits apply (root key or account != origin).
var zk_skip: u64;

fn zk_ctx(account: u64, kd: u64) -> u64 {
    zk_skip = 1;
    let s = zk_tw(0);
    w_set64(s, 4);
    let r = zs_tload(zk_kc, s, kd);
    if r != 0 {
        return r;
    }
    if w_is_zero(kd) {
        return 0;
    }
    let od = zk_tw(6);
    w_set64(s, 5);
    let r2 = zs_tload(zk_kc, s, od);
    if r2 != 0 {
        return r2;
    }
    if w_eq(account, od) == 0 {
        return 0;
    }
    zk_skip = 0;
    return 0;
}

var zk_key: u64;

// authorize_transfer(account, token, amount).
fn zk_authorize_transfer(account: u64, token: u64, amount: u64) -> u64 {
    let kd = zk_key;
    let r = zk_ctx(account, kd);
    if r != 0 || zk_skip {
        return r;
    }
    return zk_verify_spend(account, kd, token, amount);
}

// authorize_approve(account, token, old, new).
fn zk_authorize_approve(account: u64, token: u64, old: u64, new: u64) -> u64 {
    let kd = zk_key;
    let r = zk_ctx(account, kd);
    if r != 0 || zk_skip {
        return r;
    }
    if w_gt(new, old) == 0 {
        return 0;
    }
    let inc = zk_tw(11);
    w_sub(inc, new, old);
    return zk_verify_spend(account, kd, token, inc);
}

// refund_spending_limit(account, token, amount).
fn zk_refund(account: u64, token: u64, amount: u64) -> u64 {
    let kd = zk_key;
    let r = zk_ctx(account, kd);
    if r != 0 || zk_skip {
        return r;
    }
    let r1 = zk_load_active(account, kd);
    if r1 != 0 {
        if zq_is_system(r1) {
            return r1;
        }
        return 0;
    }
    if zk_enforce == 0 {
        return 0;
    }
    let base = zk_tw(7);
    zk_limit_slot(base, account, kd, token);
    let rem = zk_tw(8);
    let r2 = zs_sload(zk_kc, base, rem);
    if r2 != 0 {
        return r2;
    }
    let allf = zk_tw(11);
    w_zero(allf);
    w_not(allf, allf);
    if gas_tempo < TEMPO_T3 {
        let nr0 = zk_tw(12);
        if w_add_c(nr0, rem, amount) != 0 {
            w_copy(nr0, allf);
        }
        return zs_sstore(zk_kc, base, nr0);
    }
    let s1 = zk_tw(9);
    zc_add64(s1, base, 1);
    let g = zk_tw(10);
    let r3 = zs_sload(zk_kc, s1, g);
    if r3 != 0 {
        return r3;
    }
    let period = load64(g + 16);
    let nr = zk_tw(12);
    if gas_tempo >= TEMPO_T7 && period != 0 && w_eq(rem, allf) {
        w_copy(nr, amount);
    } else if w_add_c(nr, rem, amount) != 0 {
        w_copy(nr, allf);
    }
    let mx = zk_tw(13);
    w_store4(mx, load64(g), load64(g + 8), 0, 0);
    if w_is_zero(mx) == 0 && w_gt(nr, mx) {
        w_copy(nr, mx);
    }
    // struct write: remaining (FULL), then the packed group from zero (T4+)
    let r4 = zs_sstore(zk_kc, base, nr);
    if r4 != 0 {
        return r4;
    }
    let gw = zk_tw(14);
    w_store4(gw, load64(g), load64(g + 8), period, load64(g + 24));
    return zk_store_struct_slot(base, 1, gw);
}

// ---- handler seams: keychain validation and inline key authorization (zevm_kc.tl) ----

var zpc_kc_is_admin: u64;
var zpc_kc_enforce: u64;
var zpc_kc_sig_type: u64;
var zpc_kc_expiry: u64;
var zpc_kc_gas_used: u64;

fn zk_code(r: u64) -> u64 {
    if r == 0 {
        return 0;
    }
    if r == ZQ_OOG {
        return 1;
    }
    if r == ZQ_FATAL {
        return 3;
    }
    return 2;
}

// Reads keys[account][key] (metered) into kw.
fn zk_key_word(account: u64, key: u64, kw: u64) -> u64 {
    let s1 = zk_tw(3);
    zc_map64(s1, account, 0);
    let s2 = zk_tw(4);
    zc_map(s2, key, s1);
    return zs_sload(zk_kc, s2, kw);
}

// validate_keychain_authorization(account, key_id, timestamp, expected sig type or 255):
// 0 ok (zpc_kc_* set), 1 invalid, 2 fatal.
fn zpc_keychain_validate(account_w: u64, key_w: u64, ts: u64, sig_type: u64) -> u64 {
    zc_gas_begin(ZC_MAX, 0);
    zc_credits = 0;
    let kv = zk_tw(5);
    let r = zk_key_word(account_w, key_w, kv);
    if r != 0 {
        return 2;
    }
    let lo = load64(kv);
    let sig = lo & 255;
    if sig > 2 {
        return 1;
    }
    let f = zk_tw(6);
    zc_extract(f, kv, 1, 8);
    let expiry = load64(f);
    zc_extract(f, kv, 9, 1);
    let enf = load64(f) != 0;
    zc_extract(f, kv, 10, 1);
    let rev = load64(f) != 0;
    zc_extract(f, kv, 11, 1);
    let adm = load64(f) != 0;
    if rev || expiry == 0 || ts >= expiry {
        return 1;
    }
    if sig_type != 255 && sig != sig_type {
        return 1;
    }
    zpc_kc_is_admin = adm;
    zpc_kc_enforce = enf;
    zpc_kc_sig_type = sig;
    zpc_kc_expiry = expiry;
    return 0;
}

// authorize_transfer for the same-tx key authorization use: 0 ok, 1 invalid, 2 fatal.
fn zpc_keychain_authorize_transfer(payer_w: u64, token_w: u64, amount_w: u64) -> u64 {
    zc_gas_begin(ZC_MAX, 0);
    zc_credits = 0;
    let r = zk_authorize_transfer(payer_w, token_w, amount_w);
    if r == 0 {
        return 0;
    }
    if r == ZQ_FATAL {
        return 2;
    }
    return 1;
}

// ensure_admin_caller(msg_sender).
fn zk_ensure_admin(sender: u64) -> u64 {
    let s = zk_tw(0);
    w_set64(s, 4);
    let tk = zk_tw(7);
    let r = zs_tload(zk_kc, s, tk);
    if r != 0 {
        return r;
    }
    if w_is_zero(tk) == 0 {
        let ok = 0;
        if gas_tempo >= TEMPO_T6 {
            if w_eq(tk, sender) {
                ok = 1;
            } else {
                let r1 = zk_load_active(sender, tk);
                if r1 != 0 {
                    if zq_is_system(r1) {
                        return r1;
                    }
                } else {
                    let kv = zk_tw(5);
                    let i = sx_slot(zk_kc);
                    let s1 = zk_tw(3);
                    zc_map64(s1, sender, 0);
                    let s2 = zk_tw(4);
                    zc_map(s2, tk, s1);
                    let e = sx_sfind(0, i, s2, 1) - 1;
                    w_copy(kv, sx_ent(e) + 40);
                    let f = zk_tw(6);
                    zc_extract(f, kv, 11, 1);
                    ok = load64(f) != 0;
                }
            }
        }
        if ok == 0 {
            return zq_sel(0x5c427cd9);   // UnauthorizedCaller
        }
    }
    if gas_tempo >= TEMPO_T2 {
        let s5 = zk_tw(0);
        w_set64(s5, 5);
        let og = zk_tw(8);
        let r2 = zs_tload(zk_kc, s5, og);
        if r2 != 0 {
            return r2;
        }
        if w_is_zero(og) || w_eq(og, sender) == 0 {
            return zq_sel(0x5c427cd9);
        }
    }
    return 0;
}

// authorize_key / authorize_admin_key for the tx's key authorization (ztx_ka_*):
// 0 ok, 1 out of gas, 2 invalid tx, 3 fatal; zpc_kc_gas_used.
// T1+ runs it with the handler's reduced gas table (handler.rs: only SSTORE set and warm reads
// are charged; its values are the block's, which a fresh process initializes the table with);
// only T1/T1A meter it against gas_limit and add the gas used.
fn zpc_keychain_authorize(account_w: u64, gas_limit: u64) -> u64 {
    zc_gas_begin(gas_limit, 0);
    zc_credits = 0;
    zc_t1tab = gas_tempo >= TEMPO_T1;
    let r = zk_a_from_ztx();
    if r == 0 {
        r = zk_authorize(account_w);
    }
    zc_t1tab = 0;
    zpc_kc_gas_used = zc_gas_used();
    return zk_code(r);
}

fn zk_authorize(sender: u64) -> u64 {
    let admin = zk_a_admin;
    let key = zk_a_key;
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    if w_is_zero(key) {
        return zq_sel(0xb1eddc82);       // ZeroPublicKey
    }
    if admin && w_eq(key, sender) {
        return zq_sel(0xb0aeb53e);       // InvalidKeyId
    }
    let expiry = ZC_MAX;
    let enforce = 0;
    let any_calls = 1;
    if admin == 0 {
        if zk_a_expiry != 0 || zk_a_src == 1 {
            expiry = zk_a_expiry;        // calldata passes expiry through; a key authorization's None = u64::MAX
        }
        enforce = zk_a_enforce;
        any_calls = zk_a_any_calls;
    }
    if gas_tempo >= TEMPO_T0 && expiry <= zc_timestamp() {
        return zq_sel(0x79955a10);       // ExpiryInPast
    }
    let kv = zk_tw(5);
    let r1 = zk_key_word(sender, key, kv);
    if r1 != 0 {
        return r1;
    }
    if (load64(kv) & 255) > 2 {
        return zq_panic(PANIC_ENUM);
    }
    let f = zk_tw(6);
    zc_extract(f, kv, 1, 8);
    if load64(f) > 0 {
        return zq_sel(0xaa1ba2f8);       // KeyAlreadyExists
    }
    zc_extract(f, kv, 10, 1);
    if load64(f) != 0 {
        return zq_sel(0xcdf0b34f);       // KeyAlreadyRevoked
    }
    if zk_a_type > 2 {
        return zq_sel(0x60cd402d);       // InvalidSignatureType
    }
    let nlim = 0;
    if admin == 0 && enforce {
        nlim = zk_a_nlim;
    }
    let t3 = gas_tempo >= TEMPO_T3;
    let tok = zk_tw(9);
    let amt = zk_tw(10);
    if t3 {
        if enforce {
            let i = 0;
            while i < nlim fuel 4096 {
                zk_a_limit(i, tok, amt);
                let j = 0;
                while j < i fuel 4096 {
                    let t2 = zk_tw(11);
                    zk_a_limit(j, t2, zk_tw(12));
                    if w_eq(t2, tok) {
                        return zq_sel(0x1761dd33);   // InvalidSpendingLimit (duplicate token)
                    }
                    j = j + 1;
                }
                i = i + 1;
            }
        }
        if any_calls && gas_tempo >= TEMPO_T5 && admin == 0 && zk_a_ncalls != 0 {
            return zq_sel(0x457cabe6);
        }
    } else {
        if admin == 0 && zk_a_haslim {
            let i2 = 0;
            while i2 < zk_a_nlim fuel 4096 {
                if zk_a_limit(i2, tok, amt) != 0 {
                    return zq_sel(0x1761dd33);
                }
                i2 = i2 + 1;
            }
        }
        if any_calls == 0 || zk_a_ncalls != 0 {
            return zq_sel(0x457cabe6);   // InvalidCallScope
        }
    }
    if zk_a_haswit {
        let s1 = zk_tw(3);
        zc_map64(s1, sender, 3);
        let s2 = zk_tw(4);
        zc_map(s2, zk_a_wit, s1);
        let wv = zk_tw(11);
        let r2 = zs_sload(zk_kc, s2, wv);
        if r2 != 0 {
            return r2;
        }
        if w_is_zero(wv) == 0 {
            return zq_sel(0xc96f8deb);   // KeyAuthorizationWitnessAlreadyBurned
        }
    }
    // keys[sender][key] = AuthorizedKey (one packed slot; pre-T4 loads it first)
    let s3 = zk_tw(3);
    zc_map64(s3, sender, 0);
    let s4 = zk_tw(4);
    zc_map(s4, key, s3);
    if gas_tempo < TEMPO_T4 {
        let t = zk_tw(11);
        let r3 = zs_sload(zk_kc, s4, t);
        if r3 != 0 {
            return r3;
        }
    }
    let nk = zk_tw(12);
    w_zero(nk);
    let lo = zk_a_type | (expiry << 8);
    let l1 = (expiry >> 56) | (enforce << 8) | (admin << 24);
    w_store4(nk, lo, l1, 0, 0);
    let s5 = zk_tw(4);
    zc_map64(s3, sender, 0);
    zc_map(s5, key, s3);
    let r4 = zs_sstore(zk_kc, s5, nk);
    if r4 != 0 {
        return r4;
    }
    if admin == 0 {
        let lk = zk_tw(13);
        zk_limit_key(lk, sender, key);
        let i3 = 0;
        while i3 < nlim fuel 4096 {
            let period = zk_a_limit(i3, tok, amt);
            let s6 = zk_tw(14);
            zc_map64(s6, lk, 1);
            let base = zk_tw(15);
            zc_map(base, tok, s6);
            if t3 {
                if zc_fits_bits(amt, 128) == 0 {
                    return zq_sel(0x1761dd33);
                }
                let pend = 0;
                if period != 0 {
                    pend = ZC_MAX;
                    if zc_timestamp() <= ZC_MAX - period {
                        pend = zc_timestamp() + period;
                    }
                }
                let r5 = zk_store_struct_slot(base, 0, amt);
                if r5 != 0 {
                    return r5;
                }
                let g = zk_tw(11);
                w_store4(g, load64(amt), load64(amt + 8), period, pend);
                let r6 = zk_store_struct_slot(base, 1, g);
                if r6 != 0 {
                    return r6;
                }
            } else {
                let r7 = zs_sstore(zk_kc, base, amt);
                if r7 != 0 {
                    return r7;
                }
            }
            i3 = i3 + 1;
        }
        if t3 {
            let r8 = zk_replace_calls(lk, any_calls);
            if r8 != 0 {
                return r8;
            }
        }
    }
    let tb = zc_b;
    if zk_a_haswit {
        zc_be32c(tb, 0x1f09d8956d18ea18, 0x5372a3f7f40aca24, 0xbb45f303920c37c5, 0xf0605f4871da41f6);
        w_to_be(tb, 32, sender);
        w_to_be(tb, 64, zk_a_wit);
        let r9 = zs_emit(zk_kc, 3, tb, zc_b + 160, 0);
        if r9 != 0 {
            return r9;
        }
    }
    zc_be32c(tb, 0x7c46af0758d3eca5, 0xe8195833bff1e515, 0x3f6249fc0f2968a8, 0x78fd28544315a03c);
    w_to_be(tb, 32, sender);
    w_to_be(tb, 64, key);
    let d = zc_b + 160;
    let t3w = zk_tw(11);
    w_set64(t3w, zk_a_type);
    w_to_be(d, 0, t3w);
    w_set64(t3w, expiry);
    w_to_be(d, 32, t3w);
    let r10 = zs_emit(zk_kc, 3, tb, d, 64);
    if r10 != 0 {
        return r10;
    }
    if admin {
        zc_be32c(tb, 0x493bc0240c1da6c7, 0x92754dc5247d39ed, 0x76c71c99a43e1677, 0x7538687f8d05e88e);
        w_to_be(tb, 32, sender);
        w_to_be(tb, 64, key);
        return zs_emit(zk_kc, 3, tb, zc_b + 160, 0);
    }
    return 0;
}

// Struct slot store (pre-T4: the slot is loaded first).
fn zk_store_struct_slot(base: u64, k: u64, v: u64) -> u64 {
    let s = zk_ss;
    zc_add64(s, base, k);
    if gas_tempo < TEMPO_T4 && k != 0 {
        let t = zk_ss + 32;
        let r = zs_sload(zk_kc, s, t);
        if r != 0 {
            return r;
        }
    }
    return zs_sstore(zk_kc, s, v);
}

var zk_ss: u64;

// ---- authorize_key parameters (from the tx's key authorization or from calldata) ----

var zk_a_admin: u64;
var zk_a_key: u64;        // word
var zk_a_type: u64;
var zk_a_expiry: u64;     // 0 = None (u64::MAX)
var zk_a_enforce: u64;
var zk_a_haslim: u64;
var zk_a_nlim: u64;
var zk_a_any_calls: u64;
var zk_a_ncalls: u64;
var zk_a_haswit: u64;
var zk_a_wit: u64;        // word
var zk_a_src: u64;        // 0: ztx_ka_limit, 1: calldata (token, amount) tuples at zk_a_lp
var zk_a_lp: u64;
var zk_a_stride: u64;    // 64: (token, amount) legacy tuples, 96: (token, amount, period)

fn zk_a_init() -> u64 {
    zk_a_key = arena_alloc(32);
    zk_a_wit = arena_alloc(32);
    return 0;
}

fn zk_a_from_ztx() -> u64 {
    zk_a_admin = ztx_ka_is_admin;
    w_copy(zk_a_key, ztx_ka_key_id);
    zk_a_type = ztx_ka_key_type;
    zk_a_expiry = ztx_ka_expiry;
    zk_a_enforce = ztx_ka_has_limits;
    zk_a_haslim = ztx_ka_has_limits;
    zk_a_nlim = ztx_ka_limits_n;
    zk_a_any_calls = ztx_ka_has_calls == 0;
    let r = zk_load_ztx_scopes();
    zk_a_ncalls = zk_ns;
    zk_a_haswit = ztx_ka_has_witness;
    w_copy(zk_a_wit, ztx_ka_witness);
    zk_a_src = 0;
    return r;
}

// Limit i: token / amount words, returns the period.
fn zk_a_limit(i: u64, tok: u64, amt: u64) -> u64 {
    if zk_a_src == 0 {
        return ztx_ka_limit(i, tok, amt);
    }
    if zk_a_stride == 96 {
        w_from_be(tok, zk_a_lp, 96 * i, 32);
        zc_clean_addr(tok);
        w_from_be(amt, zk_a_lp, 96 * i + 32, 32);
        return za_u64_raw(zk_a_lp + 96 * i + 64);
    }
    w_from_be(tok, zk_a_lp, 64 * i, 32);
    zc_clean_addr(tok);
    w_from_be(amt, zk_a_lp, 64 * i + 32, 32);
    return 0;
}

// ---- external mutators (AccountKeychain dispatch) ----

fn zk_emit3(sel0: u64, sel1: u64, sel2: u64, sel3: u64, a: u64, b: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, sel0, sel1, sel2, sel3);
    w_to_be(tb, 32, a);
    w_to_be(tb, 64, b);
    return zs_emit(zk_kc, 3, tb, zc_b + 160, 0);
}

// revoke_key(msg_sender, keyId).
fn zk_revoke(sender: u64, key: u64) -> u64 {
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    let kv = zk_tw(5);
    let r1 = zk_key_word(sender, key, kv);
    if r1 != 0 {
        return r1;
    }
    if (load64(kv) & 255) > 2 {
        return zq_panic(PANIC_ENUM);
    }
    let f = zk_tw(6);
    zc_extract(f, kv, 1, 8);
    if load64(f) == 0 {
        return zq_sel(0x5f3f479c);       // KeyNotFound
    }
    let nk = zk_tw(12);
    w_store4(nk, 0, 1 << 16, 0, 0);      // is_revoked (byte 10)
    let r2 = zk_write_key(sender, key, nk);
    if r2 != 0 {
        return r2;
    }
    return zk_emit3(0x14ce4f0c8c129364, 0x36b733974fb13d10, 0xfc13e8c41c06dc8e, 0x19d82001c93d7989, sender, key);
}

// keys[sender][key] = v (packed struct; pre-T4 the slot is loaded first).
fn zk_write_key(sender: u64, key: u64, v: u64) -> u64 {
    let s3 = zk_tw(3);
    zc_map64(s3, sender, 0);
    let s4 = zk_tw(4);
    zc_map(s4, key, s3);
    if gas_tempo < TEMPO_T4 {
        let t = zk_tw(11);
        let r = zs_sload(zk_kc, s4, t);
        if r != 0 {
            return r;
        }
    }
    return zs_sstore(zk_kc, s4, v);
}

// update_spending_limit(msg_sender, keyId, token, newLimit).
fn zk_update_limit(sender: u64, key: u64, tok: u64, nl: u64) -> u64 {
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    let r1 = zk_load_active(sender, key);
    if r1 != 0 {
        return r1;
    }
    let kv = zk_tw(5);
    let i = sx_slot(zk_kc);
    let s1 = zk_tw(3);
    zc_map64(s1, sender, 0);
    let s2 = zk_tw(4);
    zc_map(s2, key, s1);
    let e = sx_sfind(0, i, s2, 1) - 1;
    w_copy(kv, sx_ent(e) + 40);
    let f = zk_tw(6);
    zc_extract(f, kv, 11, 1);
    if load64(f) != 0 {
        return zq_sel(0xb0aeb53e);       // InvalidKeyId (admin key)
    }
    if zk_enforce == 0 {
        // key.enforce_limits = true; struct write of all fields
        let nk = zk_tw(12);
        let ex = zk_tw(13);
        zc_extract(ex, kv, 1, 8);
        let expiry = load64(ex);
        w_store4(nk, (load64(kv) & 255) | (expiry << 8), (expiry >> 56) | (1 << 8), 0, 0);
        let r2 = zk_write_key(sender, key, nk);
        if r2 != 0 {
            return r2;
        }
    }
    let base = zk_tw(15);
    zk_limit_slot(base, sender, key, tok);
    if gas_tempo >= TEMPO_T3 {
        let rem = zk_tw(8);
        let r3 = zs_sload(zk_kc, base, rem);
        if r3 != 0 {
            return r3;
        }
        let s9 = zk_tw(9);
        zc_add64(s9, base, 1);
        let g = zk_tw(10);
        let r4 = zs_sload(zk_kc, s9, g);
        if r4 != 0 {
            return r4;
        }
        if zc_fits_bits(nl, 128) == 0 {
            return zq_sel(0x1761dd33);   // InvalidSpendingLimit
        }
        let r5 = zk_store_struct_slot(base, 0, nl);
        if r5 != 0 {
            return r5;
        }
        let gw = zk_tw(14);
        w_store4(gw, load64(nl), load64(nl + 8), load64(g + 16), load64(g + 24));
        let r6 = zk_store_struct_slot(base, 1, gw);
        if r6 != 0 {
            return r6;
        }
    } else {
        let r7 = zs_sstore(zk_kc, base, nl);
        if r7 != 0 {
            return r7;
        }
    }
    let tb = zc_b;
    zc_be32c(tb, 0x2ed96330c6ac81a9, 0x996d367bd5d4a227, 0xc02b9b3ca4c2b077, 0xcb943abc6342d00d);
    w_to_be(tb, 32, sender);
    w_to_be(tb, 64, key);
    w_to_be(tb, 96, tok);
    let d = zc_b + 160;
    w_to_be(d, 0, nl);
    return zs_emit(zk_kc, 4, tb, d, 32);
}

// burn_key_authorization_witness(msg_sender, witness).
fn zk_burn_witness(sender: u64, wit: u64) -> u64 {
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    let s1 = zk_tw(3);
    zc_map64(s1, sender, 3);
    let s2 = zk_tw(4);
    zc_map(s2, wit, s1);
    let v = zk_tw(11);
    let r1 = zs_sload(zk_kc, s2, v);
    if r1 != 0 {
        return r1;
    }
    if w_is_zero(v) == 0 {
        return zq_sel(0xc96f8deb);       // KeyAuthorizationWitnessAlreadyBurned
    }
    w_set64(v, 1);
    let r2 = zs_sstore(zk_kc, s2, v);
    if r2 != 0 {
        return r2;
    }
    return zk_emit3(0x90c05384a0773712, 0xc636a71fde10916a, 0xbfd2af82c26066b3, 0x3f082119b47786c2, sender, wit);
}

// External keychain mutators reachable on a zone (AccountKeychainRules leaves them unrestricted).
// Returns 0 / a ZQ_* kind, or 1000 when sel is not one of them.
fn zk_call_mut(sel: u64, inp: u64, caller: u64) -> u64 {
    if sel == 0x54063a55 {
        if gas_tempo >= TEMPO_T3 {
            zq_sel(0x5806c0fd);          // LegacyAuthorizeKeySelectorChanged(authorizeKey_1)
            let t = zk_tw(11);
            zc_w4(t, 0x980a602500000000, 0, 0, 0);
            return zq_arg(t);
        }
        // (address keyId, uint8 sigType, uint64 expiry, bool enforce, (address,uint256)[] limits)
        if za_check(ZA_ADDR | (ZA_U8 << 4) | (ZA_U64 << 8) | (ZA_BOOL << 12), 4) != 0 || za_n < 160 {
            return zq_rev_empty();
        }
        let t2 = zk_tw(11);
        if za_strict && za_u64_at(32) > 2 {
            return zq_rev_empty();
        }
        za_head(5);
        let lp = za_tail(0, 128, za_next);
        let c = za_len_at(lp);
        if lp == ZC_MAX || c == ZC_MAX || c > (za_n - lp - 32) / 64 {
            return zq_rev_empty();
        }
        let j = 0;
        while j < c fuel 4096 {
            if za_addr(t2, lp + 32 + 64 * j) != 0 {
                return zq_rev_empty();
            }
            j = j + 1;
        }
        za_next = lp + 32 + 64 * c;
        if za_end_ok() == 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        zk_a_admin = 0;
        za_addr(zk_a_key, 0);
        zk_a_type = za_un(32, 8);
        zk_a_expiry = za_un(64, 64);
        if zk_a_expiry == 0 {
            zk_a_expiry = 0;             // expiry 0 is passed through: ExpiryInPast / exists checks
        }
        zk_a_enforce = za_u64_at(96) != 0;
        zk_a_haslim = 1;
        zk_a_nlim = c;
        zk_a_any_calls = 1;
        zk_a_ncalls = 0;
        zk_a_haswit = 0;
        zk_a_src = 1;
        zk_a_stride = 64;
        zk_a_lp = za_p + lp + 32;
        return zk_authorize_ext(caller);
    }
    if sel == 0x9a424307 {
        if gas_tempo < TEMPO_T6 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_ADDR | (ZA_U8 << 4) | (ZA_B32 << 8), 3) != 0 || (za_strict && za_u64_at(32) > 2) {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        zk_a_admin = 1;
        za_addr(zk_a_key, 0);
        zk_a_type = za_un(32, 8);
        zk_a_expiry = 0;
        zk_a_enforce = 0;
        zk_a_haslim = 0;
        zk_a_nlim = 0;
        zk_a_any_calls = 1;
        zk_a_ncalls = 0;
        zk_a_haswit = 1;
        za_word(zk_a_wit, 64);
        zk_a_src = 1;
        return zk_authorize_ext(caller);
    }
    if sel == 0xcff31c46 {
        if gas_tempo < TEMPO_T5 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_B32, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let w = zk_tw(13);
        za_word(w, 0);
        let r = zk_burn_witness(caller, w);
        if r == 0 {
            zo_reset();
        }
        return r;
    }
    if sel == 0x5ae7ab32 {
        if za_check(ZA_ADDR, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let k = zk_tw(13);
        za_addr(k, 0);
        let r1 = zk_revoke(caller, k);
        if r1 == 0 {
            zo_reset();
        }
        return r1;
    }
    if sel == 0xcbbb4480 {
        if za_check(ZA_ADDR | (ZA_ADDR << 4) | (ZA_U256 << 8), 3) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let k2 = zk_tw(13);
        za_addr(k2, 0);
        let tk = zk_tw(2);
        za_addr(tk, 32);
        let nl = zk_tw(1);
        za_word(nl, 64);
        let tkk = zk_ss + 96;
        w_copy(tkk, tk);
        let nll = zk_ss + 128;
        w_copy(nll, nl);
        let r2 = zk_update_limit(caller, k2, tkk, nll);
        if r2 == 0 {
            zo_reset();
        }
        return r2;
    }
    if (sel == 0x980a6025 && gas_tempo >= TEMPO_T3) || (sel == 0xe3c154d2 && gas_tempo >= TEMPO_T5) {
        return zk_authorize_t3(sel == 0xe3c154d2, caller);
    }
    if sel == 0xf5456703 || sel == 0xf3941811 || sel == 0x0163e7ec {
        if gas_tempo < TEMPO_T3 {
            return zc_unknown_selector(inp);
        }
        let k = zkq(62);
        if sel == 0xf5456703 {
            // setAllowedCalls(address keyId, CallScope[] scopes)
            if za_n < 32 || za_addr(k, 0) != 0 {
                return zq_rev_empty();
            }
            zk_mem = 0;
            if zk_dec_scopes(0, 32, 64) != 0 {
                return zq_rev_empty();
            }
            za_next = zk_dend;
            if za_end_ok() == 0 {
                return zq_rev_empty();
            }
            if zc_static {
                return zc_reject_static();
            }
            let r3 = zk_set_calls(caller, k);
            if r3 == 0 {
                zo_reset();
            }
            return r3;
        }
        if za_check(ZA_ADDR | (ZA_ADDR << 4), 2) != 0 {
            return zq_rev_empty();
        }
        za_addr(k, 0);
        let t3 = zkq(63);
        za_addr(t3, 32);
        if sel == 0x0163e7ec {
            return zk_get_calls(k, t3);    // getAllowedCalls(account, keyId) (view)
        }
        if zc_static {
            return zc_reject_static();
        }
        let r4 = zk_remove_calls(caller, k, t3);
        if r4 == 0 {
            zo_reset();
        }
        return r4;
    }
    if sel == 0xe3c154d2 {
        return zc_unknown_selector(inp);   // authorizeKey with witness before T5
    }
    return 1000;
}

fn zk_authorize_ext(caller: u64) -> u64 {
    let r = zk_authorize(caller);
    if r == 0 {
        zo_reset();
    }
    return r;
}

// authorizeKey(address keyId, uint8 sigType, KeyRestrictions config[, bytes32 witness]) (T3+ / T5+).
// KeyRestrictions = (uint64 expiry, bool enforceLimits, (address,uint256,uint64)[] limits,
// bool allowAnyCalls, (address,(bytes4,address[])[])[] allowedCalls). Non-empty allowedCalls: not ported.
fn zk_authorize_t3(with_wit: u64, caller: u64) -> u64 {
    let nh = 3 + with_wit;
    if za_n < 32 * nh {
        return zq_rev_empty();
    }
    let t = zk_tw(11);
    if za_addr(t, 0) != 0 || za_uint(t, 32, 8) != 0 || (za_strict && za_u64_at(32) > 2) {
        return zq_rev_empty();
    }
    za_head(nh);
    let cp = za_tail(0, 64, za_next);
    if cp == ZC_MAX || za_n - cp < 160 {
        return zq_rev_empty();
    }
    if za_uint(t, cp, 64) != 0 || za_bool(t, cp + 32) != 0 || za_bool(t, cp + 96) != 0 {
        return zq_rev_empty();
    }
    let lp = za_tail(cp, cp + 64, 160);
    let c = za_len_at(lp);
    if lp == ZC_MAX || c == ZC_MAX || c > (za_n - lp - 32) / 96 {
        return zq_rev_empty();
    }
    let j = 0;
    while j < c fuel 4096 {
        let e = lp + 32 + 96 * j;
        if za_addr(t, e) != 0 || za_uint(t, e + 64, 64) != 0 {
            return zq_rev_empty();
        }
        j = j + 1;
    }
    zk_mem = 0;
    if zk_reserve(c, 96) != 0 || zk_dec_scopes(cp, cp + 128, lp + 32 + 96 * c - cp) != 0 {
        return zq_rev_empty();
    }
    let nc = zk_ns;
    za_next = zk_dend;
    if za_end_ok() == 0 {
        return zq_rev_empty();
    }
    if zc_static {
        return zc_reject_static();
    }
    zk_a_admin = 0;
    za_addr(zk_a_key, 0);
    zk_a_type = za_un(32, 8);
    zk_a_expiry = za_un(cp, 64);
    zk_a_enforce = za_u64_at(cp + 32) != 0;
    zk_a_haslim = 1;
    zk_a_nlim = c;
    zk_a_any_calls = za_u64_at(cp + 96) != 0;
    zk_a_ncalls = nc;
    zk_a_haswit = with_wit;
    if with_wit {
        za_word(zk_a_wit, 96);
    }
    zk_a_src = 1;
    zk_a_stride = 96;
    zk_a_lp = za_p + lp + 32;
    return zk_authorize_ext(caller);
}

// ---- prevalidate_keychain_call_scopes (tempo handler.rs:426, T3+, keychain-signed 0x76) ----

// validate_call_scope_for_transaction(user, key, call k of the ztx batch).
fn zk_scope_one(user: u64, key: u64, k: u64) -> u64 {
    if w_is_zero(key) || gas_tempo < TEMPO_T3 {
        return 0;
    }
    if ztx_call_create(k) {
        return zq_sel(0x576b38b4);            // CallNotAllowed
    }
    let tgt = zk_ss + 64;
    w_copy(tgt, ztx_call_to(k));
    let inp = ztx_call_input(k);
    let n = ztx_call_input_len(k);
    let lk = zk_tw(1);
    zk_limit_key(lk, user, key);
    let base = zk_tw(14);
    zc_map64(base, lk, 2);
    let v = zk_tw(11);
    let r = zs_sload(zk_kc, base, v);
    if r != 0 {
        return r;
    }
    if w_is_zero(v) {
        return 0;
    }
    // targets.contains(target): positions mapping at base + 2
    let p = zk_tw(15);
    zc_add64(p, base, 2);
    let s = zk_tw(13);
    zc_map(s, tgt, p);
    let r1 = zs_sload(zk_kc, s, v);
    if r1 != 0 {
        return r1;
    }
    if w_is_zero(v) {
        return zq_sel(0x576b38b4);
    }
    // target_scopes[target] (base + 3): {selectors: Set (len, positions), selector_scopes}
    let tp = zk_tw(15);
    zc_add64(tp, base, 3);
    let ts = zk_tw(12);
    zc_map(ts, tgt, tp);
    let r2 = zs_sload(zk_kc, ts, v);
    if r2 != 0 {
        return r2;
    }
    if zc_fits_bits(v, 32) == 0 {
        return zq_overflow();
    }
    if w_is_zero(v) {
        return 0;
    }
    if n < 4 {
        return zq_sel(0x576b38b4);
    }
    let sw = zk_tw(10);
    w_set64(sw, (load8(inp) << 24) | (load8(inp + 1) << 16) | (load8(inp + 2) << 8) | load8(inp + 3));
    let sp = zk_tw(15);
    zc_add64(sp, ts, 1);
    let s2 = zk_tw(13);
    zc_map(s2, sw, sp);
    let r3 = zs_sload(zk_kc, s2, v);
    if r3 != 0 {
        return r3;
    }
    if w_is_zero(v) {
        return zq_sel(0x576b38b4);
    }
    let sc = zk_tw(15);
    zc_add64(sc, ts, 2);
    let ss = zk_tw(9);
    zc_map(ss, sw, sc);
    let r4 = zs_sload(zk_kc, ss, v);
    if r4 != 0 {
        return r4;
    }
    if zc_fits_bits(v, 32) == 0 {
        return zq_overflow();
    }
    if w_is_zero(v) {
        return 0;
    }
    if n < 36 {
        return zq_sel(0x576b38b4);
    }
    let i = 0;
    while i < 12 fuel 12 {
        if load8(inp + 4 + i) != 0 {
            return zq_sel(0x576b38b4);
        }
        i = i + 1;
    }
    let rc = zk_tw(8);
    w_from_be(rc, inp, 16, 20);
    let rp = zk_tw(15);
    zc_add64(rp, ss, 1);
    let s3 = zk_tw(13);
    zc_map(s3, rc, rp);
    let r5 = zs_sload(zk_kc, s3, v);
    if r5 != 0 {
        return r5;
    }
    if w_is_zero(v) {
        return zq_sel(0x576b38b4);
    }
    return 0;
}

// zpc_keychain_call_scopes(user_w, key_w, gas_limit): 0 ok, 1 revert (zpc_out / zpc_out_len),
// 2 halt (OutOfGas, static), 3 fatal; zpc_kc_gas_used.
fn zpc_keychain_call_scopes(user_w: u64, key_w: u64, gas_limit: u64) -> u64 {
    zc_gas_begin(gas_limit, 0);
    let u = zk_ss + 96;
    w_copy(u, user_w);
    let kk = zk_ss + 128;
    w_copy(kk, key_w);
    let r = 0;
    let k = 0;
    while k < ztx_ncalls fuel 1048576 {
        r = zk_scope_one(u, kk, k);
        if r != 0 {
            break;
        }
        k = k + 1;
    }
    zpc_kc_gas_used = zc_gas_used();
    zpc_out = zc_out;
    zpc_out_len = 0;
    if r == 0 {
        return 0;
    }
    if r == ZQ_REV || r == ZQ_PANIC {
        zc_bcopy(zc_out, zq_buf, zq_len);
        zpc_out_len = zq_len;
        return 1;
    }
    if r == ZQ_FATAL {
        zpc_fatal = zq_fatal;
        return 3;
    }
    return 2;
}

// ---- call scopes (account_keychain/mod.rs: set/remove/get_allowed_calls, replace_allowed_calls,
// clear_all_target_scopes, remove_target_scope, clear_target_selectors, upsert_target_scope,
// validate_call_scopes, validate_call_scope, validate_selector_rules) ----
//
// KeyScope at ks = key_scopes[limit_key] (mapping slot 2): is_scoped (ks), targets Set<Address>
// (len ks+1, values at keccak(ks+1), positions mapping at ks+2), target_scopes mapping (ks+3).
// TargetScope at ts: selectors Set<FixedBytes<4>> (len ts, values packed 8 per slot at keccak(ts),
// positions ts+1), selector_scopes mapping (ts+2). SelectorScope at ss: recipients Set<Address>.
// The scope list being applied lives in the zk_sc / zk_ru / zk_rc tables (from calldata or from
// the tx's key authorization).

const ZK_SC_CAP = 300000;      // 16 MiB ABI decoder memory limit / 56 bytes per decoded tuple
const ZK_RU_CAP = 300000;
const ZK_RC_CAP = 524288;      // 16 MiB / 32
const ZK_MEM_LIMIT = 16777216; // tempo dispatch ABI_DECODER_MEMORY_LIMIT
const ZK_DEDUP_COST = 20;      // T11_DEDUP_PER_ITEM_COST
const ZK_INVALID_SCOPE = 0x457cabe6;

var zk_sc: u64;      // scopes: 48 bytes each (target word, rule count, first rule)
var zk_ru: u64;      // rules: 24 bytes each (selector u32, recipient count, first recipient)
var zk_rc: u64;      // recipient words
var zk_ns: u64;
@capacity(ZK_RU_CAP, drop) var zk_nr: u64;
@capacity(ZK_RC_CAP, drop) var zk_np: u64;
var zk_q: u64;       // scratch words (64)
var zk_dd: u64;      // dedup scratch: 40-byte (word, index) entries
var zk_lv: u64;      // last zk_ld32 value
var zk_mem: u64;     // ABI decoder memory reserved so far
var zk_alen: u64;    // last zk_arr length
var zk_dend: u64;    // strict decoding: end of the last decoded scope list

fn zk_sc_init() -> u64 {
    zk_sc = arena_alloc(48 * ZK_SC_CAP);
    zk_ru = arena_alloc(24 * ZK_RU_CAP);
    zk_rc = arena_alloc(32 * ZK_RC_CAP);
    zk_q = arena_alloc(32 * 64);
    zk_dd = arena_alloc(40 * ZK_RC_CAP);
    return 0;
}

fn zkq(k: u64) -> u64 {
    return zk_q + 32 * k;
}

fn zk_sc_t(i: u64) -> u64 {
    return zk_sc + 48 * i;
}

fn zk_sc_n(i: u64) -> u64 {
    return load64(zk_sc + 48 * i + 32);
}

fn zk_sc_r0(i: u64) -> u64 {
    return load64(zk_sc + 48 * i + 40);
}

fn zk_ru_sel(j: u64) -> u64 {
    return load64(zk_ru + 24 * j);
}

fn zk_ru_n(j: u64) -> u64 {
    return load64(zk_ru + 24 * j + 8);
}

fn zk_ru_p0(j: u64) -> u64 {
    return load64(zk_ru + 24 * j + 16);
}

fn zk_rc_w(k: u64) -> u64 {
    return zk_rc + 32 * k;
}

fn zk_trunc_addr(w: u64) -> u64 {
    store64(w + 24, 0);
    store64(w + 16, load64(w + 16) & 0xffffffff);
    return 0;
}

// load_checked_len / a u32 position: metered SLOAD, zk_lv = value (> u32::MAX: under_overflow).
fn zk_ld32(slot: u64) -> u64 {
    let v = zkq(0);
    let r = zs_sload(zk_kc, slot, v);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(v, 32) == 0 {
        return zq_overflow();
    }
    zk_lv = load64(v);
    return 0;
}

fn zk_st64(slot: u64, val: u64) -> u64 {
    let v = zkq(1);
    w_set64(v, val);
    return zs_sstore(zk_kc, slot, v);
}

// The present value of a slot this call already loaded (warm; no gas).
fn zk_peek(slot: u64, out: u64) -> u64 {
    let e = zs_entry(zk_kc, slot);
    w_copy(out, sx_ent(e) + 40);
    return 0;
}

// key_scopes[keccak(account || key)] slot into ks.
fn zk_ks(ks: u64, account: u64, key: u64) -> u64 {
    let lk = zkq(2);
    zk_limit_key(lk, account, key);
    return zc_map64(ks, lk, 2);
}

// ---- duplicate detection (has_duplicates_metered, and the pre-T11 incremental HashSet) ----

// Index of the first entry equal to an earlier one among the n words loaded by zk_dd_put
// (n when there is none).
fn zk_dd_put(i: u64, w: u64) -> u64 {
    w_copy(zk_dd + 40 * i, w);
    store64(zk_dd + 40 * i + 32, i);
    return 0;
}

fn zk_dd_lt(a: u64, b: u64) -> u64 {
    let pa = zk_dd + 40 * a;
    let pb = zk_dd + 40 * b;
    if w_lt(pa, pb) {
        return 1;
    }
    if w_eq(pa, pb) {
        return load64(pa + 32) < load64(pb + 32);
    }
    return 0;
}

fn zk_dd_swap(a: u64, b: u64) -> u64 {
    let k = 0;
    while k < 5 fuel 5 {
        let x = load64(zk_dd + 40 * a + 8 * k);
        store64(zk_dd + 40 * a + 8 * k, load64(zk_dd + 40 * b + 8 * k));
        store64(zk_dd + 40 * b + 8 * k, x);
        k = k + 1;
    }
    return 0;
}

fn zk_dd_sift(start: u64, end: u64) -> u64 {
    let root = start;
    while 2 * root + 1 < end fuel 64 {
        let c = 2 * root + 1;
        if c + 1 < end && zk_dd_lt(c, c + 1) {
            c = c + 1;
        }
        if zk_dd_lt(root, c) {
            zk_dd_swap(root, c);
            root = c;
        } else {
            break;
        }
    }
    return 0;
}

fn zk_dd_first(n: u64) -> u64 {
    if n < 2 {
        return n;
    }
    let s = n / 2;
    while s > 0 fuel 1048576 {
        s = s - 1;
        zk_dd_sift(s, n);
    }
    let e = n;
    while e > 1 fuel 1048576 {
        e = e - 1;
        zk_dd_swap(0, e);
        zk_dd_sift(0, e);
    }
    // sorted by (word, index): the second entry of each equal run is its first repeat
    let best = n;
    let i = 1;
    while i < n fuel 1048576 {
        if w_eq(zk_dd + 40 * i, zk_dd + 40 * (i - 1)) {
            let idx = load64(zk_dd + 40 * i + 32);
            if idx < best {
                best = idx;
            }
            // skip the rest of this run
            while i + 1 < n && w_eq(zk_dd + 40 * (i + 1), zk_dd + 40 * i) fuel 1048576 {
                i = i + 1;
            }
        }
        i = i + 1;
    }
    return best;
}

fn zk_dedup_gas(n: u64) -> u64 {
    if gas_tempo < TEMPO_T11 {
        return 0;
    }
    if n > ZC_MAX / ZK_DEDUP_COST {
        return ZQ_OOG;
    }
    return zc_use(n * ZK_DEDUP_COST);
}

// ---- validation ----

fn zk_is_constrained(sel: u64) -> u64 {
    return sel == 0xa9059cbb || sel == 0x095ea7b3 || sel == 0x95777d59;
}

// validate_selector_rules(target, rules of scope i).
fn zk_validate_rules(i: u64) -> u64 {
    let sort = gas_tempo >= TEMPO_T11;
    let tgt = zk_sc_t(i);
    let m = zk_sc_n(i);
    let r0 = zk_sc_r0(i);
    let tip = 2;                  // is_tip20 cache: 2 = not computed
    let sw = zkq(40);
    let j = 0;
    while j < m fuel 1048576 {
        w_set64(sw, zk_ru_sel(r0 + j));
        zk_dd_put(j, sw);
        j = j + 1;
    }
    let fd = zk_dd_first(m);
    if sort {
        let rg = zk_dedup_gas(m);
        if rg != 0 {
            return rg;
        }
        if fd < m {
            return zq_sel(ZK_INVALID_SCOPE);
        }
    }
    j = 0;
    while j < m fuel 1048576 {
        if sort == 0 && j == fd {
            return zq_sel(ZK_INVALID_SCOPE);
        }
        let rj = r0 + j;
        let k = zk_ru_n(rj);
        if k != 0 {
            if zk_is_constrained(zk_ru_sel(rj)) == 0 {
                return zq_sel(ZK_INVALID_SCOPE);
            }
            if tip == 2 {
                tip = zt_is_tip20(tgt);
                if gas_tempo < TEMPO_T4 && tip {
                    // TIP20Factory::is_tip20: metered account load, code hash not empty
                    let ri = zs_is_initialized(tgt);
                    if ri >= 256 {
                        return ri >> 8;
                    }
                    tip = ri == 2;
                }
            }
            if tip == 0 {
                return zq_sel(ZK_INVALID_SCOPE);
            }
            let p0 = zk_ru_p0(rj);
            let q = 0;
            while q < k fuel 1048576 {
                if w_is_zero(zk_rc_w(p0 + q)) {
                    return zq_sel(ZK_INVALID_SCOPE);
                }
                q = q + 1;
            }
            let rg2 = zk_dedup_gas(k);
            if rg2 != 0 {
                return rg2;
            }
            q = 0;
            while q < k fuel 1048576 {
                zk_dd_put(q, zk_rc_w(p0 + q));
                q = q + 1;
            }
            if zk_dd_first(k) < k {
                return zq_sel(ZK_INVALID_SCOPE);
            }
        }
        j = j + 1;
    }
    return 0;
}

// validate_call_scope(scope i).
fn zk_validate_scope(i: u64) -> u64 {
    if w_is_zero(zk_sc_t(i)) {
        return zq_sel(ZK_INVALID_SCOPE);
    }
    if zk_sc_n(i) != 0 {
        return zk_validate_rules(i);
    }
    return 0;
}

// validate_call_scopes(all zk_ns scopes).
fn zk_validate_scopes() -> u64 {
    let n = zk_ns;
    let i = 0;
    while i < n fuel 1048576 {
        zk_dd_put(i, zk_sc_t(i));
        i = i + 1;
    }
    let fd = zk_dd_first(n);
    if gas_tempo >= TEMPO_T11 {
        let rg = zk_dedup_gas(n);
        if rg != 0 {
            return rg;
        }
        if fd < n {
            return zq_sel(ZK_INVALID_SCOPE);
        }
        i = 0;
        while i < n fuel 1048576 {
            let r = zk_validate_scope(i);
            if r != 0 {
                return r;
            }
            i = i + 1;
        }
        return 0;
    }
    i = 0;
    while i < n fuel 1048576 {
        if i == fd {
            return zq_sel(ZK_INVALID_SCOPE);
        }
        if gas_tempo >= TEMPO_T4 {
            let r2 = zk_validate_scope(i);
            if r2 != 0 {
                return r2;
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- storage: Set<Address> ----

// SetHandler::delete for a Set<Address> at sb.
fn zk_aset_delete(sb: u64) -> u64 {
    let r = zk_ld32(sb);
    if r != 0 {
        return r;
    }
    let n = zk_lv;
    let ds = zkq(3);
    zc_data_slot(ds, sb);
    let pb = zkq(4);
    zc_add64(pb, sb, 1);
    let i = 0;
    while i < n fuel 4294967296 {
        let es = zkq(5);
        zc_add64(es, ds, i);
        let v = zkq(6);
        let r1 = zs_sload(zk_kc, es, v);
        if r1 != 0 {
            return r1;
        }
        zk_trunc_addr(v);
        let ps = zkq(7);
        zc_map(ps, v, pb);
        let r2 = zk_st64(ps, 0);
        if r2 != 0 {
            return r2;
        }
        i = i + 1;
    }
    // VecHandler::delete: length, clear it, then every element slot
    let r3 = zk_ld32(sb);
    if r3 != 0 {
        return r3;
    }
    let n2 = zk_lv;
    let r4 = zk_st64(sb, 0);
    if r4 != 0 {
        return r4;
    }
    i = 0;
    while i < n2 fuel 4294967296 {
        let es2 = zkq(5);
        zc_add64(es2, ds, i);
        let r5 = zk_st64(es2, 0);
        if r5 != 0 {
            return r5;
        }
        i = i + 1;
    }
    return 0;
}

// SetHandler::insert(value) for a Set<Address> at sb (value word v, clean).
fn zk_aset_insert(sb: u64, v: u64) -> u64 {
    let pb = zkq(4);
    zc_add64(pb, sb, 1);
    let ps = zkq(7);
    zc_map(ps, v, pb);
    let r = zk_ld32(ps);
    if r != 0 {
        return r;
    }
    if zk_lv != 0 {
        return 0;
    }
    let r1 = zk_ld32(sb);
    if r1 != 0 {
        return r1;
    }
    if zk_lv >= 0xffffffff {
        return zq_overflow();           // checked_position
    }
    let r2 = zk_st64(ps, zk_lv + 1);
    if r2 != 0 {
        return r2;
    }
    // VecHandler::push
    let r3 = zk_ld32(sb);
    if r3 != 0 {
        return r3;
    }
    let len = zk_lv;
    if len >= 0xffffffff {
        return zq_fatal_set(81);        // Vec is at max capacity
    }
    let ds = zkq(3);
    zc_data_slot(ds, sb);
    let es = zkq(5);
    zc_add64(es, ds, len);
    let r4 = zs_sstore(zk_kc, es, v);
    if r4 != 0 {
        return r4;
    }
    return zk_st64(sb, len + 1);
}

// SetHandler::write(Set::new_unchecked(recipients of rule j)) at sb.
fn zk_aset_write(sb: u64, j: u64) -> u64 {
    let r = zk_ld32(sb);
    if r != 0 {
        return r;
    }
    let old = zk_lv;
    let ds = zkq(3);
    zc_data_slot(ds, sb);
    let pb = zkq(4);
    zc_add64(pb, sb, 1);
    let i = 0;
    while i < old fuel 4294967296 {
        let es = zkq(5);
        zc_add64(es, ds, i);
        let v = zkq(6);
        let r1 = zs_sload(zk_kc, es, v);
        if r1 != 0 {
            return r1;
        }
        zk_trunc_addr(v);
        let ps = zkq(7);
        zc_map(ps, v, pb);
        let r2 = zk_st64(ps, 0);
        if r2 != 0 {
            return r2;
        }
        i = i + 1;
    }
    let k = zk_ru_n(j);
    let p0 = zk_ru_p0(j);
    i = 0;
    while i < k fuel 4294967296 {
        let w = zk_rc_w(p0 + i);
        let ps2 = zkq(7);
        zc_map(ps2, w, pb);
        let r3 = zk_st64(ps2, i + 1);
        if r3 != 0 {
            return r3;
        }
        let es2 = zkq(5);
        zc_add64(es2, ds, i);
        let r4 = zs_sstore(zk_kc, es2, w);
        if r4 != 0 {
            return r4;
        }
        i = i + 1;
    }
    let r5 = zk_st64(sb, k);
    if r5 != 0 {
        return r5;
    }
    i = k;
    while i < old fuel 4294967296 {
        let es3 = zkq(5);
        zc_add64(es3, ds, i);
        let r6 = zk_st64(es3, 0);
        if r6 != 0 {
            return r6;
        }
        i = i + 1;
    }
    return 0;
}

// ---- storage: target scopes ----

// The packed selector i of the selectors Set whose data starts at ds (metered read).
fn zk_sel_read(ds: u64, i: u64) -> u64 {
    let s = zkq(12);
    zc_add64(s, ds, i / 8);
    let v = zkq(13);
    let r = zs_sload(zk_kc, s, v);
    if r != 0 {
        zk_lv = r;
        return ZC_MAX;
    }
    let f = zkq(14);
    zc_extract(f, v, 4 * (i % 8), 4);
    return load64(f);
}

// The same value again (already loaded by this call).
fn zk_sel_peek(ds: u64, i: u64) -> u64 {
    let s = zkq(12);
    zc_add64(s, ds, i / 8);
    let v = zkq(13);
    zk_peek(s, v);
    let f = zkq(14);
    zc_extract(f, v, 4 * (i % 8), 4);
    return load64(f);
}

// clear_target_selectors(ks, target).
fn zk_clear_sel(ks: u64, tgt: u64) -> u64 {
    let tp = zkq(8);
    zc_add64(tp, ks, 3);
    let ts = zkq(9);
    zc_map(ts, tgt, tp);
    let ds = zkq(10);
    zc_data_slot(ds, ts);
    // selectors.read()
    let r = zk_ld32(ts);
    if r != 0 {
        return r;
    }
    let n = zk_lv;
    let i = 0;
    while i < n fuel 4294967296 {
        if zk_sel_read(ds, i) == ZC_MAX {
            return zk_lv;
        }
        i = i + 1;
    }
    // selector_scopes[selector].recipients.delete()
    let sp = zkq(11);
    zc_add64(sp, ts, 2);
    let sw = zkq(15);
    i = 0;
    while i < n fuel 4294967296 {
        w_set64(sw, zk_sel_peek(ds, i));
        let ss = zkq(16);
        zc_map(ss, sw, sp);
        let r1 = zk_aset_delete(ss);
        if r1 != 0 {
            return r1;
        }
        i = i + 1;
    }
    // selectors.delete(): positions, then the packed vector
    let r2 = zk_ld32(ts);
    if r2 != 0 {
        return r2;
    }
    let n2 = zk_lv;
    let pb = zkq(17);
    zc_add64(pb, ts, 1);
    i = 0;
    while i < n2 fuel 4294967296 {
        let sel = zk_sel_read(ds, i);
        if sel == ZC_MAX {
            return zk_lv;
        }
        w_set64(sw, sel);
        let ps = zkq(16);
        zc_map(ps, sw, pb);
        let r3 = zk_st64(ps, 0);
        if r3 != 0 {
            return r3;
        }
        i = i + 1;
    }
    let r4 = zk_ld32(ts);
    if r4 != 0 {
        return r4;
    }
    let n3 = zk_lv;
    let r5 = zk_st64(ts, 0);
    if r5 != 0 {
        return r5;
    }
    let slots = (n3 + 7) / 8;
    i = 0;
    while i < slots fuel 4294967296 {
        let es = zkq(18);
        zc_add64(es, ds, i);
        let r6 = zk_st64(es, 0);
        if r6 != 0 {
            return r6;
        }
        i = i + 1;
    }
    return 0;
}

// clear_all_target_scopes(ks).
fn zk_clear_all(ks: u64) -> u64 {
    let tb = zkq(20);
    zc_add64(tb, ks, 1);
    let ds = zkq(21);
    zc_data_slot(ds, tb);
    let r = zk_ld32(tb);
    if r != 0 {
        return r;
    }
    let n = zk_lv;
    let i = 0;
    while i < n fuel 4294967296 {
        let es = zkq(22);
        zc_add64(es, ds, i);
        let v = zkq(23);
        let r1 = zs_sload(zk_kc, es, v);
        if r1 != 0 {
            return r1;
        }
        i = i + 1;
    }
    i = 0;
    while i < n fuel 4294967296 {
        let es2 = zkq(22);
        zc_add64(es2, ds, i);
        let t = zkq(23);
        zk_peek(es2, t);
        zk_trunc_addr(t);
        let r2 = zk_clear_sel(ks, t);
        if r2 != 0 {
            return r2;
        }
        i = i + 1;
    }
    return zk_aset_delete(tb);
}

// remove_target_scope(ks, target).
fn zk_remove_target(ks: u64, tgt: u64) -> u64 {
    let tb = zkq(20);
    zc_add64(tb, ks, 1);
    let pb = zkq(21);
    zc_add64(pb, ks, 2);
    let ps = zkq(22);
    zc_map(ps, tgt, pb);
    let r = zk_ld32(ps);
    if r != 0 {
        return r;
    }
    let pos = zk_lv;
    if pos == 0 {
        return 0;
    }
    let r1 = zk_ld32(tb);
    if r1 != 0 {
        return r1;
    }
    let last = zk_lv - 1;
    let idx = pos - 1;
    let ds = zkq(23);
    zc_data_slot(ds, tb);
    if idx != last {
        let ls = zkq(24);
        zc_add64(ls, ds, last);
        let lv = zkq(25);
        let r2 = zs_sload(zk_kc, ls, lv);
        if r2 != 0 {
            return r2;
        }
        zk_trunc_addr(lv);
        let lps = zkq(26);
        zc_map(lps, lv, pb);
        let r3 = zk_st64(lps, pos);
        if r3 != 0 {
            return r3;
        }
        let is = zkq(24);
        zc_add64(is, ds, idx);
        let r4 = zs_sstore(zk_kc, is, lv);
        if r4 != 0 {
            return r4;
        }
    }
    let ls2 = zkq(24);
    zc_add64(ls2, ds, last);
    let r5 = zk_st64(ls2, 0);
    if r5 != 0 {
        return r5;
    }
    let r6 = zk_st64(tb, last);
    if r6 != 0 {
        return r6;
    }
    let ps2 = zkq(22);
    zc_map(ps2, tgt, pb);
    let r7 = zk_st64(ps2, 0);
    if r7 != 0 {
        return r7;
    }
    return zk_clear_sel(ks, tgt);
}

// upsert_target_scope(ks, scope i).
fn zk_upsert(ks: u64, i: u64) -> u64 {
    if gas_tempo < TEMPO_T4 {
        let rv = zk_validate_scope(i);
        if rv != 0 {
            return rv;
        }
    }
    let tgt = zkq(27);
    w_copy(tgt, zk_sc_t(i));
    let tb = zkq(28);
    zc_add64(tb, ks, 1);
    let r = zk_aset_insert(tb, tgt);
    if r != 0 {
        return r;
    }
    let r1 = zk_clear_sel(ks, tgt);
    if r1 != 0 {
        return r1;
    }
    let m = zk_sc_n(i);
    let r0 = zk_sc_r0(i);
    let tp = zkq(29);
    zc_add64(tp, ks, 3);
    let ts = zkq(30);
    zc_map(ts, tgt, tp);
    let pb = zkq(31);
    zc_add64(pb, ts, 1);
    let sp = zkq(32);
    zc_add64(sp, ts, 2);
    let ds = zkq(33);
    zc_data_slot(ds, ts);
    let sw = zkq(34);
    let j = 0;
    while j < m fuel 1048576 {
        let rj = r0 + j;
        let sel = zk_ru_sel(rj);
        w_set64(sw, sel);
        // selectors.insert(selector)
        let ps = zkq(35);
        zc_map(ps, sw, pb);
        let r2 = zk_ld32(ps);
        if r2 != 0 {
            return r2;
        }
        if zk_lv == 0 {
            let r3 = zk_ld32(ts);
            if r3 != 0 {
                return r3;
            }
            if zk_lv >= 0xffffffff {
                return zq_overflow();
            }
            let r4 = zk_st64(ps, zk_lv + 1);
            if r4 != 0 {
                return r4;
            }
            let r5 = zk_ld32(ts);
            if r5 != 0 {
                return r5;
            }
            let len = zk_lv;
            if len >= 0xffffffff / 4 {
                return zq_fatal_set(81);
            }
            // packed element write: read-modify-write of its slot
            let es = zkq(36);
            zc_add64(es, ds, len / 8);
            let cur = zkq(37);
            let r6 = zs_sload(zk_kc, es, cur);
            if r6 != 0 {
                return r6;
            }
            let sv = zkq(38);
            w_set64(sv, sel);
            zc_insert(cur, sv, 4 * (len % 8), 4);
            let r7 = zs_sstore(zk_kc, es, cur);
            if r7 != 0 {
                return r7;
            }
            let r8 = zk_st64(ts, len + 1);
            if r8 != 0 {
                return r8;
            }
        }
        let ss = zkq(39);
        zc_map(ss, sw, sp);
        if zk_ru_n(rj) == 0 {
            if gas_tempo < TEMPO_T4 {
                let r9 = zk_aset_delete(ss);
                if r9 != 0 {
                    return r9;
                }
            }
        } else {
            let r10 = zk_aset_write(ss, rj);
            if r10 != 0 {
                return r10;
            }
        }
        j = j + 1;
    }
    return 0;
}

// replace_allowed_calls(limit_key, None (any_calls) | Some(the zk_ns scopes)).
fn zk_replace_calls(lk: u64, any_calls: u64) -> u64 {
    let ks = zkq(41);
    zc_map64(ks, lk, 2);
    let r = zk_clear_all(ks);
    if r != 0 {
        return r;
    }
    if any_calls {
        return zk_st64(ks, 0);
    }
    let r1 = zk_st64(ks, 1);
    if r1 != 0 {
        return r1;
    }
    if zk_ns == 0 {
        return 0;
    }
    let r2 = zk_validate_scopes();
    if r2 != 0 {
        return r2;
    }
    let i = 0;
    while i < zk_ns fuel 1048576 {
        let r3 = zk_upsert(ks, i);
        if r3 != 0 {
            return r3;
        }
        i = i + 1;
    }
    return 0;
}

// The key row load_active_key just read (warm): is_admin.
fn zk_peek_admin(account: u64, key: u64) -> u64 {
    let s1 = zkq(42);
    zc_map64(s1, account, 0);
    let s2 = zkq(43);
    zc_map(s2, key, s1);
    let kv = zkq(44);
    zk_peek(s2, kv);
    let f = zkq(45);
    zc_extract(f, kv, 11, 1);
    return load64(f) != 0;
}

// set_allowed_calls(msg_sender, keyId, the zk_ns decoded scopes).
fn zk_set_calls(sender: u64, key: u64) -> u64 {
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    let r1 = zk_load_active(sender, key);
    if r1 != 0 {
        return r1;
    }
    if zk_peek_admin(sender, key) {
        return zq_sel(0xb0aeb53e);       // InvalidKeyId
    }
    let ks = zkq(46);
    zk_ks(ks, sender, key);
    if zk_ns == 0 {
        return zq_sel(ZK_INVALID_SCOPE);
    }
    let r2 = zk_validate_scopes();
    if r2 != 0 {
        return r2;
    }
    let i = 0;
    while i < zk_ns fuel 1048576 {
        let r3 = zk_upsert(ks, i);
        if r3 != 0 {
            return r3;
        }
        i = i + 1;
    }
    return zk_st64(ks, 1);
}

// remove_allowed_calls(msg_sender, keyId, target).
fn zk_remove_calls(sender: u64, key: u64, tgt: u64) -> u64 {
    let r = zk_ensure_admin(sender);
    if r != 0 {
        return r;
    }
    let r1 = zk_load_active(sender, key);
    if r1 != 0 {
        return r1;
    }
    if zk_peek_admin(sender, key) {
        return zq_sel(0xb0aeb53e);
    }
    let ks = zkq(46);
    zk_ks(ks, sender, key);
    let v = zkq(47);
    let r2 = zs_sload(zk_kc, ks, v);
    if r2 != 0 {
        return r2;
    }
    if w_is_zero(v) {
        return 0;
    }
    return zk_remove_target(ks, tgt);
}

// get_allowed_calls(account, keyId): ABI-encoded (bool isScoped, CallScope[] scopes) into zc_out.
fn zk_get_calls(account: u64, key: u64) -> u64 {
    zo_reset();
    if w_is_zero(key) {
        zo_u64(0);
        zo_u64(64);
        return zo_u64(0);
    }
    let kv = zkq(48);
    let r = zk_key_word(account, key, kv);
    if r != 0 {
        return r;
    }
    if (load64(kv) & 255) > 2 {
        return zq_panic(PANIC_ENUM);
    }
    let f = zkq(49);
    zc_extract(f, kv, 1, 8);
    let expiry = load64(f);
    zc_extract(f, kv, 10, 1);
    let rev = load64(f) != 0;
    if expiry == 0 || rev || zc_timestamp() >= expiry {
        zo_u64(1);
        zo_u64(64);
        return zo_u64(0);
    }
    let ks = zkq(46);
    zk_ks(ks, account, key);
    let v = zkq(47);
    let r1 = zs_sload(zk_kc, ks, v);
    if r1 != 0 {
        return r1;
    }
    if w_is_zero(v) {
        zo_u64(0);
        zo_u64(64);
        return zo_u64(0);
    }
    // targets.read()
    let tb = zkq(50);
    zc_add64(tb, ks, 1);
    let tds = zkq(51);
    zc_data_slot(tds, tb);
    let r2 = zk_ld32(tb);
    if r2 != 0 {
        return r2;
    }
    let n = zk_lv;
    if n > ZK_SC_CAP {
        return zq_fatal_set(82);
    }
    let i = 0;
    while i < n fuel 4294967296 {
        let es = zkq(52);
        zc_add64(es, tds, i);
        let r3 = zs_sload(zk_kc, es, zk_sc_t(i));
        if r3 != 0 {
            return r3;
        }
        zk_trunc_addr(zk_sc_t(i));
        i = i + 1;
    }
    let tp = zkq(53);
    zc_add64(tp, ks, 3);
    let nr = 0;
    let np = 0;
    i = 0;
    while i < n fuel 4294967296 {
        let ts = zkq(54);
        zc_map(ts, zk_sc_t(i), tp);
        let ds = zkq(55);
        zc_data_slot(ds, ts);
        let r4 = zk_ld32(ts);
        if r4 != 0 {
            return r4;
        }
        let m = zk_lv;
        if nr + m > ZK_RU_CAP {
            return zq_fatal_set(82);
        }
        store64(zk_sc + 48 * i + 32, m);
        store64(zk_sc + 48 * i + 40, nr);
        let j = 0;
        while j < m fuel 4294967296 {
            let sel = zk_sel_read(ds, j);
            if sel == ZC_MAX {
                return zk_lv;
            }
            store64(zk_ru + 24 * (nr + j), sel);
            j = j + 1;
        }
        let sp = zkq(56);
        zc_add64(sp, ts, 2);
        let sw = zkq(57);
        j = 0;
        while j < m fuel 4294967296 {
            let rj = nr + j;
            w_set64(sw, zk_ru_sel(rj));
            let ss = zkq(58);
            zc_map(ss, sw, sp);
            let rds = zkq(59);
            zc_data_slot(rds, ss);
            let r5 = zk_ld32(ss);
            if r5 != 0 {
                return r5;
            }
            let k = zk_lv;
            if np + k > ZK_RC_CAP {
                return zq_fatal_set(82);
            }
            store64(zk_ru + 24 * rj + 8, k);
            store64(zk_ru + 24 * rj + 16, np);
            let q = 0;
            while q < k fuel 4294967296 {
                let es2 = zkq(60);
                zc_add64(es2, rds, q);
                let r6 = zs_sload(zk_kc, es2, zk_rc_w(np + q));
                if r6 != 0 {
                    return r6;
                }
                zk_trunc_addr(zk_rc_w(np + q));
                q = q + 1;
            }
            np = np + k;
            j = j + 1;
        }
        nr = nr + m;
        i = i + 1;
    }
    // encode
    zo_u64(1);
    zo_u64(64);
    zo_u64(n);
    let head = zc_out_len;
    i = 0;
    while i < n fuel 4294967296 {
        zo_u64(0);
        i = i + 1;
    }
    let sw2 = zkq(61);
    i = 0;
    while i < n fuel 4294967296 {
        zo_u64_at(head + 32 * i, zc_out_len - head);
        zo_word(zk_sc_t(i));
        zo_u64(64);
        let m2 = zk_sc_n(i);
        let r02 = zk_sc_r0(i);
        zo_u64(m2);
        let rh = zc_out_len;
        let j2 = 0;
        while j2 < m2 fuel 4294967296 {
            zo_u64(0);
            j2 = j2 + 1;
        }
        j2 = 0;
        while j2 < m2 fuel 4294967296 {
            let rj2 = r02 + j2;
            zo_u64_at(rh + 32 * j2, zc_out_len - rh);
            w_store4(sw2, 0, 0, 0, zk_ru_sel(rj2) << 32);
            zo_word(sw2);
            zo_u64(64);
            let k2 = zk_ru_n(rj2);
            zo_u64(k2);
            let q2 = 0;
            while q2 < k2 fuel 4294967296 {
                zo_word(zk_rc_w(zk_ru_p0(rj2) + q2));
                q2 = q2 + 1;
            }
            j2 = j2 + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- ABI decoding of CallScope[] (alloy-sol-types Decoder: lenient before T11, strict from T11) ----

// Registers len * size bytes against the decoder memory limit: 1 when exceeded.
fn zk_reserve(len: u64, size: u64) -> u64 {
    if len > (ZK_MEM_LIMIT - zk_mem) / size {
        return 1;
    }
    zk_mem = zk_mem + len * size;
    return 0;
}

// DynSeqToken: the offset word at absolute h, relative to the decoder start b (strict: must equal
// ex). Returns the absolute start of the elements (after the length word) and sets zk_alen, or
// ZC_MAX on a decode error. Elements here all have MINIMUM_WORDS 1.
fn zk_arr(b: u64, h: u64, ex: u64) -> u64 {
    let off = za_len_at(h);
    if off == ZC_MAX {
        return ZC_MAX;
    }
    if za_strict && off != ex {
        return ZC_MAX;
    }
    if off > za_n - b {
        return ZC_MAX;
    }
    let a = b + off;
    let len = za_len_at(a);
    if len == ZC_MAX {
        return ZC_MAX;
    }
    if len > (za_n - a - 32) / 32 {
        return ZC_MAX;
    }
    zk_alen = len;
    return a + 32;
}

// Address element word at absolute body position p into d: 0 ok, 1 strict type-check failure.
fn zk_dec_addr(d: u64, p: u64) -> u64 {
    w_from_be(d, za_p, p, 32);
    if zc_is_addr(d) == 0 {
        if za_strict {
            return 1;
        }
        zk_trunc_addr(d);
    }
    return 0;
}

// CallScope[] whose offset word is at absolute h, relative to decoder start b (strict: ex).
// Fills the scope tables; zk_dend = end of its encoding. 0 ok, 1 error.
fn zk_dec_scopes(b: u64, h: u64, ex: u64) -> u64 {
    zk_ns = 0;
    zk_nr = 0;
    zk_np = 0;
    let e = zk_arr(b, h, ex);
    if e == ZC_MAX {
        return 1;
    }
    let n = zk_alen;
    if zk_reserve(n, 56) != 0 || n > ZK_SC_CAP {
        return 1;
    }
    let next = e + 32 * n;
    let i = 0;
    while i < n fuel 1048576 {
        let to = za_len_at(e + 32 * i);
        if to == ZC_MAX || (za_strict && to != next - e) || to > za_n - e {
            return 1;
        }
        let t = e + to;
        if za_n - t < 32 {
            return 1;
        }
        if zk_dec_addr(zk_sc_t(i), t) != 0 {
            return 1;
        }
        let re = zk_arr(t, t + 32, 64);
        if re == ZC_MAX {
            return 1;
        }
        let m = zk_alen;
        if zk_reserve(m, 56) != 0 || zk_nr + m > ZK_RU_CAP {
            return 1;
        }
        store64(zk_sc + 48 * i + 32, m);
        store64(zk_sc + 48 * i + 40, zk_nr);
        let rnext = re + 32 * m;
        let j = 0;
        while j < m && zk_nr < ZK_RU_CAP fuel 1048576 {
            let ro = za_len_at(re + 32 * j);
            if ro == ZC_MAX || (za_strict && ro != rnext - re) || ro > za_n - re {
                return 1;
            }
            let rp = re + ro;
            if za_n - rp < 32 {
                return 1;
            }
            if za_fixed_bytes(rp, 4) != 0 {
                return 1;
            }
            let sp = za_p + rp;
            let sel = (load8(sp) << 24) | (load8(sp + 1) << 16) | (load8(sp + 2) << 8) | load8(sp + 3);
            let pe = zk_arr(rp, rp + 32, 64);
            if pe == ZC_MAX {
                return 1;
            }
            let k = zk_alen;
            if zk_reserve(k, 32) != 0 || zk_np + k > ZK_RC_CAP {
                return 1;
            }
            let rj = zk_nr;
            store64(zk_ru + 24 * rj, sel);
            store64(zk_ru + 24 * rj + 8, k);
            store64(zk_ru + 24 * rj + 16, zk_np);
            let q = 0;
            while q < k && zk_np < ZK_RC_CAP fuel 1048576 {
                if zk_dec_addr(zk_rc_w(zk_np), pe + 32 * q) != 0 {
                    return 1;
                }
                zk_np = zk_np + 1;
                q = q + 1;
            }
            zk_nr = zk_nr + 1;
            rnext = pe + 32 * k;
            j = j + 1;
        }
        next = rnext;
        zk_ns = zk_ns + 1;
        i = i + 1;
    }
    zk_dend = next;
    return 0;
}

// The tx key authorization's allowed_calls into the scope tables.
fn zk_load_ztx_scopes() -> u64 {
    zk_ns = 0;
    zk_nr = 0;
    zk_np = 0;
    if ztx_ka_has_calls == 0 {
        return 0;
    }
    let n = ztx_ka_calls_n;
    if n > ZK_SC_CAP {
        return zq_fatal_set(82);
    }
    let i = 0;
    while i < n && i < ZK_SC_CAP fuel 1048576 {
        let m = ztx_ka_call(i, zk_sc_t(i));
        if zk_nr + m > ZK_RU_CAP {
            return zq_fatal_set(82);
        }
        store64(zk_sc + 48 * i + 32, m);
        store64(zk_sc + 48 * i + 40, zk_nr);
        let j = 0;
        while j < m && zk_nr < ZK_RU_CAP fuel 1048576 {
            let sel = ztx_ka_rule(i, j);
            let k = ztx_ka_rule_nrecip;
            if zk_np + k > ZK_RC_CAP {
                return zq_fatal_set(82);
            }
            let rj = zk_nr;
            store64(zk_ru + 24 * rj, sel);
            store64(zk_ru + 24 * rj + 8, k);
            store64(zk_ru + 24 * rj + 16, zk_np);
            let q = 0;
            while q < k && zk_np < ZK_RC_CAP fuel 1048576 {
                ztx_ka_recipient(i, j, q, zk_rc_w(zk_np));
                zk_np = zk_np + 1;
                q = q + 1;
            }
            zk_nr = zk_nr + 1;
            j = j + 1;
        }
        zk_ns = zk_ns + 1;
        i = i + 1;
    }
    return 0;
}
@legacy;
