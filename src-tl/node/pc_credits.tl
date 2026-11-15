// node pc_credits.tl: the StorageCredits precompile 0x1060.. (TIP-1060, T7+)
// at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/storage_credits/{mod.rs,dispatch.rs}.
//
// balanceOf(account) reads the persistent slot keyed by the left-padded
// account (a u64). The account's transient state word at the same key
// holds mode (limb 0, low byte; above 2: InvalidMode), budget (limb 1) and
// pending refunds (limb 3): modeOf and budgetOf read it, setMode(mode)
// writes the mode with budget u64::MAX for Direct and 0 otherwise,
// setBudget(credits) writes Direct with that budget; both keep the pending
// refunds. An out-of-range Mode decodes (Alloy's __Invalid) and reverts
// InvalidMode in set_mode, before any read.

const SC_E_INVALID_MODE = 0xa0042b17;   // InvalidMode()

var sc_b: u64;
var sc_a: u64;

@once @trusted("word k of sc_b, allocated here on first use (nd_alloc(32 * 4)); k <= 3") @span(return, 32) @pre(k <= 3) fn sc_w(k: u64) -> u64 {
    if sc_b == 0 {
        sc_b = nd_alloc(32 * 4);
        sc_a = np_c20(0x10600000);
    }
    return sc_b + 32 * k;
}

// The transient state word of owner20 into sc_w(1) (credit_state_of).
fn sc_state(owner20: u64) -> u64 {
    let k = sc_w(0);
    hd_zero(k, 12);
    hd_copy(k + 12, owner20, 20);
    let v = sc_w(1);
    let r = np_tload(sc_a, k, v);
    if r != NP_OK {
        return r;
    }
    if load8(v + 31) > 2 {
        return np_rev(SC_E_INVALID_MODE);
    }
    return NP_OK;
}

// write_mode_with_budget(owner, mode, budget).
fn sc_write(owner20: u64, mode: u64, budget: u64) -> u64 {
    let r = sc_state(owner20);
    if r != NP_OK {
        return r;
    }
    let v = sc_w(1);
    hd_zero(v + 8, 24);
    hd_put64be(v + 16, budget);
    hd_put64be(v + 24, mode);
    if ev_use(gp(GP_WARM)) == 0 {
        return NP_OOG;
    }
    let aw = np_tw(62);
    w_from_be(aw, sc_a, 0, 20);
    let kw = np_tw(61);
    w_from_be(kw, sc_w(0), 0, 32);
    let t1 = sx_sfind(1, sx_slot(aw), kw, 1);
    if t1 == 0 {
        rt_fatal(95); return NP_OOG;
    }
    if t1 > SX_MAXT {
        rt_fatal(95); return NP_OOG;
    }
    let te = t1 - 1;
    let vw = np_tw(60);
    w_from_be(vw, v, 0, 32);
    sx_t_write(te, vw);
    np_out_len = 0;
    return NP_OK;
}

fn np_credits(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_CREDITS, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel == 0x70a08231 || sel == 0x13668995 || sel == 0x7865e71f {
        // balanceOf(address) / modeOf(address) / budgetOf(address)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let a = np_arg_addr(inp, 0);
        if sel == 0x70a08231 {
            let k = sc_w(2);
            hd_zero(k, 12);
            hd_copy(k + 12, a, 20);
            let v = sc_w(3);
            r = np_sload(sc_a, k, v);
            if r != NP_OK {
                return r;
            }
            return np_ret64(np_be(v + 24, 8));
        }
        r = sc_state(a);
        if r != NP_OK {
            return r;
        }
        if sel == 0x13668995 {
            return np_ret64(load8(sc_w(1) + 31));
        }
        return np_ret64(np_be(sc_w(1) + 16, 8));
    }
    if sel == 0x21175b4a {
        // setMode(Mode): a uint8 word; from T11 strict decoding rejects a
        // dirty word or a reserved mode (above 2) before the static check,
        // while before T11 the low byte decodes (above 2: __Invalid) and
        // set_mode reverts InvalidMode
        if np_need(n, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0), 31) == 0) {
            return np_rev_empty();
        }
        if gas_tempo >= Fork.T11 && load8(np_arg(inp, 0) + 31) > 2 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        let m = load8(np_arg(inp, 0) + 31);
        if m > 2 {
            return np_rev(SC_E_INVALID_MODE);
        }
        let b = 0;
        if m == 2 {
            b = 0xffffffffffffffff;
        }
        return sc_write(caller20, m, b);
    }
    if sel == 0xffe295c3 {
        // setBudget(uint64): before T11 the low 8 bytes of the word
        if np_need(n, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0), 24) == 0) {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return sc_write(caller20, 2, np_be(np_arg(inp, 0) + 24, 8));
    }
    return np_unknown_sel(sel);
}
@legacy;
