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
@range(140737488355328) var hd_w: u64;          // scratch words hd_w + 32k, k < 24
var hd_b: u64;          // 512 scratch bytes
var hd_out: u64;        // receipt log list
var hd_out_len: u64;
var hd_a_fm: u64;       // 20-byte constants
var hd_a_path: u64;
var hd_a_ousd: u64;
var hd_a_dex: u64;
var hd_topic: u64;      // Transfer(address,address,uint256) topic, 32 bytes
var hd_fee_token: Addr20;  // 20 bytes: resolved fee token of the current tx
var hd_fee_payer: Addr20;  // 20 bytes
var hd_fee_amt: u64;    // 32 bytes big-endian: actual spending
var hd_fee_log: u64;    // 1: append the fee Transfer log
var hd_val_tok: Addr20;    // 20 bytes: validator token of the beneficiary
var hd_k: u64;          // 32-byte key scratch
var hd_v: u64;          // 32-byte value scratch
var hd_v2: u64;
var hd_nunsup: u64;     // fee routes not modelled in state (cross-token swap)
var hd_chctx: u64;      // 32: channel open context hash of the current tx
var hd_ctx_tx: u64;     // its tx slot and sender, hashed on first use
var hd_ctx_snd: u64;
var hd_ctx_ok: u64;
@capacity(HD_FR_MAX, drop) var hd_fr_n: u64;       // resolve_fee_context reads of the current tx (hd_fsload)
var hd_fr_a: u64;       // their accounts, 20 bytes each (HD_FR_MAX)
var hd_fr_k: u64;       // their slots, 32 bytes each
var hd_uk: u64;         // 96 scratch bytes of hd_usd

@once fn hd_init() -> u64 {
    if hd_inited == 1 {
        return 0;
    }
    hd_inited = 1;
    hd_w = nd_alloc(32 * 24);
    hd_b = nd_alloc(512);
    hd_mc = nd_mmap(2 * HD_MC_N * 128);
    hd_out = nd_mmap(HD_OUTCAP);
    hd_a_fm = nd_alloc(32);
    hd_a_path = nd_alloc(32);
    hd_a_ousd = nd_alloc(32);
    hd_a_dex = nd_alloc(32);
    hd_topic = nd_alloc(32);
    hd_fee_token = nd_alloc(32);
    hd_fee_payer = nd_alloc(32);
    hd_fee_amt = nd_alloc(32);
    hd_val_tok = nd_alloc(32);
    hd_k = nd_alloc(32);
    hd_v = nd_alloc(32);
    hd_v2 = nd_alloc(32);
    hd_chctx = nd_alloc(32);
    hd_fr_a = nd_alloc(20 * HD_FR_MAX);
    hd_fr_k = nd_alloc(32 * HD_FR_MAX);
    hd_uk = nd_alloc(96);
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

@trusted("scratch word k of hd_w, arena_alloc(32 * 24) at init") @span(return, 32) @pre(k < 24) fn hd_tw(k: u64) -> u64 {
    return hd_w + 32 * k;
}

@total @span(a, n) @pre(n <= 1048576) fn hd_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        store8(a + i, 0);
        i = i + 1;
    }
    return 0;
}

@total @span(d, n, s, n) @pre(n <= 16777216) fn hd_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

