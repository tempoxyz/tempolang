// TIP-20's checked tl-ledger program (examples/tip20.tl) in the node: the
// module gen0 generates from it (node/pc_lg_tip20.tl, prefix tlg_tip20) runs
// transfer and transferWithMemo from T8 (the post-T8 balance path the
// program models) for a direct sender (no spender), with its cells on the
// token's storage and its externs on the node's own checks.
//
// Gas: every cell is charged as the reference touches it. The program reads
// a cell again for -= and += right after the require that read it; the
// reference loads it once. So a get of a cell whose last access was a get
// returns that value free, and a put (np_sstore, metered) makes the next get
// load (and charge) again: a transfer to oneself loads, stores, loads and
// stores the one balance, as the reference does. The externs charge what
// their reference checks charge, at the point the program reads them, which
// is the reference's order (validate_transfer): paused, the recipient, the
// policy (np_policy_id, then the sender's and the recipient's
// is_authorized_as, short-circuit as from T2), the access key's spending
// limit (np_kc_authorize) and validate_inbound_or_block, then the debit and
// the credit.
//
// A node check that halts (out of gas) or reverts in a hook, or a blocked
// inbound that sends the funds to the guard (gd_pend), aborts the module:
// later gets read zero and puts do nothing, and the embedder returns the
// check's own result (np_out already holds a revert's data) or, for the
// guard, finishes the transfer as pc_tip20.tl does. No cell was written
// then: the checker proved every require precedes every write, and the
// externs are read only by requires.

const LG_T20_GUARD = 3;
const LG_T20_NC = 8;        // cache entries (a transfer touches at most 3 cells)

var lg_t20_b: u64;          // scratch: 4 words, then the cache
var lg_t20_a: u64;          // the op's argument words
var lg_t20_tok: u64;
var lg_t20_from: u64;
var lg_t20_to: u64;
var lg_t20_amt: u64;
var lg_t20_abort: u64;
var lg_t20_n: u64;
var lg_t20_pid: u64;
var lg_t20_op: u64;
var lg_t20_pre: u64;        // transfer_from: the allowance was consumed at its load
var lg_t20_v: u64;          // a word and its 32 bytes (the consumed allowance)
var lg_t20_z: u64;          // a zero word (a scalar's keys)
var lg_t20_inp: u64;        // permit: the call's argument words (v, r, s)

// Cache entry i: s, fresh, k0 (word), k1 (word), value (word), value (BE).
fn lg_t20_ent(i: u64) -> u64 {
    return lg_t20_b + 128 + 144 * i;
}

fn lg_t20_init(op: u64, tok: u64, from20: u64, to20: u64, amount: u64) -> u64 {
    lg_t20_op = op;
    if lg_t20_b == 0 {
        lg_t20_b = arena_alloc(128 + 144 * LG_T20_NC);
        lg_t20_a = arena_alloc(32 * 5);
        lg_t20_v = arena_alloc(64);
        lg_t20_z = arena_alloc(32);
        lr_zero(lg_t20_z);
    }
    lg_t20_tok = tok;
    lg_t20_from = from20;
    lg_t20_to = to20;
    lg_t20_amt = amount;
    lg_t20_abort = 0;
    lg_t20_n = 0;
    lg_t20_pid = 0;
    lg_t20_pre = 0;
    // TOKEN: this instance's address.
    hd_zero(lg_t20_b, 12);
    hd_copy(lg_t20_b + 12, tok, 20);
    w_from_be(tlg_tip20_const(tlg_tip20_C_TOKEN), lg_t20_b, 0, 32);
    return 0;
}

// The address in key word k, as 20 bytes at d.
fn lg_t20_addr(d: u64, k: u64) -> u64 {
    w_to_be(lg_t20_b + 96, 0, k);
    hd_copy(d, lg_t20_b + 108, 20);
    return d;
}

