// SPF zone precompiles: ZoneOutbox (zones crates/precompiles/src/outbox):
// withdrawal requests (TIP-20 transfer_from + burn of amount and fee),
// deposit bounce-backs, fallback recipients, finalizeWithdrawalBatch (the
// withdrawal queue hash over encrypted senders) and the sequencer setters.
// Also the tx context of tx_context.rs (current tx hash and fee payer).
//
// Layout (0x1c00..02): 0 tempo_gas_rate u128 @0, next_withdrawal_index u64
// @16; 1 withdrawal_queue_hash; 2 withdrawal_batch_index u64 @0,
// max_withdrawals_per_block u32 @8, withdrawals_this_block u32 @12,
// current_block_number u64 @16, last_finalized_timestamp u64 @24;
// 3 pending_withdrawals (Vec of 9-slot PendingWithdrawal {token; sender;
// tx_hash; to; amount u128; memo; gas_limit @0 fallback_nonce @8;
// callback_data; reveal_to}); 4 last_fallback_nonce u64;
// 5 fallback_recipients[u64] address.

const ZW_MAXW = 65536;

var zw_w: u64;          // scratch words (32)
var zw_hb: u64;         // hash / encode buffer (8 KB)
var zw_cb: u64;         // callback data buffer (1 KB + pad)
var zw_rv: u64;         // reveal_to buffer
var zw_tab: u64;        // encrypted senders pair table
var zw_txh: u64;        // tx context: hash word
var zw_payer: u64;      // tx context: fee payer word
var zw_has_tx: u64;
var zw_cbl: u64;
var zw_rvl: u64;

fn zw_init() -> u64 {
    zw_w = arena_alloc(32 * 32);
    zw_hb = arena_alloc(8192);
    zw_cb = arena_alloc(2048);
    zw_rv = arena_alloc(2048);
    zw_tab = arena_alloc(16 * ZW_MAXW);
    zw_txh = arena_alloc(32);
    zw_payer = arena_alloc(32);
    return 0;
}

fn zw_tw(k: u64) -> u64 {
    return zw_w + 32 * k;
}

// tx_context.rs: set_current_transaction(tx_hash, fee_payer) / guard drop.
fn zpc_set_tx(tx_hash32: u64, fee_payer20: u64) -> u64 {
    w_from_be(zw_txh, tx_hash32, 0, 32);
    zc_addr_load(zw_payer, fee_payer20);
    zw_has_tx = 1;
    return 0;
}

fn zpc_clear_tx() -> u64 {
    zw_has_tx = 0;
    return 0;
}

fn zw_addr(d: u64) -> u64 {
    return zc_addr3(d, 0x1c000000, 0, 2);
}

fn zw_slot(k: u64) -> u64 {
    let s = zw_tw(31);
    w_set64(s, k);
    return s;
}

fn zw_read_packed(slot: u64, off: u64, size: u64, out: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    return zs_read_packed(a, zw_slot(slot), off, size, out);
}

fn zw_write_packed(slot: u64, off: u64, size: u64, v: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    return zs_write_packed(a, zw_slot(slot), off, size, v);
}

fn zw_load(k: u64, out: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    return zs_sload(a, k, out);
}

fn zw_store(k: u64, v: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    return zs_sstore(a, k, v);
}

fn zw_emit(ntop: u64, d: u64, n: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    return zs_emit(a, ntop, zc_b, d, n);
}

// ensure_sequencer(l1, caller).
fn zw_ensure_sequencer(caller: u64) -> u64 {
    if w_is_zero(caller) {
        return 0;
    }
    let r = zl_has_role(caller, ZPR_SEQUENCER);
    if r != 0 {
        return r;
    }
    if zl_res == 0 {
        return zq_sel(0xbb625871);       // OnlySequencer
    }
    return 0;
}

// Vec length (load_checked_len): u32 range.
fn zw_len(out: u64) -> u64 {
    let v = zw_tw(1);
    let r = zw_load(zw_slot(3), v);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(v, 32) == 0 {
        return zq_overflow();
    }
    store64(out, load64(v));
    return 0;
}

// Base slot of pending_withdrawals[i].
fn zw_elem(d: u64, i: u64) -> u64 {
    zc_data_slot(d, zw_slot(3));
    let o = zw_tw(30);
    w_set64(o, wmul(i, 9));
    return w_add(d, d, o);
}

// The pending withdrawal being built / read: words in zw_tw(10..16), bytes in zw_cb / zw_rv.
//   10 token, 11 sender, 12 tx_hash, 13 to, 14 amount, 15 memo, 16 [gas_limit, fallback_nonce]
fn zw_pw_clear() -> u64 {
    let i = 10;
    while i <= 16 fuel 7 {
        w_zero(zw_tw(i));
        i = i + 1;
    }
    zw_cbl = 0;
    zw_rvl = 0;
    return 0;
}

