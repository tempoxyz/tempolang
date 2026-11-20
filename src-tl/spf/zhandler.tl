// SPF zone EVM: user transactions (Tempo's TempoEvmHandler, tempo-revm
// 446e948e crates/revm/src/handler.rs, under the zone policies of zones
// crates/evm: ZoneEvm::transact_raw / validate_transaction, the zone
// protocol fee manager fee_manager.rs, ZoneBlockExecutor phase rules).
//
// zh_exec_user() runs the tx ztx.tl decoded and recovered last, records its
// receipt and returns 0, or 1 when the tx fails (any EVMError: the block then
// fails with TransactionExecution, or a database error).
//
// Non-0x76 txs run through src-tl/exec/tx.tl (tx_run: validation, intrinsic
// gas incl. TIP-1000, nonce, warm set, frame, refunds, floor) with Tempo's
// fee collection in the tempo_tx_pre / tempo_tx_post hooks below, which
// tx.tl calls at the points TempoEvmHandler collects and settles fees.
// Prefix zh_.

var zh_inited: u64;
var zh_t: u64;                        // scratch words zh_t + 32k, k < 16
var zh_payer: u64;                    // fee payer word
var zh_token: u64;                    // fee token word
var zh_tok_set: u64;                  // 1: the tx names its fee token (0x76 fee_token)
var zh_maxfee: u64;                   // word: max_fee_per_gas (legacy / 2930: gas_price)
var zh_collected: u64;                // word: fee collected before execution
var zh_ben: u64;                      // beneficiary word
var zh_aa_active: u64;                 // 1 while a 0x76 tx runs (tempo_tx_pre's keychain hooks)
var zh_budget: u64;                   // 1: Genesis tx whose initial gas exceeds its limit (u64::MAX budget)

// A failing check: c names it in the source (zh_no(1xx) is unique per site).
fn zh_no(c: u64) -> u64 {
    return 1;
}

fn zh_init() -> u64 {
    if zh_inited == 1 {
        return 0;
    }
    zh_inited = 1;
    zh_t = arena_alloc(32 * 16);
    zh_payer = arena_alloc(32);
    zh_token = arena_alloc(32);
    zh_maxfee = arena_alloc(32);
    zh_collected = arena_alloc(32);
    zh_ben = arena_alloc(32);
    return 0;
}

fn zh_tw(k: u64) -> u64 {
    return zh_t + 32 * k;
}

// Address::is_tip20 / is_tip20_prefix: the 12-byte prefix 0x20C0 0000 ... 00.
fn zh_is_tip20(w: u64) -> u64 {
    return load64(w + 24) == 0 && load64(w + 16) == 0x20C00000 && load64(w + 8) == 0;
}

// calc_gas_balance_spending(gas, price): ceil(gas * price / 10^12)
// (TEMPO_GAS_PRICE_SCALING_FACTOR), the product saturating at U256::MAX.
fn zh_spend(d: u64, gas: u64, price_w: u64) -> u64 {
    if tz_mul64(d, price_w, gas) {
        store64(d, ZH_MAX64);
        store64(d + 8, ZH_MAX64);
        store64(d + 16, ZH_MAX64);
        store64(d + 24, ZH_MAX64);
    }
    let sf = zh_tw(11);
    w_set64(sf, 1000000000000);
    let q = zh_tw(12);
    w_div(q, d, sf);
    let back = zh_tw(13);
    w_mul(back, q, sf);
    let ne = w_eq(back, d) == 0;
    w_copy(d, q);
    if ne {
        w_set64(back, 1);
        w_add(d, d, back);
    }
    return 0;
}

// ---- Tempo fee collection (validate_against_state_and_deduct_caller) ----

// Before execution, inside the tx journal (tx.tl reverts everything since
// sx_tx_begin when this returns non-zero: the tx is invalid). sender is
// the caller's account slot, gl the gas limit; ev_price holds the effective
// gas price. Returns 0, or 1 (the tx fails).
fn tempo_tx_pre(chain: ChainOk, sender: u64, gl: u64) -> u64 {
    return zh_tx_pre(sender, gl);
}

