// SPF zone precompiles: ZoneFeeManager (zones zone_fee_manager) and its
// protocol fee hooks (crates/evm/src/fee_manager.rs), NonceManager (+ zone
// NonceRules), StorageCredits (+ StorageCreditsRules), AccountKeychain's
// external views (+ AccountKeychainRules), ReceivePolicyGuard rules and the
// TIP-403 registry's external entry (Tip403Rules admits caller 0 only).
// Entry points marked "not ported" end the block with fatal reason 80 so a
// fixture that reaches them fails loudly instead of diverging silently.

var zf_w: u64;

fn zf_init() -> u64 {
    zf_w = arena_alloc(32 * 16);
    return 0;
}

fn zf_tw(k: u64) -> u64 {
    return zf_w + 32 * k;
}

fn zf_addr(d: u64) -> u64 {
    return zc_addr3(d, 0xfeec0000, 0, 1);
}

// ZoneFeeManager::call: every selector is unknown.
fn zf_call(inp: u64, n: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    return zc_unknown_selector(inp);
}

// Fee hooks run in the tx journal with an unbounded gas tracker, TIP-1060
// accounting off (ProtocolFeeContext::enter / with_read_only_storage_ctx).
fn zf_ctx(is_static: u64) -> u64 {
    zc_gas_begin(ZC_MAX, is_static);
    zc_credits = 0;
    return 0;
}

// resolve_fee_token's default: ZoneFeeManager.default_fee_token (slot 0).
// out_w = address word; 0 ok, else fatal.
fn zpc_fm_default_fee_token(out_w: u64) -> u64 {
    zf_ctx(1);
    let a = zf_tw(0);
    zf_addr(a);
    let r = zs_sload64(a, 0, out_w);
    if r != 0 {
        return 1;
    }
    store64(out_w + 24, 0);
    store64(out_w + 16, load64(out_w + 16) & 0xffffffff);
    return 0;
}

// validate_fee_token: TIP20Token::is_initialized (warms the account). 1 / 0.
fn zpc_tip20_is_initialized(token_w: u64) -> u64 {
    zf_ctx(1);
    let r = zs_is_initialized(token_w);
    if r >= 256 {
        if (r >> 8) == ZQ_FATAL {
            return 2;
        }
        return 0;
    }
    return r - 1;
}

// collect_fee_pre_tx(fee_payer, fee_token, max_amount, beneficiary):
// 0 ok, 1 error (the tx is invalid); state changes of a failed call are reverted.
fn zpc_fm_collect_pre(payer: u64, tok: u64, max_amount: u64, beneficiary: u64) -> u64 {
    zf_ctx(0);
    let snap = jr_n;
    let r = zf_pre(payer, tok, max_amount, beneficiary);
    if r != 0 {
        jr_revert(snap);
        return 1;
    }
    return 0;
}

fn zf_pre(payer: u64, tok: u64, amt: u64, ben: u64) -> u64 {
    if zt_is_tip20(tok) == 0 {
        return zq_sel(0xc1ab6dc1);
    }
    let pid = zf_tw(1);
    let r = zt_policy_id(tok, pid);
    if r != 0 {
        return r;
    }
    let r1 = zp_is_authorized_as(load64(pid), payer, zp_role(ZP_ROLE_SENDER));
    if r1 != 0 {
        return r1;
    }
    if zp_res == 0 {
        return zq_sel(0x54cfe659);
    }
    let r2 = zp_is_authorized_as(load64(pid), ben, zp_role(ZP_ROLE_RECIPIENT));
    if r2 != 0 {
        return r2;
    }
    if zp_res == 0 {
        return zq_sel(0x54cfe659);
    }
    let r3 = zt_paused(tok);
    if r3 != 0 {
        return r3;
    }
    let r4 = zk_authorize_transfer(payer, tok, amt);
    if r4 != 0 {
        return r4;
    }
    let r5 = zt_decrement(tok, payer, amt);
    if r5 != 0 {
        return zq_norm(r5);
    }
    let fm = zf_tw(2);
    zf_addr(fm);
    return zq_norm(zt_increment(tok, fm, amt));
}

// collect_fee_post_tx(fee_payer, actual_spending, refund, fee_token, beneficiary): 0 ok, else 1 (fatal).
fn zpc_fm_collect_post(payer: u64, actual: u64, refund: u64, tok: u64, ben: u64) -> u64 {
    zf_ctx(0);
    zc_minting = 0;
    let r = zf_post(payer, actual, refund, tok, ben);
    zc_minting = 1;
    if r != 0 {
        return 1;
    }
    return 0;
}

fn zf_post(payer: u64, actual: u64, refund: u64, tok: u64, ben: u64) -> u64 {
    if zt_is_tip20(tok) == 0 {
        return zq_sel(0xc1ab6dc1);
    }
    let fm = zf_tw(2);
    zf_addr(fm);
    if w_is_zero(refund) == 0 {
        let r = zk_refund(payer, tok, refund);
        if r != 0 {
            return r;
        }
        let r1 = zq_norm(zt_decrement(tok, fm, refund));
        if r1 != 0 {
            return r1;
        }
        let r2 = zq_norm(zt_increment(tok, payer, refund));
        if r2 != 0 {
            return r2;
        }
    }
    if w_is_zero(actual) == 0 {
        let r3 = zq_norm(zt_decrement(tok, fm, actual));
        if r3 != 0 {
            return r3;
        }
        let r4 = zq_norm(zt_increment(tok, ben, actual));
        if r4 != 0 {
            return r4;
        }
        return zt_emit_transfer(tok, payer, ben, actual);
    }
    return 0;
}

// Handler seam: NonCreditableSlots::initialize(fee_payer, fee_token, keychain_fee_key) / clear.
fn zpc_noncred_set(payer_w: u64, token_w: u64, has_key: u64, key_w: u64) -> u64 {
    zc_nc_on = 1;
    w_copy(zc_nc_payer, payer_w);
    w_copy(zc_nc_token, token_w);
    zc_nc_haskey = has_key;
    zc_map64(zc_nc_s1, payer_w, ZT_SLOT_BAL);
    if has_key {
        w_copy(zc_nc_key, key_w);
        zk_limit_slot(zc_nc_s2, payer_w, key_w, token_w);
    }
    return 0;
}

