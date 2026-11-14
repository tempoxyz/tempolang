// SPF zone precompiles: ZoneInbox (zones crates/precompiles/src/inbox):
// advanceTempo (Tempo checkpoint, token enablement, deposit queue with
// encrypted deposits and withdrawal bounce-backs), advanceTempoHeaders,
// refunds / claimRefund and the views.
//
// Layout (0x1c00..01): 0 processed_deposit_queue_hash, 1 processed_deposit_
// number u64, 2 withdrawal_bounce_backs[token][owner] u128, 3 processed_
// token_enablement_hash, 4 processed_enabled_token_count u64.

const ZI_MAXDEP = 4096;
const ZI_MAXTOK = 256;

var zi_w: u64;          // scratch words (24)
var zi_dep: u64;        // decoded deposits: kind, ptr, len (24 bytes each)
var zi_ndep: u64;
var zi_dec: u64;        // decryptions: pointer to the first element (4 words each)
var zi_ndec: u64;
var zi_tok: u64;        // enabled tokens: token ptr (word pos), name ptr/len, symbol ptr/len, currency ptr/len (56 bytes)
var zi_ntok: u64;
var zi_hdr_p: u64;
var zi_hdr_l: u64;
var zi_hb: u64;         // hash buffer (grown on demand by zi_hb_fit)
var zi_hbcap: u64;
var zi_tab: u64;        // header pair table (1024)
var zi_to: u64;         // decrypted recipient (20 bytes) + memo (32)
var zi_res: u64;
var zi_teh: u64;       // next token enablement hash (survives enable_tokens)

fn zi_init() -> u64 {
    zi_w = arena_alloc(32 * 24);
    zi_dep = arena_alloc(24 * ZI_MAXDEP);
    zi_tok = arena_alloc(56 * ZI_MAXTOK);
    zi_hb = arena_alloc(4096);
    zi_hbcap = 4096;
    zi_tab = arena_alloc(16 * 1024);
    zi_to = arena_alloc(64);
    zi_teh = arena_alloc(32);
    return 0;
}

fn zi_tw(k: u64) -> u64 {
    return zi_w + 32 * k;
}

fn zi_addr(d: u64) -> u64 {
    return zc_addr3(d, 0x1c000000, 0, 1);
}

fn zi_load(slot: u64, out: u64) -> u64 {
    let a = zi_tw(0);
    zi_addr(a);
    return zs_sload64(a, slot, out);
}

fn zi_store(slot: u64, v: u64) -> u64 {
    let a = zi_tw(0);
    zi_addr(a);
    return zs_sstore64(a, slot, v);
}

// u64 field in a full slot.
fn zi_load_u64(slot: u64, out: u64) -> u64 {
    let v = zi_tw(1);
    let r = zi_load(slot, v);
    if r != 0 {
        return r;
    }
    if w_fits64(v) == 0 {
        return zq_overflow();
    }
    store64(out, load64(v));
    return 0;
}

fn zi_store_u64(slot: u64, x: u64) -> u64 {
    let v = zi_tw(1);
    w_set64(v, x);
    return zi_store(slot, v);
}

// ---- advanceTempo calldata ----

// QueuedDeposit tuple at body position tp: records it; returns end or ZC_MAX.
fn zi_queued(tp: u64, j: u64) -> u64 {
    if tp > za_n || za_n - tp < 96 {
        return ZC_MAX;
    }
    let t = zi_tw(2);
    if za_uint(t, tp, 8) != 0 {
        return ZC_MAX;
    }
    let kind = load64(t);
    if za_strict && kind > 1 {
        return ZC_MAX;
    }
    if za_bool(t, tp + 64) != 0 {
        return ZC_MAX;
    }
    let bp = za_tail(tp, tp + 32, 96);
    if bp == ZC_MAX {
        return ZC_MAX;
    }
    let end = za_bytes_body(bp);
    if end == ZC_MAX {
        return ZC_MAX;
    }
    let e = zi_dep + 24 * j;
    store64(e, kind);
    store64(e + 8, za_bp);
    store64(e + 16, za_bl);
    return end;
}