fn lg_t20_find(s: u64, k0: u64, k1: u64) -> u64 {
    let i = 0;
    while i < lg_t20_n fuel 8 {
        let e = lg_t20_ent(i);
        if load64(e) == s && lr_cmp(e + 16, k0) == 1 && lr_cmp(e + 48, k1) == 1 {
            return i;
        }
        i = i + 1;
    }
    let e = lg_t20_ent(lg_t20_n);
    store64(e, s);
    store64(e + 8, 0);
    lr_copy(e + 16, k0);
    lr_copy(e + 48, k1);
    lg_t20_n = lg_t20_n + 1;
    return lg_t20_n - 1;
}

// The cells transfer and mint touch, which are the token's storage.
fn lg_t20_cell(s: u64) -> u64 {
    return s == tlg_tip20_S_balance || s == tlg_tip20_S_paused || s == tlg_tip20_S_roles || s == tlg_tip20_S_allowance
        || s == tlg_tip20_S_total_supply || s == tlg_tip20_S_supply_cap || s == tlg_tip20_S_permit_nonces;
}

// The token's storage slot of cell (s, k0, k1) at k32 (tip20/mod.rs's
// layout, as pc_tip20.tl's T20_*).
fn lg_t20_slot(k32: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if s == tlg_tip20_S_balance {
        np_bal_slot(k32, lg_t20_addr(lg_t20_b + 32, k0));
    } else if s == tlg_tip20_S_allowance {
        lg_t20_addr(lg_t20_b + 64, k1);
        np_allow_slot(k32, lg_t20_addr(lg_t20_b + 32, k0), lg_t20_b + 64);
    } else if s == tlg_tip20_S_roles {
        hd_map(lg_t20_b + 64, lg_t20_addr(lg_t20_b + 32, k0), 20, T20_ROLES);
        w_to_be(lg_t20_b + 96, 0, k1);
        hd_map2(k32, lg_t20_b + 96, 32, lg_t20_b + 64);
    } else if s == tlg_tip20_S_permit_nonces {
        hd_map(k32, lg_t20_addr(lg_t20_b + 32, k0), 20, T20_NONCES);
    } else if s == tlg_tip20_S_total_supply {
        np_slot(k32, T20_TOTAL);
    } else if s == tlg_tip20_S_supply_cap {
        np_slot(k32, T20_CAP);
    } else {
        np_slot(k32, T20_PAUSED);
    }
    return k32;
}

// An extern's verdict, from the node's own check (metered as it is).
fn lg_t20_extern(s: u64, k0: u64) -> u64 {
    let r = NP_OK;
    if s == tlg_tip20_S_invalid_recipient {
        let a = lg_t20_addr(lg_t20_b + 32, k0);
        return hd_iszero(a, 20) || np_is_tip20(a);
    }
    if s == tlg_tip20_S_may_send {
        r = np_policy_id(lg_t20_tok);
        if r != NP_OK {
            lg_t20_abort = r;
            return 0;
        }
        lg_t20_pid = np_pid;
        r = np_auth_as(lg_t20_pid, lg_t20_from, NP_ROLE_SENDER);
    } else if s == tlg_tip20_S_may_receive {
        r = np_auth_as(lg_t20_pid, lg_t20_to, NP_ROLE_RECIPIENT);
    } else if s == tlg_tip20_S_may_mint_to {
        r = np_policy_id(lg_t20_tok);
        if r != NP_OK {
            lg_t20_abort = r;
            return 0;
        }
        r = np_auth_as(np_pid, lg_t20_to, NP_ROLE_MINT);
    } else if s == tlg_tip20_S_protected {
        // burn_blocked: the reference's own check (np_t20_burn_addr) and
        // its revert, so a protected owner aborts with that revert
        r = np_t20_burn_addr(lg_t20_tok, lg_t20_from);
        if r != NP_OK {
            lg_t20_abort = r;
        }
        return 0;
    } else if s == tlg_tip20_S_block_timestamp {
        return load64(np_env + BE_TIMESTAMP);
    } else if s == tlg_tip20_S_permit_signature_ok {
        // the reference loads the owner's nonce for the digest here: the
        // program's later reads of it are then free
        let en = lg_t20_load(tlg_tip20_S_permit_nonces, lg_t20_a, lg_t20_z);
        if lg_t20_abort != 0 {
            return 0;
        }
        r = np_t20_permit_sig(lg_t20_tok, lg_t20_inp, en + 112);
    } else if s == tlg_tip20_S_root_key_retired {
        r = np_retired_root(lg_t20_from);
    } else if s == tlg_tip20_S_reserved_recipient {
        if lg_t20_op == tlg_tip20_O_transfer {
            r = np_kc_authorize(lg_t20_from, lg_t20_tok, lg_t20_amt);
        }
        if r == NP_OK {
            r = np_t20_inbound(lg_t20_tok, lg_t20_from, lg_t20_to);
        }
        if r == NP_OK && gd_pend {
            r = LG_T20_GUARD;
        }
        if r != NP_OK {
            lg_t20_abort = r;
        }
        return 0;
    } else {
        lg_t20_abort = NP_OOG;       // no other extern is linked here
        return 0;
    }
    if r != NP_OK {
        lg_t20_abort = r;
        return 0;
    }
    return np_flag != 0;
}