fn zpc_noncred_clear() -> u64 {
    zc_nc_on = 0;
    zc_nc_haskey = 0;
    w_zero(zc_nc_token);
    return 0;
}

// ---- NonceManager (0x4E4F4E4345..): getNonce(account, nonceKey) ----

fn zn_admit(inp: u64, n: u64, caller: u64) -> u64 {
    if n < 4 || zc_sel(inp) != 0x89535803 {
        return 0;
    }
    za_begin(inp, n);
    if za_check(ZA_ADDR | (ZA_U256 << 4), 2) != 0 {
        return 0;
    }
    let t = zf_tw(3);
    za_addr(t, 0);
    if w_eq(t, caller) {
        return 0;
    }
    return zq_sel(0x82b42900);
}

fn zn_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    if zc_sel(inp) != 0x89535803 {
        return zc_unknown_selector(inp);
    }
    za_begin(inp, n);
    if za_check(ZA_ADDR | (ZA_U256 << 4), 2) != 0 {
        return zq_rev_empty();
    }
    let acct = zf_tw(3);
    za_addr(acct, 0);
    let key = zf_tw(4);
    za_word(key, 32);
    if w_is_zero(key) {
        return zq_sel(0x1bc81ca9);       // ProtocolNonceNotSupported
    }
    let s1 = zf_tw(5);
    zc_map64(s1, acct, 0);
    let s2 = zf_tw(6);
    zc_map(s2, key, s1);
    let a = zf_tw(7);
    zc_addr3(a, 0x4E4F4E43, 0x4500000000000000, 0);
    let v = zf_tw(8);
    let r = zs_sload(a, s2, v);
    if r != 0 {
        return r;
    }
    if w_fits64(v) == 0 {
        return zq_overflow();
    }
    zo_reset();
    return zo_word(v);
}

// ---- StorageCredits (0x1060..) ----

fn zsc_admit(inp: u64, n: u64, caller: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    let sel = zc_sel(inp);
    if sel != 0x70a08231 && sel != 0x13668995 && sel != 0x7865e71f {
        return 0;
    }
    za_begin(inp, n);
    if za_check(ZA_ADDR, 1) != 0 {
        return 0;
    }
    let t = zf_tw(3);
    za_addr(t, 0);
    if w_eq(t, caller) {
        return 0;
    }
    return zq_sel(0x82b42900);
}

fn zsc_addr(d: u64) -> u64 {
    return zc_addr3(d, 0x10600000, 0, 0);
}

fn zsc_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    za_begin(inp, n);
    let a = zf_tw(7);
    zsc_addr(a);
    let v = zf_tw(8);
    if sel == 0x70a08231 || sel == 0x13668995 || sel == 0x7865e71f {
        if za_check(ZA_ADDR, 1) != 0 {
            return zq_rev_empty();
        }
        let acct = zf_tw(3);
        za_addr(acct, 0);
        if sel == 0x70a08231 {
            let r = zs_sload(a, acct, v);
            if r != 0 {
                return r;
            }
            if w_fits64(v) == 0 {
                return zq_overflow();
            }
            zo_reset();
            return zo_word(v);
        }
        let r1 = zs_tload(a, acct, v);
        if r1 != 0 {
            return r1;
        }
        let mode = load64(v) & 255;
        if mode > 2 {
            return zq_sel(0xa0042b17);   // InvalidMode
        }
        zo_reset();
        if sel == 0x13668995 {
            return zo_u64(mode);
        }
        return zo_u64(load64(v + 8));
    }
    if sel == 0x21175b4a || sel == 0xffe295c3 {
        let ty = ZA_U8;
        if sel == 0xffe295c3 {
            ty = ZA_U64;
        }
        if za_check(ty, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let x = za_un(0, 64);
        if sel == 0x21175b4a {
            x = za_un(0, 8);
        }
        if sel == 0x21175b4a && za_strict && x > 2 {
            return zq_rev_empty();       // strict decoding validates the Mode enum
        }
        let mode = 2;
        let budget = x;
        if sel == 0x21175b4a {
            if x > 2 {
                return zq_sel(0xa0042b17);
            }
            mode = x;
            budget = 0;
            if x == 2 {
                budget = ZC_MAX;
            }
        }
        let r2 = zs_tload(a, caller, v);
        if r2 != 0 {
            return r2;
        }
        if (load64(v) & 255) > 2 {
            return zq_sel(0xa0042b17);
        }
        let nv = zf_tw(9);
        w_store4(nv, mode, budget, 0, load64(v + 24));
        let r3 = zs_tstore(a, caller, nv);
        if r3 != 0 {
            return r3;
        }
        zo_reset();
        return 0;
    }
    return zc_unknown_selector(inp);
}

// ---- AccountKeychain: rules and views ----

// Restricted views gated by check_caller(account): getKey, getRemainingLimit,
// getRemainingLimitWithPeriod, getAllowedCalls, isKeyAuthorizationWitnessBurned, isAdminKey.
fn zk_admit(inp: u64, n: u64, caller: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    let sel = zc_sel(inp);
    let types = 0;
    let na = 0;
    if sel == 0xbc298553 || sel == 0x9009a18d || sel == 0x0163e7ec {
        types = ZA_ADDR | (ZA_ADDR << 4);
        na = 2;
    } else if sel == 0x63b4290d || sel == 0xa7f72cab {
        types = ZA_ADDR | (ZA_ADDR << 4) | (ZA_ADDR << 8);
        na = 3;
    } else if sel == 0x8e6c7e11 {
        types = ZA_ADDR | (ZA_B32 << 4);
        na = 2;
    } else {
        return 0;
    }
    za_begin(inp, n);
    if za_check(types, na) != 0 {
        return 0;
    }
    let t = zf_tw(3);
    za_addr(t, 0);
    if w_eq(t, caller) {
        return 0;
    }
    return zq_sel(0x82b42900);
}

