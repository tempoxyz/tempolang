// The fee manager's checked tl-ledger program (examples/fees.tl) in the
// node: the module gen0 generates from it (node/pc_lg_fees.tl, prefix
// tlg_fees) runs setUserToken, setValidatorToken and distributeFees from T8,
// with its cells on the fee manager's storage and its externs on the node's
// own checks (pc_fee.tl keeps the older forks and the other ops).
//
// Gas: every cell and extern is charged as the reference touches it, at the
// point the program reads it, which is the reference's order:
//   - setValidatorToken: is_tip20 (prefix, then the token's code), the
//     coinbase check (beneficiary), validate_usd_currency, the store;
//   - setUserToken: is_tip20, validate_usd_currency, and the store, which
//     from T3 loads the old token first and skips the store (and the event)
//     when it is unchanged, as the reference's T3 no-op does;
//   - distributeFees: collected_fees[validator][token] is loaded; when it is
//     nonzero the reference zeroes it at once (before is_tip20 and the
//     transfer, relying on the frame's revert), so the get stores zero there
//     and the program's own put of zero later is not repeated. is_tip20 is
//     the prefix check (TIP20Token::from_address). The program's TIP-20 move
//     (paused, the recipient, the policy, the reserved guard, the fee
//     manager's balance, the debit and the credit) is the token's own
//     transfer, which tip20.tl proves and which from T8 runs through its
//     own checked module (pc_t20lg.tl): the first of its externs the
//     program reads (paused) runs np_t20_transfer(token, fee manager,
//     validator, amount) once, and the rest of the move's externs and cells
//     then read as passed and its puts do nothing.
//
// A node check that halts (out of gas) or reverts in a hook aborts the
// module: later gets read zero and puts do nothing, and the embedder returns
// the check's own result (np_out already holds a revert's data).

var lg_fe_b: u64;           // scratch: 4 words
var lg_fe_a: u64;           // the op's argument words
var lg_fe_op: u64;
var lg_fe_abort: u64;
var lg_fe_tok: u64;         // the op's token (20 bytes)
var lg_fe_who: u64;         // the caller (set*) or the validator (distribute)
var lg_fe_amt: u64;         // distribute: the collected fees (a word, then BE)
var lg_fe_got: u64;         // distribute: collected fees loaded (1), zeroed (2)
var lg_fe_moved: u64;       // distribute: the token's transfer ran
var lg_fe_same: u64;        // setUserToken: the stored token is unchanged

fn lg_fe_init(op: u64, who20: u64, tok: u64) -> u64 {
    if lg_fe_b == 0 {
        lg_fe_b = arena_alloc(32 * 4);
        lg_fe_a = arena_alloc(32 * 3);
        lg_fe_amt = arena_alloc(64);
    }
    lg_fe_op = op;
    lg_fe_abort = 0;
    lg_fe_tok = tok;
    lg_fe_who = who20;
    lg_fe_got = 0;
    lg_fe_moved = 0;
    lg_fe_same = 0;
    return 0;
}

// Argument word i = the address at a20.
fn lg_fe_arg(i: u64, a20: u64) -> u64 {
    hd_zero(lg_fe_b, 12);
    hd_copy(lg_fe_b + 12, a20, 20);
    w_from_be(lg_fe_a + 32 * i, lg_fe_b, 0, 32);
    return 0;
}

// A node check's result r: 1 on NP_OK, else the module aborts with it.
fn lg_fe_ok(r: u64) -> u64 {
    if r != NP_OK {
        lg_fe_abort = r;
        return 0;
    }
    return 1;
}