@trusted("hook: the TIP-20 storage cell or extern a checked tip20.tl module reads, with its gas (gen0 module)") fn tlg_tip20_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if lg_t20_abort != 0 {
        return lr_zero(d);
    }
    if lg_t20_cell(s) == 0 {
        return lr_set(d, lg_t20_extern(s, k0), 0, 0, 0);
    }
    let e = lg_t20_load(s, k0, k1);
    if lg_t20_abort != 0 {
        return lr_zero(d);
    }
    // mint: the reference loads the total supply right after the issuer
    // check (validate_mint), before paused and the policy.
    if lg_t20_op == tlg_tip20_O_mint && s == tlg_tip20_S_roles && lr_iszero(e + 80) == 0 {
        lg_t20_load(tlg_tip20_S_total_supply, lg_t20_z, lg_t20_z);
    }
    // transfer_from: the reference consumes the allowance as it checks it
    // (consume_allowance, before validate_inbound_or_block): the store
    // happens here, and the program's own store of the same value later is
    // not repeated.
    if s == tlg_tip20_S_allowance && lg_t20_pre == 0 {
        lg_t20_pre = 1;
        if lr_cmp(lg_t20_amt, e + 80) != 2 && hd_is_max32(e + 112) == 0 {
            lr_sub(lg_t20_v, e + 80, lg_t20_amt);
            w_to_be(lg_t20_v + 32, 0, lg_t20_v);
            let r = np_sstore(lg_t20_tok, lg_t20_slot(lg_t20_b, s, k0, k1), lg_t20_v + 32);
            if r != NP_OK {
                lg_t20_abort = r;
                return lr_zero(d);
            }
            lg_t20_pre = 2;
        }
    }
    return lr_copy(d, e + 80);
}

// Cell (s, k0, k1)'s cache entry, loaded (and charged) unless the cell's
// last access was a load.
fn lg_t20_load(s: u64, k0: u64, k1: u64) -> u64 {
    let e = lg_t20_ent(lg_t20_find(s, k0, k1));
    if load64(e + 8) == 0 {
        let r = np_sload(lg_t20_tok, lg_t20_slot(lg_t20_b, s, k0, k1), e + 112);
        if r != NP_OK {
            lg_t20_abort = r;
            return e;
        }
        w_from_be(e + 80, e + 112, 0, 32);
        store64(e + 8, 1);
    }
    return e;
}