// EnabledToken tuple at body position tp.
fn zi_enabled(tp: u64, j: u64) -> u64 {
    if tp > za_n || za_n - tp < 128 {
        return ZC_MAX;
    }
    let t = zi_tw(2);
    if za_addr(t, tp) != 0 {
        return ZC_MAX;
    }
    let e = zi_tok + 56 * j;
    store64(e, za_p + tp);
    let expect = 128;
    let end = tp + 128;
    let k = 0;
    while k < 3 fuel 3 {
        let sp = za_tail(tp, tp + 32 + 32 * k, expect);
        if sp == ZC_MAX {
            return ZC_MAX;
        }
        let se = za_bytes_body(sp);
        if se == ZC_MAX {
            return ZC_MAX;
        }
        store64(e + 8 + 16 * k, za_bp);
        store64(e + 16 + 16 * k, za_bl);
        expect = se - tp;
        end = se;
        k = k + 1;
    }
    return end;
}

// Array of dynamic tuples at pos (kind 0: QueuedDeposit, 1: EnabledToken):
// count or ZC_MAX; za_end = end.
fn zi_tuple_array(pos: u64, kind: u64, cap: u64) -> u64 {
    let c = za_len_at(pos);
    if c == ZC_MAX || c > cap {
        return ZC_MAX;
    }
    let base = pos + 32;
    if c > (za_n - base) / 32 {
        return ZC_MAX;
    }
    let expect = 32 * c;
    let end = base + 32 * c;
    let j = 0;
    while j < c fuel 1048576 {
        let tp = za_tail(base, base + 32 * j, expect);
        if tp == ZC_MAX {
            return ZC_MAX;
        }
        let e = 0;
        if kind == 0 {
            e = zi_queued(tp, j);
        } else {
            e = zi_enabled(tp, j);
        }
        if e == ZC_MAX {
            return ZC_MAX;
        }
        expect = e - base;
        if e > end {
            end = e;
        }
        j = j + 1;
    }
    za_end = end;
    return c;
}

// Decodes advanceTempo's arguments (za_begin done): 0 ok, 1 decode error.
fn zi_decode_advance() -> u64 {
    if za_n < 128 {
        return 1;
    }
    za_head(4);
    if za_arg_bytes(0) != 0 {
        return 1;
    }
    zi_hdr_p = za_bp;
    zi_hdr_l = za_bl;
    let p1 = za_tail(0, 32, za_next);
    if p1 == ZC_MAX {
        return 1;
    }
    let c1 = zi_tuple_array(p1, 0, ZI_MAXDEP);
    if c1 == ZC_MAX {
        return 1;
    }
    zi_ndep = c1;
    za_next = za_end;
    let p2 = za_tail(0, 64, za_next);
    if p2 == ZC_MAX {
        return 1;
    }
    let c2 = za_len_at(p2);
    if c2 == ZC_MAX || c2 > (za_n - p2 - 32) / 128 {
        return 1;
    }
    let j = 0;
    let t = zi_tw(2);
    while j < c2 fuel 1048576 {
        let ep = p2 + 32 + 128 * j;
        if za_uint(t, ep + 32, 8) != 0 {
            return 1;
        }
        j = j + 1;
    }
    zi_dec = za_p + p2 + 32;
    zi_ndec = c2;
    za_next = p2 + 32 + 128 * c2;
    let p3 = za_tail(0, 96, za_next);
    if p3 == ZC_MAX {
        return 1;
    }
    let c3 = zi_tuple_array(p3, 1, ZI_MAXTOK);
    if c3 == ZC_MAX {
        return 1;
    }
    zi_ntok = c3;
    za_next = za_end;
    if za_end_ok() == 0 {
        return 1;
    }
    return 0;
}

// decode_deposits (strict, no trailing bytes) of the recorded deposits:
// 0 ok, else MalformedCalldata (revert with empty data).
fn zi_decode_deposits() -> u64 {
    let sp = za_p;
    let sn = za_n;
    let ss = za_strict;
    let st = za_trail;
    let snx = za_next;
    za_strict = 1;
    za_trail = 0;
    let bad = 0;
    let j = 0;
    while j < zi_ndep fuel ZI_MAXDEP {
        let e = zi_dep + 24 * j;
        let kind = load64(e);
        za_p = load64(e + 8);
        za_n = load64(e + 16);
        let t = zi_tw(2);
        if kind == 0 {
            // WithdrawalBounceBackDeposit (address token, address to, uint128 amount)
            if za_n != 96 || za_addr(t, 0) != 0 || za_addr(t, 32) != 0 || za_uint(t, 64, 128) != 0 {
                bad = 1;
            }
        } else if kind == 1 {
            if zi_check_deposit() != 0 {
                bad = 1;
            }
        } else {
            bad = 1;
        }
        if bad {
            break;
        }
        j = j + 1;
    }
    za_p = sp;
    za_n = sn;
    za_strict = ss;
    za_trail = st;
    za_next = snx;
    if bad {
        return zq_rev_empty();
    }
    return 0;
}

