// node np_sys.tl: the system precompile state TIP-20 consults, as the
// TIP-20 precompile reads it (lane node2, child "pc"; see node/pc.tl).
// Reference tempoxyz/tempo 123d4f7 crates/precompiles:
//   tip403_registry/mod.rs  TIP403Registry: policy_id_counter 0,
//     policy_records 1 (base: policy_type u8 | admin; +1 compound: sender,
//     recipient, mint_recipient u64s), policy_set 2, receive_policies 3
//     (config: has u8 | sender_policy_id u64 | sender_policy_type u8 |
//     token_filter_id u64 | token_filter_type u8 | recovery_mode u8; +1
//     recovery address), token_transfer_policies 4 (policy_id u64 | is_set).
//   account_keychain/mod.rs AccountKeychain: keys 0 (signature_type u8 |
//     expiry u64 | enforce_limits | is_revoked | is_admin), spending_limits 1
//     (remaining; +1: max u128 | period u64 | period_end u64, lowest
//     first), transient transaction_key 4, tx_origin 5.
// Packed fields sit lowest-order first: byte offset o of a slot is
// big-endian index 31 - o.

const NP_ROLE_SENDER = 1;
const NP_ROLE_RECIPIENT = 2;
const NP_ROLE_MINT = 3;
const NP_ROLE_TRANSFER = 4;

@trusted("word k of np_b, np_init: arena_alloc(4096); k <= 63 keeps the word in its first 2048 bytes; before the init np_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 63) fn np_pb(k: u64) -> u64 {
    return np_b + 32 * k;
}

// u64 v as a 32-byte big-endian word at p.
@total @span(p, 32) fn np_u64_32(p: u64, v: u64) -> u64 {
    hd_zero(p, 24);
    hd_put64be(p + 24, v);
    return 0;
}

// ---- TIP-403 (tip403_registry/mod.rs) --------------------------------------

// Effective transfer policy id of token tok20 (TIP20Token::transfer_policy_id):
// T9+ the registry's binding when set, else the token's legacy slot 7
// (next_quote_token | transfer_policy_id u64 at offset 20). Into np_pid.
fn np_policy_id(tok20: u64) -> u64 {
    let k = np_pb(40);
    let v = np_pb(41);
    if gas_tempo >= Fork.T9 {
        hd_map(k, tok20, 20, 4);
        let r = np_sload(np_a_403, k, v);
        if r != NP_OK {
            return r;
        }
        if load8(v + 23) != 0 {
            np_pid = np_be(v + 24, 8);
            return NP_OK;
        }
    }
    np_u64_32(k, 7);
    let r2 = np_sload(tok20, k, v);
    if r2 != NP_OK {
        return r2;
    }
    np_pid = np_be(v + 4, 8);
    return NP_OK;
}

// get_policy_data(pid): the base slot into out32 (policy_type at byte 31);
// T2+: an all-zero record with pid >= counter is PolicyNotFound.
fn np_policy_data(pid: u64, out32: u64) -> u64 {
    let k = np_pb(42);
    let kb = np_pb(43);
    np_u64_32(kb, pid);
    hd_map(k, kb, 32, 1);
    let r = np_sload(np_a_403, k, out32);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= Fork.T2 && hd_iszero(out32, 32) {
        let c = np_pb(44);
        np_u64_32(k, 0);
        let r2 = np_sload(np_a_403, k, c);
        if r2 != NP_OK {
            return r2;
        }
        if pid >= np_be(c + 24, 8) {
            return np_rev(0x720caa4f);       // PolicyNotFound()
        }
    }
    return NP_OK;
}

// is_authorized_simple_inner: policy_set[pid][user] read first, then the type.
fn np_simple_inner(pid: u64, user20: u64, ptype: u64) -> u64 {
    let kb = np_pb(45);
    np_u64_32(kb, pid);
    let k1 = np_pb(46);
    hd_map(k1, kb, 32, 2);
    let k2 = np_pb(47);
    hd_map2(k2, user20, 20, k1);
    let v = np_pb(48);
    let r = np_sload(np_a_403, k2, v);
    if r != NP_OK {
        return r;
    }
    let inset = load8(v + 31) != 0;
    if ptype == 0 {
        np_flag = inset;
        return NP_OK;
    }
    if ptype == 1 {
        np_flag = inset == 0;
        return NP_OK;
    }
    // PolicyData::policy_type: before T2 any other type is UnderOverflow;
    // from T2 a COMPOUND here is IncompatiblePolicyType, a type past 2 (a
    // policy created before T2 with an invalid type stores 255)
    // InvalidPolicyType
    return np_403_bad_type(ptype, 1);
}

// policy_type() of a stored type that is neither WHITELIST nor BLACKLIST:
// Panic(0x11) before T2; from T2 InvalidPolicyType past COMPOUND and, when
// cmp_incompat, IncompatiblePolicyType for COMPOUND itself.
fn np_403_bad_type(ptype: u64, cmp_incompat: u64) -> u64 {
    if gas_tempo < Fork.T2 {
        return np_t20_ovf();
    }
    if ptype == 2 && cmp_incompat == 1 {
        return np_rev(0xf1011ef5);           // IncompatiblePolicyType()
    }
    return np_rev(0xcb9f942f);               // InvalidPolicyType()
}

// is_authorized_simple(pid, user, cache): builtin ids, else the type from
// cache (ptype < 256) or get_policy_data.
fn np_simple(pid: u64, user20: u64, ptype: u64) -> u64 {
    if pid == 1 {
        np_flag = 1;
        return NP_OK;
    }
    if pid == 0 {
        np_flag = 0;
        return NP_OK;
    }
    if ptype >= 256 {
        let d = np_pb(49);
        let r = np_policy_data(pid, d);
        if r != NP_OK {
            return r;
        }
        ptype = load8(d + 31);
    }
    return np_simple_inner(pid, user20, ptype);
}

// is_authorized_as(pid, user, role) into np_flag.
fn np_auth_as(pid: u64, user20: u64, role: u64) -> u64 {
    if gas_tempo >= Fork.T6 && hd_eq(user20, np_a_guard, 20) {
        np_flag = 1;
        return NP_OK;
    }
    if pid == 1 {
        np_flag = 1;
        return NP_OK;
    }
    if pid == 0 {
        np_flag = 0;
        return NP_OK;
    }
    let d = np_pb(50);
    let r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    let ty = load8(d + 31);
    if ty == 2 {
        let kb = np_pb(51);
        np_u64_32(kb, pid);
        let k = np_pb(52);
        hd_map(k, kb, 32, 1);
        let k1 = np_pb(53);
        hd_copy(k1, k, 32);
        let one = np_tw(40);
        w_from_be(one, k1, 0, 32);
        let o2 = np_tw(41);
        w_set64(o2, 1);
        w_add(one, one, o2);
        w_to_be(k1, 0, one);
        let c = np_pb(54);
        let r2 = np_sload(np_a_403, k1, c);
        if r2 != NP_OK {
            return r2;
        }
        let sub = 0;
        if role == NP_ROLE_TRANSFER {
            let r3 = np_simple(np_be(c + 24, 8), user20, 256);
            if r3 != NP_OK {
                return r3;
            }
            if gas_tempo >= Fork.T2 && np_flag == 0 {
                return NP_OK;
            }
            let sa = np_flag;
            let r4 = np_simple(np_be(c + 16, 8), user20, 256);
            if r4 != NP_OK {
                return r4;
            }
            np_flag = sa && np_flag;
            return NP_OK;
        }
        if role == NP_ROLE_SENDER {
            sub = np_be(c + 24, 8);
        } else if role == NP_ROLE_RECIPIENT {
            sub = np_be(c + 16, 8);
        } else {
            sub = np_be(c + 8, 8);
        }
        return np_simple(sub, user20, 256);
    }
    return np_simple_inner(pid, user20, ty);
}

// check_receive_policy(token, sender, receiver): np_recv_reason = 0 (none),
// 1 (TOKEN_FILTER) or 2 (RECEIVE_POLICY); a block also reads the recovery
// authority (third-party mode reads receive_policies[receiver] + 1).
var np_recv_reason: u64;
var np_recv_mode: u64;       // recovery mode of a block: 0 originator, 1 receiver, 2 third party

fn np_recv_policy(tok20: u64, sender20: u64, recv20: u64) -> u64 {
    np_recv_reason = 0;
    let k = np_pb(55);
    hd_map(k, recv20, 20, 3);
    let c = np_pb(56);
    let r = np_sload(np_a_403, k, c);
    if r != NP_OK {
        return r;
    }
    if load8(c + 31) == 0 {
        return NP_OK;
    }
    let tf_id = np_be(c + 14, 8);
    let tf_ty = load8(c + 13);
    let sp_id = np_be(c + 23, 8);
    let sp_ty = load8(c + 22);
    let mode = load8(c + 12);
    let r2 = np_simple(tf_id, tok20, tf_ty);
    if r2 != NP_OK {
        return r2;
    }
    if np_flag == 0 {
        np_recv_reason = 1;
    } else {
        let r3 = np_simple(sp_id, sender20, sp_ty);
        if r3 != NP_OK {
            return r3;
        }
        if np_flag == 0 {
            np_recv_reason = 2;
        }
    }
    np_recv_mode = mode;
    if np_recv_reason != 0 && mode == 2 {
        let kw = np_tw(42);
        w_from_be(kw, k, 0, 32);
        let one = np_tw(43);
        w_set64(one, 1);
        w_add(kw, kw, one);
        w_to_be(k, 0, kw);
        return np_sload(np_a_403, k, np_pb(57));
    }
    return NP_OK;
}

// ---- AccountKeychain (account_keychain/mod.rs) -----------------------------

// authorize_transfer(account, token, amount word): the transaction's access
// key spends from its limit when account is the tx origin.
fn np_kc_authorize(acct20: u64, tok20: u64, amount: u64) -> u64 {
    let k = np_pb(30);
    let key = np_pb(31);
    np_u64_32(k, 4);
    let r = np_tload(np_a_kc, k, key);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(key, 32) {
        return NP_OK;
    }
    let org = np_pb(32);
    np_u64_32(k, 5);
    let r2 = np_tload(np_a_kc, k, org);
    if r2 != NP_OK {
        return r2;
    }
    if hd_eq(acct20, org + 12, 20) == 0 {
        return NP_OK;
    }
    return np_kc_spend(acct20, key + 12, tok20, amount);
}