@trusted("hook: the TIP-20 storage cell a checked tip20.tl module writes, with its gas (gen0 module)") fn tlg_tip20_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if lg_t20_abort != 0 {
        return 0;
    }
    if s == tlg_tip20_S_allowance && lg_t20_op == tlg_tip20_O_approve {
        // approve: the reference loads the old allowance for the access
        // key's spending limit (np_kc_approve), then stores the new one
        let ea = lg_t20_load(s, k0, k1);
        if lg_t20_abort != 0 {
            return 0;
        }
        let ra = np_kc_approve(lg_t20_from, lg_t20_tok, ea + 80, v);
        if ra != NP_OK {
            lg_t20_abort = ra;
            return 0;
        }
        return lg_t20_store(s, k0, k1, v);
    }
    if lg_t20_op == tlg_tip20_O_permit && (s == tlg_tip20_S_allowance || s == tlg_tip20_S_permit_nonces) {
        return lg_t20_store(s, k0, k1, v);
    }
    if s == tlg_tip20_S_allowance {
        // stored at its load (lg_t20_pre 2), with this value
        let e0 = lg_t20_ent(lg_t20_find(s, k0, k1));
        lr_sub(lg_t20_b + 64, e0 + 80, lg_t20_amt);
        if lg_t20_pre != 2 || lr_cmp(lg_t20_b + 64, v) != 1 {
            lg_t20_abort = NP_OOG;   // not the reference's consume: unreachable
        }
        return 0;
    }
    if s != tlg_tip20_S_balance && s != tlg_tip20_S_total_supply {
        lg_t20_abort = NP_OOG;       // the linked ops write no other cell
        return 0;
    }
    return lg_t20_store(s, k0, k1, v);
}

// Cell (s, k0, k1) = word v, stored (and charged); the next get loads again.
fn lg_t20_store(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    let e = lg_t20_ent(lg_t20_find(s, k0, k1));
    lr_copy(e + 80, v);
    w_to_be(e + 112, 0, v);
    store64(e + 8, 0);
    let r = np_sstore(lg_t20_tok, lg_t20_slot(lg_t20_b, s, k0, k1), e + 112);
    if r != NP_OK {
        lg_t20_abort = r;
    }
    return 0;
}

// transfer(to0, amount) by from20 with no spender (pc_tip20.tl
// np_t20_transfer), from T8: the checked program's transfer between the
// recipient's resolution and the events.
fn np_t20_transfer_lg(tok: u64, from20: u64, spender20: u64, to0: u64, amount: u64, memo32: u64, ret: u64) -> u64 {
    let r = np_t20_recipient(to0);
    if r != NP_OK {
        return r;
    }
    let to20 = np_t20_rto(to0);
    let op = tlg_tip20_O_transfer;
    if spender20 != 0 {
        op = tlg_tip20_O_transfer_from;
    }
    lg_t20_init(op, tok, from20, to20, amount);
    // the arguments: [spender,] from, to, amount, memo
    let a = lg_t20_a;
    let p = a;
    hd_zero(lg_t20_b, 12);
    if spender20 != 0 {
        hd_copy(lg_t20_b + 12, spender20, 20);
        w_from_be(p, lg_t20_b, 0, 32);
        p = p + 32;
    }
    hd_copy(lg_t20_b + 12, from20, 20);
    w_from_be(p, lg_t20_b, 0, 32);
    hd_copy(lg_t20_b + 12, to20, 20);
    w_from_be(p + 32, lg_t20_b, 0, 32);
    lr_copy(p + 64, amount);
    if memo32 != 0 {
        w_from_be(p + 96, memo32, 0, 32);
    }
    let e = 0;
    if spender20 != 0 && memo32 != 0 {
        e = tlg_tip20_transfer_from_with_memo(a);
    } else if spender20 != 0 {
        e = tlg_tip20_transfer_from(a);
    } else if memo32 != 0 {
        e = tlg_tip20_transfer_with_memo(a);
    } else {
        e = tlg_tip20_transfer(a);
    }
    if lg_t20_abort == LG_T20_GUARD {
        // validate_inbound_or_block blocked the recipient: the funds go to
        // the guard, as in pc_tip20.tl's transfer.
        r = np_t20_move(tok, from20, np_a_guard, amount);
        if r != NP_OK {
            return r;
        }
        r = gd_store(tok, amount, 0, memo32);
        if r != NP_OK {
            return r;
        }
        if ret {
            return np_ret_true();
        }
        np_out_len = 0;
        return NP_OK;
    }
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e == tlg_tip20_E_ContractPaused {
        return np_rev(E_PAUSED);
    }
    if e == tlg_tip20_E_InvalidRecipient {
        return np_rev(E_INVALID_RECIPIENT);
    }
    if e == tlg_tip20_E_PolicyForbids {
        return np_rev(E_POLICY_FORBIDS);
    }
    if e == tlg_tip20_E_InsufficientAllowance {
        return np_rev(E_INSUFFICIENT_ALLOWANCE);
    }
    if e == tlg_tip20_E_InsufficientBalance {
        // InsufficientBalance(current, amount, token)
        let c = lg_t20_ent(lg_t20_find(tlg_tip20_S_balance, p, lg_t20_z));
        np_rev(E_INSUFFICIENT_BALANCE);
        hd_copy(np_out + 4, c + 112, 32);
        w_to_be(np_out, 36, amount);
        hd_zero(np_out + 68, 12);
        hd_copy(np_out + 80, tok, 20);
        np_out_len = 100;
        return NP_REV;
    }
    if e == LR_FAULT {
        // the credit's overflow (sinc), which the program's invariants rule out
        return np_rev(E_SUPPLY_CAP);
    }
    if e != 0 {
        return np_rev(E_ADDRESS_RESERVED);
    }
    r = np_t20_ev(tok, np_t_transfer, from20, np_t20_evto(to20), 2, amount);
    if r != NP_OK {
        return r;
    }
    if memo32 != 0 {
        r = np_t20_ev_memo(tok, from20, to0, amount, memo32);
        if r != NP_OK {
            return r;
        }
    }
    r = np_t20_hop(tok, amount);
    if r != NP_OK {
        return r;
    }
    if ret {
        return np_ret_true();
    }
    np_out_len = 0;
    return NP_OK;
}