@trusted("raw byte loop: callers pass two n-byte buffers") fn hd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(a, n) @pre(n <= 1048576) fn hd_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(p, 8) fn hd_put64be(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

@total @span(p, 4) fn hd_get32be(p: u64) -> u64 {
    return (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3);
}

// ---- storage through state.tl ---------------------------------------------

// The account index sx_slot gives a20, through HD_AC_N direct-mapped
// entries of 8 words: a20's three raw loads, its word's three low limbs,
// the index and 1 once filled. A hit stands only while state.tl's account
// i still holds that word (sx_reset empties the table; an address is in
// it once), and then does what sx_slot's lookup does on finding it.
const HD_AC_N = 64;
var hd_ac: [u64; 512];

fn hd_acct(a20: u64) -> u64 {
    let r0 = load64(a20);
    let r1 = load64(a20 + 8);
    let r2 = load64(a20 + 12);
    let c = 8 * (wmul(r0 ^ wmul(r1, 0x9E3779B97F4A7C15) ^ r2, 0xC2B2AE3D27D4EB4F) >> 58);
    if c + 7 < 512 && hd_ac[c + 7] == 1 && hd_ac[c] == r0 && hd_ac[c + 1] == r1 && hd_ac[c + 2] == r2 {
        let i = hd_ac[c + 6];
        if i < acct_count() && i < SX_MAXA {
            let p = acct_addr(i);
            if load64(p) == hd_ac[c + 3] && load64(p + 8) == hd_ac[c + 4] && load64(p + 16) == hd_ac[c + 5] && load64(p + 24) == 0 {
                tp_hit_acct(i);
                return i;
            }
        }
    }
    let aw = hd_tw(20);
    w_from_be(aw, a20, 0, 20);
    let ai = sx_slot(aw);
    if c + 7 < 512 {
        hd_ac[c] = r0;
        hd_ac[c + 1] = r1;
        hd_ac[c + 2] = r2;
        hd_ac[c + 3] = load64(aw);
        hd_ac[c + 4] = load64(aw + 8);
        hd_ac[c + 5] = load64(aw + 16);
        hd_ac[c + 6] = ai;
        hd_ac[c + 7] = 1;
    }
    return ai;
}

// state.tl entry of slot k32 (32 bytes) of account a20, loaded on first sight.
fn hd_ent(a20: u64, k32: u64) -> u64 {
    let ai = hd_acct(a20);
    let kw = hd_tw(21);
    w_from_be(kw, k32, 0, 32);
    let e = sx_sfind(0, ai, kw, 1);
    if e == 0 {
        rt_fatal(95); return 0;
    }
    if e > SX_MAXS {
        rt_fatal(95); return 0;
    }
    return e - 1;
}

fn hd_sload(a20: u64, k32: u64, out32: u64) -> u64 {
    let e = hd_ent(a20, k32);
    hd_warm(a20, e);
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}

// Storage reads and writes through the EVM storage provider warm the slot
// and its account (storage/evm.rs sload_journal: account.warm()). e is
// hd_ent's entry for a20, which holds a20's account index (field 0).
@total fn hd_warm(a20: u64, e: u64) -> u64 {
    if e >= SX_MAXS {
        rt_fatal(95); return 0;
    }
    let ai = sx_ef(e, 0);
    if ai >= SX_MAXA {
        rt_fatal(96); return 0;
    }
    sx_warm_acct(ai);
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

// The mapping-slot digests by preimage: HD_MC_N direct-mapped entries for
// hd_map, then HD_MC_N for hd_map2, 128 bytes each: the padded key's four
// words, the slot (hd_map; three zero words after it) or base32's four
// words (hd_map2), the digest, and 1 once filled. A hit compares all of it,
// so the result is always the hash's; keys of 20 or 32 bytes only. 2^18
// entries a half (32 MB each, mmap'd: untouched pages cost nothing): a
// block's senders, recipients and their nonce keys come back blocks later,
// past what 4,096 entries kept.
const HD_MC_N = 262144;
const HD_MC_SH = 46;     // 64 - log2(HD_MC_N)
var hd_mc: u64;
var hd_mc_hit: u64;     // lookups that found their digest (stats)
var hd_mc_miss: u64;

@trusted("hd_b, nd_alloc(512) at init") @span(return, 512) fn hd_bp() -> u64 {
    return hd_b;
}

@trusted("hd_mc, nd_mmap(2 * HD_MC_N * 128) at init") @span(return, 67108864) fn hd_mcp() -> u64 {
    return hd_mc;
}

// b[0..32] = pad32(key[0..klen]) for klen 20 or 32 (returns 1), else 0.
@total @span(b, 32, key, klen) fn hd_mkey(b: u64, key: u64, klen: u64) -> u64 {
    if klen == 20 {
        store64(b, 0);
        store64(b + 8, load64(key) << 32);
        store64(b + 16, load64(key + 4));
        store64(b + 24, load64(key + 12));
        return 1;
    }
    if klen == 32 {
        store64(b, load64(key));
        store64(b + 8, load64(key + 8));
        store64(b + 16, load64(key + 16));
        store64(b + 24, load64(key + 24));
        return 1;
    }
    return 0;
}

// out32 = keccak256(b[0..32] || second half) through the cache half at c:
// s0..s3 are the entry's second four words, and the second half is
// pad32(s0) when m is 1 (hd_map), else s0..s3 as they are; it is written to
// b[32..64] only on a miss.
@total @span(out32, 32, b, 64, c, 33554408) fn hd_mc_get(out32: u64, b: u64, c: u64, m: u64, s0: u64, s1: u64, s2: u64, s3: u64) -> u64 {
    let w0 = load64(b);
    let w1 = load64(b + 8);
    let w2 = load64(b + 16);
    let w3 = load64(b + 24);
    let x = wmul(w0 ^ w1 ^ wmul(w2, 31) ^ w3, 0x9e3779b97f4a7c15);
    x = wmul(x ^ s0 ^ wmul(s1 ^ s2 ^ s3, 0xff51afd7ed558ccd), 0x9e3779b97f4a7c15);
    let e = c + 128 * (x >> HD_MC_SH);
    if load64(e + 96) == 1 && load64(e) == w0 && load64(e + 8) == w1
        && load64(e + 16) == w2 && load64(e + 24) == w3 && load64(e + 32) == s0
        && load64(e + 40) == s1 && load64(e + 48) == s2 && load64(e + 56) == s3 {
        store64(out32, load64(e + 64));
        store64(out32 + 8, load64(e + 72));
        store64(out32 + 16, load64(e + 80));
        store64(out32 + 24, load64(e + 88));
        hd_mc_hit = wadd(hd_mc_hit, 1);
        return 0;
    }
    if m == 1 {
        store64(b + 32, 0);
        store64(b + 40, 0);
        store64(b + 48, 0);
        hd_put64be(b + 56, s0);
    } else {
        store64(b + 32, s0);
        store64(b + 40, s1);
        store64(b + 48, s2);
        store64(b + 56, s3);
    }
    keccak256(b, 64, out32);
    store64(e, w0);
    store64(e + 8, w1);
    store64(e + 16, w2);
    store64(e + 24, w3);
    store64(e + 32, s0);
    store64(e + 40, s1);
    store64(e + 48, s2);
    store64(e + 56, s3);
    store64(e + 64, load64(out32));
    store64(e + 72, load64(out32 + 8));
    store64(e + 80, load64(out32 + 16));
    store64(e + 88, load64(out32 + 24));
    store64(e + 96, 1);
    hd_mc_miss = wadd(hd_mc_miss, 1);
    return 0;
}

// out32 = keccak256(pad32(key[0..klen]) || pad32(slot)): Solidity mapping slot.
@span(out32, 32, key, klen) @pre(klen <= 32) @total fn hd_map(out32: u64, key: u64, klen: u64, slot: u64) -> u64 {
    let b = hd_bp();
    if hd_mkey(b, key, klen) == 1 {
        return hd_mc_get(out32, b, hd_mcp(), 1, slot, 0, 0, 0);
    }
    hd_zero(b, 64);
    hd_copy(b + 32 - klen, key, klen);
    hd_put64be(b + 56, slot);
    keccak256(b, 64, out32);
    return 0;
}

// out32 = keccak256(pad32(key[0..klen]) || base32): nested mapping slot.
@span(out32, 32, key, klen, base32, 32) @pre(klen <= 32) @total fn hd_map2(out32: u64, key: u64, klen: u64, base32: u64) -> u64 {
    let b = hd_bp();
    if hd_mkey(b, key, klen) == 1 {
        let s0 = load64(base32);
        let s1 = load64(base32 + 8);
        let s2 = load64(base32 + 16);
        let s3 = load64(base32 + 24);
        return hd_mc_get(out32, b, hd_mcp() + 128 * HD_MC_N, 2, s0, s1, s2, s3);
    }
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

@total @span(a20, 12) fn hd_is_tip20(a20: u64) -> u64 {
    return load8(a20) == 0x20 && load8(a20 + 1) == 0xc0 && hd_iszero(a20 + 2, 10);
}

// is_valid_fee_token (evm/src/common.rs:222): TIP-20 prefix and currency
// "USD" (hd_usd as is_tip20_usd): 1 yes, 0 no, 2 Fatal (the tx is invalid).
fn hd_valid_fee_token(a20: u64) -> u64 {
    if hd_is_tip20(a20) == 0 {
        return 0;
    }
    return hd_usd(a20, 0);
}

// ---- resolve_fee_context's reads -------------------------------------------
// resolve_fee_token and resolve_fee_context (fee_manager.rs, handler/config.rs)
// read through the transaction's journal: every slot they read, and its
// account, stays warm for the transaction (common.rs TempoStateAccess for
// Evm: account.warm(), slot.warm()), whether or not the token it looked at
// pays. hd_fsload reads warm and logs the read; a non-0x76 tx resolves
// before sx_tx_begin, so tempo_tx_pre replays the log in the journal. At
// most 8 reads: user token, a call's token currency (and its long-form
// data), pathUSD and OUSD balances (T13), the fee token's currency (and
// data) and balance.
const HD_FR_MAX = 16;

fn hd_fsload(a20: u64, k32: u64, out32: u64) -> u64 {
    hd_sload(a20, k32, out32);
    if hd_fr_n < HD_FR_MAX {
        hd_copy(hd_fr_a + 20 * hd_fr_n, a20, 20);
        hd_copy(hd_fr_k + 32 * hd_fr_n, k32, 32);
        hd_fr_n = hd_fr_n + 1;
    }
    return 0;
}

// The values are not used: a delta window (exec/tempo.tl px_dval) that
// names no slot.
fn hd_fr_replay() -> u64 {
    let pf = px_fee;
    px_fee = 2;
    let i = 0;
    while i < hd_fr_n fuel HD_FR_MAX {
        hd_sload(hd_fr_a + 20 * i, hd_fr_k + 32 * i, hd_uk);
        i = i + 1;
    }
    px_fee = pf;
    return 0;
}

// 1 when the n bytes at p are UTF-8 (String::from_utf8, which the stored
// string's read() uses).
fn hd_utf8_ok(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        let c = load8(p + i);
        let m = 0;
        let lo = 0x80;
        let hi = 0xbf;
        if c < 0x80 {
            m = 0;
        } else if c >= 0xc2 && c <= 0xdf {
            m = 1;
        } else if c >= 0xe0 && c <= 0xef {
            m = 2;
            if c == 0xe0 { lo = 0xa0; }
            if c == 0xed { hi = 0x9f; }
        } else if c >= 0xf0 && c <= 0xf4 {
            m = 3;
            if c == 0xf0 { lo = 0x90; }
            if c == 0xf4 { hi = 0x8f; }
        } else {
            return 0;
        }
        if i + m >= n && m != 0 {
            return 0;
        }
        let j = 1;
        while j <= m fuel 4 {
            let d = load8(p + i + j);
            if j == 1 {
                if d < lo || d > hi { return 0; }
            } else if d < 0x80 || d > 0xbf {
                return 0;
            }
            j = j + 1;
        }
        i = i + 1 + m;
    }
    return 1;
}

// The TIP-20 currency of a20 is "USD", read warm through hd_fsload
// (common.rs is_tip20_usd, ens = 0: len() == 3 && read() == "USD";
// ensure_tip20_usd, ens = 1: read() when len() <= 31): 1 yes, 0 no, 2 Fatal.
// The stored string (storage/types/bytes_like.rs): an even slot is the short
// form, its bytes then 2 * len in the last byte, bytes past len ignored, and
// len > 31 Fatal; an odd slot is the long form, 2 * len + 1, its bytes from
// keccak(slot). read() is Fatal on bytes that are not UTF-8.
fn hd_usd(a20: u64, ens: u64) -> u64 {
    let k = hd_uk;
    hd_zero(k, 32);
    store8(k + 31, HD_T20_CURRENCY);
    let v = hd_uk + 32;
    hd_fsload(a20, k, v);
    let b = load8(v + 31);
    let n = b / 2;
    if (b & 1) == 0 {
        if n > 31 {
            return 2;
        }
    } else {
        if hd_iszero(v, 31) == 0 || n > 31 || (n != 3 && ens == 0) {
            return 0;                // long form, len() != 3 (or > 31)
        }
        hd_zero(v, 32);
        if n > 0 {
            keccak256(k, 32, hd_uk + 64);
            hd_fsload(a20, hd_uk + 64, v);
        }
    }
    if n != 3 && ens == 0 {
        return 0;
    }
    if hd_utf8_ok(v, n) == 0 {
        return 2;
    }
    if n == 3 && load8(v) == 0x55 && load8(v + 1) == 0x53 && load8(v + 2) == 0x44 {
        return 1;
    }
    return 0;
}

// Balance of holder20 in token20 into out32.
fn hd_balance(token20: u64, holder20: u64, out32: u64) -> u64 {
    hd_map(hd_k, holder20, 20, HD_T20_BALANCES);
    return hd_sload(token20, hd_k, out32);
}

// balances[holder] += d (add = 1) or -= d, d a word; returns 1 on underflow.
// A delta window (exec/tempo.tl px_dval) unless the caller opened a fee window.
fn hd_bal_add(token20: u64, holder20: u64, d: u64, add: u64) -> u64 {
    let pf = px_fee;
    if pf == 0 {
        px_fee = 2;
        px_fee_amt(d);
    }
    let k = hd_tw(10);
    hd_map(k, holder20, 20, HD_T20_BALANCES);
    let v = hd_tw(11);
    hd_sload(token20, k, v);
    let w = hd_tw(12);
    w_from_be(w, v, 0, 32);
    px_dval(token20, k, w);
    if add == 1 {
        w_add(w, w, d);
    } else {
        if w_lt(w, d) {
            px_dfail(token20, k);
            px_fee = pf;
            return 1;
        }
        w_sub(w, w, d);
    }
    px_dval(token20, k, w);
    w_to_be(v, 0, w);
    hd_sstore(token20, k, v);
    px_fee = pf;
    return 0;
}

// ---- fee token resolution (fee_manager.rs resolve_fee_token) --------------

// The calls of tx as (to20 or 0 for create, data, len) through hd_call_*.
var hd_ncalls: u64;
var hd_cto: [u64; 1024];
var hd_cdata: [u64; 1024];
var hd_clen: [u64; 1024];

fn hd_calls_of(tx: u64) -> u64 {
    let ty = TxType(po[tx]);
    let s = pv[tx];
    hd_ncalls = 0;
    if ty == TxType.Tempo {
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
    if ty == TxType.Eip2930 {
        fto = 4; fd = 6;
    } else if ty == TxType.Eip1559 || ty == TxType.Eip7702 {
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


// resolve_fee_token's call-named tokens (evm/src/fee_manager.rs), for the
// first call (to20, data, n bytes; to20 0 for a create). The calls are
// decoded with alloy's default abi_decode on every fork: no validation, so
// an address is the low 20 bytes of its word and trailing bytes are fine.
// setUserToken(token) to the fee manager: token into hd_fee_token, 1.
fn hd_fee_set_user(to20: u64, data: u64, n: u64) -> u64 {
    if to20 == 0 || hd_eq(to20, hd_a_fm, 20) == 0 || n < 36 || hd_get32be(data) != 0xe7897444 {
        return 0;
    }
    hd_copy(hd_fee_token, data + 16, 20);
    return 1;
}

// swapExactAmountIn / swapExactAmountOut(tokenIn, tokenOut, uint128,
// uint128) to the DEX with a valid fee token tokenIn: into hd_fee_token, 1;
// 2 when tokenIn's currency check is Fatal (the tx is invalid).
fn hd_fee_dex_in(to20: u64, data: u64, n: u64) -> u64 {
    if to20 == 0 || hd_eq(to20, hd_a_dex, 20) == 0 || n < 4 + 128 {
        return 0;
    }
    let s = hd_get32be(data);
    if s != 0xf8856c0f && s != 0xf0122b75 {
        return 0;
    }
    let ok = hd_valid_fee_token(data + 16);
    if ok == 1 {
        hd_copy(hd_fee_token, data + 16, 20);
    }
    return ok;
}

// Resolves hd_fee_token for tx paid by hd_fee_payer (sender20 the signer),
// max_fee32 = gas_limit * max_fee_per_gas scaled (32 bytes BE, word in
// maxw). Returns IF_OK or IF_INVALID (no fallback token covers max_fee).
fn hd_resolve_token(tx: u64, sender20: u64, maxw: u64) -> u64 {
    hd_fr_n = 0;
    let ty = TxType(po[tx]);
    let aa = ty == TxType.Tempo;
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
    if aa == 0 && self_pay && hd_ncalls > 0 && hd_fee_set_user(hd_cto[0], hd_cdata[0], hd_clen[0]) {
        return IF_OK;
    }
    // stored user preference
    let k = hd_tw(13);
    hd_map(k, hd_fee_payer, 20, HD_FM_USER);
    let v = hd_tw(14);
    hd_fsload(hd_a_fm, k, v);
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
                if gas_tempo >= Fork.T7 || s != 0x940a4e45 {
                    can = 0;
                }
            }
            j = j + 1;
        }
        if can == 1 {
            let vt = hd_valid_fee_token(to);
            if vt == 2 {
                return IF_INVALID;
            }
            if vt == 1 {
                hd_copy(hd_fee_token, to, 20);
                return IF_OK;
            }
        }
    }
    // Stablecoin DEX swaps: tokenIn (one call for AA)
    if hd_ncalls > 0 && (aa == 0 || hd_ncalls == 1) {
        let dx = hd_fee_dex_in(hd_cto[0], hd_cdata[0], hd_clen[0]);
        if dx == 2 {
            return IF_INVALID;
        }
        if dx == 1 {
            return IF_OK;
        }
    }
    if gas_tempo < Fork.T13 || w_is_zero(maxw) {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return IF_OK;
    }
    // T13 fallback list: pathUSD, then OUSD, the first covering max_fee.
    // Each balance is only compared with max_fee: a delta-window check
    // (exec/tempo.tl px_dcheck), so a TL_PARX record stays good on any
    // balance that still covers it; one that did not is compared exactly.
    let bw = hd_tw(15);
    hd_map(k, hd_fee_payer, 20, HD_T20_BALANCES);
    if hd_fee_cover(hd_a_path, k, v, bw, maxw) == 1 {
        hd_copy(hd_fee_token, hd_a_path, 20);
        return IF_OK;
    }
    if hd_fee_cover(hd_a_ousd, k, v, bw, maxw) == 1 {
        hd_copy(hd_fee_token, hd_a_ousd, 20);
        return IF_OK;
    }
    return IF_INVALID;
}

// 1 when token's balance slot k (value into v, word bw) covers maxw, read
// in a delta window and checked there (exec/tempo.tl px_dcheck); else 0,
// the slot left to the exact comparison (px_dfail).
fn hd_fee_cover(token: u64, k: u64, v: u64, bw: u64, maxw: u64) -> u64 {
    let pf = px_fee;
    px_fee = 2;
    hd_fsload(token, k, v);
    px_fee = pf;
    w_from_be(bw, v, 0, 32);
    if w_lt(bw, maxw) == 0 {
        px_dcheck(token, k, bw, maxw);
        return 1;
    }
    px_dfail(token, k);
    return 0;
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


// 1: print an FC line per hd_fee_check (tests/node/fee/run.sh sets it).
const HD_FCDEBUG = 0;
const HD_KADEBUG = 0;   // 1: print "KA ..." per keychain tx / key authorization (tests/node/keychain)
var hd_fc_last: u64;    // reason of the last hd_fee_check rejection (0: ok)
var hd_fc_ty: TxType;    // tx type of the current hd_fee_check (FC lines)

// After fee-token resolution, the rest of resolve_fee_context
// (handler/config.rs:350-372), for every tx type and fork:
//   FeeTokenNotTip20 when the resolved token lacks the 0x20c0 prefix (1);
//   validate_fee_token -> FeeTokenNotUsdCurrency when max_fee != 0 (2);
//   InsufficientFeeTokenBalance when balance(fee_token, fee_payer) <
//   max_fee = ceil(gas_limit * max_fee_per_gas / 1e12) (3).
// maxw is max_fee (word). Reads warm (hd_fsload), as the journal's reads do.
// Returns IF_OK or IF_INVALID (the block is invalid).
fn hd_fee_check(maxw: AmountW) -> u64 {
    hd_fc_last = 0;
    if hd_is_tip20(hd_fee_token) == 0 {
        hd_fc_last = 1;
        return IF_INVALID;
    }
    if w_is_zero(maxw) == 0 && hd_usd(hd_fee_token, 1) != 1 {
        hd_fc_last = 2;
        return IF_INVALID;
    }
    let k = hd_tw(17);
    hd_map(k, hd_fee_payer, 20, HD_T20_BALANCES);
    let v = hd_tw(18);
    let pf = px_fee;
    px_fee = 2;
    hd_fsload(hd_fee_token, k, v);
    px_fee = pf;
    let bw = hd_tw(19);
    w_from_be(bw, v, 0, 32);
    px_dcheck(hd_fee_token, k, bw, maxw);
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
    if w_lt(bw, maxw) && hd_rpc == 0 {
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
@total fn hd_spend(d: AmountW, gas: Gas, price: PriceW) -> u64 {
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
// the payer cannot cover it (the transaction is invalid). T1C+: the fee
// swap's pool liquidity is reserved in the fee manager's transient storage
// (reserve_fee_liquidity), which burn and rebalanceSwap check.
fn hd_fee_pre(coll: AmountW) -> u64 {
    hd_fp_init();
    hd_zero(hd_fp_hop, 20);
    np_noncred_clear();              // resolve_fee_context: non_creditable_slots.clear()
    if w_is_zero(coll) {
        return 0;
    }
    let fw = np_fee_warm(hd_fee_token, hd_fee_payer, hd_env + BE_COINBASE);
    if fw == 1 {
        return 1;                    // PolicyForbids
    }
    if fw == 2 {
        hd_nunsup = hd_nunsup + 1;
    }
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
    px_fee = 1;
    px_fee_amt(coll);
    hd_bal_add(hd_fee_token, hd_a_fm, coll, 1);
    px_fee = 0;
    // plan_fee_route + reserve_fee_liquidity (amm.rs:587, mod.rs:190): the
    // route is fixed here from max_amount = coll; no route is invalid.
    hd_validator_token(hd_env);
    if hd_fee_route(hd_fee_token, hd_val_tok, coll) == 0 {
        return 1;
    }
    if hd_fee_reserve() != 0 {
        return 1;
    }
    if gas_tempo >= Fork.T7 {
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
fn hd_fee_post(actual_in: AmountW, coll: AmountW, env: u64) -> u64 {
    hd_fp_init();
    // private copy: callers' scratch words (hd_xw) are reused by the
    // keychain refund below
    let actual: AmountW = hd_fpw(0);
    w_copy(actual, actual_in);
    if w_is_zero(coll) && w_is_zero(actual) == 0 {
        return 0;
    }
    if w_is_zero(actual) && w_eq(coll, actual) {
        return 0;
    }
    hd_fee_log = 1;
    w_to_be(hd_fee_amt, 0, actual);
    let refund: AmountW = hd_fpw(1);
    w_sub(refund, coll, actual);
    if w_is_zero(refund) == 0 {
        if hd_kc_on == 1 && hd_eq(hd_fee_payer, hd_sender, 20) {
            hd_kc_refund(hd_sender, hd_fee_token, refund);
        }
        hd_rw_fee(hd_fee_token, hd_fee_payer, refund, 1);
        px_fee = 1;
        px_fee_amt(refund);
        hd_bal_add(hd_fee_token, hd_a_fm, refund, 0);
        px_fee = 0;
        hd_bal_add(hd_fee_token, hd_fee_payer, refund, 1);
    }
    if w_is_zero(actual) {
        return 0;
    }
    hd_validator_token(env);
    // mod.rs:234: same token, else the AMM swap at M = 9970/10000 (direct,
    // or two hops through the route's intermediate fixed in hd_fee_pre)
    let amount: AmountW = hd_fpw(2);
    if hd_eq(hd_fee_token, hd_val_tok, 20) {
        w_copy(amount, actual);
    } else if hd_iszero(hd_fp_hop, 20) {
        if hd_fee_swap(hd_fee_token, hd_val_tok, actual, amount) != 0 {
            hd_nunsup = hd_nunsup + 1;
            return 0;
        }
    } else {
        let mid: AmountW = hd_fpw(3);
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
    px_fee = 1;
    px_fee_amt(amount);
    hd_sload(hd_a_fm, k, v);
    let w = hd_fpw(4);
    w_from_be(w, v, 0, 32);
    w_add(w, w, amount);
    w_to_be(v, 0, w);
    hd_sstore(hd_a_fm, k, v);
    px_fee = 0;
    return 0;
}

// ---- fee AMM (tip_fee_manager/amm.rs) ---------------------------------------
// pools 3: Mapping<B256, Pool>, pool id keccak(abi.encode(user, validator)),
// Pool packs reserve_user_token (u128, low half) and reserve_validator_token
// (u128, high half). TIP-20 quote_token is slot 6.
const HD_FM_POOLS = 3;
const HD_T20_QUOTE = 6;

@range(140737488355328) var hd_fp: u64;       // 20 private words for fee settlement
var hd_fp_hop: Addr20;   // 20 bytes: two-hop intermediate of this tx (transient), zero = direct
var hd_fp_b: u64;     // 64 bytes scratch

@once fn hd_fp_init() -> u64 {
    if hd_fp != 0 {
        return 0;
    }
    hd_fp = nd_alloc(32 * 20);
    hd_fp_hop = nd_alloc(32);
    hd_fp_b = nd_alloc(64);
    hd_zero(hd_fp_hop, 32);
    return 0;
}

@trusted("scratch word k of hd_fp, arena_alloc(32 * 20) at init") @span(return, 32) @pre(k < 20) fn hd_fpw(k: u64) -> u64 {
    return hd_fp + 32 * k;
}

// out = amount_in * 9970 / 10000 (compute_amount_out)
@total fn hd_amm_out(out: u64, a: u64) -> u64 {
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
// validator reserve >= amount (word). A packed delta window (exec/tempo.tl
// px_pval): a check of the validator half only.
fn hd_pool_enough(user20: Addr20, val20: Addr20, amount: AmountW) -> u64 {
    let k = hd_fpw(5);
    hd_pool_slot(k, user20, val20);
    let v = hd_fpw(6);
    let pf = px_fee;
    px_fee = 2;
    hd_sload(hd_a_fm, k, v);
    px_fee = pf;
    let r = hd_fpw(7);
    w_from_be(r, v, 0, 16);
    let u = hd_fpw(16);
    w_from_be(u, v, 16, 16);
    px_pval(hd_a_fm, k, r, u);
    if hd_iszero(v, 16) {
        px_pfail(hd_a_fm, k);
        return 0;
    }
    px_pcheck(hd_a_fm, k, r, amount);
    return w_lt(r, amount) == 0;
}

// plan_fee_route: 1 with hd_fp_hop set (zero = same token or direct pool),
// 0 when no pool route covers compute_amount_out(max).
fn hd_fee_route(user20: Addr20, val20: Addr20, max: AmountW) -> u64 {
    hd_zero(hd_fp_hop, 20);
    if hd_eq(user20, val20, 20) {
        return 1;
    }
    let out: AmountW = hd_fpw(8);
    hd_amm_out(out, max);
    if hd_pool_enough(user20, val20, out) {
        return 1;
    }
    if gas_tempo < Fork.T5 {
        return 0;
    }
    let k = hd_fpw(9);
    hd_zero(k, 32);
    store8(k + 31, HD_T20_QUOTE);
    let q = hd_fpw(10);
    hd_sload(user20, k, q);
    let mid: Addr20 = q + 12;
    if hd_iszero(mid, 20) || hd_eq(mid, val20, 20) {
        return 0;
    }
    if hd_pool_enough(user20, mid, out) == 0 {
        return 0;
    }
    let out2: AmountW = hd_fpw(11);
    hd_amm_out(out2, out);
    if hd_pool_enough(mid, val20, out2) == 0 {
        return 0;
    }
    hd_copy(hd_fp_hop, mid, 20);
    return 1;
}

// reserve_fee_liquidity (tip_fee_manager/mod.rs:190) after hd_fee_route:
// T1C+, a direct route writes pending_fee_swap_reservation[pool_id(user,
// validator)] = compute_amount_out(max) (hd_fpw(8)); a two-hop route (T5+)
// writes out1 for pool (user, mid), out2 (hd_fpw(11)) for pool (mid,
// validator) and two_hop_intermediate = mid. Unmetered journaled transient
// writes. Returns 1 when an amount does not fit u128 (under_overflow: the
// transaction is invalid).
const HD_FM_RESV = 6;
const HD_FM_HOP = 7;

fn hd_fee_reserve() -> u64 {
    if gas_tempo < Fork.T1C || hd_eq(hd_fee_token, hd_val_tok, 20) {
        return 0;
    }
    if hd_iszero(hd_fp_hop, 20) {
        return hd_fee_resv(hd_fee_token, hd_val_tok, hd_fpw(8));
    }
    let t = hd_fpw(12);
    w_to_be(t, 0, hd_fpw(8));
    if hd_iszero(t, 16) == 0 {
        return 1;
    }
    let mid = hd_fpw(14);
    hd_zero(mid, 32);
    hd_copy(mid + 12, hd_fp_hop, 20);
    hd_fee_resv(hd_fee_token, mid + 12, hd_fpw(8));
    hd_fee_resv(mid + 12, hd_val_tok, hd_fpw(11));
    let k = hd_fpw(13);
    hd_zero(k, 32);
    store8(k + 31, HD_FM_HOP);
    return hd_fm_twrite(k, mid);
}

// pending_fee_swap_reservation[pool_id(user20, val20)] = amt (word, u128).
fn hd_fee_resv(user20: Addr20, val20: Addr20, amt: AmountW) -> u64 {
    let t = hd_fpw(12);
    w_to_be(t, 0, amt);
    if hd_iszero(t, 16) == 0 {
        return 1;
    }
    let b = hd_fp_b;
    hd_zero(b, 64);
    hd_copy(b + 12, user20, 20);
    hd_copy(b + 44, val20, 20);
    let k = hd_fpw(13);
    keccak256(b, 64, k);
    hd_map(k, k, 32, HD_FM_RESV);
    return hd_fm_twrite(k, t);
}

// Fee manager transient slot k32 = v32 (both big-endian), journaled, unmetered.
@total fn hd_fm_twrite(k32: u64, v32: u64) -> u64 {
    let aw = hd_fpw(15);
    w_from_be(aw, hd_a_fm, 0, 20);
    let ai = sx_slot(aw);
    let kw = hd_fpw(9);
    w_from_be(kw, k32, 0, 32);
    let vw = hd_fpw(10);
    w_from_be(vw, v32, 0, 32);
    let e = sx_sfind(1, ai, kw, 1);
    if e == 0 {
        rt_fatal(95); return 0;
    }
    if e > SX_MAXT {
        rt_fatal(95); return 0;
    }
    sx_t_write(e - 1, vw);
    return 0;
}

// execute_fee_swap: out = amount_in * M / SCALE; pool user += in, validator
// -= out. Returns 1 on insufficient liquidity or u128 overflow (state
// untouched). A packed delta window (exec/tempo.tl px_pval): the validator
// half checked and subtracted from, the user half added to.
fn hd_fee_swap(user20: Addr20, val20: Addr20, ain: AmountW, aout: AmountW) -> u64 {
    hd_amm_out(aout, ain);
    let k = hd_fpw(12);
    hd_pool_slot(k, user20, val20);
    let v = hd_fpw(13);
    let pf = px_fee;
    px_fee = 2;
    hd_sload(hd_a_fm, k, v);
    px_fee = pf;
    let rv = hd_fpw(7);
    w_from_be(rv, v, 0, 16);
    let ru = hd_fpw(14);
    w_from_be(ru, v, 16, 16);
    px_pval(hd_a_fm, k, rv, ru);
    if w_lt(rv, aout) {
        px_pfail(hd_a_fm, k);
        return 1;
    }
    px_pcheck(hd_a_fm, k, rv, aout);
    w_sub(rv, rv, aout);
    w_add(ru, ru, ain);
    let t = hd_fp_b;
    w_to_be(t, 0, ru);
    if hd_iszero(t, 16) == 0 {
        px_pfail(hd_a_fm, k);
        return 1;
    }
    px_pval(hd_a_fm, k, rv, ru);
    hd_copy(v + 16, t + 16, 16);
    w_to_be(t, 0, rv);
    hd_copy(v, t + 16, 16);
    px_fee = 2;
    hd_sstore(hd_a_fm, k, v);
    px_fee = pf;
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
    let ty = TxType(po[tx]);
    let s = pv[tx];
    if ty == TxType.Legacy {
        na_span(d, fld(s, 1));
        w_copy(m, d);
        return 0;
    }
    if ty == TxType.Eip2930 {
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

fn hd_gas_limit(tx: u64) -> Gas {
    let ty = TxType(po[tx]);
    let s = pv[tx];
    if ty == TxType.Legacy {
        return pv[fld(s, 2)];
    }
    if ty == TxType.Eip2930 {
        return pv[fld(s, 3)];
    }
    if ty == TxType.Tempo {
        return pv[fld(s, 3)];
    }
    return pv[fld(s, 4)];
}

var hd_env: u64;        // block env of the current tx (BE_* record)
// 1: an eth_call / eth_estimateGas simulation (node/rpc_call.tl): reth
// removes FEE_CHARGE, so nothing is collected or settled and the fee
// payer's balance is not checked (handler/config.rs before_execution,
// settle_transaction, resolve_fee_context); the fee token is still resolved.
var hd_rpc: u64;
// 1: validation only (node/rpc_pool.tl's admission, with exec/tx.tl's
// tz_vonly): every check up to the fee collection, the key authorization
// and the nonce, then IF_OK without the calls or the write-back.
var hd_vonly: u64;
var hd_rpc_ferr: u64;   // simulation: resolve_fee_context's error, raised at before_execution (0, hd_fc_last's 1 / 2, 4 no fee token covers max_fee)
var hd_rpc_mw: u64;     // simulation: max_fee (word) of the current tx
var hd_sender: Addr20;     // sender (20 bytes) of the current tx
var hd_gprice: u64;     // word: effective gas price of the current tx

// 1: print "TXG <block> <gas used> <status>" per transaction.
const HD_TXDEBUG = 1;

// node/iface.tl exec_start: tl-exec's one-time start-up (na_init ->
// exec_init) and the handler's own allocations, once at node start.
// node/iface.tl exec_genesis_fork: the chain's genesis hardfork (node ordinal)
// for tl-exec's fork-boundary writes (forks.tl: which runtime set genesis runs).
@total fn exec_genesis_fork(hf: u64) -> u64 {
    na_genesis_fork = na_tempo(hf);
    return 0;
}

fn exec_start() -> u64 {
    na_init();
    hd_init();
    return IF_OK;
}

@roots(report) fn exec_tx(tx: u64, sender: u64, env: u64) -> u64 {
    let r = hd_exec_tx(tx, sender, env);
    if tp_cc_bad != 0 {
        // a T14+ account's config commitment (TIP-1113 root-key
        // retirement) was unknown: the result may be wrong, not invalid
        hd_aa_unsup = 90;
        r = IF_UNAVAILABLE;
    }
    hd_txg(env, r);
    return r;
}

@total @span(env, 8) fn hd_txg(env: u64, r: u64) -> u64 {
    if HD_TXDEBUG == 1 && if_txquiet == 0 {
        put(84); put(88); put(71); put(32); put_num(load64(env + BE_NUMBER)); put(32); put_num(if_gas_used); put(32); put_num(r);
        if r == IF_UNAVAILABLE { put(32); put(85); put(32); put_num(hd_aa_unsup); put(32); put_num(evm_unsupported); }
        put(10);
    }
    return 0;
}

// ---- in-block parallel execution (node/import.tl) ---------------------------
// exec_par_run (worker): runs tx on exec's emptied caches, recording every
// node read and write (exec/tempo.tl px_*) at rec, cap bytes: the record's
// length, or 0 when the tx must run on the committer instead (not
// recordable, not IF_OK, or it changed a block-wide flag). Record: status
// (1: run on a speculated nonce, below), if_success, if_gas_used, the
// logs' offset, the ops to PX_END, the logs' length and bytes.
//
// Speculated nonces (TL_PARX workers, TL_PARX_SPEC=1, the default): a
// legacy-typed tx refused only for its nonce, the tx's nonce above the one
// this worker's state holds for its sender (an earlier tx of the sender ran
// on another worker or on the committer, so this worker never saw the
// increment), runs again with the sender's nonce set to the tx's in this
// worker's state first (journaled like its other writes, so the window's
// end drops it). In a valid block a tx's nonce is its sender's nonce at its
// place in the block, so the record then reads what the committer will
// have; its status 1 makes the committer check every read of it
// (exec_par_commit: px_full, no fast path, no window-owner skips), so a
// wrong guess is refused there and the tx runs on the committer as before.
// The Moderato replay had about 6% of all transactions refused on their
// worker this way (TXERR_NONCE), each then run on the committer.
fn exec_par_run(tx: u64, sender: u64, env: u64, rec: u64, cap: u64) -> u64 {
    if cap < 8192 {
        return 0;
    }
    let bh = if_bh_miss;
    let nu = hd_nunsup;
    if_txquiet = 1;
    px_rok = 0;
    let sp = 0;
    let r = 0;
    let n = 0;
    let att = 0;
    let ns = 0;
    let bs = 0;
    while att < 3 fuel 3 {
        att = att + 1;
        px_nw = 0;
        tp_miss = 0;
        sx_reset();
        tp_miss = 1;
        px_begin(rec + 32, cap - 4096);
        hd_inv_last = 0;
        hd_fc_last = 0;
        na_txerr = 0;
        r = exec_tx(tx, sender, env);
        n = px_end();
        if r != IF_INVALID || px_spec_on == 0 {
            break;
        }
        if ns == 0 && bs == 0 && na_txerr == TXERR_NONCE && TxType(po[tx]) != TxType.Tempo && px_nonce_set(sender) == 1 {
            sp = 1;
            ns = 1;
        } else if bs == 0 && na_txerr == 0 && hd_inv_last == 0 && hd_fc_last == 3 && px_bal_set() == 1 {
            sp = 1;
            bs = 1;
        } else {
            break;
        }
    }
    if r == IF_OK || sp == 1 {
        px_rok = 1;              // its writes are in this worker's state, recorded or not
    }
    // why no record (exec_par_fwhy): when it failed, 16 + the tx error,
    // 64 + hd_inv's code, 40 + the fee check's, else 48; 1 nothing
    // recorded, 2 a read the record cannot hold, 3 no room
    px_fwhy = 0;
    if r != IF_OK {
        if na_txerr != 0 {
            px_fwhy = 16 + (na_txerr & 15);
        } else if hd_inv_last != 0 {
            px_fwhy = 64 + (hd_inv_last & 127);
        } else if hd_fc_last != 0 {
            px_fwhy = 40 + (hd_fc_last & 7);
        } else {
            px_fwhy = 48;
        }
    } else if n == 0 {
        px_fwhy = 1;
    } else if if_bh_miss != bh || tp_bh_hit != 0 || hd_nunsup != nu || tp_cc_bad != 0 {
        px_fwhy = 2;
    }
    if n == 0 || r != IF_OK || if_bh_miss != bh || tp_bh_hit != 0 || hd_nunsup != nu || tp_cc_bad != 0 {
        return 0;
    }
    if px_hon == 1 {
        px_hints(rec + 32);
    }
    let lo = 32 + n;
    if lo + 16 + if_logs_len > cap {
        px_fwhy = 3;
        return 0;
    }
    px_rok = 0;
    store64(rec, sp);
    store64(rec + 8, if_success);
    store64(rec + 16, if_gas_used);
    store64(rec + 24, lo);
    store64(rec + lo, if_logs_len);
    ev_move(rec + lo + 8, if_logs, if_logs_len);
    return (lo + 15 + if_logs_len) & 18446744073709551608;
}


// In-block workers (node/import.tl imp_px_start): exec's hash indexes
// (sx_ahash, sx_shash, sx_thash) hold nothing a worker needs, since
// exec_par_run starts every tx from emptied caches and an all-zero index
// is an empty one. exec_fork_fresh (in each worker, after the fork)
// drops its copy-on-write view of their page-aligned interiors
// (MADV_DONTNEED: they read as zero again) and faults the account and
// slot indexes back in as zeroed pages in one batch
// (MADV_POPULATE_WRITE), since a worker writes most of their pages at
// random and a zeroed page costs less than a copy-on-write fault; the
// transient index is left to fault as used. madvise only: the worker
// maps nothing (a @run path may not reach mmap).
var hd_fk_a: [u64; 4];
var hd_fk_l: [u64; 4];

fn hd_fk_set() -> u64 {
    hd_fk_a[0] = sx_ahash;
    hd_fk_l[0] = 8 * (SX_AMASK + 1);
    hd_fk_a[1] = sx_shash;
    hd_fk_l[1] = 8 * (SX_SMASK + 1);
    hd_fk_a[2] = sx_thash;
    hd_fk_l[2] = 8 * (SX_TMASK + 1);
    let i = 0;
    while i < 3 fuel 3 {
        let a = hd_fk_a[i];
        let lo = (a + 4095) & 18446744073709547520;
        let hi = (a + hd_fk_l[i]) & 18446744073709547520;
        if a == 0 || hi <= lo {
            hd_fk_a[i] = 0;
            hd_fk_l[i] = 0;
        } else {
            hd_fk_a[i] = lo;
            hd_fk_l[i] = hi - lo;
        }
        i = i + 1;
    }
    return 0;
}

// TL_NOCOW, in the committer and each TL_PARX worker right after the
// workers' fork: the digest cache (hd_mc) and the account and slot indexes
// made present and this process's own in one batch each (madvise
// MADV_POPULATE_WRITE: contents kept), instead of a read and a write fault
// (or a copy-on-write fault) per page as lookups first touch them at random.
fn exec_nocow_fresh() -> u64 {
    if hd_mc != 0 {
        syscall6(28, hd_mc, 2 * HD_MC_N * 128, 23, 0, 0, 0);
    }
    hd_fk_set();
    let i = 0;
    while i < 2 fuel 2 {
        if hd_fk_l[i] != 0 {
            syscall6(28, hd_fk_a[i], hd_fk_l[i], 23, 0, 0, 0);
        }
        i = i + 1;
    }
    return 0;
}

// Around the in-block workers' fork only (node/import.tl imp_px_start):
// on 1, the indexes' interiors are MADV_WIPEONFORK, so the fork neither
// copies their page table entries nor write-protects the committer's pages,
// and each worker (and the workers it clones) starts from zeroed ones; on 0,
// MADV_KEEPONFORK again, so every other fork keeps them. A kernel without
// it (EINVAL) leaves exec_fork_fresh's MADV_DONTNEED to empty them.
fn exec_fork_wipe(on: u64) -> u64 {
    hd_fk_set();
    let adv = 19;                // MADV_KEEPONFORK
    if on == 1 {
        adv = 18;                // MADV_WIPEONFORK
    }
    let i = 0;
    while i < 3 fuel 3 {
        if hd_fk_l[i] != 0 {
            syscall6(28, hd_fk_a[i], hd_fk_l[i], adv, 0, 0, 0);
        }
        i = i + 1;
    }
    return 0;
}

fn exec_fork_fresh() -> u64 {
    hd_fk_set();
    let i = 0;
    while i < 3 fuel 3 {
        if hd_fk_l[i] != 0 {
            syscall6(28, hd_fk_a[i], hd_fk_l[i], 4, 0, 0, 0);       // MADV_DONTNEED
            if i < 2 {
                syscall6(28, hd_fk_a[i], hd_fk_l[i], 23, 0, 0, 0);  // MADV_POPULATE_WRITE
            }
        }
        i = i + 1;
    }
    return 0;
}

var px_t: u64;        // committer scratch: 4 words, 16 additive keys (a20, slot, gain)

// 1 when the 32-byte big-endian a is below b
@total @span(a, 32, b, 32) fn hd_be_lt(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            if x < y {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    return 0;
}
var px_dn: u64;
var px_c1: u64;      // committer: checking reads (us)
var px_c2: u64;      // committer: applying writes (us)
var px_clk: [u8; 16];

var px_tim: u64;       // TL_PAR_TIME (exec_par_time): the split timers

@total fn exec_par_time(on: u64) -> u64 {
    px_tim = on;
    return 0;
}

fn px_now() -> u64 {
    if px_tim == 0 {
        return 0;
    }
    syscall6(228, (px_tim / 2) * 2 + 1, bufaddr(px_clk), 0, 0, 0, 0);   // TL_PAR_TIME=2: thread CPU time
    return load64(bufaddr(px_clk)) * 1000000 + load64(bufaddr(px_clk) + 8) / 1000;
}

// The committer's split timers for the summary: 0 reads, 1 writes; 2
// reads skipped (no tx of the block wrote the key).
@total fn exec_par_stat(i: u64) -> u64 {
    if i == 0 {
        return px_c1;
    }
    if i == 8 {
        return px_hoff;          // record hints the committer offered (state_hint_set)
    }
    if i == 2 {
        return px_skip;
    }
    if i == 3 {
        return px_nchk;
    }
    if i == 5 {
        return px_nw;            // the last exec_par_run's node writes
    }
    if i == 6 {
        return px_nfast;         // reads the sharded commit left unchecked
    }
    if i == 7 {
        return px_ntr;           // records the trusted commit took (exec_par_trust)
    }
    return px_c2;
}
var px_skip: u64;
var px_hoff: u64;     // record hints offered to the node state
var px_hon: u64;      // 1: workers note record hints, the committer prefetches and offers them

// ---- record hints (store/state.tl state_hint_*) ----------------------------
// After a worker's tx, px_hints notes in each account and slot read of its
// record the address of the state record its own tables hold for the key
// (0: none). The committer offers it to the node state with the read's check
// (state_hint_set), which takes it only when it is the committer's own
// record of that key, and, a few records ahead, brings those records into
// the cache (exec_par_pf), so the check finds them without probing the
// tables.
@total fn exec_par_hints(on: u64) -> u64 {
    px_hon = on;
    return 0;
}

fn px_hints(p: u64) -> u64 {
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_R_ACCT {
            store64(p + 128, state_hint_find(p + 8, 0));
        } else if k == PX_R_SLOT {
            store64(p + 152, state_hint_find(p + 16, p + 40));
        } else if k == PX_W_ACCT {
            store64(p + 104, state_hint_find(p + 8, 0));
        } else if k == PX_W_SLOT {
            store64(p + 96, state_hint_find(p + 8, p + 32));
        }
        p = p + px_oplen(p);
    }
    return 0;
}

// The committer, a few records ahead of rec's replay: its reads' hinted
// records into the cache. Reads come first in a record and have fixed
// lengths, so the walk stops at the first write or after 64 reads.
fn exec_par_pf(rec: u64) -> u64 {
    if px_hon == 0 {
        return 0;
    }
    let p = rec + 32;
    let n = 0;
    while n < 64 fuel 64 {
        let k = load64(p);
        if k == PX_R_ACCT {
            state_hint_pf(load64(p + 128));
            p = p + 136;
        } else if k == PX_R_SLOT {
            state_hint_pf(load64(p + 152));
            p = p + 160;
        } else if k == PX_R_EXISTS || k == PX_R_HASST {
            p = p + 40;
        } else if k == PX_R_CC {
            p = p + 72;
        } else {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}
var px_nchk: u64;     // reads checked

// The committer starts (on 1) or ends (0) a block run in parallel: from
// the workers' fork on it notes every node write (exec/tempo.tl px_wnote).
fn exec_par_begin(on: u64) -> u64 {
    if px_fd == 0 {
        px_fd = nd_alloc(96 * PX_FDMAX);
    }
    px_fdn = 0;
    if px_pn == 0 {
        px_pn = nd_alloc(8 * PX_PNMAX);
    }
    px_pnn = 0;
    px_bw_clear();
    if px_tf == 0 {
        px_tf = nd_alloc(PX_TFB / 8);
    }
    let z = 0;
    while z < PX_TFB / 8 fuel PX_TFB {
        store64(px_tf + z, 0);
        z = z + 8;
    }
    px_tr_off = 0;
    return px_wbegin(on);
}

// Sharded commit: the node writes of a record replayed with its reads
// unchecked (exec_par_fast) are noted in the committer's written-key table
// (px_wnote) only once a later record's reads are checked against it, so
// a block whose every record is fast notes nothing.
const PX_PNMAX = 65536;
var px_pn: u64;       // the records whose writes are not noted yet
@capacity(PX_PNMAX, drop) var px_pnn: u64;    // full: px_pn_flush notes the pending records and empties it

fn px_pn_flush() -> u64 {
    let j = 0;
    while j < px_pnn fuel PX_PNMAX {
        let p = load64(px_pn + 8 * j) + 32;
        while load64(p) != PX_END fuel 1048576 {
            let k = load64(p);
            if k == PX_W_DESTROY {
                px_wnote(p + 8, 0, 1);
            } else if k == PX_W_CODE || k == PX_W_ACCT {
                px_wnote(p + 8, 0, 0);
            } else if k == PX_W_CC {
                px_wnote(p + 8, 0, 2);
            } else if k == PX_W_SLOT {
                px_wnote(p + 8, p + 32, 0);
            }
            p = p + px_oplen(p);
        }
        j = j + 1;
    }
    px_pnn = 0;
    return 0;
}

// 32-byte words compared and tested a u64 at a time (big-endian values)
@total @span(a, 32, b, 32) fn px_eq32(a: u64, b: u64) -> u64 {
    if load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24) {
        return 1;
    }
    return 0;
}

@total @span(a, 20, b, 20) fn px_eq20(a: u64, b: u64) -> u64 {
    if load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 12) == load64(b + 12) {
        return 1;
    }
    return 0;
}

@total @span(a, 32) fn px_z32(a: u64) -> u64 {
    if (load64(a) | load64(a + 8) | load64(a + 16) | load64(a + 24)) == 0 {
        return 1;
    }
    return 0;
}

// 1 when the 16 big-endian bytes at a are below those at b
@total @span(a, 16, b, 16) fn px_lt16(a: u64, b: u64) -> u64 {
    let x = w_bswap(load64(a));
    let y = w_bswap(load64(b));
    if x != y {
        if x < y {
            return 1;
        }
        return 0;
    }
    if w_bswap(load64(a + 8)) < w_bswap(load64(b + 8)) {
        return 1;
    }
    return 0;
}

// 1 when the big-endian a < b
@total @span(a, 39, b, 39) fn px_lt32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 4 {
        let x = w_bswap(load64(a + i));
        let y = w_bswap(load64(b + i));
        if x != y {
            if x < y {
                return 1;
            }
            return 0;
        }
        i = i + 8;
    }
    return 0;
}

const PX_ONES = 18446744073709551615;

// Delta-window arithmetic on 32-byte big-endian words, mod 2^256: out =
// a - b (px_dsub) and out = a + d (px_dadd), in 64 bits when the values
// fit (a fee slot's), else through exec/word.tl with the 64-byte scratch w.
@total @span(out, 32, a, 32, b, 32, w, 64) fn px_dsub(out: u64, a: u64, b: u64, w: u64) -> u64 {
    if (load64(a) | load64(a + 8) | load64(a + 16) | load64(b) | load64(b + 8) | load64(b + 16)) == 0 {
        let x = w_bswap(load64(a + 24));
        let y = w_bswap(load64(b + 24));
        let hi = 0;
        let lo = 0;
        if x >= y {
            lo = x - y;
        } else {
            hi = PX_ONES;
            lo = wsub(0, y - x);
        }
        store64(out, hi);
        store64(out + 8, hi);
        store64(out + 16, hi);
        store64(out + 24, w_bswap(lo));
        return 0;
    }
    w_from_be(w, a, 0, 32);
    w_from_be(w + 32, b, 0, 32);
    w_sub(w, w, w + 32);
    w_to_be(out, 0, w);
    return 0;
}

@total @span(out, 32, a, 32, d, 32, w, 64) fn px_dadd(out: u64, a: u64, d: u64, w: u64) -> u64 {
    let dh = load64(d);
    if (load64(a) | load64(a + 8) | load64(a + 16)) == 0 && load64(d + 8) == dh && load64(d + 16) == dh && (dh == 0 || dh == PX_ONES) {
        let x = w_bswap(load64(a + 24));
        let y = w_bswap(load64(d + 24));
        if dh == 0 && x <= PX_ONES - y {
            store64(out, 0);
            store64(out + 8, 0);
            store64(out + 16, 0);
            store64(out + 24, w_bswap(wadd(x, y)));
            return 0;
        }
        if dh == PX_ONES && y != 0 {
            let neg = (PX_ONES - y) + 1;     // a + d = a - neg
            if x >= neg {
                store64(out, 0);
                store64(out + 8, 0);
                store64(out + 16, 0);
                store64(out + 24, w_bswap(x - neg));
            } else {
                store64(out, PX_ONES);
                store64(out + 8, PX_ONES);
                store64(out + 16, PX_ONES);
                store64(out + 24, w_bswap(wadd(x, y)));
            }
            return 0;
        }
    }
    w_from_be(w, a, 0, 32);
    w_from_be(w + 32, d, 0, 32);
    w_add(w, w, w + 32);
    w_to_be(out, 0, w);
    return 0;
}

// Sharded commit's bulk write-apply: the node writes of the records replayed
// with their reads unchecked (exec_par_fast) are kept here, one entry per
// key holding its last value (a key one worker wrote again and again is
// written once), and written to the node state in the order the keys were
// first written (writes to different keys commute) before anything else
// reads it: a record checked in full, exec on the committer, the block's
// end (exec_par_sync), or a write kept out of here (a destruction, code, a
// commitment, an account emptied: px_bw_acct). The fast records' own reads
// (delta-window slots) look here first (px_rslot). Entries: kind (W_ACCT or
// W_SLOT), a20 (24), slot (32; an account: its nonce), value (32: a slot's
// or the balance), code hash (32): 128 bytes.
const PX_BWMAX = 262144;
const PX_BWTAB = 524288;     // a power of 2, twice PX_BWMAX
const PX_BWE = 160;          // entry bytes: the fields above, then at 128 the writer (exec_par_trust)
var px_bw: u64;
var px_bwt: u64;             // the hash table: entry index + 1 (0 empty)
@capacity(PX_BWMAX, drop) var px_bwn: u64;    // full: px_bw_flush writes the buffer to the node and empties it

fn px_bw_clear() -> u64 {
    if px_bw == 0 {
        px_bw = nd_alloc(PX_BWE * PX_BWMAX);
        px_bwt = nd_alloc(8 * PX_BWTAB);
        let z = 0;
        while z < PX_BWTAB fuel PX_BWTAB {
            store64(px_bwt + 8 * z, 0);
            z = z + 1;
        }
    }
    // empty the table through its entries, the last added first: each
    // one's probe still passes only the entries added before it (emptied
    // first, an earlier one would end a later one's probe at its slot and
    // leave the later one in the table, which then filled up)
    let j = px_bwn;
    while j > 0 fuel PX_BWMAX {
        j = j - 1;
        let e = px_bw + PX_BWE * j;
        let i = px_bw_slot(load64(e), e + 8, e + 32);
        store64(px_bwt + 8 * i, 0);
    }
    px_bwn = 0;
    return 0;
}

fn px_bw_hash(kind: u64, a20: u64, k32: u64) -> u64 {
    if kind == PX_W_SLOT {
        return px_wh(a20, k32, 3);
    }
    return px_wh(a20, 0, 1);
}

@total @span(e, 64, a20, 20, k32, 32) fn px_bw_same(e: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    if load64(e) != kind || load64(e + 8) != load64(a20) || load64(e + 16) != load64(a20 + 8) || load64(e + 20) != load64(a20 + 12) {
        return 0;
    }
    if kind == PX_W_SLOT && px_eq32(e + 32, k32) == 0 {
        return 0;
    }
    return 1;
}

// The table slot of the key (h its px_bw_hash): its entry's, or the empty
// one it would take. A table word is the hash's high half over the
// entry's index + 1, so a probe past another key rarely loads its entry.
fn px_bw_sloth(h: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    let i = h & (PX_BWTAB - 1);
    let tg = h >> 32;
    while load64(px_bwt + 8 * i) != 0 fuel PX_BWTAB {
        let x = load64(px_bwt + 8 * i);
        if (x >> 32) == tg && px_bw_same(px_bw + PX_BWE * ((x & 4294967295) - 1), kind, a20, k32) == 1 {
            return i;
        }
        i = (i + 1) & (PX_BWTAB - 1);
    }
    return i;
}

fn px_bw_slot(kind: u64, a20: u64, k32: u64) -> u64 {
    return px_bw_sloth(px_bw_hash(kind, a20, k32), kind, a20, k32);
}

// The key's entry (h its px_bw_hash), 0 when it holds none.
fn px_bw_findh(h: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    if px_bwn == 0 {
        return 0;
    }
    let x = load64(px_bwt + 8 * px_bw_sloth(h, kind, a20, k32));
    if x == 0 {
        return 0;
    }
    return px_bw + PX_BWE * ((x & 4294967295) - 1);
}

fn px_bw_find(kind: u64, a20: u64, k32: u64) -> u64 {
    return px_bw_findh(px_bw_hash(kind, a20, k32), kind, a20, k32);
}

// Keeps a write: a slot's value v (32 bytes), or an account's nonce,
// balance and code hash at v (a record's W_ACCT fields).
fn px_bw_put(kind: u64, a20: u64, k32: u64, v: u64) -> u64 {
    return px_bw_putw(kind, a20, k32, v, PX_WR_ANY);
}

// px_bw_put by writer wr (exec_par_trust: worker w + 1; PX_WR_ANY any other
// writer), kept in the entry: PX_WR_MANY once two writers wrote the key.
const PX_WR_ANY = 254;
const PX_WR_MANY = 255;
fn px_bw_putw(kind: u64, a20: u64, k32: u64, v: u64, wr: u64) -> u64 {
    if px_bwn == PX_BWMAX {
        px_bw_flush();
        px_bwn = 0;
        px_tr_off = 1;           // the writers are gone with the entries
    }
    let h = px_bw_hash(kind, a20, k32);
    let i = px_bw_sloth(h, kind, a20, k32);
    let x = load64(px_bwt + 8 * i);
    let e = 0;
    if x == 0 {
        e = px_bw + PX_BWE * px_bwn;
        px_bwn = px_bwn + 1;
        store64(px_bwt + 8 * i, ((h >> 32) << 32) | px_bwn);
        store64(e, kind);
        ev_move(e + 8, a20, 20);
        if kind == PX_W_SLOT {
            ev_move(e + 32, k32, 32);
        }
        store64(e + 128, wr);
        px_tf_set(h);
        if kind == PX_W_SLOT {
            px_tf_set(px_wh(a20, 0, 4));     // the account has storage written (px_wnote's tag 4)
        }
    } else {
        e = px_bw + PX_BWE * ((x & 4294967295) - 1);
        if load64(e + 128) != wr {
            store64(e + 128, PX_WR_MANY);
        }
    }
    if kind == PX_W_SLOT {
        ev_move(e + 64, v, 32);
    } else {
        store64(e + 32, load64(v));
        ev_move(e + 64, v + 8, 32);
        ev_move(e + 96, v + 40, 32);
    }
    return 0;
}

// 1 when the account write at p keeps the account (state_set_account
// deletes an emptied one, EIP-161): only those are kept back.
@total @span(p, 72) fn px_bw_acct(p: u64) -> u64 {
    if load64(p + 32) == 0 && px_z32(p + 40) == 1 {
        return 0;
    }
    return 1;
}

fn px_bw_flush() -> u64 {
    let oc = px_ocur;
    px_ocur = 0;                 // earlier records' writes: the committer's (exec_par_onote)
    let j = 0;
    while j < px_bwn fuel PX_BWMAX {
        let e = px_bw + PX_BWE * j;
        if load64(e) == PX_W_SLOT {
            state_sstore(e + 8, e + 32, e + 64);
        } else {
            state_set_account(e + 8, load64(e + 32), e + 64, e + 96);
        }
        j = j + 1;
    }
    px_bw_clear();
    px_dirty = 1;
    px_ocur = oc;
    return 0;
}

// Deferred delta-window slots (exec_par_commit): a20 (24), slot (32),
// value (32) each; written to the node by px_fd_flush.
const PX_FDMAX = 16;
var px_fd: u64;
@capacity(PX_FDMAX, drop) var px_fdn: u64;    // full: the slot is written to the node at once

fn px_fd_find(a20: u64, k32: u64) -> u64 {
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        if load64(e) == load64(a20) && load64(e + 8) == load64(a20 + 8) && load64(e + 12) == load64(a20 + 12) && load64(e + 24) == load64(k32) && load64(e + 32) == load64(k32 + 8) && load64(e + 40) == load64(k32 + 16) && load64(e + 48) == load64(k32 + 24) {
            return e;
        }
        j = j + 1;
    }
    return 0;
}

// 1 when a deferred slot belongs to the account (whose existence or
// storage a record reads: px_fd_flush first; slot reads use px_fd_find).
fn px_fd_on(a20: u64) -> u64 {
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        if load64(e) == load64(a20) && load64(e + 8) == load64(a20 + 8) && load64(e + 12) == load64(a20 + 12) {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

fn px_fd_flush() -> u64 {
    let oc = px_ocur;
    px_ocur = 0;                 // delta-window sums: the committer's (exec_par_onote)
    let j = 0;
    while j < px_fdn fuel PX_FDMAX {
        let e = px_fd + 96 * j;
        state_sstore(e, e + 24, e + 56);
        j = j + 1;
    }
    px_fdn = 0;
    px_dirty = 1;
    px_ocur = oc;
    return 0;
}
var px_dirty: u64;    // a replay wrote the node behind exec's caches

// ---- trusted commit (exec_par_trust) ----------------------------------------
// From the block's first record on, while every record so far was taken
// as recorded and every write went to the write buffer (px_bw), each
// buffered key names who wrote it (PX_BWE's writer: worker w + 1, or
// PX_WR_MANY). A record of worker w then needs no node read at all: a key
// no record wrote yet, or only worker w's earlier records, reads as w saw
// it (under sender affinity w ran on the block's state plus its own
// earlier records, all taken before this one: round robin workers keep
// nothing, so it is affinity only); only a key another worker wrote can
// differ. So
// exec_par_trust checks each plain read against the buffer (a 2^20-bit
// filter of the keys written first, px_tf, then the entry's writer) and
// each delta-window read only when another worker wrote that slot,
// against the buffered value (px_dchk), and writes a slot only w wrote as
// recorded. The conflict groups a pipelined selector chooses
// (drivers/node_build.tl nbp_groups) keep every key of a transfer but the
// fee manager's slots on one worker, so their records go through without
// a node read and with no wait for the sharded commit's marks. Anything
// else (a write other than an account that stays or a delta-window slot,
// a read of a missing account or of storage presence, a failed check, a
// full buffer) ends it for the rest of the block: that record and the rest
// take exec_par_commit as before (the buffer flushed, the records taken
// here noted through px_pn). TL_PAR_TRUST=0 turns it off; TL_PAR_CANARY
// (any) too, so TL_PAR_CANARY=3 still checks every read.
const PX_TFB = 1048576;
var px_tf: u64;               // PX_TFB / 8 bytes
var px_tr_off: u64;           // 1: not for the rest of the block
var px_ntr: u64;              // records taken here
var px_tr_can: u64;           // TL_PAR_TRUST=2 (tests): other workers' writes ignored, which must break a chain with conflicts

@total fn exec_par_trust_canary(on: u64) -> u64 {
    px_tr_can = on;
    return 0;
}

fn px_tf_set(h: u64) -> u64 {
    let b = (h >> 44) & (PX_TFB - 1);
    let q = px_tf + (b >> 3);
    store8(q, load8(q) | (1 << (b & 7)));
    return 0;
}

fn px_tf_has(h: u64) -> u64 {
    let b = (h >> 44) & (PX_TFB - 1);
    return (load8(px_tf + (b >> 3)) >> (b & 7)) & 1;
}

// 1 when a writer other than wr wrote the key (kind, a20, k32).
fn px_tr_other(kind: u64, a20: u64, k32: u64, wr: u64) -> u64 {
    if px_bwn == 0 || px_tr_can == 1 {
        return 0;
    }
    let h = px_bw_hash(kind, a20, k32);
    if px_tf_has(h) == 0 {
        return 0;
    }
    let e = px_bw_findh(h, kind, a20, k32);
    if e == 0 || load64(e + 128) == wr {
        return 0;
    }
    return 1;
}

// 1 when slot (a20, k32) is one of the nd delta-window reads the index at
// fx lists for the record at rec.
fn px_tr_isd(rec: u64, fx: u64, nd: u64, a20: u64, k32: u64) -> u64 {
    let j = 0;
    while j < nd fuel 16 {
        let q = rec + load64(fx + 16 + 8 * j);
        if px_eq20(q + 16, a20) == 1 && px_eq32(q + 40, k32) == 1 {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

@total fn px_tr_no() -> u64 {
    px_tr_off = 1;
    return IF_INVALID;
}

// Committer: the record at rec of worker wr - 1, with its fast-commit index
// at fx (exec_par_index), taken as above: IF_OK as exec_par_commit's; else
// IF_INVALID with nothing written and trust off for the rest of the block.
fn exec_par_trust(rec: u64, env: u64, wr: u64, fx: u64) -> u64 {
    if px_tr_off == 1 || px_fdn != 0 || fx == 0 || px_canary != 0 || px_full == 1 {
        return px_tr_no();
    }
    if px_t == 0 {
        px_t = nd_alloc(128 + 16 * 96);
    }
    let t = px_t;
    let dk = px_t + 128;
    let nd = load64(fx);
    let pw = rec + load64(fx + 8);
    let p = pw;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_ACCT {
            if px_bw_acct(p) == 0 {
                return px_tr_no();
            }
        } else if k != PX_W_SLOT || px_tr_isd(rec, fx, nd, p + 8, p + 32) == 0 {
            return px_tr_no();
        }
        p = p + px_oplen(p);
    }
    p = rec + 32;
    while p < pw fuel 1048576 {
        let k = load64(p);
        if k == PX_R_SLOT {
            if (load64(p + 112) & 1) == 0 && px_tr_other(PX_W_SLOT, p + 16, p + 40, wr) == 1 {
                return px_tr_no();
            }
        } else if k == PX_R_ACCT || k == PX_R_EXISTS {
            // an account another worker wrote; a missing one any slot
            // write may have made
            let miss = 0;
            if (k == PX_R_ACCT && load64(p + 32) != IF_OK) || (k == PX_R_EXISTS && load64(p + 32) != 1) {
                miss = 1;
            }
            if px_tr_other(PX_W_ACCT, p + 8, 0, wr) == 1 || (miss == 1 && px_tf_has(px_wh(p + 8, 0, 4)) == 1) {
                return px_tr_no();
            }
        } else if k == PX_R_HASST {
            if px_tf_has(px_wh(p + 8, 0, 4)) == 1 {
                return px_tr_no();
            }
        } else if k != PX_R_CC {
            // a config commitment changes only by a W_CC, which ends the
            // trusted commit before it is written
            return px_tr_no();
        }
        p = p + px_oplen(p);
    }
    px_dn = 0;
    let j = 0;
    while j < nd fuel 16 {
        let q = rec + load64(fx + 16 + 8 * j);
        let e = 0;
        if px_bwn != 0 {
            let hq = px_bw_hash(PX_W_SLOT, q + 16, q + 40);
            if px_tf_has(hq) == 1 {
                e = px_bw_findh(hq, PX_W_SLOT, q + 16, q + 40);
            }
        }
        if e != 0 && load64(e + 128) != wr && px_tr_can == 0 {
            ev_move(t, e + 64, 32);
            if px_dchk(q, t, dk, IF_OK) != 0 {
                return px_tr_no();
            }
        }
        j = j + 1;
    }
    p = pw;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_ACCT {
            px_bw_putw(PX_W_ACCT, p + 8, 0, p + 32, wr);
        } else {
            let v = p + 64;
            j = 0;
            while j < px_dn fuel 16 {
                let d = dk + 96 * j;
                if px_eq20(d, p + 8) == 1 && px_eq32(d + 32, p + 32) == 1 {
                    px_dadd(t, p + 64, d + 64, t + 64);
                    v = t;
                }
                j = j + 1;
            }
            px_bw_putw(PX_W_SLOT, p + 8, p + 32, v, wr);
        }
        p = p + px_oplen(p);
    }
    // noted when a later record's reads are checked (px_pn_flush)
    if px_pnn == PX_PNMAX {
        px_pn_flush();
        px_pnn = 0;
    }
    store64(px_pn + 8 * px_pnn, rec);
    px_pnn = px_pnn + 1;
    px_ntr = px_ntr + 1;
    px_dirty = 1;
    if_success = load64(rec + 8);
    if_gas_used = load64(rec + 16);
    let lo = load64(rec + 24);
    if_logs_len = load64(rec + lo);
    if_logs = rec + lo + 8;
    hd_txg(env, IF_OK);
    return IF_OK;
}

var px_canary: u64;   // TL_PAR_CANARY: 1 replays every record unchecked, 2 prints why one is not

// The canary for the differential tests (node/import.tl, TL_PAR_CANARY=1):
// the committer replays records without checking their reads, so a block
// with a conflict must give the wrong state.
@total fn exec_par_canary(on: u64) -> u64 {
    px_canary = on;
    return 0;
}

// Worker (sender affinity): on 1 exec_par_run passes the tx's writes on to
// this process's node state as well as recording them.
@total fn exec_par_keep(on: u64) -> u64 {
    px_keep = on;
    return 0;
}

// ---- window owners (TL_PARX_OWN, default 1; node/import.tl imp_px_exec) ----
// Under TL_PARX a worker runs window g's transactions over the committer's
// state at g's start (it followed g - 1's log to its end first, or forked
// there) plus its own records' writes, in order. So a record's read of a
// key nothing wrote since g started, or whose last write was a record of
// the same worker taken as recorded, answers what the worker saw, and its
// check can go. The committer notes the last writer of every key it writes
// in the window (exec/par_ahead.tl's log hooks see every node write): w + 1
// for a record of worker w, PX_OFOR for anything else (its own runs, system
// transactions, block writes, delta-window slots, the deferred writes). A
// record the committer refuses, and a late transaction a worker ran anyway,
// leave their writes in that worker's state only: their keys are noted
// PX_OFOR (exec_par_ofore); a worker that ran a transaction with writes and
// no record checks every read until the window ends (import.tl
// imp_po_taint). Keys are 56 bits of px_wh's hash (two keys sharing them
// would share a writer: about 1 in 10^5 windows of a million keys, and the
// roots verifier would still catch the block); a full table, or a window
// log that cannot be followed, turns the skips off until the next window.
const PX_ON = 2097152;        // entries (a power of 2)
const PX_OMAX = 1572864;      // 3/4: then every read is checked
const PX_OFOR = 255;          // writer: the committer
const PX_OKEY = 18446744073709551360;   // an entry's key bits: all but the low byte, its writer
@range(140737488355328) var px_ot: u64;    // entries: key hash bits | last writer (0: empty)
@capacity(PX_OMAX, drop) var px_onn: u64;
var px_odn: u64;              // 1: a destruction was noted this window (a slot read looks at it)
var px_oon: u64;              // 1: this window's notes hold
var px_ocur: u64;             // writer of the node writes now (0: the committer)
var px_ow: u64;               // the record being taken: its worker + 1 (0: check every read)
var px_omode: u64;            // TL_PARX_OWN: 0 off, 1 on, 2 canary (every plain read skipped)
var px_oskip: u64;            // reads not checked (exec_par_ostat 0)
var px_ochk: u64;             // reads checked under TL_PARX (1)
var px_ooff: u64;             // windows whose notes went off (2)
var px_rok: u64;              // worker: the last exec_par_run ran with writes and gave no record

@total fn exec_par_omode(m: u64) -> u64 {
    px_omode = m;
    return 0;
}

// TL_PARX_SPEC (exec/par_ahead.tl): in its workers (pax_child, wk 1) any
// nonzero mode speculates a sender's nonce (exec_par_run); in the committer
// (pax_init, wk 0) mode 2 (diagnostics) takes speculated records like any
// other, with the block's and the window's skips: on the Moderato replay
// the reads that refuse them are refused that way too, so mode 1's full
// check is what keeps a wrong guess out in the case no skip covers (a
// sender's account no transaction of the window wrote).
var px_spec_on: u64;
var px_spec_nochk: u64;
var px_nspec: u64;            // committer: speculated-nonce records offered, refused
var px_nspecbad: u64;
var px_nsb: u64;              // px_nonce_set's scratch: balance 32, code hash 32

@total fn exec_par_smode(m: u64, wk: u64) -> u64 {
    if wk == 1 {
        px_spec_on = 0;
        if m != 0 {
            px_spec_on = 1;
        }
        return 0;
    }
    px_spec_nochk = 0;
    if m == 2 {
        px_spec_nochk = 1;
    }
    return 0;
}

// Speculated fee balances (TL_PARX_SPEC): the fee payer's balance of the
// fee token did not cover max_fee in this worker's state (a credit of an
// earlier tx that ran on another worker or on the committer is missing).
// The balance is raised by 2^128 in this worker's state, journaled like
// px_nonce_set's nonce, and the tx runs again: the fee check and the fee's
// debit and refund are delta windows (hd_fee_check px_dcheck, hd_bal_add),
// so the record replays on any committer balance that covers what they
// need (px_need), and every exact read of the raised value (no real
// balance reaches 2^128: TIP-20 supply caps are u128) is refused. 1 when
// raised.
fn px_bal_set() -> u64 {
    if px_nsb == 0 {
        px_nsb = nd_alloc(64);
    }
    let k = px_nsb;
    let v = px_nsb + 32;
    hd_map(k, hd_fee_payer, 20, HD_T20_BALANCES);
    if state_sload(hd_fee_token, k, v) != IF_OK {
        return 0;
    }
    if hd_iszero(v, 16) == 0 {
        return 0;
    }
    store8(v + 15, 1);
    if state_sstore(hd_fee_token, k, v) != IF_OK {
        return 0;
    }
    return 1;
}

// The sender's nonce in this worker's state set to the failed tx's (exec
// tx.tl left it at TX_NONCE) when that is above it: 1 when set.
fn px_nonce_set(sender: u64) -> u64 {
    let tn = tz_f(TX_NONCE);
    if w_fits64(tn) == 0 {
        return 0;
    }
    let want = w_low64(tn);
    if px_nsb == 0 {
        px_nsb = nd_alloc(64);
    }
    if state_account(sender, px_nsb, px_nsb + 32) != IF_OK {
        return 0;
    }
    if if_nonce >= want {
        return 0;
    }
    if state_set_account(sender, want, px_nsb, px_nsb + 32) != IF_OK {
        return 0;
    }
    return 1;
}

@total fn exec_par_ostat(i: u64) -> u64 {
    if i == 0 {
        return px_oskip;
    }
    if i == 1 {
        return px_ochk;
    }
    if i == 3 {
        return px_nspec;
    }
    if i == 4 {
        return px_nspecbad;
    }
    return px_ooff;
}

var px_fwhy: u64;             // worker: why exec_par_run returned no record (see there)

@total fn exec_par_fwhy() -> u64 {
    return px_fwhy & 255;
}

@total fn exec_par_rok() -> u64 {
    return px_rok;
}

// The committer starts a window's notes (on 1 with TL_PARX_OWN) or keeps
// none (0).
@trusted("zeroes the PX_ON words of px_ot, allocated here at 8 * PX_ON bytes") fn exec_par_oclear(on: u64) -> u64 {
    if on == 1 && px_ot == 0 {
        px_ot = arena_alloc(8 * PX_ON);
        px_onn = 0;
    }
    if px_onn != 0 {
        let z = 0;
        while z < PX_ON fuel PX_ON {
            span_st64(px_ot, PX_ON, z, 0);
            z = z + 1;
        }
    }
    px_onn = 0;
    px_odn = 0;
    px_oon = 0;
    if on == 1 && px_omode != 0 {
        px_oon = 1;
    }
    px_ocur = 0;
    px_ow = 0;
    return 0;
}

// Notes off for the rest of the window (a full table, a log the workers
// cannot follow).
@total fn exec_par_ooff() -> u64 {
    if px_oon == 1 && px_ooff < 4294967296 {
        px_ooff = px_ooff + 1;
    }
    px_oon = 0;
    px_ow = 0;
    return 0;
}

// One 8-byte entry per key (one cache line a probe): the hash's high 56
// bits, nonzero, and the writer in the low byte.
fn px_oput(h: u64, o: u64) -> u64 {
    let kp = (h | 256) & PX_OKEY;
    let i = (h >> 8) & (PX_ON - 1);
    let n = 0;
    while n < PX_ON fuel PX_ON {
        let e = span_ld64(px_ot, PX_ON, i);
        if (e & PX_OKEY) == kp {
            span_st64(px_ot, PX_ON, i, kp | (o & 255));
            return 0;
        }
        if e == 0 {
            if px_onn >= PX_OMAX {
                return exec_par_ooff();
            }
            span_st64(px_ot, PX_ON, i, kp | (o & 255));
            px_onn = px_onn + 1;
            return 0;
        }
        i = (i + 1) & (PX_ON - 1);
        n = n + 1;
    }
    return exec_par_ooff();
}

// 1 when the key hash h's last writer is neither nobody nor w1
fn px_oother(h: u64, w1: u64) -> u64 {
    let kp = (h | 256) & PX_OKEY;
    let i = (h >> 8) & (PX_ON - 1);
    let n = 0;
    while n < PX_ON fuel PX_ON {
        let e = span_ld64(px_ot, PX_ON, i);
        if e == 0 {
            return 0;
        }
        if (e & PX_OKEY) == kp {
            if (e & 255) == w1 {
                return 0;
            }
            return 1;
        }
        i = (i + 1) & (PX_ON - 1);
        n = n + 1;
    }
    return 1;
}

// The committer's node write (par_ahead.tl pax_lg_*), tagged as px_wnote:
// a slot (k32 nonzero), else what 0 the account's fields or code, 1 its
// destruction, 2 its config commitment.
@pre(a20 < TP_ADDR_MAX) fn exec_par_onote(a20: u64, k32: u64, what: u64) -> u64 {
    if px_oon == 0 {
        return 0;
    }
    let o = px_ocur;
    if o == 0 {
        o = PX_OFOR;
    }
    if k32 != 0 {
        px_oput(px_wh(a20, k32, 3), o);
        px_oput(px_wh(a20, 0, 4), o);
        return 0;
    }
    if what == 2 {
        px_oput(px_wh(a20, 0, 5), o);
        return 0;
    }
    px_oput(px_wh(a20, 0, 1), o);
    if what == 1 {
        px_odn = 1;
        px_oput(px_wh(a20, 0, 2), o);
        px_oput(px_wh(a20, 0, 4), o);
        px_oput(px_wh(a20, 0, 5), o);
    }
    return 0;
}

// 1 when a read of worker w1 - 1's record must be checked (px_wread's kinds)
@pre(a20 < TP_ADDR_MAX) fn px_oread(kind: u64, a20: u64, k32: u64, w1: u64) -> u64 {
    if px_oon == 0 || w1 == 0 {
        return 1;
    }
    if px_omode == 2 {
        return 0;                // the canary: every plain read taken as seen
    }
    if kind == PX_R_SLOT {
        if px_oother(px_wh(a20, k32, 3), w1) == 1 {
            return 1;
        }
        if px_odn == 0 {
            return 0;            // no account destroyed this window
        }
        return px_oother(px_wh(a20, 0, 2), w1);
    }
    if kind == PX_R_CC {
        return px_oother(px_wh(a20, 0, 5), w1);
    }
    if kind == PX_R_HASST {
        return px_oother(px_wh(a20, 0, 4), w1);
    }
    if kind == PX_R_EXISTS {
        if px_oother(px_wh(a20, 0, 1), w1) == 1 {
            return 1;
        }
        return px_oother(px_wh(a20, 0, 4), w1);
    }
    return px_oother(px_wh(a20, 0, 1), w1);
}

// The next record taken is worker w1 - 1's (0: none, every read checked).
@total fn exec_par_own(w1: u64) -> u64 {
    px_ow = 0;
    if px_oon == 1 {
        px_ow = w1;
    }
    px_ocur = 0;
    return 0;
}

// The writes of the record at rec stay in its worker's state only (refused,
// or run after the committer took the transaction itself): their keys are
// the committer's from here.
fn exec_par_ofore(rec: u64) -> u64 {
    if px_oon == 0 {
        return 0;
    }
    let oc = px_ocur;
    px_ocur = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_DESTROY {
            exec_par_onote(p + 8, 0, 1);
        } else if k == PX_W_CODE || k == PX_W_ACCT {
            exec_par_onote(p + 8, 0, 0);
        } else if k == PX_W_CC {
            exec_par_onote(p + 8, 0, 2);
        } else if k == PX_W_SLOT {
            exec_par_onote(p + 8, p + 32, 0);
        }
        p = p + px_oplen(p);
    }
    px_ocur = oc;
    return 0;
}

var px_full: u64;

// Committer: on 1 the next record has every read checked (its worker's
// state left the committer's, so a key no tx wrote here may read otherwise
// there).
@total fn exec_par_full(on: u64) -> u64 {
    px_full = on;
    return 0;
}

// TL_PAR_CANARY=2 (diagnostics): the read that sent a record back, as
// "PXI <kind> <address word> <slot word>".
@total @span(p, 120) fn px_why(p: u64) -> u64 {
    if px_canary == 2 {
        put(80); put(88); put(73); put(32); put_num(load64(p)); put(32);
        put_num(load64(p + 16)); put(32); put_num(load64(p + 40)); put(32); put_num(load64(p + 112)); put(10);
    }
    return IF_INVALID;
}

@total fn px_cmp_word(st_ok: u64, a: u64, b: u64) -> u64 {
    if st_ok == 0 {
        return 1;
    }
    return hd_eq(a, b, 32);
}

// A record's storage-slot read at p checked against the node state (t: 128
// bytes of scratch): 0 when it still answers the same, a delta-window slot
// (an additive one) noted in dk with its difference; else IF_INVALID.
fn px_rslot(p: u64, t: u64, dk: u64) -> u64 {
    let st = IF_OK;
    let e = px_fd_find(p + 16, p + 40);
    if e != 0 {
        ev_move(t, e + 56, 32);
    } else {
        e = px_bw_find(PX_W_SLOT, p + 16, p + 40);
        if e != 0 {
            ev_move(t, e + 64, 32);
        } else {
            if px_hon == 1 && load64(p + 152) != 0 {
                state_hint_set(load64(p + 152));
                px_hoff = px_hoff + 1;
            }
            st = state_sload(p + 16, p + 40, t);
        }
    }
    return px_dchk(p, t, dk, st);
}

// The checks of px_rslot on the slot's current value at t (its status st).
fn px_dchk(p: u64, t: u64, dk: u64, st: u64) -> u64 {
    if st != load64(p + 72) {
        return px_why(p);
    }
    let fl = load64(p + 112);
    if (fl & 1) == 1 {
        if px_dn == 16 {
            return px_why(p);
        }
        if fl == 3 {
            // a packed delta-window slot (exec/tempo.tl px_pneed): its high
            // half at least, its low half at most what the record allows
            if px_lt16(t, p + 120) == 1 || px_lt16(p + 136, t + 16) == 1 {
                return px_why(p);
            }
        } else if fl == 5 {
            // a capped delta-window slot (exec/tempo.tl px_uneed): nonzero
            // and at most what the record allows
            if px_z32(t) == 1 || px_lt32(p + 120, t) == 1 {
                return px_why(p);
            }
        } else if load64(t) != 0 || (px_z32(p + 120) == 0 && px_lt32(t, p + 120) == 1) {
            // a delta-window slot: at least the value its checks need
            return px_why(p);
        }
        let d = dk + 96 * px_dn;
        ev_move(d, p + 16, 24);
        ev_move(d + 32, p + 40, 32);
        px_dsub(d + 64, t, p + 80, t + 64);
        px_dn = px_dn + 1;
    } else if px_cmp_word(st == IF_OK, t, p + 80) == 0 {
        return px_why(p);
    }
    return 0;
}

// exec_par_commit (committer): replays the record at rec when every read
// still answers the same from the node state (an additive slot: any value
// below 2^192): IF_OK with if_success, if_gas_used and if_logs set; else
// IF_INVALID with nothing written (run the tx here); IF_UNAVAILABLE when a
// write failed.
// A record run on a speculated nonce (status 1, exec_par_run) has every
// read checked, whatever the window's notes or the block's writes say.
fn exec_par_commit(rec: u64, env: u64) -> u64 {
    if load64(rec) != 1 {
        return exec_par_commit1(rec, env);
    }
    px_nspec = px_nspec + 1;
    if px_spec_nochk == 1 {
        return exec_par_commit1(rec, env);
    }
    let full0 = px_full;
    px_full = 1;
    px_fast = 0;
    px_fidx = 0;
    let r = exec_par_commit1(rec, env);
    px_full = full0;
    if r != IF_OK {
        px_nspecbad = px_nspecbad + 1;
    }
    return r;
}

fn exec_par_commit1(rec: u64, env: u64) -> u64 {
    if px_t == 0 {
        px_t = nd_alloc(128 + 16 * 96);
    }
    let t = px_t;
    let dk = px_t + 128;
    let pt0 = px_now();
    px_dn = 0;
    let p = rec + 32;
    if px_canary == 1 {
        p = px_skip_reads(p);
    }
    let fast = px_fast;
    px_fast = 0;
    if px_canary == 3 {
        fast = 0;                // every read checked
    }
    if fast == 0 && px_pnn != 0 {
        px_pn_flush();
    }
    if fast == 0 && px_bwn != 0 {
        px_bw_flush();
    }
    let fx = px_fidx;
    px_fidx = 0;
    let pw = rec + 32;
    if fast == 1 && fx != 0 && px_canary == 0 {
        // the worker's index (exec_par_index): only the delta-window slot
        // reads are checked, then straight to the writes
        let j = 0;
        while j < load64(fx) fuel 16 {
            if px_rslot(rec + load64(fx + 16 + 8 * j), t, dk) != 0 {
                return IF_INVALID;
            }
            j = j + 1;
        }
        pw = rec + load64(fx + 8);
        p = pw;
    }
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if fast == 1 && k < PX_W_DESTROY && (k != PX_R_SLOT || (load64(p + 112) & 1) != 1 || px_canary == 4) {
            // sharded commit: no other worker wrote the key (exec_par_cls;
            // TL_PAR_CANARY=4: its delta-window slots unchecked too, their
            // writes taken as recorded)
            k = 0;
            px_nfast = px_nfast + 1;
        } else if fast == 0 && k < PX_W_DESTROY && px_canary != 3 && px_full == 0 {
            // a key no tx of this block wrote reads as the workers saw it
            // (a fast record's delta-window slots are always checked: the
            // writes of the fast records before it are not noted yet)
            let a = p + 8;
            let s = 0;
            if k == PX_R_SLOT {
                a = p + 16;
                s = p + 40;
            }
            let kind = k;
            if k == PX_R_ACCT && load64(p + 32) != IF_OK {
                kind = PX_R_EXISTS;      // a slot write may make a missing account
            }
            if px_wread(kind, a, s) == 0 {
                k = 0;
                px_skip = px_skip + 1;
            } else if px_ow != 0 && (k != PX_R_SLOT || (load64(p + 112) & 1) != 1) && px_oread(kind, a, s, px_ow) == 0 {
                // TL_PARX: nothing but this record's worker wrote the key
                // since the window began (a delta-window slot read is
                // always checked)
                k = 0;
                px_oskip = px_oskip + 1;
            } else {
                px_nchk = px_nchk + 1;
                if px_ow != 0 {
                    px_ochk = px_ochk + 1;
                }
            }
        }
        if k == PX_R_ACCT {
            tp_load_failed = 0;
            tp_live_empty = 0;
            if px_hon == 1 && load64(p + 128) != 0 {
                state_hint_set(load64(p + 128));
                px_hoff = px_hoff + 1;
            }
            let st = state_account(p + 8, t, t + 32);
            if px_canary == 2 && (st != load64(p + 32) || tp_load_failed != load64(p + 112) || tp_live_empty != load64(p + 120) || (st == IF_OK && (if_nonce != load64(p + 40) || hd_eq(t, p + 48, 32) == 0 || hd_eq(t + 32, p + 80, 32) == 0))) {
                // "PXA <st> <recorded st> <nonce> <recorded nonce> <balance same> <code hash same> <load failed> <recorded> <live empty> <recorded> <spec>"
                put(80); put(88); put(65); put(32); put_num(st); put(32); put_num(load64(p + 32)); put(32);
                put_num(if_nonce); put(32); put_num(load64(p + 40)); put(32); put_num(hd_eq(t, p + 48, 32)); put(32);
                put_num(hd_eq(t + 32, p + 80, 32)); put(32); put_num(tp_load_failed); put(32); put_num(load64(p + 112)); put(32);
                put_num(tp_live_empty); put(32); put_num(load64(p + 120)); put(32); put_num(load64(rec)); put(32); put_num(load64(t + 32)); put(32); put_num(load64(p + 80)); put(10);
            }
            if st != load64(p + 32) || tp_load_failed != load64(p + 112) || tp_live_empty != load64(p + 120) {
                return px_why(p);
            }
            if st == IF_OK && (if_nonce != load64(p + 40) || hd_eq(t, p + 48, 32) == 0 || hd_eq(t + 32, p + 80, 32) == 0) {
                return px_why(p);
            }
        } else if k == PX_R_SLOT {
            if px_rslot(p, t, dk) != 0 {
                return IF_INVALID;
            }
        } else if k == PX_R_EXISTS {
            if px_fdn != 0 && px_fd_on(p + 8) == 1 {
                px_fd_flush();
            }
            if state_exists(p + 8) != load64(p + 32) {
                return px_why(p);
            }
        } else if k == PX_R_HASST {
            if px_fdn != 0 && px_fd_on(p + 8) == 1 {
                px_fd_flush();
            }
            if state_has_storage(p + 8) != load64(p + 32) {
                return px_why(p);
            }
        } else if k == PX_R_CC {
            let st = state_config_commitment(p + 8, t);
            if st != load64(p + 32) || px_cmp_word(st == IF_OK, t, p + 40) == 0 {
                return px_why(p);
            }
        }
        p = p + px_oplen(p);
    }
    let pt1 = px_now();
    px_c1 = px_c1 + pt1 - pt0;
    let note = 1;
    if fast == 1 {
        // noted when a later record's reads are checked (px_pn_flush)
        if px_pnn == PX_PNMAX {
            px_pn_flush();
            px_pnn = 0;
        }
        store64(px_pn + 8 * px_pnn, rec);
        px_pnn = px_pnn + 1;
        note = 0;
    }
    p = pw;
    px_ocur = px_ow;             // the node writes below are this record's worker's
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if note == 0 && px_bwn != 0 && (k == PX_W_DESTROY || k == PX_W_CODE || k == PX_W_CC || (k == PX_W_ACCT && px_bw_acct(p) == 0)) {
            px_bw_flush();       // written in order from here
        }
        if k == PX_W_DESTROY {
            if note == 1 {
                px_wnote(p + 8, 0, 1);
            }
            if px_fdn != 0 {
                px_fd_flush();
            }
            if state_destroy(p + 8) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_CODE {
            if note == 1 {
                px_wnote(p + 8, 0, 0);
            }
            if state_set_code(p + 8, p + 40, load64(p + 32)) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_ACCT {
            if note == 1 {
                px_wnote(p + 8, 0, 0);
            }
            if note == 0 && px_bw_acct(p) == 1 {
                px_bw_put(PX_W_ACCT, p + 8, 0, p + 32);
            } else {
                if px_hon == 1 && load64(p + 104) != 0 {
                    state_hint_set(load64(p + 104));
                    px_hoff = px_hoff + 1;
                }
                state_set_account(p + 8, load64(p + 32), p + 40, p + 72);
            }
        } else if k == PX_W_CC {
            if note == 1 {
                px_wnote(p + 8, 0, 2);
            }
            if state_set_config_commitment(p + 8, p + 32) == IF_UNAVAILABLE {
                return IF_UNAVAILABLE;
            }
        } else if k == PX_W_SLOT {
            let v = p + 64;
            let dl = 0;
            let j = 0;
            while j < px_dn fuel 16 {
                let d = dk + 96 * j;
                if px_eq20(d, p + 8) == 1 && px_eq32(d + 32, p + 32) == 1 {
                    px_dadd(t, p + 64, d + 64, t + 64);
                    v = t;
                    dl = 1;
                }
                j = j + 1;
            }
            if note == 1 {
                px_wnote(p + 8, p + 32, 0);
            }
            let e = px_fd_find(p + 8, p + 32);
            if e == 0 && dl == 1 && px_fdn < PX_FDMAX {
                // a delta-window slot (fee accounting every tx adds to):
                // kept here and written once, before exec next reads the
                // node (exec_par_sync)
                e = px_fd + 96 * px_fdn;
                ev_move(e, p + 8, 24);
                ev_move(e + 24, p + 32, 32);
                px_fdn = px_fdn + 1;
            }
            let ocs = px_ocur;
            if (e != 0 || dl == 1) && px_ocur != 0 {
                // a delta-window sum, or held back: the committer's value
                // from here, not the worker's (exec_par_onote)
                px_ocur = 0;
                exec_par_onote(p + 8, p + 32, 0);
            }
            if e != 0 {
                ev_move(e + 56, v, 32);
            } else if note == 0 {
                px_bw_put(PX_W_SLOT, p + 8, p + 32, v);
            } else {
                if px_hon == 1 && load64(p + 96) != 0 {
                    state_hint_set(load64(p + 96));
                    px_hoff = px_hoff + 1;
                }
                state_sstore(p + 8, p + 32, v);
            }
            px_ocur = ocs;
        }
        p = p + px_oplen(p);
    }
    px_ocur = 0;
    px_dirty = 1;
    px_c2 = px_c2 + px_now() - pt1;
    if_success = load64(rec + 8);
    if_gas_used = load64(rec + 16);
    let lo = load64(rec + 24);
    if_logs_len = load64(rec + lo);
    if_logs = rec + lo + 8;
    hd_txg(env, IF_OK);
    return IF_OK;
}

// The canary's record walk: past the reads to the first write.
fn px_skip_reads(p: u64) -> u64 {
    while load64(p) != PX_END && load64(p) < PX_W_DESTROY fuel 1048576 {
        p = p + px_oplen(p);
    }
    return p;
}

// Before exec runs on the committer: writes the deferred delta-window
// slots and drops exec's caches when a replay wrote the node state behind
// them.
fn exec_par_sync() -> u64 {
    if px_bwn != 0 {
        px_bw_flush();
    }
    if px_fdn != 0 {
        px_fd_flush();
    }
    if px_dirty == 1 {
        tp_miss = 0;
        sx_reset();
        tp_miss = 1;
        px_dirty = 0;
    }
    return 0;
}

// ---- sharded commit (node/import.tl imp_px_shard) ------------------------
// Under sender affinity, once every worker ran its txs, each one lists the
// keys its records wrote (exec_par_wkeys), the workers merge the lists into
// an owner table split in one part per worker (exec_par_kinit,
// exec_par_kput: key -> the workers that wrote it, plainly or only as a
// delta-window slot), and each marks a record of its own whose every read
// is of a key no other worker wrote (exec_par_cls). Its worker ran it on
// the block's state plus its own earlier records only, so while the
// committer has taken every earlier record of the block as recorded those
// reads hold: exec_par_fast(1) before its commit checks only its
// delta-window slots. Key words: px_wnote's key hashes (the same tags),
// bit 0 cleared, set in a list for a delta-window slot write.
var px_kd: [u64; 16];
var px_fast: u64;
var px_nfast: u64;     // reads left unchecked by the sharded commit

@total fn px_kkey(h: u64) -> u64 {
    let x = h & 18446744073709551614;
    if x == 0 {
        return 2;
    }
    return x;
}

fn px_kemit(out: u64, n: u64, cap: u64, x: u64) -> u64 {
    if n < cap {
        store64(out + 8 * n, x);
    }
    return n + 1;
}

// The key words of the record's writes appended at out (cap words): their
// count (above cap when they did not fit).
fn exec_par_wkeys(rec: u64, out: u64, cap: u64) -> u64 {
    let nd = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        if load64(p) == PX_R_SLOT && (load64(p + 112) & 1) == 1 && nd < 16 {
            px_kd[nd] = px_kkey(px_wh(p + 16, p + 40, 3));
            nd = nd + 1;
        }
        p = p + px_oplen(p);
    }
    let n = 0;
    p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_W_SLOT {
            let x = px_kkey(px_wh(p + 8, p + 32, 3));
            let d = 0;
            let j = 0;
            while j < nd fuel 16 {
                if px_kd[j] == x {
                    d = 1;
                }
                j = j + 1;
            }
            n = px_kemit(out, n, cap, x | d);
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 4)));
        } else if k == PX_W_CC {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 5)));
        } else if k == PX_W_ACCT || k == PX_W_CODE {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 1)));
        } else if k == PX_W_DESTROY {
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 1)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 2)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 4)));
            n = px_kemit(out, n, cap, px_kkey(px_wh(p + 8, 0, 5)));
        }
        p = p + px_oplen(p);
    }
    return n;
}