// Deposit (abi.encode of a dynamic tuple): [0x20] token sender amount
// tempoRefundRecipient keyIndex off(encrypted) | ephX parity off(ct) nonce12 tag16 | ct.
fn zi_check_deposit() -> u64 {
    if za_n < 32 {
        return 1;
    }
    if za_u64_at(0) != 32 {
        return 1;
    }
    let tp = 32;
    if za_n - tp < 192 {
        return 1;
    }
    let t = zi_tw(3);
    if za_addr(t, tp) != 0 || za_addr(t, tp + 32) != 0 || za_uint(t, tp + 64, 128) != 0 || za_addr(t, tp + 96) != 0 {
        return 1;
    }
    let ep = za_tail(tp, tp + 160, 192);
    if ep == ZC_MAX {
        return 1;
    }
    if za_n - ep < 160 {
        return 1;
    }
    if za_uint(t, ep + 32, 8) != 0 || za_fixed_bytes(ep + 96, 12) != 0 || za_fixed_bytes(ep + 128, 16) != 0 {
        return 1;
    }
    let cp = za_tail(ep, ep + 64, 160);
    if cp == ZC_MAX {
        return 1;
    }
    let end = za_bytes_body(cp);
    if end == ZC_MAX || end != za_n {
        return 1;
    }
    return 0;
}

// The hash buffer with room for n bytes (a fresh, larger arena block when needed).
fn zi_hb_fit(n: u64) -> u64 {
    if n > zi_hbcap {
        zi_hbcap = 2 * n;
        zi_hb = arena_alloc(zi_hbcap);
    }
    return zi_hb;
}

// Bytes of the three ABI string tails of enabled token j (32 + padded length each).
fn zi_tok_tails(j: u64) -> u64 {
    let e = zi_tok + 56 * j;
    let total = 0;
    let k = 0;
    while k < 3 fuel 3 {
        total = total + 32 + (load64(e + 16 + 16 * k) + 31) / 32 * 32;
        k = k + 1;
    }
    return total;
}

// hash_with_tail of deposit j over tail (word, updated in place), metered keccak.
fn zi_hash_deposit(j: u64, tail: u64) -> u64 {
    let e = zi_dep + 24 * j;
    let kind = load64(e);
    let p = load64(e + 8);
    let n = load64(e + 16);
    let b = zi_hb_fit(160 + n);
    let t = zi_tw(4);
    w_set64(t, kind);
    w_to_be(b, 0, t);
    let len = 0;
    if kind == 0 {
        zc_bcopy(b + 32, p, 96);
        w_to_be(b, 128, tail);
        len = 160;
    } else {
        w_set64(t, 96);
        w_to_be(b, 32, t);
        w_to_be(b, 64, tail);
        zc_bcopy(b + 96, p + 32, n - 32);
        len = 96 + n - 32;
    }
    return zs_keccak_w(tail, b, len);
}

// EnabledToken::hash_with_previous (unmetered keccak of abi_encode_params).
fn zi_hash_token(j: u64, prev: u64) -> u64 {
    let e = zi_tok + 56 * j;
    let b = zi_hb_fit(160 + zi_tok_tails(j));
    w_to_be(b, 0, prev);
    zc_bcopy(b + 32, load64(e), 32);
    let pos = 160;
    let k = 0;
    let t = zi_tw(4);
    while k < 3 fuel 3 {
        w_set64(t, pos);
        w_to_be(b, 64 + 32 * k, t);
        let sl = load64(e + 16 + 16 * k);
        w_set64(t, sl);
        w_to_be(b, pos, t);
        let pad = (sl + 31) / 32 * 32;
        zc_bzero(b + pos + 32, pad);
        zc_bcopy(b + pos + 32, load64(e + 8 + 16 * k), sl);
        pos = pos + 32 + pad;
        k = k + 1;
    }
    return zc_keccak_w(prev, b, pos);
}

// ---- token enablement ----