// Reads keys[account][key] into zk fields: returns status; zk_kv = raw slot word.
fn zk_read_key(acct: u64, key: u64, out: u64) -> u64 {
    let s1 = zf_tw(10);
    zc_map64(s1, acct, 0);
    let s2 = zf_tw(11);
    zc_map(s2, key, s1);
    let r = zs_sload(zk_kc, s2, out);
    if r != 0 {
        return r;
    }
    if (load64(out) & 255) > 2 {
        return zq_panic(PANIC_ENUM);
    }
    return 0;
}

fn zk_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    za_begin(inp, n);
    if sel == 0xb07fbc1a {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let s = zf_tw(3);
        w_set64(s, 4);
        let v = zf_tw(4);
        let r = zs_tload(zk_kc, s, v);
        if r != 0 {
            return r;
        }
        store64(v + 24, 0);
        store64(v + 16, load64(v + 16) & 0xffffffff);
        zo_reset();
        return zo_word(v);
    }
    if sel == 0xbc298553 {
        if za_check(ZA_ADDR | (ZA_ADDR << 4), 2) != 0 {
            return zq_rev_empty();
        }
        let acct = zf_tw(5);
        za_addr(acct, 0);
        let key = zf_tw(6);
        za_addr(key, 32);
        let kv = zf_tw(7);
        let r1 = zk_read_key(acct, key, kv);
        if r1 != 0 {
            return r1;
        }
        let f = zf_tw(8);
        zc_extract(f, kv, 1, 8);
        let expiry = load64(f);
        zc_extract(f, kv, 9, 1);
        let enf = load64(f) != 0;
        zc_extract(f, kv, 10, 1);
        let rev = load64(f) != 0;
        zo_reset();
        if expiry == 0 || rev {
            zo_u64(0);
            zo_u64(0);
            zo_u64(0);
            zo_u64(0);
            return zo_u64(rev);
        }
        zo_u64(load64(kv) & 255);
        zo_word(key);
        zo_u64(expiry);
        zo_u64(enf);
        return zo_u64(rev);
    }
    if sel == 0x63b4290d || sel == 0xa7f72cab {
        let gated_until_t3 = sel == 0x63b4290d;
        if gated_until_t3 && gas_tempo >= Fork.T3 {
            return zc_unknown_selector(inp);
        }
        if gated_until_t3 == 0 && gas_tempo < Fork.T3 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_ADDR | (ZA_ADDR << 4) | (ZA_ADDR << 8), 3) != 0 {
            return zq_rev_empty();
        }
        return zk_remaining(sel == 0xa7f72cab);
    }
    if sel == 0x8e6c7e11 {
        if gas_tempo < Fork.T5 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_ADDR | (ZA_B32 << 4), 2) != 0 {
            return zq_rev_empty();
        }
        let acct2 = zf_tw(5);
        za_addr(acct2, 0);
        let wit = zf_tw(6);
        za_word(wit, 32);
        let s1 = zf_tw(10);
        zc_map64(s1, acct2, 3);
        let s2 = zf_tw(11);
        zc_map(s2, wit, s1);
        let v2 = zf_tw(7);
        let r2 = zs_sload(zk_kc, s2, v2);
        if r2 != 0 {
            return r2;
        }
        zo_reset();
        return zo_u64(w_is_zero(v2) == 0);
    }
    if sel == 0x9009a18d {
        if gas_tempo < Fork.T6 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_ADDR | (ZA_ADDR << 4), 2) != 0 {
            return zq_rev_empty();
        }
        let acct3 = zf_tw(5);
        za_addr(acct3, 0);
        let key3 = zf_tw(6);
        za_addr(key3, 32);
        zo_reset();
        if w_eq(acct3, key3) {
            return zo_u64(1);
        }
        let r3 = zk_load_active(acct3, key3);
        if r3 != 0 {
            if zq_is_system(r3) {
                return r3;
            }
            return zo_u64(0);
        }
        let kv3 = zf_tw(7);
        let r4 = zk_read_key_nometer(acct3, key3, kv3);
        if r4 != 0 {
            return r4;
        }
        let f3 = zf_tw(8);
        zc_extract(f3, kv3, 11, 1);
        return zo_u64(load64(f3) != 0);
    }
    let rm = zk_call_mut(sel, inp, caller);
    if rm != 1000 {
        return rm;
    }
    return zc_unknown_selector(inp);
}

// The key word load_active_key just read (already warm: same slot, value unchanged).
@grant(rawstate) fn zk_read_key_nometer(acct: u64, key: u64, out: u64) -> u64 {
    let s1 = zf_tw(10);
    zc_map64(s1, acct, 0);
    let s2 = zf_tw(11);
    zc_map(s2, key, s1);
    let i = sx_slot(zk_kc);
    let e = sx_sfind(0, i, s2, 1) - 1;
    w_copy(out, sx_ent(e) + 40);
    return 0;
}

