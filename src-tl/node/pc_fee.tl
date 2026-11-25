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
// Modelled (the constants and storage views are gen0's,
// pc_lg_fee_manager_node.tl, as are setUserToken and setValidatorToken over
// the hosts below, distributeFees over its host steps, and getPoolId and
// getPool over fe_pid_host's witness): mint, burn, rebalanceSwap.
// rebalanceSwap (after the validator-token pull) and distributeFees turn
// TIP-1060 credit minting off for the rest of the call (pc.tl np_nomint).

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
var fe_t_dist: u64;
var fe_t_burn: u64;
var fe_t_rebal: u64;

@once @total fn fe_init() -> u64 {
    if fe_inited == 1 {
        return 0;
    }
    fe_inited = 1;
    fe_b = nd_alloc(1024);
    fe_t_mint = np_c32(0xf114ca9eb82947af, 0x39f957fa726280fd, 0x3d5d81c3d7635a4a, 0xeb5c302962856eba);
    fe_t_dist = np_c32(0xfe29ed2b7edbf126, 0xf3c1660fa23703a1, 0xc600aff44409f07b, 0x3c848bbb03631f95);
    fe_t_burn = np_c32(0xa1306df62797fd30, 0x333308e15e2db0ae, 0xd324580be7f22c12, 0x4614a44310ec7fcc);
    fe_t_rebal = np_c32(0x1e9bc167ac8bc86f, 0x20f6d5c4c24338e5, 0x54a9ae0f92faa67d, 0x1e2f59fe4a89c97f);
    return 0;
}