fn zi_enable_tokens() -> u64 {
    let j = 0;
    while j < zi_ntok fuel ZI_MAXTOK {
        let e = zi_tok + 56 * j;
        let tok = zi_tw(5);
        w_from_be(tok, load64(e), 0, 32);
        // l1_policy = token_transfer_policies[token].read() (struct, one slot)
        let ps = zi_tw(6);
        zc_map64(ps, tok, 4);
        let pol = zi_tw(7);
        let r = zs_sload(zp_reg, ps, pol);
        if r != 0 {
            return r;
        }
        if zt_is_tip20(tok) == 0 {
            return zq_sel(0xc1ab6dc1);   // InvalidToken
        }
        let inb = zi_tw(8);
        zi_addr(inb);
        let pusd = zi_tw(9);
        zc_addr3(pusd, 0x20C00000, 0, 0);
        let r1 = zt_initialize(tok, inb, load64(e + 8), load64(e + 16), load64(e + 24), load64(e + 32), load64(e + 40), load64(e + 48), pusd, inb);
        if r1 != 0 {
            return r1;
        }
        let r2 = zt_grant_role(tok, inb, zt_issuer);
        if r2 != 0 {
            return r2;
        }
        let ob = zi_tw(10);
        zc_addr3(ob, 0x1c000000, 0, 2);
        let r3 = zt_grant_role(tok, ob, zt_issuer);
        if r3 != 0 {
            return r3;
        }
        // token_transfer_policies[token].write(l1_policy): struct store, T4+ from zero
        let nv = zi_tw(11);
        w_zero(nv);
        store64(nv, load64(pol));
        store64(nv + 8, load64(pol + 8) & 255);
        if gas_tempo < TEMPO_T4 {
            let cur = zi_tw(12);
            let ps0 = zi_tw(6);
            zc_map64(ps0, tok, 4);
            let r4 = zs_sload(zp_reg, ps0, cur);
            if r4 != 0 {
                return r4;
            }
            w_copy(nv, cur);
            store64(nv, load64(pol));
            store64(nv + 8, (load64(cur + 8) & 0xffffffffffffff00) | (load64(pol + 8) & 255));
        }
        let ps2 = zi_tw(6);
        zc_map64(ps2, tok, 4);
        let r5 = zs_sstore(zp_reg, ps2, nv);
        if r5 != 0 {
            return r5;
        }
        // TokenEnabled(address indexed token, string name, string symbol, string currency)
        let r6 = zi_emit_token_enabled(j, tok);
        if r6 != 0 {
            return r6;
        }
        j = j + 1;
    }
    return 0;
}

fn zi_emit_token_enabled(j: u64, tok: u64) -> u64 {
    let e = zi_tok + 56 * j;
    let b = zi_hb_fit(96 + zi_tok_tails(j));
    let pos = 96;
    let k = 0;
    let t = zi_tw(4);
    while k < 3 fuel 3 {
        w_set64(t, pos);
        w_to_be(b, 32 * k, t);
        let sl = load64(e + 16 + 16 * k);
        w_set64(t, sl);
        w_to_be(b, pos, t);
        let pad = (sl + 31) / 32 * 32;
        zc_bzero(b + pos + 32, pad);
        zc_bcopy(b + pos + 32, load64(e + 8 + 16 * k), sl);
        pos = pos + 32 + pad;
        k = k + 1;
    }
    let tb = zc_b;
    zc_be32c(tb, 0x4ac4dcc08b0c26c3, 0xfb6b58c64c1392b7, 0x934b1ce6b0382a59, 0x86ea5c3de795e053);
    w_to_be(tb, 32, tok);
    let a = zi_tw(8);
    zi_addr(a);
    return zs_emit(a, 2, tb, b, pos);
}

// ---- deposits ----

// try_mint(token, to, amount): zi_res = 1 minted / 0 not; system errors returned.
fn zi_try_mint(tok: u64, to: u64, amount: u64) -> u64 {
    let inb = zi_tw(13);
    zi_addr(inb);
    let r = zp_check_receive(tok, inb, to);
    if r != 0 {
        if zq_is_system(r) {
            return r;
        }
        zi_res = 0;
        return 0;
    }
    if zp_res != 0 {
        zi_res = 0;
        return 0;
    }
    let snap = jr_n;
    if zt_is_tip20(tok) == 0 {
        zi_res = 0;
        return 0;
    }
    let inb2 = zi_tw(13);
    zi_addr(inb2);
    let r2 = zq_norm(zt_mint(tok, inb2, to, amount));
    if r2 != 0 {
        if gas_tempo >= TEMPO_T1C {
            jr_revert(snap);
        }
        if zq_is_system(r2) {
            return r2;
        }
        zi_res = 0;
        return 0;
    }
    zi_res = 1;
    return 0;
}

fn zi_emit3(ntop: u64, d: u64, n: u64) -> u64 {
    let a = zi_tw(8);
    zi_addr(a);
    return zs_emit(a, ntop, zc_b, d, n);
}

