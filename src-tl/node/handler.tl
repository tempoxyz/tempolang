// node handler.tl: Tempo transaction semantics around tl-exec (lane node2,
// child "handler"). Defines exec_tx (node/iface.tl's execution seam); the
// EVM part of non-0x76 transactions is tl-exec's na_exec_tx
// (exec/node_adapter.tl). Reference: tempoxyz/tempo 123d4f7
// crates/evm/src/handler.rs, handler/config.rs, fee_manager.rs,
// crates/precompiles/src/tip_fee_manager, tip20.
//
// Per transaction:
//   1. resolve the fee payer and fee token (fee_manager.rs resolve_fee_token)
//   2. execute (na_exec_tx; 0x76 batches in hd_aa, handler_aa.tl)
//   3. settle the fee (config.rs settle_transaction -> TipFeeManager
//      collect_fee_post_tx -> TIP20 transfer_fee_post_tx): the fee payer
//      pays ceil(gas_used * price / 1e12) of the fee token to the fee
//      manager, which logs Transfer(fee_payer, 0xfeec.., actual) after the
//      transaction's own logs; collected_fees[beneficiary][validator token]
//      grows by the amount (same-token route only so far).
//   4. if_logs = the receipt's RLP log list (logs.tl records + the fee log).
//
// Storage goes through state.tl (sx_*), so reads see this block's writes;
// na_write_back() pushes the fee writes to the node state.

const HD_OUTCAP = 268435456;     // receipt log list bytes (mmap'd)
const HD_SCALE = 1000000000000;  // TEMPO_GAS_PRICE_SCALING_FACTOR (1e12)

var hd_inited: u64;
var hd_w: u64;          // scratch words hd_w + 32k, k < 24
var hd_b: u64;          // 512 scratch bytes
var hd_out: u64;        // receipt log list
var hd_out_len: u64;
var hd_a_fm: u64;       // 20-byte constants
var hd_a_path: u64;
var hd_a_ousd: u64;
var hd_a_dex: u64;
var hd_topic: u64;      // Transfer(address,address,uint256) topic, 32 bytes
var hd_fee_token: u64;  // 20 bytes: resolved fee token of the current tx
var hd_fee_payer: u64;  // 20 bytes
var hd_fee_amt: u64;    // 32 bytes big-endian: actual spending
var hd_fee_log: u64;    // 1: append the fee Transfer log
var hd_val_tok: u64;    // 20 bytes: validator token of the beneficiary
var hd_k: u64;          // 32-byte key scratch
var hd_v: u64;          // 32-byte value scratch
var hd_v2: u64;
var hd_nunsup: u64;     // fee routes not modelled in state (cross-token swap)
var hd_chctx: u64;      // 32: channel open context hash of the current tx
var hd_ctx_tx: u64;     // its tx slot and sender, hashed on first use
var hd_ctx_snd: u64;
var hd_ctx_ok: u64;

fn hd_init() -> u64 {
    if hd_inited == 1 {
        return 0;
    }
    hd_inited = 1;
    hd_w = arena_alloc(32 * 24);
    hd_b = arena_alloc(512);
    hd_out = mmap(HD_OUTCAP);
    hd_a_fm = arena_alloc(32);
    hd_a_path = arena_alloc(32);
    hd_a_ousd = arena_alloc(32);
    hd_a_dex = arena_alloc(32);
    hd_topic = arena_alloc(32);
    hd_fee_token = arena_alloc(32);
    hd_fee_payer = arena_alloc(32);
    hd_fee_amt = arena_alloc(32);
    hd_val_tok = arena_alloc(32);
    hd_k = arena_alloc(32);
    hd_v = arena_alloc(32);
    hd_v2 = arena_alloc(32);
    hd_chctx = arena_alloc(32);
    hd_zero(hd_a_fm, 20);
    store8(hd_a_fm, 0xfe);
    store8(hd_a_fm + 1, 0xec);
    hd_zero(hd_a_path, 20);
    store8(hd_a_path, 0x20);
    store8(hd_a_path + 1, 0xc0);
    hd_zero(hd_a_dex, 20);
    store8(hd_a_dex, 0xde);
    store8(hd_a_dex + 1, 0xc0);
    // OUSD 0x20c0000000000000000000006a37da5c996874be (hardfork constants.rs:12)
    hd_zero(hd_a_ousd, 20);
    store8(hd_a_ousd, 0x20);
    store8(hd_a_ousd + 1, 0xc0);
    hd_put64be(hd_a_ousd + 12, 0x6a37da5c996874be);
    hd_put64be(hd_topic, 0xddf252ad1be2c89b);
    hd_put64be(hd_topic + 8, 0x69c2b068fc378daa);
    hd_put64be(hd_topic + 16, 0x952ba7f163c4a116);
    hd_put64be(hd_topic + 24, 0x28f55a4df523b3ef);
    return 0;
}

fn hd_tw(k: u64) -> u64 {
    return hd_w + 32 * k;
}

fn hd_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        store8(a + i, 0);
        i = i + 1;
    }
    return 0;
}

fn hd_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn hd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn hd_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn hd_put64be(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

fn hd_get32be(p: u64) -> u64 {
    return (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3);
}

// ---- storage through state.tl ---------------------------------------------

// state.tl entry of slot k32 (32 bytes) of account a20, loaded on first sight.
fn hd_ent(a20: u64, k32: u64) -> u64 {
    let aw = hd_tw(20);
    w_from_be(aw, a20, 0, 20);
    let ai = sx_slot(aw);
    let kw = hd_tw(21);
    w_from_be(kw, k32, 0, 32);
    return sx_sfind(0, ai, kw, 1) - 1;
}

fn hd_sload(a20: u64, k32: u64, out32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    hd_warm(a20, e);
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}

// Storage reads and writes through the EVM storage provider warm the slot
// and its account (storage/evm.rs sload_journal: account.warm()).
fn hd_warm(a20: u64, e: u64) -> u64 {
    let aw = hd_tw(20);
    w_from_be(aw, a20, 0, 20);
    sx_warm_acct(sx_slot(aw));
    sx_warm_slot(e);
    return 0;
}

fn hd_sstore(a20: u64, k32: u64, v32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    hd_warm(a20, e);
    let vw = hd_tw(22);
    w_from_be(vw, v32, 0, 32);
    if w_eq(vw, sx_ent(e) + 40) == 0 {
        sx_sto_write(e, vw);
    }
    return 0;
}

// out32 = keccak256(pad32(key[0..klen]) || pad32(slot)): Solidity mapping slot.
fn hd_map(out32: u64, key: u64, klen: u64, slot: u64) -> u64 {
    let b = hd_b;
    hd_zero(b, 64);
    hd_copy(b + 32 - klen, key, klen);
    hd_put64be(b + 56, slot);
    keccak256(b, 64, out32);
    return 0;
}

// out32 = keccak256(pad32(key[0..klen]) || base32): nested mapping slot.
fn hd_map2(out32: u64, key: u64, klen: u64, base32: u64) -> u64 {
    let b = hd_b;
    hd_zero(b, 32);
    hd_copy(b + 32 - klen, key, klen);
    hd_copy(b + 32, base32, 32);
    keccak256(b, 64, out32);
    return 0;
}

// TIP-20 layout (precompiles/src/tip20/mod.rs:77, #[contract] packing:
// next_quote_token and transfer_policy_id share slot 7): currency 4,
// total_supply 8, balances 9, allowances 10, permit_nonces 11, paused 12.
const HD_T20_CURRENCY = 4;
const HD_T20_BALANCES = 9;
// TipFeeManager (tip_fee_manager/mod.rs:31): validator_tokens 0,
// user_tokens 1, collected_fees 2, pools 3.
const HD_FM_VALIDATOR = 0;
const HD_FM_USER = 1;
const HD_FM_COLLECTED = 2;

fn hd_is_tip20(a20: u64) -> u64 {
    return load8(a20) == 0x20 && load8(a20 + 1) == 0xc0 && hd_iszero(a20 + 2, 10);
}

// is_valid_fee_token (evm/src/common.rs:222): TIP-20 prefix and currency
// "USD" (short string: bytes, then 2 * len in the last byte).
fn hd_valid_fee_token(a20: u64) -> u64 {
    if hd_is_tip20(a20) == 0 {
        return 0;
    }
    let k = hd_k;
    hd_zero(k, 32);
    store8(k + 31, HD_T20_CURRENCY);
    let v = hd_v;
    hd_sload(a20, k, v);
    if load8(v) != 0x55 || load8(v + 1) != 0x53 || load8(v + 2) != 0x44 || load8(v + 31) != 6 {
        return 0;
    }
    return hd_iszero(v + 3, 28);
}

// Balance of holder20 in token20 into out32.
fn hd_balance(token20: u64, holder20: u64, out32: u64) -> u64 {
    hd_map(hd_k, holder20, 20, HD_T20_BALANCES);
    return hd_sload(token20, hd_k, out32);
}

// balances[holder] += d (add = 1) or -= d, d a word; returns 1 on underflow.
fn hd_bal_add(token20: u64, holder20: u64, d: u64, add: u64) -> u64 {
    let k = hd_tw(10);
    hd_map(k, holder20, 20, HD_T20_BALANCES);
    let v = hd_tw(11);
    hd_sload(token20, k, v);
    let w = hd_tw(12);
    w_from_be(w, v, 0, 32);
    if add == 1 {
        w_add(w, w, d);
    } else {
        if w_lt(w, d) {
            return 1;
        }
        w_sub(w, w, d);
    }
    w_to_be(v, 0, w);
    hd_sstore(token20, k, v);
    return 0;
}

// ---- fee token resolution (fee_manager.rs resolve_fee_token) --------------

// The calls of tx as (to20 or 0 for create, data, len) through hd_call_*.
var hd_ncalls: u64;
var hd_cto: [u64; 1024];
var hd_cdata: [u64; 1024];
var hd_clen: [u64; 1024];

fn hd_calls_of(tx: u64) -> u64 {
    let ty = po[tx];
    let s = pv[tx];
    hd_ncalls = 0;
    if ty == TX_TEMPO {
        let cs = fld(s, 4);
        let k = 0;
        while k < pl[cs] && k < 1024 fuel 1024 {
            let c = fld(cs, k);
            let tf = fld(c, 0);
            hd_cto[k] = 0;
            if pp[tf] != 0 {
                hd_cto[k] = po[tf];
            }
            let df = fld(c, 2);
            hd_cdata[k] = po[df];
            hd_clen[k] = pl[df];
            k = k + 1;
        }
        hd_ncalls = k;
        return 0;
    }
    let fto = 3;
    let fd = 5;
    if ty == TX_2930 {
        fto = 4; fd = 6;
    } else if ty == TX_1559 || ty == TX_7702 {
        fto = 5; fd = 7;
    }
    let tf = fld(s, fto);
    hd_cto[0] = 0;
    if pp[tf] != 0 {
        hd_cto[0] = po[tf];
    }
    let df = fld(s, fd);
    hd_cdata[0] = po[df];
    hd_clen[0] = pl[df];
    hd_ncalls = 1;
    return 0;
}

fn hd_sel(k: u64) -> u64 {
    if hd_clen[k] < 4 {
        return 0;
    }
    return hd_get32be(hd_cdata[k]);
}

var hd_ut_read: u64;     // 1 when hd_resolve_token read user_tokens[fee_payer]

// Resolves hd_fee_token for tx paid by hd_fee_payer (sender20 the signer),
// max_fee32 = gas_limit * max_fee_per_gas scaled (32 bytes BE, word in
// maxw). Returns IF_OK or IF_INVALID (no fallback token covers max_fee).
fn hd_resolve_token(tx: u64, sender20: u64, maxw: u64) -> u64 {
    hd_ut_read = 0;
    let ty = po[tx];
    let aa = ty == TX_TEMPO;
    hd_calls_of(tx);
    if aa {
        let ft = fld(pv[tx], T_FEE_TOKEN);
        if pp[ft] != 0 {
            hd_copy(hd_fee_token, po[ft], 20);
            return IF_OK;
        }
    }
    let self_pay = hd_eq(hd_fee_payer, sender20, 20);
    // setUserToken(address) to the fee manager by the payer itself (non-AA)
    if aa == 0 && self_pay && hd_ncalls > 0 && hd_cto[0] != 0 && hd_eq(hd_cto[0], hd_a_fm, 20) && hd_sel(0) == 0xe7897444 && hd_clen[0] >= 36 && hd_iszero(hd_cdata[0] + 4, 12) {
        hd_copy(hd_fee_token, hd_cdata[0] + 16, 20);
        return IF_OK;
    }
    // stored user preference
    let k = hd_tw(13);
    hd_map(k, hd_fee_payer, 20, HD_FM_USER);
    let v = hd_tw(14);
    hd_sload(hd_a_fm, k, v);
    hd_ut_read = 1;
    if hd_iszero(v, 32) == 0 {
        hd_copy(hd_fee_token, v + 12, 20);
        return IF_OK;
    }
    // inferred from TIP-20 transfer / transferWithMemo calls to one token
    if hd_ncalls > 0 && hd_cto[0] != 0 {
        let to = hd_cto[0];
        let can = 1;
        if aa && self_pay == 0 {
            can = 0;
        }
        let j = 0;
        while can == 1 && j < hd_ncalls fuel 1024 {
            let s = hd_sel(j);
            if hd_cto[j] == 0 || hd_eq(hd_cto[j], to, 20) == 0 {
                can = 0;
            } else if s != 0xa9059cbb && s != 0x95777d59 {
                if gas_tempo >= TEMPO_T7 || s != 0x940a4e45 {
                    can = 0;
                }
            }
            j = j + 1;
        }
        if can == 1 && hd_valid_fee_token(to) {
            hd_copy(hd_fee_token, to, 20);
            return IF_OK;
        }
    }
    // Stablecoin DEX swaps: tokenIn (one call for AA)
    if hd_ncalls > 0 && hd_cto[0] != 0 && hd_eq(hd_cto[0], hd_a_dex, 20) && (aa == 0 || hd_ncalls == 1) {
        let s = hd_sel(0);
        if (s == 0xf8856c0f || s == 0xf0122b75) && hd_clen[0] >= 4 + 128 && hd_iszero(hd_cdata[0] + 4, 12) {
            if hd_valid_fee_token(hd_cdata[0] + 16) {
                hd_copy(hd_fee_token, hd_cdata[0] + 16, 20);
                return IF_OK;
            }
        }
    }
    if gas_tempo < TEMPO_T13 || w_is_zero(maxw) {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return IF_OK;
    }
    // T13 fallback list: pathUSD, then OUSD, the first covering max_fee
    let bw = hd_tw(15);
    hd_balance(hd_a_path, hd_fee_payer, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return IF_OK;
    }
    hd_balance(hd_a_ousd, hd_fee_payer, v);
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        hd_copy(hd_fee_token, hd_a_ousd, 20);
        return IF_OK;
    }
    return IF_INVALID;
}