// get_remaining_limit(_with_period) for (account, key, token) at za_*.
fn zk_remaining(with_period: u64) -> u64 {
    let acct = zf_tw(5);
    za_addr(acct, 0);
    let key = zf_tw(6);
    za_addr(key, 32);
    let tok = zf_tw(12);
    za_addr(tok, 64);
    let rem = zf_tw(13);
    w_zero(rem);
    let pend = 0;
    if gas_tempo < Fork.T2 {
        let base0 = zf_tw(14);
        zk_limit_slot(base0, acct, key, tok);
        let r0 = zs_sload(zk_kc, base0, rem);
        if r0 != 0 {
            return r0;
        }
        zo_reset();
        return zo_word(rem);
    }
    if (w_is_zero(key) && gas_tempo >= Fork.T3) == 0 {
        let kv = zf_tw(7);
        let r = zk_read_key(acct, key, kv);
        if r != 0 {
            return r;
        }
        let f = zf_tw(8);
        zc_extract(f, kv, 1, 8);
        let expiry = load64(f);
        zc_extract(f, kv, 10, 1);
        let rev = load64(f) != 0;
        let now = zc_timestamp();
        if rev == 0 && expiry != 0 && (now < expiry || gas_tempo < Fork.T3) {
            let base = zf_tw(14);
            zk_limit_slot(base, acct, key, tok);
            let r1 = zs_sload(zk_kc, base, rem);
            if r1 != 0 {
                return r1;
            }
            if gas_tempo >= Fork.T3 {
                let s1 = zf_tw(15);
                zc_add64(s1, base, 1);
                let g = zf_tw(9);
                let r2 = zs_sload(zk_kc, s1, g);
                if r2 != 0 {
                    return r2;
                }
                let period = load64(g + 16);
                if period != 0 {
                    let allf = zf_tw(10);
                    w_zero(allf);
                    w_not(allf, allf);
                    if gas_tempo >= Fork.T7 && w_eq(rem, allf) {
                        w_zero(rem);
                    }
                    let s2 = zf_tw(15);
                    zc_add64(s2, base, 1);
                    let r3 = zs_sload(zk_kc, s2, g);
                    if r3 != 0 {
                        return r3;
                    }
                    pend = load64(g + 24);
                    if now >= pend {
                        let elapsed = now - pend;
                        let pe = elapsed / period;
                        if pe != ZC_MAX {
                            pe = pe + 1;
                        }
                        let adv = ZC_MAX;
                        if pe == 0 || period <= ZC_MAX / pe {
                            adv = period * pe;
                        }
                        let ne = ZC_MAX;
                        if pend <= ZC_MAX - adv {
                            ne = pend + adv;
                        }
                        let s3 = zf_tw(15);
                        zc_add64(s3, base, 1);
                        let r4 = zs_sload(zk_kc, s3, g);
                        if r4 != 0 {
                            return r4;
                        }
                        w_store4(rem, load64(g), load64(g + 8), 0, 0);
                        pend = ne;
                    }
                }
            }
        }
    }
    zo_reset();
    zo_word(rem);
    if with_period {
        zo_u64(pend);
    }
    return 0;
}

// ---- ReceivePolicyGuard (0xB10C..): TIP-1028 (tempo receive_policy_guard/{mod,dispatch}.rs)
// behind zones' ReceivePolicyGuardRules (crates/precompiles/src/receive_policy_guard.rs) ----
//
// Layout: 0 nonce u64 (alone in its slot), 1 balances[bytes32 receipt key] U256.
// ClaimReceiptV1 is a static 10-word struct (version u8, token, recoveryAuthority, originator,
// recipient, blockedAt u64, blockedNonce u64, blockedReason u8, kind InboundKind, memo); its key
// is the metered keccak of its canonical encoding. Decoding (SolValue::abi_decode) never
// validates: each word keeps its low bytes, an InboundKind other than 0 / 1 is __Invalid (255).

const ZR_CLAIM_SEL = 0xbb1757cf;
const ZR_BALANCE_SEL = 0x78415365;
const ZR_BURN_SEL = 0x96c1264c;

var zr_w: u64;        // 24 scratch words
var zr_rc: u64;       // the current receipt, canonical encoding (320 bytes)
var zr_ev: u64;       // event data (512 bytes)

fn zr_init() -> u64 {
    zr_w = arena_alloc(32 * 24);
    zr_rc = arena_alloc(320);
    zr_ev = arena_alloc(512);
    return 0;
}

fn zr_tw(k: u64) -> u64 {
    return zr_w + 32 * k;
}

fn zr_addr(d: u64) -> u64 {
    return zc_addr3(d, 0xB10C0000, 0, 0);
}

// Field f of zr_rc as a word.
fn zr_field(d: u64, f: u64) -> u64 {
    return w_from_be(d, zr_rc, 32 * f, 32);
}

// ClaimReceiptV1::try_from(bytes p[0..n)) into zr_rc: 0 ok, 1 InvalidReceipt.
fn zr_decode(p: u64, n: u64) -> u64 {
    if n < 320 {
        return 1;
    }
    zc_bzero(zr_rc, 320);
    // version u8, blockedReason u8, kind
    store8(zr_rc + 31, load8(p + 31));
    store8(zr_rc + 7 * 32 + 31, load8(p + 7 * 32 + 31));
    let k = load8(p + 8 * 32 + 31);
    if k > 1 {
        k = 255;
    }
    store8(zr_rc + 8 * 32 + 31, k);
    let f = 1;
    while f < 5 fuel 4 {
        zc_bcopy(zr_rc + 32 * f + 12, p + 32 * f + 12, 20);
        f = f + 1;
    }
    zc_bcopy(zr_rc + 5 * 32 + 24, p + 5 * 32 + 24, 8);
    zc_bcopy(zr_rc + 6 * 32 + 24, p + 6 * 32 + 24, 8);
    zc_bcopy(zr_rc + 9 * 32, p + 9 * 32, 32);
    return 0;
}

// receipt_key (metered keccak) then the balances slot of zr_rc into d.
fn zr_balance_slot(d: u64) -> u64 {
    let key = zr_tw(0);
    let r = zs_keccak_w(key, zr_rc, 320);
    if r != 0 {
        return r;
    }
    zc_map64(d, key, 1);
    return 0;
}

// resolve_receipt's receiver (AddressRegistry::resolve_recipient of the recipient) into
// zr_tw(1) and the recovery mode (0 Originator, 1 Receiver, 2 ThirdParty) as the result in
// zr_mode; errors map to InvalidClaimAddress.
var zr_mode: u64;

fn zr_resolve() -> u64 {
    let rcp = zr_tw(2);
    zr_field(rcp, 4);
    let rv = zr_tw(1);
    let r = zp_resolve(rv, rcp);
    if r != 0 {
        if r == ZQ_FATAL {
            return r;
        }
        return zq_sel(0x1f842a90);       // InvalidClaimAddress
    }
    let rec = zr_tw(3);
    zr_field(rec, 2);
    if w_is_zero(rec) {
        zr_mode = 0;
    } else if w_eq(rec, rv) {
        zr_mode = 1;
    } else {
        zr_mode = 2;
    }
    return 0;
}