// An owner table part at tab: word 0 its capacity (a power of 2), then from
// tab + 64 16-byte cells: key word, writers (bit w a plain write by worker
// w, bit 16 + w a delta-window one).
fn exec_par_kinit(tab: u64, cap: u64) -> u64 {
    store64(tab, cap);
    let i = 0;
    while i < 2 * cap fuel 18446744073709551615 {
        store64(tab + 64 + 8 * i, 0);
        i = i + 1;
    }
    return 0;
}

fn exec_par_kput(tab: u64, x: u64, w: u64) -> u64 {
    let key = x & 18446744073709551614;
    let bit = 1 << w;
    if (x & 1) == 1 {
        bit = 1 << (16 + w);
    }
    let m = load64(tab) - 1;
    let i = (key >> 1) & m;
    while 1 fuel 18446744073709551615 {
        let c = tab + 64 + 16 * i;
        let e = load64(c);
        if e == 0 {
            store64(c, key);
            store64(c + 8, bit);
            return 0;
        }
        if e == key {
            store64(c + 8, load64(c + 8) | bit);
            return 0;
        }
        i = (i + 1) & m;
    }
    return 0;
}

// The writers of key word x: the part (x >> 40) % n of the table at tabs,
// stride bytes apart.
fn px_kmask(tabs: u64, stride: u64, n: u64, x: u64) -> u64 {
    let tab = tabs + stride * ((x >> 40) % n);
    let m = load64(tab) - 1;
    let i = (x >> 1) & m;
    while 1 fuel 18446744073709551615 {
        let c = tab + 64 + 16 * i;
        let e = load64(c);
        if e == 0 {
            return 0;
        }
        if e == x {
            return load64(c + 8);
        }
        i = (i + 1) & m;
    }
    return 0;
}