// ---- resolve_fee_context checks (handler/config.rs:309) --------------------

const HD_T20_PAUSED = 12;

// Storage read outside the journal's warm set (StorageActions::disabled /
// read-only storage ctx): the value as this block sees it, nothing warmed.
fn hd_peek(a20: u64, k32: u64, out32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}

// 1 when the TIP-20 token's currency is the short string "USD"
// (ensure_tip20_usd, common.rs:188), read without warming.
fn hd_usd_peek(a20: u64) -> u64 {
    let k = hd_tw(17);
    hd_zero(k, 32);
    store8(k + 31, HD_T20_CURRENCY);
    let v = hd_tw(18);
    hd_peek(a20, k, v);
    if load8(v) != 0x55 || load8(v + 1) != 0x53 || load8(v + 2) != 0x44 || load8(v + 31) != 6 {
        return 0;
    }
    return hd_iszero(v + 3, 28);
}

// 1: print an FC line per hd_fee_check (tests/node/fee/run.sh sets it).
const HD_FCDEBUG = 0;
const HD_KADEBUG = 0;   // 1: print "KA ..." per keychain tx / key authorization (tests/node/keychain)
var hd_fc_last: u64;    // reason of the last hd_fee_check rejection (0: ok)
var hd_fc_ty: u64;      // tx type of the current hd_fee_check (FC lines)

// After fee-token resolution, the rest of resolve_fee_context
// (handler/config.rs:350-372), for every tx type and fork:
//   FeeTokenNotTip20 when the resolved token lacks the 0x20c0 prefix (1);
//   validate_fee_token -> FeeTokenNotUsdCurrency when max_fee != 0 (2);
//   InsufficientFeeTokenBalance when balance(fee_token, fee_payer) <
//   max_fee = ceil(gas_limit * max_fee_per_gas / 1e12) (3).
// maxw is max_fee (word). Reads leave the warm set alone. Returns IF_OK or
// IF_INVALID (the block is invalid).
fn hd_fee_check(maxw: u64) -> u64 {
    hd_fc_last = 0;
    if hd_is_tip20(hd_fee_token) == 0 {
        hd_fc_last = 1;
        return IF_INVALID;
    }
    if w_is_zero(maxw) == 0 && hd_usd_peek(hd_fee_token) == 0 {
        hd_fc_last = 2;
        return IF_INVALID;
    }
    let k = hd_tw(17);
    hd_map(k, hd_fee_payer, 20, HD_T20_BALANCES);
    let v = hd_tw(18);
    hd_peek(hd_fee_token, k, v);
    let bw = hd_tw(19);
    w_from_be(bw, v, 0, 32);
    if HD_FCDEBUG == 1 {
        // "FC <block> <payer> <token> <balance> <slot> <type> <sponsored> <max_fee>" (tests/node/fee)
        put(70); put(67); put(32); put_num(load64(hd_env + BE_NUMBER)); put(32);
        hd_phex(hd_fee_payer, 20); put(32); hd_phex(hd_fee_token, 20); put(32);
        hd_phex(v, 32); put(32);
        hd_phex(k, 32); put(32); put_num(hd_fc_ty); put(32);
        put(48 + (hd_eq(hd_fee_payer, hd_sender, 20) == 0)); put(32);
        w_to_be(hd_tw(18), 0, maxw);
        hd_phex(hd_tw(18), 32); put(10);
    }
    if w_lt(bw, maxw) {
        hd_fc_last = 3;
        return IF_INVALID;
    }
    return IF_OK;
}

// 1 when the fee token is paused (TIP20 transfer_fee_pre_tx check_not_paused,
// tip20/mod.rs:1472: FeeTokenPaused), read without warming.
fn hd_paused_peek(a20: u64) -> u64 {
    let k = hd_tw(17);
    hd_zero(k, 32);
    store8(k + 31, HD_T20_PAUSED);
    let v = hd_tw(18);
    hd_peek(a20, k, v);
    return load8(v + 31) != 0;
}

// d = ceil(gas * price / 1e12) (calc_gas_balance_spending), price a word.
fn hd_spend(d: u64, gas: u64, price: u64) -> u64 {
    let g = hd_tw(16);
    w_set64(g, gas);
    w_mul(d, g, price);
    w_set64(g, HD_SCALE - 1);
    w_add(d, d, g);
    w_set64(g, HD_SCALE);
    w_div(d, d, g);
    return 0;
}

// Validator token of the block beneficiary (env coinbase): stored
// preference, else pathUSD.
fn hd_validator_token(env: u64) -> u64 {
    let k = hd_tw(13);
    hd_map(k, env + BE_COINBASE, 20, HD_FM_VALIDATOR);
    let v = hd_tw(14);
    hd_sload(hd_a_fm, k, v);
    if hd_iszero(v, 32) {
        hd_copy(hd_val_tok, hd_a_path, 20);
    } else {
        hd_copy(hd_val_tok, v + 12, 20);
    }
    return 0;
}

// collect_fee_pre_tx (tip_fee_manager/mod.rs:158 -> TIP20 transfer_fee_pre_tx):
// the payer moves collected (word) of the fee token to the fee manager,
// inside the transaction's journal (its slots become warm). Returns 1 when
// the payer cannot cover it (the transaction is invalid). Keychain spending
// limits, TIP-403 sender authorization and AMM liquidity reservation are
// not modelled yet.
fn hd_fee_pre(coll: u64) -> u64 {
    hd_fp_init();
    hd_zero(hd_fp_hop, 20);
    np_noncred_clear();              // resolve_fee_context: non_creditable_slots.clear()
    if w_is_zero(coll) {
        return 0;
    }
    np_fee_warm(hd_fee_token, hd_fee_payer, hd_env + BE_COINBASE);
    // validate_fee_token (config.rs:359 -> ensure_tip20_usd): the fee
    // token's currency slot is read through the journal, warm afterwards
    if hd_is_tip20(hd_fee_token) {
        let ck = hd_tw(13);
        hd_zero(ck, 32);
        store8(ck + 31, HD_T20_CURRENCY);
        hd_sload(hd_fee_token, ck, hd_tw(14));
    }
    if hd_is_tip20(hd_fee_token) && hd_paused_peek(hd_fee_token) {
        return 1;                    // FeeTokenPaused
    }
    if hd_kc_on == 1 && hd_eq(hd_fee_payer, hd_sender, 20) {
        if hd_kc_spend(hd_sender, hd_fee_token, coll) != 0 {
            return 1;
        }
    }
    hd_rw_fee(hd_fee_token, hd_fee_payer, coll, 0);
    if hd_bal_add(hd_fee_token, hd_fee_payer, coll, 0) != 0 {
        return 1;
    }
    hd_bal_add(hd_fee_token, hd_a_fm, coll, 1);
    // plan_fee_route + reserve_fee_liquidity (amm.rs:587, mod.rs:190): the
    // route is fixed here from max_amount = coll; no route is invalid.
    hd_validator_token(hd_env);
    if hd_fee_route(hd_fee_token, hd_val_tok, coll) == 0 {
        return 1;
    }
    if gas_tempo >= TEMPO_T7 {
        hd_noncred_set();
    }
    return 0;
}

// collect_fee (T7, a fee collected): NonCreditableSlots::initialize with the
// fee payer, the fee token and, when the payer is the sender signing with an
// access key that enforces limits, that key.
fn hd_noncred_set() -> u64 {
    np_noncred_init();
    hd_map(np_nc_s1, hd_fee_payer, 20, T20_BAL);
    let hk = 0;
    if hd_kc_on == 1 && hd_eq(hd_fee_payer, hd_sender, 20) {
        hk = hd_kc_row(hd_sender, hd_fee_token, np_nc_s2);
    }
    return np_noncred_set(hd_fee_token, hd_a_kc, np_nc_s1, hk, np_nc_s2);
}

// collect_fee_post_tx (mod.rs:234 -> transfer_fee_post_tx): refund
// coll - actual to the payer, credit collected_fees[beneficiary][validator
// token] with actual (same-token route; cross-token AMM swaps at 9970/10000
// counted in hd_nunsup), and arm the Transfer(payer, fee manager, actual) log.
fn hd_fee_post(actual_in: u64, coll: u64, env: u64) -> u64 {
    hd_fp_init();
    // private copy: callers' scratch words (hd_xw) are reused by the
    // keychain refund below
    let actual = hd_fpw(0);
    w_copy(actual, actual_in);
    if w_is_zero(coll) && w_is_zero(actual) == 0 {
        return 0;
    }
    if w_is_zero(actual) && w_eq(coll, actual) {
        return 0;
    }
    hd_fee_log = 1;
    w_to_be(hd_fee_amt, 0, actual);
    let refund = hd_fpw(1);
    w_sub(refund, coll, actual);
    if w_is_zero(refund) == 0 {
        if hd_kc_on == 1 && hd_eq(hd_fee_payer, hd_sender, 20) {
            hd_kc_refund(hd_sender, hd_fee_token, refund);
        }
        hd_rw_fee(hd_fee_token, hd_fee_payer, refund, 1);
        hd_bal_add(hd_fee_token, hd_a_fm, refund, 0);
        hd_bal_add(hd_fee_token, hd_fee_payer, refund, 1);
    }
    if w_is_zero(actual) {
        return 0;
    }
    hd_validator_token(env);
    // mod.rs:234: same token, else the AMM swap at M = 9970/10000 (direct,
    // or two hops through the route's intermediate fixed in hd_fee_pre)
    let amount = hd_fpw(2);
    if hd_eq(hd_fee_token, hd_val_tok, 20) {
        w_copy(amount, actual);
    } else if hd_iszero(hd_fp_hop, 20) {
        if hd_fee_swap(hd_fee_token, hd_val_tok, actual, amount) != 0 {
            hd_nunsup = hd_nunsup + 1;
            return 0;
        }
    } else {
        let mid = hd_fpw(3);
        if hd_fee_swap(hd_fee_token, hd_fp_hop, actual, mid) != 0 {
            hd_nunsup = hd_nunsup + 1;
            return 0;
        }
        if hd_fee_swap(hd_fp_hop, hd_val_tok, mid, amount) != 0 {
            hd_nunsup = hd_nunsup + 1;
            return 0;
        }
    }
    if w_is_zero(amount) {
        return 0;
    }
    let base = hd_tw(17);
    hd_map(base, env + BE_COINBASE, 20, HD_FM_COLLECTED);
    let k = hd_tw(18);
    hd_map2(k, hd_val_tok, 20, base);
    let v = hd_tw(19);
    hd_sload(hd_a_fm, k, v);
    let w = hd_fpw(4);
    w_from_be(w, v, 0, 32);
    w_add(w, w, amount);
    w_to_be(v, 0, w);
    hd_sstore(hd_a_fm, k, v);
    return 0;
}

// ---- fee AMM (tip_fee_manager/amm.rs) ---------------------------------------
// pools 3: Mapping<B256, Pool>, pool id keccak(abi.encode(user, validator)),
// Pool packs reserve_user_token (u128, low half) and reserve_validator_token
// (u128, high half). TIP-20 quote_token is slot 6.
const HD_FM_POOLS = 3;
const HD_T20_QUOTE = 6;

var hd_fp: u64;       // 16 private words for fee settlement
var hd_fp_hop: u64;   // 20 bytes: two-hop intermediate of this tx (transient), zero = direct
var hd_fp_b: u64;     // 64 bytes scratch

fn hd_fp_init() -> u64 {
    if hd_fp != 0 {
        return 0;
    }
    hd_fp = arena_alloc(32 * 16);
    hd_fp_hop = arena_alloc(32);
    hd_fp_b = arena_alloc(64);
    hd_zero(hd_fp_hop, 32);
    return 0;
}

fn hd_fpw(k: u64) -> u64 {
    return hd_fp + 32 * k;
}

// out = amount_in * 9970 / 10000 (compute_amount_out)
fn hd_amm_out(out: u64, a: u64) -> u64 {
    let g = hd_fpw(15);
    w_set64(g, 9970);
    w_mul(out, a, g);
    w_set64(g, 10000);
    w_div(out, out, g);
    return 0;
}