// enqueue(pending, fee): WithdrawalRequested, push, next index + 1.
fn zw_enqueue(fee: u64) -> u64 {
    let idx = zw_tw(2);
    let r = zw_read_packed(0, 16, 8, idx);
    if r != 0 {
        return r;
    }
    let index = load64(idx);
    // WithdrawalRequested(uint64 indexed withdrawalIndex, address indexed sender, address token,
    //   address to, uint128 amount, uint128 fee, bytes32 memo, uint64 gasLimit, uint64 fallbackNonce,
    //   bytes data, bytes revealTo)
    let tb = zc_b;
    zc_be32c(tb, 0x34ca953f3eed1415, 0x7d2f660c7e92a5bd, 0x9c05be0d61a18883, 0x0f3bf1cb7d094f96);
    let t = zw_tw(3);
    w_set64(t, index);
    w_to_be(tb, 32, t);
    w_to_be(tb, 64, zw_tw(11));
    let d = zw_hb;
    w_to_be(d, 0, zw_tw(10));
    w_to_be(d, 32, zw_tw(13));
    w_to_be(d, 64, zw_tw(14));
    w_to_be(d, 96, fee);
    w_to_be(d, 128, zw_tw(15));
    let g = zw_tw(16);
    w_set64(t, load64(g));
    w_to_be(d, 160, t);
    w_set64(t, load64(g + 8));
    w_to_be(d, 192, t);
    let pos = 288;
    w_set64(t, pos);
    w_to_be(d, 224, t);
    w_set64(t, zw_cbl);
    w_to_be(d, pos, t);
    let pad = (zw_cbl + 31) / 32 * 32;
    zc_bzero(d + pos + 32, pad);
    zc_bcopy(d + pos + 32, zw_cb, zw_cbl);
    pos = pos + 32 + pad;
    w_set64(t, pos);
    w_to_be(d, 256, t);
    w_set64(t, zw_rvl);
    w_to_be(d, pos, t);
    let pad2 = (zw_rvl + 31) / 32 * 32;
    zc_bzero(d + pos + 32, pad2);
    zc_bcopy(d + pos + 32, zw_rv, zw_rvl);
    pos = pos + 32 + pad2;
    let r1 = zw_emit(3, d, pos);
    if r1 != 0 {
        return r1;
    }
    // pending_withdrawals.push(pending)
    let lv = zw_tw(4);
    let r2 = zw_len(lv);
    if r2 != 0 {
        return r2;
    }
    let len = load64(lv);
    if len >= 4294967295 / 9 {
        return zq_fatal_set(80);
    }
    let base = zw_tw(5);
    zw_elem(base, len);
    let a = zw_tw(0);
    zw_addr(a);
    let k = 0;
    while k < 7 fuel 7 {
        let s = zw_tw(6);
        zc_add64(s, base, k);
        let v = zw_tw(7);
        w_copy(v, zw_tw(10 + k));
        if k == 6 {
            w_store4(v, load64(zw_tw(16)), load64(zw_tw(16) + 8), 0, 0);
        }
        if gas_tempo < TEMPO_T4 && k != 2 && k != 5 {
            let tl = zw_tw(8);
            let rl = zs_sload(a, s, tl);
            if rl != 0 {
                return rl;
            }
        }
        let rs = zs_sstore(a, s, v);
        if rs != 0 {
            return rs;
        }
        k = k + 1;
    }
    let s7 = zw_tw(6);
    zc_add64(s7, base, 7);
    let r3 = zs_write_string(a, s7, zw_cb, zw_cbl, 1);
    if r3 != 0 {
        return r3;
    }
    let s8 = zw_tw(6);
    zc_add64(s8, base, 8);
    let r4 = zs_write_string(a, s8, zw_rv, zw_rvl, 1);
    if r4 != 0 {
        return r4;
    }
    let nl = zw_tw(7);
    w_set64(nl, len + 1);
    let r5 = zs_sstore(a, zw_slot(3), nl);
    if r5 != 0 {
        return r5;
    }
    if index == ZC_MAX {
        return zq_overflow();
    }
    let ni = zw_tw(8);
    w_set64(ni, index + 1);
    return zw_write_packed(0, 16, 8, ni);
}

// enqueue_deposit_bounce_back(ZONE_INBOX, token, amount, tempoRefundRecipient).
fn zw_enqueue_bounce_back(tok: u64, amount: u64, recipient: u64) -> u64 {
    zw_pw_clear();
    w_copy(zw_tw(10), tok);
    w_copy(zw_tw(13), recipient);
    w_copy(zw_tw(14), amount);
    let z = zw_tw(9);
    w_zero(z);
    return zw_enqueue(z);
}

