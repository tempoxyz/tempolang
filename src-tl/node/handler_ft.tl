// node handler_ft.tl: the transaction handler's fast lanes (docs/ENGINE.md
// section 3 item 4, workstream W5), checked. Each lane does one step of
// node/handler.tl's hd_aa for the shape txgen's tip20 preset sends (a 0x76
// transfer of a TIP-20 token on an expiring nonce, its fee in the
// validator's token) with the same reads, writes, warm marks, gas and logs
// as the generic code it stands in for, but each slot looked up once and
// its key derived directly, not through the generic layers (the gen0
// program's cell reads, the dispatcher, the mapping memo). Globals and
// helpers stay in handler.tl, which is built first.
//
// HD_FT = 0 builds the generic path only: node/sources.sh writes that copy
// of this file when HD_FT=0 is set, which tests/node/ft/run.sh uses to
// check blocks the lanes built against an importer without them.
const HD_FT = 1;

// 256 bytes of scratch: a mapping preimage (0..64), its digest (64..96), a
// value's 32 bytes (96..128) and two words (128..160, 160..192).
const HD_FT_BYTES = 256;
var hd_ft_b: u64;

@span(return, HD_FT_BYTES) fn hd_ftb() -> u64 {
    if hd_ft_b == 0 {
        hd_ft_b = nd_alloc(HD_FT_BYTES);
    }
    if hd_ft_b == 0 { exit(99); }
    return hd_ft_b;
}

// ---- the expiring nonce ---------------------------------------------------