// Storage slot of pools[pool_id(user20, val20)] into out32.
fn hd_pool_slot(out32: u64, user20: u64, val20: u64) -> u64 {
    let b = hd_fp_b;
    hd_zero(b, 64);
    hd_copy(b + 12, user20, 20);
    hd_copy(b + 44, val20, 20);
    keccak256(b, 64, out32);
    hd_map(out32, out32, 32, HD_FM_POOLS);
    return 0;
}

// has_enough_reserve_validator_token: pool (user20, val20) holds a nonzero
// validator reserve >= amount (word).
fn hd_pool_enough(user20: u64, val20: u64, amount: u64) -> u64 {
    let k = hd_fpw(5);
    hd_pool_slot(k, user20, val20);
    let v = hd_fpw(6);
    hd_sload(hd_a_fm, k, v);
    if hd_iszero(v, 16) {
        return 0;
    }
    let r = hd_fpw(7);
    w_from_be(r, v, 0, 16);
    return w_lt(r, amount) == 0;
}

// plan_fee_route: 1 with hd_fp_hop set (zero = same token or direct pool),
// 0 when no pool route covers compute_amount_out(max).
fn hd_fee_route(user20: u64, val20: u64, max: u64) -> u64 {
    hd_zero(hd_fp_hop, 20);
    if hd_eq(user20, val20, 20) {
        return 1;
    }
    let out = hd_fpw(8);
    hd_amm_out(out, max);
    if hd_pool_enough(user20, val20, out) {
        return 1;
    }
    if gas_tempo < TEMPO_T5 {
        return 0;
    }
    let k = hd_fpw(9);
    hd_zero(k, 32);
    store8(k + 31, HD_T20_QUOTE);
    let q = hd_fpw(10);
    hd_sload(user20, k, q);
    let mid = q + 12;
    if hd_iszero(mid, 20) || hd_eq(mid, val20, 20) {
        return 0;
    }
    if hd_pool_enough(user20, mid, out) == 0 {
        return 0;
    }
    let out2 = hd_fpw(11);
    hd_amm_out(out2, out);
    if hd_pool_enough(mid, val20, out2) == 0 {
        return 0;
    }
    hd_copy(hd_fp_hop, mid, 20);
    return 1;
}

// execute_fee_swap: out = amount_in * M / SCALE; pool user += in, validator
// -= out. Returns 1 on insufficient liquidity or u128 overflow (state
// untouched).
fn hd_fee_swap(user20: u64, val20: u64, ain: u64, aout: u64) -> u64 {
    hd_amm_out(aout, ain);
    let k = hd_fpw(12);
    hd_pool_slot(k, user20, val20);
    let v = hd_fpw(13);
    hd_sload(hd_a_fm, k, v);
    let rv = hd_fpw(7);
    w_from_be(rv, v, 0, 16);
    let ru = hd_fpw(14);
    w_from_be(ru, v, 16, 16);
    if w_lt(rv, aout) {
        return 1;
    }
    w_sub(rv, rv, aout);
    w_add(ru, ru, ain);
    let t = hd_fp_b;
    w_to_be(t, 0, ru);
    if hd_iszero(t, 16) == 0 {
        return 1;
    }
    hd_copy(v + 16, t + 16, 16);
    w_to_be(t, 0, rv);
    hd_copy(v, t + 16, 16);
    hd_sstore(hd_a_fm, k, v);
    return 0;
}

// ---- receipt logs ---------------------------------------------------------

// Payload length of the fee Transfer log: [addr(21), [3 topics](2 + 99), data(33)].
const HD_FEE_PLEN = 155;

fn hd_logs_build() -> u64 {
    let total = 0;
    let k = 0;
    while k < lg_n fuel LG_MAX {
        let pl_ = lg_plen(k);
        total = total + lg_hlen(pl_) + pl_;
        k = k + 1;
    }
    if hd_fee_log == 1 {
        total = total + lg_hlen(HD_FEE_PLEN) + HD_FEE_PLEN;
    }
    let p = hd_out;
    p = p + lg_hdr(p, 0xc0, total);
    k = 0;
    while k < lg_n fuel LG_MAX {
        let r = lg_heap + load64(lg_tab + 8 * k);
        let ntop = load64(r + 8);
        let n = load64(r + 16);
        p = p + lg_hdr(p, 0xc0, lg_plen(k));
        store8(p, 0x80 + 20);
        hd_copy(p + 1, r + 24, 20);
        p = p + 21;
        p = p + lg_hdr(p, 0xc0, 33 * ntop);
        let t = 0;
        while t < ntop fuel 4 {
            store8(p, 0x80 + 32);
            hd_copy(p + 1, r + 44 + 32 * t, 32);
            p = p + 33;
            t = t + 1;
        }
        let d = r + 44 + 32 * ntop;
        if n == 1 && load8(d) < 128 {
            store8(p, load8(d));
            p = p + 1;
        } else {
            p = p + lg_hdr(p, 0x80, n);
            hd_copy(p, d, n);
            p = p + n;
        }
        k = k + 1;
    }
    if hd_fee_log == 1 {
        p = p + lg_hdr(p, 0xc0, HD_FEE_PLEN);
        store8(p, 0x80 + 20);
        hd_copy(p + 1, hd_fee_token, 20);
        p = p + 21;
        p = p + lg_hdr(p, 0xc0, 99);
        store8(p, 0x80 + 32);
        hd_copy(p + 1, hd_topic, 32);
        store8(p + 33, 0x80 + 32);
        hd_zero(p + 34, 12);
        hd_copy(p + 46, hd_fee_payer, 20);
        store8(p + 66, 0x80 + 32);
        hd_zero(p + 67, 12);
        hd_copy(p + 79, hd_a_fm, 20);
        p = p + 99;
        store8(p, 0x80 + 32);
        hd_copy(p + 1, hd_fee_amt, 32);
        p = p + 33;
    }
    hd_out_len = p - hd_out;
    if_logs = hd_out;
    if_logs_len = hd_out_len;
    return 0;
}

// ---- the seam --------------------------------------------------------------

// Effective gas price (word d) and max fee per gas (word m) of a non-0x76 tx.
fn hd_prices(tx: u64, env: u64, d: u64, m: u64) -> u64 {
    let ty = po[tx];
    let s = pv[tx];
    if ty == TX_LEGACY {
        na_span(d, fld(s, 1));
        w_copy(m, d);
        return 0;
    }
    if ty == TX_2930 {
        na_span(d, fld(s, 2));
        w_copy(m, d);
        return 0;
    }
    let pr = hd_tw(9);
    na_span(pr, fld(s, 2));
    na_span(m, fld(s, 3));
    w_set64(d, load64(env + BE_BASE_FEE));
    w_add(d, d, pr);
    if w_lt(m, d) {
        w_copy(d, m);
    }
    return 0;
}

fn hd_gas_limit(tx: u64) -> u64 {
    let ty = po[tx];
    let s = pv[tx];
    if ty == TX_LEGACY {
        return pv[fld(s, 2)];
    }
    if ty == TX_2930 {
        return pv[fld(s, 3)];
    }
    if ty == TX_TEMPO {
        return pv[fld(s, 3)];
    }
    return pv[fld(s, 4)];
}

var hd_env: u64;        // block env of the current tx (BE_* record)
var hd_sender: u64;     // sender (20 bytes) of the current tx
var hd_gprice: u64;     // word: effective gas price of the current tx

// 1: print "TXG <block> <gas used> <status>" per transaction.
const HD_TXDEBUG = 1;

// node/iface.tl exec_start: tl-exec's one-time start-up (na_init ->
// exec_init) and the handler's own allocations, once at node start.
// node/iface.tl exec_genesis_fork: the chain's genesis hardfork (node ordinal)
// for tl-exec's fork-boundary writes (forks.tl: which runtime set genesis runs).
fn exec_genesis_fork(hf: u64) -> u64 {
    na_genesis_fork = na_tempo(hf);
    return 0;
}

fn exec_start() -> u64 {
    na_init();
    hd_init();
    return IF_OK;
}

fn exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    let r = hd_exec_tx(tx, sender, env);
    if tp_cc_bad != 0 {
        // a T14+ account's config commitment (TIP-1113 root-key
        // retirement) was unknown: the result may be wrong, not invalid
        hd_aa_unsup = 90;
        r = IF_UNAVAILABLE;
    }
    if HD_TXDEBUG == 1 && if_txquiet == 0 {
        put(84); put(88); put(71); put(32); put_num(load64(env + BE_NUMBER)); put(32); put_num(if_gas_used); put(32); put_num(r);
        if r == IF_UNAVAILABLE { put(32); put(85); put(32); put_num(hd_aa_unsup); put(32); put_num(evm_unsupported); }
        put(10);
    }
    return r;
}

fn hd_exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    lg_reset();
    hd_fee_log = 0;
    hd_env = env;
    hd_sender = sender;
    hd_kc_on = 0;
    hd_ctx_tx = tx;
    hd_ctx_snd = sender;
    hd_ctx_ok = 0;
    tx_set_tempo(na_tempo(load64(env + BE_HARDFORK)));
    gas_set_fork(FORK_OSAKA, na_tempo(load64(env + BE_HARDFORK)));
    if po[tx] == TX_TEMPO {
        return hd_aa(tx, sender, env);
    }
    let price = hd_tw(0);
    let maxp = hd_tw(1);
    hd_prices(tx, env, price, maxp);
    hd_gprice = price;
    let gl = hd_gas_limit(tx);
    let maxw = hd_tw(2);
    hd_spend(maxw, gl, maxp);
    hd_copy(hd_fee_payer, sender, 20);
    if hd_resolve_token(tx, sender, maxw) != IF_OK {
        return IF_INVALID;
    }
    hd_fc_ty = po[tx];
    if hd_fee_check(maxw) != IF_OK {
        return IF_INVALID;
    }
    let r = na_exec_tx(tx, sender, env);
    if r != IF_OK {
        return r;
    }
    hd_logs_build();
    return IF_OK;
}

// TIP20ChannelReserve channel_open_context_hash seeded for every tx type
// (handler/config.rs resolve_fee_context; transaction.rs
// unique_tx_identifier): keccak256(encode_for_signing || sender), the
// expiring nonce hash for 0x76. Computed when the reserve's open first
// reads it.
fn hd_chctx_get() -> u64 {
    if hd_ctx_ok == 0 {
        hd_ctx_ok = 1;
        if tx_sighash(hd_ctx_tx, hd_chctx) != 0 || wp + 20 > ENC_CAP {
            hd_zero(hd_chctx, 32);
            return hd_chctx;
        }
        hd_copy(wb + wp, hd_ctx_snd, 20);
        keccak256(wb, wp + 20, hd_chctx);
    }
    return hd_chctx;
}

// tx.tl hooks: before the frame, after the nonce
// bump and the warm set (evm2 eip1559.rs:86 before_execution), and after
// refunds and the floor, before the journal closes (settle_transaction).
fn tempo_tx_pre(sender: u64, gl: u64) -> u64 {
    hd_aa_init();
    hd_kc_transient(hd_sender);      // resolve_fee_context: set_tx_origin
    let coll = hd_tw(4);
    hd_spend(coll, gl, ev_price);
    // resolve_fee_context runs inside the transaction's journal: the
    // user_tokens[fee_payer] read (fee_manager.rs resolve_fee_token) leaves
    // the slot warm. Non-0x76 txs resolve before sx_tx_begin, so warm it here.
    if hd_ut_read == 1 && po[hd_ctx_tx] != TX_TEMPO {
        let k = hd_tw(13);
        hd_map(k, hd_fee_payer, 20, HD_FM_USER);
        hd_sload(hd_a_fm, k, hd_tw(14));
    }
    return hd_fee_pre(coll);
}

fn tempo_tx_post(sender: u64, used: u64, gl: u64) -> u64 {
    let actual = hd_tw(3);
    let coll = hd_tw(4);
    hd_spend(actual, used, ev_price);
    hd_spend(coll, gl, ev_price);
    return hd_fee_post(actual, coll, hd_env);
}


// ---- 0x76 TempoTransaction (handler.rs prepare_aa / execute_aa) -----------

const HD_MAXC = 1024;
const HD_EXP_GAS = 13000;        // EXPIRING_NONCE_GAS (handler.rs:85)
const HD_NEW_ACCT = 250000;      // TIP-1000 NewAccountCost (T1+)
const HD_KC_GAS = 3000;          // KEYCHAIN_VALIDATION_GAS = COLD_SLOAD + 900
const HD_NONCE = 0;              // NonceManager (nonce/mod.rs:44): nonces 0,
const HD_SEEN = 1;               // expiring_nonce_seen 1, expiring_nonce_ring 2,
const HD_RING = 2;               // expiring_nonce_ring_ptr 3
const HD_RING_PTR = 3;

var hd_a_nonce: u64;     // 0x4e4f4e4345 00.. (20 bytes)
var hd_ntopic: u64;      // NonceIncremented topic
var hd_buf: u64;         // signing payload || sender (mmap'd)
var hd_ctw: u64;         // call target words (HD_MAXC)
var hd_ccr: u64;         // call is CREATE flags (HD_MAXC bytes)
var hd_cd: u64;          // call data addresses (u64 each)
var hd_cl: u64;          // call data lengths
var hd_aa_inited: u64;
var hd_x: u64;           // hd_aa scratch words (apart from hd_w, which the helpers use)
var hd_nkc: u64;         // keychain-signed 0x76 txs (access-key checks not modelled)
var hd_aa_unsup: u64;    // reason of the last IF_UNAVAILABLE from hd_aa

fn hd_xw(k: u64) -> u64 {
    return hd_x + 32 * k;
}