// mint(to0, amount) by sender20 (pc_tip20.tl np_t20_mint), from T8: the
// checked program's mint between the recipient's resolution and the events;
// a blocked inbound finishes as pc_tip20.tl's mint (np_t20_mint_rest), from
// the total supply the module loaded.
fn np_t20_mint_lg(tok: u64, sender20: u64, to0: u64, amount: u64, memo32: u64) -> u64 {
    let r = np_t20_recipient(to0);
    if r != NP_OK {
        return r;
    }
    let to20 = np_t20_rto(to0);
    lg_t20_init(tlg_tip20_O_mint, tok, sender20, to20, amount);
    let a = lg_t20_a;
    hd_zero(lg_t20_b, 12);
    hd_copy(lg_t20_b + 12, sender20, 20);
    w_from_be(a, lg_t20_b, 0, 32);
    hd_copy(lg_t20_b + 12, to20, 20);
    w_from_be(a + 32, lg_t20_b, 0, 32);
    lr_copy(a + 64, amount);
    let e = 0;
    if memo32 != 0 {
        w_from_be(a + 96, memo32, 0, 32);
        e = tlg_tip20_mint_with_memo(a);
    } else {
        e = tlg_tip20_mint(a);
    }
    if lg_t20_abort == LG_T20_GUARD {
        let t = lg_t20_ent(lg_t20_find(tlg_tip20_S_total_supply, lg_t20_z, lg_t20_z));
        return np_t20_mint_rest(tok, to0, to20, amount, memo32, t + 80);
    }
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e == tlg_tip20_E_Unauthorized {
        return np_rev(E_UNAUTHORIZED);
    }
    if e == tlg_tip20_E_ContractPaused {
        return np_rev(E_PAUSED);
    }
    if e == tlg_tip20_E_InvalidRecipient {
        return np_rev(E_INVALID_RECIPIENT);
    }
    if e == tlg_tip20_E_PolicyForbids {
        return np_rev(E_POLICY_FORBIDS);
    }
    if e == tlg_tip20_E_UnderOverflow {
        return np_t20_ovf();
    }
    if e == tlg_tip20_E_SupplyCapExceeded || e == LR_FAULT {
        // LR_FAULT: a supply above the cap (cap - total underflows), which
        // the program's invariants rule out; the reference reports the cap
        return np_rev(E_SUPPLY_CAP);
    }
    if e != 0 {
        return np_rev(E_ADDRESS_RESERVED);
    }
    let z = lg_t20_b + 64;
    hd_zero(z, 32);
    r = np_t20_ev(tok, np_t_transfer, z, np_t20_evto(to20), 2, amount);
    if r != NP_OK {
        return r;
    }
    if memo32 != 0 {
        r = np_t20_ev_memo(tok, z, to0, amount, memo32);
        if r != NP_OK {
            return r;
        }
    }
    r = np_t20_ev(tok, np_t_mint, to0, 0, 1, amount);
    if r != NP_OK {
        return r;
    }
    r = np_t20_hop(tok, amount);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}