// tempo_tx_pre for the zone's own path, which checks the chain id itself
// (zh_exec_aa).
@grant(rawstate) fn zh_tx_pre(sender: u64, gl: u64) -> u64 {
    // seed_precompile_tx_context: AccountKeychain.set_tx_origin(caller)
    // transient storage only: revm never loads the keychain account for it
    zx_in_pc = 1;
    zx_soft = 1;
    let r = zpc_keychain_set_tx_origin(acct_addr(sender));
    zx_soft = 0;
    zx_in_pc = 0;
    if r != 0 {
        zx_tx_fail();
        return zh_no(101);
    }
    // fee token: the tx's own, else the zone default (fee_manager.rs resolve_fee_token)
    if zh_tok_set == 0 {
        zx_in_pc = 1;
        r = zpc_fm_default_fee_token(zh_token);
        zx_in_pc = 0;
        if r != 0 {
            zx_tx_fail();
            return zh_no(102);
        }
    }
    if zh_is_tip20(zh_token) == 0 {
        zx_tx_fail();                // FeeTokenNotTip20
        return zh_no(103);
    }
    // max_balance_spending = gas_limit * max_fee_per_gas (+ value, always 0)
    let maxspend = zh_tw(0);
    zh_spend(maxspend, gl, zh_maxfee);
    if w_is_zero(maxspend) == 0 {
        zx_in_pc = 1;
        r = zpc_tip20_is_initialized(zh_token);
        zx_in_pc = 0;
        if r != 1 {
            zx_tx_fail();            // InvalidFeeToken (or a fatal read)
            return zh_no(105);
        }
    }
    // get_token_balance: journal.load_account(token) + sload(token, balances[payer])
    let ti = sx_slot(zh_token);
    sx_warm_acct(ti);
    let key = zh_tw(1);
    zpc_tip20_balance_slot(zh_payer, key);
    let e = sx_sfind(0, ti, key, 1) - 1;
    sx_warm_slot(e);
    if zx_first != 0 {
        return zh_no(106);
    }
    // load_account_with_code_mut(caller)
    if zx_need_code(sender) {
        return zh_no(161);
    }
    // calculate_caller_fee: ensure_enough_balance(balance >= max_balance_spending)
    if w_lt(sx_ent(e) + 40, maxspend) {
        zx_tx_fail();                // LackOfFundForMaxFee
        return zh_no(107);
    }
    let spend = zh_collected;
    zh_spend(spend, gl, ev_price);
    if zh_aa_active && zh_kc_before_fee(spend) != 0 {
        return zh_no(108);
    }
    if w_is_zero(spend) == 0 {
        zx_in_pc = 1;
        r = zpc_fm_collect_pre(zh_payer, zh_token, spend, zh_ben);
        zx_in_pc = 0;
        if r != 0 {
            zx_tx_fail();            // FeePaymentError / fatal
            return zh_no(109);
        }
        if gas_tempo >= Fork.T7 {
            let hk = 0;
            if zh_aa_active {
                hk = zh_kc_fee_key(zh_tw(2));
            }
            zpc_noncred_set(zh_payer, zh_token, hk, zh_tw(2));
        }
    }
    // std txs: the frame's create_init_frame loads the target with its code next
    if zh_aa_active == 0 && zx_need_code(sx_slot(ztx_to)) {
        return zh_no(162);
    }
    return 0;
}

// After execution and refunds (reimburse_caller): settle actual spending and
// refund through the fee manager. used = gas used after refund and floor.
fn tempo_tx_post(sender: u64, used: u64, gl: u64) -> u64 {
    let actual = zh_tw(3);
    let refund = zh_tw(4);
    zh_spend(actual, used, ev_price);
    zh_spend(refund, gl, ev_price);
    w_sub(refund, refund, actual);
    if w_is_zero(actual) && w_is_zero(refund) {
        return 0;
    }
    zx_in_pc = 1;
    let r = zpc_fm_collect_post(zh_payer, actual, refund, zh_token, zh_ben);
    zx_in_pc = 0;
    if r != 0 {
        zx_tx_fail();                // EVMError::Custom
    }
    return 0;
}

// ---- one user transaction ----

// Account slots revm warms without loading (beneficiary, the built-in
// precompiles of the fork, access-list addresses) are created softly
// (zevm_iface.tl) after the strict loads.
fn zh_soft_prewarm() -> u64 {
    zx_soft = 1;
    sx_slot(ev_env + 32 * ENV_COINBASE);
    let f = tp_pc_fork(FORK_OSAKA);
    let pw = zh_tw(5);
    let p = 1;
    while p <= pc_count(f) fuel 64 {
        w_set64(pw, p);
        sx_slot(pw);
        p = p + 1;
    }
    if pc_is_precompile(256, f) {
        w_set64(pw, 256);
        sx_slot(pw);
    }
    pc_count(f);
    zx_soft = 0;
    return 0;
}