fn hd_aa_init() -> u64 {
    if hd_aa_inited == 1 {
        return 0;
    }
    hd_aa_inited = 1;
    hd_x = arena_alloc(32 * 24);
    hd_a_kc = arena_alloc(32);
    hd_zero(hd_a_kc, 20);
    store8(hd_a_kc, 0xaa);
    store8(hd_a_kc + 1, 0xaa);
    store8(hd_a_kc + 2, 0xaa);
    store8(hd_a_kc + 3, 0xaa);
    hd_kid = arena_alloc(32);
    hd_a_nonce = arena_alloc(32);
    hd_zero(hd_a_nonce, 20);
    store8(hd_a_nonce, 0x4e);
    store8(hd_a_nonce + 1, 0x4f);
    store8(hd_a_nonce + 2, 0x4e);
    store8(hd_a_nonce + 3, 0x43);
    store8(hd_a_nonce + 4, 0x45);
    hd_ntopic = arena_alloc(32);
    hd_put64be(hd_ntopic, 0x42d98041765078b1);
    hd_put64be(hd_ntopic + 8, 0x557c6a9fe7e4a272);
    hd_put64be(hd_ntopic + 16, 0x30ca413fc141df57);
    hd_put64be(hd_ntopic + 24, 0xd89acd6cc68ffb45);
    hd_buf = mmap(16777216 + 64);
    hd_ctw = arena_alloc(32 * HD_MAXC);
    hd_ccr = arena_alloc(HD_MAXC);
    hd_cd = arena_alloc(8 * HD_MAXC);
    hd_cl = arena_alloc(8 * HD_MAXC);
    return 0;
}

// A log made outside the EVM (protocol storage context): same record and
// journal entry as logs.tl's lg_add, topics from memory (ntop * 32 bytes).
fn hd_lg_add(a20: u64, ntop: u64, topics: u64, data: u64, n: u64) -> u64 {
    lg_init();
    lg_sync();
    let jpos = jr_n;
    jr_push(LG_J, lg_n, 0);
    store64(lg_tab + 8 * lg_n, lg_hp);
    let r = lg_heap + lg_hp;
    store64(r, jpos);
    store64(r + 8, ntop);
    store64(r + 16, n);
    hd_copy(r + 24, a20, 20);
    hd_copy(r + 44, topics, 32 * ntop);
    hd_copy(r + 44 + 32 * ntop, data, n);
    let p = r + 44 + 32 * ntop + n;
    lg_n = lg_n + 1;
    lg_hp = (p - lg_heap + 7) / 8 * 8;
    store64(lg_tab + 8 * lg_n, lg_hp);
    return 0;
}

fn hd_u64_32(out32: u64, v: u64) -> u64 {
    hd_zero(out32, 24);
    hd_put64be(out32 + 24, v);
    return 0;
}

// 2D nonce slot nonces[account][key] (key32: 32 bytes) into out32.
fn hd_nonce_slot(out32: u64, acct20: u64, key32: u64) -> u64 {
    let base = hd_tw(6);
    hd_map(base, acct20, 20, HD_NONCE);
    return hd_map2(out32, key32, 32, base);
}

// check_and_mark_expiring_nonce (nonce/mod.rs:123) for hash32; 0 ok, 1 invalid.
fn hd_expiring(hash32: u64, vb: u64, now: u64) -> u64 {
    let maxs = 30;
    let cap = 300000;
    if gas_tempo >= TEMPO_T11 {
        maxs = 300;
        cap = 3000000;
    }
    if vb <= now || vb > now + maxs {
        return 1;
    }
    let k = hd_tw(7);
    let v = hd_tw(8);
    hd_map(k, hash32, 32, HD_SEEN);
    hd_sload(hd_a_nonce, k, v);
    if hd_be64(v) != 0 && hd_be64(v) > now {
        return 1;
    }
    hd_u64_32(k, HD_RING_PTR);
    hd_sload(hd_a_nonce, k, v);
    let ptr = hd_be64(v);
    let rk = hd_tw(9);
    hd_u64_32(hd_tw(10), ptr);
    hd_map(rk, hd_tw(10), 32, HD_RING);
    let old = hd_tw(11);
    hd_sload(hd_a_nonce, rk, old);
    if hd_iszero(old, 32) == 0 {
        hd_map(k, old, 32, HD_SEEN);
        hd_sload(hd_a_nonce, k, v);
        if hd_be64(v) != 0 && hd_be64(v) > now {
            return 1;
        }
        hd_u64_32(v, 0);
        hd_sstore(hd_a_nonce, k, v);
    }
    hd_sstore(hd_a_nonce, rk, hash32);
    hd_map(k, hash32, 32, HD_SEEN);
    hd_u64_32(v, vb);
    hd_sstore(hd_a_nonce, k, v);
    let next = ptr + 1;
    if next >= cap {
        next = 0;
    }
    hd_u64_32(k, HD_RING_PTR);
    hd_u64_32(v, next);
    hd_sstore(hd_a_nonce, k, v);
    return 0;
}