// approve(spender, amount) by owner20 (pc_tip20.tl np_t20_approve), from T8:
// the program's one store, the old allowance loaded for the access key's
// spending limit in the put hook, then the Approval event.
fn np_t20_approve_lg(tok: u64, owner20: u64, spender20: u64, amount: u64) -> u64 {
    lg_t20_init(tlg_tip20_O_approve, tok, owner20, spender20, amount);
    let a = lg_t20_a;
    hd_zero(lg_t20_b, 12);
    hd_copy(lg_t20_b + 12, owner20, 20);
    w_from_be(a, lg_t20_b, 0, 32);
    hd_copy(lg_t20_b + 12, spender20, 20);
    w_from_be(a + 32, lg_t20_b, 0, 32);
    lr_copy(a + 64, amount);
    let e = tlg_tip20_approve(a);
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e != 0 {
        return NP_OOG;               // approve has no require: unreachable
    }
    let r = np_t20_ev(tok, np_t_approval, owner20, spender20, 2, amount);
    if r != NP_OK {
        return r;
    }
    return np_ret_true();
}

// InsufficientBalance(current, amount, token), current the cached cell.
fn lg_t20_insufficient(tok: u64, s: u64, k: u64, amount: u64) -> u64 {
    let c = lg_t20_ent(lg_t20_find(s, k, lg_t20_z));
    np_rev(E_INSUFFICIENT_BALANCE);
    hd_copy(np_out + 4, c + 112, 32);
    w_to_be(np_out, 36, amount);
    hd_zero(np_out + 68, 12);
    hd_copy(np_out + 80, tok, 20);
    np_out_len = 100;
    return NP_REV;
}