// The NonceManager slot k32's state.tl entry, read as hd_sload reads it
// (looked up, made and loaded when new, then the slot and the account
// warmed): the entry, below SX_MAXS.
@grant(rawstate) @effect(txstate) @span(k32, 32) fn hd_ftn_ent(k32: u64) -> u64 {
    if hd_a_nonce == 0 { exit(99); }   // hd_aa_init allocated it
    let e = hd_ent(hd_a_nonce, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    hd_warm(hd_a_nonce, e);
    return e;
}

// Entry e takes word w, as hd_sstore writes it (journaled, only when it
// changes the value).
@grant(rawstate) @effect(txstate) fn hd_ftn_set(e: u64, w: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    if w_eq(w, sx_ent(e) + 40) == 0 {
        sx_sto_write(e, w);
    }
    return 0;
}

// The slot of expiring_nonce_seen[k32] (32 bytes) into out32:
// keccak256(k32 || pad32(HD_SEEN)), as hd_map derives it, without its memo
// (a replay hash is new every time).
@span(out32, 32, k32, 32, b, 64) fn hd_ftn_seen_slot(out32: u64, k32: u64, b: u64) -> u64 {
    hd_copy(b, k32, 32);
    hd_u64_32(b + 32, HD_SEEN);
    keccak256(b, 64, out32);
    return 0;
}

// check_and_mark_expiring_nonce(hash hh, valid_before vb) at block time
// now, as node/pc_lg_nonce.tl's generated tlg_nonce_do_check_and_mark_
// expiring_nonce runs it unmetered (examples/precompiles/nonce.tl, the
// reference's mod.rs): the same checks, the same slots read and written in
// the same order, each slot looked up once. 0 when marked; otherwise
// nonzero (the window, a replay, a full ring or a stored word that does
// not fit its cell), with nothing written, as the generated op's errors.
@grant(rawstate) @effect(txstate) @span(hh, 32) fn hd_ftn_mark(hh: u64, vb: u64, now: u64) -> u64 {
    let b = hd_ftb();
    let k = b + 64;
    let w = b + 128;
    // the pointer: expiring_nonce_ring_ptr, slot 3 (a u32 in its word)
    hd_u64_32(k, HD_RING_PTR);
    let ep = hd_ftn_ent(k);
    let pw = sx_ent(ep) + 40;
    if w_fits64(pw) == 0 || w_low64(pw) >= 4294967296 {
        return 7;
    }
    let ptr = w_low64(pw);
    // the window: valid_before in (now, now + MAX_EXPIRY_SECS]
    if vb <= now {
        return 3;
    }
    if gas_tempo < Fork.T11 && vb - now > 30 {
        return 3;
    }
    if vb - now > 300 {
        return 3;
    }
    // not live: expiring_nonce_seen[hash] <= now (a u64 in its word)
    hd_ftn_seen_slot(k, hh, b);
    let es = hd_ftn_ent(k);
    let sw = sx_ent(es) + 40;
    if w_fits64(sw) == 0 {
        return 7;
    }
    if w_low64(sw) > now {
        return 4;
    }
    // the ring slot at the pointer: expiring_nonce_ring[ptr]
    hd_u64_32(b, ptr);
    hd_u64_32(b + 32, HD_RING);
    keccak256(b, 64, k);
    let er = hd_ftn_ent(k);
    let old = b + 96;
    w_to_be(old, 0, sx_ent(er) + 40);
    if hd_iszero(old, 32) == 0 {
        // evict the hash it holds, which must have expired
        hd_ftn_seen_slot(k, old, b);
        let eo = hd_ftn_ent(k);
        let ow = sx_ent(eo) + 40;
        if w_fits64(ow) == 0 {
            return 7;
        }
        if w_low64(ow) > now {
            return 6;
        }
        w_zero(w);
        hd_ftn_set(eo, w);
    }
    w_from_be(w, hh, 0, 32);
    hd_ftn_set(er, w);
    w_set64(w, vb);
    hd_ftn_set(es, w);
    let cap = 3000000;
    if gas_tempo < Fork.T11 {
        cap = 300000;
    }
    let np = wadd(ptr, 1);
    if np >= cap {
        np = 0;
    }
    w_set64(w, np);
    hd_ftn_set(ep, w);
    return 0;
}

// ---- the fee path ----------------------------------------------------------
// resolve_fee_context, collect_fee_pre_tx and collect_fee_post_tx (node/
// handler.tl hd_resolve_token + hd_fee_check, hd_fee_pre, hd_fee_post) for
// the shape where the fee token is the one TIP-20 the transaction's single
// transfer / transferWithMemo call names, the payer is the sender (no
// sponsor, no access key), there is no stored user preference, the token's
// currency is the short form "USD", the validator token is the fee token
// (no AMM route), the token's policy is the builtin ALLOW_ALL with no
// registry binding (T9+), and the run is plain block execution (no
// simulation, no TL_PAR record, so the px_* windows are no-ops). Every slot
// is looked up once and its entry kept for the later steps of the same
// transaction (state.tl entries live until the block ends), the warm marks
// set where the generic code sets them. Each lane checks its preconditions
// reading only what the generic step reads first, in the same order, and
// writes nothing before they all hold: otherwise it answers "not taken" and
// the generic step runs from the start (its reads only re-warm warm slots).
// hd_fr (resolve_fee_context's read log) is left empty: only hd_exec_tx's
// non-0x76 path and simulations replay it, and they resolve generically.
var hd_ftf_on: u64;   // 1: hd_ftf_resolve took this tx; 2: hd_ftf_pre collected its fee
var hd_ftf_eb: u64;   // entry: balances[payer] in the fee token
var hd_ftf_ec: u64;   // entry: the fee token's currency (slot 4)
var hd_ftf_ev: u64;   // entry: the fee manager's validator_tokens[coinbase]
var hd_ftf_ef: u64;   // entry: balances[fee manager] in the fee token

// 256 bytes of scratch: the payer's balance slot (0..32), the fee manager's
// (32..64), a key (64..96), a value's 32 bytes (96..128), two words
// (128..160, 160..192) and collected_fees[coinbase] (192..224).
const HD_FTF_BYTES = 256;
var hd_ftf_b: u64;

@span(return, HD_FTF_BYTES) fn hd_ftfb() -> u64 {
    if hd_ftf_b == 0 {
        hd_ftf_b = nd_alloc(HD_FTF_BYTES);
    }
    if hd_ftf_b == 0 { exit(99); }
    return hd_ftf_b;
}

// Slot k32 of a20 as hd_sload reads it (looked up, loaded when new, the
// slot and its account warmed): the entry, below SX_MAXS.
@grant(rawstate) @effect(txstate) @span(a20, 20, k32, 32) fn hd_ftf_ent(a20: u64, k32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    hd_warm(a20, e);
    return e;
}

// Entry e's value: big-endian into out32 (hd_ftf_be), or as a word into w
// (hd_ftf_word).
@grant(rawstate) @effect(txstate) @span(out32, 32) fn hd_ftf_be(e: u64, out32: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}

@grant(rawstate) @effect(txstate) @span(w, 32) fn hd_ftf_word(w: u64, e: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    w_copy(w, sx_ent(e) + 40);
    return 0;
}

// hd_resolve_token then hd_fee_check for tx signed by sender20, max_fee
// maxw: 0 not taken (run both generically); 1 resolved and covered (both
// IF_OK); 2 the payer's balance is below max_fee (hd_fee_check's
// IF_INVALID, hd_fc_last 3).
@grant(rawstate) @effect(txstate) fn hd_ftf_resolve(tx: u64, sender20: u64, maxw: AmountW) -> u64 {
    hd_ftf_on = 0;
    if px_rec != 0 || hd_rpc != 0 || HD_FCDEBUG != 0 || gas_tempo < Fork.T9 {
        return 0;
    }
    if pool_p(fld(pool_v(tx), T_FEE_TOKEN)) != 0 {
        return 0;                    // the transaction names its fee token
    }
    if hd_eq(hd_fpay(), sender20, 20) == 0 {
        return 0;                    // sponsored
    }
    hd_fr_n = 0;
    hd_calls_of(tx);
    if hd_ncalls != 1 || hd_cto[0] == 0 || hd_ctol[0] != 20 {
        return 0;
    }
    let sel = hd_sel(0);
    if sel != 0xa9059cbb && sel != 0x95777d59 {
        return 0;                    // not transfer / transferWithMemo
    }
    let to = hd_cto_at(0);
    if hd_is_tip20(to) == 0 {
        return 0;
    }
    let b = hd_ftfb();
    let k = b + 64;
    let v = b + 96;
    // the stored user preference: none
    hd_map(k, hd_fpay(), 20, HD_FM_USER);
    let eu = hd_ftf_ent(hd_afm(), k);
    hd_ftf_be(eu, v);
    if hd_iszero(v, 32) == 0 {
        return 0;
    }
    // the called token is a USD TIP-20 (hd_usd: the short form, 2 * 3 in
    // its last byte, "USD"); hd_fee_check's second read finds it warm
    hd_zero(k, 32);
    store8(k + 31, HD_T20_CURRENCY);
    let ec = hd_ftf_ent(to, k);
    hd_ftf_be(ec, v);
    if load8(v + 31) != 6 || load8(v) != 0x55 || load8(v + 1) != 0x53 || load8(v + 2) != 0x44 {
        return 0;
    }
    hd_copy(hd_ftok(), to, 20);
    // hd_fee_check: the payer's balance covers max_fee
    hd_fc_last = 0;
    hd_map(b, hd_fpay(), 20, HD_T20_BALANCES);
    let eb = hd_ftf_ent(hd_ftok(), b);
    let bw = b + 128;
    hd_ftf_word(bw, eb);
    hd_ftf_eb = eb;
    hd_ftf_ec = ec;
    hd_ftf_on = 1;
    if w_lt(bw, maxw) {
        hd_fc_last = 3;
        return 2;
    }
    return 1;
}

// hd_fee_pre(coll) after hd_ftf_resolve took the tx: 0 collected, 1 the
// transaction is invalid (FeeTokenPaused, or the balance below coll), as
// hd_fee_pre returns; 2 not taken (run hd_fee_pre).
@grant(rawstate) @effect(txstate) fn hd_ftf_pre(cok: AaChainOk, coll: AmountW) -> u64 {
    if hd_ftf_on != 1 {
        return 2;
    }
    hd_ftf_on = 0;
    if w_is_zero(coll) || hd_kc_on != 0 || px_rec != 0 || px_fee != 0 {
        return 2;
    }
    hd_fp_init();
    hd_zero(hd_fhop(), 20);
    np_noncred_clear();
    np_init();
    let env = hd_envp();
    let b = hd_ftfb();
    let k = b + 64;
    let v = b + 96;
    // np_fee_warm: validator_tokens[coinbase], which must name the fee
    // token (zero: pathUSD)
    hd_map(k, env + BE_COINBASE, 20, HD_FM_VALIDATOR);
    let ev = hd_ftf_ent(hd_afm(), k);
    hd_ftf_be(ev, v);
    if hd_iszero(v, 32) {
        if hd_eqs(hd_apath(), hd_ftok(), 20) == 0 {
            return 2;
        }
    } else if hd_eqs(v + 12, hd_ftok(), 20) == 0 {
        return 2;
    }
    // transfer_policy_id (T9+): the registry's token_transfer_policies
    // [token] (slot 4) unbound (binding_is_set, byte 23), then the token's
    // own id (slot 7 bytes 4..11) ALLOW_ALL (1), which is_authorized_as
    // answers with no read
    if np_a_403 == 0 { exit(99); }
    let a403 = np_a_403;
    hd_map(k, hd_ftok(), 20, 4);
    let eg = hd_ftf_ent(a403, k);
    hd_ftf_be(eg, v);
    if load8(v + 23) != 0 {
        return 2;
    }
    hd_zero(k, 32);
    store8(k + 31, 7);
    let e7 = hd_ftf_ent(hd_ftok(), k);
    hd_ftf_be(e7, v);
    if hd_iszero(v + 4, 7) == 0 || load8(v + 11) != 1 {
        return 2;
    }
    tlg_tip403_registry_rd_view_out = 1;
    tlg_tip403_registry_rd_auth_out = 1;
    // np_t20_paused, then validate_fee_token's currency read, then
    // hd_paused_peek
    hd_zero(k, 32);
    store8(k + 31, HD_T20_PAUSED);
    let ep = hd_ftf_ent(hd_ftok(), k);
    hd_warm(hd_ftok(), hd_ftf_ec);
    hd_ftf_be(ep, v);
    np_flag = hd_iszero(v, 32) == 0;
    if np_flag {
        return 1;                    // FeeTokenPaused
    }
    // hd_bal_add: the payer less coll, the fee manager plus coll
    let w = b + 128;
    let eb = hd_ftf_eb;
    hd_warm(hd_ftok(), eb);
    hd_ftf_word(w, eb);
    if w_lt(w, coll) {
        return 1;
    }
    w_sub(w, w, coll);
    hd_ftn_set(eb, w);
    hd_map(b + 32, hd_afm(), 20, HD_T20_BALANCES);
    let ef = hd_ftf_ent(hd_ftok(), b + 32);
    hd_ftf_word(w, ef);
    w_add(w, w, coll);
    hd_ftn_set(ef, w);
    // hd_validator_token, hd_fee_route (the same token: no hop) and
    // hd_fee_reserve (nothing for the same token)
    hd_warm(hd_afm(), ev);
    hd_copy(hd_vtok(), hd_ftok(), 20);
    hd_zero(hd_fhop(), 20);
    // hd_noncred_set (T7+): the payer's balance slot, no access key
    np_noncred_init();
    if np_nc_s1 == 0 || np_nc_s2 == 0 { exit(99); }   // np_noncred_init allocates both
    let s1 = np_nc_s1;
    let s2 = np_nc_s2;
    hd_copy(s1, b, 32);
    np_noncred_set(hd_ftok(), hd_akc(), s1, 0, s2);
    hd_ftf_ef = ef;
    hd_ftf_ev = ev;
    hd_ftf_on = 2;
    return 0;
}

// hd_fee_post(actual, coll, env) after hd_ftf_pre collected coll: 0 done,
// 1 not taken (run hd_fee_post). The batch may have moved either balance;
// each is read again from its entry, and the validator token must still be
// the fee token.
@grant(rawstate) @effect(txstate) @span(env, BE_SIZE) fn hd_ftf_post(actual: AmountW, coll: AmountW, env: u64) -> u64 {
    if hd_ftf_on != 2 {
        return 1;
    }
    hd_ftf_on = 0;
    if hd_kc_on != 0 || px_rec != 0 || px_fee != 0 || w_is_zero(coll) {
        return 1;
    }
    let b = hd_ftfb();
    let k = b + 64;
    let v = b + 96;
    let ev = hd_ftf_ev;
    hd_ftf_be(ev, v);
    if hd_iszero(v, 32) {
        if hd_eqs(hd_apath(), hd_ftok(), 20) == 0 {
            return 1;
        }
    } else if hd_eqs(v + 12, hd_ftok(), 20) == 0 {
        return 1;
    }
    hd_fp_init();
    hd_fee_log = 1;
    w_to_be(hd_fee_amt, 0, actual);
    let w = b + 128;
    let rf = b + 160;
    w_sub(rf, coll, actual);
    if w_is_zero(rf) == 0 {
        // hd_bal_add: the fee manager less the refund (an underflow
        // writes nothing), the payer plus it
        let ef = hd_ftf_ef;
        hd_warm(hd_ftok(), ef);
        hd_ftf_word(w, ef);
        if w_lt(w, rf) == 0 {
            w_sub(w, w, rf);
            hd_ftn_set(ef, w);
        }
        let eb = hd_ftf_eb;
        hd_warm(hd_ftok(), eb);
        hd_ftf_word(w, eb);
        w_add(w, w, rf);
        hd_ftn_set(eb, w);
    }
    if w_is_zero(actual) {
        return 0;
    }
    // hd_validator_token, then collected_fees[coinbase][validator token]
    // += actual (the same token: no swap)
    hd_warm(hd_afm(), ev);
    hd_copy(hd_vtok(), hd_ftok(), 20);
    hd_map(b + 192, env + BE_COINBASE, 20, HD_FM_COLLECTED);
    hd_map2(k, hd_vtok(), 20, b + 192);
    let ek = hd_ftf_ent(hd_afm(), k);
    hd_ftf_word(w, ek);
    w_add(w, w, actual);
    hd_ftn_set(ek, w);
    return 0;
}