// Low 64 bits of a 32-byte big-endian value.
fn hd_be64(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn hd_aa(tx: u64, sender: u64, env: u64) -> u64 {
    hd_aa_init();
    let s = pv[tx];
    hd_aa_unsup = 0;
    if pl[fld(s, T_AUTHS)] != 0 {
        hd_aa_unsup = 1;             // tempo_authorization_list: not on mainnet yet
        return IF_UNAVAILABLE;
    }
    let ka = fld(s, T_KEYAUTH);
    let has_ka = pp[ka] != 0;
    let gl = pv[fld(s, 3)];
    let prio = hd_xw(0);
    let maxf = hd_xw(1);
    let price = hd_xw(2);
    na_span(prio, fld(s, 1));
    na_span(maxf, fld(s, 2));
    let bf = hd_xw(3);
    w_set64(bf, load64(env + BE_BASE_FEE));
    if w_gt(prio, maxf) || w_lt(maxf, bf) {
        return hd_inv(1);
    }
    w_add(price, bf, prio);
    if w_lt(maxf, price) {
        w_copy(price, maxf);
    }
    hd_gprice = price;
    if gl > load64(env + BE_GAS_LIMIT) {
        return hd_inv(2);
    }
    let nk = fld(s, 6);
    let nkw = hd_xw(4);
    na_span(nkw, nk);
    let nonce = pv[fld(s, 7)];
    let vb = pv[fld(s, 8)];
    let va = pv[fld(s, 9)];
    let now = load64(env + BE_TIMESTAMP);
    if va != 0 && now < va {
        return hd_inv(3);
    }
    if vb != 0 && now >= vb {
        return hd_inv(4);
    }
    let expiring = 0;
    if load64(nkw) == TP_MAX && load64(nkw + 8) == TP_MAX && load64(nkw + 16) == TP_MAX && load64(nkw + 24) == TP_MAX && gas_tempo >= TEMPO_T1 {
        expiring = 1;
    }
    if expiring == 1 && gas_tempo < TEMPO_T12 && nonce != 0 {
        return hd_inv(5);
    }
    // calls
    hd_calls_of(tx);
    let n = hd_ncalls;
    if n == 0 {
        return hd_inv(6);
    }
    let cs = fld(s, 4);
    let k = 0;
    while k < n fuel HD_MAXC {
        let c = fld(cs, k);
        let vf = fld(c, 1);
        if pl[vf] != 0 && hd_iszero(po[vf], pl[vf]) == 0 {
            return hd_inv(7);       // ValueTransferNotAllowedInAATx
        }
        w_zero(hd_ctw + 32 * k);
        store8(hd_ccr + k, 0);
        if hd_cto[k] == 0 {
            store8(hd_ccr + k, 1);
            if k != 0 {
                return hd_inv(8);   // validate_calls: CREATE only first
            }
        } else {
            w_from_be(hd_ctw + 32 * k, hd_cto[k], 0, 20);
        }
        store64(hd_cd + 8 * k, hd_cdata[k]);
        store64(hd_cl + 8 * k, hd_clen[k]);
        k = k + 1;
    }
    // signature gas
    let f = fld(s, T_SIG);
    if sig_parse(po[f], pl[f], SIGM_TEMPO) != 0 {
        return hd_inv(9);
    }
    let sg = 0;
    if sg_prim == SG_P256 {
        sg = 5000;
    } else if sg_prim == SG_WEBAUTHN {
        sg = 5000;
        let i = 0;
        while i < sg_wa_len fuel 4096 {
            if load8(sg_wa + i) == 0 {
                sg = sg + 4;
            } else {
                sg = sg + 16;
            }
            i = i + 1;
        }
    } else if sg_prim == SG_CONFIG {
        hd_aa_unsup = 3;             // configurable-account signatures (T14)
        return IF_UNAVAILABLE;
    }
    let keychain = sg_user != 0;
    let otype = sg_prim;             // the tx's (inner) signature type
    if keychain {
        sg = sg + HD_KC_GAS;
        hd_nkc = hd_nkc + 1;
        if recover_sender(tx, hd_b + 448) != 0 {
            return hd_inv(30);
        }
        hd_copy(hd_kid, sh_buf + 64, 20);
        hd_kc_on = 1;
    }
    // key authorization: validated statelessly, its gas is intrinsic
    let ka_gas = 0;
    let same_tx = 0;
    if has_ka {
        let kr = hd_ka_check(ka, sender, pv[fld(s, 0)]);
        if kr != IF_OK {
            return kr;
        }
        ka_gas = hd_ka_gas;
        hd_ka_deleg = 0;
        // validate_key_authorization (handler.rs), the access-key parts
        if keychain {
            if hd_eq(hd_ka_kid, hd_kid, 20) {
                if gas_tempo >= TEMPO_T3 && pv[fld(fld(ka, 0), 1)] != otype {
                    return hd_inv(55);   // key_type does not match the keychain signature type
                }
                if gas_tempo >= TEMPO_T6 && hd_ka_root == 0 {
                    return hd_inv(56);   // admin-signed: the tx key must be the signer
                }
                same_tx = 1;             // the key exists only after authorization
                hd_kc_on = 0;
            } else {
                if gas_tempo < TEMPO_T6 {
                    return hd_inv(57);   // AccessKeyCannotAuthorizeOtherKeys
                }
                if hd_ka_root {
                    return hd_inv(58);   // root-signed: must use the root tx signature
                }
                if hd_eq(hd_ka_signer, hd_kid, 20) == 0 || hd_ka_sigty != otype {
                    return hd_inv(59);   // admin-signed: signed by the tx key, same type
                }
                hd_ka_deleg = 1;         // prepare_keychain checks the key is admin
            }
        } else if hd_ka_root == 0 {
            return hd_inv(56);           // admin-signed: must be signed by the tx key
        }
    }
    // access list counts
    let al = fld(s, 5);
    let nal = pl[al];
    let nkeys = 0;
    k = 0;
    while k < nal fuel 4096 {
        nkeys = nkeys + pl[fld(fld(al, k), 1)];
        k = k + 1;
    }
    // T14 batch-target access reads the prewarm set (tempo.tl tp_pw_*): the
    // caller, the first call's target, the base precompiles, the access list.
    tp_pw_reset();
    tp_pw_add20(sender);
    if hd_cto[0] != 0 {
        tp_pw_add20(hd_cto[0]);
    }
    k = 0;
    while k < nal fuel 4096 {
        tp_pw_add20(po[fld(fld(al, k), 0)]);
        k = k + 1;
    }
    // intrinsic (pre-T14 order: before the warm set)
    let intr = tp_aa_intrinsic(sg, hd_ctw, hd_ccr, hd_cd, hd_cl, n, nal, nkeys, 0);
    let tokens = 0;
    k = 0;
    while k < n fuel HD_MAXC {
        let d = hd_cdata[k];
        let i = 0;
        while i < hd_clen[k] fuel 16777216 {
            if load8(d + i) == 0 {
                tokens = tokens + 1;
            } else {
                tokens = tokens + 4;
            }
            i = i + 1;
        }
        k = k + 1;
    }
    let floor = 0;
    if gp(GP_TX_FLOOR_PER_TOKEN) != 0 {
        floor = gp(GP_TX) + gp(GP_TX_FLOOR_PER_TOKEN) * tokens;
    }
    let ng = 0;
    if expiring == 1 {
        ng = HD_EXP_GAS;
    } else if gas_tempo >= TEMPO_T1 && nonce == 0 {
        ng = HD_NEW_ACCT;
    } else if w_is_zero(nkw) == 0 {
        if nonce == 0 {
            ng = 2100 + 20000;
        } else {
            ng = 2100 + 2900;
        }
        if gas_tempo >= TEMPO_T2 {
            ng = ng + 200;
        }
    }
    intr = intr + ng + ka_gas;
    if gl < intr || gl < floor {
        return hd_inv(10);
    }
    // fee payer
    hd_copy(hd_fee_payer, sender, 20);
    if pp[fld(s, T_FEE_PAYER)] != 0 {
        let h = hd_xw(5);
        tx_fee_payer_hash(tx, sender, h);
        if secp256k1_recover(h, sh_recid, sh_r, sh_s, hd_fee_payer) != 0 {
            return hd_inv(11);
        }
        if gas_tempo >= TEMPO_T2 && hd_eq(hd_fee_payer, sender, 20) {
            return hd_inv(12);       // SelfSponsoredFeePayer
        }
    }
    // the transaction's journal
    tx_reset();
    sx_tx_begin();
    ev_ftop = 0;
    ev_logs = 0;
    ev_fork = FORK_OSAKA;
    let sw = hd_xw(12);
    w_from_be(sw, sender, 0, 20);
    let si = sx_slot(sw);
    ev_origin = si;
    // CREATE with a 2D or expiring nonce key from a caller whose account nonce is
    // zero creates the caller: NewAccountCost on top of intrinsic (handler.rs
    // validate_aa_tx, after the nonce gas), checked against the gas limit again.
    if w_is_zero(nkw) == 0 && load8(hd_ccr) == 1 && sx_nonce[si] == 0 {
        intr = intr + gp(GP_NEW_ACCOUNT);
        if gl < intr {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(10);
        }
    }
    w_copy(ev_price, price);
    // warm_aa_accounts + warm_beneficiary
    sx_warm_acct(si);
    if load8(hd_ccr) == 0 {
        sx_warm_acct(sx_slot(hd_ctw));
    }
    tp_warm_precompiles(FORK_OSAKA);    // the base set: Prague's before T1C, Osaka's (0x100) after
    k = 0;
    while k < nal fuel 4096 {
        let it = fld(al, k);
        let aw = hd_xw(14);
        w_from_be(aw, po[fld(it, 0)], 0, 20);
        let ai = sx_slot(aw);
        sx_warm_acct(ai);
        let ks = fld(it, 1);
        let q = 0;
        while q < pl[ks] fuel 65536 {
            let kw = hd_xw(15);
            na_span(kw, fld(ks, q));
            sx_warm_slot(sx_sfind(0, ai, kw, 1) - 1);
            q = q + 1;
        }
        k = k + 1;
    }
    // T14 validate_state (configurable_account/mod.rs:171) runs after the
    // warm set above and before the beneficiary is warm: root-key retirement
    // and the role / granted-key account access gas, part of intrinsic gas.
    if gas_tempo >= TEMPO_T14 {
        if keychain == 0 && tp_root_key_retired(si) {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(70);       // RootKeyRetired (sender)
        }
        let rg = hd_t14_roles(si, keychain, has_ka, pp[fld(s, T_FEE_PAYER)] != 0);
        if rg == TP_MAX {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(70);       // RootKeyRetired
        }
        intr = intr + rg;
        if gl < intr {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(10);
        }
    }
    sx_warm_acct(sx_slot(ev_env + 32 * ENV_COINBASE));
    hd_kc_transient(sender);
    // fee token
    let maxw = hd_xw(16);
    hd_spend(maxw, gl, maxf);
    if hd_resolve_token(tx, sender, maxw) != IF_OK {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(13);
    }
    hd_fc_ty = TX_TEMPO;
    if hd_fee_check(maxw) != IF_OK {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(31);
    }
    // apply_nonce
    if sx_clen[si] != 0 && ev_delegate(si) == 0 {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(14);           // RejectCallerWithCode (EIP-3607)
    }
    sx_touch_j(si);
    let create_nonce = sx_nonce[si];
    if w_is_zero(nkw) {
        if sx_nonce[si] != nonce {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(15);
        }
        if load8(hd_ccr) == 0 {
            sx_set_nonce(si, nonce + 1);
            sx_make_live(si);        // a fresh sender exists from now on
        }
    } else if expiring == 1 {
        if vb == 0 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(16);
        }
        let hh = hd_xw(17);
        if gas_tempo >= TEMPO_T1B {
            tx_sighash(tx, hh);
            hd_copy(hd_buf, wb, wp);
            hd_copy(hd_buf + wp, sender, 20);
            keccak256(hd_buf, wp + 20, hh);
        } else {
            // pre-T1B replay hash: the transaction hash (envelope.tx_hash)
            enc_init();
            enc_tx_2718(tx);
            keccak256(wb, wp, hh);
        }
        if hd_expiring(hh, vb, now) != 0 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(17);
        }
    } else {
        let ns = hd_xw(18);
        let kb = hd_xw(19);
        w_to_be(kb, 0, nkw);
        hd_nonce_slot(ns, sender, kb);
        let v = hd_xw(20);
        hd_sload(hd_a_nonce, ns, v);
        if hd_be64(v) != nonce || hd_iszero(v, 24) == 0 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(18);
        }
        hd_u64_32(v, nonce + 1);
        hd_sstore(hd_a_nonce, ns, v);
        // NonceIncremented(account indexed, nonceKey indexed, newNonce)
        let tp = hd_b + 256;
        hd_copy(tp, hd_ntopic, 32);
        hd_zero(tp + 32, 12);
        hd_copy(tp + 44, sender, 20);
        hd_copy(tp + 64, kb, 32);
        hd_lg_add(hd_a_nonce, 3, tp, v, 32);
    }
    if HD_KADEBUG == 1 && (keychain || has_ka) {
        // "KA <block> <now> <mode> <sender> <key> <keys slot> <row>"
        // (tests/node/keychain); mode 0 existing key, 1 same-tx
        // authorization, 2 root-signed authorization in a root tx, 3 admin
        // delegation (key: the acting admin key)
        let md = 0;
        let kk = hd_kid;
        if has_ka {
            md = 3;
            if same_tx {
                md = 1;
            } else if keychain == 0 {
                md = 2;
                kk = hd_ka_kid;
            }
        }
        let d0 = hd_xw(9);
        hd_map(d0, sender, 20, HD_KC_KEYS);
        let dk = hd_xw(8);
        hd_map2(dk, kk, 20, d0);
        let dv = hd_xw(7);
        w_to_be(dv, 0, sx_ent(hd_ent(hd_a_kc, dk)) + 40);
        put(75); put(65); put(32); put_num(load64(env + BE_NUMBER)); put(32); put_num(now); put(32);
        put_num(md); put(32); hd_phex(sender, 20); put(32); hd_phex(kk, 20); put(32);
        hd_phex(dk, 32); put(32); hd_phex(dv, 32); put(10);
    }
    // prepare_keychain, existing-key path
    if keychain && same_tx == 0 {
        let kv = hd_kc_validate(sender, now, otype, has_ka);
        if kv != 0 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(kv);
        }
    }
    // collect_fee
    let coll = hd_xw(21);
    hd_spend(coll, gl, price);
    if hd_fee_pre(coll) != 0 {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(19);
    }
    // apply_key_authorization: after fee collection, outside the batch
    // checkpoint, unmetered (T1B+: intrinsic only)
    if has_ka {
        let ar = hd_ka_apply(ka, sender, now);
        if ar == 2 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(68);       // KeychainPrecompileError
        }
        if ar != 0 {
            hd_aa_unsup = 29;
            jr_revert(0);
            sx_tx_end();
            return IF_UNAVAILABLE;
        }
        if same_tx {
            // set_transaction_key, then authorize_transfer of the fee
            hd_kc_on = 1;
            let kaw = hd_xw(13);
            w_from_be(kaw, hd_a_kc, 0, 20);
            let kai = sx_slot(kaw);
            let kk = hd_xw(12);
            let kv = hd_xw(11);
            w_set64(kk, HD_KC_TKEY);
            w_from_be(kv, hd_kid, 0, 20);
            sx_t_write(sx_sfind(1, kai, kk, 1) - 1, kv);
            if w_is_zero(coll) == 0 && hd_eq(hd_fee_payer, sender, 20) {
                if hd_kc_spend(sender, hd_fee_token, coll) != 0 {
                    jr_revert(0);
                    sx_tx_end();
                    return hd_inv(47);
                }
            }
        }
    }
    // execute_batch: one checkpoint over all calls; any failure reverts all
    let snap = jr_n;
    let remaining = gl - intr;
    let st = EV_OK;
    if keychain && gas_tempo >= TEMPO_T3 {
        hd_scopes(sender);
        if hd_sc_gas > remaining {
            st = EV_ERR;
            remaining = 0;
        } else {
            remaining = remaining - hd_sc_gas;
            if hd_sc_fail != 0 {
                st = EV_REVERT;
            }
        }
        if st != EV_OK {
            jr_revert(snap);
        }
    }
    let zero = hd_xw(22);
    w_zero(zero);
    evm_unsupported = 0;
    k = 0;
    while k < n && st == EV_OK fuel HD_MAXC {
        let d = hd_cdata[k];
        let dl = hd_clen[k];
        if load8(hd_ccr + k) == 1 {
            if sx_nonce[si] == 18446744073709551615 {
                ev_r_gas = remaining;
            } else {
                sx_set_nonce(si, sx_nonce[si] + 1);
                sx_make_live(si);
                let aw = hd_xw(23);
                ev_create_addr(aw, si, create_nonce);
                let t = sx_slot(aw);
                sx_warm_acct(t);
                st = ev_do_create(si, t, zero, d, dl, remaining, 0);
            }
        } else {
            let tw = hd_ctw + 32 * k;
            let t = sx_slot(tw);
            sx_warm_acct(t);
            let codei = t;
            let dg = ev_delegate(t);
            if dg != 0 {
                codei = dg - 1;
                sx_warm_acct(codei);
            }
            let pre = tz_is_precompile_addr(tw) || tp_is_precompile(tw);
            if sx_live[t] == 0 && pre == 0 {
                ev_r_gas = remaining;
            } else {
                sx_make_live(t);
                sx_touch_j(t);
                if pre {
                    tp_caller = si + 1;
                    st = ev_precompile(t, d, dl, remaining);
                    tp_caller = 0;
                } else if sx_clen[codei] == 0 {
                    ev_r_gas = remaining;
                } else {
                    st = ev_exec_frame(sx_code[codei], sx_clen[codei], t, si, zero, d, dl, 0, remaining, 0);
                }
            }
        }
        if evm_unsupported != 0 {
            hd_aa_unsup = 100 + evm_unsupported;
            jr_revert(0);
            sx_tx_end();
            return IF_UNAVAILABLE;
        }
        remaining = ev_r_gas;
        if st != EV_OK {
            jr_revert(snap);
            if w_is_zero(nkw) && load8(hd_ccr) == 1 {
                sx_set_nonce(si, sx_nonce[si] + 1);   // burn_create_nonce_on_failure
                sx_make_live(si);
            }
        }
        k = k + 1;
    }
    tz_status = st;
    tp_settle_credits(st == EV_OK);
    let used = gl - remaining;
    let rf = sx_refund;
    let cap = used / gp(GP_MAX_REFUND_QUOTIENT);
    if slt(rf, 0) {
        rf = cap;                    // config.rs:255 net-negative refund -> full cap
    }
    if rf > cap {
        rf = cap;
    }
    used = used - rf;
    if used < floor {
        used = floor;
    }
    let actual = hd_xw(5);
    hd_spend(actual, used, price);
    hd_fee_post(actual, coll, env);
    lg_sync();
    sx_tx_end();
    if_success = st == EV_OK;
    if_gas_used = used;
    hd_logs_build();
    return na_write_back();
}


// Invalid-transaction exits of hd_aa carry a number; HD_DEBUG = 1 prints the
// first 40 with the fee payer and token (INV k payer token).
const HD_DEBUG = 0;
var hd_dbg: u64;
var hd_inv_last: u64;
// T14 validate_root_keys + granted_key_access_gas (configurable_account/
// mod.rs:414-489), after the tx warm set and before the beneficiary's: the
// key-authorization signer, the fee payer (sponsored) and the access key
// (keychain) are each loaded and warmed, and each distinct non-caller one
// pays an account access (tempo.tl tp_root_key_gas); then the granted key,
// unless it is the caller or already charged. TP_MAX: a role's root key is
// retired (tx invalid). Configurable-account roles are unsupported here.
var hd_rk_w: u64;        // 4 words: the role accounts so far
var hd_rk_n: u64;

fn hd_rk_seen(w: u64) -> u64 {
    let j = 0;
    while j < hd_rk_n fuel 4 {
        if w_eq(w, hd_rk_w + 32 * j) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

fn hd_rk_role(a20: u64, si: u64) -> u64 {
    let w = hd_rk_w + 32 * hd_rk_n;
    w_from_be(w, a20, 0, 20);
    let g = tp_root_key_gas(sx_slot(w), si, hd_rk_seen(w));
    hd_rk_n = hd_rk_n + 1;
    return g;
}

fn hd_t14_roles(si: u64, keychain: u64, has_ka: u64, sponsored: u64) -> u64 {
    if hd_rk_w == 0 {
        hd_rk_w = arena_alloc(32 * 4);
    }
    hd_rk_n = 0;
    let g = 0;
    let r = 0;
    if has_ka {
        r = hd_rk_role(hd_ka_signer, si);
        if r == TP_MAX {
            return TP_MAX;
        }
        g = g + r;
    }
    if sponsored {
        r = hd_rk_role(hd_fee_payer, si);
        if r == TP_MAX {
            return TP_MAX;
        }
        g = g + r;
    }
    if keychain {
        r = hd_rk_role(hd_kid, si);
        if r == TP_MAX {
            return TP_MAX;
        }
        g = g + r;
    }
    if has_ka {
        let w = hd_rk_w + 32 * hd_rk_n;
        w_from_be(w, hd_ka_kid, 0, 20);
        let i = sx_slot(w);
        if i != si && hd_rk_seen(w) == 0 {
            if sx_warm_acct(i) {
                g = g + gp(GP_COLD_ACCOUNT);
            } else {
                g = g + gp(GP_WARM);
            }
        }
    }
    return g;
}

fn hd_inv(k: u64) -> u64 {
    hd_inv_last = k;
    if HD_DEBUG == 1 && hd_dbg < 40 {
        hd_dbg = hd_dbg + 1;
        put(73); put(78); put(86); put(32); put_num(k); put(32);
        hd_phex(hd_fee_payer, 20); put(32); hd_phex(hd_fee_token, 20); put(10);
    }
    return IF_INVALID;
}

fn hd_phex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { put(48 + h); } else { put(87 + h); }
        if l < 10 { put(48 + l); } else { put(87 + l); }
        i = i + 1;
    }
    return 0;
}

