// The stablecoin DEX's checked tl-ledger program
// (examples/precompiles/stablecoin_dex.tl) in the node: the module gen0
// generates from it (node/pc_lg_stablecoin_dex.tl, prefix tlg_stablecoin_dex)
// runs create_pair (wherever the node creates a pair: createPair and a
// place's validate_or_create_pair) and withdraw(token, amount) from T8,
// withdraw for every token (the program's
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
// create_pair (T8+: every book gets its index at creation): the externs
// are the node's own checks in the reference's order (is_tip20 and the
// account's code, then quote_token, validate_usd_currency of the base, the
// quote's is_tip20 (InvalidToken: an abort with the node's revert) and its
// currency); book_pos[book] reads the book struct (its three slots; 1 when
// it exists) at the key the quote read derives (the embedder cannot know
// the key before that metered read, so the op's book argument is zero and
// the hook keys the cells itself); book_keys_len is book_keys.len(), loaded
// once and then free, as the reference's first load. The put of book_pos
// writes the book struct with book_id = its value, and the put of
// book_keys_len is the reference's push: len loaded again, the element
// stored, then len.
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
var lg_dx_op: u64;
var lg_dx_quote: u64;       // create_pair: the base's quote token (20)
var lg_dx_key: u64;         // create_pair: the book key (32)
var lg_dx_n: u64;           // create_pair: book_keys.len(), once loaded
var lg_dx_haven: u64;