// consume_fallback_recipient(ZONE_INBOX, nonce) into out.
fn zw_consume_fallback(nonce: u64, out: u64) -> u64 {
    let k = zw_tw(2);
    w_set64(k, nonce);
    let s = zw_tw(3);
    zc_map64(s, k, 5);
    let r = zw_load(s, out);
    if r != 0 {
        return r;
    }
    store64(out + 24, 0);
    store64(out + 16, load64(out + 16) & 0xffffffff);
    if w_is_zero(out) {
        return zq_sel(0xc29f0c71);       // InvalidFallbackRecipient
    }
    let z = zw_tw(4);
    w_zero(z);
    let s2 = zw_tw(3);
    zc_map64(s2, k, 5);
    return zw_store(s2, z);
}

// validate_withdrawal_policy(l1, token, to, gas_limit).
fn zw_validate_policy(tok: u64, to: u64, gas_limit: u64) -> u64 {
    let s = zw_tw(20);
    zc_map64(s, tok, 6);
    let v = zw_tw(21);
    let r = zl_portal_read(s, v);
    if r != 0 {
        return r;
    }
    if (load64(v) & 255) == 0 {
        return zq_sel(0x3f9f188e);       // TokenNotEnabled
    }
    let r1 = zl_portal_slot(25, v);
    if r1 != 0 {
        return r1;
    }
    let pe = zw_tw(22);
    zc_extract(pe, v, 8, 8);
    if zc_timestamp() < load64(pe) {
        return zq_sel(0xc362a96f);       // PortalIsPaused
    }
    let r2 = zl_portal_slot(21, v);
    if r2 != 0 {
        return r2;
    }
    let acc = (load64(v) & 255) != 0;
    let r3 = zl_portal_slot(21, v);
    if r3 != 0 {
        return r3;
    }
    let gw = ((load64(v) >> 8) & 255) != 0;
    if gas_limit == 0 {
        if acc == 0 && gw == 0 {
            return 0;
        }
        if gw {
            let r4 = zl_has_role(to, ZPR_CALLBACK_GATEWAY);
            if r4 != 0 {
                return r4;
            }
            if zl_res {
                return zq_sel(0xf279b296);   // InvalidCallbackTarget
            }
        }
        if acc {
            let r5 = zl_has_role(to, ZPR_ACCOUNT);
            if r5 != 0 {
                return r5;
            }
            if zl_res == 0 {
                zq_sel(0xedd9a13e);      // AccountNotAllowed(to)
                return zq_arg(to);
            }
        }
    } else if gw {
        let r6 = zl_has_role(to, ZPR_CALLBACK_GATEWAY);
        if r6 != 0 {
            return r6;
        }
        if zl_res == 0 {
            return zq_sel(0xf279b296);
        }
    }
    return 0;
}

// enforce_withdrawal_block_cap.
fn zw_block_cap() -> u64 {
    let mx = zw_tw(20);
    let r = zw_read_packed(2, 8, 4, mx);
    if r != 0 {
        return r;
    }
    let max = load64(mx);
    if max == 0 {
        return 0;
    }
    let bn = zc_block_number();
    let cb = zw_tw(21);
    let r1 = zw_read_packed(2, 16, 8, cb);
    if r1 != 0 {
        return r1;
    }
    if bn != load64(cb) {
        w_set64(cb, bn);
        let r2 = zw_write_packed(2, 16, 8, cb);
        if r2 != 0 {
            return r2;
        }
        let z = zw_tw(22);
        w_zero(z);
        let r3 = zw_write_packed(2, 12, 4, z);
        if r3 != 0 {
            return r3;
        }
    }
    let wt = zw_tw(22);
    let r4 = zw_read_packed(2, 12, 4, wt);
    if r4 != 0 {
        return r4;
    }
    let w = load64(wt);
    if w >= max {
        return zq_sel(0x2495690a);       // TooManyWithdrawalsThisBlock
    }
    if w == 4294967295 {
        return zq_overflow();
    }
    w_set64(wt, w + 1);
    return zw_write_packed(2, 12, 4, wt);
}

// calculate_fee_unchecked(gas_limit) into out (u128): (50000 + gas_limit) * tempo_gas_rate.
fn zw_fee(gas_limit: u64, out: u64) -> u64 {
    let rate = zw_tw(23);
    let r = zw_read_packed(0, 0, 16, rate);
    if r != 0 {
        return r;
    }
    let g = zw_tw(24);
    w_set64(g, 50000);
    zc_add64(g, g, gas_limit);
    w_mul(out, g, rate);
    if zc_fits_bits(out, 128) == 0 || (w_is_zero(rate) == 0 && zw_mul_overflows(g, rate)) {
        return zq_overflow();
    }
    return 0;
}