@grant(rawstate) fn zh_exec_user() -> u64 {
    if ztx_type == 0x76 {
        return zh_exec_aa();
    }
    // EthBlockExecutor: min(gas_limit, tx_gas_limit_cap) must fit the block's remaining gas
    let gl = ztx_gas_limit;
    let capped = gl;
    if gp(GP_TX_GAS_CAP) != 0 && capped > gp(GP_TX_GAS_CAP) {
        capped = gp(GP_TX_GAS_CAP);
    }
    if capped > zv_gas_limit - zv_cum {
        return zh_no(110);
    }
    // ZoneEvm::transact_raw: validate_transaction (authorization lists, contract creation)
    if ztx_nauth != 0 || ztx_is_create == 1 {
        return zh_no(111);
    }
    // revm validate_tx_env: a present chain id must be the zone's
    if ztx_chain_id_set == 1 && ztx_chain_id != zv_chain_id {
        return zh_no(112);
    }
    tx_reset();
    let w = zh_tw(6);
    tx_set(TX_SENDER, ztx_sender);
    w_set64(w, ztx_nonce);
    tx_set(TX_NONCE, w);
    w_set64(w, gl);
    tx_set(TX_GASLIMIT, w);
    if ztx_type >= 2 {
        tx_set(TX_MAX_FEE, ztx_max_fee);
        tx_set(TX_MAX_PRIORITY, ztx_max_priority);
        w_copy(zh_maxfee, ztx_max_fee);
    } else {
        tx_set(TX_GASPRICE, ztx_gas_price);
        w_copy(zh_maxfee, ztx_gas_price);
    }
    tx_set(TX_TO, ztx_to);
    tx_set(TX_VALUE, ztx_value);
    tx_set_data(ztx_input, 0, ztx_input_len);
    w_set64(w, ztx_type);
    tx_set(TX_TYPE, w);
    // the caller (tx.tl reads its nonce first); the target is loaded where
    // revm loads it (tempo_tx_pre, after the fee token reads); warm-only
    // slots are created softly and read at their first real access
    sx_slot(ztx_sender);
    zh_soft_prewarm();
    zx_soft = 1;
    let j = 0;
    while j < ztx_nal fuel 65536 {
        let aw = ztx_al_addr(j);
        sx_slot(aw);
        let jj = tx_add_access(aw);
        let ai = sx_slot(aw);
        let q = 0;
        while q < ztx_al_nkeys(j) fuel 65536 {
            sx_sfind(0, ai, ztx_al_key(j, q), 1);
            tx_add_access_key(jj, ztx_al_key(j, q));
            q = q + 1;
        }
        j = j + 1;
    }
    zx_soft = 0;
    // fee context: payer = sender, the zone default token
    w_copy(zh_payer, ztx_sender);
    zh_tok_set = 0;
    w_copy(zh_ben, ev_env + 32 * ENV_COINBASE);
    w_zero(zh_collected);
    // ZoneEvm: tx context (tx hash, fee payer), fresh L1 overlay
    let p20 = zh_tw(7);
    w_to_be(p20, 0, ztx_sender);
    zpc_set_tx(ztx_hash, p20 + 12);
    zpc_l1_reset();
    zx_overlay_new_tx();
    zx_t403_begin();
    lg_reset();
    zpc_noncred_clear();             // validate_env: non_creditable_slots.clear()
    evm_unsupported = 0;
    let r = tx_run();
    zpc_clear_tx();
    zpc_l1_reset();
    if r != 0 {
        zx_tx_fail();
        return zh_no(113);
    }
    if zx_t403_changed() {
        zx_tx_fail();
        return zh_no(114);
    }
    if zx_first != 0 || evm_unsupported != 0 {
        zx_tx_fail();
        return zh_no(115);
    }
    zevm_add_receipt(ztx_type, tz_status == EV_OK, tz_gas_used);
    return 0;
}


// ---- 0x76 Tempo transactions (TempoEvmHandler with tempo_tx_env) ----
//
// validate_env + validate_aa_initial_tx_gas, then validate_against_state_
// and_deduct_caller (fee token / balance / caller nonce: protocol, 2D via
// NonceManager, or expiring), the call batch (execute_multi_call: one
// checkpoint, any failing call reverts all; a revert keeps the failing
// frame's unused gas, a halt burns everything; refunds only on success),
// storage-credit settlement, refunds (uncapped from T7), the EIP-7623
// floor and the fee settlement. Known gaps (the tx fails here): keychain
// (access-key) signatures and key authorizations.

const ZH_EXPIRING_NONCE_GAS = 13000;          // 2 * COLD_SLOAD + 100 + 3 * WARM_SSTORE_RESET

fn zh_tokens(a: u64, n: u64) -> u64 {
    let t = 0;
    let i = 0;
    while i < n fuel 16777216 {
        if load8(a + i) == 0 {
            t = t + 1;
        } else {
            t = t + 4;
        }
        i = i + 1;
    }
    return t;
}

fn zh_satsub(a: u64, b: u64) -> u64 {
    if b > a {
        return 0;
    }
    return a - b;
}

fn zh_is_max(w: u64) -> u64 {
    return load64(w) == ZH_MAX64 && load64(w + 8) == ZH_MAX64 && load64(w + 16) == ZH_MAX64 && load64(w + 24) == ZH_MAX64;
}

const ZH_MAX64 = 18446744073709551615;

// One top-level call of the batch from caller slot c: like zy_call (revm
// create_init_frame + make_call_frame, zero value). Returns the frame status;
// ev_r_gas is the gas left.
fn zh_call(c: u64, to_w: u64, data: u64, n: u64, gas: u64) -> u64 {
    let t = sx_slot(to_w);
    sx_warm_acct(t);
    if zx_need_code(t) {
        ev_r_gas = 0;
        return EV_ERR;               // MissingCode aborts the block (zx_first = 1)
    }
    ev_ftop = 0;
    let codei = t;
    let dl = ev_delegate(t);
    if dl != 0 {
        codei = dl - 1;
        sx_warm_acct(codei);
    }
    let snap = jr_n;
    let pre = ev_is_precompile(t);
    let st = EV_OK;
    let zero = zh_tw(8);
    w_zero(zero);
    ev_r_gas = gas;
    if sx_live[t] == 0 && pre == 0 {
        return EV_OK;
    }
    sx_make_live(t);
    sx_touch_j(t);
    if pre {
        tp_caller = c + 1;
        st = ev_precompile(t, data, n, gas);
        tp_caller = 0;
    } else if sx_clen[codei] != 0 {
        st = ev_exec_frame(EV_REC, sx_code[codei], sx_clen[codei], t, c, zero, data, n, 0, gas, 0);
    }
    if st != EV_OK {
        jr_revert(snap);
    }
    return st;
}