// 1 when a worker other than those in om (as writer bits) wrote x, plainly
// or (any 1) as a delta-window slot as well.
fn px_kother(tabs: u64, stride: u64, n: u64, x: u64, om: u64, any: u64) -> u64 {
    let m = px_kmask(tabs, stride, n, x);
    if any == 1 {
        m = m | (m >> 16);
    }
    if (m & om) != 0 {
        return 1;
    }
    return 0;
}

// Worker w's record at rec: 1 when no other worker wrote a key it reads
// (px_wread's tags; a delta-window slot read only against plain writes),
// else 2. TL_PAR_CANARY=4 marks every record 1 (and the committer leaves
// their delta-window reads unchecked).
fn exec_par_cls(rec: u64, tabs: u64, stride: u64, n: u64, w: u64) -> u64 {
    if px_canary == 4 {
        return 1;
    }
    let om = 65535 ^ (1 << w);
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        let c = 0;
        if k == PX_R_SLOT {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 16, p + 40, 3)), om, 1 - (load64(p + 112) & 1));
            c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 16, 0, 2)), om, 1);
        } else if k == PX_R_ACCT {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 1)), om, 1);
            if load64(p + 32) != IF_OK {
                c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
            }
        } else if k == PX_R_EXISTS {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 1)), om, 1);
            c = c | px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
        } else if k == PX_R_HASST {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 4)), om, 1);
        } else if k == PX_R_CC {
            c = px_kother(tabs, stride, n, px_kkey(px_wh(p + 8, 0, 5)), om, 1);
        }
        if c != 0 {
            return 2;
        }
        p = p + px_oplen(p);
    }
    return 1;
}