// 1 when the 256-bit product of two values < 2^128 would exceed 2^128 (checked by the result fit above).
fn zw_mul_overflows(a: u64, b: u64) -> u64 {
    return 0;
}

// transfer_and_burn(token, owner, amount).
fn zw_transfer_and_burn(tok: u64, owner: u64, amount: u64) -> u64 {
    let ob = zw_tw(25);
    zw_addr(ob);
    let ob2 = zw_tw(26);
    zw_addr(ob2);
    let r = zq_norm(zt_transfer_from(tok, ob, owner, ob2, amount));
    if r != 0 {
        return r;
    }
    let ob3 = zw_tw(25);
    zw_addr(ob3);
    return zq_norm(zt_burn(tok, ob3, amount));
}

// request_withdrawal(l1, caller, fee_payer, tx_hash, call); call fields decoded at za_*.
fn zw_request(caller: u64, payer: u64, txh: u64) -> u64 {
    let tok = zw_tw(10);
    za_addr(tok, 0);
    let to = zw_tw(13);
    za_addr(to, 32);
    let amt = zw_tw(14);
    za_uint(amt, 64, 128);
    let memo = zw_tw(15);
    za_word(memo, 96);
    let gas_limit = za_un(128, 64);
    let fb = zw_tw(17);
    za_addr(fb, 160);
    if w_is_zero(fb) {
        return zq_sel(0xc29f0c71);       // InvalidFallbackRecipient
    }
    if w_is_zero(amt) {
        return zq_sel(0x76b8c76f);       // ZeroAmountWithdrawal
    }
    if zw_cbl > 1024 {
        return zq_sel(0x97150e9a);       // CallbackDataTooLarge
    }
    if gas_limit > 10000000 {
        return zq_sel(0x7d2e4eb5);       // GasLimitTooHigh
    }
    if w_is_zero(txh) {
        return zq_sel(0xa5a3b9fc);       // InvalidCurrentTxHash
    }
    if zt_is_tip20(tok) == 0 {
        return zq_sel(0xc1ab6dc1);       // TIP20 InvalidToken
    }
    let ini = zt_is_initialized(tok);
    if ini >= 256 {
        return ini >> 8;
    }
    if ini == 0 {
        return zq_sel(0x1c72fad4);       // TIP20 Uninitialized
    }
    let r = zw_validate_policy(tok, to, gas_limit);
    if r != 0 {
        return r;
    }
    let r1 = zw_block_cap();
    if r1 != 0 {
        return r1;
    }
    if zw_rvl != 0 && zpc_decode_compressed_public_key(zw_rv, zw_rvl) == 0 {
        return zq_sel(0xc3a026d6);       // InvalidRevealTo
    }
    let fee = zw_tw(18);
    let r2 = zw_fee(gas_limit, fee);
    if r2 != 0 {
        return r2;
    }
    let tok2 = zw_tw(19);
    w_copy(tok2, tok);
    if w_eq(caller, payer) {
        let total = zw_tw(27);
        w_add(total, amt, fee);
        if zc_fits_bits(total, 128) == 0 {
            return zq_overflow();
        }
        let r3 = zw_transfer_and_burn(tok2, caller, total);
        if r3 != 0 {
            return r3;
        }
    } else {
        let amt2 = zw_tw(27);
        w_copy(amt2, amt);
        let r4 = zw_transfer_and_burn(tok2, caller, amt2);
        if r4 != 0 {
            return r4;
        }
        if w_is_zero(fee) == 0 {
            let fee2 = zw_tw(27);
            w_copy(fee2, fee);
            let r5 = zw_transfer_and_burn(tok2, payer, fee2);
            if r5 != 0 {
                return r5;
            }
        }
    }
    let lf = zw_tw(20);
    let r6 = zw_load(zw_slot(4), lf);
    if r6 != 0 {
        return r6;
    }
    if w_fits64(lf) == 0 {
        return zq_overflow();
    }
    if load64(lf) == ZC_MAX {
        return zq_overflow();
    }
    let nonce = load64(lf) + 1;
    w_set64(lf, nonce);
    let r7 = zw_store(zw_slot(4), lf);
    if r7 != 0 {
        return r7;
    }
    let k = zw_tw(21);
    w_set64(k, nonce);
    let s = zw_tw(22);
    zc_map64(s, k, 5);
    let r8 = zw_store(s, fb);
    if r8 != 0 {
        return r8;
    }
    // PendingWithdrawal::from_request(caller, tx_hash, nonce, call)
    w_copy(zw_tw(11), caller);
    w_copy(zw_tw(12), txh);
    za_addr(zw_tw(10), 0);
    za_addr(zw_tw(13), 32);
    za_uint(zw_tw(14), 64, 128);
    za_word(zw_tw(15), 96);
    w_store4(zw_tw(16), gas_limit, nonce, 0, 0);
    let fee3 = zw_tw(9);
    w_copy(fee3, fee);
    return zw_enqueue(fee3);
}

