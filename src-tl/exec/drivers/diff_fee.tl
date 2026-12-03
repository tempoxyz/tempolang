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
//
// handler.tl's hd_* API and globals are reached through the checked helpers below.
const DF_ENV = 264;  // BE_SIZE + 64
var df_env: u64;
var df_b: u64;
var df_s: u64;       // dp_raw_run's recovered sender (20 bytes)
var df_sch: u64;     // 1 once dp_raw_run built the node codec's schemas

@once fn df_init() -> u64 {
    if df_env == 0 {
        df_env = rt_alloc(DF_ENV);
        df_b = rt_alloc(64);
        df_s = rt_alloc(32);
    }
    return 0;
}

@span(return, DF_ENV) fn df_e() -> u64 {
    df_init();
    return df_env;
}

@span(return, 64) fn df_bp() -> u64 {
    df_init();
    return df_b;
}

@span(return, 32) fn df_snd() -> u64 {
    df_init();
    return df_s;
}

@span(return, 32 * TX_N) fn df_tx() -> u64 { if dp_txw == 0 { rt_fatal(93); return 0; } return dp_txw; }
@span(return, TZ_DATACAP) fn df_data() -> u64 { if tz_data == 0 { rt_fatal(93); return 0; } return tz_data; }

@span(e, BE_SIZE, w, 32) fn df_hd_tx(e: u64, w: u64) -> u64 { hd_env = e; hd_fee_log = HdFeeLog.None; hd_kc_on = HdSigner.Root; hd_nunsup = 0; let fp = hd_fpay(); df_addr20(fp, w); hd_copy(hd_snd(), fp, 20); return 0; }
@span(to, 32, data, n) fn df_hd_set_user(h: u64, to: u64, data: u64, n: u64) -> u64 { if h == 0 { return hd_fee_set_user(0, to, data, n); } return hd_fee_set_user(1, to, data, n); }
@total @span(to, 32, data, n) fn df_hd_dex_in(h: u64, to: u64, data: u64, n: u64) -> u64 { if h == 0 { return 0; } return hd_fee_dex_in(to, data, n); }
@pre(k < 24) @span(return, 32) fn df_hd_tw(k: u64) -> u64 { return hd_tw(k); }
@span(k, 32) fn df_hd_map_payer(k: u64, slot: u64) -> u64 { return hd_map(k, hd_fpay(), 20, slot); }
@span(k, 32, v, 32) fn df_hd_fsload(t: u64, k: u64, v: u64) -> u64 { if t == 0 { return hd_fsload(hd_afm(), k, v); } if t == 1 { return hd_fsload(hd_apath(), k, v); } return hd_fsload(hd_aousd(), k, v); }
@span(a20, 20) fn df_hd_set_token(a20: u64, t: u64) -> u64 { if t == 0 { return hd_copy(hd_ftok(), a20, 20); } if t == 1 { return hd_copy(hd_ftok(), hd_apath(), 20); } return hd_copy(hd_ftok(), hd_aousd(), 20); }

// 20 big-endian bytes of address WORD w at dst.
@span(dst, 20) fn df_addr20(dst: u64, w: u64) -> u64 {
    let b = df_bp();
    w_to_be(b, 0, w);
    ex_copy_s(dst, b + 12, 20);
    return 0;
}

// the 4-byte selector of n calldata bytes at data (0 when n < 4)
@span(data, n) fn df_sel(data: u64, n: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    return (span_ld8(data, n, 0) << 24) | (span_ld8(data, n, 1) << 16) | (span_ld8(data, n, 2) << 8) | span_ld8(data, n, 3);
}

// The handler's set-up and block env record df_e (coinbase, number,
// timestamp, gas limit, base fee, chain 1) from the case's env; 0 when the
// fork does not fit, else 1.
fn df_env_set() -> u64 {
    df_init();
    hd_init();
    hd_fp_init();
    let fk = tz_fork;
    if fk >= 4294967296 {
        return 0;
    }
    gas_set_fork(fk, tz_tempo);  // as tx_run will: the resolution reads gas_tempo
    let e = df_e();
    ex_zero_s(e, BE_SIZE);
    df_addr20(e + BE_COINBASE, dp_env + 32 * ENV_COINBASE);
    store64(e + BE_NUMBER, w_low64(dp_env + 32 * ENV_NUMBER));
    store64(e + BE_TIMESTAMP, w_low64(dp_env + 32 * ENV_TIMESTAMP));
    store64(e + BE_GAS_LIMIT, w_low64(dp_env + 32 * ENV_GASLIMIT));
    store64(e + BE_BASE_FEE, w_low64(dp_env + 32 * ENV_BASEFEE));
    store64(e + BE_CHAIN_ID, w_low64(dp_env + 32 * ENV_CHAINID));
    return 1;
}

// "tx raw" (dump.tl): the signed 0x76 envelope (an RLP string of n bytes at raw), decoded and
// its sender recovered as the node does, then run by handler.tl's exec_tx
// (hd_aa) at the case's fork. Non-zero: the tx is invalid; a result the
// handler cannot give is unsupported.
@span(raw, n) fn dp_raw_run(raw: u64, n: u64) -> u64 {
    if fork_is(dp_tempo, Fork.None) {
        evm_unsupported = 1;
        return 0;
    }
    if df_env_set() == 0 {
        return TxErr.Funds;
    }
    let e = df_e();
    if df_sch == 0 {
        df_sch = 1;
        tempo_schemas();             // the decoder's schemas, as the node builds them at start
    }
    if pn == 0 {
        pn = 1;                      // pool slot 0 stands for none
    }
    let t = pool_alloc(1);
    if dec_field(DEC_DEP, FieldKind.Tx, 0, t, raw, n) != 0 || TxType(pool_o(t)) != TxType.Tempo {
        return TxErr.Funds;
    }
    let d = df_snd();
    if recover_sender(t, d) != 0 {
        return TxErr.Funds;
    }
    store64(e + BE_HARDFORK, dp_tempo);   // the case's fork, as hd_exec_tx reads it
    if_txquiet = 1;
    let r = exec_tx(t, d, e);
    if r == IfRes.Unavailable {
        evm_unsupported = 1;          // hd_aa_unsup says why
        return 0;
    }
    if r != IfRes.Ok {
        return TxErr.Funds;
    }
    tz_gas_used = if_gas_used;
    return 0;
}