@grant(rawstate) fn zh_exec_aa() -> u64 {
    let ts = zv_timestamp;
    let tempo = zv_tempo;
    // ZoneBlockPhase::validate_transaction: subblock nonce keys
    if (load64(ztx_nonce_key + 24) >> 56) == 0x5b {
        return zh_no(116);
    }
    let gl = ztx_gas_limit;
    let capped = gl;
    if gp(GP_TX_GAS_CAP) != 0 && capped > gp(GP_TX_GAS_CAP) {
        capped = gp(GP_TX_GAS_CAP);
    }
    if capped > zv_gas_limit - zv_cum {
        return zh_no(117);
    }
    // ZoneEvm validate_transaction: no authorization lists, no contract creation
    if ztx_nauth != 0 {
        return zh_no(118);
    }
    let k = 0;
    while k < ztx_ncalls fuel 65536 {
        if ztx_call_create(k) == 1 {
            return zh_no(119);
        }
        k = k + 1;
    }
    // validate_env
    if ztx_fee_payer_state == 2 {
        return zh_no(120);                    // InvalidFeePayerSignature
    }
    if ztx_fee_payer_state == 1 {
        w_copy(zh_payer, ztx_fee_payer);
        if tempo >= Fork.T2 && w_eq(zh_payer, ztx_sender) {
            return zh_no(121);                // SelfSponsoredFeePayer
        }
    } else {
        w_copy(zh_payer, ztx_sender);
    }
    let expiring = tempo >= Fork.T1 && zh_is_max(ztx_nonce_key);
    if ztx_chain_id != zv_chain_id {
        return zh_no(122);                    // InvalidChainId
    }
    if gp(GP_TX_GAS_CAP) != 0 && gl > gp(GP_TX_GAS_CAP) {
        return zh_no(123);
    }
    if gl > zv_gas_limit {
        return zh_no(124);                    // CallerGasLimitMoreThanBlock
    }
    if ztx_nonce == ZH_MAX64 && expiring == 0 {
        return zh_no(125);                    // NonceOverflowInTransaction
    }
    if ztx_ncalls == 0 {
        return zh_no(126);
    }
    if zh_kc_env() != 0 {
        return zh_no(127);                    // keychain signature / key authorization checks (zevm_kc.tl)
    }
    if w_gt(ztx_max_priority, ztx_max_fee) {
        return zh_no(128);                    // PriorityFeeGreaterThanMaxFee
    }
    if ztx_valid_after != 0 && ts < ztx_valid_after {
        return zh_no(129);
    }
    if ztx_valid_before != 0 && ts >= ztx_valid_before {
        return zh_no(130);
    }
    // validate_aa_initial_tx_gas
    let init = gp(GP_TX) + ztx_sig_gas + gp(GP_COLD_ACCOUNT) * (ztx_ncalls - 1);   // ztx_sig_gas = tempo_signature_verification_gas
    let tokens = 0;
    k = 0;
    while k < ztx_ncalls fuel 65536 {
        tokens = tokens + zh_tokens(ztx_call_input(k), ztx_call_input_len(k));
        if w_is_zero(ztx_call_value(k)) == 0 {
            return zh_no(131);                // ValueTransferNotAllowedInAATx
        }
        k = k + 1;
    }
    init = init + zh_kc_intrinsic();
    init = init + tokens * gp(GP_TX_DATA_ZERO);
    let nkeys = 0;
    let j = 0;
    while j < ztx_nal fuel 65536 {
        nkeys = nkeys + ztx_al_nkeys(j);
        j = j + 1;
    }
    init = init + gp(GP_TX_ACCESS_ADDR) * ztx_nal + gp(GP_TX_ACCESS_KEY) * nkeys;
    let floor = 0;
    if gp(GP_TX_FLOOR_PER_TOKEN) != 0 {
        floor = gp(GP_TX) + gp(GP_TX_FLOOR_PER_TOKEN) * tokens;
    }
    let nonce_key_zero = w_is_zero(ztx_nonce_key);
    if tempo >= Fork.T1 {
        if expiring {
            init = init + ZH_EXPIRING_NONCE_GAS;
        } else if ztx_nonce == 0 {
            init = init + gp(GP_NEW_ACCOUNT);
        } else if nonce_key_zero == 0 {
            if tempo >= Fork.T2 {
                init = init + 5200;  // TEMPO_T2_EXISTING_NONCE_KEY_GAS
            } else {
                init = init + 5000;  // TEMPO_T1_EXISTING_NONCE_KEY_GAS
            }
        }
    }
    // pre-T1: 2D nonce key gas (spec.gas_new_nonce_key / gas_existing_nonce_key, T1 values),
    // added before the gas-limit check from T0 and after it at Genesis
    let nonce_2d = 0;
    if tempo < Fork.T1 && nonce_key_zero == 0 {
        nonce_2d = 5000;             // TEMPO_T1_EXISTING_NONCE_KEY_GAS
        if ztx_nonce == 0 {
            nonce_2d = 22100;        // TEMPO_T1_NEW_NONCE_KEY_GAS
        }
    }
    if zv_spec >= Hardfork.T0 {
        init = init + nonce_2d;
    }
    if gl < init || gl < floor {
        return zh_no(132);
    }
    init = init + (zv_spec == Hardfork.Genesis) * nonce_2d;
    // Genesis: the nonce-key gas came after the check, so the initial gas may pass the
    // limit; tempo-revm then runs the batch with a u64::MAX budget (initial_gas_and_reservoir)
    // and revm's saturating Gas arithmetic settles it (zh_aa_body).
    zh_budget = 0;
    if gl < init {
        zh_budget = 1;
    }
    // pre_execution: strict loads, then the warm-only slots; tx context
    let sender = sx_slot(ztx_sender);
    zh_soft_prewarm();
    zx_soft = 1;
    j = 0;
    while j < ztx_nal fuel 65536 {
        let ai0 = sx_slot(ztx_al_addr(j));
        let q0 = 0;
        while q0 < ztx_al_nkeys(j) fuel 65536 {
            sx_sfind(0, ai0, ztx_al_key(j, q0), 1);
            q0 = q0 + 1;
        }
        j = j + 1;
    }
    zx_soft = 0;
    w_copy(zh_token, ztx_fee_token);
    zh_tok_set = ztx_fee_token_set;
    w_copy(zh_maxfee, ztx_max_fee);
    w_copy(zh_ben, ev_env + 32 * ENV_COINBASE);
    w_zero(zh_collected);
    let p20 = zh_tw(7);
    w_to_be(p20, 0, zh_payer);
    zpc_set_tx(ztx_hash, p20 + 12);
    zpc_l1_reset();
    zx_overlay_new_tx();
    zx_t403_begin();
    lg_reset();
    zpc_noncred_clear();
    ev_logs = 0;
    sx_tx_begin();
    ev_ftop = 0;
    ev_origin = sender;
    // effective gas price: min(max_fee, base_fee (0) + max_priority)
    let bf = ev_env + 32 * ENV_BASEFEE;
    let t = zh_tw(9);
    if tz_addc(t, bf, ztx_max_priority) == 0 && w_lt(t, ztx_max_fee) {
        w_copy(ev_price, t);
    } else {
        w_copy(ev_price, ztx_max_fee);
    }
    // warm set: caller, beneficiary, built-in precompiles, access list
    // (warm-only: no lazy-load retry, tempo.tl tp_warming)
    sx_warm_acct(sender);
    tp_warming = 1;
    sx_warm_acct(sx_slot(ev_env + 32 * ENV_COINBASE));
    tp_warm_precompiles(FORK_OSAKA);
    j = 0;
    while j < ztx_nal fuel 65536 {
        let ai = sx_slot(ztx_al_addr(j));
        sx_warm_acct(ai);
        let q = 0;
        while q < ztx_al_nkeys(j) fuel 65536 {
            sx_warm_slot(sx_sfind(0, ai, ztx_al_key(j, q), 1) - 1);
            q = q + 1;
        }
        j = j + 1;
    }
    tp_warming = 0;
    zh_aa_active = 1;
    let r = zh_aa_body(sender, gl, init, floor, expiring, nonce_key_zero);
    zh_aa_active = 0;
    zpc_clear_tx();
    zpc_l1_reset();
    if r != 0 || zx_first != 0 || evm_unsupported != 0 || zx_t403_changed() {
        zx_tx_fail();
        return zh_no(134);
    }
    return 0;
}