// Reads pending_withdrawals[i] into the zw_tw(10..16) / zw_cb / zw_rv record.
fn zw_read_pending(i: u64) -> u64 {
    let base = zw_tw(5);
    zw_elem(base, i);
    let a = zw_tw(0);
    zw_addr(a);
    let k = 0;
    while k < 7 fuel 7 {
        let s = zw_tw(6);
        zc_add64(s, base, k);
        let r = zs_sload(a, s, zw_tw(10 + k));
        if r != 0 {
            return r;
        }
        k = k + 1;
    }
    // field decoding: addresses (from_word into_address), amount u128 (packed alone: from_word checks)
    let ki = 10;
    while ki <= 13 fuel 4 {
        if ki != 12 {
            let w = zw_tw(ki);
            store64(w + 24, 0);
            store64(w + 16, load64(w + 16) & 0xffffffff);
        }
        ki = ki + 1;
    }
    if zc_fits_bits(zw_tw(14), 128) == 0 {
        return zq_overflow();
    }
    let g = zw_tw(16);
    w_store4(g, load64(g), load64(g + 8), 0, 0);
    let s7 = zw_tw(6);
    zc_add64(s7, base, 7);
    let r1 = zs_read_string(a, s7, zw_cb, 2048);
    if r1 != 0 {
        return r1;
    }
    zw_cbl = zs_slen;
    let s8 = zw_tw(6);
    zc_add64(s8, base, 8);
    let r2 = zs_read_string(a, s8, zw_rv, 2048);
    if r2 != 0 {
        return r2;
    }
    zw_rvl = zs_slen;
    return 0;
}

// Withdrawal::sender_tag(sender, tx_hash, fallback_nonce) into out.
fn zw_sender_tag(out: u64) -> u64 {
    let b = zw_hb;
    let nonce = load64(zw_tw(16) + 8);
    if w_is_zero(zw_tw(11)) && nonce == 0 {
        zc_bzero(b, 52);
        return zc_keccak_w(out, b, 52);
    }
    zc_addr_store(b, zw_tw(11));
    w_to_be(b, 20, zw_tw(12));
    zc_be8(b + 52, nonce);
    return zc_keccak_w(out, b, 60);
}

// withdrawal.hash_with_tail(tail) with encrypted sender (ep, el); tail updated in place.
fn zw_hash_withdrawal(tail: u64, ep: u64, el: u64) -> u64 {
    let tag = zw_tw(28);
    zw_sender_tag(tag);
    let b = zw_hb;
    let t = zw_tw(29);
    w_set64(t, 64);
    w_to_be(b, 0, t);
    w_to_be(b, 32, tail);
    let w = b + 64;
    w_to_be(w, 0, zw_tw(10));
    w_to_be(w, 32, tag);
    w_to_be(w, 64, zw_tw(13));
    w_to_be(w, 96, zw_tw(14));
    w_to_be(w, 128, zw_tw(15));
    let g = zw_tw(16);
    w_set64(t, load64(g));
    w_to_be(w, 160, t);
    w_set64(t, load64(g + 8));
    w_to_be(w, 192, t);
    let pos = 288;
    w_set64(t, pos);
    w_to_be(w, 224, t);
    w_set64(t, zw_cbl);
    w_to_be(w, pos, t);
    let pad = (zw_cbl + 31) / 32 * 32;
    zc_bzero(w + pos + 32, pad);
    zc_bcopy(w + pos + 32, zw_cb, zw_cbl);
    pos = pos + 32 + pad;
    w_set64(t, pos);
    w_to_be(w, 256, t);
    w_set64(t, el);
    w_to_be(w, pos, t);
    let pad2 = (el + 31) / 32 * 32;
    if 64 + pos + 32 + pad2 > 8192 {
        return zq_fatal_set(80);
    }
    zc_bzero(w + pos + 32, pad2);
    zc_bcopy(w + pos + 32, ep, el);
    pos = pos + 32 + pad2;
    zc_keccak_w(tail, b, 64 + pos);
    return 0;
}