// ---- keychain call scopes (handler.rs:1062 prevalidate_call_scopes, T3+) --
// AccountKeychain (account_keychain/mod.rs:118): keys 0, spending_limits 1,
// key_scopes 2. key_scopes[keccak(account || key_id)] = KeyScope { is_scoped
// (+0), targets: Set (+1 values length, +2 positions), target_scopes (+3) };
// TargetScope { selectors: Set (+0, +1), selector_scopes (+2) };
// SelectorScope { recipients: Set (+0, +1) }. The walk runs under a metered
// storage provider: each SLOAD costs 2100 cold / 100 warm.
const HD_KC_SCOPES = 2;

var hd_a_kc: u64;        // 0xaaaaaaaa00.. (20 bytes)
var hd_kid: u64;         // access key id (20 bytes)
var hd_sc_gas: u64;      // gas the walk used
var hd_sc_fail: u64;     // 0 allowed, 1 CallNotAllowed (revert)

// SLOAD of keychain slot k32 into v32, metered.
fn hd_kload(k32: u64, v32: u64) -> u64 {
    let e = hd_ent(hd_a_kc, k32);
    if sx_warm_slot(e) {
        hd_sc_gas = hd_sc_gas + gp(GP_COLD_SLOAD);
    } else {
        hd_sc_gas = hd_sc_gas + gp(GP_WARM);
    }
    w_to_be(v32, 0, sx_ent(e) + 40);
    return 0;
}

// d32 = a32 + k (big-endian, k small).
fn hd_add32(d32: u64, a32: u64, k: u64) -> u64 {
    let w = hd_xw(23);
    w_from_be(w, a32, 0, 32);
    let t = hd_xw(22);
    w_set64(t, k);
    w_add(w, w, t);
    w_to_be(d32, 0, w);
    return 0;
}

// Walks the calls of the current tx for (account20, hd_kid).
fn hd_scopes(acct20: u64) -> u64 {
    hd_sc_gas = 0;
    hd_sc_fail = 0;
    let b = hd_b + 256;
    hd_copy(b, acct20, 20);
    hd_copy(b + 20, hd_kid, 20);
    let kh = hd_xw(14);
    keccak256(b, 40, kh);
    let base = hd_xw(15);
    hd_map(base, kh, 32, HD_KC_SCOPES);
    let v = hd_xw(16);
    let s1 = hd_xw(17);
    let s2 = hd_xw(18);
    let ts = hd_xw(19);
    let k = 0;
    while k < hd_ncalls fuel HD_MAXC {
        hd_kload(base, v);
        if load8(v + 31) != 0 {
            if hd_cto[k] == 0 {
                hd_sc_fail = 1;
                return 0;
            }
            let tg = hd_cto[k];
            hd_add32(s1, base, 2);
            hd_map2(s2, tg, 20, s1);
            hd_kload(s2, v);
            if hd_iszero(v, 32) {
                hd_sc_fail = 1;
                return 0;
            }
            hd_add32(s1, base, 3);
            hd_map2(ts, tg, 20, s1);
            hd_kload(ts, v);
            if hd_iszero(v, 32) == 0 {
                if hd_clen[k] < 4 {
                    hd_sc_fail = 1;
                    return 0;
                }
                let sel = hd_cdata[k];
                hd_add32(s1, ts, 1);
                hd_map2(s2, sel, 4, s1);
                hd_kload(s2, v);
                if hd_iszero(v, 32) {
                    hd_sc_fail = 1;
                    return 0;
                }
                let ss = hd_xw(20);
                hd_add32(s1, ts, 2);
                hd_map2(ss, sel, 4, s1);
                hd_kload(ss, v);
                if hd_iszero(v, 32) == 0 {
                    if hd_clen[k] < 36 || hd_iszero(sel + 4, 12) == 0 {
                        hd_sc_fail = 1;
                        return 0;
                    }
                    hd_add32(s1, ss, 1);
                    hd_map2(s2, sel + 16, 20, s1);
                    hd_kload(s2, v);
                    if hd_iszero(v, 32) {
                        hd_sc_fail = 1;
                        return 0;
                    }
                }
            }
        }
        k = k + 1;
    }
    return 0;
}


// ---- keychain spending limits on the fee (TIP20 transfer_fee_pre_tx ->
// AccountKeychain::authorize_transfer / verify_and_update_spending, and
// transfer_fee_post_tx -> refund_spending_limit from T1C) -------------------
// keys[account][key_id] = AuthorizedKey packed right-aligned: byte 0 type,
// bytes 1..8 expiry (u64), byte 9 enforce_limits, 10 is_revoked, 11 is_admin.
// spending_limits[keccak(account || key_id)][token] = { remaining (+0),
// max u128 | period u64 << 128 | period_end u64 << 192 (+1) }.
// Transient: transaction_key (slot 4), tx_origin (slot 5).
const HD_KC_KEYS = 0;
const HD_KC_LIMITS = 1;
const HD_KC_TKEY = 4;
const HD_KC_ORIGIN = 5;

var hd_kc_on: u64;       // 1: the current tx is keychain-signed (hd_kid set)
var hd_kc_topic: u64;    // AccessKeySpend topic

fn hd_kc_init() -> u64 {
    if hd_kc_topic != 0 {
        return 0;
    }
    hd_kc_topic = arena_alloc(32);
    hd_put64be(hd_kc_topic, 0xe0815e3aaadddf4d);
    hd_put64be(hd_kc_topic + 8, 0xd75bde97fc060f0c);
    hd_put64be(hd_kc_topic + 16, 0x38afe18e87a169be);
    hd_put64be(hd_kc_topic + 24, 0x86a3f5c28247f192);
    return 0;
}

// Transient keychain context the TIP-20 precompile reads (set_tx_origin in
// resolve_fee_context, set_transaction_key in prepare_keychain).
fn hd_kc_transient(origin20: u64) -> u64 {
    let aw = hd_xw(13);
    w_from_be(aw, hd_a_kc, 0, 20);
    let ai = sx_slot(aw);
    let kw = hd_xw(12);
    let vw = hd_xw(11);
    w_set64(kw, HD_KC_ORIGIN);
    w_from_be(vw, origin20, 0, 20);
    sx_t_write(sx_sfind(1, ai, kw, 1) - 1, vw);
    if hd_kc_on == 1 {
        w_set64(kw, HD_KC_TKEY);
        w_from_be(vw, hd_kid, 0, 20);
        sx_t_write(sx_sfind(1, ai, kw, 1) - 1, vw);
        // prepare_keychain's validate_keychain_authorization loads
        // keys[origin][key] through the journal: the row is warm afterwards.
        let s0 = hd_xw(12);
        hd_map(s0, origin20, 20, HD_KC_KEYS);
        let ks = hd_xw(11);
        hd_map2(ks, hd_kid, 20, s0);
        hd_sload(hd_a_kc, ks, hd_xw(10));
    }
    return 0;
}

// The limit row of (sender, hd_kid, token) into st32; returns 1 when the key
// enforces limits.
fn hd_kc_row(sender20: u64, token20: u64, st32: u64) -> u64 {
    let s0 = hd_xw(12);
    hd_map(s0, sender20, 20, HD_KC_KEYS);
    let ks = hd_xw(11);
    hd_map2(ks, hd_kid, 20, s0);
    let v = hd_xw(10);
    hd_sload(hd_a_kc, ks, v);
    if load8(v + 22) == 0 {
        return 0;
    }
    let b = hd_b + 256;
    hd_copy(b, sender20, 20);
    hd_copy(b + 20, hd_kid, 20);
    let lk = hd_xw(9);
    keccak256(b, 40, lk);
    hd_map(s0, lk, 32, HD_KC_LIMITS);
    hd_map2(st32, token20, 20, s0);
    return 1;
}

// prepare_keychain's existing-key path (handler.rs; AccountKeychain
// validate_keychain_authorization / load_active_key): keys[sender][hd_kid]
// must not be revoked, must exist (expiry != 0) and be unexpired at now;
// from T1, or with a key authorization, its type must be the tx's signature
// type; with a key authorization (T6 admin delegation) it must be an admin
// key (from T14 no stored key acts as admin). Returns 0 or the hd_inv reason.
fn hd_kc_validate(sender20: u64, now: u64, otype: u64, has_ka: u64) -> u64 {
    let s0 = hd_xw(12);
    hd_map(s0, sender20, 20, HD_KC_KEYS);
    let ks = hd_xw(11);
    hd_map2(ks, hd_kid, 20, s0);
    let v = hd_xw(10);
    hd_sload(hd_a_kc, ks, v);
    if load8(v + 21) != 0 {
        return 60;                   // KeyAlreadyRevoked
    }
    let expiry = 0;
    let i = 23;
    while i < 31 fuel 8 {
        expiry = (expiry << 8) | load8(v + i);
        i = i + 1;
    }
    if expiry == 0 {
        return 61;                   // KeyNotFound
    }
    if now >= expiry {
        return 62;                   // KeyExpired
    }
    if (has_ka || gas_tempo >= TEMPO_T1) && load8(v + 31) != otype {
        return 63;                   // SignatureTypeMismatch
    }
    if has_ka {
        let adm = load8(v + 20) != 0;
        if gas_tempo >= TEMPO_T14 {
            adm = 0;
        }
        if adm == 0 {
            return 64;               // AccessKeyCannotAuthorizeOtherKeys
        }
        if hd_ka_deleg && load8(v + 31) != hd_ka_sigty {
            return 65;               // KeyAuthorizationNotSignedByRoot
        }
    }
    return 0;
}