// authorize_approve: only an increase of the allowance spends.
fn np_kc_approve(acct20: u64, tok20: u64, old: u64, new: u64) -> u64 {
    let k = np_pb(30);
    let key = np_pb(31);
    np_u64_32(k, 4);
    let r = np_tload(np_a_kc, k, key);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(key, 32) {
        return NP_OK;
    }
    let org = np_pb(32);
    np_u64_32(k, 5);
    let r2 = np_tload(np_a_kc, k, org);
    if r2 != NP_OK {
        return r2;
    }
    if hd_eq(acct20, org + 12, 20) == 0 {
        return NP_OK;
    }
    if w_gt(new, old) == 0 {
        return NP_OK;
    }
    let inc = np_tw(30);
    w_sub(inc, new, old);
    return np_kc_spend(acct20, key + 12, tok20, inc);
}

// verify_and_update_spending(account, key, token, amount word).
fn np_kc_spend(acct20: u64, key20: u64, tok20: u64, amount: u64) -> u64 {
    if hd_iszero(key20, 20) {
        return NP_OK;
    }
    let now = load64(np_env + BE_TIMESTAMP);
    // load_active_key
    let s0 = np_pb(33);
    hd_map(s0, acct20, 20, 0);
    let ks = np_pb(34);
    hd_map2(ks, key20, 20, s0);
    let kv = np_pb(35);
    let r = np_sload(np_a_kc, ks, kv);
    if r != NP_OK {
        return r;
    }
    if load8(kv + 21) != 0 {
        return np_rev(0xcdf0b34f);           // KeyAlreadyRevoked()
    }
    let expiry = np_be(kv + 23, 8);
    if expiry == 0 {
        return np_rev(0x5f3f479c);           // KeyNotFound()
    }
    if now >= expiry {
        return np_rev(0x2572e3a9);           // KeyExpired()
    }
    if load8(kv + 22) == 0 {
        return NP_OK;                        // no limits enforced
    }
    let b = np_pb(60);
    hd_copy(b, acct20, 20);
    hd_copy(b + 20, key20, 20);
    let lk = np_pb(36);
    keccak256(b, 40, lk);
    let l0 = np_pb(37);
    hd_map(l0, lk, 32, 1);
    let st = np_pb(38);
    hd_map2(st, tok20, 20, l0);
    let st1 = np_pb(39);
    let sw = np_tw(31);
    w_from_be(sw, st, 0, 32);
    let one = np_tw(32);
    w_set64(one, 1);
    w_add(sw, sw, one);
    w_to_be(st1, 0, sw);
    let rem = np_pb(57);
    let r2 = np_sload(np_a_kc, st, rem);
    if r2 != NP_OK {
        return r2;
    }
    if gas_tempo < Fork.T3 {
        // pre-T3: the row is only its remaining word, and no AccessKeySpend
        let r0 = np_tw(33);
        w_from_be(r0, rem, 0, 32);
        if w_gt(amount, r0) {
            return np_rev(0x8a9e71ea);       // SpendingLimitExceeded()
        }
        w_sub(r0, r0, amount);
        let o0 = np_pb(59);
        w_to_be(o0, 0, r0);
        return np_sstore(np_a_kc, st, o0);
    }
    let pk = np_pb(58);
    let r3 = np_sload(np_a_kc, st1, pk);
    if r3 != NP_OK {
        return r3;
    }
    let period = np_be(pk + 8, 8);
    let pend = np_be(pk, 8);
    let periodic = period != 0;
    let rw = np_tw(33);
    w_from_be(rw, rem, 0, 32);
    if period != 0 {                     // periodic
        if gas_tempo >= Fork.T7 && hd_is_max32(rem) {
            w_zero(rw);
        }
        if now >= pend {
            // compute_next_period_end (saturating)
            let elapsed = 0;
            if now > pend {
                elapsed = now - pend;
            }
            let np = wadd(elapsed / period, 1);
            let adv = TP_MAX;
            if np <= TP_MAX / period {
                adv = wmul(period, np);      // np <= TP_MAX / period
            }
            let ne = TP_MAX;
            if adv <= TP_MAX - pend {
                ne = wadd(pend, adv);        // adv <= TP_MAX - pend
            }
            pend = ne;
            w_zero(rw);
            w_from_be(rw, pk, 16, 16);       // remaining = max
            hd_put64be(pk, pend);
        }
    }
    if w_gt(amount, rw) {
        return np_rev(0x8a9e71ea);           // SpendingLimitExceeded()
    }
    w_sub(rw, rw, amount);
    let out = np_pb(59);
    w_to_be(out, 0, rw);
    let evd = np_evd;
    w_to_be(evd, 0, amount);
    hd_copy(evd + 32, out, 32);
    if periodic {
        if gas_tempo >= Fork.T7 && w_is_zero(rw) {
            let i = 0;
            while i < 32 fuel 32 {
                store8(out + i, 255);
                i = i + 1;
            }
        }
        let r4 = np_sstore(np_a_kc, st, out);
        if r4 != NP_OK {
            return r4;
        }
        // pre-T4 the struct store loads the packed group (max, period,
        // period_end) before writing it
        let rg = np_group_load(np_a_kc, st1);
        if rg != NP_OK {
            return rg;
        }
        let r5 = np_sstore(np_a_kc, st1, pk);
        if r5 != NP_OK {
            return r5;
        }
    } else {
        let r6 = np_sstore(np_a_kc, st, out);
        if r6 != NP_OK {
            return r6;
        }
    }
    // AccessKeySpend(account indexed, publicKey indexed, token indexed, amount, remainingLimit)
    let tp = np_ev;
    hd_copy(tp, np_t_spend, 32);
    hd_zero(tp + 32, 96);
    hd_copy(tp + 44, acct20, 20);
    hd_copy(tp + 76, key20, 20);
    hd_copy(tp + 108, tok20, 20);
    return np_emit(np_a_kc, 4, tp, evd, 64);
}

// ---- other precompiles: not modelled yet -----------------------------------



// ---- TIP403Registry views ----------------------------------------------------

// uint64 argument i into np_pid (its low 8 bytes); 0 = bad: from T11
// (strict decoding) the word must fit.
fn np_arg_u64(inp: u64, i: u64) -> u64 {
    if gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, i), 24) == 0 {
        return 0;
    }
    np_pid = np_be(wadd(np_arg(inp, i), 24), 8);
    return 1;
}

fn np_tip403(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    let since = np_403_since(sel);
    if since == 0 || gas_tempo < since {
        return np_unknown_sel(sel);          // not in ITIP403Registry, or before its fork
    }
    if np_abi_ok(PA_TIP403, inp, n) == 0 {
        return np_rev_empty();
    }
    let role = 0;
    if sel == 0x55a1179e {
        role = NP_ROLE_TRANSFER;
    } else if sel == 0x14abd81d && gas_tempo >= Fork.T2 {
        role = NP_ROLE_SENDER;
    } else if sel == 0x6fbc13d6 && gas_tempo >= Fork.T2 {
        role = NP_ROLE_RECIPIENT;
    } else if sel == 0xb389e305 && gas_tempo >= Fork.T2 {
        role = NP_ROLE_MINT;
    }
    if role != 0 {
        if np_need(n, 2) == 0 || np_arg_u64(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = np_auth_as(np_pid, np_arg_addr(inp, 1), role);
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_flag);
    }
    if sel == 0xb72b0c59 && gas_tempo >= Fork.T6 {
        // validateReceivePolicy(token, sender, receiver) -> (bool, BlockedReason)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_addr_ok(inp, 2) == 0 {
            return np_rev_empty();
        }
        r = np_recv_policy(np_arg_addr(inp, 0), np_arg_addr(inp, 1), np_arg_addr(inp, 2));
        if r != NP_OK {
            return r;
        }
        let npo1 = np_o();
        hd_zero(npo1, 64);
        store8(npo1 + 31, np_recv_reason == 0);
        store8(npo1 + 63, np_recv_reason);
        np_out_len = 64;
        return NP_OK;
    }
    if sel == 0x23143aff && gas_tempo >= Fork.T9 {
        // tokenTransferPolicyId(token) -> (bool isSet, uint64 policyId)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let tk = np_arg_addr(inp, 0);
        if np_is_tip20(tk) == 0 {
            return np_rev(0xc1ab6dc1);       // TIP20 InvalidToken()
        }
        r = np_acct_code(tk);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(0xc1ab6dc1);
        }
        let k = np_pb(58);
        let v = np_pb(59);
        hd_map(k, tk, 20, 4);
        r = np_sload(np_a_403, k, v);
        if r != NP_OK {
            return r;
        }
        hd_zero(np_o(), 64);
        if load8(v + 23) != 0 {
            let npo2 = np_o();
            store8(npo2 + 31, 1);
            hd_copy(npo2 + 56, v + 24, 8);
        } else {
            np_u64_32(k, 7);
            r = np_sload(tk, k, v);
            if r != NP_OK {
                return r;
            }
            hd_copy(np_o() + 56, v + 4, 8);
        }
        np_out_len = 64;
        return NP_OK;
    }
    if sel == 0xa783dc99 {
        return np_403_migrate(inp, n);               // migrateTransferPolicyIds
    }
    if sel == 0x71ec67a3 {
        return np_403_modify(caller20, inp, n, 0);   // modifyPolicyWhitelist
    }
    if sel == 0xc62b27d4 {
        return np_403_modify(caller20, inp, n, 1);   // modifyPolicyBlacklist
    }
    if sel == 0x25f7d376 {
        return np_403_set_admin(caller20, inp, n);   // setPolicyAdmin
    }
    if sel == 0xca5d55f6 {
        return np_403_create(caller20, inp, n, 0);   // createPolicy
    }
    if sel == 0xa2d3044f {
        return np_403_create(caller20, inp, n, 1);   // createPolicyWithAccounts
    }
    if sel == 0x5da414ee {
        return np_403_create_compound(caller20, inp, n);
    }
    if sel == 0x3cc32f9c {
        // policyIdCounter() -> uint64
        r = np_403_counter();
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_pid);
    }
    if sel == 0x330f5637 || sel == 0x50214329 || sel == 0xb6266019 {
        // policyExists(uint64) / policyData(uint64) / compoundPolicyData(uint64)
        if np_need(n, 1) == 0 || np_arg_u64(inp, 0) == 0 {
            return np_rev_empty();
        }
        return np_403_views(sel, np_pid);
    }
    if sel == 0xdda03d86 { return gd_set_recv(caller20, inp, n); }   // pc_guard.tl
    if sel == 0xe111e611 { return gd_recv_view(inp, n); }
    if sel == 0xb72b0c59 { return gd_validate_view(inp, n); }
    return np_unknown_sel(sel);              // unreachable: np_403_since lists exactly these
}