// pending_withdrawals.delete(): length to 0, then each element's fields.
fn zw_delete_pending(len: u64) -> u64 {
    let a = zw_tw(0);
    zw_addr(a);
    let lv = zw_tw(1);
    let r = zs_sload(a, zw_slot(3), lv);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(lv, 32) == 0 {
        return zq_overflow();
    }
    let n = load64(lv);
    let z = zw_tw(2);
    w_zero(z);
    let r1 = zs_sstore(a, zw_slot(3), z);
    if r1 != 0 {
        return r1;
    }
    let i = 0;
    while i < n fuel 4294967296 {
        let base = zw_tw(5);
        zw_elem(base, i);
        let s7 = zw_tw(6);
        zc_add64(s7, base, 7);
        let a2 = zw_tw(0);
        zw_addr(a2);
        let r2 = zs_delete_string(a2, s7);
        if r2 != 0 {
            return r2;
        }
        let s8 = zw_tw(6);
        zc_add64(s8, base, 8);
        let r3 = zs_delete_string(a2, s8);
        if r3 != 0 {
            return r3;
        }
        let k = 0;
        while k < 7 fuel 7 {
            let s = zw_tw(6);
            zc_add64(s, base, k);
            let zz = zw_tw(7);
            w_zero(zz);
            let r4 = zs_sstore(a2, s, zz);
            if r4 != 0 {
                return r4;
            }
            k = k + 1;
        }
        i = i + 1;
    }
    return 0;
}

// finalize_withdrawal_batch(l1, caller, count, blockNumber, encryptedSenders) -> hash in zw_tw(19).
fn zw_finalize(caller: u64, cnt_w: u64, block_number: u64, ns: u64) -> u64 {
    if w_is_zero(caller) == 0 {
        return zq_sel(0xbb625871);
    }
    if block_number != zc_block_number() {
        return zq_sel(0x4e47846c);       // InvalidBlockNumber
    }
    let lv = zw_tw(3);
    let r = zw_len(lv);
    if r != 0 {
        return r;
    }
    let count = load64(lv);
    let cw = zw_tw(4);
    w_set64(cw, count);
    if w_eq(cnt_w, cw) == 0 {
        zq_sel(0x495073b6);              // InvalidWithdrawalCount(actual, expected)
        zq_arg(cnt_w);
        return zq_arg(cw);
    }
    if ns != count {
        zq_sel(0x1b64250a);              // InvalidEncryptedSenderCount(actual, expected)
        zq_arg64(ns);
        return zq_arg64(count);
    }
    let h = zw_tw(19);
    w_zero(h);
    if count > 0 {
        let i = count;
        while i > 0 fuel 4294967296 {
            i = i - 1;
            let r1 = zw_read_pending(i);
            if r1 != 0 {
                return r1;
            }
            let ep = load64(zw_tab + 16 * i);
            let el = load64(zw_tab + 16 * i + 8);
            let expected = 0;
            if zw_rvl != 0 {
                expected = ZPC_AUTH_WD_ENCRYPTED_SIZE;
            }
            if el != expected {
                zq_sel(0xa4345a9a);      // InvalidEncryptedSenderLength(actual, expected)
                zq_arg64(el);
                return zq_arg64(expected);
            }
            let h2 = zw_tw(19);
            let r2 = zw_hash_withdrawal(h2, ep, el);
            if r2 != 0 {
                return r2;
            }
        }
        let r3 = zw_delete_pending(count);
        if r3 != 0 {
            return r3;
        }
    }
    let bi = zw_tw(20);
    let r4 = zw_read_packed(2, 0, 8, bi);
    if r4 != 0 {
        return r4;
    }
    if load64(bi) == ZC_MAX {
        return zq_overflow();
    }
    let next = load64(bi) + 1;
    w_set64(bi, next);
    let r5 = zw_write_packed(2, 0, 8, bi);
    if r5 != 0 {
        return r5;
    }
    let r6 = zw_store(zw_slot(1), zw_tw(19));
    if r6 != 0 {
        return r6;
    }
    let ts = zw_tw(21);
    w_set64(ts, zc_timestamp());
    let r7 = zw_write_packed(2, 24, 8, ts);
    if r7 != 0 {
        return r7;
    }
    // BatchFinalized(bytes32 indexed withdrawalQueueHash, uint64 withdrawalBatchIndex)
    let tb = zc_b;
    zc_be32c(tb, 0xec4aff46c65f485f, 0x4b15e3c2edadda1d, 0x57d002995f5aa262, 0xa27c76b9a680ec16);
    w_to_be(tb, 32, zw_tw(19));
    let d = zc_b + 160;
    let t = zw_tw(22);
    w_set64(t, next);
    w_to_be(d, 0, t);
    return zw_emit(2, d, 32);
}