// Committer: on 1 the next record's reads other than its delta-window
// slots go unchecked (sharded commit).
@total fn exec_par_fast(on: u64) -> u64 {
    px_fast = on;
    return 0;
}

// Committer: the next record's fast-commit index (exec_par_index; 0 none),
// used with exec_par_fast(1).
var px_fidx: u64;

@total fn exec_par_fidx(x: u64) -> u64 {
    px_fidx = x;
    return 0;
}

// Worker: the fast-commit index of the record at rec, written at out (room
// bytes): the count of its delta-window slot reads, the offset of its first
// write, then the reads' offsets, so a fast commit goes straight to them;
// its size, 0 when it does not fit (the committer walks the record).
fn exec_par_index(rec: u64, out: u64, room: u64) -> u64 {
    let n = 0;
    let w = 0;
    let p = rec + 32;
    while load64(p) != PX_END fuel 1048576 {
        let k = load64(p);
        if k == PX_R_SLOT && (load64(p + 112) & 1) == 1 {
            if n == 16 || 8 * (n + 3) > room {
                return 0;
            }
            store64(out + 16 + 8 * n, p - rec);
            n = n + 1;
        } else if k >= PX_W_DESTROY && w == 0 {
            w = p - rec;
        } else if k < PX_W_DESTROY && w != 0 {
            return 0;                // a read after a write
        }
        p = p + px_oplen(p);
    }
    if room < 16 {
        return 0;
    }
    if w == 0 {
        w = p - rec;
    }
    store64(out, n);
    store64(out + 8, w);
    return 16 + 8 * n;
}