// burn(amount) / burnWithMemo by sender20 (np_t20_burn), from T8.
fn np_t20_burn_lg(tok: u64, sender20: u64, amount: u64, memo32: u64) -> u64 {
    lg_t20_init(tlg_tip20_O_burn, tok, sender20, sender20, amount);
    let a = lg_t20_a;
    hd_zero(lg_t20_b, 12);
    hd_copy(lg_t20_b + 12, sender20, 20);
    w_from_be(a, lg_t20_b, 0, 32);
    lr_copy(a + 32, amount);
    let e = 0;
    if memo32 != 0 {
        lg_t20_op = tlg_tip20_O_burn_with_memo;
        w_from_be(a + 64, memo32, 0, 32);
        e = tlg_tip20_burn_with_memo(a);
    } else {
        e = tlg_tip20_burn(a);
    }
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e == tlg_tip20_E_ContractPaused {
        return np_rev(E_PAUSED);
    }
    if e == tlg_tip20_E_Unauthorized {
        return np_rev(E_UNAUTHORIZED);
    }
    if e == tlg_tip20_E_InsufficientBalance {
        return lg_t20_insufficient(tok, tlg_tip20_S_balance, a, amount);
    }
    if e != 0 {
        // LR_FAULT: total supply below a balance, which the invariants rule
        // out; the reference's supply check reports it
        return lg_t20_insufficient(tok, tlg_tip20_S_total_supply, lg_t20_z, amount);
    }
    let z = lg_t20_b + 64;
    hd_zero(z, 32);
    let r = np_t20_ev(tok, np_t_transfer, sender20, np_t20_evto(z), 2, amount);
    if r != NP_OK {
        return r;
    }
    if memo32 != 0 {
        r = np_t20_ev_memo(tok, sender20, z, amount, memo32);
        if r != NP_OK {
            return r;
        }
    }
    r = np_t20_ev(tok, np_t_burn, sender20, 0, 1, amount);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// burnBlocked(from, amount) by sender20 with the protected check
// (np_t20_burn_blocked_x chk 1), from T8; the guard's receipt burn stays
// hand-written.
fn np_t20_burn_blocked_lg(tok: u64, sender20: u64, from20: u64, amount: u64) -> u64 {
    np_t20_role_consts();
    lg_t20_init(tlg_tip20_O_burn_blocked, tok, from20, from20, amount);
    let a = lg_t20_a;
    hd_zero(lg_t20_b, 12);
    hd_copy(lg_t20_b + 12, sender20, 20);
    w_from_be(a, lg_t20_b, 0, 32);
    hd_copy(lg_t20_b + 12, from20, 20);
    w_from_be(a + 32, lg_t20_b, 0, 32);
    lr_copy(a + 64, amount);
    let e = tlg_tip20_burn_blocked(a);
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e == tlg_tip20_E_ContractPaused {
        return np_rev(E_PAUSED);
    }
    if e == tlg_tip20_E_Unauthorized {
        return np_rev(E_UNAUTHORIZED);
    }
    if e == tlg_tip20_E_PolicyForbids {
        return np_rev(E_POLICY_FORBIDS);
    }
    if e == tlg_tip20_E_InsufficientBalance {
        return lg_t20_insufficient(tok, tlg_tip20_S_balance, a + 32, amount);
    }
    if e != 0 {
        return lg_t20_insufficient(tok, tlg_tip20_S_total_supply, lg_t20_z, amount);
    }
    let z = lg_t20_b + 64;
    hd_zero(z, 32);
    let r = np_t20_ev(tok, np_t_transfer, from20, np_t20_evto(z), 2, amount);
    if r != NP_OK {
        return r;
    }
    if np_t_bblk == 0 {
        np_t_bblk = np_c32(0xeff07194896bfa62, 0x54e521809f217f70, 0xdbdd9cefa6b894f5, 0x326af3ce8402c320);
    }
    np_out_len = 0;
    return np_t20_ev(tok, np_t_bblk, from20, 0, 1, amount);
}

// permit(owner, spender, value, deadline, v, r, s) (np_t20_permit), from T8:
// the program's permit with the signature (np_t20_permit_sig over the
// owner's cached nonce) and the retired root key as externs.
fn np_t20_permit_lg(tok: u64, inp: u64) -> u64 {
    let owner = np_arg_addr(inp, 0);
    let spender = np_arg_addr(inp, 1);
    lg_t20_init(tlg_tip20_O_permit, tok, owner, spender, lg_t20_z);
    lg_t20_inp = inp;
    let a = lg_t20_a;
    let i = 0;
    while i < 4 fuel 4 {
        w_from_be(a + 32 * i, np_arg(inp, i), 0, 32);
        i = i + 1;
    }
    let e = tlg_tip20_permit(a);
    if lg_t20_abort != 0 {
        return lg_t20_abort;
    }
    if e == tlg_tip20_E_PermitExpired {
        return np_rev(E_PERMIT_EXPIRED);
    }
    if e == tlg_tip20_E_InvalidSignature {
        return np_rev(E_INVALID_SIG);
    }
    if e == tlg_tip20_E_RootKeyRetired {
        return np_rev_addr(E_ROOT_RETIRED, owner);
    }
    if e == tlg_tip20_E_UnderOverflow {
        return np_t20_ovf();
    }
    if e != 0 {
        return NP_OOG;               // permit has no other require: unreachable
    }
    let r = np_t20_ev(tok, np_t_approval, owner, spender, 2, a + 64);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}
@legacy;