// store_blocked(token, originator, to = (receiver, recipient), recovery, amount, reason, kind, 0):
// called by TIP-20 after the funds moved or were minted into the guard.
fn zr_store_blocked(tok: u64, originator: u64, receiver: u64, recipient: u64, recovery: u64, amount: u64, reason: u64, kind: u64) -> u64 {
    let g = zr_tw(4);
    zr_addr(g);
    let slot0 = zr_tw(5);
    w_zero(slot0);
    let nv = zr_tw(6);
    let r = zs_sload(g, slot0, nv);
    if r != 0 {
        return r;
    }
    let nonce = w_low64(nv);
    if nonce < 1 {
        nonce = 1;
    }
    if nonce == ZC_MAX {
        return zq_overflow();
    }
    w_set64(nv, nonce + 1);
    let r1 = zs_sstore(g, slot0, nv);
    if r1 != 0 {
        return r1;
    }
    let at = zc_timestamp();
    zc_bzero(zr_rc, 320);
    store8(zr_rc + 31, 1);
    w_to_be(zr_rc, 32, tok);
    w_to_be(zr_rc, 64, recovery);
    w_to_be(zr_rc, 96, originator);
    w_to_be(zr_rc, 128, recipient);
    zc_be8(zr_rc + 5 * 32 + 24, at);
    zc_be8(zr_rc + 6 * 32 + 24, nonce);
    store8(zr_rc + 7 * 32 + 31, reason);
    store8(zr_rc + 8 * 32 + 31, kind);
    let bs = zr_tw(7);
    let r2 = zr_balance_slot(bs);
    if r2 != 0 {
        return r2;
    }
    let r3 = zs_sstore(g, bs, amount);
    if r3 != 0 {
        return r3;
    }
    // TransferBlocked(token, receiver, blockedNonce indexed; amount, receiptVersion, receipt)
    let tb = zc_b;
    zc_be32c(tb, 0x361d86e46fd139dc, 0x3eac4148f16b5359, 0x7f0f8ddd9aba772a, 0xae0034bda5531b1c);
    w_to_be(tb, 32, tok);
    w_to_be(tb, 64, receiver);
    zc_bzero(tb + 96, 32);
    zc_be8(tb + 120, nonce);
    let d = zr_ev;
    zc_bzero(d, 128);
    w_to_be(d, 0, amount);
    store8(d + 63, 1);
    store8(d + 95, 0x60);
    store8(d + 126, 1);
    store8(d + 127, 0x40);               // 320
    zc_bcopy(d + 128, zr_rc, 320);
    return zs_emit(g, 4, tb, d, 448);
}

// validate_inbound_or_block's diversion (TIP-20 zt_tgt / zt_orig / zt_virt hold the
// recipient): moves (mint_ts == 0) or mints the amount into the guard, then store_blocked.
fn zr_divert(tok: u64, originator: u64, amount: u64, mint_ts: u64, reason: u64, recovery: u64) -> u64 {
    let rcv = zr_tw(8);
    let rcp = zr_tw(9);
    let rec = zr_tw(10);
    let amt = zr_tw(11);
    let org = zr_tw(12);
    w_copy(rcv, zt_tgt);
    w_copy(rcp, zt_tgt);
    if zt_virt {
        w_copy(rcp, zt_orig);
    }
    w_copy(rec, recovery);
    w_copy(amt, amount);
    w_copy(org, originator);
    zr_addr(zt_tgt);
    zr_addr(zt_orig);
    zt_virt = 0;
    let kind = 0;
    if mint_ts != 0 {
        let r = zt_mint_to(tok, mint_ts, amt);
        if r != 0 {
            return r;
        }
        let g = zr_tw(13);
        zr_addr(g);
        let r1 = zt_emit_mint(tok, g, amt);
        if r1 != 0 {
            return r1;
        }
        kind = 1;
    } else {
        let r2 = zt__transfer(tok, org, amt);
        if r2 != 0 {
            return r2;
        }
    }
    let r3 = zr_store_blocked(tok, org, rcv, rcp, rec, amt, reason, kind);
    if r3 != 0 {
        return r3;
    }
    zt_blocked = 1;
    return 0;
}

// ReceivePolicyGuardRules::admit: balanceOf(bytes) only for the receipt's originator, recovery
// authority or resolved receiver; undecodable calldata or receipts continue to the dispatch.
fn zr_admit(inp: u64, n: u64, caller: u64) -> u64 {
    if n < 4 || zc_sel(inp) != ZR_BALANCE_SEL {
        return 0;
    }
    za_begin(inp, n);
    if zr_dec_args(0) != 0 {
        return 0;
    }
    if zr_decode(za_bp, za_bl) != 0 {
        return 0;
    }
    let a = zr_tw(14);
    zr_field(a, 3);
    if w_eq(caller, a) {
        return 0;
    }
    zr_field(a, 2);
    if w_is_zero(a) == 0 && w_eq(caller, a) {
        return 0;
    }
    zr_field(a, 4);
    let rv = zr_tw(15);
    let r = zp_resolve(rv, a);
    if r != 0 {
        return r;
    }
    if w_eq(caller, rv) {
        return 0;
    }
    return zq_sel(0x82b42900);           // Unauthorized
}

// Decodes (bytes) (with_addr 0) or (address, bytes) (with_addr 1): the bytes in za_bp / za_bl,
// the address in zr_tw(16). 0 ok, 1 decode error.
fn zr_dec_args(with_addr: u64) -> u64 {
    let nh = 1 + with_addr;
    if za_n < 32 * nh {
        return 1;
    }
    za_head(nh);
    if with_addr {
        if za_addr(zr_tw(16), 0) != 0 {
            return 1;
        }
    }
    if za_arg_bytes(with_addr) != 0 {
        return 1;
    }
    if za_end_ok() == 0 {
        return 1;
    }
    return 0;
}

