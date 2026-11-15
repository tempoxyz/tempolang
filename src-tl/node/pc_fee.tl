// node pc_fee.tl: TipFeeManager / TIPFeeAMM ABI at 0xfeec..
// Reference: tempoxyz/tempo crates/precompiles/src/
// tip_fee_manager/{mod.rs,amm.rs,dispatch.rs}. Layout: validator_tokens 0,
// user_tokens 1, collected_fees 2, pools 3 (Pool: reserve_user_token u128
// low half, reserve_validator_token u128 high half), total_supply 4,
// liquidity_balances 5. The fee path itself (collect_fee_pre/post_tx) is
// handler.tl's.
//
// pending_fee_swap_reservation 6 (transient u128, T1C+).
//
// Modelled: the views, setUserToken, setValidatorToken, mint, burn,
// rebalanceSwap, distributeFees. rebalanceSwap (after the validator-token
// pull) and distributeFees turn TIP-1060 credit minting off for the rest of
// the call (pc.tl np_nomint).

const FE_E_INVALID_TOKEN = 0xc1ab6dc1;
const FE_E_INVALID_CURRENCY = 0xf5993428;
const FE_E_IDENTICAL = 0xbd969eb0;
const FE_E_INVALID_AMOUNT = 0x2c5211c6;
const FE_E_INSUFF_LIQ = 0xbb55fd27;
const FE_E_SAME_BLOCK = 0x82946ea1;
const FE_E_DIV_ZERO = 0x23d359a3;
const FE_E_SWAP_CALC = 0x337e5a83;
const FE_E_INSUFF_RES = 0x945e9268;

var fe_inited: u64;
var fe_b: u64;           // 1024 scratch bytes
var fe_t_mint: u64;
var fe_t_user: u64;
var fe_t_val: u64;
var fe_t_dist: u64;
var fe_t_burn: u64;
var fe_t_rebal: u64;

fn fe_init() -> u64 {
    if fe_inited == 1 {
        return 0;
    }
    fe_inited = 1;
    fe_b = arena_alloc(1024);
    fe_t_mint = np_c32(0xf114ca9eb82947af, 0x39f957fa726280fd, 0x3d5d81c3d7635a4a, 0xeb5c302962856eba);
    fe_t_user = np_c32(0xabc7758d4ca817ce, 0x0d125eb731121a13, 0x04c36077b791253b, 0xe835b95472368856);
    fe_t_val = np_c32(0x6eb51f8f7e857fb2, 0xcaf4257da4219a86, 0xadeed7128412764e, 0x41334968165f5f0c);
    fe_t_dist = np_c32(0xfe29ed2b7edbf126, 0xf3c1660fa23703a1, 0xc600aff44409f07b, 0x3c848bbb03631f95);
    fe_t_burn = np_c32(0xa1306df62797fd30, 0x333308e15e2db0ae, 0xd324580be7f22c12, 0x4614a44310ec7fcc);
    fe_t_rebal = np_c32(0x1e9bc167ac8bc86f, 0x20f6d5c4c24338e5, 0x54a9ae0f92faa67d, 0x1e2f59fe4a89c97f);
    return 0;
}

fn fe_bw(k: u64) -> u64 {
    return fe_b + 32 * k;      // k < 32
}

// validate_usd_currency(token): TIP20Token::from_address, then currency()
// (the whole string, every chunk of a long one metered) == "USD".
fn fe_usd(tok: u64) -> u64 {
    if np_is_tip20(tok) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    let r = np_t20_is_usd(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(FE_E_INVALID_CURRENCY);
    }
    return NP_OK;
}

// TIP20Factory::is_tip20(token): prefix and deployed code, into np_flag.
fn fe_is_tip20(tok: u64) -> u64 {
    np_flag = 0;
    if np_is_tip20(tok) == 0 {
        return NP_OK;
    }
    return np_acct_code(tok);
}

// pool_id = keccak(pad(user) || pad(validator)) (unmetered) into out32.
fn fe_pool_id(user20: u64, val20: u64, out32: u64) -> u64 {
    let b = fe_b + 512;
    hd_zero(b, 64);
    hd_copy(b + 12, user20, 20);
    hd_copy(b + 44, val20, 20);
    keccak256(b, 64, out32);
    return 0;
}