// The fork each ITIP403Registry selector is dispatched from
// (tip403_registry/dispatch.rs #[schedule]); 0: not a selector of it.
@total fn np_403_since(sel: u64) -> u64 {
    if sel == 0x3cc32f9c || sel == 0x330f5637 || sel == 0x50214329 || sel == 0x55a1179e { return Fork.T0; }
    if sel == 0xca5d55f6 || sel == 0xa2d3044f || sel == 0x25f7d376 || sel == 0x71ec67a3 || sel == 0xc62b27d4 { return Fork.T0; }
    if sel == 0x14abd81d || sel == 0x6fbc13d6 || sel == 0xb389e305 || sel == 0xb6266019 || sel == 0x5da414ee { return Fork.T2; }
    if sel == 0xe111e611 || sel == 0xb72b0c59 || sel == 0xdda03d86 { return Fork.T6; }
    if sel == 0x23143aff || sel == 0xa783dc99 { return Fork.T9; }
    return 0;
}

// migrateTransferPolicyIds(address[] tokens) -> uint256 (TIP-1092, T9+):
// for each deployed, unregistered TIP-20 the token's legacy policy id (slot 7,
// bytes 4..11) moves to the registry binding token_transfer_policies[token]
// (slot 4: policy id | is_set byte 23) and the legacy field is deleted (a
// read-modify-write of slot 7). Other addresses are skipped.
fn np_403_migrate(inp: u64, n: u64) -> u64 {
    if np_need(n, 1) == 0 || hd_iszero(np_arg(inp, 0), 24) == 0 {
        return np_rev_empty();
    }
    let off = np_be(wadd(np_arg(inp, 0), 24), 8);
    if off > n - 4 || n - 4 - off < 32 || hd_iszero(inp + 4 + off, 24) == 0 {
        return np_rev_empty();
    }
    let a = inp + 4 + off;
    let cnt = np_be(a + 24, 8);
    if cnt > (n - 4 - off - 32) / 32 {
        return np_rev_empty();
    }
    if cnt > TF_MAXW {
        return np_uns(74);                   // unreachable: 16 MB of calldata
    }
    let i = 0;
    while i < cnt && gas_tempo >= Fork.T11 fuel TF_MAXW {
        // address elements keep their low 20 bytes before T11
        if hd_iszero(a + 32 + 32 * i, 12) == 0 {
            return np_rev_empty();
        }
        i = i + 1;
    }
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    let k = np_pb(58);
    let v = np_pb(59);
    let k7 = np_pb(60);
    let v7 = np_pb(61);
    let migrated = 0;
    i = 0;
    while i < cnt fuel TF_MAXW {
        let tk = a + 32 + 32 * i + 12;
        i = i + 1;
        if np_is_tip20(tk) == 0 {
            continue;
        }
        r = np_acct_code(tk);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            continue;
        }
        hd_map(k, tk, 20, 4);
        r = np_sload(np_a_403, k, v);
        if r != NP_OK {
            return r;
        }
        if load8(v + 23) != 0 {
            continue;
        }
        np_u64_32(k7, 7);
        r = np_sload(tk, k7, v7);
        if r != NP_OK {
            return r;
        }
        hd_zero(v, 32);
        hd_copy(v + 24, v7 + 4, 8);
        store8(v + 23, 1);
        r = np_sstore(np_a_403, k, v);
        if r != NP_OK {
            return r;
        }
        r = np_sload(tk, k7, v7);
        if r != NP_OK {
            return r;
        }
        hd_zero(v7 + 4, 8);
        r = np_sstore(tk, k7, v7);
        if r != NP_OK {
            return r;
        }
        migrated = migrated + 1;
    }
    return np_ret64(migrated);
}

// policy_exists(pid) into np_flag.
fn np_403_exists(pid: u64) -> u64 {
    np_flag = 1;
    if pid < 2 {
        return NP_OK;
    }
    let r = np_403_counter();
    if r != NP_OK {
        return r;
    }
    np_flag = pid < np_pid;
    return NP_OK;
}

// policyExists / policyData / compoundPolicyData views of pid.
fn np_403_views(sel: u64, pid: u64) -> u64 {
    let r = NP_OK;
    if sel == 0x330f5637 {
        r = np_403_exists(pid);
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_flag);
    }
    let d = np_pb(59);
    if sel == 0x50214329 {
        // policyData(pid) -> (PolicyType, address admin)
        if gas_tempo >= Fork.T2 {
            if pid < 2 {
                let npo1 = np_o();
                hd_zero(npo1, 64);
                store8(npo1 + 31, pid);
                np_out_len = 64;
                return NP_OK;
            }
        } else {
            r = np_403_exists(pid);
            if r != NP_OK {
                return r;
            }
            if np_flag == 0 {
                return np_rev(0x720caa4f);   // PolicyNotFound()
            }
        }
        r = np_policy_data(pid, d);
        if r != NP_OK {
            return r;
        }
        let ty = load8(d + 31);
        if ty > 2 || (gas_tempo < Fork.T2 && ty == 2) {
            return np_403_bad_type(ty, 0);   // pre-T2 Panic(0x11), T2+ InvalidPolicyType
        }
        let npo2 = np_o();
        hd_zero(npo2, 64);
        store8(npo2 + 31, ty);
        hd_copy(npo2 + 44, d + 11, 20);
        np_out_len = 64;
        return NP_OK;
    }
    // compoundPolicyData(pid) -> (uint64, uint64, uint64)
    r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    if load8(d + 31) != 2 {
        r = np_403_exists(pid);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(0xf1011ef5);       // IncompatiblePolicyType()
        }
        return np_rev(0x720caa4f);
    }
    let k = np_pb(58);
    np_403_base_slot(k, pid);
    np_slot_add(k, k, 1);
    r = np_sload(np_a_403, k, d);
    if r != NP_OK {
        return r;
    }
    let npo3 = np_o();
    hd_zero(npo3, 96);
    hd_copy(npo3 + 24, d + 24, 8);
    hd_copy(npo3 + 56, d + 16, 8);
    hd_copy(npo3 + 88, d + 8, 8);
    np_out_len = 96;
    return NP_OK;
}

// validate_simple_policy(pid).
fn np_403_valid_simple(pid: u64) -> u64 {
    if pid < 2 {
        return NP_OK;
    }
    let r = np_403_counter();
    if r != NP_OK {
        return r;
    }
    if pid >= np_pid {
        return np_rev(0x720caa4f);           // PolicyNotFound()
    }
    let d = np_pb(59);
    r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    if load8(d + 31) > 1 {
        return np_rev(0x7d1fd1a1);           // PolicyNotSimple()
    }
    return NP_OK;
}

var np_t_ccp: u64;     // CompoundPolicyCreated(uint64,address,uint64,uint64,uint64)

// np_t_ccp and the constants made with it, on first use.
@once fn np_t_ccp_once() -> u64 {
    if np_t_ccp == 0 {
        np_t_ccp = np_c32(0x6e054cdd4e9405e9, 0x7868ec27e55ca41e, 0xe66a481d8cbab2f0, 0x283a87a6727a9ab6);
        
    }
    return 0;
}

// createCompoundPolicy(sender, recipient, mintRecipient) -> uint64 (T2+):
// each a built-in or existing simple policy; counter++; policy_records[id]
// = { base { COMPOUND, 0 }, compound { ids } } (both slots, each group
// loaded first before T4); CompoundPolicyCreated. Mainnet: first succeeds
// at 22034324 (two calls before T2 at 10832073 revert as unknown).
fn np_403_create_compound(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 3) == 0 || np_arg_u64(inp, 0) == 0 || np_arg_u64(inp, 1) == 0 || np_arg_u64(inp, 2) == 0 {
        return np_rev_empty();
    }
    let ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    let ids = np_pb(60);
    hd_zero(ids, 32);
    hd_copy(ids + 24, wadd(np_arg(inp, 0), 24), 8);
    hd_copy(ids + 16, wadd(np_arg(inp, 1), 24), 8);
    hd_copy(ids + 8, wadd(np_arg(inp, 2), 24), 8);
    let i = 0;
    while i < 3 fuel 3 {
        let r = np_403_valid_simple(np_be(wadd(np_arg(inp, i), 24), 8));
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    let r2 = np_403_counter();
    if r2 != NP_OK {
        return r2;
    }
    let pid = np_pid;
    let k = np_pb(55);
    np_u64_32(k, 0);
    let v = np_pb(56);
    np_u64_32(v, pid + 1);
    r2 = np_sstore(np_a_403, k, v);
    if r2 != NP_OK {
        return r2;
    }
    let d = np_pb(57);
    hd_zero(d, 32);
    store8(d + 31, 2);
    let kb = np_pb(58);
    np_403_base_slot(kb, pid);
    r2 = np_group_load(np_a_403, kb);
    if r2 != NP_OK {
        return r2;
    }
    r2 = np_sstore(np_a_403, kb, d);
    if r2 != NP_OK {
        return r2;
    }
    np_slot_add(kb, kb, 1);
    r2 = np_group_load(np_a_403, kb);
    if r2 != NP_OK {
        return r2;
    }
    r2 = np_sstore(np_a_403, kb, ids);
    if r2 != NP_OK {
        return r2;
    }
    np_t_ccp_once();
    let tp = np_ev;
    hd_copy(tp, np_t_ccp, 32);
    hd_zero(tp + 32, 64);
    np_u64_32(tp + 32, pid);
    hd_copy(tp + 76, caller20, 20);
    let evd = np_evd;
    np_u64_32(evd, np_be(ids + 24, 8));
    np_u64_32(evd + 32, np_be(ids + 16, 8));
    np_u64_32(evd + 64, np_be(ids + 8, 8));
    r2 = np_emit(np_a_403, 3, tp, evd, 96);
    if r2 != NP_OK {
        return r2;
    }
    return np_ret64(pid);
}