fn hd_is_max32(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(p + i) != 255 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Spends amount (word) of token from the key's limit; 1 = SpendingLimitExceeded.
fn hd_kc_spend(sender20: u64, token20: u64, amount: u64) -> u64 {
    hd_kc_init();
    let st = hd_xw(8);
    if hd_kc_row(sender20, token20, st) == 0 {
        return 0;
    }
    let rem = hd_xw(7);
    hd_sload(hd_a_kc, st, rem);
    if gas_tempo < TEMPO_T3 {
        // pre-T3 verify_and_update_spending: the row is only its remaining
        // word (no period) and no AccessKeySpend event is emitted
        let r0 = hd_xw(4);
        w_from_be(r0, rem, 0, 32);
        if w_gt(amount, r0) {
            return 1;
        }
        w_sub(r0, r0, amount);
        let o0 = hd_xw(3);
        w_to_be(o0, 0, r0);
        hd_sstore(hd_a_kc, st, o0);
        return 0;
    }
    let st1 = hd_xw(6);
    hd_add32(st1, st, 1);
    let pk = hd_xw(5);
    hd_sload(hd_a_kc, st1, pk);
    let periodic = hd_iszero(pk + 8, 8) == 0;
    let rw = hd_xw(4);
    w_from_be(rw, rem, 0, 32);
    if periodic {
        if gas_tempo >= TEMPO_T7 && hd_is_max32(rem) {
            w_zero(rw);
        }
        let pend = (load8(pk) << 56) | (load8(pk + 1) << 48) | (load8(pk + 2) << 40) | (load8(pk + 3) << 32) | (load8(pk + 4) << 24) | (load8(pk + 5) << 16) | (load8(pk + 6) << 8) | load8(pk + 7);
        let now = load64(hd_env + BE_TIMESTAMP);
        if now >= pend {
            // compute_next_period_end (saturating): remaining = max,
            // period_end advances by whole periods past now
            let period = (load8(pk + 8) << 56) | (load8(pk + 9) << 48) | (load8(pk + 10) << 40) | (load8(pk + 11) << 32) | (load8(pk + 12) << 24) | (load8(pk + 13) << 16) | (load8(pk + 14) << 8) | load8(pk + 15);
            let elapsed = now - pend;
            let np = elapsed / period;
            if np < TP_MAX {
                np = np + 1;
            }
            let adv = TP_MAX;
            if np <= TP_MAX / period {
                adv = period * np;
            }
            let ne = TP_MAX;
            if adv <= TP_MAX - pend {
                ne = pend + adv;
            }
            hd_put64be(pk, ne);
            hd_sstore(hd_a_kc, st1, pk);
            w_zero(rw);
            w_from_be(rw, pk, 16, 16);
        }
    }
    if w_gt(amount, rw) {
        return 1;
    }
    w_sub(rw, rw, amount);
    let out = hd_xw(3);
    w_to_be(out, 0, rw);
    let ev = hd_b + 320;
    hd_copy(ev + 32, out, 32);
    if periodic && gas_tempo >= TEMPO_T7 && w_is_zero(rw) {
        let i = 0;
        while i < 32 fuel 32 {
            store8(out + i, 255);
            i = i + 1;
        }
    }
    hd_sstore(hd_a_kc, st, out);
    // AccessKeySpend(account, publicKey, token indexed; amount, remainingLimit)
    let tp = hd_b + 384;
    hd_zero(tp, 128);
    hd_copy(tp, hd_kc_topic, 32);
    hd_copy(tp + 44, sender20, 20);
    hd_copy(tp + 76, hd_kid, 20);
    w_to_be(ev, 0, amount);
    hd_copy(hd_buf, tp, 96);
    hd_copy(hd_buf + 96, token20, 0);
    hd_zero(hd_buf + 96, 12);
    hd_copy(hd_buf + 108, token20, 20);
    hd_lg_add(hd_a_kc, 4, hd_buf, ev, 64);
    return 0;
}

fn hd_kc_refund(sender20: u64, token20: u64, amount: u64) -> u64 {
    if gas_tempo < TEMPO_T1C || w_is_zero(amount) {
        return 0;
    }
    let st = hd_xw(8);
    if hd_kc_row(sender20, token20, st) == 0 {
        return 0;
    }
    let rem = hd_xw(7);
    hd_sload(hd_a_kc, st, rem);
    if gas_tempo < TEMPO_T3 {
        // pre-T3 refund_spending_limit: remaining saturating_add amount
        let r0 = hd_xw(4);
        w_from_be(r0, rem, 0, 32);
        let c0 = hd_xw(3);
        w_add(c0, r0, amount);
        if w_lt(c0, r0) {
            store64(c0, TP_MAX); store64(c0 + 8, TP_MAX); store64(c0 + 16, TP_MAX); store64(c0 + 24, TP_MAX);
        }
        let o0 = hd_xw(1);
        w_to_be(o0, 0, c0);
        hd_sstore(hd_a_kc, st, o0);
        return 0;
    }
    let st1 = hd_xw(6);
    hd_add32(st1, st, 1);
    let pk = hd_xw(5);
    hd_sload(hd_a_kc, st1, pk);
    let periodic = hd_iszero(pk + 8, 8) == 0;
    let rw = hd_xw(4);
    w_from_be(rw, rem, 0, 32);
    if gas_tempo >= TEMPO_T7 && periodic && hd_is_max32(rem) {
        w_copy(rw, amount);
    } else {
        let c = hd_xw(3);
        w_add(c, rw, amount);
        if w_lt(c, rw) {
            store64(c, TP_MAX); store64(c + 8, TP_MAX); store64(c + 16, TP_MAX); store64(c + 24, TP_MAX);
        }
        w_copy(rw, c);
    }
    let mx = hd_xw(2);
    w_zero(mx);
    w_from_be(mx, pk, 16, 16);
    if w_is_zero(mx) == 0 && w_gt(rw, mx) {
        w_copy(rw, mx);
    }
    let out = hd_xw(1);
    w_to_be(out, 0, rw);
    hd_sstore(hd_a_kc, st, out);
    return 0;
}


// ---- pre-T8 rewards in the fee path (tip20 transfer_fee_pre_tx /
// transfer_fee_post_tx -> rewards.rs update_rewards), unmetered ------------
// user_reward_info 17 { reward_recipient +0, reward_per_token +1,
// reward_balance +2 }, global_reward_per_token 15, opted_in_supply 16.

var hd_rw: u64;          // 16 scratch words

fn hd_rww(k: u64) -> u64 {
    if hd_rw == 0 {
        hd_rw = arena_alloc(32 * 16);
    }
    return hd_rw + 32 * k;
}

// k32 = base32 + i
fn hd_rw_add(k32: u64, base32: u64, i: u64) -> u64 {
    let w = hd_rww(14);
    w_from_be(w, base32, 0, 32);
    let a = hd_rww(15);
    w_set64(a, i);
    w_add(w, w, a);
    w_to_be(k32, 0, w);
    return 0;
}

// update_rewards(holder) of token tok: the cached delegate into out20.
fn hd_rw_update(tok: u64, holder20: u64, out20: u64) -> u64 {
    let base = hd_rww(0);
    hd_map(base, holder20, 20, 17);
    let k = hd_rww(1);
    let rr = hd_rww(2);
    let rpt = hd_rww(3);
    let rb = hd_rww(4);
    hd_sload(tok, base, rr);
    hd_rw_add(k, base, 1);
    hd_sload(tok, k, rpt);
    hd_rw_add(k, base, 2);
    hd_sload(tok, k, rb);
    hd_copy(out20, rr + 12, 20);
    let g = hd_rww(5);
    hd_zero(k, 32);
    store8(k + 31, 15);
    hd_sload(tok, k, g);
    let gw = hd_rww(6);
    w_from_be(gw, g, 0, 32);
    let uw = hd_rww(7);
    w_from_be(uw, rpt, 0, 32);
    if w_lt(gw, uw) {
        return 1;
    }
    let dw = hd_rww(8);
    w_sub(dw, gw, uw);
    if w_is_zero(dw) {
        return 0;
    }
    if hd_iszero(out20, 20) == 0 {
        let bv = hd_rww(9);
        hd_balance(tok, holder20, bv);
        let bw = hd_rww(10);
        w_from_be(bw, bv, 0, 32);
        w_mul(bw, bw, dw);
        let pw = hd_rww(11);
        w_set64(pw, 1000000000000000000);
        w_div(bw, bw, pw);
        if hd_eq(out20, holder20, 20) {
            let rw = hd_rww(12);
            w_from_be(rw, rb, 0, 32);
            w_add(rw, rw, bw);
            w_to_be(rb, 0, rw);
        } else {
            let db = hd_rww(9);
            hd_map(db, out20, 20, 17);
            let dk = hd_rww(11);
            hd_rw_add(dk, db, 2);
            let d2 = hd_rww(13);
            hd_sload(tok, dk, d2);
            let rw2 = hd_rww(12);
            w_from_be(rw2, d2, 0, 32);
            w_add(rw2, rw2, bw);
            w_to_be(d2, 0, rw2);
            hd_sstore(tok, dk, d2);
        }
    }
    hd_sstore(tok, base, rr);
    hd_rw_add(k, base, 1);
    hd_sstore(tok, k, g);
    hd_rw_add(k, base, 2);
    hd_sstore(tok, k, rb);
    return 0;
}

// opted_in_supply (u128) += amount (add = 1) or -= amount.
fn hd_rw_opted(tok: u64, amount: u64, add: u64) -> u64 {
    let k = hd_rww(0);
    hd_zero(k, 32);
    store8(k + 31, 16);
    let v = hd_rww(1);
    hd_sload(tok, k, v);
    let w = hd_rww(2);
    w_zero(w);
    w_from_be(w, v, 16, 16);
    if add == 1 {
        w_add(w, w, amount);
    } else {
        if w_lt(w, amount) {
            return 1;
        }
        w_sub(w, w, amount);
    }
    w_to_be(v, 0, w);
    hd_sstore(tok, k, v);
    return 0;
}

// The fee path's rewards step for holder moving amount (add = 1: refund in).
fn hd_rw_fee(tok: u64, holder20: u64, amount: u64, add: u64) -> u64 {
    if gas_tempo >= TEMPO_T8 {
        return 0;
    }
    let d = hd_b + 448;
    hd_rw_update(tok, holder20, d);
    if hd_iszero(d, 20) == 0 {
        hd_rw_opted(tok, amount, add);
    }
    return 0;
}


// ---- 0x76 key_authorization (evm/src/handler.rs calculate_key_authorization_gas,
// validate_key_authorization, apply_key_authorization; precompiles
// account_keychain/mod.rs authorize_key_internal) ---------------------------
// Modelled: a root-signed (or same-tx authorize-and-use) authorization of a
// primitive key with optional expiry, limits (T3 periodic) and call scopes.
// Not modelled (IF_UNAVAILABLE, hd_aa_unsup 20..29): witnesses, admin keys,
// admin-signed delegation (signer != sender), T1/T1A metered authorization,
// configurable-account keys or signatures, stale scope rows.

var hd_kab: u64;         // 40 scratch 32-byte buffers
var hd_kaw: u64;         // 4 scratch words
var hd_ka_gas: u64;      // intrinsic gas of the last checked authorization
var hd_ka_kid: u64;      // its key id (20 bytes)
var hd_ka_root: u64;     // 1: signed by the sender (root), 0: by an admin key (T6)
var hd_ka_signer: u64;   // 20: the account that signed it
var hd_ka_sigty: u64;    // its signature type (0 secp256k1, 1 P256, 2 WebAuthn)
var hd_ka_deleg: u64;    // 1: admin-signed authorization used by its signer's tx (T6)
var hd_ka_topic: u64;    // KeyAuthorized(address,address,uint8,uint64)

fn hd_ka_init() -> u64 {
    if hd_kab != 0 {
        return 0;
    }
    hd_kab = arena_alloc(32 * 40);
    hd_kaw = arena_alloc(32 * 4);
    hd_ka_kid = arena_alloc(32);
    hd_ka_signer = arena_alloc(32);
    hd_ka_topic = arena_alloc(32);
    hd_put64be(hd_ka_topic, 0x7c46af0758d3eca5);
    hd_put64be(hd_ka_topic + 8, 0xe8195833bff1e515);
    hd_put64be(hd_ka_topic + 16, 0x3f6249fc0f2968a8);
    hd_put64be(hd_ka_topic + 24, 0x78fd28544315a03c);
    return 0;
}

fn hd_kb(k: u64) -> u64 {
    return hd_kab + 32 * k;
}

// d32 = a32 + k (256-bit, big-endian).
fn hd_ka_add(d32: u64, a32: u64, k: u64) -> u64 {
    let w = hd_kaw;
    let t = hd_kaw + 32;
    w_from_be(w, a32, 0, 32);
    w_set64(t, k);
    w_add(w, w, t);
    w_to_be(d32, 0, w);
    return 0;
}

// Storage word holding an address (right-aligned) or a u64.
fn hd_ka_store_addr(slot32: u64, a20: u64) -> u64 {
    let v = hd_kb(39);
    hd_zero(v, 12);
    hd_copy(v + 12, a20, 20);
    hd_sstore(hd_a_kc, slot32, v);
    return 0;
}

fn hd_ka_store_u64(slot32: u64, x: u64) -> u64 {
    let v = hd_kb(39);
    hd_u64_32(v, x);
    hd_sstore(hd_a_kc, slot32, v);
    return 0;
}

// 1 when trailing-option field j of struct slot x is present (omitted
// trailing fields leave the pool slot stale: j >= pl[x]).
fn hd_ka_has(x: u64, j: u64) -> u64 {
    if j >= pl[x] {
        return 0;
    }
    return pp[fld(x, j)] != 0;
}

// The child of trailing-option field j of x, or 0 when absent.
fn hd_ka_optf(x: u64, j: u64) -> u64 {
    if hd_ka_has(x, j) == 0 {
        return 0;
    }
    return pv[fld(x, j)];
}

// Storage-creating scope rows (call_scope_storage_slots) and the T4 surcharge
// (call_scope_extra_gas) of the allowed_calls list c (0 = none).
var hd_ka_extra: u64;
fn hd_ka_scope_slots(c: u64) -> u64 {
    hd_ka_extra = 5000;
    if c == 0 {
        return 0;
    }
    let n = pl[c];
    if n == 0 {
        return 1;
    }
    let sets = 0;
    let sels = 0;
    let cons = 0;
    let recips = 0;
    let j = 0;
    while j < n fuel 65536 {
        let rules = fld(fld(c, j), 1);
        let nr = pl[rules];
        if nr != 0 {
            sets = sets + 1;
        }
        sels = sels + nr;
        let k = 0;
        while k < nr fuel 65536 {
            let nrec = pl[fld(fld(rules, k), 1)];
            if nrec != 0 {
                cons = cons + 1;
                recips = recips + nrec;
            }
            k = k + 1;
        }
        j = j + 1;
    }
    hd_ka_extra = 5000 + 7000 * n + 7000 * sels + 5000 * recips;
    if gas_tempo >= TEMPO_T4 {
        return 1 + n * 2 + 1 + sels * 2 + sets + cons + recips * 2;
    }
    return 1 + n * 3 + sels * 3 + cons + recips * 2;
}

// Validates the key authorization ka (S_SKA slot) of a tx from sender with
// chain id chain and sets hd_ka_gas / hd_ka_kid. IF_OK, else IF_UNAVAILABLE
// (hd_aa_unsup set) or IF_INVALID.
fn hd_ka_check(ka: u64, sender: u64, chain: u64) -> u64 {
    hd_ka_init();
    let a = fld(ka, 0);
    let cid = pv[fld(a, 0)];
    if cid != chain && (cid != 0 || gas_tempo >= TEMPO_T1C) {
        return hd_inv(40);
    }
    if pv[fld(a, 1)] > 2 {
        if pv[fld(a, 1)] == 3 && gas_tempo < TEMPO_T14 {
            return hd_inv(50);       // ensure_signature_type_active: InvalidSignatureType
        }
        hd_aa_unsup = 20;            // ConfigurableAccount key type (T14)
        return IF_UNAVAILABLE;
    }
    hd_copy(hd_ka_kid, po[fld(a, 2)], 20);
    if hd_iszero(hd_ka_kid, 20) {
        return hd_inv(41);           // ZeroPublicKey
    }
    let wit = hd_ka_has(a, 6);
    if wit && gas_tempo < TEMPO_T5 {
        return hd_inv(48);
    }
    let adm = hd_ka_has(a, 7);
    if adm {
        if gas_tempo < TEMPO_T6 || hd_ka_has(a, 3) || hd_ka_has(a, 4) || hd_ka_has(a, 5) || hd_eq(hd_ka_kid, sender, 20) {
            return hd_inv(49);
        }
        if gas_tempo >= TEMPO_T14 {
            return hd_inv(51);       // TIP-1137 authorize_admin_key: InvalidKeyId
        }
    }
    let acct = fld(a, 8);
    let has_acct = hd_ka_has(a, 8);
    if has_acct {
        if gas_tempo < TEMPO_T6 {
            return hd_inv(52);       // T6 key authorization fields before T6
        }
        if hd_eq(po[pv[acct]], sender, 20) == 0 {
            return hd_inv(53);       // key authorization account mismatch
        }
    }
    // signer
    let h = hd_kb(0);
    enc_init();
    enc_field(a);
    keccak256(wb, wp, h);
    let sf = fld(ka, 1);
    if sig_parse(po[sf], pl[sf], SIGM_ACCOUNT) != 0 {
        return hd_inv(42);
    }
    if sg_prim == SG_CONFIG {
        hd_aa_unsup = 25;            // configurable-account approval
        return IF_UNAVAILABLE;
    }
    hd_ka_sigty = sg_prim;
    let sg = 3000;
    if sg_prim == SG_P256 {
        sg = 8000;
    } else if sg_prim == SG_WEBAUTHN {
        sg = 8000;
        let i = 0;
        while i < sg_wa_len fuel 4096 {
            if load8(sg_wa + i) == 0 {
                sg = sg + 4;
            } else {
                sg = sg + 16;
            }
            i = i + 1;
        }
    }
    let who = hd_kb(1);
    let e = approval_recover(h, who);
    if e == 1 {
        hd_aa_unsup = 26;            // crypto hook unavailable
        return IF_UNAVAILABLE;
    }
    if e != 0 {
        return hd_inv(43);
    }
    hd_copy(hd_ka_signer, who, 20);
    hd_ka_root = hd_eq(who, sender, 20);
    if hd_ka_root == 0 {
        if gas_tempo < TEMPO_T6 {
            return hd_inv(44);       // KeyAuthorizationNotSignedByRoot
        }
        if has_acct == 0 {
            return hd_inv(54);       // admin-signed key authorization account mismatch
        }
        // the tx must be signed by this admin key: hd_aa, hd_kc_validate
    }
    // limits, periodic limits and call scopes before T3
    let lim = hd_ka_optf(a, 4);
    let nlim = 0;
    if lim != 0 {
        nlim = pl[lim];
        let j = 0;
        while j < nlim fuel 65536 {
            if hd_ka_has(fld(lim, j), 2) && gas_tempo < TEMPO_T3 {
                return hd_inv(45);
            }
            j = j + 1;
        }
    }
    let calls = hd_ka_optf(a, 5);
    if calls != 0 && gas_tempo < TEMPO_T3 {
        return hd_inv(46);
    }
    if gas_tempo >= TEMPO_T1B {
        let sload = gp(GP_COLD_SLOAD);
        let slots = nlim;
        if gas_tempo >= TEMPO_T3 {
            slots = nlim * 2;
        }
        let ns = 1 + slots;
        let sc = hd_ka_scope_slots(calls);
        if gas_tempo >= TEMPO_T3 {
            ns = ns + sc;
        }
        let ss = gp(GP_SSTORE_SET) - gp(GP_WARM);   // SstoreSetWithoutLoadCost
        if gas_tempo >= TEMPO_T7 {
            ss = ss + 245000;        // STORAGE_CREDIT_VALUE
        }
        let g = sg + sload + ss * ns + 2000;
        if wit {
            g = g + sload + 1500;    // KEY_AUTH_EXTRA_EVENT_BUFFER
        }
        if adm && gas_tempo >= TEMPO_T6 {
            g = g + 1500;
        }
        if gas_tempo >= TEMPO_T4 {
            g = g + hd_ka_extra;
        }
        hd_ka_gas = g;
    } else {
        hd_ka_gas = 27000 + sg + 22000 * nlim;
        if gas_tempo >= TEMPO_T1 {
            // T1/T1A (apply_key_authorization metered): authorize_key runs
            // with every gas parameter zero but SstoreSetWithoutLoadCost and
            // WarmStorageReadCost, its gas added to the intrinsic gas: TLOAD
            // transaction_key, SLOAD of the key row, the pre-T4 group load,
            // one SSTORE set per new row (the key, each nonzero limit) and
            // KeyAuthorized's LOG base (375).
            let ss = gp(GP_SSTORE_SET) - gp(GP_WARM);
            let rows = 1;
            let j2 = 0;
            while j2 < nlim fuel 65536 {
                let af = fld(fld(lim, j2), 1);
                let k2 = 0;
                let nz = 0;
                while k2 < pl[af] fuel 64 {
                    if load8(po[af] + k2) != 0 {
                        nz = 1;
                    }
                    k2 = k2 + 1;
                }
                rows = rows + nz;
                j2 = j2 + 1;
            }
            hd_ka_gas = hd_ka_gas + 3 * gp(GP_WARM) + 375 + ss * rows;
        }
    }
    return IF_OK;
}

// One Set insertion into a fresh set at base32 (length slot; positions at
// base32 + 1, values at keccak(base32) + i): element el (klen bytes) at index
// i. Element bytes ebytes <= 16 pack lowest-order first.
fn hd_ka_set_put(base32: u64, el: u64, klen: u64, i: u64) -> u64 {
    let p1 = hd_kb(30);
    hd_ka_add(p1, base32, 1);
    let ps = hd_kb(31);
    hd_map2(ps, el, klen, p1);
    hd_ka_store_u64(ps, i + 1);
    let d = hd_kb(32);
    keccak256(base32, 32, d);
    if klen <= 16 {
        let per = 32 / klen;
        let ds = hd_kb(33);
        hd_ka_add(ds, d, i / per);
        let v = hd_kb(34);
        hd_sload(hd_a_kc, ds, v);
        let off = (i % per) * klen;
        hd_copy(v + 32 - off - klen, el, klen);
        hd_sstore(hd_a_kc, ds, v);
    } else {
        let ds2 = hd_kb(33);
        hd_ka_add(ds2, d, i);
        hd_ka_store_addr(ds2, el);
    }
    hd_ka_store_u64(base32, i + 1);
    return 0;
}

// authorize_key for sender at time now (validated by hd_ka_check): the key
// row, its limits and call-scope tree, and KeyAuthorized. 0, or 1 when the
// state is not what a fresh key needs (unavailable).
fn hd_ka_apply(ka: u64, sender: u64, now: u64) -> u64 {
    hd_ka_init();
    let a = fld(ka, 0);
    let kid = hd_ka_kid;
    let s0 = hd_kb(2);
    hd_map(s0, sender, 20, HD_KC_KEYS);
    let ks = hd_kb(3);
    hd_map2(ks, kid, 20, s0);
    let ef = hd_ka_optf(a, 3);
    let expiry = TP_MAX;
    if ef != 0 {
        expiry = pv[ef];
    }
    if gas_tempo >= TEMPO_T0 && expiry <= now {
        return 2;                    // ExpiryInPast
    }
    let old = hd_kb(4);
    hd_sload(hd_a_kc, ks, old);
    if hd_iszero(old + 23, 8) == 0 || load8(old + 21) != 0 {
        return 2;                    // KeyAlreadyExists / KeyAlreadyRevoked
    }
    let lim = hd_ka_optf(a, 4);
    if lim != 0 && gas_tempo >= TEMPO_T3 {
        // seen_tokens: a token twice is InvalidSpendingLimit
        let j0 = 0;
        while j0 < pl[lim] fuel 65536 {
            let j1 = j0 + 1;
            while j1 < pl[lim] fuel 65536 {
                if hd_eq(po[fld(fld(lim, j0), 0)], po[fld(fld(lim, j1), 0)], 20) {
                    return 2;
                }
                j1 = j1 + 1;
            }
            j0 = j0 + 1;
        }
    }
    let wf0 = hd_ka_optf(a, 6);
    if wf0 != 0 {
        let w0 = hd_kb(26);
        hd_map(w0, sender, 20, 3);
        let w1 = hd_kb(27);
        hd_map2(w1, po[wf0], 32, w0);
        let wv = hd_kb(28);
        hd_sload(hd_a_kc, w1, wv);
        if hd_iszero(wv, 32) == 0 {
            return 2;                // KeyAuthorizationWitnessAlreadyBurned
        }
    }
    let row = hd_kb(5);
    hd_zero(row, 32);
    store8(row + 31, pv[fld(a, 1)]);
    hd_put64be(row + 23, expiry);
    store8(row + 22, hd_ka_has(a, 4));
    let adm = hd_ka_has(a, 7);
    store8(row + 20, adm);
    hd_sstore(hd_a_kc, ks, row);
    // spending_limits[keccak(account || key)][token]
    let b = hd_kb(6);
    hd_copy(b, sender, 20);
    hd_copy(b + 20, kid, 20);
    let lk = hd_kb(7);
    keccak256(b, 40, lk);
    if lim != 0 {
        let l0 = hd_kb(8);
        hd_map(l0, lk, 32, HD_KC_LIMITS);
        let j = 0;
        while j < pl[lim] fuel 65536 {
            let it = fld(lim, j);
            let st = hd_kb(9);
            hd_map2(st, po[fld(it, 0)], 20, l0);
            let am = hd_kb(10);
            hd_zero(am, 32);
            let af = fld(it, 1);
            hd_copy(am + 32 - pl[af], po[af], pl[af]);
            hd_sstore(hd_a_kc, st, am);
            if gas_tempo >= TEMPO_T3 {
                if hd_iszero(am, 16) == 0 {
                    return 2;        // InvalidSpendingLimit (> u128)
                }
                let pf = hd_ka_optf(it, 2);
                let period = 0;
                if pf != 0 {
                    period = pv[pf];
                }
                let pend = 0;
                if period != 0 {
                    pend = TP_MAX;
                    if now <= TP_MAX - period {
                        pend = now + period;
                    }
                }
                let pk = hd_kb(11);
                hd_copy(pk, am, 32);
                hd_put64be(pk, pend);
                hd_put64be(pk + 8, period);
                let st1 = hd_kb(12);
                hd_ka_add(st1, st, 1);
                hd_sstore(hd_a_kc, st1, pk);
            }
            j = j + 1;
        }
    }
    if gas_tempo >= TEMPO_T3 && adm == 0 {
        // replace_allowed_calls: key_scopes[lk] = { is_scoped, targets (Set,
        // 2 slots), target_scopes }
        let base = hd_kb(13);
        hd_map(base, lk, 32, 2);
        let tl = hd_kb(14);
        hd_ka_add(tl, base, 1);
        let tv = hd_kb(15);
        hd_sload(hd_a_kc, tl, tv);
        if hd_iszero(tv, 32) == 0 {
            return 1;                // stale scope rows
        }
        let calls = hd_ka_optf(a, 5);
        if calls == 0 {
            hd_ka_store_u64(base, 0);
        } else {
            hd_ka_store_u64(base, 1);
            let tsb = hd_kb(16);
            hd_ka_add(tsb, base, 3);
            let j2 = 0;
            while j2 < pl[calls] fuel 65536 {
                let sc = fld(calls, j2);
                let tgt = po[fld(sc, 0)];
                hd_ka_set_put(tl, tgt, 20, j2);
                // target_scopes[target] = { selectors (Set), selector_scopes }
                let t = hd_kb(17);
                hd_map2(t, tgt, 20, tsb);
                hd_sload(hd_a_kc, t, hd_kb(18));
                if hd_iszero(hd_kb(18), 32) == 0 {
                    return 1;
                }
                let rules = fld(sc, 1);
                let ssb = hd_kb(19);
                hd_ka_add(ssb, t, 2);
                let k = 0;
                while k < pl[rules] fuel 65536 {
                    let ru = fld(rules, k);
                    let sel = po[fld(ru, 0)];
                    hd_ka_set_put(t, sel, 4, k);
                    let rl = fld(ru, 1);
                    if pl[rl] != 0 {
                        let sv = hd_kb(20);
                        hd_map2(sv, sel, 4, ssb);
                        let m = 0;
                        while m < pl[rl] fuel 65536 {
                            hd_ka_set_put(sv, po[fld(rl, m)], 20, m);
                            m = m + 1;
                        }
                    } else if gas_tempo < TEMPO_T4 {
                        // pre-T4 upsert_target_scope deletes the empty recipients
                        // set, warming its length slot for the same-tx scope walk
                        let sv0 = hd_kb(20);
                        hd_map2(sv0, sel, 4, ssb);
                        hd_sload(hd_a_kc, sv0, hd_kb(21));
                    }
                    k = k + 1;
                }
                j2 = j2 + 1;
            }
        }
    }
    let wf = hd_ka_optf(a, 6);
    if wf != 0 {
        // KeyAuthorizationWitness(account indexed, witness indexed)
        let tw = hd_kb(21);
        hd_put64be(tw, 0x1f09d8956d18ea18);
        hd_put64be(tw + 8, 0x5372a3f7f40aca24);
        hd_put64be(tw + 16, 0xbb45f303920c37c5);
        hd_put64be(tw + 24, 0xf0605f4871da41f6);
        hd_zero(tw + 32, 12);
        hd_copy(tw + 44, sender, 20);
        hd_copy(tw + 64, po[wf], 32);
        hd_lg_add(hd_a_kc, 3, tw, tw, 0);
    }
    // KeyAuthorized(account indexed, publicKey indexed, signatureType, expiry)
    let tp = hd_kb(21);
    hd_copy(tp, hd_ka_topic, 32);
    hd_zero(tp + 32, 64);
    hd_copy(tp + 44, sender, 20);
    hd_copy(tp + 76, kid, 20);
    let d = hd_kb(25);
    hd_u64_32(d, pv[fld(a, 1)]);
    hd_u64_32(d + 32, expiry);
    hd_lg_add(hd_a_kc, 3, tp, d, 64);
    if adm {
        // AdminKeyAuthorized(account indexed, publicKey indexed)
        hd_put64be(tp, 0x493bc0240c1da6c7);
        hd_put64be(tp + 8, 0x92754dc5247d39ed);
        hd_put64be(tp + 16, 0x76c71c99a43e1677);
        hd_put64be(tp + 24, 0x7538687f8d05e88e);
        hd_lg_add(hd_a_kc, 3, tp, d, 0);
    }
    return 0;
}