// ZoneOutbox::call_with_transaction (tx hash / fee payer from the tx context).
fn zw_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    za_begin(inp, n);
    let t = zw_tw(18);
    if sel == 0x34065272 || sel == 0x545525f1 || sel == 0x413e9cde || sel == 0xbba9282e {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let r = 0;
        if sel == 0x34065272 {
            r = zw_read_packed(0, 0, 16, t);
        } else if sel == 0x545525f1 {
            r = zw_read_packed(2, 8, 4, t);
        } else if sel == 0x413e9cde {
            r = zw_read_packed(2, 24, 8, t);
        } else {
            r = zw_read_packed(0, 16, 8, t);
        }
        if r != 0 {
            return r;
        }
        zo_reset();
        return zo_word(t);
    }
    if sel == 0x48aa4108 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let h = zw_tw(19);
        let r1 = zw_load(zw_slot(1), h);
        if r1 != 0 {
            return r1;
        }
        let r2 = zw_read_packed(2, 0, 8, t);
        if r2 != 0 {
            return r2;
        }
        zo_reset();
        zo_word(h);
        return zo_word(t);
    }
    if sel == 0x3d1c5a93 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let r3 = zw_load(zw_slot(4), t);
        if r3 != 0 {
            return r3;
        }
        if w_fits64(t) == 0 {
            return zq_overflow();
        }
        zo_reset();
        return zo_word(t);
    }
    if sel == 0xd93af1d2 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let r4 = zw_ensure_sequencer(caller);
        if r4 != 0 {
            return r4;
        }
        let lv = zw_tw(3);
        let r5 = zw_len(lv);
        if r5 != 0 {
            return r5;
        }
        zo_reset();
        return zo_u64(load64(lv));
    }
    if sel == 0xc37fc8a8 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let r6 = zw_ensure_sequencer(caller);
        if r6 != 0 {
            return r6;
        }
        return zw_get_pending();
    }
    if sel == 0x7b9c9aa4 {
        if za_check(ZA_U64, 1) != 0 {
            return zq_rev_empty();
        }
        let gl = za_un(0, 64);
        if gl > 10000000 {
            return zq_sel(0x7d2e4eb5);
        }
        let fee = zw_tw(17);
        let r7 = zw_fee(gl, fee);
        if r7 != 0 {
            return r7;
        }
        zo_reset();
        return zo_word(fee);
    }
    if sel == 0x53a8d739 || sel == 0x86f47e55 || sel == 0xc9b6ca9b || sel == 0x378fa8fa || sel == 0x43c3cb83 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let v = 1024;
        if sel == 0x86f47e55 {
            v = 10000000;
        } else if sel == 0xc9b6ca9b {
            v = 50000;
        } else if sel == 0x378fa8fa {
            v = 33;
        } else if sel == 0x43c3cb83 {
            v = 113;
        }
        zo_reset();
        return zo_u64(v);
    }
    if sel == 0x79fa3289 {
        if za_check(ZA_U128, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let r8 = zw_ensure_sequencer(caller);
        if r8 != 0 {
            return r8;
        }
        let mx = zw_tw(17);
        let r9 = zl_portal_slot(22, mx);
        if r9 != 0 {
            return r9;
        }
        if zc_fits_bits(mx, 128) == 0 {
            return zq_overflow();
        }
        let rate = zw_tw(19);
        za_word(rate, 0);
        if w_gt(rate, mx) {
            return zq_sel(0x1ac5e422);   // GasFeeRateTooHigh
        }
        let r10 = zw_write_packed(0, 0, 16, rate);
        if r10 != 0 {
            return r10;
        }
        let tb = zc_b;
        zc_be32c(tb, 0x6f864cce5237e12f, 0xfc9a99fc6c59af17, 0x222c2bbb3457690c, 0xc8753ab16b5d715e);
        let d = zc_b + 160;
        w_to_be(d, 0, rate);
        let r11 = zw_emit(1, d, 32);
        if r11 != 0 {
            return r11;
        }
        zo_reset();
        return 0;
    }
    if sel == 0xb9d1fd68 {
        if za_check(ZA_U32, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let r12 = zw_ensure_sequencer(caller);
        if r12 != 0 {
            return r12;
        }
        let m = zw_tw(19);
        za_word(m, 0);
        let r13 = zw_write_packed(2, 8, 4, m);
        if r13 != 0 {
            return r13;
        }
        let tb2 = zc_b;
        zc_be32c(tb2, 0x5340f6cf6e1274bf, 0xfd0c7188c75f885e, 0xd6c90cd6b0879a64, 0x6290a92f84a6dce3);
        let d2 = zc_b + 160;
        w_to_be(d2, 0, m);
        let r14 = zw_emit(1, d2, 32);
        if r14 != 0 {
            return r14;
        }
        zo_reset();
        return 0;
    }
    if sel == 0xb3b200aa {
        // requestWithdrawal(address,address,uint128,bytes32,uint64,address,bytes,bytes)
        let types = ZA_ADDR | (ZA_ADDR << 4) | (ZA_U128 << 8) | (ZA_B32 << 12) | (ZA_U64 << 16) | (ZA_ADDR << 20) | (ZA_BYTES << 24) | (ZA_BYTES << 28);
        if za_check(types, 8) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        za_head(8);
        za_arg_bytes(6);
        zw_cbl = za_bl;
        if zw_cbl > 2048 {
            zw_cbl = 2048;
        }
        let cbl_full = za_bl;
        zc_bcopy(zw_cb, za_bp, zw_cbl);
        za_arg_bytes(7);
        zw_rvl = za_bl;
        let rcp = zw_rvl;
        if rcp > 2048 {
            rcp = 2048;     // any length but 33 fails decode_compressed_public_key
        }
        zc_bcopy(zw_rv, za_bp, rcp);
        if cbl_full > 1024 {
            zw_cbl = cbl_full;
        }
        let txh = zw_tw(1);
        let payer = zw_tw(2);
        if zw_has_tx {
            w_copy(txh, zw_txh);
            w_copy(payer, zw_payer);
        } else {
            w_zero(txh);
            w_copy(payer, caller);
        }
        let r15 = zw_request(caller, payer, txh);
        if r15 != 0 {
            return r15;
        }
        zo_reset();
        return 0;
    }
    if sel == 0xe2e3ee5c {
        if za_check(ZA_ADDR | (ZA_U128 << 4) | (ZA_ADDR << 8), 3) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        if zc_addr_eq3(caller, 0x1c000000, 0, 1) == 0 {
            return zq_sel(0x19806398);   // OnlyZoneInbox
        }
        let tk = zw_tw(20);
        za_addr(tk, 0);
        let am = zw_tw(21);
        za_word(am, 32);
        let rc = zw_tw(22);
        za_addr(rc, 64);
        let r16 = zw_enqueue_bounce_back(tk, am, rc);
        if r16 != 0 {
            return r16;
        }
        zo_reset();
        return 0;
    }
    if sel == 0xa3a124c3 {
        if za_check(ZA_U64, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        if zc_addr_eq3(caller, 0x1c000000, 0, 1) == 0 {
            return zq_sel(0x19806398);
        }
        let out = zw_tw(20);
        let r17 = zw_consume_fallback(za_un(0, 64), out);
        if r17 != 0 {
            return r17;
        }
        zo_reset();
        return zo_word(out);
    }
    if sel == 0xce7025e9 {
        if za_n < 96 {
            return zq_rev_empty();
        }
        let tchk = zw_tw(20);
        if za_uint(tchk, 32, 64) != 0 {
            return zq_rev_empty();
        }
        let ns = za_bytes_array(2, 3, zw_tab, ZW_MAXW);
        if ns == ZC_MAX {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let cnt = zw_tw(23);
        za_word(cnt, 0);
        let r18 = zw_finalize(caller, cnt, za_un(32, 64), ns);
        if r18 != 0 {
            return r18;
        }
        zo_reset();
        return zo_word(zw_tw(19));
    }
    return zc_unknown_selector(inp);
}

// getPendingWithdrawals: PendingWithdrawal[] ABI encoding.
fn zw_get_pending() -> u64 {
    let lv = zw_tw(3);
    let r = zw_len(lv);
    if r != 0 {
        return r;
    }
    let len = load64(lv);
    zo_reset();
    zo_u64(32);
    zo_u64(len);
    let heads = zc_out_len;
    let i = 0;
    while i < len fuel 4294967296 {
        zo_u64(0);
        i = i + 1;
    }
    let j = 0;
    while j < len fuel 4294967296 {
        let r1 = zw_read_pending(j);
        if r1 != 0 {
            return r1;
        }
        zo_u64_at(heads + 32 * j, zc_out_len - heads);
        let st = zc_out_len;
        zo_word(zw_tw(10));
        zo_word(zw_tw(11));
        zo_word(zw_tw(12));
        zo_word(zw_tw(13));
        zo_word(zw_tw(14));
        zo_word(zw_tw(15));
        zo_u64(load64(zw_tw(16)));
        zo_u64(load64(zw_tw(16) + 8));
        zo_u64(0);
        zo_u64(0);
        zo_u64_at(st + 256, zc_out_len - st);
        zo_dyn(zw_cb, zw_cbl);
        zo_u64_at(st + 288, zc_out_len - st);
        zo_dyn(zw_rv, zw_rvl);
        j = j + 1;
    }
    return 0;
}
@legacy;