// ---- ZoneFactory 0x5af2.. (zone_factory/, T10+) ---------------------------
// Layout: next_zone_id u32 | owner (slot 0), zones 1: ZoneInfoStorage
// { zone_id u32 | portal | access_mode | gateway_mode (+0), admin (+1),
// sequencers address[] (+2), threshold u8 | verifier (+3), rpc_url (+4) }.

fn np_zone_factory(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let a = np_zf_a();
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_ZF, inp, n) == 0 {
        return np_rev_empty();
    }
    let k = np_pb(20);
    let v = np_pb(21);
    if sel == 0x266db436 || sel == 0x8da5cb5b || sel == 0x01b290d3 {
        if sel == 0x01b290d3 {
            if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
                return np_rev_empty();
            }
            let p = np_arg_addr(inp, 0);
            let id = np_be(p + 12, 8);
            if load8(p) != 0x5a || load8(p + 1) != 0xd0 || hd_iszero(p + 2, 10) == 0 || id == 0 {
                return np_ret64(0);
            }
            np_u64_32(k, 0);
            r = np_sload(a, k, v);
            if r != NP_OK {
                return r;
            }
            return np_ret64(id < np_be(v + 28, 4));
        }
        np_u64_32(k, 0);
        r = np_sload(a, k, v);
        if r != NP_OK {
            return r;
        }
        if sel == 0x266db436 {
            return np_ret64(np_be(v + 28, 4));
        }
        return np_ret_addr(v + 8);
    }
    if sel == 0x90b7f6fd {
        // zones(uint32 id) -> ZoneInfo
        // uint32: the low 4 bytes (the rest must be zero from T11)
        if np_need(n, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0), 28) == 0) {
            return np_rev_empty();
        }
        let kb = np_pb(22);
        hd_zero(kb, 28);
        hd_copy(kb + 28, wadd(np_arg(inp, 0), 28), 4);
        let base = np_pb(23);
        hd_map(base, kb, 32, 1);
        let bw = np_tw(36);
        w_from_be(bw, base, 0, 32);
        let one = np_tw(37);
        w_set64(one, 1);
        let s0 = np_pb(24);
        r = np_sload(a, base, s0);
        if r != NP_OK {
            return r;
        }
        let s1 = np_pb(25);
        w_add(bw, bw, one);
        w_to_be(k, 0, bw);
        r = np_sload(a, k, s1);
        if r != NP_OK {
            return r;
        }
        let s2 = np_pb(26);
        w_add(bw, bw, one);
        w_to_be(k, 0, bw);
        let k2 = np_pb(27);
        hd_copy(k2, k, 32);
        r = np_sload(a, k, s2);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(s2, 28) == 0 {
            return vc_panic(0x11);              // load_checked_len past u32
        }
        let ns = np_be(s2 + 24, 8);
        if ns > 65536 {
            // reading them takes over 137M gas (2100 a slot, or 1900 each
            // in an access list), past the 30M transaction cap (T1+)
            return NP_OOG;
        }
        // head (9 words) | sequencers (1 + ns) | rpc_url
        let o = np_o();
        hd_zero(o, 32 * 11);
        store8(o + 31, 32);
        let h = o + 32;
        hd_copy(h + 28, s0 + 28, 4);           // zoneId
        hd_copy(h + 32 + 12, s0 + 8, 20);      // portal
        store8(h + 95, load8(s0 + 7) != 0);    // accessMode
        store8(h + 127, load8(s0 + 6) != 0);   // gatewayMode
        hd_copy(h + 128 + 12, s1 + 12, 20);    // admin
        hd_put64be(h + 160 + 24, 9 * 32);      // sequencers offset
        let seq = h + 9 * 32;
        hd_zero(seq, 32);
        hd_put64be(seq + 24, ns);
        let eb = np_pb(28);
        keccak256(k2, 32, eb);
        let ew = np_tw(39);
        w_from_be(ew, eb, 0, 32);
        let i = 0;
        while i < ns fuel 65536 {
            w_to_be(k, 0, ew);
            let ev = np_pb(29);
            r = np_sload(a, k, ev);
            if r != NP_OK {
                return r;
            }
            hd_copy(seq + 32 + 32 * i, ev, 32);
            store64(seq + 32 + 32 * i, 0);
            store64(seq + 32 + 32 * i + 4, 0);
            w_add(ew, ew, one);
            i = i + 1;
        }
        let s3 = np_pb(30);
        w_add(bw, bw, one);
        w_to_be(k, 0, bw);
        r = np_sload(a, k, s3);
        if r != NP_OK {
            return r;
        }
        hd_zero(h + 192, 64);
        store8(h + 223, load8(s3 + 31));        // threshold
        hd_copy(h + 224 + 12, s3 + 11, 20);    // verifier
        let tail = seq + 32 + 32 * ns;
        hd_put64be(h + 256 + 24, tail - h);    // rpcUrl offset
        w_add(bw, bw, one);
        w_to_be(k, 0, bw);
        let sv = np_pb(31);
        r = np_sload(a, k, sv);
        if r != NP_OK {
            return r;
        }
        let last = load8(sv + 31);
        if (last & 1) != 0 {
            // load_bytes_like: a long string's chunks at keccak(slot) + i
            let ll = vc_long_len(sv);
            if ll == 0xffffffffffffffff {
                return vc_panic(0x11);          // calc_string_length UnderOverflow
            }
            let nch = (ll + 31) / 32;
            if nch > 65536 {
                return NP_OOG;                  // as for the sequencers above
            }
            hd_zero(tail, 32);
            hd_put64be(tail + 24, ll);
            let cb = np_pb(32);
            keccak256(k, 32, cb);
            let cw = np_tw(38);
            w_from_be(cw, cb, 0, 32);
            let c = 0;
            while c < nch fuel 65536 {
                w_to_be(k, 0, cw);
                r = np_sload(a, k, tail + 32 + 32 * c);
                if r != NP_OK {
                    return r;
                }
                w_add(cw, cw, one);
                c = c + 1;
            }
            hd_zero(tail + 32 + ll, 32 * nch - ll);
            np_out_len = tail - o + 32 + 32 * nch;
            return NP_OK;
        }
        let sl = last / 2;
        if sl > 31 {
            // calc_string_length's Fatal; unreachable: rpc_url is written by
            // store_bytes_like, so a short form never says more than 31
            return np_uns(66);
        }
        hd_zero(tail, 64);
        hd_put64be(tail + 24, sl);
        hd_copy(tail + 32, sv, sl);
        np_out_len = tail - o + 32;
        if sl > 0 {
            np_out_len = np_out_len + 32;
        }
        return NP_OK;
    }
    return np_unknown(sel);
}

// ---- fee collection reads (collect_fee_pre_tx) -----------------------------

// The storage collect_fee_pre_tx reads through the EVM storage provider
// before the transaction's frames run, which leaves those slots warm for
// them: validator_tokens[beneficiary], the token's transfer policy and the
// payer's sender authorization (T8+; transfer authorization to the fee
// manager before), and paused. handler.tl's hd_fee_pre calls this before
// it moves the fee (its own balance and keychain reads warm their slots).
// Unmetered: the gas counter is swapped for an unlimited one. Returns 0, or
// 1 when the fee token's policy forbids the payer (the transaction is
// invalid), or 2 when tl cannot model the policy lookup.
fn np_fee_warm(tok20: u64, payer20: u64, coinbase20: u64) -> u64 {
    np_init();
    let saved = cf_gas;
    cf_gas = TP_MAX;
    let k = np_pb(62);
    let v = np_pb(63);
    hd_map(k, coinbase20, 20, 0);
    np_sload(hd_a_fm, k, v);
    let forbid = 0;
    if np_is_tip20(tok20) {
        // ensure_authorized_as(payer, sender) from T8, else
        // ensure_transfer_authorized(payer, fee manager) (T2+: the recipient
        // check is skipped once the sender fails): PolicyForbids or a policy
        // lookup error makes the transaction invalid (1); 2 when tl cannot
        // model the lookup (NP_UNS).
        let r = np_policy_id(tok20);
        let pid = np_pid;
        if r == NP_OK {
            r = np_auth_as(pid, payer20, NP_ROLE_SENDER);
        }
        if r == NP_OK && np_flag == 0 {
            forbid = 1;
        }
        if r == NP_OK && gas_tempo < Fork.T8 && (gas_tempo < Fork.T2 || np_flag == 1) {
            r = np_auth_as(pid, hd_a_fm, NP_ROLE_RECIPIENT);
            if r == NP_OK && np_flag == 0 {
                forbid = 1;
            }
        }
        if r == NP_UNS {
            forbid = 2;
        } else if r != NP_OK {
            forbid = 1;
        }
        np_t20_paused(tok20);
        if gas_tempo < Fork.T8 {
            // transfer_fee_pre_tx's update_rewards(payer) reads (no state change modelled)
            let b = np_pb(61);
            hd_map(b, payer20, 20, 17);
            np_sload(tok20, b, v);
            np_slot_add(k, b, 1);
            np_sload(tok20, k, v);
            np_slot_add(k, b, 2);
            np_sload(tok20, k, v);
            np_u64_32(k, 15);
            np_sload(tok20, k, v);
        }
    }
    cf_gas = saved;
    return forbid;
}

// ---- SignatureVerifier 0x5165300000.. (signature_verifier/, T3+) ----------

// ABI dynamic bytes argument at head index i: sets np_dp / np_dn; 0 when
// the encoding is out of bounds (decode error -> empty revert).
var np_dp: u64;
var np_dn: u64;

fn np_arg_bytes(inp: u64, n: u64, i: u64) -> u64 {
    let ow = np_tw(34);
    w_from_be(ow, np_arg(inp, i), 0, 32);
    if w_fits64(ow) == 0 {
        return 0;
    }
    let off = w_low64(ow);
    if off > n || 4 + off + 32 > n {
        return 0;
    }
    let lw = np_tw(35);
    w_from_be(lw, inp + 4 + off, 0, 32);
    if w_fits64(lw) == 0 {
        return 0;
    }
    let len = w_low64(lw);
    if len > n || 4 + off + 32 + len > n {
        return 0;
    }
    np_dp = inp + 4 + off + 32;
    np_dn = len;
    return 1;
}

// PrimitiveSignature::from_bytes + recover_signer over hash32 into out20
// (signature_verifier/mod.rs recover_primitive): secp256k1 (65 bytes, v
// 0/1/27/28/>=35) for 3000 gas, P256 (0x01 || r s x y pre_hash) for 8000,
// WebAuthn (0x02 || webauthn_data r s x y, 128..=2048 bytes after the type)
// for 8000 (base_verification_gas: no calldata cost for webauthn_data).
// A malformed signature reverts InvalidFormat() before any gas; a failed
// verification InvalidSignature() after it. np_sv_type: the parsed type.
var np_sv_type: u64;