@trusted("word k of fe_b, its init: nd_alloc(1024); k <= 28; before the init fe_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 28) fn fe_bw(k: u64) -> u64 {
    return fe_b + 32 * k;      // k < 32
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
    let r = tlg_tip403_registry_do_is_authorized_as(pid, user20, role);
    if r != NP_OK {
        return r;
    }
    if tlg_tip403_registry_rd_auth_out == 0 {
        return np_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// setUserToken and setValidatorToken are gen0's (pc_lg_fee_manager_node.tl);
// their host inputs, each at the token's (or the caller's) key word k0:
// TIP20Factory::is_tip20 (prefix and code, metered) into np_flag,
fn fe_tip20_in(k0: u64) -> u64 {
    fe_init();
    let p = fe_bw(19);
    w_to_be(p, 0, k0);
    return fe_is_tip20(p + 12);
}

// validate_usd_currency's currency() == "USD" (every chunk of the string
// metered) into np_flag, for a token is_tip20 has passed (so its prefix
// check, TIP20Token::from_address, holds),
fn fe_usd_in(k0: u64) -> u64 {
    fe_init();
    let p = fe_bw(19);
    w_to_be(p, 0, k0);
    let t = p + 12;
    np_flag = 0;
    if np_is_tip20(t) == 0 {
        return NP_OK;
    }
    return np_t20_is_usd(t);
}

// and whether the caller is this block's beneficiary (unmetered).
fn fe_coinbase_in(k0: u64) -> u64 {
    fe_init();
    let p = fe_bw(19);
    w_to_be(p, 0, k0);
    return hd_eq(p + 12, np_env + BE_COINBASE, 20);
}


// distributeFees(validator, token): TIP-1060 credit minting off for the
// rest of the call (a no-op before T7, which has no credits).
// getPoolId's and getPool's witness: the pool id of the user and validator
// tokens at a and a + 32 into the module's pool_id_of (fe_pool_id's scratch
// is fe_b + 512, so the tokens sit in words 4 and 5, mint's).
fn fe_pid_host(a: u64) -> u64 {
    fe_init();
    let b = fe_bw(4);
    w_to_be(b, 0, a);
    let c = fe_bw(5);
    w_to_be(c, 0, a + 32);
    fe_pool_id(b + 12, c + 12, bufaddr(tlg_fee_manager_node_in_pool_id_of));
    return NP_OK;
}

// distributeFees is gen0's (pc_lg_fee_manager_node.tl distribute_fees); its
// host steps: first, credit minting off for the rest of the call (pc.tl
// np_nomint), true;

@total fn fe_dist_begin(k0: u64) -> u64 {
    fe_init();
    np_nomint = 1;
    w_zero(fe_bw(18));
    np_flag = 1;
    return NP_OK;
}

// where the op writes paid, the nonzero amount it zeroed (kept);
@total fn fe_dist_paid(v: u64) -> u64 {
    w_copy(fe_bw(18), v);
    return NP_OK;
}

// after the op, for a kept amount: TIP20Token::from_address(token), the
// transfer to the validator, FeesDistributed(validator, token, amount).
fn fe_dist_send(a: u64) -> u64 {
    let amt = fe_bw(18);
    if w_is_zero(amt) {
        return NP_OK;
    }
    let b = fe_bw(17);
    w_to_be(b, 0, a + 32);
    let tok = b + 12;
    if np_is_tip20(tok) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    let vb = fe_bw(16);
    w_to_be(vb, 0, a);
    let val20 = vb + 12;
    let r = np_t20_transfer(tok, hd_a_fm, 0, val20, amt, 0);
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
    w_to_be(d, 0, amt);
    np_out_len = 0;
    return np_emit(hd_a_fm, 3, tp, d, 32);
}


// rebalanceSwap's reservation (node input reserved host fe_resv_in
// metered): pending_fee_swap_reservation[pool at k0] (transient slot 6, a
// u128: the word's low 16 bytes) at out32 from T1C, 0 before.
fn fe_resv_in(k0: u64, out32: u64) -> u64 {
    fe_init();
    hd_zero(out32, 32);
    if gas_tempo < Fork.T1C {
        return NP_OK;
    }
    let p = fe_bw(25);
    w_to_be(p, 0, k0);
    let k = fe_bw(26);
    hd_map(k, p, 32, 6);
    let v = fe_bw(27);
    let r = np_tload(hd_a_fm, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(out32 + 16, v + 16, 16);
    return NP_OK;
}

// rebalanceSwap's step after the op (gen0's rebalance_swap: the checks and
// the pool's write; a: userToken, validatorToken, amountOut, to, the
// caller): TIP20Token::from_address(validatorToken),
// system_transfer_from(fee manager, caller, amount_in), credit minting
// off, TIP20Token::from_address(userToken), the transfer of amountOut to
// to, RebalanceSwap(userToken, validatorToken, caller, amount_in,
// amountOut). amount_in = amountOut * N / SCALE + 1 again (amountOut is
// a u128 here).
fn fe_rebal_em(a: u64) -> u64 {
    fe_init();
    let ub = fe_bw(16);
    w_to_be(ub, 0, a);
    let ut = ub + 12;
    let vb = fe_bw(17);
    w_to_be(vb, 0, a + 32);
    let vt = vb + 12;
    let tb = fe_bw(18);
    w_to_be(tb, 0, a + 96);
    let to20 = tb + 12;
    let cb = fe_bw(19);
    w_to_be(cb, 0, a + 128);
    let caller20 = cb + 12;
    let aout = a + 64;
    let ain = np_tw(43);
    let t = np_tw(44);
    w_set64(t, 9985);
    w_mul(ain, aout, t);
    w_set64(t, 10000);
    w_div(ain, ain, t);
    w_set64(t, 1);
    w_add(ain, ain, t);
    if np_is_tip20(vt) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    // system_transfer_from(fee manager, caller, amount_in) on the validator token
    let r = np_t20_validate(vt, 0, caller20, hd_a_fm, ain);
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
    r = np_t20_transfer(ut, hd_a_fm, 0, to20, aout, 0);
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
    return np_emit(hd_a_fm, 4, tp, d, 64);
}

// burn's and mint's inputs (gen0's, node input .. host .. metered), at the
// token's key word k0: validate_usd_currency (InvalidToken for a non-TIP-20
// prefix, else currency() == "USD" into np_flag), and from T8 the
// authorizations under the token's policy (PolicyForbids; np_flag 1, and
// before T8 with no read) of the call's arguments (fe_args, the witness
// host's: userToken, validatorToken, amount, to, the caller).
var fe_args: u64;

fn fe_usd_chk(k0: u64) -> u64 {
    fe_init();
    let p = fe_bw(19);
    w_to_be(p, 0, k0);
    let t = p + 12;
    if np_is_tip20(t) == 0 {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    return np_t20_is_usd(t);
}

// The policy of the token at k0 (T8+): its id into
// tlg_tip403_registry_rd_view_out; np_uns(164) before the witness host.
fn fe_pol_in(k0: u64) -> u64 {
    if fe_args == 0 {
        return np_uns(164);                     // unreachable: the witness host sets it first
    }
    let p = fe_bw(19);
    w_to_be(p, 0, k0);
    return tlg_tip403_registry_do_token_policy_id(p + 12);
}

// Argument word k's address (fe_args + 32 k) at scratch word s.
fn fe_arg20(k: u64, s: u64) -> u64 {
    let b = fe_bw(s);
    w_to_be(b, 0, fe_args + 32 * k);
    return b + 12;
}

// burn: the caller a sender.
fn fe_sender_in(k0: u64) -> u64 {
    fe_init();
    np_flag = 1;
    if gas_tempo < Fork.T8 {
        return NP_OK;
    }
    let r = fe_pol_in(k0);
    if r != NP_OK {
        return r;
    }
    r = fe_auth1(tlg_tip403_registry_rd_view_out, fe_arg20(4, 20), NP_ROLE_SENDER);
    np_flag = 1;
    return r;
}

// mint, the user token: the caller a sender, the fee manager and to
// recipients.
fn fe_mint_ut_in(k0: u64) -> u64 {
    fe_init();
    np_flag = 1;
    if gas_tempo < Fork.T8 {
        return NP_OK;
    }
    let r = fe_pol_in(k0);
    if r != NP_OK {
        return r;
    }
    let pid = tlg_tip403_registry_rd_view_out;
    r = fe_auth1(pid, fe_arg20(4, 20), NP_ROLE_SENDER);
    if r != NP_OK {
        return r;
    }
    r = fe_auth1(pid, hd_a_fm, NP_ROLE_RECIPIENT);
    if r != NP_OK {
        return r;
    }
    r = fe_auth1(pid, fe_arg20(3, 21), NP_ROLE_RECIPIENT);
    np_flag = 1;
    return r;
}

// mint, the validator token: to a recipient.
fn fe_mint_vt_in(k0: u64) -> u64 {
    fe_init();
    np_flag = 1;
    if gas_tempo < Fork.T8 {
        return NP_OK;
    }
    let r = fe_pol_in(k0);
    if r != NP_OK {
        return r;
    }
    r = fe_auth1(tlg_tip403_registry_rd_view_out, fe_arg20(3, 21), NP_ROLE_RECIPIENT);
    np_flag = 1;
    return r;
}

// burn's and mint's witness host: the pool id (fe_pid_host), and the
// arguments for their inputs and host steps.
fn fe_pid_args(a: u64) -> u64 {
    fe_args = a;
    return fe_pid_host(a);
}

// mint's host step (node hook mint step, v the amount), where the reference
// transfers: system_transfer_from(fee manager, caller, amount) on the
// validator token.
fn fe_mint_xfer(v: u64) -> u64 {
    fe_init();
    let vt = fe_arg20(1, 17);
    let caller20 = fe_arg20(4, 20);
    if np_is_tip20(vt) == 0 {                    // usd_ok proved it; Tip20Addr wants it here
        return np_rev(FE_E_INVALID_TOKEN);
    }
    let r = np_t20_validate(vt, 0, caller20, hd_a_fm, v);
    if r != NP_OK {
        return r;
    }
    return np_t20_move(vt, caller20, hd_a_fm, v);
}

// mint's step after the op: Mint(caller, to, userToken, validatorToken,
// amount, liquidity), the liquidity in the ghost out.
fn fe_mint_em(a: u64) -> u64 {
    fe_init();
    fe_args = 0;
    let ub = fe_bw(16);
    w_to_be(ub, 0, a);
    let vb = fe_bw(17);
    w_to_be(vb, 0, a + 32);
    let tb = fe_bw(18);
    w_to_be(tb, 0, a + 96);
    let cb = fe_bw(20);
    w_to_be(cb, 0, a + 128);
    let liq = np_tw(43);
    tlg_fee_manager_node_get(liq, tlg_fee_manager_node_S_out, a, a);
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_mint, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, tb + 12, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, ub + 12, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, vb + 12, 20);
    let d = fe_b + 640;
    hd_zero(d, 12);
    hd_copy(d + 12, cb + 12, 20);
    w_to_be(d, 32, a + 64);
    w_to_be(d, 64, liq);
    return np_emit(hd_a_fm, 4, tp, d, 96);
}

// burn's step after the op (gen0's burn: the checks and the writes; a:
// userToken, validatorToken, liquidity, to, the caller; the amounts in its
// ghosts out and out_b): the user token's transfer of its amount to to,
// the validator token's, Burn(caller, userToken, validatorToken, amounts,
// liquidity, to).
fn fe_burn_em(a: u64) -> u64 {
    fe_init();
    fe_args = 0;
    let ub = fe_bw(16);
    w_to_be(ub, 0, a);
    let ut = ub + 12;
    let vb = fe_bw(17);
    w_to_be(vb, 0, a + 32);
    let vt = vb + 12;
    let tb = fe_bw(18);
    w_to_be(tb, 0, a + 96);
    let to20 = tb + 12;
    let cb = fe_bw(20);
    w_to_be(cb, 0, a + 128);
    let au = np_tw(43);
    let av = np_tw(44);
    tlg_fee_manager_node_get(au, tlg_fee_manager_node_S_out, a, a);
    tlg_fee_manager_node_get(av, tlg_fee_manager_node_S_out_b, a, a);
    if np_is_tip20(ut) == 0 || np_is_tip20(vt) == 0 {   // usd_ok proved both; Tip20Addr wants it here
        return np_rev(FE_E_INVALID_TOKEN);
    }
    let r = np_t20_transfer(ut, hd_a_fm, 0, to20, au, 0);
    if r != NP_OK {
        return r;
    }
    r = np_t20_transfer(vt, hd_a_fm, 0, to20, av, 0);
    if r != NP_OK {
        return r;
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_burn, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, cb + 12, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, ut, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, vt, 20);
    let d = fe_b + 640;
    w_to_be(d, 0, au);
    w_to_be(d, 32, av);
    w_to_be(d, 64, a + 64);
    hd_zero(d + 96, 12);
    hd_copy(d + 108, to20, 20);
    return np_emit(hd_a_fm, 4, tp, d, 128);
}

@legacy;