fn zr_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    if sel != ZR_BALANCE_SEL && sel != ZR_CLAIM_SEL && sel != ZR_BURN_SEL {
        return zc_unknown_selector(inp);
    }
    za_begin(inp, n);
    let with_addr = sel == ZR_CLAIM_SEL;
    if zr_dec_args(with_addr) != 0 {
        return zq_rev_empty();
    }
    if sel != ZR_BALANCE_SEL && zc_static {
        return zc_reject_static();
    }
    let bp = za_bp;
    let bl = za_bl;
    if sel == ZR_BALANCE_SEL {
        if zr_decode(bp, bl) != 0 {
            return zq_sel(0xc0098aac);   // InvalidReceipt
        }
        let bs = zr_tw(7);
        let r = zr_balance_slot(bs);
        if r != 0 {
            return r;
        }
        let g = zr_tw(4);
        zr_addr(g);
        let v = zr_tw(6);
        let r1 = zs_sload(g, bs, v);
        if r1 != 0 {
            return r1;
        }
        zo_reset();
        return zo_word(v);
    }
    if sel == ZR_CLAIM_SEL {
        return zr_claim(caller, zr_tw(16), bp, bl);
    }
    return zr_burn(caller, bp, bl);
}

// Reads balances[key(zr_rc)] into zr_tw(6) (slot in zr_tw(7)): InvalidReceipt when zero.
fn zr_amount() -> u64 {
    let bs = zr_tw(7);
    let r = zr_balance_slot(bs);
    if r != 0 {
        return r;
    }
    let g = zr_tw(4);
    zr_addr(g);
    let v = zr_tw(6);
    let r1 = zs_sload(g, bs, v);
    if r1 != 0 {
        return r1;
    }
    if w_is_zero(v) {
        return zq_sel(0xc0098aac);       // InvalidReceipt
    }
    return 0;
}

fn zr_clear_balance() -> u64 {
    let g = zr_tw(4);
    zr_addr(g);
    let z = zr_tw(17);
    w_zero(z);
    return zs_sstore(g, zr_tw(7), z);
}

// Event data words shared by ReceiptClaimed / ReceiptBurned: blockedAt, receiptVersion,
// originator, recipient, recoveryAuthority, caller at zr_ev[0..192).
fn zr_event_head(caller: u64) -> u64 {
    let d = zr_ev;
    zc_bzero(d, 64);
    zc_bcopy(d, zr_rc + 5 * 32, 32);
    zc_bcopy(d + 32, zr_rc, 32);
    zc_bcopy(d + 64, zr_rc + 96, 32);
    zc_bcopy(d + 96, zr_rc + 128, 32);
    zc_bcopy(d + 128, zr_rc + 64, 32);
    w_to_be(d, 160, caller);
    return 0;
}

// Topics token, receiver, blockedNonce after the signature at zc_b.
fn zr_event_topics(receiver: u64) -> u64 {
    let tb = zc_b;
    zc_bcopy(tb + 32, zr_rc + 32, 32);
    w_to_be(tb, 64, receiver);
    zc_bcopy(tb + 96, zr_rc + 6 * 32, 32);
    return 0;
}

// TIP20Token::from_address(token of zr_rc) into d: InvalidToken without the TIP-20 prefix.
fn zr_token(d: u64) -> u64 {
    zr_field(d, 1);
    if zt_is_tip20(d) == 0 {
        return zq_sel(0xc1ab6dc1);       // InvalidToken
    }
    return 0;
}

// claim(msg_sender, to, receipt).
fn zr_claim(caller: u64, to: u64, bp: u64, bl: u64) -> u64 {
    let tow = zr_tw(18);
    w_copy(tow, to);
    if zc_addr_eq3(tow, 0xB10C0000, 0, 0) {
        return zq_sel(0x1f842a90);       // InvalidClaimAddress
    }
    if zr_decode(bp, bl) != 0 {
        return zq_sel(0xc0098aac);
    }
    let r = zr_resolve();
    if r != 0 {
        return r;
    }
    let mode = zr_mode;
    let auth = zr_tw(19);
    if mode == 0 {
        zr_field(auth, 3);
    } else {
        zr_field(auth, 2);
    }
    if w_eq(auth, caller) == 0 {
        return zq_sel(0x5c4aa7dc);       // UnauthorizedClaimer
    }
    let r1 = zr_amount();
    if r1 != 0 {
        return r1;
    }
    let amt = zr_tw(20);
    w_copy(amt, zr_tw(6));
    let rcv = zr_tw(21);
    w_copy(rcv, zr_tw(1));
    let r2 = zr_clear_balance();
    if r2 != 0 {
        return r2;
    }
    let tok = zr_tw(22);
    let r3 = zr_token(tok);
    if r3 != 0 {
        return r3;
    }
    let org = zr_tw(23);
    zr_field(org, 3);
    let r4 = zr_release(tok, org, rcv, tow, amt, mode, auth);
    if r4 != 0 {
        return r4;
    }
    zr_event_head(caller);
    w_to_be(zr_ev, 192, tow);
    w_to_be(zr_ev, 224, amt);
    let tb = zc_b;
    zc_be32c(tb, 0xdfa88f3774430fdb, 0x1d282219332a6632, 0x36ccc8035ba8b9e0, 0xdf856b374a5db085);
    zr_event_topics(rcv);
    let g = zr_tw(4);
    zr_addr(g);
    let r5 = zs_emit(g, 4, tb, zr_ev, 256);
    if r5 != 0 {
        return r5;
    }
    zo_reset();
    return 0;
}

// TIP20Token::release_blocked_funds(originator, receiver, to, amount, mode, authority).
fn zr_release(tok: u64, org: u64, rcv: u64, to: u64, amt: u64, mode: u64, auth: u64) -> u64 {
    let r = zt_paused(tok);
    if r != 0 {
        return r;
    }
    let r1 = zt_resolve(to);
    if r1 != 0 {
        return r1;
    }
    let r2 = zt_validate_recipient();
    if r2 != 0 {
        return r2;
    }
    if mode == 0 || w_eq(to, rcv) == 0 {
        let subj = org;
        if mode != 0 {
            subj = rcv;
        }
        let dst = zr_tw(13);
        w_copy(dst, zt_tgt);
        let r3 = zt_transfer_authorized(tok, subj, dst);
        if r3 != 0 {
            return r3;
        }
        let r4 = zp_check_receive(tok, subj, dst);
        if r4 != 0 {
            return r4;
        }
        if zp_res != 0 {
            return zq_sel(0x54cfe659);   // PolicyForbids
        }
        if mode != 2 {
            let r5 = zk_authorize_transfer(auth, tok, amt);
            if r5 != 0 {
                return r5;
            }
        }
    } else {
        let r6 = zt_authorized(tok, zt_tgt, zp_role(ZP_ROLE_RECIPIENT));
        if r6 != 0 {
            return r6;
        }
    }
    let g = zr_tw(14);
    zr_addr(g);
    let r7 = zt__transfer(tok, g, amt);
    if r7 != 0 {
        return r7;
    }
    return zt_emit_hop(tok, amt);
}