// fail_deposit: bounce-back withdrawal, then DepositFailed.
fn zi_fail_deposit(j: u64, hash: u64) -> u64 {
    let p = load64(zi_dep + 24 * j + 8) + 32;
    let tok = zi_tw(14);
    w_from_be(tok, p, 0, 32);
    let amt = zi_tw(15);
    w_from_be(amt, p, 64, 32);
    let rr = zi_tw(16);
    w_from_be(rr, p, 96, 32);
    let r = zw_enqueue_bounce_back(tok, amt, rr);
    if r != 0 {
        return r;
    }
    // DepositFailed(bytes32 indexed depositHash, address indexed sender, address token, uint128 amount)
    let tb = zc_b;
    zc_be32c(tb, 0x1fa7f545d9203bbe, 0xdf7510083fa6f3ff, 0x73ddd3b3c99a7971, 0xee5f91ef89e53c5b);
    w_to_be(tb, 32, hash);
    zc_bcopy(tb + 64, p + 32, 32);
    let d = zc_b + 160;
    zc_bcopy(d, p, 32);
    zc_bcopy(d + 32, p + 64, 32);
    return zi_emit3(3, d, 64);
}

// process_deposit for deposit j with decryption element dp and key (x word, parity).
fn zi_process_deposit(j: u64, hash: u64, dp: u64, kx: u64, kpar: u64) -> u64 {
    let p = load64(zi_dep + 24 * j + 8) + 32;
    let enc = p + za_u64_raw(p + 160);
    // recover_encrypted_payload
    let r = zc_use(ZPC_CP_VERIFY_GAS);
    if r != 0 {
        return r;
    }
    let kxb = zi_hb;
    w_to_be(kxb, 0, kx);
    let ok = zpc_cp_verify(enc, load8(enc + 63), dp, load8(dp + 63), kxb, kpar, dp + 64, dp + 96);
    let some = 0;
    if ok {
        let ct = enc + za_u64_raw(enc + 64);
        let ctl = za_u64_raw(ct);
        if zpc_aes_gcm_gas_overflows(ctl, 0) {
            return zq_overflow();
        }
        let r1 = zc_use(zpc_aes_gcm_gas(ctl, 0));
        if r1 != 0 {
            return r1;
        }
        let portal20 = zi_hb + 32;
        zc_addr_store(portal20, zl_portal);
        some = zpc_deposit_payload(portal20, p + 128, enc, p + 44, dp, enc + 96, ct + 32, ctl, enc + 128, zi_to, zi_to + 20);
    }
    if some == 0 {
        return zi_fail_deposit(j, hash);
    }
    let to = zi_tw(17);
    zc_addr_load(to, zi_to);
    let tok = zi_tw(18);
    w_from_be(tok, p, 0, 32);
    let amt = zi_tw(19);
    w_from_be(amt, p, 64, 32);
    let r2 = zi_try_mint(tok, to, amt);
    if r2 != 0 {
        return r2;
    }
    if zi_res == 0 {
        return zi_fail_deposit(j, hash);
    }
    // DepositProcessed(bytes32 indexed depositHash, address indexed sender, address indexed to, address token, uint128 amount, bytes32 memo)
    let tb = zc_b;
    zc_be32c(tb, 0xd5277bc9597c7da3, 0xfab9cdbba4de6005, 0xf48b9eb7389cf238, 0x9c4ea9eea3172c21);
    w_to_be(tb, 32, hash);
    zc_bcopy(tb + 64, p + 32, 32);
    let to2 = zi_tw(17);
    w_to_be(tb, 96, to2);
    let d = zc_b + 160;
    zc_bcopy(d, p, 32);
    zc_bcopy(d + 32, p + 64, 32);
    zc_bcopy(d + 64, zi_to + 20, 32);
    return zi_emit3(4, d, 96);
}

// u64 from the big-endian word at pointer q (low 8 bytes; validated earlier).
fn za_u64_raw(q: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(q + i);
        i = i + 1;
    }
    return v;
}