fn zh_aa_body(sender: u64, gl: u64, init: u64, floor: u64, expiring: u64, nonce_key_zero: u64) -> u64 {
    // EIP-3607 (validate_account_nonce_and_code)
    if sx_clen[sender] != 0 && ev_delegate(sender) == 0 {
        return zh_no(135);
    }
    if nonce_key_zero {
        if ztx_nonce != sx_nonce[sender] {
            return zh_no(136);
        }
        sx_set_nonce(sender, ztx_nonce + 1);
        sx_make_live(sender);
    }
    sx_touch_j(sender);
    if expiring {
        if zv_tempo < Fork.T12 && ztx_nonce != 0 {
            return zh_no(137);
        }
        if ztx_valid_before == 0 {
            return zh_no(138);
        }
        let h = ztx_hash;
        if zv_tempo >= Fork.T1B {
            h = ztx_unique_id;
        }
        zx_in_pc = 1;
        let re = zpc_expiring_nonce_check(h, ztx_valid_before);
        zx_in_pc = 0;
        if re != 0 {
            return zh_no(139);
        }
    } else if nonce_key_zero == 0 {
        let cur = zh_tw(10);
        zx_in_pc = 1;
        let rn = zpc_nonce_get(ztx_sender, ztx_nonce_key, cur);
        zx_in_pc = 0;
        if rn != 0 || w_fits64(cur) == 0 || w_low64(cur) != ztx_nonce {
            return zh_no(140);
        }
        zx_in_pc = 1;
        rn = zpc_nonce_increment(ztx_sender, ztx_nonce_key);
        zx_in_pc = 0;
        if rn != 0 {
            return zh_no(141);
        }
    }
    // fee token, balance and collection (shared with tx.tl's hook)
    if zh_tx_pre(sender, gl) != 0 {
        return zh_no(142);
    }
    if zx_first != 0 {
        return zh_no(143);
    }
    // inline key authorization (after the fee, zevm_kc.tl)
    if zh_kc_after_fee(gl, init) != 0 || zx_first != 0 {
        return zh_no(144);
    }
    let ok = 1;
    let used = 0;
    let skip = 0;
    let remaining = ZH_MAX64;        // zh_budget: GasTracker::new(gl, u64::MAX, 0)
    if zh_budget == 0 {
        if zh_kc_init_add == ZH_MAX64 || init + zh_kc_init_add > gl {
            ok = 0;                  // intrinsic gas above the limit: an out-of-gas first frame
            used = gl;
            skip = 1;
        } else {
            init = init + zh_kc_init_add;
            remaining = gl - init;
        }
    }
    // execute_multi_call
    let snap = jr_n;
    // prevalidate_keychain_call_scopes (T3+, keychain signatures): metered scope matching
    if skip == 0 && zv_tempo >= Fork.T3 && ztx_sig_kind >= 3 {
        zx_in_pc = 1;
        let rs = zpc_keychain_call_scopes(ztx_sender, ztx_key_id, remaining);
        zx_in_pc = 0;
        let gu = zpc_kc_gas_used;
        if gu > remaining {
            gu = remaining;
        }
        if rs == 3 {
            zx_tx_fail();
            return zh_no(160);
        }
        if rs == 0 {
            remaining = remaining - gu;
        } else {
            ok = 0;
            skip = 1;
            used = gl;
            if rs == 1 {
                used = gl - (remaining - gu);   // a revert keeps the unused gas
            }
        }
    }
    let k = 0;
    while skip == 0 && k < ztx_ncalls fuel 65536 {
        let st = zh_call(sender, ztx_call_to(k), ztx_call_input(k), ztx_call_input_len(k), remaining);
        if st != EV_OK {
            jr_revert(snap);
            ok = 0;
            used = gl;
            if st == EV_REVERT {
                used = zh_satsub(gl, ev_r_gas);  // Gas::erase_cost then a saturating spent()
            }
            break;
        }
        remaining = ev_r_gas;
        k = k + 1;
    }
    tp_settle_credits(ok);
    let rf = 0;
    if ok {
        used = zh_satsub(gl, remaining);
        rf = sx_refund;
        if slt(rf, 0) {
            rf = 0;
        }
        let cap = used / gp(GP_MAX_REFUND_QUOTIENT);
        if rf > cap {
            rf = cap;
        }
    }
    used = used - rf;
    if used < floor {
        used = floor;
    }
    lg_sync();
    tempo_tx_post(sender, used, gl);
    lg_sync();
    sx_tx_end();
    if zx_first != 0 {
        return zh_no(145);
    }
    zevm_add_receipt(0x76, ok, used);
    return 0;
}