// ensure_authorized_as(token, (user, role)): one pair against the token's policy np_pid.
fn fe_auth1(pid: u64, user20: u64, role: u64) -> u64 {
    let r = np_auth_as(pid, user20, role);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// ---- the checked ledger (examples/fees.tl, node/pc_lg_fees.tl) -------------
// setUserToken and setValidatorToken run gen0's module of the checked
// fees.tl (prefix tlg_fees). Its verdicts are the metered checks above,
// run when the module reads them, in its order (the reference's):
// is_tip20[token] fe_is_tip20, usd[token] np_t20_is_usd; its cells
// validator_tokens 0 and user_tokens 1 are this precompile's slots. From
// T3 a user_tokens write first loads the cell and skips an unchanged one
// (fe_lg_same, and no event). A failed step (out of gas, or a revert of
// the currency read) is kept in fe_lg_err; the op returns it.
var fe_lg_err: u64;
var fe_lg_same: u64;
var fe_lg_a: u64;        // 3 argument words, then 2 scratch buffers

fn fe_lg_init() -> u64 {
    if fe_lg_a == 0 {
        fe_lg_a = arena_alloc(32 * 5);
    }
    fe_lg_err = NP_OK;
    fe_lg_same = 0;
    return fe_lg_a;
}

// The address in word k0 into the 32-byte buffer (address at +12).
fn fe_lg_addr32(k0: u64) -> u64 {
    let b = fe_lg_a + 96;
    w_to_be(b, 0, k0);
    return b;
}

fn tlg_fees_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    lr_zero(d);
    if fe_lg_err != NP_OK {
        return 0;
    }
    let t = fe_lg_addr32(k0) + 12;
    let r = NP_OK;
    if s == tlg_fees_S_is_tip20 {
        r = fe_is_tip20(t);
    } else if s == tlg_fees_S_usd {
        r = np_t20_is_usd(t);
    } else {
        fe_lg_err = NP_UNS;
        return 0;
    }
    if r != NP_OK {
        fe_lg_err = r;
        return 0;
    }
    return lr_set(d, np_flag != 0, 0, 0, 0);
}

fn tlg_fees_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if fe_lg_err != NP_OK {
        return 0;
    }
    if s != tlg_fees_S_validator_tokens && s != tlg_fees_S_user_tokens {
        fe_lg_err = NP_UNS;
        return 0;
    }
    let k = fe_bw(2);
    hd_map(k, fe_lg_addr32(k0) + 12, 20, s);
    let vb = fe_bw(3);
    let r = NP_OK;
    if s == tlg_fees_S_user_tokens && gas_tempo >= TEMPO_T3 {
        r = np_sload(hd_a_fm, k, vb);
        if r != NP_OK {
            fe_lg_err = r;
            return 0;
        }
        let nb = fe_lg_a + 128;
        w_to_be(nb, 0, v);
        if hd_eq(vb, nb, 32) {
            fe_lg_same = 1;
            return 0;
        }
    }
    w_to_be(vb, 0, v);
    r = np_sstore(hd_a_fm, k, vb);
    if r != NP_OK {
        fe_lg_err = r;
    }
    return 0;
}

// The module's set op (user 1: set_user_token) for caller and token.
fn fe_lg_set(user: u64, caller20: u64, tok: u64) -> u64 {
    let a = fe_lg_init();
    let b = fe_lg_a + 128;
    hd_zero(b, 12);
    hd_copy(b + 12, caller20, 20);
    w_from_be(a, b, 0, 32);
    hd_copy(b + 12, tok, 20);
    w_from_be(a + 32, b, 0, 32);
    let e = 0;
    if user {
        e = tlg_fees_set_user_token(a);
    } else {
        hd_copy(b + 12, np_env + BE_COINBASE, 20);
        w_from_be(a + 64, b, 0, 32);
        e = tlg_fees_set_validator_token(a);
    }
    if fe_lg_err != NP_OK {
        return fe_lg_err;
    }
    if e == tlg_fees_E_InvalidToken {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    if e == tlg_fees_E_CannotChangeWithinBlock {
        return np_rev(FE_E_SAME_BLOCK);
    }
    if e == tlg_fees_E_InvalidCurrency {
        return np_rev(FE_E_INVALID_CURRENCY);
    }
    if e != 0 {
        return NP_UNS;
    }
    np_out_len = 0;
    if fe_lg_same {
        return NP_OK;
    }
    let tp = fe_b + 768;
    if user {
        hd_copy(tp, fe_t_user, 32);
    } else {
        hd_copy(tp, fe_t_val, 32);
    }
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, tok, 20);
    return np_emit(hd_a_fm, 3, tp, fe_b, 0);
}