fn np_sig_recover(hash32: u64, sig: u64, len: u64, out20: u64) -> u64 {
    if len == 65 {
        let v = load8(sig + 64);
        let par = 2;
        if v == 0 || v == 1 {
            par = v;
        } else if v == 27 {
            par = 0;
        } else if v == 28 {
            par = 1;
        } else if v >= 35 {
            par = (v - 35) % 2;
        }
        if par > 1 {
            return np_rev(0x257aa23b);         // InvalidFormat()
        }
        np_sv_type = 0;
        let r = np_use(3000);
        if r != NP_OK {
            return r;
        }
        if secp256k1_recover(hash32, par, sig, sig + 32, out20) != 0 {
            return np_rev(0x8baa579f);         // InvalidSignature()
        }
        return NP_OK;
    }
    if len < 2 {
        return np_rev(0x257aa23b);
    }
    let t = load8(sig);
    if t == 1 {
        if len != 130 {
            return np_rev(0x257aa23b);
        }
        np_sv_type = 1;
        let r2 = np_use(8000);
        if r2 != NP_OK {
            return r2;
        }
        let h = hash32;
        if load8(sig + 129) != 0 {
            h = np_pb(26);
            if sha256(hash32, 32, h) != 0 {
                return np_uns(63);              // unreachable: only node/crypto_stub.tl's sha256 fails
            }
        }
        let e = p256_verify(h, sig + 1, sig + 33, sig + 65, sig + 97);
        if e == 1 {
            return np_uns(63);                  // unreachable: only node/crypto_stub_p256.tl answers 1
        }
        if e != 0 {
            return np_rev(0x8baa579f);
        }
        return np_p256_addr(sig + 65, out20);
    }
    if t == 2 {
        let m = len - 1;
        if m < 128 || m > 2048 {
            return np_rev(0x257aa23b);
        }
        np_sv_type = 2;
        let r3 = np_use(8000);
        if r3 != NP_OK {
            return r3;
        }
        let q = sig + 1 + m - 128;
        let e2 = webauthn_verify(sig + 1, m - 128, hash32, q, q + 32, q + 64, q + 96);
        if e2 == 1 {
            return np_uns(63);                  // unreachable: only node/crypto_stub_p256.tl answers 1
        }
        if e2 != 0 {
            return np_rev(0x8baa579f);
        }
        return np_p256_addr(q + 64, out20);
    }
    return np_rev(0x257aa23b);                  // unknown type identifier
}

// derive_p256_address: keccak(x || y)[12..] of the 64 bytes at xy.
fn np_p256_addr(xy: u64, out20: u64) -> u64 {
    let b = np_pb(27);
    hd_copy(b, xy, 64);
    let hh = np_pb(29);
    keccak256(b, 64, hh);
    hd_copy(out20, hh + 12, 20);
    return NP_OK;
}

// verify_keychain / verify_keychain_admin (T6+) into np_flag for the
// TempoSignature at [sig, sig + len): only a V2 keychain signature
// (0x04 || user_address || primitive inner) passes recover_keychain_key,
// every other well- or malformed shape reverts InvalidFormat() before any
// gas. The inner signature recovers the key id over
// keccak(0x04 || hash || user_address) (KeychainSignature::signing_hash);
// false when user_address is not account or (T14) the key id is a retired
// root; admin: true for the root key itself; else the key must be active
// (load_active_key: not revoked, nonzero expiry, now < expiry), from T14 of
// the inner signature's type, and for admin stored as admin (never from
// T14). verifyKeychain with a ConfigurableAccount delegate (T14):
// np_sv_delegate.
var np_sv_b: u64;

@once fn np_sv_keychain(acct20: u64, hash32: u64, sig: u64, len: u64, admin: u64) -> u64 {
    if np_sv_b == 0 {
        np_sv_b = nd_alloc(192);
    }
    kc_init();
    np_flag = 0;
    if len == 65 || len < 2 || load8(sig) != 4 || len - 1 < 20 {
        return np_rev(0x257aa23b);               // not a V2 keychain signature
    }
    let user = sig + 1;
    let inner = sig + 21;
    let il = len - 21;
    if il != 65 && il >= 2 && load8(inner) == 5 {
        if admin == 0 && gas_tempo >= Fork.T14 {
            return np_sv_delegate(acct20, hash32, sig, len);
        }
        return np_rev(0x257aa23b);
    }
    let b = np_sv_b;
    store8(b, 4);
    hd_copy(b + 1, hash32, 32);
    hd_copy(b + 33, user, 20);
    let sh = b + 64;
    keccak256(b, 53, sh);
    let key = b + 96;
    let r = np_sig_recover(sh, inner, il, key);
    if r != NP_OK {
        return r;
    }
    if hd_eq(user, acct20, 20) == 0 {
        return NP_OK;
    }
    let sigty = np_sv_type;
    r = np_retired_root(key);
    if r != NP_OK {
        return r;
    }
    if np_flag != 0 {
        np_flag = 0;
        return NP_OK;
    }
    if admin != 0 && hd_eq(key, acct20, 20) {
        np_flag = 1;
        return NP_OK;
    }
    let ks = b + 128;
    kc_key_slot(acct20, key, ks);
    let v = b + 160;
    r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    let expiry = np_be(v + 23, 8);
    if load8(v + 21) != 0 || expiry == 0 || kc_now() >= expiry {
        return NP_OK;
    }
    if gas_tempo >= Fork.T14 && load8(v + 31) != sigty {
        return NP_OK;                            // SignatureTypeMismatch
    }
    if admin != 0 && (gas_tempo >= Fork.T14 || load8(v + 20) == 0) {
        return NP_OK;
    }
    np_flag = 1;
    return NP_OK;
}

// verify_keychain's T14 branch for a keychain signature whose inner
// signature is a ConfigurableAccount delegate's: TempoSignature::from_bytes
// (InvalidFormat()), false when user_address is not account, the delegate's
// owner quorum over keccak(0x04 || hash || account)
// (verify_configurable_signature: false when its witness does not hold),
// then the delegate's key row active (no type check) and stored as
// ConfigurableAccount or, primitive, with a nonzero delegate commitment.
fn np_sv_delegate(acct20: u64, hash32: u64, sig: u64, len: u64) -> u64 {
    ca_init();
    if sig_parse(sig, len, SIGM_TEMPO) != 0 || sg_user == 0 || sg_prim != SG_CONFIG {
        return np_rev(0x257aa23b);
    }
    let c = sg_ca;
    if hd_eq(sig + 1, acct20, 20) == 0 {
        return NP_OK;
    }
    let b = np_sv_b;
    store8(b, 4);
    hd_copy(b + 1, hash32, 32);
    hd_copy(b + 33, acct20, 20);
    let sh = b + 64;
    keccak256(b, 53, sh);
    let deleg = b + 96;
    hd_copy(deleg, po[fld(c, 0)], 20);
    let r = np_ca_vsig_c(deleg, sh, c);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return NP_OK;
    }
    np_flag = 0;
    let reg = hd_iszero(tp_cc_ptr(ca_slot), 32) == 0;
    let ks = b + 128;
    kc_key_slot(acct20, deleg, ks);
    let v = b + 160;
    r = np_sload(np_a_kc, ks, v);
    if r != NP_OK {
        return r;
    }
    let expiry = np_be(v + 23, 8);
    if load8(v + 21) != 0 || expiry == 0 || kc_now() >= expiry {
        return NP_OK;
    }
    if load8(v + 31) == 3 || reg {
        np_flag = 1;
    }
    return NP_OK;
}

fn np_sigver(caller20: u64, inp: u64, n: u64) -> u64 {
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n > 4 + 32 * 4 + 2080 {
        // T14: verifyKeychain / verifyConfigurableAccount input is bounded by its decoder
        let big = 0;
        if gas_tempo >= Fork.T14 && n >= 4 {
            let s0 = np_be(inp, 4);
            big = s0 == 0x6c0c731e || s0 == 0x8a4c1645;
        }
        if big == 0 {
            return np_rev(0x257aa23b);
        }
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    let a = np_pb(25);
    if np_abi_ok(PA_SIGVER, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel == 0x19045a25 {
        // recover(bytes32 hash, bytes signature) -> address
        if np_need(n, 2) == 0 || np_arg_bytes(inp, n, 1) == 0 {
            return np_rev_empty();
        }
        r = np_sig_recover(np_arg(inp, 0), np_dp, np_dn, a);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(a);
    }
    if sel == 0x1a86b550 {
        // verify(address signer, bytes32 hash, bytes signature) -> bool
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_bytes(inp, n, 2) == 0 {
            return np_rev_empty();
        }
        r = np_sig_recover(np_arg(inp, 1), np_dp, np_dn, a);
        if r != NP_OK {
            return r;
        }
        return np_ret64(hd_eq(a, np_arg_addr(inp, 0), 20));
    }
    if (sel == 0x6c0c731e || sel == 0x5f6fc5b7) && gas_tempo >= Fork.T6 {
        // verifyKeychain / verifyKeychainAdmin(address account, bytes32 hash, bytes signature) -> bool
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_bytes(inp, n, 2) == 0 {
            return np_rev_empty();
        }
        r = np_sv_keychain(np_arg_addr(inp, 0), np_arg(inp, 1), np_dp, np_dn, sel == 0x5f6fc5b7);
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_flag);
    }
    if sel == 0x8a4c1645 && gas_tempo >= Fork.T14 {
        // verifyConfigurableAccount(address account, bytes32 hash, bytes signature) -> bool (T14)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_bytes(inp, n, 2) == 0 {
            return np_rev_empty();
        }
        r = np_ca_vsig(np_arg_addr(inp, 0), np_arg(inp, 1), np_dp, np_dn);
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_flag);
    }
    return np_unknown_sel(sel);
}


var np_zf_addr: u64;

@once fn np_zf_a() -> u64 {
    if np_zf_addr == 0 {
        np_zf_addr = np_c20(0x5af20000);
    }
    return np_zf_addr;
}

// ---- TIP403Registry mutators (tip403_registry/mod.rs) ------------------------