// ---- access keys (AccountKeychain): keychain signatures and key authorizations ----
// tempo handler.rs validate_env :1810-1990, calculate_key_authorization_gas :295,
// validate_against_state_and_deduct_caller :1270-1650; the keychain storage is the
// zone precompiles lane's (zpc_keychain_*), including the T3+ call-scope
// prevalidation (zpc_keychain_call_scopes).
const ZK2_KEY_AUTH_BASE_GAS = 27000;
const ZK2_KEY_AUTH_PER_LIMIT_GAS = 22000;
const ZK2_EVENT_BUFFER = 1500;
const ZK2_ECRECOVER_GAS = 3000;

var zk2_t: u64;
var zk2_same: u64;                    // same-tx key authorization use
var zk2_fee_key: u64;                 // 1: zk2_fee_key_w is the keychain fee key
var zk2_fee_key_w: u64;
var zk2_loaded: u64;                  // an existing access key was validated
var zk2_signer: u64;                  // key authorization signer word

fn zk2_tw(k: u64) -> u64 {
    if zk2_t == 0 {
        zk2_t = arena_alloc(32 * 8);
        zk2_fee_key_w = arena_alloc(32);
        zk2_signer = arena_alloc(32);
    }
    return zk2_t + 32 * k;
}

fn zk2_is_keychain() -> u64 {
    return ztx_sig_kind >= 3;
}

// validate_env's keychain / key_authorization checks. 0 ok, 1 invalid.
fn zh_kc_env() -> u64 {
    zk2_tw(0);
    let spec = zv_spec;
    let t1c = zv_tempo >= Fork.T1C;
    zk2_same = 0;
    if zk2_is_keychain() {
        if zv_tempo >= Fork.T3 && ztx_ncalls != 0 && ztx_call_create(0) == 1 {
            return 1;
        }

    }
    // signature.validate_version(is_t1c): V1 (legacy) after T1C, V2 before
    if t1c && ztx_sig_kind == 3 {
        return 1;
    }
    if t1c == 0 && ztx_sig_kind == 4 {
        return 1;
    }
    if ztx_has_key_auth == 0 {
        return 0;
    }
    let t6 = zv_tempo >= Fork.T6;
    if zk2_is_keychain() {
        if ztx_key_id_ok == 0 {
            return 1;                // AccessKeyRecoveryFailed
        }
        zk2_same = w_eq(ztx_key_id, ztx_ka_key_id);
        if zk2_same == 0 && t6 == 0 {
            return 1;
        }
        if zk2_same && zv_tempo >= Fork.T3 && ztx_ka_key_type != ztx_sig_inner_kind {
            return 1;
        }
    }
    if (ztx_ka_is_admin || ztx_ka_has_account) && t6 == 0 {
        return 1;
    }
    if t6 && ztx_ka_has_account && w_eq(ztx_ka_account, ztx_sender) == 0 {
        return 1;
    }
    if ztx_ka_is_admin && (ztx_ka_expiry != 0 || ztx_ka_has_limits || ztx_ka_has_calls) {
        return 1;
    }
    if ztx_ka_recover(zk2_signer) != 0 {
        return 1;                    // KeyAuthorizationSignatureRecoveryFailed
    }
    let by_root = w_eq(zk2_signer, ztx_sender);
    if t6 == 0 && by_root == 0 {
        return 1;                    // KeyAuthorizationNotSignedByRoot
    }
    // validate_chain_id(cfg chain id, is_t1c)
    if t1c {
        if ztx_ka_chain_id != zv_chain_id {
            return 1;
        }
    } else if ztx_ka_chain_id != 0 && ztx_ka_chain_id != zv_chain_id {
        return 1;
    }
    if ztx_ka_has_witness && zv_tempo < Fork.T5 {
        return 1;
    }
    if zv_tempo < Fork.T3 {
        if ztx_ka_has_calls {
            return 1;
        }
        let i = 0;
        while i < ztx_ka_limits_n fuel 65536 {
            if ztx_ka_limit(i, zk2_tw(1), zk2_tw(2)) != 0 {
                return 1;            // periodic limits before T3
            }
            i = i + 1;
        }
    }
    if t6 {
        if by_root == 0 && ztx_ka_has_account == 0 {
            return 1;
        }
        if by_root && zk2_is_keychain() && zk2_same == 0 {
            return 1;
        }
        if by_root == 0 {
            if zk2_is_keychain() == 0 || ztx_key_id_ok == 0 || w_eq(ztx_key_id, zk2_signer) == 0 {
                return 1;
            }
            if ztx_ka_sig_kind != ztx_sig_inner_kind {
                return 1;
            }
        }
    }
    return 0;
}