fn dp_fee_before() -> u64 {
    if fork_is(dp_tempo, Fork.None) {
        return 0;
    }
    if df_env_set() == 0 {
        return TxErr.Funds;
    }
    df_hd_tx(df_e(), df_tx() + 32 * TX_SENDER);
    // max fee: gas limit * (max fee per gas, else gas price), scaled up
    let tw = df_tx();
    let maxw = w_new();
    let gl = w_low64(tw + 32 * TX_GASLIMIT);
    if w_le64(tw + 32 * TX_TYPE, 1) {
        hd_spend(maxw, gl, tw + 32 * TX_GASPRICE);
    } else {
        hd_spend(maxw, gl, tw + 32 * TX_MAX_FEE);
    }
    let r = df_resolve(maxw);
    if r != 0 {
        return r;
    }
    // the rest of resolve_fee_context, as hd_exec_tx runs it: TIP-20 USD fee
    // token and balance >= max fee (not only the effective-price collection)
    if hd_fee_check(maxw) != IfRes.Ok {
        return TxErr.Funds;
    }
    return 0;
}

@total fn w_le64(a: u64, v: u64) -> u64 {
    return w_fits64(a) && w_low64(a) <= v;
}

// v[0..32] == 0
@span(v, 32) fn df_zero32(v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if span_ld8(v, 32, i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn df_resolve(maxw: u64) -> u64 {
    hd_fr_n = 0;
    let to = rt_alloc(32);
    let hasto = w_is_zero(dp_txw + 32 * TX_IS_CREATE);
    if hasto {
        df_addr20(to, dp_txw + 32 * TX_TO);
    }
    if df_hd_set_user(hasto, to, df_data(), tz_dlen) {
        return 0;
    }
    // stored user preference
    let k = df_hd_tw(13);
    df_hd_map_payer(k, HD_FM_USER);
    let v = df_hd_tw(14);
    df_hd_fsload(0, k, v);        // tempo_tx_pre reads it again in the journal
    if df_zero32(v) == 0 {
        df_hd_set_token(v + 12, 0);
        return 0;
    }
    // a TIP-20 transfer / transferWithMemo (pre-T7 also 0x940a4e45) call
    if hasto {
        let s = df_sel(df_data(), tz_dlen);
        let ok = s == 0xa9059cbb || s == 0x95777d59;
        if tempo_before(Fork.T7) && s == 0x940a4e45 {
            ok = 1;
        }
        if ok {
            let vt = hd_valid_fee_token(to);
            if vt == 2 {
                return TxErr.Funds;
            }
            if vt == 1 {
                df_hd_set_token(to, 0);
                return 0;
            }
        }
    }
    let dx = df_hd_dex_in(hasto, to, df_data(), tz_dlen);
    if dx == 2 {
        return TxErr.Funds;
    }
    if dx == 1 {
        return 0;
    }
    if tempo_before(Fork.T13) || w_is_zero(maxw) {
        df_hd_set_token(to, 1);
        return 0;
    }
    let bw = df_hd_tw(15);
    df_hd_map_payer(k, HD_T20_BALANCES);
    df_hd_fsload(1, k, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        df_hd_set_token(to, 1);
        return 0;
    }
    df_hd_fsload(2, k, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        df_hd_set_token(to, 2);
        return 0;
    }
    return TxErr.Funds;
}

// The fee Transfer(payer, fee manager, actual) log handler.tl appends to
// the receipt (hd_logs_build) after the tx's own logs.
fn dp_fee_logs() -> u64 {
    if fork_is(dp_tempo, Fork.None) {
        return 0;
    }
    if hd_fee_log == HdFeeLog.Transfer {
        return 1;
    }
    return 0;
}

// The same actual fields and order as handler.tl's hd_logs_build, copied
// from its initialized fixed-size buffers; no reference-derived log data.
@span(dst, 124) fn df_hd_fee_fields(dst: u64) -> u64 {
    hd_init();
    if hd_topic == 0 || hd_fee_amt == 0 {
        return 0;
    }
    hd_copy(dst, hd_ftok(), 20);
    hd_copy(dst + 20, hd_topic, 32);
    hd_copy(dst + 52, hd_fpay(), 20);
    hd_copy(dst + 72, hd_afm(), 20);
    hd_copy(dst + 92, hd_fee_amt, 32);
    return 0;
}

fn dp_fee_dump_logs() -> u64 {
    if dp_fee_logs() == 0 {
        return 0;
    }
    let f = rt_alloc(124);
    df_hd_fee_fields(f);
    put_s('l', 'o', 'g', ' ');
    dp_log_hex(f, 20);
    put(' ');
    dp_log_hex(f + 20, 32);
    put(' ');
    dp_log_address_topic(f + 52);
    put(' ');
    dp_log_address_topic(f + 72);
    put_s(' ', ':', ' ', 0);
    dp_log_hex(f + 92, 32);
    put('\n');
    return 0;
}