// process_withdrawal_bounce_back for deposit j.
fn zi_process_bounce(j: u64) -> u64 {
    let p = load64(zi_dep + 24 * j + 8);
    let nonce = za_u64_raw(p + 32);
    let rcpt = zi_tw(20);
    let r = zw_consume_fallback(nonce, rcpt);
    if r != 0 {
        return r;
    }
    let tok = zi_tw(18);
    w_from_be(tok, p, 0, 32);
    let amt = zi_tw(19);
    w_from_be(amt, p, 64, 32);
    let r2 = zi_try_mint(tok, rcpt, amt);
    if r2 != 0 {
        return r2;
    }
    let tb = zc_b;
    if zi_res {
        zc_be32c(tb, 0xbc1cf3ff6e619587, 0x619408b396a13775, 0x509216474757afb9, 0xd29bda1a96f590f0);
    } else {
        let s1 = zi_tw(21);
        zc_map64(s1, tok, 2);
        let s2 = zi_tw(22);
        zc_map(s2, rcpt, s1);
        let a = zi_tw(8);
        zi_addr(a);
        let amt2 = zi_tw(19);
        w_from_be(amt2, p, 64, 32);
        let r3 = zq_norm(zs_sinc(a, s2, amt2));
        if r3 != 0 {
            return r3;
        }
        zc_be32c(tb, 0x92d91a50ae3561d4, 0xedd8eadad5f27f09, 0x116faaa4f733bd37, 0x682c49b4cbc20e39);
    }
    let rc2 = zi_tw(20);
    w_to_be(tb, 32, rc2);
    let d = zc_b + 160;
    zc_bcopy(d, p, 32);
    zc_bcopy(d + 32, p + 64, 32);
    return zi_emit3(2, d, 64);
}

// read_encryption_key(l1, keyIndex): x into kx, parity returned in zi_res.
fn zi_read_key(kidx_ptr: u64, kx: u64) -> u64 {
    let ki = zi_tw(23);
    w_from_be(ki, kidx_ptr, 0, 32);
    if w_fits64(ki) == 0 {
        return zq_overflow();
    }
    let idx = load64(ki);
    let base = zi_tw(21);
    let five = zi_tw(22);
    w_set64(five, 5);
    zc_data_slot(base, five);
    let off = zi_tw(22);
    w_set64(off, wmul(idx, 2));
    w_add(base, base, off);
    let r = zl_portal_read(base, kx);
    if r != 0 {
        return r;
    }
    if w_is_zero(kx) {
        return zq_sel(0xfb1f4a49);       // InvalidSharedSecretProof
    }
    zc_add64(base, base, 1);
    let v = zi_tw(22);
    let r2 = zl_portal_read(base, v);
    if r2 != 0 {
        return r2;
    }
    zi_res = load64(v) & 255;
    return 0;
}