fn fe_set_user(caller20: u64, tok: u64) -> u64 {
    return fe_lg_set(1, caller20, tok);
}

fn fe_set_validator(caller20: u64, tok: u64) -> u64 {
    return fe_lg_set(0, caller20, tok);
}

fn fe_mint(caller20: u64, ut: u64, vt: u64, amount: u64, to20: u64) -> u64 {
    if hd_eq(ut, vt, 20) {
        return np_rev(FE_E_IDENTICAL);
    }
    if w_is_zero(amount) {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    let r = fe_usd(ut);
    if r != NP_OK {
        return r;
    }
    r = fe_usd(vt);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= TEMPO_T8 {
        r = np_policy_id(ut);
        if r != NP_OK {
            return r;
        }
        let pid = np_pid;
        r = fe_auth1(pid, caller20, NP_ROLE_SENDER);
        if r != NP_OK {
            return r;
        }
        r = fe_auth1(pid, hd_a_fm, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
        r = fe_auth1(pid, to20, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
        r = np_policy_id(vt);
        if r != NP_OK {
            return r;
        }
        r = fe_auth1(np_pid, to20, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
    }
    let pid32 = fe_bw(4);
    fe_pool_id(ut, vt, pid32);
    let pk = fe_bw(5);
    hd_map(pk, pid32, 32, 3);
    let pool = fe_bw(6);
    r = np_sload(hd_a_fm, pk, pool);
    if r != NP_OK {
        return r;
    }
    let tk = fe_bw(7);
    hd_map(tk, pid32, 32, 4);
    let tsv = fe_bw(8);
    r = np_sload(hd_a_fm, tk, tsv);
    if r != NP_OK {
        return r;
    }
    let ts = np_tw(40);
    w_from_be(ts, tsv, 0, 32);
    let ru = np_tw(41);
    w_zero(ru);
    w_from_be(ru, pool, 16, 16);
    let rv = np_tw(42);
    w_zero(rv);
    w_from_be(rv, pool, 0, 16);
    let liq = np_tw(43);
    let t = np_tw(44);
    if w_is_zero(ru) && w_is_zero(rv) {
        w_set64(t, 2);
        w_div(liq, amount, t);
        w_set64(t, 1000);
        if w_gt(liq, t) == 0 {
            return np_rev(FE_E_INSUFF_LIQ);
        }
        w_add(ts, ts, t);
        w_to_be(tsv, 0, ts);
        r = np_sstore(hd_a_fm, tk, tsv);
        if r != NP_OK {
            return r;
        }
        w_sub(liq, liq, t);
    } else {
        let prod = np_tw(45);
        w_set64(t, 9985);
        w_mul(prod, ru, t);
        w_set64(t, 10000);
        w_div(prod, prod, t);
        let den = np_tw(46);
        w_add(den, rv, prod);
        if w_is_zero(den) {
            return np_rev(FE_E_DIV_ZERO);
        }
        w_mul(liq, amount, ts);
        if w_is_zero(ts) == 0 {
            w_div(t, liq, ts);
            if w_eq(t, amount) == 0 {
                return np_rev(FE_E_SWAP_CALC);
            }
        }
        w_div(liq, liq, den);
    }
    if w_is_zero(liq) {
        return np_rev(FE_E_INSUFF_LIQ);
    }
    // system_transfer_from(fee manager, caller, amount) on the validator token
    r = np_t20_validate(vt, 0, caller20, hd_a_fm, amount);
    if r != NP_OK {
        return r;
    }
    r = np_t20_move(vt, caller20, hd_a_fm, amount);
    if r != NP_OK {
        return r;
    }
    let ab = fe_bw(9);
    w_to_be(ab, 0, amount);
    if hd_iszero(ab, 16) == 0 {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    w_add(rv, rv, amount);
    w_to_be(ab, 0, rv);
    if hd_iszero(ab, 16) == 0 {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    hd_copy(pool, ab + 16, 16);
    r = np_group_load(hd_a_fm, pk);
    if r != NP_OK {
        return r;
    }
    r = np_sstore(hd_a_fm, pk, pool);
    if r != NP_OK {
        return r;
    }
    w_add(ts, ts, liq);
    w_to_be(tsv, 0, ts);
    r = np_sstore(hd_a_fm, tk, tsv);
    if r != NP_OK {
        return r;
    }
    let lb = fe_bw(10);
    hd_map(lb, pid32, 32, 5);
    let lk = fe_bw(11);
    hd_map2(lk, to20, 20, lb);
    let lv = fe_bw(12);
    r = np_sload(hd_a_fm, lk, lv);
    if r != NP_OK {
        return r;
    }
    let lw = np_tw(47);
    w_from_be(lw, lv, 0, 32);
    w_add(lw, lw, liq);
    w_to_be(lv, 0, lw);
    r = np_sstore(hd_a_fm, lk, lv);
    if r != NP_OK {
        return r;
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_mint, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, to20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, ut, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, vt, 20);
    let d = fe_b + 640;
    hd_zero(d, 12);
    hd_copy(d + 12, caller20, 20);
    w_to_be(d, 32, amount);
    w_to_be(d, 64, liq);
    r = np_emit(hd_a_fm, 4, tp, d, 96);
    if r != NP_OK {
        return r;
    }
    w_to_be(np_out, 0, liq);
    np_out_len = 32;
    return NP_OK;
}

// distributeFees(validator, token): TIP-1060 credit minting off for the
// rest of the call (a no-op before T7, which has no credits).
fn fe_distribute(val20: u64, tok: u64) -> u64 {
    np_nomint = 1;
    let b = fe_bw(13);
    hd_map(b, val20, 20, 2);
    let k = fe_bw(14);
    hd_map2(k, tok, 20, b);
    let v = fe_bw(15);
    let r = np_sload(hd_a_fm, k, v);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    if hd_iszero(v, 32) {
        return NP_OK;
    }
    let amt = np_tw(48);
    w_from_be(amt, v, 0, 32);
    let z = fe_bw(16);
    hd_zero(z, 32);
    r = np_sstore(hd_a_fm, k, z);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(tok) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    r = np_t20_transfer(tok, hd_a_fm, 0, val20, amt, 0, 0);
    if r != NP_OK {
        return r;
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_dist, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, val20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, tok, 20);
    let d = fe_b + 640;
    hd_copy(d, v, 32);
    np_out_len = 0;
    return np_emit(hd_a_fm, 3, tp, d, 32);
}

fn np_fee_manager(caller20: u64, inp: u64, n: u64) -> u64 {
    fe_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_FEE, inp, n) == 0 {
        return np_rev_empty();
    }
    let v = fe_bw(20);
    let k = fe_bw(21);
    if sel == 0xed498fa8 || sel == 0x6dc54a7a || sel == 0xe7897444 || sel == 0xb60d2ddb {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let a = np_arg_addr(inp, 0);
        if sel == 0xe7897444 || sel == 0xb60d2ddb {
            let ms = np_mut();
            if ms != NP_OK {
                return ms;
            }
        }
        if sel == 0xe7897444 { return fe_set_user(caller20, a); }
        if sel == 0xb60d2ddb { return fe_set_validator(caller20, a); }
        let slot = 1;
        if sel == 0x6dc54a7a { slot = 0; }
        hd_map(k, a, 20, slot);
        r = np_sload(hd_a_fm, k, v);
        if r != NP_OK {
            return r;
        }
        if sel == 0x6dc54a7a && hd_iszero(v, 32) {
            return np_ret_addr(hd_a_path);
        }
        return np_ret32(v);
    }
    if sel == 0x4c97f766 || sel == 0xa6c07924 || sel == 0x2ef61c21 || sel == 0x531aa03e {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        let a0 = np_arg_addr(inp, 0);
        let a1 = np_arg_addr(inp, 1);
        if sel == 0xa6c07924 {
            let ms = np_mut();
            if ms != NP_OK {
                return ms;
            }
            return fe_distribute(a0, a1);
        }
        if sel == 0x4c97f766 {
            let b = fe_bw(22);
            hd_map(b, a0, 20, 2);
            hd_map2(k, a1, 20, b);
            r = np_sload(hd_a_fm, k, v);
            if r != NP_OK {
                return r;
            }
            return np_ret32(v);
        }
        let pid = fe_bw(23);
        fe_pool_id(a0, a1, pid);
        if sel == 0x2ef61c21 {
            return np_ret32(pid);
        }
        hd_map(k, pid, 32, 3);
        r = np_sload(hd_a_fm, k, v);
        if r != NP_OK {
            return r;
        }
        hd_zero(np_out, 64);
        hd_copy(np_out + 16, v + 16, 16);
        hd_copy(np_out + 48, v, 16);
        np_out_len = 64;
        return NP_OK;
    }
    if sel == 0xb5217bb4 || sel == 0xb524abcf {
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        let slot2 = 3;
        if sel == 0xb524abcf { slot2 = 4; }
        hd_map(k, np_arg(inp, 0), 32, slot2);
        r = np_sload(hd_a_fm, k, v);
        if r != NP_OK {
            return r;
        }
        if sel == 0xb524abcf {
            return np_ret32(v);
        }
        hd_zero(np_out, 64);
        hd_copy(np_out + 16, v + 16, 16);
        hd_copy(np_out + 48, v, 16);
        np_out_len = 64;
        return NP_OK;
    }
    if sel == 0x4fb5bf7f {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        let b2 = fe_bw(22);
        hd_map(b2, np_arg(inp, 0), 32, 5);
        hd_map2(k, np_arg_addr(inp, 1), 20, b2);
        r = np_sload(hd_a_fm, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret32(v);
    }
    if sel == 0x693f917e { return np_ret64(9970); }
    if sel == 0xc9e525df { return np_ret64(9985); }
    if sel == 0xeced5526 { return np_ret64(10000); }
    if sel == 0x21b77d63 { return np_ret64(1000); }
    if sel == 0xf1aa8cb8 {
        // mint(userToken, validatorToken, amountValidatorToken, to)
        if np_need(n, 4) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 3) == 0 {
            return np_rev_empty();
        }
        let am = np_tw(49);
        w_from_be(am, np_arg(inp, 2), 0, 32);
        let ms = np_mut();
        if ms != NP_OK {
            return ms;
        }
        return fe_mint(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), am, np_arg_addr(inp, 3));
    }
    if sel == 0xfa291e53 || sel == 0x1bd94ac7 {
        // burn / rebalanceSwap(userToken, validatorToken, uint256, to)
        if np_need(n, 4) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 3) == 0 {
            return np_rev_empty();
        }
        let am2 = np_tw(49);
        w_from_be(am2, np_arg(inp, 2), 0, 32);
        let ms2 = np_mut();
        if ms2 != NP_OK {
            return ms2;
        }
        if sel == 0xfa291e53 {
            return fe_burn(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), am2, np_arg_addr(inp, 3));
        }
        return fe_rebalance(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), am2, np_arg_addr(inp, 3));
    }
    return np_unknown_sel(sel);                 // not in IFeeManager / ITIPFeeAMM
}

// TempoPrecompileError::under_overflow(): Panic(0x11).
fn fe_panic() -> u64 {
    np_rev(0x4e487b71);
    hd_zero(np_out + 4, 32);
    store8(np_out + 35, 0x11);
    np_out_len = 36;
    return NP_REV;
}

// 1 when word w fits in u128.
fn fe_fits128(w: u64) -> u64 {
    let b = fe_bw(24);
    w_to_be(b, 0, w);
    return hd_iszero(b, 16);
}

// d = a * b, checked: 1 when it did not overflow.
fn fe_mul_ok(d: u64, a: u64, b: u64) -> u64 {
    w_mul(d, a, b);
    if w_is_zero(a) {
        return 1;
    }
    let q = np_tw(50);
    w_div(q, d, a);
    return w_eq(q, b);
}

// pending_fee_swap_reservation[pid] (transient, slot 6) into out word (T1C+).
fn fe_reserved(pid32: u64, out: u64) -> u64 {
    w_zero(out);
    if gas_tempo < TEMPO_T1C {
        return NP_OK;
    }
    let k = fe_bw(25);
    hd_map(k, pid32, 32, 6);
    let v = fe_bw(26);
    let r = np_tload(hd_a_fm, k, v);
    if r != NP_OK {
        return r;
    }
    w_from_be(out, v, 16, 16);
    return NP_OK;
}

// pools[pk] = (ru, rv) (struct store: pre-T4 group load first).
fn fe_pool_store(pk: u64, ru: u64, rv: u64) -> u64 {
    let pool = fe_bw(27);
    let ab = fe_bw(28);
    w_to_be(ab, 0, rv);
    hd_copy(pool, ab + 16, 16);
    w_to_be(ab, 0, ru);
    hd_copy(pool + 16, ab + 16, 16);
    let r = np_group_load(hd_a_fm, pk);
    if r != NP_OK {
        return r;
    }
    return np_sstore(hd_a_fm, pk, pool);
}

// rebalanceSwap(userToken, validatorToken, amountOut, to) (amm.rs rebalance_swap).
fn fe_rebalance(caller20: u64, ut: u64, vt: u64, aout: u64, to20: u64) -> u64 {
    if w_is_zero(aout) {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    let pid32 = fe_bw(4);
    fe_pool_id(ut, vt, pid32);
    let pk = fe_bw(5);
    hd_map(pk, pid32, 32, 3);
    let pool = fe_bw(6);
    let r = np_sload(hd_a_fm, pk, pool);
    if r != NP_OK {
        return r;
    }
    let ru = np_tw(41);
    w_zero(ru);
    w_from_be(ru, pool, 16, 16);
    let rv = np_tw(42);
    w_zero(rv);
    w_from_be(rv, pool, 0, 16);
    let ain = np_tw(43);
    let t = np_tw(44);
    w_set64(t, 9985);
    if fe_mul_ok(ain, aout, t) == 0 {
        return fe_panic();
    }
    w_set64(t, 10000);
    w_div(ain, ain, t);
    w_set64(t, 1);
    w_add(ain, ain, t);
    if w_is_zero(ain) {
        return fe_panic();                      // checked_add wrapped
    }
    if fe_fits128(ain) == 0 || fe_fits128(aout) == 0 {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    w_add(rv, rv, ain);
    if fe_fits128(rv) == 0 {
        return np_rev(FE_E_INSUFF_RES);
    }
    if w_lt(ru, aout) {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    w_sub(ru, ru, aout);
    let res = np_tw(45);
    r = fe_reserved(pid32, res);
    if r != NP_OK {
        return r;
    }
    if w_lt(rv, res) {
        return np_rev(FE_E_INSUFF_LIQ);
    }
    r = fe_pool_store(pk, ru, rv);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(vt) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    // system_transfer_from(fee manager, caller, amount_in) on the validator token
    r = np_t20_validate(vt, 0, caller20, hd_a_fm, ain);
    if r != NP_OK {
        return r;
    }
    r = np_t20_move(vt, caller20, hd_a_fm, ain);
    if r != NP_OK {
        return r;
    }
    np_nomint = 1;
    if np_is_tip20(ut) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    r = np_t20_transfer(ut, hd_a_fm, 0, to20, aout, 0, 0);
    if r != NP_OK {
        return r;
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_rebal, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, ut, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, vt, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, caller20, 20);
    let d = fe_b + 640;
    w_to_be(d, 0, ain);
    w_to_be(d, 32, aout);
    r = np_emit(hd_a_fm, 4, tp, d, 64);
    if r != NP_OK {
        return r;
    }
    w_to_be(np_out, 0, ain);
    np_out_len = 32;
    return NP_OK;
}

// burn(userToken, validatorToken, liquidity, to) (amm.rs burn).
fn fe_burn(caller20: u64, ut: u64, vt: u64, liq: u64, to20: u64) -> u64 {
    if hd_eq(ut, vt, 20) {
        return np_rev(FE_E_IDENTICAL);
    }
    if w_is_zero(liq) {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    let r = fe_usd(ut);
    if r != NP_OK {
        return r;
    }
    r = fe_usd(vt);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= TEMPO_T8 {
        r = np_policy_id(ut);
        if r != NP_OK {
            return r;
        }
        r = fe_auth1(np_pid, caller20, NP_ROLE_SENDER);
        if r != NP_OK {
            return r;
        }
        r = np_policy_id(vt);
        if r != NP_OK {
            return r;
        }
        r = fe_auth1(np_pid, caller20, NP_ROLE_SENDER);
        if r != NP_OK {
            return r;
        }
    }
    let pid32 = fe_bw(4);
    fe_pool_id(ut, vt, pid32);
    let lb = fe_bw(10);
    hd_map(lb, pid32, 32, 5);
    let lk = fe_bw(11);
    hd_map2(lk, caller20, 20, lb);
    let lv = fe_bw(12);
    r = np_sload(hd_a_fm, lk, lv);
    if r != NP_OK {
        return r;
    }
    let bal = np_tw(47);
    w_from_be(bal, lv, 0, 32);
    if w_lt(bal, liq) {
        return np_rev(FE_E_INSUFF_LIQ);
    }
    let pk = fe_bw(5);
    hd_map(pk, pid32, 32, 3);
    let pool = fe_bw(6);
    r = np_sload(hd_a_fm, pk, pool);
    if r != NP_OK {
        return r;
    }
    let ru = np_tw(41);
    w_zero(ru);
    w_from_be(ru, pool, 16, 16);
    let rv = np_tw(42);
    w_zero(rv);
    w_from_be(rv, pool, 0, 16);
    // calculate_burn_amounts
    let tk = fe_bw(7);
    hd_map(tk, pid32, 32, 4);
    let tsv = fe_bw(8);
    r = np_sload(hd_a_fm, tk, tsv);
    if r != NP_OK {
        return r;
    }
    let ts = np_tw(40);
    w_from_be(ts, tsv, 0, 32);
    let au = np_tw(43);
    let av = np_tw(44);
    if fe_mul_ok(au, liq, ru) == 0 || w_is_zero(ts) {
        return fe_panic();
    }
    w_div(au, au, ts);
    if fe_mul_ok(av, liq, rv) == 0 {
        return fe_panic();
    }
    w_div(av, av, ts);
    if fe_fits128(av) == 0 {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    if w_lt(rv, av) {
        return np_rev(FE_E_INSUFF_RES);
    }
    let avail = np_tw(45);
    w_sub(avail, rv, av);
    let res = np_tw(46);
    r = fe_reserved(pid32, res);
    if r != NP_OK {
        return r;
    }
    if w_lt(avail, res) {
        return np_rev(FE_E_INSUFF_LIQ);
    }
    w_sub(bal, bal, liq);
    w_to_be(lv, 0, bal);
    r = np_sstore(hd_a_fm, lk, lv);
    if r != NP_OK {
        return r;
    }
    r = np_sload(hd_a_fm, tk, tsv);
    if r != NP_OK {
        return r;
    }
    w_from_be(ts, tsv, 0, 32);
    if w_lt(ts, liq) {
        return fe_panic();
    }
    w_sub(ts, ts, liq);
    w_to_be(tsv, 0, ts);
    r = np_sstore(hd_a_fm, tk, tsv);
    if r != NP_OK {
        return r;
    }
    if fe_fits128(au) == 0 {
        return np_rev(FE_E_INVALID_AMOUNT);
    }
    if w_lt(ru, au) {
        return np_rev(FE_E_INSUFF_RES);
    }
    w_sub(ru, ru, au);
    w_sub(rv, rv, av);
    r = fe_pool_store(pk, ru, rv);
    if r != NP_OK {
        return r;
    }
    r = np_t20_transfer(ut, hd_a_fm, 0, to20, au, 0, 0);
    if r != NP_OK {
        return r;
    }
    r = np_t20_transfer(vt, hd_a_fm, 0, to20, av, 0, 0);
    if r != NP_OK {
        return r;
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_burn, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, caller20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, ut, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, vt, 20);
    let d = fe_b + 640;
    w_to_be(d, 0, au);
    w_to_be(d, 32, av);
    w_to_be(d, 64, liq);
    hd_zero(d + 96, 12);
    hd_copy(d + 108, to20, 20);
    r = np_emit(hd_a_fm, 4, tp, d, 128);
    if r != NP_OK {
        return r;
    }
    w_to_be(np_out, 0, au);
    w_to_be(np_out, 32, av);
    np_out_len = 64;
    return NP_OK;
}



@legacy;