// hd_rpc_mw and the buffers made with it, on first use.
@total @once fn hd_rpc_mw_once() -> u64 {
    if hd_rpc_mw == 0 {
        hd_rpc_mw = nd_alloc(32);
    }
    return 0;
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
    if TxType(po[tx]) == TxType.Tempo {
        return hd_aa(tx, sender, env);
    }
    let price: PriceW = hd_tw(0);
    let maxp: PriceW = hd_tw(1);
    hd_prices(tx, env, price, maxp);
    hd_gprice = price;
    let gl = hd_gas_limit(tx);
    let maxw: AmountW = hd_tw(2);
    hd_spend(maxw, gl, maxp);
    hd_copy(hd_fee_payer, sender, 20);
    hd_rpc_ferr = 0;
    if hd_rpc == 1 {
        // a simulation resolves the fee context at before_execution
        // (tempo_tx_pre), after the intrinsic gas check, inside the journal
        hd_rpc_mw_once();
        w_copy(hd_rpc_mw, maxw);
        if hd_resolve_token(tx, sender, maxw) != IF_OK {
            hd_rpc_ferr = 4;
        } else if hd_fee_check(maxw) != IF_OK {
            hd_rpc_ferr = hd_fc_last;
        }
    } else {
        if hd_resolve_token(tx, sender, maxw) != IF_OK {
            return IF_INVALID;
        }
        hd_fc_ty = TxType(po[tx]);
        if hd_fee_check(maxw) != IF_OK {
            return IF_INVALID;
        }
    }
    let r = na_exec_tx(tx, sender, env);
    if r != IF_OK || hd_vonly == 1 {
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
// chain: the tx passed validate_chain_id (tz_chain_ok), so fees are
// collected only for a tx of this chain.
fn tempo_tx_pre(chain: ChainOk, sender: u64, gl: Gas) -> u64 {
    hd_aa_init();
    hd_kc_transient(hd_sender);      // resolve_fee_context: set_tx_origin
    // seed_upgrade_authority (T14+): an EIP-7702 authorization list makes
    // upgradeAccount a non-direct call; every other non-0x76 tx is signed
    // by a primitive root key.
    let el = CA_ELIG_ROOT;
    if TxType(po[hd_ctx_tx]) == TxType.Eip7702 && pl[fld(pv[hd_ctx_tx], 9)] != 0 {
        el = CA_ELIG_AUTHLIST;
    }
    ca_seed(hd_sender, 0, el);
    let coll: AmountW = hd_tw(4);
    hd_spend(coll, gl, ev_price);
    if hd_rpc == 1 && TxType(po[hd_ctx_tx]) != TxType.Tempo {
        // FEE_CHARGE off: resolve_fee_context's reads, in the journal (the
        // slots they read stay warm), and its error; nothing is collected
        if hd_rpc_ferr != 0 {
            return 1;
        }
        hd_resolve_token(hd_ctx_tx, hd_sender, hd_rpc_mw);
        if hd_is_tip20(hd_fee_token) {
            if w_is_zero(hd_rpc_mw) == 0 {
                let ck = hd_tw(13);
                hd_zero(ck, 32);
                store8(ck + 31, HD_T20_CURRENCY);
                hd_sload(hd_fee_token, ck, hd_tw(14));
            }
            hd_balance(hd_fee_token, hd_fee_payer, hd_tw(14));
        }
        w_zero(coll);
    }
    // resolve_fee_context runs inside the transaction's journal and its
    // reads stay warm; non-0x76 txs resolve before sx_tx_begin, so they are
    // read again here (hd_fsload's log)
    if hd_rpc == 0 && TxType(po[hd_ctx_tx]) != TxType.Tempo {
        hd_fr_replay();
    }
    return hd_fee_pre(coll);
}

fn tempo_tx_post(sender: u64, used: Gas, gl: Gas) -> u64 {
    if hd_rpc == 1 {
        return 0;
    }
    let actual: AmountW = hd_tw(3);
    let coll: AmountW = hd_tw(4);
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
var hd_ca_outer: u64;    // 20 bytes: the outer configurable signature's account, or 0
var hd_ca_sig: u64;      // its decoded S_CA_SIG slot
var hd_ca_kc: u64;       // a keychain signature's configurable delegate (S_CA_SIG slot), or 0
var hd_ka_ca: u64;       // a configurable-signed key authorization's S_CA_SIG slot, or 0
var hd_aa_unsup: u64;    // reason of the last IF_UNAVAILABLE from hd_aa
var hd_aa_out: u64;      // the output of the batch's last call (frame heap)
var hd_aa_outn: u64;

@trusted("scratch word k of hd_x, arena_alloc(32 * 24) at init") @span(return, 32) @pre(k <= 23) fn hd_xw(k: u64) -> u64 {
    return hd_x + 32 * k;
}

@once fn hd_aa_init() -> u64 {
    if hd_aa_inited == 1 {
        return 0;
    }
    hd_aa_inited = 1;
    hd_x = nd_alloc(32 * 24);
    hd_a_kc = nd_alloc(32);
    hd_zero(hd_a_kc, 20);
    store8(hd_a_kc, 0xaa);
    store8(hd_a_kc + 1, 0xaa);
    store8(hd_a_kc + 2, 0xaa);
    store8(hd_a_kc + 3, 0xaa);
    hd_kid = nd_alloc(32);
    hd_a_nonce = nd_alloc(32);
    hd_zero(hd_a_nonce, 20);
    store8(hd_a_nonce, 0x4e);
    store8(hd_a_nonce + 1, 0x4f);
    store8(hd_a_nonce + 2, 0x4e);
    store8(hd_a_nonce + 3, 0x43);
    store8(hd_a_nonce + 4, 0x45);
    hd_ntopic = nd_alloc(32);
    hd_put64be(hd_ntopic, 0x42d98041765078b1);
    hd_put64be(hd_ntopic + 8, 0x557c6a9fe7e4a272);
    hd_put64be(hd_ntopic + 16, 0x30ca413fc141df57);
    hd_put64be(hd_ntopic + 24, 0xd89acd6cc68ffb45);
    hd_buf = nd_mmap(16777216 + 64);
    hd_ctw = nd_alloc(32 * HD_MAXC);
    hd_ccr = nd_alloc(HD_MAXC);
    hd_cd = nd_alloc(8 * HD_MAXC);
    hd_cl = nd_alloc(8 * HD_MAXC);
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
    if tr_on == 1 {
        tr_log(lg_n, r);             // exec/trace.tl
    }
    if lg_n == LG_MAX {
        rt_fatal(93);
    }
    lg_n = lg_n + 1;
    lg_hp = (p - lg_heap + 7) / 8 * 8;
    store64(lg_tab + 8 * lg_n, lg_hp);
    return 0;
}

@total @span(out32, 32) fn hd_u64_32(out32: u64, v: u64) -> u64 {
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

// The Nonce precompile's checked tl-ledger program (examples/precompiles/
// nonce.tl) as the module gen0 generates from it (node/pc_lg_nonce.tl,
// prefix tlg_nonce): its cells on the precompile's storage at mod.rs's
// slots (nonces 0, expiring_nonce_seen 1, expiring_nonce_ring 2,
// expiring_nonce_ring_ptr 3), its extern block_timestamp from hd_lnow.
var hd_ln: u64;          // 4 scratch words: key bytes, value, slot, map base
var hd_la: u64;          // 3 argument words
var hd_lnow: u64;

@total @once fn hd_ln_init() -> u64 {
    if hd_ln == 0 {
        hd_ln = nd_alloc(32 * 4);
        hd_la = nd_alloc(32 * 3);
    }
    return 0;
}

// The storage slot (32 bytes, big-endian) of module cell (s, k0, k1).
fn hd_ln_slot(s: u64, k0: u64, k1: u64) -> u64 {
    let ks = hd_ln;
    let sl = hd_ln + 64;
    if s == tlg_nonce_S_nonces {
        w_to_be(ks, 0, k0);
        hd_map(hd_ln + 96, ks + 12, 20, HD_NONCE);
        w_to_be(ks, 0, k1);
        hd_map2(sl, ks, 32, hd_ln + 96);
    } else if s == tlg_nonce_S_expiring_nonce_seen {
        w_to_be(ks, 0, k0);
        hd_map(sl, ks, 32, HD_SEEN);
    } else if s == tlg_nonce_S_expiring_nonce_ring {
        w_to_be(ks, 0, k0);
        hd_map(sl, ks, 32, HD_RING);
    } else {
        hd_u64_32(sl, HD_RING_PTR);
    }
    return sl;
}

fn tlg_nonce_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if s == tlg_nonce_S_block_timestamp {
        return lr_set(d, hd_lnow, 0, 0, 0);
    }
    let sl = hd_ln_slot(s, k0, k1);
    hd_sload(hd_a_nonce, sl, hd_ln + 32);
    return w_from_be(d, hd_ln + 32, 0, 32);
}

fn tlg_nonce_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    let sl = hd_ln_slot(s, k0, k1);
    w_to_be(hd_ln + 32, 0, v);
    return hd_sstore(hd_a_nonce, sl, hd_ln + 32);
}

// check_and_mark_expiring_nonce (nonce/mod.rs:123) for hash32; 0 ok, 1
// invalid. T11 on (the fork nonce.tl models): the checked program's
// check_and_mark_expiring_nonce, its witness the ring pointer.
fn hd_expiring(hash32: u64, vb: u64, now: u64) -> u64 {
    if gas_tempo >= Fork.T11 {
        hd_ln_init();
        hd_lnow = now;
        w_from_be(hd_la, hash32, 0, 32);
        lr_set(hd_la + 32, vb, 0, 0, 0);
        tlg_nonce_get(hd_la + 64, tlg_nonce_S_expiring_nonce_ring_ptr, hd_ln, hd_ln);
        if tlg_nonce_check_and_mark_expiring_nonce(hd_la) != 0 {
            return 1;
        }
        return 0;
    }
    let maxs = 30;
    let cap = 300000;
    if gas_tempo >= Fork.T11 {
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
@total @span(p, 32) fn hd_be64(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 32 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// TempoSignature verification gas of the parsed approval (signature_gas.rs
// intrinsic_verification_gas): secp256k1 0, P256 5000, WebAuthn 5000 plus
// its data's calldata cost.
fn hd_prim_sig_gas() -> u64 {
    if sg_prim == SG_P256 {
        return 5000;
    }
    if sg_prim != SG_WEBAUTHN {
        return 0;
    }
    let g = 5000;
    let i = 0;
    while i < sg_wa_len fuel 4096 {
        if load8(sg_wa + i) == 0 {
            g = g + 4;
        } else {
            g = g + 16;
        }
        i = i + 1;
    }
    return g;
}

var hd_au_b: u64;        // 3 words + 64 bytes: authority, delegated address, chain id, code

// apply_authorization_list (handler.rs) over the tx's tempo_authorization_list:
// from T0 entries signed through a keychain are skipped; an entry for another
// chain (chain id not 0), with nonce u64::MAX or whose authority does not
// recover is skipped; so is one whose authority has code other than a
// delegation or another nonce. The rest delegate the authority (0xef0100 ||
// address, cleared for the zero address) and bump its nonce. Returns the
// regular refund: TxEip7702AuthRefund per applied entry whose authority
// existed or was touched (the sender). The sg_* globals are kept.
@once fn hd_auth_apply(auths: u64, sender: u64) -> u64 {
    if hd_au_b == 0 {
        hd_au_b = nd_alloc(192);
    }
    let t0 = sg_type; let t1 = sg_prim; let t2 = sg_r; let t3 = sg_s;
    let t4 = sg_v; let t5 = sg_par; let t6 = sg_x; let t7 = sg_y;
    let t8 = sg_pre; let t9 = sg_wa; let t10 = sg_wa_len; let t11 = sg_user;
    let t12 = sg_ca; let t13 = sg_off; let t14 = sg_len;
    let aw = hd_au_b;
    let cw = hd_au_b + 32;
    let a20 = hd_au_b + 64;
    let rf = 0;
    let n = pl[auths];
    let j = 0;
    while j < n fuel 4096 {
        let au = fld(auths, j);
        let ok = 1;
        na_span(cw, fld(au, 0));
        if w_is_zero(cw) == 0 && w_eq(cw, ev_env + 32 * ENV_CHAINID) == 0 {
            ok = 0;
        }
        let nonce = pv[fld(au, 2)];
        if nonce == 18446744073709551615 {
            ok = 0;
        }
        if ok == 1 && tauth_authority(au, a20) != 0 {
            ok = 0;
        }
        if ok == 1 && sg_user != 0 {
            ok = 0;                  // T0+: keychain-signed entries are filtered out
        }
        let ai = 0;
        if ok == 1 {
            w_zero(aw);
            w_from_be(aw, a20, 0, 20);
            ai = sx_slot(aw);
            sx_warm_acct(ai);
            if sx_clen[ai] != 0 && ev_delegate(ai) == 0 {
                ok = 0;
            } else if sx_nonce[ai] != nonce {
                ok = 0;
            }
        }
        if ok == 1 {
            if sx_live[ai] == 1 || hd_eq(a20, sender, 20) {
                rf = rf + gp(GP_AUTH_REFUND);
            }
            let ad = fld(au, 1);
            if hd_iszero(po[ad], 20) {
                sx_set_code(ai, hd_au_b + 96, 0);
            } else {
                let cb = sx_halloc(23);      // sx_set_code keeps the pointer
                store8(cb, 0xef);
                store8(cb + 1, 0x01);
                store8(cb + 2, 0x00);
                hd_copy(cb + 3, po[ad], 20);
                sx_set_code(ai, cb, 23);
            }
            sx_make_live(ai);
            sx_touch_j(ai);
            sx_set_nonce(ai, sx_nonce[ai] + 1);
        }
        j = j + 1;
    }
    sg_type = t0; sg_prim = t1; sg_r = t2; sg_s = t3; sg_v = t4; sg_par = t5;
    sg_x = t6; sg_y = t7; sg_pre = t8; sg_wa = t9; sg_wa_len = t10; sg_user = t11;
    sg_ca = t12; sg_off = t13; sg_len = t14;
    return rf;
}

// TempoSignature::validate_version (tt_signature.rs:1003) for the signature
// sig_parse just read: a V1 keychain (0x03) from T1C, or a V2 keychain (0x04)
// before T1C, makes the tx invalid.
@total fn hd_kc_version_bad() -> u64 {
    if sg_type == SG_KEYCHAIN && gas_tempo >= Fork.T1C {
        return 1;
    }
    return sg_type == SG_KEYCHAIN2 && gas_tempo < Fork.T1C;
}

// validate_chain_id (handler.rs:1464): a 0x76 tx's chain id (field 0 of
// its signed list s) is this chain's; simulations (hd_rpc) skip it. 1: it
// passes, 0: InvalidTransaction 20. An AaChainOk comes only from here
// (tl0c/units.tl), and hd_aa collects the fee only with one, so no path
// charges or runs a 0x76 tx without the check.
sealed AaChainOk = hd_chain_ok;

fn hd_chain_ok(s: u64, env: u64) -> AaChainOk {
    if hd_rpc == 0 && pv[fld(s, 0)] != load64(env + BE_CHAIN_ID) {
        return 0;
    }
    return 1;
}

fn hd_aa_collect(cok: AaChainOk, coll: AmountW) -> u64 {
    return hd_fee_pre(coll);
}

// Recovery hints (import.tl imp_hx): per tx HD_HX bytes, a status byte (0:
// present) and the keychain access key id that recover_sender left in
// sh_buf + 64, then a status byte and the fee payer recovered from
// tx_fee_payer_hash. They are filled where the sender was recovered (a Y
// worker, or the import's own sender loop: the key id only), so hd_aa skips
// the same recoveries; a record whose status is not 0 is recovered here.
// hd_hx_t0 and hd_hx_n name the tx slots of the block being imported
// (hd_hx_n is 0 outside imp_execute1).
const HD_HX = 42;
var hd_hx: u64;
var hd_hx_t0: u64;
var hd_hx_n: u64;
var hd_hx_hit: u64;      // recoveries a hint saved (a count)
var hd_hx_h: u64;        // arena 32

fn hd_hx_rec(tx: u64) -> u64 {
    if hd_hx_n == 0 || tx < hd_hx_t0 || tx - hd_hx_t0 >= hd_hx_n {
        return 0;
    }
    return hd_hx + (tx - hd_hx_t0) * HD_HX;
}

// Right after recover_sender(t, sender) returned IF_OK: t's record at rec.
// The key id is kept for a Tempo tx with a keychain signature; with fp != 0
// the fee payer is recovered too.
fn hd_hx_fill(t: u64, sender: u64, rec: u64, fp: u64) -> u64 {
    store8(rec, 1);
    store8(rec + 21, 1);
    if TxType(po[t]) != TxType.Tempo {
        return 0;
    }
    mem_copy(rec + 1, sh_buf + 64, 20);
    let s = pv[t];
    let f = fld(s, T_SIG);
    if sig_parse(po[f], pl[f], SIGM_TEMPO) == 0 && sg_user != 0 {
        store8(rec, 0);
    }
    if fp != 0 && pp[fld(s, T_FEE_PAYER)] != 0 {
        if hd_hx_h == 0 {
            hd_hx_h = nd_alloc(32);
        }
        if tx_fee_payer_hash(t, sender, hd_hx_h) == 0 && secp256k1_recover(hd_hx_h, sh_recid, sh_r, sh_s, rec + 22) == 0 {
            store8(rec + 21, 0);
        }
    }
    return 0;
}

@total @span(rec, 22) fn hd_hx_none(rec: u64) -> u64 {
    store8(rec, 1);
    store8(rec + 21, 1);
    return 0;
}

fn hd_aa(tx: u64, sender: u64, env: u64) -> u64 {
    hd_aa_init();
    let s = pv[tx];
    hd_aa_unsup = 0;
    hd_ca_outer = 0;
    hd_ca_kc = 0;
    hd_ka_ca = 0;
    hd_cr_n = 0;
    // tempo_authorization_list (handler.rs calculate_aa_batch_intrinsic_gas,
    // validate_aa_tx): no configurable-account quorum may sign a delegation;
    // each entry costs the per-authorization gas, its signature's
    // verification gas and, from T1, NewAccountCost when its nonce is 0
    let auths = fld(s, T_AUTHS);
    let nau = pl[auths];
    let au_gas: Gas = 0;
    let ai0 = 0;
    while ai0 < nau fuel 4096 {
        let au = fld(auths, ai0);
        let af = fld(au, 3);
        if sig_parse(po[af], pl[af], SIGM_TEMPO) != 0 {
            return hd_inv(74);
        }
        if sg_prim == SG_CONFIG {
            return hd_inv(75);       // ConfigurableAccountError::InvalidSignatureContext
        }
        if hd_kc_version_bad() {
            return hd_inv(23);
        }
        au_gas = au_gas + gp(GP_AUTH_EMPTY) + hd_prim_sig_gas();
        if sg_user != 0 {
            au_gas = au_gas + HD_KC_GAS;
        }
        if gas_tempo >= Fork.T1 && pv[fld(au, 2)] == 0 {
            au_gas = au_gas + gp(GP_NEW_ACCOUNT);
        }
        ai0 = ai0 + 1;
    }
    let cok = hd_chain_ok(s, env);
    if cok == 0 {
        return hd_inv(20);
    }
    let ka = fld(s, T_KEYAUTH);
    let has_ka = pp[ka] != 0;
    let gl: Gas = pv[fld(s, 3)];
    let prio = hd_xw(0);
    let maxf: PriceW = hd_xw(1);
    let price: PriceW = hd_xw(2);
    na_span(prio, fld(s, 1));
    na_span(maxf, fld(s, 2));
    let bf = hd_xw(3);
    w_set64(bf, load64(env + BE_BASE_FEE));
    if w_gt(prio, maxf) || (w_lt(maxf, bf) && hd_rpc == 0) {
        return hd_inv(1);
    }
    w_add(price, bf, prio);
    if w_lt(maxf, price) {
        w_copy(price, maxf);
    }
    hd_gprice = price;
    if gl > load64(env + BE_GAS_LIMIT) && hd_rpc == 0 {
        return hd_inv(2);
    }
    // validate_tx_gas_limit_cap (handler.rs:1465): the fork's per-tx cap
    if hd_rpc == 0 && gp(GP_TX_GAS_CAP) != 0 && gl > gp(GP_TX_GAS_CAP) {
        return hd_inv(21);
    }
    let nk = fld(s, 6);
    let nkw = hd_xw(4);
    na_span(nkw, nk);
    // The scratch word does not last the transaction (the fee transfer and
    // the calls reach hd_kc_spend, which reuses hd_xw(4)): whether this is
    // the protocol nonce is kept for burn_create_nonce_on_failure.
    let nk_zero = w_is_zero(nkw);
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
    if load64(nkw) == TP_MAX && load64(nkw + 8) == TP_MAX && load64(nkw + 16) == TP_MAX && load64(nkw + 24) == TP_MAX && gas_tempo >= Fork.T1 {
        expiring = 1;
    }
    if expiring == 1 && gas_tempo < Fork.T12 && nonce != 0 {
        return hd_inv(5);
    }
    // calls
    hd_calls_of(tx);
    let n = hd_ncalls;
    if n == 0 {
        return hd_inv(6);
    }
    if pl[fld(s, 4)] > HD_MAXC {
        // Rust has no consensus cap on calls (the pool takes at most 32);
        // past HD_MAXC tl would drop the rest, so it stops instead
        hd_aa_unsup = 31;
        return IF_UNAVAILABLE;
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
            if nau != 0 {
                return hd_inv(76);  // validate_calls: no CREATE with an authorization list
            }
            if hd_clen[k] > gp(GP_MAX_INITCODE) {
                return hd_inv(22);  // validate_create_initcode (EIP-3860)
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
    let sg = hd_prim_sig_gas();
    if sg_prim == SG_CONFIG {
        if gas_tempo < Fork.T14 {
            return hd_inv(71);       // ConfigurableAccountError::UnsupportedContext
        }
        // TempoSignature::ConfigurableAccount, or a keychain signature by a
        // configurable delegate (TIP-1111): the owner quorum's verification
        // gas past the base 21k's one secp256k1 check
        if sg_user != 0 {
            hd_ca_kc = sg_ca;
        } else {
            hd_ca_sig = sg_ca;
            hd_ca_outer = po[fld(sg_ca, 0)];
        }
        sg = ca_sig_vgas(sg_ca) - 3000;
    }
    let keychain = sg_user != 0;
    if hd_kc_version_bad() {
        return hd_inv(23);
    }
    // T3+: an access key may not CREATE in the first call (handler.rs:1429)
    if gas_tempo >= Fork.T3 && keychain && hd_cto[0] == 0 {
        return hd_inv(24);
    }
    let otype = sg_prim;             // the tx's (inner) signature type
    if otype == SG_CONFIG {
        otype = 3;                   // SignatureType::ConfigurableAccount
    }
    if keychain {
        sg = sg + HD_KC_GAS;
        hd_nkc = hd_nkc + 1;
        let hk = hd_hx_rec(tx);
        if hk != 0 && load8(hk) == 0 {
            hd_copy(hd_kid, hk + 1, 20);
            hd_hx_hit = hd_hx_hit + 1;
        } else {
            if recover_sender(tx, hd_b + 448) != 0 {
                return hd_inv(30);
            }
            hd_copy(hd_kid, sh_buf + 64, 20);
        }
        hd_kc_on = 1;
    }
    // key authorization: validated statelessly, its gas is intrinsic
    let ka_gas: Gas = 0;
    let same_tx = 0;
    if has_ka {
        let kr = hd_ka_check(ka, sender, load64(env + BE_CHAIN_ID));   // the host's chain (handler.rs:573)
        if kr != IF_OK {
            return kr;
        }
        ka_gas = hd_ka_gas;
        hd_ka_deleg = 0;
        // validate_key_authorization (handler.rs), the access-key parts
        if keychain {
            if hd_eq(hd_ka_kid, hd_kid, 20) {
                if gas_tempo >= Fork.T3 && pv[fld(fld(ka, 0), 1)] != otype {
                    return hd_inv(55);   // key_type does not match the keychain signature type
                }
                if gas_tempo >= Fork.T6 && hd_ka_root == 0 {
                    return hd_inv(56);   // admin-signed: the tx key must be the signer
                }
                same_tx = 1;             // the key exists only after authorization
                hd_kc_on = 0;
            } else {
                if gas_tempo < Fork.T6 {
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
    let intr = tp_aa_intrinsic(sg, hd_ctw, hd_ccr, hd_cd, hd_cl, n, nal, nkeys, au_gas);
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
    } else if gas_tempo >= Fork.T1 && nonce == 0 {
        ng = HD_NEW_ACCT;
    } else if w_is_zero(nkw) == 0 {
        if nonce == 0 {
            ng = 2100 + 20000;
        } else {
            ng = 2100 + 2900;
        }
        if gas_tempo >= Fork.T2 {
            ng = ng + 200;
        }
    }
    intr = intr + ng + ka_gas;
    if gl < intr || gl < floor {
        hd_intr_req = intr;
        if gl >= intr {
            hd_intr_req = floor;
        }
        return hd_inv(10);
    }
    // fee payer
    hd_copy(hd_fee_payer, sender, 20);
    if pp[fld(s, T_FEE_PAYER)] != 0 {
        let hf = hd_hx_rec(tx);
        if hf != 0 && load8(hf + 21) == 0 {
            hd_copy(hd_fee_payer, hf + 22, 20);
            hd_hx_hit = hd_hx_hit + 1;
        } else {
            let h = hd_xw(5);
            tx_fee_payer_hash(tx, sender, h);
            if secp256k1_recover(h, sh_recid, sh_r, sh_s, hd_fee_payer) != 0 {
                return hd_inv(11);
            }
        }
        if gas_tempo >= Fork.T2 && hd_eq(hd_fee_payer, sender, 20) {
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
            hd_intr_req = intr;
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
            let e = sx_sfind(0, ai, kw, 1);
            if e == 0 {
                rt_fatal(95); return 0;
            }
            if e > SX_MAXS {
                rt_fatal(95); return 0;
            }
            sx_warm_slot(e - 1);
            q = q + 1;
        }
        k = k + 1;
    }
    // T14 validate_state (configurable_account/mod.rs:171) runs after the
    // warm set above and before the beneficiary is warm: root-key retirement
    // and the role / granted-key account access gas, part of intrinsic gas.
    if gas_tempo >= Fork.T14 {
        // validate_configurable_roles: a keychain tx's registered sender
        // must carry the marker; the outer configurable role is checked
        // against its account's state and pays for its registration
        if keychain && tp_reg[si] && (sx_clen[si] != 1 || load8(sx_code[si]) != 0xef) {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(72);       // ConfigurableAccountError::InvalidAccount
        }
        let paid = 0;
        if w_is_zero(nkw) && nonce == 0 {
            paid = 1;                // the nonce-zero NewAccountCost
        }
        if w_is_zero(nkw) == 0 && load8(hd_ccr) == 1 && sx_nonce[si] == 0 {
            paid = 1;                // the first-call CREATE charge
        }
        hd_rk_init();
        // the roles in order: the outer configurable signature or the
        // keychain's configurable delegate, then a configurable-signed grant
        let oc = hd_ca_kc;
        if hd_ca_outer != 0 {
            oc = hd_ca_sig;
        }
        let ri = 0;
        while ri < 2 fuel 2 {
            let rc = oc;
            if ri == 1 {
                rc = hd_ka_ca;
            }
            if rc != 0 {
                let cg = hd_ca_role(rc, si, paid);
                if cg == TP_MAX {
                    jr_revert(0);
                    sx_tx_end();
                    return hd_inv(73);   // InvalidAccount / ConfigurationCommitmentMismatch
                }
                intr = intr + cg;
            }
            ri = ri + 1;
        }
        if keychain == 0 && hd_ca_outer == 0 && tp_root_key_retired(si) {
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
            hd_intr_req = intr;
            jr_revert(0);
            sx_tx_end();
            return hd_inv(10);
        }
    }
    sx_warm_acct(sx_slot(ev_env + 32 * ENV_COINBASE));
    hd_kc_transient(sender);
    // seed_upgrade_authority: the outer configurable signature's account is
    // the directly authorized one; only a bare primitive signature may
    // migrate its sender, and not in a transaction with an authorization list.
    if nau != 0 {
        ca_seed(sender, hd_ca_outer, CA_ELIG_AUTHLIST);
    } else if hd_ca_outer != 0 {
        ca_seed(sender, hd_ca_outer, CA_ELIG_NOT_ROOT);
    } else if keychain {
        ca_seed(sender, 0, CA_ELIG_NOT_ROOT);
    } else {
        ca_seed(sender, 0, CA_ELIG_ROOT);
    }
    // fee token
    let maxw: AmountW = hd_xw(16);
    hd_spend(maxw, gl, maxf);
    if hd_rpc == 1 {
        hd_rpc_mw_once();
        w_copy(hd_rpc_mw, maxw);
    }
    if hd_resolve_token(tx, sender, maxw) != IF_OK {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(13);
    }
    hd_fc_ty = TxType.Tempo;
    if hd_fee_check(maxw) != IF_OK {
        jr_revert(0);
        sx_tx_end();
        return hd_inv(31);
    }
    if hd_rpc == 1 {
        // simulation (FEE_CHARGE off): resolve_fee_context's own reads of
        // the fee token, which collect_fee would otherwise make
        hd_rpc_mw_once();
        w_copy(hd_rpc_mw, maxw);
        if w_is_zero(maxw) == 0 {
            let ck = hd_xw(14);
            hd_zero(ck, 32);
            store8(ck + 31, HD_T20_CURRENCY);
            hd_sload(hd_fee_token, ck, hd_xw(15));
        }
        hd_balance(hd_fee_token, hd_fee_payer, hd_xw(15));
    }
    // apply_nonce: from T14 a registered configurable sender carries the
    // [0xef] marker and may still send owner- or keychain-signed txs
    let ca_sender = gas_tempo >= Fork.T14 && (hd_ca_outer != 0 || keychain) && tp_reg[si] && sx_clen[si] == 1 && load8(sx_code[si]) == 0xef;
    if sx_clen[si] != 0 && ev_delegate(si) == 0 && ca_sender == 0 && hd_rpc == 0 {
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
        if nonce == 18446744073709551615 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(25);       // NonceOverflowInTransaction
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
        if gas_tempo >= Fork.T1B {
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
        // The checked program's increment_nonce: NonceOverflow at 2^64 - 1
        // (the key is nonzero here, so not InvalidNonceKey).
        hd_ln_init();
        hd_zero(hd_ln, 12);
        hd_copy(hd_ln + 12, sender, 20);
        w_from_be(hd_la, hd_ln, 0, 32);
        w_from_be(hd_la + 32, kb, 0, 32);
        if tlg_nonce_increment_nonce(hd_la) != 0 {
            jr_revert(0);
            sx_tx_end();
            return hd_inv(25);       // NonceOverflowInTransaction
        }
        hd_u64_32(v, nonce + 1);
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
    let coll: AmountW = hd_xw(21);
    hd_spend(coll, gl, price);
    if hd_rpc == 1 {
        w_zero(coll);
    }
    if hd_aa_collect(cok, coll) != 0 {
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
            let ke = sx_sfind(1, kai, kk, 1);
            if ke == 0 {
                rt_fatal(95); return 0;
            }
            if ke > SX_MAXT {
                rt_fatal(95); return 0;
            }
            sx_t_write(ke - 1, kv);
            if w_is_zero(coll) == 0 && hd_eq(hd_fee_payer, sender, 20) {
                if hd_kc_spend(sender, hd_fee_token, coll) != 0 {
                    jr_revert(0);
                    sx_tx_end();
                    return hd_inv(47);
                }
            }
        }
    }
    if hd_vonly == 1 {
        jr_revert(0);
        sx_tx_end();
        return IF_OK;
    }
    // apply_authorization_list: after the key authorization, before the
    // commitments and the batch; its refund joins the batch's (record_refund)
    let au_rf = 0;
    if nau != 0 {
        au_rf = hd_auth_apply(auths, sender);
    }
    // register_commitments: an unregistered signing account gets its
    // initial commitment and marker, outside the batch checkpoint
    let rr = 0;
    while rr < hd_cr_n fuel 2 {
        let rs = hd_cr_s[rr];
        if tp_reg[rs] == 0 {
            ca_commit_ok(ca_sig_load(hd_cr_c[rr]), tp_cc_ptr(rs));
            ca_register(hd_cr_c[rr], rs);
        }
        rr = rr + 1;
    }
    // execute_batch: one checkpoint over all calls; any failure reverts all
    let snap = jr_n;
    let remaining = gl - intr;
    let st = EV_OK;
    if keychain && gas_tempo >= Fork.T3 {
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
    if tr_on == 1 && st == EV_OK {
        // tempo's handler runs the calls one level below the transaction,
        // so tracers nest them under one root (handler.rs execute_batch)
        tr_enter(TraceKind.Call, acct_addr(si), zero, 0, 0, 0, remaining);   // exec/trace.tl
        tr_batch = 1;
    }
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
                st = ev_do_create(EV_REC, si, t, zero, d, dl, remaining, 0);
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
            if tr_on == 1 {
                tr_enter(TraceKind.Call, acct_addr(si), acct_addr(t), zero, d, dl, remaining);
                if pre {
                    tr_mark_pre();
                }
                ev_r_len = 0;
            }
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
                    st = ev_exec_frame(EV_REC, sx_code[codei], sx_clen[codei], t, si, zero, d, dl, 0, remaining, 0);
                }
            }
            if tr_on == 1 {
                tr_exit(st, ev_r_gas, ev_r_out, ev_r_len);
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
            if nk_zero && load8(hd_ccr) == 1 {
                sx_set_nonce(si, sx_nonce[si] + 1);   // burn_create_nonce_on_failure
                sx_make_live(si);
            }
        }
        k = k + 1;
    }
    if tr_on == 1 && tr_batch == 1 {
        tr_exit(EV_OK, remaining, 0, 0);
    }
    tz_status = st;
    hd_aa_out = ev_r_out;            // the last call's output (eth_call answers it)
    hd_aa_outn = ev_r_len;
    tp_settle_credits(st == EV_OK);
    let used: Gas = gl - remaining;
    let rf = sx_refund + au_rf;
    let cap = used / gp(GP_MAX_REFUND_QUOTIENT);
    if slt(rf, 0) {
        rf = cap;                    // config.rs:255 net-negative refund -> full cap
    }
    if rf > cap {
        rf = cap;
    }
    tz_refund = rf;
    used = used - rf;
    if used < floor {
        used = floor;
    }
    let actual: AmountW = hd_xw(5);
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
var hd_intr_req: u64;    // hd_inv(10): the intrinsic gas it needed (node/rpc_pool.tl)
// T14 validate_root_keys + granted_key_access_gas (configurable_account/
// mod.rs:414-489), after the tx warm set and before the beneficiary's: the
// key-authorization signer, the fee payer (sponsored) and the access key
// (keychain) are each loaded and warmed, and each distinct non-caller one
// pays an account access (tempo.tl tp_root_key_gas); then the granted key,
// unless it is the caller or already charged. TP_MAX: a role's root key is
// retired (tx invalid). Configurable signers and delegates are not checked:
// their accounts (hd_ca_role) only count as charged.
var hd_rk_w: u64;        // 8 words: the role accounts so far
var hd_rk_n: u64;
var hd_cr_c: [u64; 2];   // the configurable roles (S_CA_SIG slots) for register_commitments
var hd_cr_s: [u64; 2];   //   and their account slots
var hd_cr_n: u64;

@total @once fn hd_rk_init() -> u64 {
    if hd_rk_w == 0 {
        hd_rk_w = nd_alloc(32 * 8);
    }
    hd_rk_n = 0;
    hd_cr_n = 0;
    return 0;
}

fn hd_rk_seen(w: u64) -> u64 {
    let j = 0;
    while j < hd_rk_n fuel 8 {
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

// One configurable role of validate_configurable_roles (mod.rs:315): the
// signing account of S_CA_SIG c loaded and warmed, its code and witness
// checked and its registration priced (ca_role_gas; the sender's creation
// is paid only when the role account is the caller), plus one account
// access when it is not the caller; an account already charged pays only
// its derivation again. TP_MAX: invalid.
fn hd_ca_role(c: u64, si: u64, paid: u64) -> u64 {
    let w = hd_rk_w + 32 * hd_rk_n;
    w_from_be(w, po[fld(c, 0)], 0, 20);
    let ri = sx_slot(w);
    let seen = hd_rk_seen(w);
    let cold = sx_warm_acct(ri);
    let p = 0;
    if ri == si {
        p = paid;
    }
    let g = ca_role_gas(c, ri, p);
    if g == TP_MAX {
        return TP_MAX;
    }
    hd_rk_n = hd_rk_n + 1;
    hd_cr_c[hd_cr_n] = c;
    hd_cr_s[hd_cr_n] = ri;
    hd_cr_n = hd_cr_n + 1;
    if seen {
        if ca_reg == 1 {
            return ca_kgas(34 + 32 + 2 + 21 * ca_sn);
        }
        return 0;
    }
    if ri != si {
        if cold {
            g = g + gp(GP_COLD_ACCOUNT);
        } else {
            g = g + gp(GP_WARM);
        }
    }
    return g;
}

// After the configurable roles (hd_ca_role): their accounts count as charged.
fn hd_t14_roles(si: u64, keychain: u64, has_ka: u64, sponsored: u64) -> u64 {
    let g = 0;
    let r = 0;
    if has_ka && hd_ka_ca == 0 {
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
    if keychain && hd_ca_kc == 0 {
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
        hd_dbg = wadd(hd_dbg, 1);
        put(73); put(78); put(86); put(32); put_num(k); put(32);
        hd_phex(hd_fee_payer, 20); put(32); hd_phex(hd_fee_token, 20); put(10);
    }
    return IF_INVALID;
}

@total @span(a, n) @pre(n <= 64) fn hd_phex(a: u64, n: u64) -> u64 {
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
var hd_sc_gas: Gas;      // gas the walk used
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
@total fn hd_add32(d32: u64, a32: u64, k: u64) -> u64 {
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

@once fn hd_kc_init() -> u64 {
    if hd_kc_topic != 0 {
        return 0;
    }
    hd_kc_topic = nd_alloc(32);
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
    let e = sx_sfind(1, ai, kw, 1);
    if e == 0 {
        rt_fatal(95); return 0;
    }
    if e > SX_MAXT {
        rt_fatal(95); return 0;
    }
    sx_t_write(e - 1, vw);
    if hd_kc_on == 1 {
        w_set64(kw, HD_KC_TKEY);
        w_from_be(vw, hd_kid, 0, 20);
        let e2 = sx_sfind(1, ai, kw, 1);
        if e2 == 0 {
            rt_fatal(95); return 0;
        }
        if e2 > SX_MAXT {
            rt_fatal(95); return 0;
        }
        sx_t_write(e2 - 1, vw);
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
    if (has_ka || gas_tempo >= Fork.T1) && load8(v + 31) != otype {
        // accepts_signature_type: a primitive key also takes its migrated
        // delegate's owner quorum (a nonzero commitment, read now; T14)
        let kw = hd_xw(9);
        w_from_be(kw, hd_kid, 0, 20);
        if otype != 3 || load8(v + 31) == 3 || tp_root_key_retired(sx_slot(kw)) == 0 {
            return 63;               // SignatureTypeMismatch
        }
    }
    if has_ka {
        let adm = load8(v + 20) != 0;
        if gas_tempo >= Fork.T14 {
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

@total @span(p, 32) fn hd_is_max32(p: u64) -> u64 {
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
fn hd_kc_spend(sender20: Addr20, token20: Addr20, amount: AmountW) -> u64 {
    hd_kc_init();
    let st = hd_xw(8);
    if hd_kc_row(sender20, token20, st) == 0 {
        return 0;
    }
    let rem = hd_xw(7);
    hd_sload(hd_a_kc, st, rem);
    if gas_tempo < Fork.T3 {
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
        if gas_tempo >= Fork.T7 && hd_is_max32(rem) {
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
    if periodic && gas_tempo >= Fork.T7 && w_is_zero(rw) {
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

fn hd_kc_refund(sender20: Addr20, token20: Addr20, amount: AmountW) -> u64 {
    if gas_tempo < Fork.T1C || w_is_zero(amount) {
        return 0;
    }
    let st = hd_xw(8);
    if hd_kc_row(sender20, token20, st) == 0 {
        return 0;
    }
    let rem = hd_xw(7);
    hd_sload(hd_a_kc, st, rem);
    if gas_tempo < Fork.T3 {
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
    if gas_tempo >= Fork.T7 && periodic && hd_is_max32(rem) {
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

@once fn hd_rww(k: u64) -> u64 {
    if hd_rw == 0 {
        hd_rw = nd_alloc(32 * 16);
    }
    return hd_rw + 32 * k;
}

// k32 = base32 + i
@total fn hd_rw_add(k32: u64, base32: u64, i: u64) -> u64 {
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
fn hd_rw_opted(tok: Addr20, amount: AmountW, add: u64) -> u64 {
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
fn hd_rw_fee(tok: Addr20, holder20: Addr20, amount: AmountW, add: u64) -> u64 {
    if gas_tempo >= Fork.T8 {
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
// Also modelled from T14: ConfigurableAccount key types (TIP-1111 delegate
// grants) and configurable-signed authorizations (the grant role, checked in
// validate_state), and call-scope rows already in storage (set.rs). Not
// modelled (IF_UNAVAILABLE, hd_aa_unsup 26, 29): a crypto hook missing from
// the build, a stored set past HD_SET_CAP elements or a full bytes4 vector.

var hd_kab: u64;         // 40 scratch 32-byte buffers
var hd_kaw: u64;         // 4 scratch words
var hd_ka_gas: Gas;      // intrinsic gas of the last checked authorization
var hd_ka_kid: u64;      // its key id (20 bytes)
var hd_ka_root: u64;     // 1: signed by the sender (root), 0: by an admin key (T6)
var hd_ka_signer: u64;   // 20: the account that signed it
var hd_ka_sigty: u64;    // its signature type (0 secp256k1, 1 P256, 2 WebAuthn)
var hd_ka_deleg: u64;    // 1: admin-signed authorization used by its signer's tx (T6)
var hd_ka_topic: u64;    // KeyAuthorized(address,address,uint8,uint64)

@once fn hd_ka_init() -> u64 {
    if hd_kab != 0 {
        return 0;
    }
    hd_kab = nd_alloc(32 * 40);
    hd_kaw = nd_alloc(32 * 4);
    hd_ka_kid = nd_alloc(32);
    hd_ka_signer = nd_alloc(32);
    hd_ka_topic = nd_alloc(32);
    hd_put64be(hd_ka_topic, 0x7c46af0758d3eca5);
    hd_put64be(hd_ka_topic + 8, 0xe8195833bff1e515);
    hd_put64be(hd_ka_topic + 16, 0x3f6249fc0f2968a8);
    hd_put64be(hd_ka_topic + 24, 0x78fd28544315a03c);
    return 0;
}

@trusted("word k of hd_kab, its init: arena_alloc(32 * 40); k <= 39; before the init hd_kab is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 39) fn hd_kb(k: u64) -> u64 {
    return hd_kab + 32 * k;
}

// d32 = a32 + k (256-bit, big-endian).
@total fn hd_ka_add(d32: u64, a32: u64, k: u64) -> u64 {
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
    if gas_tempo >= Fork.T4 {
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
    if cid != chain && (cid != 0 || gas_tempo >= Fork.T1C) {
        return hd_inv(40);
    }
    if pv[fld(a, 1)] > 3 || (pv[fld(a, 1)] == 3 && gas_tempo < Fork.T14) {
        return hd_inv(50);           // UnsupportedContext / InvalidSignatureType
    }
    hd_copy(hd_ka_kid, po[fld(a, 2)], 20);
    if hd_iszero(hd_ka_kid, 20) {
        return hd_inv(41);           // ZeroPublicKey
    }
    let wit = hd_ka_has(a, 6);
    if wit && gas_tempo < Fork.T5 {
        return hd_inv(48);
    }
    let adm = hd_ka_has(a, 7);
    if adm {
        if gas_tempo < Fork.T6 || hd_ka_has(a, 3) || hd_ka_has(a, 4) || hd_ka_has(a, 5) || hd_eq(hd_ka_kid, sender, 20) {
            return hd_inv(49);
        }
        if gas_tempo >= Fork.T14 {
            return hd_inv(51);       // TIP-1137 authorize_admin_key: InvalidKeyId
        }
    }
    let acct = fld(a, 8);
    let has_acct = hd_ka_has(a, 8);
    if has_acct {
        if gas_tempo < Fork.T6 {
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
    hd_ka_sigty = sg_prim;
    let sg = 3000;
    if sg_prim == SG_CONFIG {
        // a configurable account's owner quorum (T14): its full
        // verification gas; the grant role is checked in validate_state
        if gas_tempo < Fork.T14 {
            return hd_inv(71);       // ConfigurableAccountError::UnsupportedContext
        }
        hd_ka_ca = sg_ca;
        hd_ka_sigty = 3;
        sg = ca_sig_vgas(sg_ca);
    } else if sg_prim == SG_P256 {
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
        if gas_tempo < Fork.T6 {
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
            if hd_ka_has(fld(lim, j), 2) && gas_tempo < Fork.T3 {
                return hd_inv(45);
            }
            j = j + 1;
        }
    }
    let calls = hd_ka_optf(a, 5);
    if calls != 0 && gas_tempo < Fork.T3 {
        return hd_inv(46);
    }
    if gas_tempo >= Fork.T1B {
        let sload = gp(GP_COLD_SLOAD);
        let slots = nlim;
        if gas_tempo >= Fork.T3 {
            slots = nlim * 2;
        }
        let ns = 1 + slots;
        let sc = hd_ka_scope_slots(calls);
        if gas_tempo >= Fork.T3 {
            ns = ns + sc;
        }
        let ss = gp(GP_SSTORE_SET) - gp(GP_WARM);   // SstoreSetWithoutLoadCost
        if gas_tempo >= Fork.T7 {
            ss = ss + 245000;        // STORAGE_CREDIT_VALUE
        }
        let g = sg + sload + ss * ns + 2000;
        if wit {
            g = g + sload + 1500;    // KEY_AUTH_EXTRA_EVENT_BUFFER
        }
        if adm && gas_tempo >= Fork.T6 {
            g = g + 1500;
        }
        if gas_tempo >= Fork.T4 {
            g = g + hd_ka_extra;
        }
        hd_ka_gas = g;
    } else {
        hd_ka_gas = 27000 + sg + 22000 * nlim;
        if gas_tempo >= Fork.T1 {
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

// ---- Set (precompiles storage/types/set.rs) for apply_key_authorization,
// unmetered: length slot len32, positions (u32, 1-based) at keccak(el ||
// len32 + 1), values from keccak(len32) (bytes4 eight to a word from the
// right, an address per word). Helpers return 0, 1 (unavailable: a set
// past HD_SET_CAP elements, or a full bytes4 vector, Fatal in the
// reference) or 2 (a length past u32: Panic(UnderOverflow), the key
// authorization fails).
const HD_SET_CAP = 1048576;
var hd_sb: u64;          // 12 scratch words
var hd_sn: u64;          // length of the last hd_set_len

@once fn hd_sw(k: u64) -> u64 {
    if hd_sb == 0 {
        hd_sb = nd_alloc(32 * 12);
    }
    return hd_sb + 32 * k;
}

// load_checked_len into hd_sn: 0, or 1 + the helper code above.
fn hd_set_len(len32: u64) -> u64 {
    let v = hd_sw(0);
    hd_sload(hd_a_kc, len32, v);
    if hd_iszero(v, 28) == 0 {
        return 3;
    }
    hd_sn = hd_be64(v);
    if hd_sn > HD_SET_CAP {
        return 2;
    }
    return 0;
}

fn hd_set_get(len32: u64, i: u64, klen: u64, out: u64) -> u64 {
    let d = hd_sw(1);
    keccak256(len32, 32, d);
    let es = hd_sw(2);
    let v = hd_sw(3);
    if klen == 4 {
        hd_ka_add(es, d, i / 8);
        hd_sload(hd_a_kc, es, v);
        hd_copy(out, v + 28 - (i % 8) * 4, 4);
        return 0;
    }
    hd_ka_add(es, d, i);
    hd_sload(hd_a_kc, es, v);
    hd_copy(out, v + 12, 20);
    return 0;
}

// SetHandler::delete: every position cleared, the length zeroed, the value
// slots zeroed.
fn hd_set_del(len32: u64, klen: u64) -> u64 {
    let r = hd_set_len(len32);
    if r != 0 {
        return r - 1;
    }
    let n = hd_sn;
    let p1 = hd_sw(4);
    hd_ka_add(p1, len32, 1);
    let e = hd_sw(5);
    let ps = hd_sw(6);
    let z = hd_sw(7);
    hd_zero(z, 32);
    let i = 0;
    while i < n fuel HD_SET_CAP {
        hd_set_get(len32, i, klen, e);
        hd_map2(ps, e, klen, p1);
        hd_sstore(hd_a_kc, ps, z);
        i = i + 1;
    }
    hd_sstore(hd_a_kc, len32, z);
    let slots = n;
    if klen == 4 {
        slots = (n + 7) / 8;
    }
    let d = hd_sw(8);
    keccak256(len32, 32, d);
    let es = hd_sw(9);
    i = 0;
    while i < slots fuel HD_SET_CAP {
        hd_ka_add(es, d, i);
        hd_sstore(hd_a_kc, es, z);
        i = i + 1;
    }
    return 0;
}

// clear_target_selectors(target) under key_scopes base32: each stored
// selector's recipients deleted, then the selectors set.
fn hd_clear_target(base32: u64, t20: u64) -> u64 {
    let t3 = hd_sw(10);
    hd_ka_add(t3, base32, 3);
    let ts = hd_kb(37);
    hd_map2(ts, t20, 20, t3);
    let r = hd_set_len(ts);
    if r != 0 {
        return r - 1;
    }
    let n = hd_sn;
    let ts2 = hd_kb(38);
    hd_ka_add(ts2, ts, 2);
    let sel = hd_sw(11);
    let ss = hd_kb(29);
    let i = 0;
    while i < n fuel HD_SET_CAP {
        hd_set_get(ts, i, 4, sel);
        hd_map2(ss, sel, 4, ts2);
        r = hd_set_del(ss, 20);
        if r != 0 {
            return r;
        }
        i = i + 1;
    }
    return hd_set_del(ts, 4);
}

// Set::insert(el): nothing when present, else its position and a push.
fn hd_set_ins(len32: u64, el: u64, klen: u64) -> u64 {
    let p1 = hd_sw(4);
    hd_ka_add(p1, len32, 1);
    let ps = hd_sw(6);
    hd_map2(ps, el, klen, p1);
    let v = hd_sw(5);
    hd_sload(hd_a_kc, ps, v);
    if hd_iszero(v, 32) == 0 {
        return 0;
    }
    let r = hd_set_len(len32);
    if r == 3 {
        return 2;
    }
    let len = hd_sn;
    if len == 0xffffffff {
        return 2;                    // checked_position
    }
    if klen <= 16 && len >= 0xffffffff / klen {
        return 1;                    // Fatal: Vec is at max capacity
    }
    hd_ka_store_u64(ps, len + 1);
    let d = hd_sw(1);
    keccak256(len32, 32, d);
    let es = hd_sw(2);
    if klen <= 16 {
        let per = 32 / klen;
        hd_ka_add(es, d, len / per);
        let w = hd_sw(3);
        hd_sload(hd_a_kc, es, w);
        let off = (len % per) * klen;
        hd_copy(w + 32 - off - klen, el, klen);
        hd_sstore(hd_a_kc, es, w);
    } else {
        hd_ka_add(es, d, len);
        hd_ka_store_addr(es, el);
    }
    hd_ka_store_u64(len32, len + 1);
    return 0;
}

// Set::write(recipients rl): the old values' positions cleared, the new
// values and positions, the length, then the stale tail cleared.
fn hd_set_write(len32: u64, rl: u64) -> u64 {
    let r = hd_set_len(len32);
    if r != 0 {
        return r - 1;
    }
    let old = hd_sn;
    let p1 = hd_sw(4);
    hd_ka_add(p1, len32, 1);
    let e = hd_sw(5);
    let ps = hd_sw(6);
    let z = hd_sw(7);
    hd_zero(z, 32);
    let i = 0;
    while i < old fuel HD_SET_CAP {
        hd_set_get(len32, i, 20, e);
        hd_map2(ps, e, 20, p1);
        hd_sstore(hd_a_kc, ps, z);
        i = i + 1;
    }
    let d = hd_sw(8);
    keccak256(len32, 32, d);
    let es = hd_sw(9);
    let n = pl[rl];
    i = 0;
    while i < n fuel 65536 {
        let el = po[fld(rl, i)];
        hd_map2(ps, el, 20, p1);
        hd_ka_store_u64(ps, i + 1);
        hd_ka_add(es, d, i);
        hd_ka_store_addr(es, el);
        i = i + 1;
    }
    hd_ka_store_u64(len32, n);
    i = n;
    while i < old fuel HD_SET_CAP {
        hd_ka_add(es, d, i);
        hd_sstore(hd_a_kc, es, z);
        i = i + 1;
    }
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
    if gas_tempo >= Fork.T14 {
        // with_warm_caller_info: a caller with a commitment carries [0xef]
        let cw = hd_kb(35);
        w_from_be(cw, sender, 0, 20);
        let ci = sx_slot(cw);
        if tp_reg[ci] && (acct_code_len(ci) != 1 || load8(sx_code[ci]) != 0xef) {
            return 2;                // InvalidKeyId
        }
        let kw = hd_kb(36);
        w_from_be(kw, kid, 0, 20);
        let ki = sx_slot(kw);
        if pv[fld(a, 1)] == 3 {
            // TIP-1111 delegate grant: not the caller, a native account,
            // code matching its registration
            kc_init();
            if hd_eq(kid, sender, 20) || tp_valid_native_account(kw, gas_tempo) == 0 || kc_code_ok(ki) == 0 {
                return 2;            // InvalidKeyId
            }
        } else if tp_reg[ki] != 0 {
            return 2;                // retired root: InvalidSignatureType
        }
    }
    if gas_tempo >= Fork.T0 && gas_genesis == 0 && expiry <= now {
        return 2;                    // ExpiryInPast (is_t0(): not under Genesis)
    }
    let old = hd_kb(4);
    hd_sload(hd_a_kc, ks, old);
    if hd_iszero(old + 23, 8) == 0 || load8(old + 21) != 0 {
        return 2;                    // KeyAlreadyExists / KeyAlreadyRevoked
    }
    let lim = hd_ka_optf(a, 4);
    if lim != 0 && gas_tempo >= Fork.T3 {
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
            if gas_tempo >= Fork.T3 {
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
    if gas_tempo >= Fork.T3 && adm == 0 {
        // replace_allowed_calls: key_scopes[lk] = { is_scoped, targets (Set,
        // 2 slots), target_scopes }
        let base = hd_kb(13);
        hd_map(base, lk, 32, 2);
        let tl = hd_kb(14);
        hd_ka_add(tl, base, 1);
        // clear_all_target_scopes: each stored target's tree, then targets
        let r = hd_set_len(tl);
        if r > 1 {
            return r - 1;
        }
        let nt = hd_sn;
        let t0 = hd_kb(15);
        let j0 = 0;
        while j0 < nt fuel HD_SET_CAP {
            hd_set_get(tl, j0, 20, t0);
            r = hd_clear_target(base, t0);
            if r != 0 {
                return r;
            }
            j0 = j0 + 1;
        }
        r = hd_set_del(tl, 20);
        if r != 0 {
            return r;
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
                // upsert_target_scope
                let sc = fld(calls, j2);
                let tgt = po[fld(sc, 0)];
                r = hd_set_ins(tl, tgt, 20);
                if r != 0 {
                    return r;
                }
                r = hd_clear_target(base, tgt);
                if r != 0 {
                    return r;
                }
                let t = hd_kb(17);
                hd_map2(t, tgt, 20, tsb);
                let rules = fld(sc, 1);
                let ssb = hd_kb(19);
                hd_ka_add(ssb, t, 2);
                let k = 0;
                while k < pl[rules] fuel 65536 {
                    let ru = fld(rules, k);
                    let sel = po[fld(ru, 0)];
                    r = hd_set_ins(t, sel, 4);
                    if r != 0 {
                        return r;
                    }
                    let rl = fld(ru, 1);
                    let sv = hd_kb(20);
                    hd_map2(sv, sel, 4, ssb);
                    if pl[rl] != 0 {
                        r = hd_set_write(sv, rl);
                    } else if gas_tempo < Fork.T4 {
                        r = hd_set_del(sv, 20);
                    }
                    if r != 0 {
                        return r;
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

@legacy;