// advance_tempo(l1, portal, caller, call).
fn zi_advance(caller: u64) -> u64 {
    if w_is_zero(caller) == 0 {
        return zq_sel(0xbb625871);       // OnlySequencer
    }
    let rd = zi_decode_deposits();
    if rd != 0 {
        return rd;
    }
    store64(zi_tab, zi_hdr_p);
    store64(zi_tab + 8, zi_hdr_l);
    let r = zts_finalize(zi_tab, 1);
    if r != 0 {
        return r;
    }
    let tbn = zi_tw(2);
    let r1 = zts_number(tbn);
    if r1 != 0 {
        return r1;
    }
    let tempo_bn = load64(tbn);
    let t13 = gas_tempo >= TEMPO_T13;
    let prev_cnt = 0;
    if t13 {
        let pc = zi_tw(3);
        let r2 = zi_load_u64(4, pc);
        if r2 != 0 {
            return r2;
        }
        prev_cnt = load64(pc);
    }
    let teh = zi_tw(4);
    let r3 = zi_load(3, teh);
    if r3 != 0 {
        return r3;
    }
    let j = 0;
    while j < zi_ntok fuel ZI_MAXTOK {
        zi_hash_token(j, teh);
        j = j + 1;
    }
    let have_portal_cnt = 0;
    let portal_cnt = 0;
    if w_is_zero(zl_portal) == 0 {
        let ph = zi_tw(5);
        let r4 = zl_portal_slot(26, ph);
        if r4 != 0 {
            return r4;
        }
        if w_eq(ph, teh) == 0 {
            return zq_sel(0x5f490a0f);   // InvalidTokenEnablementHash
        }
        if t13 && prev_cnt == 0 {
            let lc = zi_tw(6);
            let r5 = zl_vec_len(7, lc);
            if r5 != 0 {
                return r5;
            }
            have_portal_cnt = 1;
            portal_cnt = load64(lc);
        }
    }
    let teh2 = zi_teh;
    w_copy(teh2, teh);
    let r6 = zi_enable_tokens();
    if r6 != 0 {
        return r6;
    }
    if zi_ntok != 0 {
        let r7 = zi_store(3, teh2);
        if r7 != 0 {
            return r7;
        }
    }
    let next_cnt = 0;
    if t13 {
        if have_portal_cnt {
            next_cnt = portal_cnt;
        } else {
            if prev_cnt > ZC_MAX - zi_ntok {
                return zq_overflow();
            }
            next_cnt = prev_cnt + zi_ntok;
        }
        let r8 = zi_store_u64(4, next_cnt);
        if r8 != 0 {
            return r8;
        }
    }
    let tbh = zi_tw(8);
    let r9 = zts_hash(tbh);
    if r9 != 0 {
        return r9;
    }
    let tbh_s = zi_tw(9);
    w_copy(tbh_s, tbh);
    let cur = zi_tw(10);
    let r10 = zi_load(0, cur);
    if r10 != 0 {
        return r10;
    }
    let di = 0;
    let k = 0;
    while k < zi_ndep fuel ZI_MAXDEP {
        let r11 = zi_hash_deposit(k, cur);
        if r11 != 0 {
            return r11;
        }
        let kind = load64(zi_dep + 24 * k);
        let r12 = 0;
        if kind == 0 {
            r12 = zi_process_bounce(k);
        } else {
            if di >= zi_ndec {
                return zq_sel(0x51de8c1f);   // MissingDecryptionData
            }
            let dp = zi_dec + 128 * di;
            di = di + 1;
            let kx = zi_tw(11);
            let p = load64(zi_dep + 24 * k + 8) + 32;
            let rk = zi_read_key(p + 128, kx);
            if rk != 0 {
                return rk;
            }
            let hsh = zi_tw(12);
            w_copy(hsh, cur);
            let kx2 = zi_tw(13);
            w_copy(kx2, kx);
            r12 = zi_process_deposit(k, hsh, dp, kx2, zi_res);
        }
        if r12 != 0 {
            return r12;
        }
        k = k + 1;
    }
    if di < zi_ndec {
        return zq_sel(0xc3574302);       // ExtraDecryptionData
    }
    if w_is_zero(zl_portal) == 0 {
        let pq = zi_tw(14);
        let r13 = zl_portal_slot(3, pq);
        if r13 != 0 {
            return r13;
        }
        if w_eq(pq, cur) == 0 {
            return zq_sel(0x209a5709);   // InvalidDepositQueueHash
        }
    }
    let r14 = zi_store(0, cur);
    if r14 != 0 {
        return r14;
    }
    let pn = zi_tw(15);
    let r15 = zi_load_u64(1, pn);
    if r15 != 0 {
        return r15;
    }
    let prevn = load64(pn);
    if prevn > ZC_MAX - zi_ndep {
        return zq_overflow();
    }
    let procn = prevn + zi_ndep;
    let r16 = zi_store_u64(1, procn);
    if r16 != 0 {
        return r16;
    }
    let tb = zc_b;
    let d = zc_b + 128;
    let t = zi_tw(16);
    if t13 {
        zc_be32c(tb, 0xe151f843761162dd, 0xff023b5ebcac5d3d, 0x6e09194fe58cf6da, 0xdb9eea872b54fb78);
    } else {
        zc_be32c(tb, 0xd2d2bf1e295f62cd, 0x08f0f0ab45818efe, 0xaba78b58310526f7, 0xb7e9686b8aeded1a);
    }
    w_to_be(tb, 32, tbh_s);
    w_set64(t, tempo_bn);
    w_to_be(tb, 64, t);
    w_set64(t, zi_ndep);
    w_to_be(d, 0, t);
    w_to_be(d, 32, cur);
    w_set64(t, procn);
    w_to_be(d, 64, t);
    let n = 96;
    if t13 {
        w_set64(t, next_cnt);
        w_to_be(d, 96, t);
        n = 128;
    }
    let a = zi_tw(17);
    zi_addr(a);
    return zs_emit(a, 3, tb, d, n);
}

// advance_tempo_headers(l1, caller, call).
fn zi_advance_headers(caller: u64, nh: u64) -> u64 {
    if w_is_zero(caller) == 0 {
        return zq_sel(0xbb625871);
    }
    return zts_finalize(zi_tab, nh);
}