fn lg_dx_init(op: u64, tok20: u64, user20: u64, amt: u64) -> u64 {
    if lg_dx_a == 0 {
        lg_dx_a = arena_alloc(32 * 4);
        lg_dx_bal = arena_alloc(32);
        lg_dx_b = arena_alloc(32);
        lg_dx_quote = arena_alloc(32);
        lg_dx_key = arena_alloc(32);
    }
    lg_dx_op = op;
    lg_dx_haven = 0;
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
    if lg_dx_op == tlg_stablecoin_dex_O_create_pair {
        return lr_set(d, lg_dx_pair_get(s), 0, 0, 0);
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
    if lg_dx_op == tlg_stablecoin_dex_O_create_pair {
        return lg_dx_pair_put(s, v);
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
    lg_dx_init(tlg_stablecoin_dex_O_withdraw_base, tok20, user20, amt);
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

// create_pair's cells and externs (value as a u64; see the header).
fn lg_dx_pair_get(s: u64) -> u64 {
    let base20 = lg_dx_tok;
    let r = NP_OK;
    if s == tlg_stablecoin_dex_S_is_tip20 {
        if np_is_tip20(base20) == 0 {
            return 0;
        }
        r = np_acct_code(base20);
        if r != NP_OK {
            lg_dx_abort = r;
            return 0;
        }
        return np_flag != 0;
    }
    if s == tlg_stablecoin_dex_S_pair_not_usd {
        r = dx_quote_of(base20, lg_dx_quote);
        if r == NP_OK {
            r = dx_usd(base20);
        }
        if r == NP_OK {
            if np_is_tip20(lg_dx_quote) == 0 {
                r = dx_rev(E_INVALID_TOKEN_T20);
            } else {
                r = dx_usd(lg_dx_quote);
            }
        }
        if r == NP_OK {
            dx_book_key(lg_dx_key, base20, lg_dx_quote);
            return 0;
        }
        if r == NP_REV && dx_panic == 0 && np_out_len == 4 && np_be(np_out, 4) == DXE_INVALID_CURRENCY {
            lg_dx_res = r;
            return 1;
        }
        lg_dx_abort = r;
        return 0;
    }
    if s == tlg_stablecoin_dex_S_book_pos {
        let bk = dx_book_new(lg_dx_key);
        r = dx_book_read(bk);
        if r != NP_OK {
            lg_dx_abort = r;
            return 0;
        }
        return dx_book_init(bk);
    }
    if s == tlg_stablecoin_dex_S_book_keys_len {
        if lg_dx_haven == 0 {
            let lv = dx_alloc(32);
            r = dx_sload(dx_k64(DX_KEYS), lv);
            if r != NP_OK {
                lg_dx_abort = r;
                return 0;
            }
            lg_dx_n = np_be(lv + 24, 8);
            lg_dx_haven = 1;
        }
        return lg_dx_n;
    }
    lg_dx_abort = NP_OOG;            // create_pair reads no other cell: unreachable
    return 0;
}

fn lg_dx_pair_put(s: u64, v: u64) -> u64 {
    let r = NP_OK;
    if s == tlg_stablecoin_dex_S_book_pos {
        // the book struct: base, quote, then ticks and book_id = v
        lr_set(lg_dx_b, lg_dx_n + 1, 0, 0, 0);
        if lg_dx_haven == 0 || lr_cmp(v, lg_dx_b) != 1 {
            lg_dx_abort = NP_OOG;    // not the reference's book_id: unreachable
            return 0;
        }
        let bk = dx_book_new(lg_dx_key);
        let v0 = dx_alloc(32);
        hd_copy(v0 + 12, lg_dx_tok, 20);
        r = dx_sstore_group(dx_bslot(bk, 0), v0);
        if r == NP_OK {
            let v1 = dx_alloc(32);
            hd_copy(v1 + 12, lg_dx_quote, 20);
            r = dx_sstore_group(dx_bslot(bk, 1), v1);
        }
        if r == NP_OK {
            let v4 = dx_alloc(32);
            dx_fset(v4, 0, 2, 0x8000);
            dx_fset(v4, 2, 2, 0x7fff);
            dx_fset(v4, 4, 4, lg_dx_n + 1);
            r = dx_sstore_group(dx_bslot(bk, 4), v4);
        }
        if r != NP_OK {
            lg_dx_abort = r;
        }
        return 0;
    }
    if s == tlg_stablecoin_dex_S_book_keys_len {
        // book_keys.push(key): len, element, len + 1
        let lk = dx_k64(DX_KEYS);
        let lv = dx_alloc(32);
        r = dx_sload(lk, lv);
        if r != NP_OK {
            lg_dx_abort = r;
            return 0;
        }
        let n = np_be(lv + 24, 8);
        lr_set(lg_dx_b, n + 1, 0, 0, 0);
        if lr_cmp(v, lg_dx_b) != 1 {
            lg_dx_abort = NP_OOG;    // len moved under the op: unreachable
            return 0;
        }
        let dd = dx_alloc(32);
        keccak256(lk, 32, dd);
        r = dx_sstore(dx_oslot_i(dd, n), lg_dx_key);
        if r == NP_OK {
            r = dx_sstore(lk, dx_k64(n + 1));
        }
        if r != NP_OK {
            lg_dx_abort = r;
        }
        return 0;
    }
    lg_dx_abort = NP_OOG;            // create_pair writes no other cell: unreachable
    return 0;
}

// create_pair(base) (pc_dex.tl dx_create_pair), from T8: the key in dx_key.
fn dx_create_pair_lg(base20: u64) -> u64 {
    lg_dx_init(tlg_stablecoin_dex_O_create_pair, base20, base20, 0);
    let a = lg_dx_a;
    hd_zero(lg_dx_b, 12);
    hd_copy(lg_dx_b + 12, base20, 20);
    w_from_be(a, lg_dx_b, 0, 32);
    lr_zero(a + 32);                 // book: keyed by the hooks (see the header)
    let e = tlg_stablecoin_dex_create_pair(a);
    if lg_dx_abort != 0 {
        return lg_dx_abort;
    }
    if e == tlg_stablecoin_dex_E_InvalidBaseToken {
        return dx_rev(DXE_INVALID_BASE);
    }
    if e == tlg_stablecoin_dex_E_InvalidCurrency && lg_dx_res != NP_OK {
        return lg_dx_res;
    }
    if e == tlg_stablecoin_dex_E_PairAlreadyExists {
        return dx_rev(DXE_PAIR_EXISTS);
    }
    if e != 0 {
        return NP_OOG;               // book_keys.len() past u32: unreachable
    }
    let r = dx_ev_pair(lg_dx_key, base20, lg_dx_quote);
    if r != NP_OK {
        return r;
    }
    let k = dx_alloc(32);
    hd_copy(k, lg_dx_key, 32);
    dx_key = k;
    return NP_OK;
}
@legacy;
