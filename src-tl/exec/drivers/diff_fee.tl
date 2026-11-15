// tl-exec differential, fee mode: dump.tl's fee hook in the build that links
// the node's handler.tl (tests/evm/diff.sh FEES=1; build list there). tx_run's
// Tempo seams tempo_tx_pre/post are handler.tl's, so a Tempo-fork case with
// fees moves them in pathUSD as the node does. This file sets up what
// hd_exec_tx sets before na_exec_tx for a non-0x76 tx: the block env record
// (coinbase, base fee), sender = fee payer, keychain off, and the fee token
// (hd_resolve_token's non-AA path for one call: the fee manager's stored
// user token, a TIP-20 transfer target that is a USD fee token, else pathUSD;
// T13+ falls back pathUSD -> OUSD by balance and rejects when neither covers
// the max fee), with setUserToken calls and DEX swaps through handler.tl's
// hd_fee_set_user / hd_fee_dex_in.
var df_env: u64;
var df_b: u64;

fn df_init() -> u64 {
    if df_env != 0 {
        return 0;
    }
    df_env = arena_alloc(BE_SIZE + 64);
    df_b = arena_alloc(64);
    return 0;
}

// 20 big-endian bytes of address WORD w at dst.
fn df_addr20(dst: u64, w: u64) -> u64 {
    w_to_be(df_b, 0, w);
    hd_copy(dst, df_b + 12, 20);
    return 0;
}

fn df_sel(data: u64, n: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    return hd_get32be(data);
}

fn dp_fee_before() -> u64 {
    if dp_tempo == Fork.None {
        return 0;
    }
    df_init();
    hd_init();
    hd_fp_init();
    gas_set_fork(tz_fork, tz_tempo);  // as tx_run will: the resolution reads gas_tempo
    hd_zero(df_env, BE_SIZE);
    df_addr20(df_env + BE_COINBASE, dp_env + 32 * ENV_COINBASE);
    store64(df_env + BE_NUMBER, w_low64(dp_env + 32 * ENV_NUMBER));
    store64(df_env + BE_TIMESTAMP, w_low64(dp_env + 32 * ENV_TIMESTAMP));
    store64(df_env + BE_GAS_LIMIT, w_low64(dp_env + 32 * ENV_GASLIMIT));
    store64(df_env + BE_BASE_FEE, w_low64(dp_env + 32 * ENV_BASEFEE));
    store64(df_env + BE_CHAIN_ID, 1);
    hd_env = df_env;
    hd_fee_log = 0;
    hd_kc_on = 0;
    hd_nunsup = 0;
    df_addr20(hd_fee_payer, dp_txw + 32 * TX_SENDER);
    hd_sender = hd_fee_payer;
    // max fee: gas limit * (max fee per gas, else gas price), scaled up
    let maxp = dp_txw + 32 * TX_MAX_FEE;
    if w_le64(dp_txw + 32 * TX_TYPE, 1) {
        maxp = dp_txw + 32 * TX_GASPRICE;
    }
    let maxw = w_new();
    hd_spend(maxw, w_low64(dp_txw + 32 * TX_GASLIMIT), maxp);
    let r = df_resolve(maxw);
    if r != 0 {
        return r;
    }
    // the rest of resolve_fee_context, as hd_exec_tx runs it: TIP-20 USD fee
    // token and balance >= max fee (not only the effective-price collection)
    if hd_fee_check(maxw) != IF_OK {
        return TXERR_FUNDS;
    }
    return 0;
}

@total fn w_le64(a: u64, v: u64) -> u64 {
    return w_fits64(a) && w_low64(a) <= v;
}

fn df_resolve(maxw: u64) -> u64 {
    hd_fr_n = 0;
    let to = 0;
    if w_is_zero(dp_txw + 32 * TX_IS_CREATE) {
        to = arena_alloc(32);
        df_addr20(to, dp_txw + 32 * TX_TO);
    }
    if hd_fee_set_user(to, tz_data, tz_dlen) {
        return 0;
    }
    // stored user preference
    let k = hd_tw(13);
    hd_map(k, hd_fee_payer, 20, HD_FM_USER);
    let v = hd_tw(14);
    hd_fsload(hd_a_fm, k, v);        // tempo_tx_pre reads it again in the journal
    if hd_iszero(v, 32) == 0 {
        hd_copy(hd_fee_token, v + 12, 20);
        return 0;
    }
    // a TIP-20 transfer / transferWithMemo (pre-T7 also 0x940a4e45) call
    if to != 0 {
        let s = df_sel(tz_data, tz_dlen);
        let ok = s == 0xa9059cbb || s == 0x95777d59;
        if gas_tempo < Fork.T7 && s == 0x940a4e45 {
            ok = 1;
        }
        if ok {
            let vt = hd_valid_fee_token(to);
            if vt == 2 {
                return TXERR_FUNDS;
            }
            if vt == 1 {
                hd_copy(hd_fee_token, to, 20);
                return 0;
            }
        }
    }
    let dx = hd_fee_dex_in(to, tz_data, tz_dlen);
    if dx == 2 {
        return TXERR_FUNDS;
    }
    if dx == 1 {
        return 0;
    }
    if gas_tempo < Fork.T13 || w_is_zero(maxw) {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return 0;
    }
    let bw = hd_tw(15);
    hd_map(k, hd_fee_payer, 20, HD_T20_BALANCES);
    hd_fsload(hd_a_path, k, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return 0;
    }
    hd_fsload(hd_a_ousd, k, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        hd_copy(hd_fee_token, hd_a_ousd, 20);
        return 0;
    }
    return TXERR_FUNDS;
}

// The fee Transfer(payer, fee manager, actual) log handler.tl appends to
// the receipt (hd_logs_build) after the tx's own logs.
@total fn dp_fee_logs() -> u64 {
    if dp_tempo == Fork.None {
        return 0;
    }
    return hd_fee_log;
}
// Stays @legacy while node/handler.tl is: every function here drives
// handler.tl's hd_* API (66), and forwarders for it would add more
// @trusted lines than this file has.
@legacy;