// burn_blocked_receipt(msg_sender, receipt).
fn zr_burn(caller: u64, bp: u64, bl: u64) -> u64 {
    if zr_decode(bp, bl) != 0 {
        return zq_sel(0xc0098aac);
    }
    let r = zr_resolve();
    if r != 0 {
        return r;
    }
    let mode = zr_mode;
    let r1 = zr_amount();
    if r1 != 0 {
        return r1;
    }
    let amt = zr_tw(20);
    w_copy(amt, zr_tw(6));
    let rcv = zr_tw(21);
    w_copy(rcv, zr_tw(1));
    let owner = zr_tw(19);
    if mode == 0 {
        zr_field(owner, 3);
    } else {
        w_copy(owner, rcv);
    }
    let tok = zr_tw(22);
    let r2 = zr_token(tok);
    if r2 != 0 {
        return r2;
    }
    let r3 = zt_burn_blocked_guard(tok, caller, owner, amt);
    if r3 != 0 {
        return r3;
    }
    let r4 = zr_clear_balance();
    if r4 != 0 {
        return r4;
    }
    zr_event_head(caller);
    w_to_be(zr_ev, 192, amt);
    let tb = zc_b;
    zc_be32c(tb, 0x61d14663748cd685, 0xc80a8434fc260ea4, 0xf4b27e213768b943, 0x75aa33b3985bf952);
    zr_event_topics(rcv);
    let g = zr_tw(4);
    zr_addr(g);
    let r5 = zs_emit(g, 4, tb, zr_ev, 224);
    if r5 != 0 {
        return r5;
    }
    zo_reset();
    return 0;
}

// TIP20Token::burn_blocked(msg_sender, owner, amount, check_protected = false): burns from the
// guard's balance.
fn zt_burn_blocked_guard(tok: u64, sender: u64, owner: u64, amt: u64) -> u64 {
    if gas_tempo >= Fork.T3 {
        let r = zt_paused(tok);
        if r != 0 {
            return r;
        }
    }
    let role = zr_tw(15);
    zc_w4(role, 0x7408fdc0d31c7bcb, 0x349eab611f5d1168, 0xacd4303574993f8c, 0xdc98b1cd18c41cae);
    let r1 = zt_check_role(tok, sender, role);
    if r1 != 0 {
        return r1;
    }
    let pid = zr_tw(17);
    let r2 = zt_policy_id(tok, pid);
    if r2 != 0 {
        return r2;
    }
    let r3 = zp_is_authorized_as(load64(pid), owner, zp_role(ZP_ROLE_SENDER));
    if r3 != 0 {
        return r3;
    }
    if zp_res != 0 {
        return zq_sel(0x54cfe659);       // PolicyForbids
    }
    w_zero(zt_tgt);
    w_zero(zt_orig);
    zt_virt = 0;
    let g = zr_tw(14);
    zr_addr(g);
    let r4 = zt__transfer(tok, g, amt);
    if r4 != 0 {
        return r4;
    }
    let ts = zr_tw(16);
    let r5 = zt_read(tok, ZT_SLOT_TOTAL, ts);
    if r5 != 0 {
        return r5;
    }
    if w_lt(ts, amt) {
        zq_sel(0x832f98b5);
        zq_arg(ts);
        zq_arg(amt);
        return zq_arg(tok);
    }
    w_sub(ts, ts, amt);
    let r6 = zs_sstore64(tok, ZT_SLOT_TOTAL, ts);
    if r6 != 0 {
        return r6;
    }
    // BurnBlocked(address indexed from, uint256 amount)
    let tb = zc_b;
    zc_be32c(tb, 0xeff07194896bfa62, 0x54e521809f217f70, 0xdbdd9cefa6b894f5, 0x326af3ce8402c320);
    w_to_be(tb, 32, owner);
    let d = zc_b + 128;
    w_to_be(d, 0, amt);
    return zs_emit(tok, 2, tb, d, 32);
}

// TIP-403 registry dispatch for caller 0 (not ported).
fn zp_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    return zq_fatal_set(80);
}

// ---- handler seams for the zone EVM (zhandler.tl) ----

// balances[holder] slot of a TIP-20 (the fee payer's balance key).
fn zpc_tip20_balance_slot(holder_w: u64, out_w: u64) -> u64 {
    zc_map64(out_w, holder_w, ZT_SLOT_BAL);
    return 0;
}

fn zpc_nc_init(payer_w: u64, token_w: u64, has_key: u64, key_w: u64) -> u64 {
    return zpc_noncred_set(payer_w, token_w, has_key, key_w);
}

fn zn_addr(d: u64) -> u64 {
    return zc_addr3(d, 0x4E4F4E43, 0x4500000000000000, 0);
}

// NonceManager::get_nonce (handler, 2D nonces): out_w = nonce word; 0 ok,
// 1 invalid (ProtocolNonceNotSupported, overflow), 2 fatal.
fn zpc_nonce_get(a_w: u64, key_w: u64, out_w: u64) -> u64 {
    zf_ctx(0);
    if w_is_zero(key_w) {
        return 1;
    }
    let s1 = zf_tw(5);
    zc_map64(s1, a_w, 0);
    let s2 = zf_tw(6);
    zc_map(s2, key_w, s1);
    let a = zf_tw(7);
    zn_addr(a);
    let r = zs_sload(a, s2, out_w);
    if r == ZQ_FATAL {
        return 2;
    }
    if r != 0 || w_fits64(out_w) == 0 {
        return 1;
    }
    return 0;
}