var np_t_wl: u64;         // WhitelistUpdated / BlacklistUpdated / PolicyCreated / PolicyAdminUpdated topics
var np_t_bl: u64;
var np_t_pcreated: u64;
var np_t_padmin: u64;

@once fn np_403_init() -> u64 {
    if np_t_wl != 0 {
        return 0;
    }
    np_t_wl = np_c32(0xb15f514df899cf1b, 0x4ef0dc78f930c10d, 0x98883756fa3a1a88, 0x53a98132e7f4c5a6);
    np_t_bl = np_c32(0x94c23f8f319426f2, 0xda63b46b024acbc5, 0x5fe44a5c59dc4c00, 0xd11b792515083c54);
    np_t_pcreated = np_c32(0x718d87917f0c4cfd, 0x1263707ef0e77c65, 0x6ed8d8bfaca06152, 0xbdb0b8094142ec27);
    np_t_padmin = np_c32(0x98925cfb1bc09c5b, 0x43dd0dd56d3d95aa, 0x04fb3300927580cc, 0x588c3f5dd58c15e1);
    return 0;
}

// 1 when argument i is a valid bool word: any word before T11 (alloy's
// Bool detokenize is word != 0), 0 or 1 from T11 (strict decoding).
fn np_arg_bool_ok(inp: u64, i: u64) -> u64 {
    if gas_tempo < Fork.T11 {
        return 1;
    }
    return hd_iszero(np_arg(inp, i), 31) && load8(wadd(np_arg(inp, i), 31)) <= 1;
}

// policy_id_counter (max 2) into np_pid; k32 scratch gets slot 0.
fn np_403_counter() -> u64 {
    let k = np_pb(55);
    np_u64_32(k, 0);
    let v = np_pb(56);
    let r = np_sload(np_a_403, k, v);
    if r != NP_OK {
        return r;
    }
    np_pid = np_be(v + 24, 8);
    if np_pid < 2 {
        np_pid = 2;
    }
    return NP_OK;
}

// policy_records[pid].base slot into k32.
fn np_403_base_slot(k32: u64, pid: u64) -> u64 {
    let kb = np_pb(43);
    np_u64_32(kb, pid);
    hd_map(k32, kb, 32, 1);
    return 0;
}

// PolicyX(policyId indexed, updater indexed, third indexed address or none, data word)
fn np_403_ev(topic: u64, pid: u64, updater20: u64, a20: u64, ntop: u64, dword: u64) -> u64 {
    let tp = np_ev;
    hd_copy(tp, topic, 32);
    hd_zero(tp + 32, 96);
    np_u64_32(tp + 32, pid);
    hd_copy(tp + 76, updater20, 20);
    if ntop == 4 {
        hd_copy(tp + 108, a20, 20);
    } else if a20 != 0 {
        // PolicyAdminUpdated: admin is the third topic
        hd_copy(tp + 108, a20, 20);
    }
    let evd = np_evd;
    np_u64_32(evd, dword);
    let nd = 32;
    if dword == TP_MAX {
        nd = 0;
    }
    return np_emit(np_a_403, ntop, tp, evd, nd);
}