// An extern's verdict, from the node's own check (metered as it is).
fn lg_fe_extern(s: u64) -> u64 {
    if s == tlg_fees_S_is_tip20 {
        if lg_fe_op == tlg_fees_O_distribute_fees {
            return np_is_tip20(lg_fe_tok);
        }
        if lg_fe_ok(fe_is_tip20(lg_fe_tok)) == 0 {
            return 0;
        }
        return np_flag != 0;
    }
    if s == tlg_fees_S_usd {
        if np_is_tip20(lg_fe_tok) == 0 {
            return 0;                // read only after is_tip20 held
        }
        if lg_fe_ok(np_t20_is_usd(lg_fe_tok)) == 0 {
            return 0;
        }
        return np_flag != 0;
    }
    if lg_fe_op == tlg_fees_O_distribute_fees && lg_fe_got == 2 {
        if lg_fe_moved == 0 {
            lg_fe_moved = 1;
            if lg_fe_ok(np_t20_transfer(lg_fe_tok, hd_a_fm, 0, lg_fe_who, lg_fe_amt, 0, 0)) == 0 {
                return 0;
            }
        }
        // the move's checks passed in the token's transfer
        return s == tlg_fees_S_may_send || s == tlg_fees_S_may_receive;
    }
    lg_fe_abort = NP_OOG;            // the linked ops read no other extern
    return 0;
}

@trusted("hook: the fee manager storage cell or extern a checked fees.tl module reads, with its gas (gen0 module)") fn tlg_fees_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if lg_fe_abort != 0 {
        return lr_zero(d);
    }
    if s >= tlg_fees_S_is_tip20 {
        let x = lg_fe_extern(s);
        if lg_fe_abort != 0 {
            return lr_zero(d);
        }
        return lr_set(d, x, 0, 0, 0);
    }
    if lg_fe_op == tlg_fees_O_distribute_fees && s == tlg_fees_S_collected_fees {
        if lg_fe_got == 0 {
            let k = lg_fe_b + 32;
            hd_map(lg_fe_b, lg_fe_who, 20, 2);
            hd_map2(k, lg_fe_tok, 20, lg_fe_b);
            if lg_fe_ok(np_sload(hd_a_fm, k, lg_fe_amt + 32)) == 0 {
                return lr_zero(d);
            }
            w_from_be(lg_fe_amt, lg_fe_amt + 32, 0, 32);
            lg_fe_got = 1;
            if lr_iszero(lg_fe_amt) == 0 {
                hd_zero(lg_fe_b + 64, 32);
                if lg_fe_ok(np_sstore(hd_a_fm, k, lg_fe_b + 64)) == 0 {
                    return lr_zero(d);
                }
                lg_fe_got = 2;
            }
        }
        return lr_copy(d, lg_fe_amt);
    }
    if lg_fe_op == tlg_fees_O_distribute_fees && lg_fe_moved == 1 {
        // the fee manager's holdings, then the validator's balance: the
        // token's transfer moved them
        if s == tlg_fees_S_fm_balance {
            return lr_copy(d, lg_fe_amt);
        }
        if s == tlg_fees_S_balance {
            return lr_zero(d);
        }
    }
    lg_fe_abort = NP_OOG;            // the linked ops read no other cell
    return lr_zero(d);
}

@trusted("hook: the fee manager storage cell a checked fees.tl module writes, with its gas (gen0 module)") fn tlg_fees_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if lg_fe_abort != 0 {
        return 0;
    }
    if lg_fe_op == tlg_fees_O_distribute_fees {
        if s == tlg_fees_S_collected_fees && lg_fe_got == 2 && lr_iszero(v) != 0 {
            return 0;                // zeroed at its load
        }
        if lg_fe_moved == 1 && (s == tlg_fees_S_fm_balance || s == tlg_fees_S_balance) {
            return 0;                // moved by the token's transfer
        }
        lg_fe_abort = NP_OOG;        // not the reference's writes: unreachable
        return 0;
    }
    let slot = 0;
    if s == tlg_fees_S_user_tokens && lg_fe_op == tlg_fees_O_set_user_token {
        slot = 1;
    } else if s != tlg_fees_S_validator_tokens || lg_fe_op != tlg_fees_O_set_validator_token {
        lg_fe_abort = NP_OOG;        // the linked ops write no other cell
        return 0;
    }
    let k = lg_fe_b + 32;
    hd_map(k, lg_fe_who, 20, slot);
    let x = lg_fe_b + 64;
    w_to_be(x, 0, v);
    if slot == 1 && gas_tempo >= TEMPO_T3 {
        let o = lg_fe_b + 96;
        if lg_fe_ok(np_sload(hd_a_fm, k, o)) == 0 {
            return 0;
        }
        if hd_eq(o, x, 32) {
            lg_fe_same = 1;
            return 0;
        }
    }
    lg_fe_ok(np_sstore(hd_a_fm, k, x));
    return 0;
}