// calculate_key_authorization_gas: regular gas of the tx's key authorization.
fn zh_kc_intrinsic() -> u64 {
    if ztx_has_key_auth == 0 {
        return 0;
    }
    let sig_gas = ZK2_ECRECOVER_GAS;
    if ztx_ka_sig_kind == 1 {
        sig_gas = sig_gas + 5000;
    } else if ztx_ka_sig_kind == 2 {
        // P256_VERIFY_GAS + istanbul tokens of webauthn_data * STANDARD_TOKEN_COST
        // (signature bytes: type 0x02, webauthn_data, then r, s, x, y)
        sig_gas = sig_gas + 5000 + 4 * zh_tokens(ztx_ka_sig_p + 1, ztx_ka_sig_len - 129);
    }
    let nl = 0;
    if ztx_ka_has_limits {
        nl = ztx_ka_limits_n;
    }
    if zv_tempo < Fork.T1B {
        return ZK2_KEY_AUTH_BASE_GAS + sig_gas + nl * ZK2_KEY_AUTH_PER_LIMIT_GAS;
    }
    let sload = gp(GP_COLD_SLOAD);
    let slots = nl;
    if zv_tempo >= Fork.T3 {
        slots = nl * 2;
    }
    let nss = 1 + slots;
    if zv_tempo >= Fork.T3 {
        nss = nss + zh_kc_scope_slots();
    }
    // sstore_set_without_load_cost of the spec's gas table (TIP-1016 off): 20000 before
    // T1, SSTORE_CREATE_COST (250000) from T1, the 5000 residual from T7 (+ STORAGE_CREDIT_VALUE)
    let sstore = 20000;
    if zv_tempo >= Fork.T7 {
        sstore = 5000 + 245000;
    } else if zv_tempo >= Fork.T1 {
        sstore = 250000;
    }
    let g = sig_gas + sload + sstore * nss + 2000;
    if ztx_ka_has_witness {
        g = g + sload + ZK2_EVENT_BUFFER;
    }
    if zv_tempo >= Fork.T6 && ztx_ka_is_admin {
        g = g + ZK2_EVENT_BUFFER;
    }
    if zv_tempo >= Fork.T4 {
        g = g + zh_kc_scope_extra();
    }
    return g;
}

// Totals over the key authorization's call scopes: zh_sc_sel selectors,
// zh_sc_sets scopes with selector rules, zh_sc_con rules with recipients,
// zh_sc_rec recipients.
var zh_sc_sel: u64;
var zh_sc_sets: u64;
var zh_sc_con: u64;
var zh_sc_rec: u64;

