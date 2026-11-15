// The stablecoin DEX's checked tl-ledger program
// (examples/precompiles/stablecoin_dex.tl) in the node: the module gen0
// generates from it (node/pc_lg_stablecoin_dex.tl, prefix tlg_stablecoin_dex)
// runs withdraw(token, amount) from T8, for every token (the program's
// withdraw_quote for pathUSD, withdraw_base for any other: the two ops are
// the same check on the token's internal balance), with its balance cell on
// the DEX's balances[user][token] and its externs on the token's own
// transfer.
//
// Gas: the reference (StablecoinDEX::withdraw) loads the balance, checks
// it, decrements it (sub_balance: a second, warm load and the store) and
// then transfers the token, whose own checks (paused, then the TIP-403
// policy) come after that store. The program reads the balance (the first
// load, charged; its reread for -= is free), then the pause flag and the
// policy verdict, then puts the balance. So the pause hook runs the
// reference's decrement and transfer at that point and reads the verdicts
// off the transfer's result, and the program's later puts are not repeated
// (each is checked to equal the stored value). The internal-balance total
// is a ghost cell: it reads as the user's balance (sum(base_bal) is at least
// it) and is never stored.
//
// A node check that halts or reverts in a hook other than the transfer's
// pause or policy revert aborts the module: later gets read zero and puts do
// nothing, and the embedder returns that check's own result. ContractPaused
// and PolicyForbids return the transfer's own revert (np_out holds it).

var lg_dx_tok: u64;
var lg_dx_user: u64;
var lg_dx_amt: u64;
var lg_dx_abort: u64;
var lg_dx_bal: u64;         // the balance word, once loaded
var lg_dx_have: u64;
var lg_dx_xfer: u64;        // 0 not yet, 1 done (ok), 2 paused, 3 policy
var lg_dx_res: u64;         // the transfer's result
var lg_dx_a: u64;           // the op's argument words
var lg_dx_b: u64;           // scratch: 32 bytes

fn lg_dx_init(tok20: u64, user20: u64, amt: u64) -> u64 {
    if lg_dx_a == 0 {
        lg_dx_a = arena_alloc(32 * 4);
        lg_dx_bal = arena_alloc(32);
        lg_dx_b = arena_alloc(32);
    }
    lg_dx_tok = tok20;
    lg_dx_user = user20;
    lg_dx_amt = amt;
    lg_dx_abort = 0;
    lg_dx_have = 0;
    lg_dx_xfer = 0;
    lg_dx_res = NP_OK;
    return 0;
}

// The reference's sub_balance and transfer, once, at the program's read of
// the pause flag.
fn lg_dx_transfer() -> u64 {
    if lg_dx_xfer != 0 {
        return 0;
    }
    lg_dx_xfer = 1;
    let r = dx_bal_sub(lg_dx_user, lg_dx_tok, lg_dx_amt);
    if r != NP_OK {
        lg_dx_abort = r;
        return 0;
    }
    r = dx_transfer(lg_dx_tok, lg_dx_user, lg_dx_amt);
    lg_dx_res = r;
    if r == NP_OK {
        return 0;
    }
    if r == NP_REV && np_out_len == 4 && np_be(np_out, 4) == E_PAUSED {
        lg_dx_xfer = 2;
    } else if r == NP_REV && np_out_len == 4 && np_be(np_out, 4) == E_POLICY_FORBIDS {
        lg_dx_xfer = 3;
    } else {
        lg_dx_abort = r;
    }
    return 0;
}

@trusted("hook: the DEX balance cell or token extern a checked stablecoin_dex.tl module reads, with its gas (gen0 module)") fn tlg_stablecoin_dex_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if lg_dx_abort != 0 {
        return lr_zero(d);
    }
    if s == tlg_stablecoin_dex_S_base_bal || s == tlg_stablecoin_dex_S_quote_bal
        || s == tlg_stablecoin_dex_S_base_bal_total || s == tlg_stablecoin_dex_S_quote_bal_total {
        if lg_dx_have == 0 {
            let r = dx_bal_read(lg_dx_bal, lg_dx_user, lg_dx_tok);
            if r != NP_OK {
                lg_dx_abort = r;
                return lr_zero(d);
            }
            lg_dx_have = 1;
        }
        return lr_copy(d, lg_dx_bal);
    }
    if s == tlg_stablecoin_dex_S_paused {
        lg_dx_transfer();
        if lg_dx_abort != 0 {
            return lr_zero(d);
        }
        return lr_set(d, lg_dx_xfer == 2, 0, 0, 0);
    }
    if (s == tlg_stablecoin_dex_S_base_ok || s == tlg_stablecoin_dex_S_quote_ok) && lg_dx_xfer != 0 {
        return lr_set(d, lg_dx_xfer != 3, 0, 0, 0);
    }
    lg_dx_abort = NP_OOG;            // withdraw reads no other cell: unreachable
    return lr_zero(d);
}

@trusted("hook: the DEX balance cell a checked stablecoin_dex.tl module writes (stored by the reference's transfer order, gen0 module)") fn tlg_stablecoin_dex_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if lg_dx_abort != 0 {
        return 0;
    }
    if s == tlg_stablecoin_dex_S_base_bal || s == tlg_stablecoin_dex_S_quote_bal {
        // stored by lg_dx_transfer, with this value
        lr_sub(lg_dx_b, lg_dx_bal, lg_dx_amt);
        if lg_dx_xfer != 1 || lr_cmp(lg_dx_b, v) != 1 {
            lg_dx_abort = NP_OOG;    // not the reference's sub_balance: unreachable
        }
        return 0;
    }
    if s == tlg_stablecoin_dex_S_base_bal_total || s == tlg_stablecoin_dex_S_quote_bal_total {
        return 0;                    // ghost
    }
    lg_dx_abort = NP_OOG;            // withdraw writes no other cell: unreachable
    return 0;
}

// withdraw(token, amount) by user20 (pc_dex.tl dx_withdraw), from T8.
fn dx_withdraw_lg(user20: u64, tok20: u64, amt: u64) -> u64 {
    lg_dx_init(tok20, user20, amt);
    let a = lg_dx_a;
    hd_zero(lg_dx_b, 12);
    hd_copy(lg_dx_b + 12, user20, 20);
    w_from_be(a, lg_dx_b, 0, 32);
    lr_copy(a + 32, amt);
    let e = 0;
    if hd_eq(tok20, dx_pusd, 20) {
        e = tlg_stablecoin_dex_withdraw_quote(a);
    } else {
        e = tlg_stablecoin_dex_withdraw_base(a);
    }
    if lg_dx_abort != 0 {
        return lg_dx_abort;
    }
    if e == 0 {
        np_out_len = 0;
        return NP_OK;
    }
    if e == tlg_stablecoin_dex_E_InsufficientBalance {
        return dx_rev(DXE_INSUF_BAL);
    }
    if (e == tlg_stablecoin_dex_E_ContractPaused || e == tlg_stablecoin_dex_E_PolicyForbids) && lg_dx_res != NP_OK {
        return lg_dx_res;
    }
    return NP_OOG;                   // withdraw has no other require: unreachable
}
@legacy;