// The token-set event (UserTokenSet / ValidatorTokenSet): topic t, then the
// caller and the token.
fn lg_fe_set_ev(t: u64, who20: u64, tok: u64) -> u64 {
    let tp = fe_b + 768;
    hd_copy(tp, t, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, who20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, tok, 20);
    np_out_len = 0;
    return np_emit(hd_a_fm, 3, tp, fe_b, 0);
}

// setUserToken(tok) by caller20 (pc_fee.tl fe_set_user), from T8.
fn fe_set_user_lg(caller20: u64, tok: u64) -> u64 {
    lg_fe_init(tlg_fees_O_set_user_token, caller20, tok);
    lg_fe_arg(0, caller20);
    lg_fe_arg(1, tok);
    let e = tlg_fees_set_user_token(lg_fe_a);
    if lg_fe_abort != 0 {
        return lg_fe_abort;
    }
    if e == tlg_fees_E_InvalidToken {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    if e == tlg_fees_E_InvalidCurrency {
        return np_rev(FE_E_INVALID_CURRENCY);
    }
    if e != 0 {
        return NP_OOG;               // setUserToken has no other require: unreachable
    }
    np_out_len = 0;
    if lg_fe_same != 0 {
        return NP_OK;
    }
    return lg_fe_set_ev(fe_t_user, caller20, tok);
}

// setValidatorToken(tok) by caller20 (pc_fee.tl fe_set_validator), from T8;
// the beneficiary is the block's coinbase.
fn fe_set_validator_lg(caller20: u64, tok: u64) -> u64 {
    lg_fe_init(tlg_fees_O_set_validator_token, caller20, tok);
    lg_fe_arg(0, caller20);
    lg_fe_arg(1, tok);
    lg_fe_arg(2, np_env + BE_COINBASE);
    let e = tlg_fees_set_validator_token(lg_fe_a);
    if lg_fe_abort != 0 {
        return lg_fe_abort;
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
        return NP_OOG;               // setValidatorToken has no other require: unreachable
    }
    return lg_fe_set_ev(fe_t_val, caller20, tok);
}

// distributeFees(validator, token) (pc_fee.tl fe_distribute), from T8:
// TIP-1060 credit minting off for the rest of the call.
fn fe_distribute_lg(val20: u64, tok: u64) -> u64 {
    np_nomint = 1;
    lg_fe_init(tlg_fees_O_distribute_fees, val20, tok);
    lg_fe_arg(0, val20);
    lg_fe_arg(1, tok);
    let e = tlg_fees_distribute_fees(lg_fe_a);
    if lg_fe_abort != 0 {
        return lg_fe_abort;
    }
    if e == tlg_fees_E_InvalidToken {
        return np_rev(FE_E_INVALID_TOKEN);
    }
    if e != 0 {
        return NP_OOG;               // the move's checks ran in the token's transfer: unreachable
    }
    np_out_len = 0;
    if lg_fe_got != 2 {
        return NP_OK;                // nothing collected: no transfer, no event
    }
    if lg_fe_moved == 0 {
        return NP_OOG;               // collected fees but no move: unreachable
    }
    let tp = fe_b + 768;
    hd_copy(tp, fe_t_dist, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, val20, 20);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, tok, 20);
    let d = fe_b + 640;
    hd_copy(d, lg_fe_amt + 32, 32);
    np_out_len = 0;
    return np_emit(hd_a_fm, 3, tp, d, 32);
}
@legacy;