fn zh_kc_scope_count() -> u64 {
    zh_sc_sel = 0;
    zh_sc_sets = 0;
    zh_sc_con = 0;
    zh_sc_rec = 0;
    let i = 0;
    while i < ztx_ka_calls_n fuel 65536 {
        let nr = ztx_ka_call(i, zh_tw(14));
        if nr != 0 {
            zh_sc_sets = zh_sc_sets + 1;
        }
        zh_sc_sel = zh_sc_sel + nr;
        let j = 0;
        while j < nr fuel 65536 {
            ztx_ka_rule(i, j);
            if ztx_ka_rule_nrecip != 0 {
                zh_sc_con = zh_sc_con + 1;
                zh_sc_rec = zh_sc_rec + ztx_ka_rule_nrecip;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// call_scope_storage_slots (T3+).
fn zh_kc_scope_slots() -> u64 {
    if ztx_ka_has_calls == 0 {
        return 0;
    }
    if ztx_ka_calls_n == 0 {
        return 1;
    }
    zh_kc_scope_count();
    let n = ztx_ka_calls_n;
    if zv_tempo >= Fork.T4 {
        return 1 + n * 2 + 1 + zh_sc_sel * 2 + zh_sc_sets + zh_sc_con + zh_sc_rec * 2;
    }
    return 1 + n * 3 + zh_sc_sel * 3 + zh_sc_con + zh_sc_rec * 2;
}

// call_scope_extra_gas (T4+): BASE 5000 + 7000 per target and per selector + 5000 per recipient.
fn zh_kc_scope_extra() -> u64 {
    if ztx_ka_has_calls == 0 {
        return 5000;
    }
    zh_kc_scope_count();
    return 5000 + 7000 * ztx_ka_calls_n + 7000 * zh_sc_sel + 5000 * zh_sc_rec;
}

// Before fee collection (inside the tx journal): validate the acting access
// key (existing-key path) or check the inline limits (same-tx auth+use).
// spend = gas_balance_spending word. 0 ok, 1 invalid.
fn zh_kc_before_fee(spend: u64) -> u64 {
    zk2_fee_key = 0;
    zk2_loaded = 0;
    if zk2_is_keychain() == 0 {
        return zk2_t6_signer_check();
    }
    if ztx_key_id_ok == 0 {
        return 1;
    }
    if zk2_same {
        if w_is_zero(spend) == 0 && w_eq(zh_payer, ztx_sender) && ztx_ka_has_limits {
            let rem = zk2_tw(3);
            w_zero(rem);
            let i = 0;
            while i < ztx_ka_limits_n fuel 65536 {
                let tk = zk2_tw(4);
                let lim = zk2_tw(5);
                ztx_ka_limit(i, tk, lim);
                if w_eq(tk, zh_token) {
                    w_copy(rem, lim);    // the last matching limit (iter().rev().find)
                }
                i = i + 1;
            }
            if w_gt(spend, rem) {
                return 1;            // SpendingLimitExceeded
            }
            zk2_fee_key = 1;
            w_copy(zk2_fee_key_w, ztx_ka_key_id);
        }
        return zk2_t6_signer_check();
    }
    let st = 255;
    if ztx_has_key_auth || zv_tempo >= Fork.T1 {
        st = ztx_sig_inner_kind;
    }
    zx_in_pc = 1;
    let r = zpc_keychain_validate(ztx_sender, ztx_key_id, zv_timestamp, st);
    zx_in_pc = 0;
    if r != 0 {
        return 1;
    }
    if ztx_has_key_auth && zpc_kc_is_admin == 0 {
        return 1;                    // AccessKeyCannotAuthorizeOtherKeys
    }
    zx_in_pc = 1;
    zx_soft = 1;
    r = zpc_keychain_set_tx_key(ztx_key_id);
    zx_soft = 0;
    zx_in_pc = 0;
    if r != 0 {
        return 1;
    }
    zk2_loaded = 1;
    if zpc_kc_enforce {
        zk2_fee_key = 1;
        w_copy(zk2_fee_key_w, ztx_key_id);
    }
    return zk2_t6_signer_check();
}

// T6: a key authorization signed by someone other than the caller must be
// signed by the loaded admin access key of the same signature type.
fn zk2_t6_signer_check() -> u64 {
    if zv_tempo < Fork.T6 || ztx_has_key_auth == 0 {
        return 0;
    }
    if w_eq(zk2_signer, ztx_sender) {
        return 0;
    }
    if zk2_loaded == 0 || w_eq(ztx_key_id, zk2_signer) == 0 || zpc_kc_sig_type != ztx_ka_sig_kind {
        return 1;
    }
    if zpc_kc_is_admin == 0 {
        return 1;
    }
    return 0;
}

// The keychain fee key for NonCreditableSlots (fee payer == caller only).
fn zh_kc_fee_key(out_w: u64) -> u64 {
    if zk2_fee_key && w_eq(zh_payer, ztx_sender) {
        w_copy(out_w, zk2_fee_key_w);
        return 1;
    }
    return 0;
}

// After fee collection: authorize the inline key (authorize_key /
// authorize_admin_key), then the same-tx transfer authorization. init is
// the intrinsic gas (T1..T1B adds the keychain's gas use). Returns 0 ok,
// 1 invalid; zh_kc_init_add gets the gas to add to the initial gas.
var zh_kc_init_add: u64;

fn zh_kc_after_fee(gl: u64, init: u64) -> u64 {
    zh_kc_init_add = 0;
    if ztx_has_key_auth == 0 {
        return 0;
    }
    let t1 = zv_tempo >= Fork.T1;
    let t1b = zv_tempo >= Fork.T1B;
    let snap = jr_n;
    let lim = ZH_MAX64;
    if t1 && t1b == 0 {
        lim = gl - init;
    }
    zx_in_pc = 1;
    let r = zpc_keychain_authorize(ztx_sender, lim);
    zx_in_pc = 0;
    if r == 3 || r == 2 {
        return 1;
    }
    if t1 && t1b == 0 {
        if r == 1 {
            jr_revert(snap);
            zh_kc_init_add = ZH_MAX64;
        } else {
            zh_kc_init_add = zpc_kc_gas_used;
        }
    }
    if zk2_same {
        zx_in_pc = 1;
        zx_soft = 1;
        r = zpc_keychain_set_tx_key(ztx_ka_key_id);
        zx_soft = 0;
        zx_in_pc = 0;
        if r != 0 {
            return 1;
        }
        if w_is_zero(zh_collected) == 0 {
            zx_in_pc = 1;
            r = zpc_keychain_authorize_transfer(zh_payer, zh_token, zh_collected);
            zx_in_pc = 0;
            if r != 0 {
                return 1;
            }
        }
    }
    return 0;
}

@legacy;