// modifyPolicyWhitelist / modifyPolicyBlacklist (want = 0 whitelist, 1 blacklist).
fn np_403_modify(caller20: u64, inp: u64, n: u64, want: u64) -> u64 {
    if np_need(n, 3) == 0 || np_arg_u64(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || np_arg_bool_ok(inp, 2) == 0 {
        return np_rev_empty();
    }
    let pid = np_pid;
    let ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    let acct = np_arg_addr(inp, 1);
    let val = hd_iszero(np_arg(inp, 2), 32) == 0;
    if gas_tempo >= Fork.T3 && np_is_virtual(acct) {
        return np_rev(0x83d22f77);           // VirtualAddressNotAllowed()
    }
    let d = np_pb(57);
    let r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    if hd_eq(d + 11, caller20, 20) == 0 {
        return np_rev(0x82b42900);           // Unauthorized()
    }
    let ty = load8(d + 31);
    if ty > 2 || (gas_tempo < Fork.T2 && ty == 2) {
        return np_403_bad_type(ty, 0);       // pre-T2 Panic(0x11), T2+ InvalidPolicyType
    }
    if ty != want {
        return np_rev(0xf1011ef5);           // IncompatiblePolicyType()
    }
    let kb = np_pb(45);
    np_u64_32(kb, pid);
    let k1 = np_pb(46);
    hd_map(k1, kb, 32, 2);
    let k2 = np_pb(47);
    hd_map2(k2, acct, 20, k1);
    let v = np_pb(48);
    np_u64_32(v, val);
    r = np_sstore(np_a_403, k2, v);
    if r != NP_OK {
        return r;
    }
    np_403_init();
    let t = np_t_wl;
    if want == 1 {
        t = np_t_bl;
    }
    r = np_403_ev(t, pid, caller20, acct, 4, val);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// setPolicyAdmin(policyId, admin)
fn np_403_set_admin(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 2) == 0 || np_arg_u64(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
        return np_rev_empty();
    }
    let pid = np_pid;
    let ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    let adm = np_arg_addr(inp, 1);
    let d = np_pb(57);
    let r = np_policy_data(pid, d);
    if r != NP_OK {
        return r;
    }
    if hd_eq(d + 11, caller20, 20) == 0 {
        return np_rev(0x82b42900);
    }
    hd_copy(d + 11, adm, 20);
    let k = np_pb(58);
    np_403_base_slot(k, pid);
    r = np_group_load(np_a_403, k);
    if r != NP_OK {
        return r;
    }
    r = np_sstore(np_a_403, k, d);
    if r != NP_OK {
        return r;
    }
    np_403_init();
    r = np_403_ev(np_t_padmin, pid, caller20, adm, 4, TP_MAX);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// createPolicy(admin, type) / createPolicyWithAccounts(admin, type, accounts)
fn np_403_create(caller20: u64, inp: u64, n: u64, with_accts: u64) -> u64 {
    let na = 2 + with_accts;
    if np_need(n, na) == 0 || np_arg_addr_ok(inp, 0) == 0 {
        return np_rev_empty();
    }
    if gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 1), 31) == 0 {
        return np_rev_empty();
    }
    // PolicyType enum: the word's low byte (Uint<8> detokenize); a value
    // past 2 decodes to __Invalid (255); strict decoding (T11+) rejects it,
    // which pc_abi.tl's decoder answers first
    let ty = load8(wadd(np_arg(inp, 1), 31));
    if ty > 2 && gas_tempo >= Fork.T11 {
        return np_uns(69);                   // unreachable: pc_abi.tl rejects it first
    }
    let adm = np_arg_addr(inp, 0);
    let cnt = 0;
    let ap = 0;
    if with_accts == 1 {
        // dynamic address[]: offset word, then length, then elements
        let off = np_arg(inp, 2);
        if hd_iszero(off, 24) == 0 {
            return np_rev_empty();
        }
        let o = np_be(off + 24, 8);
        if o > n || 4 + o + 32 > n {
            return np_rev_empty();
        }
        let lp = inp + 4 + o;
        if hd_iszero(lp, 24) == 0 {
            return np_rev_empty();
        }
        cnt = np_be(lp + 24, 8);
        if cnt > (n - 4 - o - 32) / 32 {
            return np_rev_empty();
        }
        if cnt > TF_MAXW {
            return np_uns(74);               // unreachable: 16 MB of calldata
        }
        ap = lp + 32;
        let j = 0;
        while j < cnt && gas_tempo >= Fork.T11 fuel TF_MAXW {
            // address elements keep their low 20 bytes before T11
            if hd_iszero(ap + 32 * j, 12) == 0 {
                return np_rev_empty();
            }
            j = j + 1;
        }
    }
    // the whole call decoded: mutate's static check, then ensure_is_simple
    // (COMPOUND and __Invalid: IncompatiblePolicyType from T2, stored as
    // type 255 before), then the T3 scan for virtual accounts
    let ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    if ty >= 2 {
        if gas_tempo >= Fork.T2 {
            return np_rev(0xf1011ef5);       // IncompatiblePolicyType()
        }
        ty = 255;
    }
    if gas_tempo >= Fork.T3 {
        let jv = 0;
        while jv < cnt fuel TF_MAXW {
            if np_is_virtual(ap + 32 * jv + 12) {
                return np_rev(0x83d22f77);   // VirtualAddressNotAllowed()
            }
            jv = jv + 1;
        }
    }
    let r = np_403_counter();
    if r != NP_OK {
        return r;
    }
    let pid = np_pid;
    let k = np_pb(55);
    np_u64_32(k, 0);
    let v = np_pb(56);
    np_u64_32(v, pid + 1);
    r = np_sstore(np_a_403, k, v);
    if r != NP_OK {
        return r;
    }
    let d = np_pb(57);
    hd_zero(d, 32);
    store8(d + 31, ty);
    hd_copy(d + 11, adm, 20);
    let kb = np_pb(58);
    np_403_base_slot(kb, pid);
    r = np_group_load(np_a_403, kb);
    if r != NP_OK {
        return r;
    }
    r = np_sstore(np_a_403, kb, d);
    if r != NP_OK {
        return r;
    }
    np_403_init();
    let i = 0;
    while i < cnt fuel TF_MAXW {
        let a = ap + 32 * i + 12;
        let pb = np_pb(45);
        np_u64_32(pb, pid);
        let k1 = np_pb(46);
        hd_map(k1, pb, 32, 2);
        let k2 = np_pb(47);
        hd_map2(k2, a, 20, k1);
        let one = np_pb(48);
        np_u64_32(one, 1);
        r = np_sstore(np_a_403, k2, one);
        if r != NP_OK {
            return r;
        }
        if ty == 255 {
            // pre-T2 COMPOUND / __Invalid: the account is set, then the
            // event match reverts
            return np_rev(0xf1011ef5);       // IncompatiblePolicyType()
        }
        let t = np_t_wl;
        if ty == 1 {
            t = np_t_bl;
        }
        r = np_403_ev(t, pid, caller20, a, 4, 1);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    r = np_403_ev(np_t_pcreated, pid, caller20, 0, 3, ty);
    if r != NP_OK {
        return r;
    }
    r = np_403_ev(np_t_padmin, pid, caller20, adm, 4, TP_MAX);
    if r != NP_OK {
        return r;
    }
    return np_ret64(pid);
}


// ---- TIP20Factory 0x20fc.. (tip20_factory/mod.rs, dispatch.rs) ------------
// createToken, createToken with logoURI (T5+, an empty logoURI only),
// isTIP20, getTokenAddress. The factory has no storage of its own; a token
// is deployed at 0x20c0 || 10 zero bytes || keccak(pad(sender) || salt)[..8]
// and initialized by TIP20Token::initialize (tip20/mod.rs): code 0xef
// (code deposit gas), name 2 / symbol 3 / currency 4 as Solidity strings
// (T5+ store_bytes_like reads the base slot first for tail cleanup),
// quote_token 6, next_quote_token at slot 7 offset 0 and, before T9,
// transfer_policy_id at slot 7 offset 20 (packed: read-modify-write), from
// T9 the TIP-403 token_transfer_policies[token] = { ALLOW_ALL, is_set },
// supply_cap 13 = u128 max, role_admins[UNGRANTABLE] = UNGRANTABLE, then
// roles[admin][DEFAULT_ADMIN] = true with RoleMembershipUpdated, and the
// factory's TokenCreated. Strings have no length cap (only the calldata
// bounds them); the verdicts only strict decoding (T11+) gives come from
// pc_abi.tl's decoder first, and answer NP_UNS here.

const TF_E_RESERVED = 0x98387502;    // AddressReserved()
const TF_E_QUOTE = 0xd15b4fe2;       // InvalidQuoteToken()
const TF_E_EXISTS = 0x15ef3a57;      // TokenAlreadyExists(address)
const TF_MAXL = 16777216;            // longest string argument (NP_OUTCAP)
const TF_MAXW = 524288;              // its data words

var tf_inited: u64;
var tf_b: u64;           // scratch words tf_b + 32k, k < 32
var tf_d: u64;           // event data, tf_dcap bytes (tf_dneed grows it)
var tf_dcap: u64;
var tf_spa: [u64; 8];    // decoded string argument i: data address, length
var tf_sla: [u64; 8];
var tf_t_created: u64;
var tf_t_role: u64;
var tf_a: u64;           // factory address

@once fn tf_init() -> u64 {
    if tf_inited == 1 {
        return 0;
    }
    tf_inited = 1;
    tf_b = nd_alloc(1024);
    tf_dcap = 16384;
    tf_d = nd_alloc(tf_dcap);
    tf_t_created = np_c32(0x44f7b8011db3e364, 0x7a530b4ff635726d, 0xe5fafc8fa8ad10f0, 0xf31c0eb9dd52fc65);
    tf_t_role = np_c32(0x4811f35680ba814b, 0xed6b0b926a2949c8, 0xa1000f4f2443cfe9, 0x978745d46a251aec);
    tf_a = np_c20(0x20fc0000);
    return 0;
}

@trusted("word k of tf_b, its init: nd_alloc(1024); k <= 30; before the init tf_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 30) fn tf_w(k: u64) -> u64 {
    return tf_b + 32 * k;
}

// compute_tip20_address(sender, salt) into out20 (32 allocated); the id
// (first 8 hash bytes) is returned.
fn tf_addr(sender20: u64, salt32: u64, out20: u64) -> u64 {
    let b = tf_w(24);
    hd_zero(b, 12);
    hd_copy(b + 12, sender20, 20);
    hd_copy(b + 32, salt32, 32);
    let h = tf_w(26);
    keccak256(b, 64, h);
    hd_zero(out20, 32);
    store8(out20, 0x20);
    store8(out20 + 1, 0xc0);
    hd_copy(out20 + 12, h, 8);
    return np_be(h, 8);
}

// tf_d holds at least sz bytes (a larger mapping when it does not yet).
fn tf_dneed(sz: u64) -> u64 {
    if sz > tf_dcap {
        tf_dcap = (sz + 1048575) / 1048576 * 1048576;
        tf_d = nd_mmap(tf_dcap);
    }
    return 0;
}

// One dynamic string argument i of inp (n bytes), decoded as alloy does
// (take_indirection, a length word, take_padded_slice): its data address
// into tf_sp and tf_spa[i], its length into tf_sl and tf_sla[i]. 1:
// decoded. 0: a decode error (empty revert): an offset or length word past
// usize, or data past the calldata. 2: a verdict only strict decoding
// (T11+) gives, which pc_abi.tl's decoder answers before this runs: the
// tail's padding past the calldata; also invalid UTF-8 (lossy before T11);
// and a string past TF_MAXL (calldata past 16 MB of memory) or a lossy one
// past it (over 5.5 MB of input; 30M gas buys under 4 MB of memory).
var tf_sp: u64;
var tf_sl: u64;
fn tf_str(inp: u64, n: u64, i: u64) -> u64 {
    let o = np_arg(inp, i);
    if hd_iszero(o, 24) == 0 {
        return 0;
    }
    let off = np_be(o + 24, 8);
    if off > n || 4 + off + 32 > n {
        return 0;
    }
    let lp = inp + 4 + off;
    if hd_iszero(lp, 24) == 0 {
        return 0;
    }
    let l = np_be(lp + 24, 8);
    if l > n || 4 + off + 32 + l > n {
        return 0;
    }
    if l > TF_MAXL {
        return 2;
    }
    if gas_tempo >= Fork.T11 && 4 + off + 32 + (l + 31) / 32 * 32 > n {
        return 2;
    }
    tf_sp = lp + 32;
    tf_sl = l;
    if tf_utf8(lp + 32, l) == 0 {
        if gas_tempo >= Fork.T11 {
            return 2;
        }
        // String detokenize before T11: String::from_utf8_lossy
        if tf_lossy(lp + 32, l, i) == 0 {
            return 2;
        }
    }
    tf_spa[i] = tf_sp;
    tf_sla[i] = tf_sl;
    return 1;
}

// String::from_utf8_lossy of p[0..l) into argument i's buffer (tf_lbuf[i],
// grown as needed): each maximal invalid subpart (a byte that cannot start
// a sequence, or a sequence's valid prefix cut short by a bad or missing
// continuation byte) becomes U+FFFD (EF BF BD). Sets tf_sp / tf_sl; 0 when
// the result would pass TF_MAXL.
var tf_lbuf: [u64; 8];
var tf_lcap: [u64; 8];
fn tf_lossy(p: u64, l: u64, i: u64) -> u64 {
    if l > TF_MAXL / 3 {
        return 0;
    }
    if tf_lcap[i] < 3 * l {
        tf_lcap[i] = (3 * l + 65535) / 65536 * 65536;
        tf_lbuf[i] = nd_mmap(tf_lcap[i]);
    }
    let o = tf_lbuf[i];
    let m = 0;
    let j = 0;
    while j < l fuel TF_MAXL {
        let c = load8(p + j);
        let k = 0;
        let lo = 0x80;
        let hi = 0xbf;
        let bad = 0;
        if c < 0x80 {
            k = 0;
        } else if c >= 0xc2 && c <= 0xdf {
            k = 1;
        } else if c >= 0xe0 && c <= 0xef {
            k = 2;
            if c == 0xe0 { lo = 0xa0; }
            if c == 0xed { hi = 0x9f; }
        } else if c >= 0xf0 && c <= 0xf4 {
            k = 3;
            if c == 0xf0 { lo = 0x90; }
            if c == 0xf4 { hi = 0x8f; }
        } else {
            bad = 1;
        }
        let t = 1;                           // bytes taken: lead + valid continuations
        while bad == 0 && t <= k fuel 4 {
            if j + t >= l {
                bad = 1;
            } else {
                let d = load8(p + j + t);
                let dlo = 0x80;
                let dhi = 0xbf;
                if t == 1 {
                    dlo = lo;
                    dhi = hi;
                }
                if d < dlo || d > dhi {
                    bad = 1;
                } else {
                    t = t + 1;
                }
            }
        }
        if bad == 1 {
            store8(o + m, 0xef);
            store8(o + m + 1, 0xbf);
            store8(o + m + 2, 0xbd);
            m = m + 3;
            j = j + t;
        } else {
            hd_copy(o + m, p + j, k + 1);
            m = m + k + 1;
            j = j + k + 1;
        }
    }
    tf_sp = o;
    tf_sl = m;
    return 1;
}

// Whether p[0..l) is valid UTF-8 (Rust's str::from_utf8: no overlong forms,
// no surrogates, nothing past U+10FFFF). Mainnet block 10,226,008 creates
// a token named "Quoicou\u00e8rge".
// One byte per step: need is the continuation bytes the current sequence
// still expects, first whether the next is its first (bounded by lo/hi).
@total @span(p, 16777216) @pre(l <= TF_MAXL) fn tf_utf8(p: u64, l: u64) -> u64 {
    let j = 0;
    let need = 0;
    let first = 1;
    let lo = 0x80;
    let hi = 0xbf;
    while j < l fuel TF_MAXL {
        let c = load8(p + j);
        if need > 0 {
            if first == 1 {
                if c < lo || c > hi { return 0; }
            } else {
                if c < 0x80 || c > 0xbf { return 0; }
            }
            need = need - 1;
            first = 0;
        } else {
            let k = 0;
            lo = 0x80;
            hi = 0xbf;
            if c < 0x80 {
                k = 0;
            } else if c >= 0xc2 && c <= 0xdf {
                k = 1;
            } else if c >= 0xe0 && c <= 0xef {
                k = 2;
                if c == 0xe0 { lo = 0xa0; }
                if c == 0xed { hi = 0x9f; }
            } else if c >= 0xf0 && c <= 0xf4 {
                k = 3;
                if c == 0xf0 { lo = 0x90; }
                if c == 0xf4 { hi = 0x8f; }
            } else {
                return 0;
            }
            if k > 0 && k >= l - j {        // j + k >= l
                return 0;
            }
            need = k;
            first = 1;
        }
        j = j + 1;
    }
    return 1;
}

// store_bytes_like(bytes, slot s of tok) for a string field of a token.
// T5+: when the stored value is a long string taking more data slots than
// the new one, its stale tail slots are zeroed first.
fn tf_store_str(tok: u64, s: u64, p: u64, l: u64) -> u64 {
    let k = tf_w(0);
    let v = tf_w(1);
    np_u64_32(k, s);
    let r = NP_OK;
    if gas_tempo >= Fork.T5 {
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        if (load8(v + 31) & 1) != 0 {
            // a long prior value: zero its data slots past the new length
            if hd_iszero(v, 24) == 0 || (np_be(v + 24, 8) - 1) / 2 > 0xffffffff {
                return np_t20_ovf();            // calc_string_length: past u32::MAX
            }
            let pc = ((np_be(v + 24, 8) - 1) / 2 + 31) / 32;
            let nc = 0;
            if l > 31 {
                nc = (l + 31) / 32;
            }
            if pc > TF_MAXW {
                // unreachable: the prior value is a fresh token's empty slot
                // or a logo URI of at most 256 bytes
                return np_uns(70);
            }
            if pc > nc {
                let cb = tf_w(2);
                keccak256(k, 32, cb);
                let cw = np_tw(30);
                w_from_be(cw, cb, 0, 32);
                let cs = np_tw(31);
                w_set64(cs, nc);
                w_add(cw, cw, cs);
                w_set64(cs, 1);
                hd_zero(v, 32);
                let j = nc;
                while j < pc fuel TF_MAXW {
                    w_to_be(k, 0, cw);
                    r = np_sstore(tok, k, v);
                    if r != NP_OK {
                        return r;
                    }
                    w_add(cw, cw, cs);
                    j = j + 1;
                }
                np_u64_32(k, s);
            }
        }
    }
    if l <= 31 {
        hd_zero(v, 32);
        hd_copy(v, p, l);
        store8(v + 31, l * 2);
        return np_sstore(tok, k, v);
    }
    np_u64_32(v, l * 2 + 1);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let base = tf_w(2);
    keccak256(k, 32, base);
    let bw = np_tw(30);
    w_from_be(bw, base, 0, 32);
    let one = np_tw(31);
    w_set64(one, 1);
    let i = 0;
    while i * 32 < l fuel TF_MAXW {
        w_to_be(k, 0, bw);
        hd_zero(v, 32);
        let c = l - i * 32;
        if c > 32 {
            c = 32;
        }
        hd_copy(v, p + i * 32, c);
        r = np_sstore(tok, k, v);
        if r != NP_OK {
            return r;
        }
        w_add(bw, bw, one);
        i = i + 1;
    }
    return NP_OK;
}

// One string into the TokenCreated data at tf_d + at: length word and padded
// bytes; returns the bytes written.
fn tf_put_str(at: u64, p: u64, l: u64) -> u64 {
    let d = tf_d + at;
    np_u64_32(d, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(d + 32, w);
    hd_copy(d + 32, p, l);
    return 32 + w;
}

// TIP20Token::initialize(sender, name, symbol, currency, quote, admin) at tok.
fn tf_initialize(tok: u64, sender20: u64, inp: u64, n: u64, quote20: u64, admin20: u64) -> u64 {
    let r = np_use(gp(GP_CODE_DEPOSIT));
    if r != NP_OK {
        return r;
    }
    let aw = np_tw(29);
    w_from_be(aw, tok, 0, 20);
    let ai = sx_slot(aw);
    let cb = sx_halloc(1);
    store8(cb, 0xef);
    sx_make_live(ai);
    sx_set_code(ai, cb, 1);
    let i = 0;
    while i < 3 fuel 3 {
        r = tf_store_str(tok, 2 + i, tf_spa[i], tf_sla[i]);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    let k = tf_w(3);
    let v = tf_w(4);
    np_u64_32(k, 6);
    hd_zero(v, 12);
    hd_copy(v + 12, quote20, 20);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k, 7);
    r = np_sload(tok, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v + 12, quote20, 20);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k, 13);
    hd_zero(v, 16);
    let j = 16;
    while j < 32 fuel 16 {
        store8(v + j, 0xff);
        j = j + 1;
    }
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= Fork.T9 {
        hd_map(k, tok, 20, 4);
        hd_zero(v, 32);
        store8(v + 23, 1);
        store8(v + 31, 1);
        r = np_sstore(np_a_403, k, v);
    } else {
        np_u64_32(k, 7);
        r = np_sload(tok, k, v);
        if r != NP_OK {
            return r;
        }
        hd_zero(v + 4, 8);
        store8(v + 11, 1);
        r = np_sstore(tok, k, v);
    }
    if r != NP_OK {
        return r;
    }
    let ff = tf_w(5);
    j = 0;
    while j < 32 fuel 32 {
        store8(ff + j, 0xff);
        j = j + 1;
    }
    hd_map(k, ff, 32, 1);
    r = np_sstore(tok, k, ff);
    if r != NP_OK {
        return r;
    }
    let rb = tf_w(6);
    hd_map(rb, admin20, 20, 0);
    let z = tf_w(7);
    hd_zero(z, 32);
    hd_map2(k, z, 32, rb);
    np_u64_32(v, 1);
    r = np_sstore(tok, k, v);
    if r != NP_OK {
        return r;
    }
    let tp = tf_w(16);
    hd_copy(tp, tf_t_role, 32);
    hd_zero(tp + 32, 32);
    hd_zero(tp + 64, 12);
    hd_copy(tp + 76, admin20, 20);
    hd_zero(tp + 96, 12);
    hd_copy(tp + 108, sender20, 20);
    return np_emit(tok, 4, tp, v, 32);
}

// Decodes the string arguments name, symbol, currency (and with lg the
// logoURI, argument 6) into tf_spa / tf_sla: NP_OK, a decode error's empty
// revert, or NP_UNS for a strict-only verdict (tf_str 2).
fn tf_args(inp: u64, n: u64, lg: u64) -> u64 {
    let c = 0;
    let bad = 0;
    let i = 0;
    while i < 4 fuel 4 {
        let a = i;
        if i == 3 {
            a = 6;
        }
        if i < 3 || lg == 1 {
            c = tf_str(inp, n, a);
            if c == 0 {
                return np_rev_empty();
            }
            if c == 2 {
                bad = 1;
            }
        }
        i = i + 1;
    }
    if bad == 1 {
        return np_uns(71);                      // unreachable: pc_abi.tl rejects these first, or past TF_MAXL (tf_str)
    }
    return NP_OK;
}

fn tf_create(sender20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 6) == 0 || np_arg_addr_ok(inp, 3) == 0 || np_arg_addr_ok(inp, 4) == 0 {
        return np_rev_empty();
    }
    let i = 0;
    let ms = tf_args(inp, n, 0);
    if ms != NP_OK {
        return ms;
    }
    ms = np_mut();
    if ms != NP_OK {
        return ms;
    }
    let quote = np_arg_addr(inp, 3);
    let admin = np_arg_addr(inp, 4);
    let salt = np_arg(inp, 5);
    let tok = tf_w(10);
    let id = tf_addr(sender20, salt, tok);
    let r = np_acct_code(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag == 1 {
        np_rev(TF_E_EXISTS);
        let npo1 = np_o();
        hd_zero(npo1 + 4, 12);
        hd_copy(npo1 + 16, tok, 20);
        np_out_len = 36;
        return NP_REV;
    }
    if np_is_tip20(quote) == 0 {
        return np_rev(TF_E_QUOTE);
    }
    r = np_acct_code(quote);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(TF_E_QUOTE);
    }
    let cp = tf_spa[2];
    if tf_sla[2] == 3 && load8(cp) == 0x55 && load8(cp + 1) == 0x53 && load8(cp + 2) == 0x44 {
        r = np_t20_is_usd(quote);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(TF_E_QUOTE);
        }
    }
    if id < 1024 {
        return np_rev(TF_E_RESERVED);
    }
    r = tf_initialize(tok, sender20, inp, n, quote, admin);
    if r != NP_OK {
        return r;
    }
    // TokenCreated(token indexed, name, symbol, currency, quoteToken, admin, salt)
    let at = 6 * 32;
    tf_dneed(at + 3 * 32 + (tf_sla[0] + 31) / 32 * 32 + (tf_sla[1] + 31) / 32 * 32 + (tf_sla[2] + 31) / 32 * 32);
    hd_zero(tf_d, at);
    i = 0;
    while i < 3 fuel 3 {
        np_u64_32(tf_d + 32 * i, at);
        at = at + tf_put_str(at, tf_spa[i], tf_sla[i]);
        i = i + 1;
    }
    hd_copy(tf_d + 96 + 12, quote, 20);
    hd_copy(tf_d + 128 + 12, admin, 20);
    hd_copy(tf_d + 160, salt, 32);
    let tp = tf_w(20);
    hd_copy(tp, tf_t_created, 32);
    hd_zero(tp + 32, 12);
    hd_copy(tp + 44, tok, 20);
    r = np_emit(tf_a, 2, tp, tf_d, at);
    if r != NP_OK {
        return r;
    }
    return np_ret_addr(tok);
}