// claim_refund(caller, token) -> amount (u128) in zi_tw(19).
fn zi_claim_refund(caller: u64, tok: u64) -> u64 {
    let s1 = zi_tw(21);
    zc_map64(s1, tok, 2);
    let s2 = zi_tw(22);
    zc_map(s2, caller, s1);
    let amt = zi_tw(19);
    let a = zi_tw(8);
    zi_addr(a);
    let r = zs_sload(a, s2, amt);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(amt, 128) == 0 {
        return zq_overflow();
    }
    let amt_s = zi_tw(23);
    w_copy(amt_s, amt);
    let r1 = zi_try_mint(tok, caller, amt_s);
    if r1 != 0 {
        return r1;
    }
    if zi_res == 0 {
        return zq_sel(0x54cfe659);       // TIP20Error::PolicyForbids
    }
    let s3 = zi_tw(21);
    zc_map64(s3, tok, 2);
    let s4 = zi_tw(22);
    zc_map(s4, caller, s3);
    let z = zi_tw(20);
    w_zero(z);
    let a2 = zi_tw(8);
    zi_addr(a2);
    let r2 = zs_sstore(a2, s4, z);
    if r2 != 0 {
        return r2;
    }
    // RefundClaimed(address indexed recipient, address indexed token, uint128 amount)
    let tb = zc_b;
    zc_be32c(tb, 0xffd3bbab073ab4b2, 0xd0792c270104924c, 0x14c285a153b9acdd, 0xabae166395d2eb5c);
    w_to_be(tb, 32, caller);
    w_to_be(tb, 64, tok);
    let d = zc_b + 160;
    w_to_be(d, 0, amt_s);
    return zi_emit3(3, d, 32);
}

// ZoneInbox::call.
fn zi_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    za_begin(inp, n);
    let t = zi_tw(18);
    if sel == 0x1b366d74 && gas_tempo < TEMPO_T13 {
        return zc_unknown_selector(inp);
    }
    if sel == 0xae58328d && gas_tempo < TEMPO_T13 {
        return zc_unknown_selector(inp);
    }
    if sel == 0x82648c3b || sel == 0x8f2e461a {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let s = 0;
        if sel == 0x8f2e461a {
            s = 3;
        }
        let r = zi_load(s, t);
        if r != 0 {
            return r;
        }
        zo_reset();
        return zo_word(t);
    }
    if sel == 0x2d488482 || sel == 0x1b366d74 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let s2 = 1;
        if sel == 0x1b366d74 {
            s2 = 4;
        }
        let r2 = zi_load_u64(s2, t);
        if r2 != 0 {
            return r2;
        }
        zo_reset();
        return zo_u64(load64(t));
    }
    if sel == 0xa21de6d9 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        zo_reset();
        return zo_word(zl_portal);
    }
    if sel == 0x1fbb25ad {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        zc_addr3(t, 0x1c000000, 0, 0);
        zo_reset();
        return zo_word(t);
    }
    if sel == 0x857e85f8 {
        if za_check(ZA_ADDR | (ZA_ADDR << 4), 2) != 0 {
            return zq_rev_empty();
        }
        let tok = zi_tw(19);
        za_addr(tok, 0);
        let own = zi_tw(20);
        za_addr(own, 32);
        if w_eq(caller, own) == 0 {
            let r3 = zl_has_role(caller, ZPR_SEQUENCER);
            if r3 != 0 {
                return r3;
            }
            if zl_res == 0 {
                return zq_sel(0x82b42900);   // IZoneInbox::Unauthorized
            }
        }
        let s3 = zi_tw(21);
        zc_map64(s3, tok, 2);
        let s4 = zi_tw(22);
        zc_map(s4, own, s3);
        let a = zi_tw(8);
        zi_addr(a);
        let r4 = zs_sload(a, s4, t);
        if r4 != 0 {
            return r4;
        }
        if zc_fits_bits(t, 128) == 0 {
            return zq_overflow();
        }
        zo_reset();
        return zo_word(t);
    }
    if sel == 0xbffa55d5 {
        if za_check(ZA_ADDR, 1) != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zc_reject_static();
        }
        let tok2 = zi_tw(14);
        za_addr(tok2, 0);
        let r5 = zi_claim_refund(caller, tok2);
        if r5 != 0 {
            return r5;
        }
        zo_reset();
        return zo_word(zi_tw(23));
    }
    if sel == 0x86516ec0 {
        if zi_decode_advance() != 0 {
            return zq_rev_empty();
        }
        if zc_static {
            return zq_rev_empty();
        }
        let r6 = zi_advance(caller);
        if r6 == 0 {
            zo_reset();
        }
        return r6;
    }
    if sel == 0xae58328d {
        let cnt = za_bytes_array(0, 1, zi_tab, 1024);
        if cnt == ZC_MAX {
            return zq_rev_empty();
        }
        if zc_static {
            return zq_rev_empty();
        }
        let r7 = zi_advance_headers(caller, cnt);
        if r7 == 0 {
            zo_reset();
        }
        return r7;
    }
    return zc_unknown_selector(inp);
}
@legacy;