// NonceManager::increment_nonce(account, key): 0 ok, 1 invalid, 2 fatal.
fn zpc_nonce_increment(a_w: u64, key_w: u64) -> u64 {
    zf_ctx(0);
    if w_is_zero(key_w) {
        return 1;
    }
    let s1 = zf_tw(5);
    zc_map64(s1, a_w, 0);
    let s2 = zf_tw(6);
    zc_map(s2, key_w, s1);
    let a = zf_tw(7);
    zn_addr(a);
    let v = zf_tw(8);
    let r = zs_sload(a, s2, v);
    if r == ZQ_FATAL {
        return 2;
    }
    if r != 0 || w_fits64(v) == 0 || load64(v) == ZC_MAX {
        return 1;
    }
    let nn = load64(v) + 1;
    w_set64(v, nn);
    let r1 = zs_sstore(a, s2, v);
    if r1 == ZQ_FATAL {
        return 2;
    }
    if r1 != 0 {
        return 1;
    }
    // NonceIncremented(address indexed account, uint256 indexed nonceKey, uint64 newNonce)
    let tb = zc_b;
    zc_be32c(tb, 0x42d98041765078b1, 0x557c6a9fe7e4a272, 0x30ca413fc141df57, 0xd89acd6cc68ffb45);
    w_to_be(tb, 32, a_w);
    w_to_be(tb, 64, key_w);
    let d = zc_b + 160;
    w_to_be(d, 0, v);
    let a2 = zf_tw(7);
    zn_addr(a2);
    if zs_emit(a2, 3, tb, d, 32) != 0 {
        return 2;
    }
    return 0;
}

// Expiring nonces (handler.rs:1103): ring pointer offset for multi-tx batches.
var zn_has_idx: u64;
var zn_idx: u64;

fn zpc_expiring_nonce_idx(has: u64, idx: u64) -> u64 {
    zn_has_idx = has;
    zn_idx = idx;
    return 0;
}

fn zn_ring_ptr(out: u64) -> u64 {
    let a = zf_tw(7);
    zn_addr(a);
    let r = zs_sload64(a, 3, out);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(out, 32) == 0 {
        return zq_overflow();
    }
    return 0;
}

// check_and_mark_expiring_nonce(hash32, valid_before) with the pointer
// adjustment of handler.rs: 0 ok, 1 invalid, 2 fatal.
fn zpc_expiring_nonce_check(hash32: u64, vb: u64) -> u64 {
    zf_ctx(0);
    let snap = jr_n;
    let r = zn_expiring(hash32, vb);
    if r == 0 {
        return 0;
    }
    jr_revert(snap);
    if r == ZQ_FATAL {
        return 2;
    }
    return 1;
}

fn zn_expiring(hash32: u64, vb: u64) -> u64 {
    let cap = 300000;
    let maxs = 30;
    if gas_tempo >= Fork.T11 {
        cap = 3000000;
        maxs = 300;
    }
    let a = zf_tw(9);
    zn_addr(a);
    let pv = zf_tw(10);
    let prev = 0;
    if zn_has_idx {
        let r = zn_ring_ptr(pv);
        if r != 0 {
            return r;
        }
        prev = load64(pv);
        w_set64(pv, (prev + zn_idx) % cap);
        let r1 = zs_sstore64(a, 3, pv);
        if r1 != 0 {
            return r1;
        }
    }
    let now = zc_timestamp();
    let lim = ZC_MAX;
    if now <= ZC_MAX - maxs {
        lim = now + maxs;
    }
    if vb <= now || vb > lim {
        return zq_sel(0xd54ed552);       // InvalidExpiringNonceExpiry
    }
    let h = zf_tw(11);
    w_from_be(h, hash32, 0, 32);
    let s = zf_tw(12);
    zc_map64(s, h, 1);
    let se = zf_tw(13);
    let r2 = zs_sload(a, s, se);
    if r2 != 0 {
        return r2;
    }
    if w_fits64(se) == 0 {
        return zq_overflow();
    }
    if load64(se) != 0 && load64(se) > now {
        return zq_sel(0x4ba8e2af);       // ExpiringNonceReplay
    }
    let r3 = zn_ring_ptr(pv);
    if r3 != 0 {
        return r3;
    }
    let ptr = load64(pv);
    let ik = zf_tw(14);
    w_set64(ik, ptr);
    let rs = zf_tw(15);
    zc_map64(rs, ik, 2);
    let old = zf_tw(4);
    let r4 = zs_sload(a, rs, old);
    if r4 != 0 {
        return r4;
    }
    if w_is_zero(old) == 0 {
        let os = zf_tw(3);
        zc_map64(os, old, 1);
        let oe = zf_tw(8);
        let r5 = zs_sload(a, os, oe);
        if r5 != 0 {
            return r5;
        }
        if w_fits64(oe) == 0 {
            return zq_overflow();
        }
        if load64(oe) != 0 && load64(oe) > now {
            return zq_sel(0x4adf682a);   // ExpiringNonceSetFull
        }
        w_zero(oe);
        let r6 = zs_sstore(a, os, oe);
        if r6 != 0 {
            return r6;
        }
    }
    let rs2 = zf_tw(15);
    w_set64(ik, ptr);
    zc_map64(rs2, ik, 2);
    let r7 = zs_sstore(a, rs2, h);
    if r7 != 0 {
        return r7;
    }
    let s2 = zf_tw(12);
    zc_map64(s2, h, 1);
    let vw = zf_tw(13);
    w_set64(vw, vb);
    let r8 = zs_sstore(a, s2, vw);
    if r8 != 0 {
        return r8;
    }
    let next = ptr + 1;
    if next >= cap {
        next = 0;
    }
    w_set64(pv, next);
    let r9 = zs_sstore64(a, 3, pv);
    if r9 != 0 {
        return r9;
    }
    if zn_has_idx {
        w_set64(pv, prev);
        return zs_sstore64(a, 3, pv);
    }
    return 0;
}
@legacy;