fn np_factory(caller20: u64, inp: u64, n: u64) -> u64 {
    tf_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_FACTORY, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel == 0x68130445 {
        return tf_create(caller20, inp, n);
    }
    if sel == 0x5323d222 && gas_tempo >= Fork.T5 {
        // createToken(..., logoURI): an empty logoURI is createToken.
        if np_need(n, 7) == 0 || np_arg_addr_ok(inp, 3) == 0 || np_arg_addr_ok(inp, 4) == 0 {
            return np_rev_empty();
        }
        r = tf_args(inp, n, 1);
        if r != NP_OK {
            return r;
        }
        // mutate rejects a static call first; create_token_with_logo then
        // runs validate_logo_uri up front (no gas), create_token, and
        // write_logo_uri on the new token
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        let lp = tf_spa[6];
        let ll = tf_sla[6];
        if ll > 256 {
            return np_rev(E_LOGO_LONG);
        }
        if ll > 0 && np_logo_ok(lp, ll) == 0 {
            return np_rev(E_LOGO_BAD);
        }
        r = tf_create(caller20, inp, n);
        if r != NP_OK || ll == 0 {
            return r;
        }
        let tok = tf_w(30);
        hd_copy(tok, np_o() + 12, 20);
        r = np_t20_write_logo(tok, caller20, lp, ll);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(tok);
    }
    if sel == 0x35ec42c9 {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let a = np_arg_addr(inp, 0);
        if np_is_tip20(a) == 0 {
            return np_ret64(0);
        }
        r = np_acct_code(a);
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_flag);
    }
    if sel == 0x9ed7cd64 {
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let t = tf_w(10);
        if tf_addr(np_arg_addr(inp, 0), np_arg(inp, 1), t) < 1024 {
            return np_rev(TF_E_RESERVED);
        }
        return np_ret_addr(t);
    }
    // createToken(..., logoURI) before T5, or not in ITIP20Factory
    return np_unknown_sel(sel);
}

@legacy;
