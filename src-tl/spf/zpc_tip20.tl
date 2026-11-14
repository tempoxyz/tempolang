// SPF zone precompiles: TIP-20 (tempo-precompiles tip20/{mod,roles,
// dispatch}.rs at tempo 446e948e) as a zone runs it: the upstream dispatch
// behind zones' TIP20Rules (crates/precompiles/src/ztip20), plus the
// internals the inbox, outbox and zone fee manager call (initialize,
// mint, burn, transfer_from, balance moves, policy checks).
//
// Layout (Solidity order, verified against tip20_slots): 0 roles[address]
// [bytes32] bool, 1 role_admins[bytes32] bytes32, 2 name, 3 symbol,
// 4 currency, 5 logo_uri (strings), 6 quote_token, 7 next_quote_token @0 +
// transfer_policy_id u64 @20, 8 total_supply, 9 balances, 10 allowances,
// 11 permit_nonces, 12 paused, 13 supply_cap, 14 _salts,
// 15 global_reward_per_token, 16 opted_in_supply u128, 17 user_reward_info.
// Rewards hooks are no-ops from T8 (rewards.rs update_rewards), which every
// zone fork is past.

const ZT_SLOT_ROLES = 0;
const ZT_SLOT_ROLE_ADMINS = 1;
const ZT_SLOT_NAME = 2;
const ZT_SLOT_SYMBOL = 3;
const ZT_SLOT_CURRENCY = 4;
const ZT_SLOT_LOGO = 5;
const ZT_SLOT_QUOTE = 6;
const ZT_SLOT_NEXT_QUOTE = 7;
const ZT_SLOT_TOTAL = 8;
const ZT_SLOT_BAL = 9;
const ZT_SLOT_ALLOW = 10;
const ZT_SLOT_NONCES = 11;
const ZT_SLOT_PAUSED = 12;
const ZT_SLOT_CAP = 13;
const ZT_SLOT_GRPT = 15;
const ZT_SLOT_OPTED = 16;
const ZT_SLOT_URI = 17;

var zt_w: u64;        // scratch words (32)
var zt_s: u64;        // string scratch (ZT_SCAP: longer than any string a block can store)
const ZT_SCAP = 1048576;
var zt_issuer: u64;   // ISSUER_ROLE word
var zt_tgt: u64;      // resolved recipient (Recipient.target)
var zt_orig: u64;     // Recipient.original_address()
var zt_virt: u64;     // 1 when the recipient was virtual

fn zt_init() -> u64 {
    zt_w = arena_alloc(32 * 32);
    zt_s = arena_alloc(ZT_SCAP + 1024);
    zt_issuer = arena_alloc(32);
    zc_w4(zt_issuer, 0x114e74f6ea3bd819, 0x998f78687bfcb11b, 0x140da08e9b7d222f, 0xa9c1f1ba1f2aa122);
    zt_tgt = arena_alloc(32);
    zt_orig = arena_alloc(32);
    zt_rb = arena_alloc(32 * 10);
    return 0;
}

fn zt_tw(k: u64) -> u64 {
    return zt_w + 32 * k;
}

fn zt_is_tip20(a: u64) -> u64 {
    return load64(a + 24) == 0 && load64(a + 16) == 0x20C00000 && load64(a + 8) == 0;
}

fn zt_slotw(d: u64, s: u64) -> u64 {
    return w_set64(d, s);
}

fn zt_bal_slot(d: u64, acct: u64) -> u64 {
    return zc_map64(d, acct, ZT_SLOT_BAL);
}

fn zt_allow_slot(d: u64, owner: u64, spender: u64) -> u64 {
    let s1 = zt_tw(31);
    zc_map64(s1, owner, ZT_SLOT_ALLOW);
    return zc_map(d, spender, s1);
}

fn zt_role_slot(d: u64, acct: u64, role: u64) -> u64 {
    let s1 = zt_tw(30);
    zc_map64(s1, acct, ZT_SLOT_ROLES);
    return zc_map(d, role, s1);
}

// ---- events ----

fn zt_emit_transfer(tok: u64, from: u64, to: u64, amount: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, 0xddf252ad1be2c89b, 0x69c2b068fc378daa, 0x952ba7f163c4a116, 0x28f55a4df523b3ef);
    w_to_be(tb, 32, from);
    w_to_be(tb, 64, to);
    let d = zc_b + 128;
    w_to_be(d, 0, amount);
    return zs_emit(tok, 3, tb, d, 32);
}

fn zt_emit_approval(tok: u64, owner: u64, spender: u64, amount: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, 0x8c5be1e5ebec7d5b, 0xd14f71427d1e84f3, 0xdd0314c0f7b2291e, 0x5b200ac8c7c3b925);
    w_to_be(tb, 32, owner);
    w_to_be(tb, 64, spender);
    let d = zc_b + 128;
    w_to_be(d, 0, amount);
    return zs_emit(tok, 3, tb, d, 32);
}

fn zt_emit_mint(tok: u64, to: u64, amount: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, 0x0f6798a560793a54, 0xc3bcfe86a93cde1e, 0x73087d944c0ea205, 0x44137d4121396885);
    w_to_be(tb, 32, to);
    let d = zc_b + 128;
    w_to_be(d, 0, amount);
    return zs_emit(tok, 2, tb, d, 32);
}

fn zt_emit_burn(tok: u64, from: u64, amount: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, 0xcc16f5dbb4873280, 0x815c1ee09dbd0673, 0x6cffcc184412cf7a, 0x71a0fdb75d397ca5);
    w_to_be(tb, 32, from);
    let d = zc_b + 128;
    w_to_be(d, 0, amount);
    return zs_emit(tok, 2, tb, d, 32);
}

// Recipient::build_virtual_transfer_event: Transfer(virtual, target, amount).
fn zt_emit_hop(tok: u64, amount: u64) -> u64 {
    if zt_virt == 0 {
        return 0;
    }
    return zt_emit_transfer(tok, zt_orig, zt_tgt, amount);
}

// ---- reads ----

fn zt_read(tok: u64, slot: u64, out: u64) -> u64 {
    return zs_sload64(tok, slot, out);
}

fn zt_paused(tok: u64) -> u64 {
    let v = zt_tw(0);
    let r = zt_read(tok, ZT_SLOT_PAUSED, v);
    if r != 0 {
        return r;
    }
    // bool decode: a stored value other than 0/1 fails from_word
    if w_fits64(v) == 0 || load64(v) > 1 {
        return zq_overflow();
    }
    if load64(v) != 0 {
        return zq_sel(0xab35696f);       // ContractPaused
    }
    return 0;
}

// check_role(account, role).
fn zt_check_role(tok: u64, acct: u64, role: u64) -> u64 {
    let s = zt_tw(1);
    zt_role_slot(s, acct, role);
    let v = zt_tw(2);
    let r = zs_sload(tok, s, v);
    if r != 0 {
        return r;
    }
    if w_is_zero(v) {
        return zq_sel(0x82b42900);       // RolesAuthError::Unauthorized
    }
    return 0;
}

// transfer_policy_id() into out (u64).
fn zt_policy_id(tok: u64, out: u64) -> u64 {
    if gas_tempo >= TEMPO_T9 {
        let st = zt_tw(3);
        let p = zp_registered(tok, st);
        if load64(st) != 0 {
            return load64(st);
        }
        if p != 0 {
            store64(out, p - 1);
            return 0;
        }
    }
    let s = zt_tw(4);
    w_set64(s, ZT_SLOT_NEXT_QUOTE);
    let v = zt_tw(5);
    let r = zs_read_packed(tok, s, 20, 8, v);
    if r != 0 {
        return r;
    }
    store64(out, load64(v));
    return 0;
}

// ensure_authorized_as for one (user, role): PolicyForbids on failure.
fn zt_authorized(tok: u64, user: u64, role: u64) -> u64 {
    let pid = zt_tw(6);
    let r = zt_policy_id(tok, pid);
    if r != 0 {
        return r;
    }
    let r2 = zp_is_authorized_as(load64(pid), user, role);
    if r2 != 0 {
        return r2;
    }
    if zp_res == 0 {
        return zq_sel(0x54cfe659);
    }
    return 0;
}

// is_transfer_authorized(from, to) -> PolicyForbids when not.
fn zt_transfer_authorized(tok: u64, from: u64, to: u64) -> u64 {
    let pid = zt_tw(6);
    let r = zt_policy_id(tok, pid);
    if r != 0 {
        return r;
    }
    let id = load64(pid);
    let r2 = zp_is_authorized_as(id, from, zp_role(ZP_ROLE_SENDER));
    if r2 != 0 {
        return r2;
    }
    let sa = zp_res;
    if gas_tempo >= TEMPO_T2 && sa == 0 {
        return zq_sel(0x54cfe659);
    }
    let r3 = zp_is_authorized_as(id, to, zp_role(ZP_ROLE_RECIPIENT));
    if r3 != 0 {
        return r3;
    }
    if sa == 0 || zp_res == 0 {
        return zq_sel(0x54cfe659);
    }
    return 0;
}

// Recipient::resolve into zt_tgt / zt_orig / zt_virt.
fn zt_resolve(to: u64) -> u64 {
    w_copy(zt_orig, to);
    let r = zp_resolve(zt_tgt, to);
    zt_virt = zp_virtual;
    return r;
}

// Recipient::validate.
fn zt_validate_recipient() -> u64 {
    if w_is_zero(zt_tgt) || zt_is_tip20(zt_tgt) {
        return zq_sel(0x9c8d2cd2);       // InvalidRecipient
    }
    return 0;
}

// ---- balance moves ----

fn zt_increment(tok: u64, acct: u64, amount: u64) -> u64 {
    let s = zt_tw(7);
    zt_bal_slot(s, acct);
    let r = zs_sinc(tok, s, amount);
    if r == ZQ_PANIC {
        return zq_sel(0xf58f733a);       // under_overflow -> SupplyCapExceeded
    }
    return r;
}

fn zt_decrement(tok: u64, acct: u64, amount: u64) -> u64 {
    let s = zt_tw(7);
    zt_bal_slot(s, acct);
    let r = zs_sdec(tok, s, amount);
    if r == ZQ_PANIC + 100 {
        let cur = zt_tw(8);
        w_copy(cur, zs_under);
        zq_sel(0x832f98b5);              // InsufficientBalance(available, required, token)
        zq_arg(cur);
        zq_arg(amount);
        return zq_arg(tok);
    }
    return r;
}

// _transfer(from, to (zt_tgt / zt_orig), amount), post-T8 path.
fn zt__transfer(tok: u64, from: u64, amount: u64) -> u64 {
    if gas_tempo < TEMPO_T8 {
        let s = zt_tw(7);
        zt_bal_slot(s, from);
        let fb = zt_tw(9);
        let r0 = zs_sload(tok, s, fb);
        if r0 != 0 {
            return r0;
        }
        if w_gt(amount, fb) {
            zq_sel(0x832f98b5);
            zq_arg(fb);
            zq_arg(amount);
            return zq_arg(tok);
        }
        let amt_s = zt_tw(19);
        w_copy(amt_s, amount);
        let fb_s = zt_tw(18);
        w_sub(fb_s, fb, amount);
        let rr = zt_rewards_on_transfer(tok, from, zt_tgt, amt_s);
        if rr != 0 {
            return rr;
        }
        let s2 = zt_tw(7);
        zt_bal_slot(s2, from);
        let r1 = zs_sstore(tok, s2, fb_s);
        if r1 != 0 {
            return r1;
        }
    } else {
        let rr2 = zt_rewards_on_transfer(tok, from, zt_tgt, amount);
        if rr2 != 0 {
            return rr2;
        }
        let r = zt_decrement(tok, from, amount);
        if r != 0 {
            return r;
        }
    }
    if w_is_zero(zt_tgt) == 0 {
        let r2 = zt_increment(tok, zt_tgt, amount);
        if r2 != 0 {
            return r2;
        }
    }
    return zt_emit_transfer(tok, from, zt_orig, amount);
}

// validate_inbound_or_block (T6+): returns status; zt_blocked = 1 when the
// inbound transfer / mint was diverted to the receive policy guard (the funds
// moved or minted into it and a claim receipt stored). mint_ts: the total
// supply word for a mint, 0 for a transfer from originator. Memo is zero on
// every zone path (inbox mint, outbox transferFrom).
var zt_blocked: u64;

fn zt_inbound(tok: u64, originator: u64, amount: u64, mint_ts: u64) -> u64 {
    zt_blocked = 0;
    if gas_tempo < TEMPO_T6 {
        return 0;
    }
    if zc_addr_eq3(zt_tgt, 0xB10C0000, 0, 0) {
        return zq_sel(0x98387502);       // ReceivePolicyGuardError::AddressReserved
    }
    let r = zp_check_receive(tok, originator, zt_tgt);
    if r != 0 {
        return r;
    }
    if zp_res == 0 {
        return 0;
    }
    return zr_divert(tok, originator, amount, mint_ts, zp_res, zp_recovery);
}

// _mint(to = zt_tgt / zt_orig, total_supply ts, amount): supply checks, rewards
// hook, total supply and balance writes, Transfer(0, to).
fn zt_mint_to(tok: u64, ts: u64, amount: u64) -> u64 {
    let ns = zt_tw(11);
    if w_add_c(ns, ts, amount) != 0 {
        return zq_overflow();
    }
    let cap = zt_tw(12);
    let r7 = zt_read(tok, ZT_SLOT_CAP, cap);
    if r7 != 0 {
        return r7;
    }
    if w_gt(ns, cap) {
        return zq_sel(0xf58f733a);
    }
    let ns_s = zt_tw(17);
    w_copy(ns_s, ns);
    let rw = zt_rewards_on_mint(tok, zt_tgt, amount);
    if rw != 0 {
        return rw;
    }
    w_copy(ns, ns_s);
    let r8 = zs_sstore64(tok, ZT_SLOT_TOTAL, ns);
    if r8 != 0 {
        return r8;
    }
    let r9 = zt_increment(tok, zt_tgt, amount);
    if r9 != 0 {
        return r9;
    }
    let z = zt_tw(13);
    w_zero(z);
    return zt_emit_transfer(tok, z, zt_orig, amount);
}

// ---- token operations used by the zone system contracts ----

// mint(msg_sender, to, amount) with AuthRole::mint_recipient().
fn zt_mint(tok: u64, sender: u64, to: u64, amount: u64) -> u64 {
    let r = zt_resolve(to);
    if r != 0 {
        return r;
    }
    let r1 = zt_check_role(tok, sender, zt_issuer);
    if r1 != 0 {
        return r1;
    }
    let ts = zt_tw(10);
    let r2 = zt_read(tok, ZT_SLOT_TOTAL, ts);
    if r2 != 0 {
        return r2;
    }
    if gas_tempo >= TEMPO_T3 {
        let r3 = zt_paused(tok);
        if r3 != 0 {
            return r3;
        }
        let r4 = zt_validate_recipient();
        if r4 != 0 {
            return r4;
        }
    }
    let r5 = zt_authorized(tok, zt_tgt, zp_role(ZP_ROLE_MINT));
    if r5 != 0 {
        return r5;
    }
    let r6 = zt_inbound(tok, sender, amount, ts);
    if r6 != 0 {
        return r6;
    }
    if zt_blocked {
        return 0;
    }
    let r10 = zt_mint_to(tok, ts, amount);
    if r10 != 0 {
        return r10;
    }
    let r11 = zt_emit_mint(tok, to, amount);
    if r11 != 0 {
        return r11;
    }
    return zt_emit_hop(tok, amount);
}

// burn(msg_sender, amount).
fn zt_burn(tok: u64, sender: u64, amount: u64) -> u64 {
    if gas_tempo >= TEMPO_T3 {
        let r = zt_paused(tok);
        if r != 0 {
            return r;
        }
    }
    let r1 = zt_check_role(tok, sender, zt_issuer);
    if r1 != 0 {
        return r1;
    }
    w_zero(zt_tgt);
    w_zero(zt_orig);
    zt_virt = 0;
    let r2 = zt__transfer(tok, sender, amount);
    if r2 != 0 {
        return r2;
    }
    let ts = zt_tw(10);
    let r3 = zt_read(tok, ZT_SLOT_TOTAL, ts);
    if r3 != 0 {
        return r3;
    }
    if w_lt(ts, amount) {
        zq_sel(0x832f98b5);
        zq_arg(ts);
        zq_arg(amount);
        return zq_arg(tok);
    }
    w_sub(ts, ts, amount);
    let r4 = zs_sstore64(tok, ZT_SLOT_TOTAL, ts);
    if r4 != 0 {
        return r4;
    }
    return zt_emit_burn(tok, sender, amount);
}

// transfer_from(spender, from, to, amount) (returns true on success).
fn zt_transfer_from(tok: u64, spender: u64, from: u64, to: u64, amount: u64) -> u64 {
    let r = zt_resolve(to);
    if r != 0 {
        return r;
    }
    let r1 = zt_paused(tok);
    if r1 != 0 {
        return r1;
    }
    let r2 = zt_validate_recipient();
    if r2 != 0 {
        return r2;
    }
    let r3 = zt_transfer_authorized(tok, from, zt_tgt);
    if r3 != 0 {
        return r3;
    }
    // consume_allowance
    let s = zt_tw(14);
    zt_allow_slot(s, from, spender);
    let al = zt_tw(15);
    let r4 = zs_sload(tok, s, al);
    if r4 != 0 {
        return r4;
    }
    if w_gt(amount, al) {
        return zq_sel(0x13be252b);       // InsufficientAllowance
    }
    let m = zt_tw(16);
    w_zero(m);
    w_not(m, m);
    if w_eq(al, m) == 0 {
        w_sub(al, al, amount);
        let s2 = zt_tw(14);
        zt_allow_slot(s2, from, spender);
        let r5 = zs_sstore(tok, s2, al);
        if r5 != 0 {
            return r5;
        }
    }
    let r6 = zt_inbound(tok, from, amount, 0);
    if r6 != 0 {
        return r6;
    }
    if zt_blocked {
        return 0;
    }
    let r7 = zt__transfer(tok, from, amount);
    if r7 != 0 {
        return r7;
    }
    return zt_emit_hop(tok, amount);
}

fn zt_write_string(tok: u64, slot: u64, src: u64, n: u64) -> u64 {
    let s = zt_tw(17);
    w_set64(s, slot);
    return zs_write_string(tok, s, src, n, 0);
}

// RolesAuthEvent::role_membership_updated(role, account, sender, has).
fn zt_emit_role(tok: u64, role: u64, acct: u64, sender: u64, has: u64) -> u64 {
    let tb = zc_b;
    zc_be32c(tb, 0x4811f35680ba814b, 0xed6b0b926a2949c8, 0xa1000f4f2443cfe9, 0x978745d46a251aec);
    w_to_be(tb, 32, role);
    w_to_be(tb, 64, acct);
    w_to_be(tb, 96, sender);
    let d = zc_b + 128;
    let t = zt_tw(18);
    w_set64(t, has);
    w_to_be(d, 0, t);
    return zs_emit(tok, 4, tb, d, 32);
}

// grant_role_internal(account, role).
fn zt_grant_role(tok: u64, acct: u64, role: u64) -> u64 {
    let s = zt_tw(19);
    zt_role_slot(s, acct, role);
    let one = zt_tw(20);
    w_set64(one, 1);
    return zs_sstore(tok, s, one);
}

// initialize(msg_sender, name, symbol, currency, quote_token, admin).
fn zt_initialize(tok: u64, sender: u64, nm: u64, nn: u64, sy: u64, sn: u64, cu: u64, cn: u64, quote: u64, admin: u64) -> u64 {
    let r = zs_initialize(tok);
    if r != 0 {
        return r;
    }
    let r1 = zt_write_string(tok, ZT_SLOT_NAME, nm, nn);
    if r1 != 0 {
        return r1;
    }
    let r2 = zt_write_string(tok, ZT_SLOT_SYMBOL, sy, sn);
    if r2 != 0 {
        return r2;
    }
    let r3 = zt_write_string(tok, ZT_SLOT_CURRENCY, cu, cn);
    if r3 != 0 {
        return r3;
    }
    let r4 = zs_sstore64(tok, ZT_SLOT_QUOTE, quote);
    if r4 != 0 {
        return r4;
    }
    let s = zt_tw(21);
    w_set64(s, ZT_SLOT_NEXT_QUOTE);
    let r5 = zs_write_packed(tok, s, 0, 20, quote);
    if r5 != 0 {
        return r5;
    }
    let cap = zt_tw(22);
    w_store4(cap, ZC_MAX, ZC_MAX, 0, 0);
    let r6 = zs_sstore64(tok, ZT_SLOT_CAP, cap);
    if r6 != 0 {
        return r6;
    }
    if gas_tempo >= TEMPO_T9 {
        let r7 = zp_set_token_policy(tok, 1);
        if r7 != 0 {
            return r7;
        }
    } else {
        let one = zt_tw(23);
        w_set64(one, 1);
        let s2 = zt_tw(21);
        w_set64(s2, ZT_SLOT_NEXT_QUOTE);
        let r8 = zs_write_packed(tok, s2, 20, 8, one);
        if r8 != 0 {
            return r8;
        }
    }
    // initialize_roles: role_admins[UNGRANTABLE] = UNGRANTABLE
    let ug = zt_tw(24);
    w_zero(ug);
    w_not(ug, ug);
    let s3 = zt_tw(25);
    zc_map64(s3, ug, ZT_SLOT_ROLE_ADMINS);
    let r9 = zs_sstore(tok, s3, ug);
    if r9 != 0 {
        return r9;
    }
    // grant_default_admin(msg_sender, admin)
    let z = zt_tw(26);
    w_zero(z);
    let r10 = zt_grant_role(tok, admin, z);
    if r10 != 0 {
        return r10;
    }
    let z2 = zt_tw(26);
    w_zero(z2);
    return zt_emit_role(tok, z2, admin, sender, 1);
}

// is_initialized(): 1 / 0, or an error kind << 8.
fn zt_is_initialized(tok: u64) -> u64 {
    let r = zs_is_initialized(tok);
    if r >= 256 {
        return r;
    }
    return r - 1;
}

// ---- external dispatch (TIP20Token::call behind zone TIP20Rules) ----

// Argument type codes for za_check (4 bits each, first argument lowest).
const ZA_ADDR = 1;
const ZA_U256 = 2;
const ZA_U64 = 3;
const ZA_U8 = 4;
const ZA_B32 = 5;
const ZA_STR = 6;
const ZA_BOOL = 7;
const ZA_U128 = 8;
const ZA_U32 = 9;
const ZA_BYTES = 10;

// Validates the calldata body against nargs arguments of types (packed
// codes): 0 ok, 1 decode error. Static types and dynamic bytes/string only.
fn za_check(types: u64, nargs: u64) -> u64 {
    if za_n < 32 * nargs {
        return 1;
    }
    let next = 32 * nargs;
    let i = 0;
    let t = zc_tw(31);
    while i < nargs fuel 16 {
        let ty = (types >> (4 * i)) & 15;
        let off = 32 * i;
        if ty == ZA_ADDR {
            if za_addr(t, off) != 0 {
                return 1;
            }
        } else if ty == ZA_U64 {
            if za_uint(t, off, 64) != 0 {
                return 1;
            }
        } else if ty == ZA_U8 {
            if za_uint(t, off, 8) != 0 {
                return 1;
            }
        } else if ty == ZA_U128 {
            if za_uint(t, off, 128) != 0 {
                return 1;
            }
        } else if ty == ZA_U32 {
            if za_uint(t, off, 32) != 0 {
                return 1;
            }
        } else if ty == ZA_BOOL {
            if za_bool(t, off) != 0 {
                return 1;
            }
        } else if ty == ZA_STR || ty == ZA_BYTES {
            let o = za_u64_at(off);
            if za_strict && o != next {
                return 1;
            }
            if o == ZC_MAX || o > za_n || za_n - o < 32 {
                return 1;
            }
            let len = za_u64_at(o);
            if len == ZC_MAX || len > za_n - o - 32 {
                return 1;
            }
            let padded = (len + 31) / 32 * 32;
            if za_strict {
                if padded > za_n - o - 32 {
                    return 1;
                }
                let j = len;
                while j < padded fuel 32 {
                    if load8(za_p + o + 32 + j) != 0 {
                        return 1;
                    }
                    j = j + 1;
                }
            }
            next = o + 32 + padded;
        }
        i = i + 1;
    }
    if za_strict && za_trail == 0 && za_n != next {
        return 1;
    }
    return 0;
}

// The ITIP20 + IRolesAuth selector table: returns (gate << 56) | (nargs << 48) | types,
// or 0 when sel is not an ITIP20 selector; zt_roles = 1 for IRolesAuth.
// gate: 0 none, 2 since T2, 5 since T5, 12 since T12.
var zt_kind: u64;     // classification for TIP20Rules: 1 view/allowed, 2 blocked, 3 burnAt, 4 balanceOf, 5 allowance, 6 nonces
var zt_roles: u64;

fn zt_sig(sel: u64) -> u64 {
    zt_roles = 0;
    zt_kind = 1;
    let A = ZA_ADDR;
    let U = ZA_U256;
    if sel == 0x06fdde03 || sel == 0x95d89b41 || sel == 0x313ce567 || sel == 0x18160ddd || sel == 0x217a4b70 || sel == 0x7d0819b7 || sel == 0xe5a6b10f || sel == 0x8f770ad0 || sel == 0x5c975abb || sel == 0x9c4bad29 || sel == 0x389ed267 || sel == 0x309756fb || sel == 0x82aefa24 || sel == 0x32ad9be8 {
        return 0;   // nullary views (handled by zt_sig0)
    }
    if sel == 0x70a08231 {
        zt_kind = 4;
        return (1 << 48) | A;
    }
    if sel == 0xdd62ed3e {
        zt_kind = 5;
        return (2 << 48) | A | (A << 4);
    }
    if sel == 0x095ea7b3 {
        return (2 << 48) | A | (U << 4);
    }
    if sel == 0x6bb38b28 {
        return 5 << 56;
    }
    if sel == 0xc6990381 {
        return 12 << 56;
    }
    if sel == 0xd505accf {
        return (2 << 56) | (7 << 48) | A | (A << 4) | (U << 8) | (U << 12) | (ZA_U8 << 16) | (ZA_B32 << 20) | (ZA_B32 << 24);
    }
    if sel == 0x7ecebe00 {
        zt_kind = 6;
        return (2 << 56) | (1 << 48) | A;
    }
    if sel == 0x3644e515 {
        return 2 << 56;
    }
    zt_kind = 2;
    if sel == 0xa9059cbb || sel == 0x40c10f19 || sel == 0xec0cf3dc {
        return (2 << 48) | A | (U << 4);
    }
    if sel == 0x9803f216 {
        zt_kind = 3;
        return (12 << 56) | (2 << 48) | A | (U << 4);
    }
    if sel == 0x23b872dd {
        return (3 << 48) | A | (A << 4) | (U << 8);
    }
    if sel == 0x42966c68 || sel == 0x940a4e45 || sel == 0xb6a3f59a {
        return (1 << 48) | U;
    }
    if sel == 0xc30ff6df {
        return (5 << 56) | (1 << 48) | ZA_STR;
    }
    if sel == 0xe44f0b12 || sel == 0x95777d59 {
        return (3 << 48) | A | (U << 4) | (ZA_B32 << 8);
    }
    if sel == 0x38f23b0b {
        return (2 << 48) | U | (ZA_B32 << 4);
    }
    if sel == 0x929c2539 {
        return (4 << 48) | A | (A << 4) | (U << 8) | (ZA_B32 << 12);
    }
    if sel == 0xfd5e9420 {
        return (1 << 48) | ZA_U64;
    }
    if sel == 0x4593223f || sel == 0xe521136f || sel == 0x360b8ed9 || sel == 0xf6ed2017 {
        return (1 << 48) | A;
    }
    if sel == 0x8456cb59 || sel == 0x3f4ba83a || sel == 0x638bc4a3 || sel == 0x372500ab || sel == 0x8ef39dce || sel == 0x726ce324 {
        return 1 << 47;  // nullary blocked (marker bit, nargs 0)
    }
    // IRolesAuth
    zt_roles = 1;
    if sel == 0xac4ab3fb {
        zt_kind = 1;
        return (2 << 48) | A | (ZA_B32 << 4);
    }
    if sel == 0x248a9ca3 {
        zt_kind = 1;
        return (1 << 48) | ZA_B32;
    }
    zt_kind = 2;
    if sel == 0x2f2ff15d || sel == 0xd547741f {
        return (2 << 48) | ZA_B32 | (A << 4);
    }
    if sel == 0x8bb9c5bf {
        return (1 << 48) | ZA_B32;
    }
    if sel == 0x1e4e0091 {
        return (2 << 48) | ZA_B32 | (ZA_B32 << 4);
    }
    zt_kind = 0;
    return 0;
}

// 1 when sel is one of the nullary always-allowed views.
fn zt_sig0(sel: u64) -> u64 {
    return sel == 0x06fdde03 || sel == 0x95d89b41 || sel == 0x313ce567 || sel == 0x18160ddd || sel == 0x217a4b70 || sel == 0x7d0819b7 || sel == 0xe5a6b10f || sel == 0x8f770ad0 || sel == 0x5c975abb || sel == 0x9c4bad29 || sel == 0x389ed267 || sel == 0x309756fb || sel == 0x82aefa24 || sel == 0x32ad9be8;
}

// Selector of calldata (n >= 4) as a u64.
fn zc_sel(inp: u64) -> u64 {
    return (load8(inp) << 24) | (load8(inp + 1) << 16) | (load8(inp + 2) << 8) | load8(inp + 3);
}

// 1 when the selector is a known ITIP20/IRolesAuth one; sets zt_desc.
var zt_desc: u64;

fn zt_known(sel: u64) -> u64 {
    if zt_sig0(sel) {
        zt_desc = 0;
        zt_kind = 1;
        zt_roles = 0;
        return 1;
    }
    zt_desc = zt_sig(sel);
    return zt_kind != 0;
}

// Decodes the arguments of the known selector (za_begin done): 0 ok, 1 error.
fn zt_decode_ok() -> u64 {
    let nargs = (zt_desc >> 48) & 255;
    return za_check(zt_desc & 0xffffffffffff, nargs);
}

// TIP20Rules::admit (zones ztip20/mod.rs). Returns 0 Continue, else ZQ_REV
// with revert data set (Unauthorized or privacy check).
fn zt_admit(inp: u64, n: u64, caller: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    let sel = zc_sel(inp);
    if zt_known(sel) == 0 {
        return 0;
    }
    za_begin(inp, n);
    if zt_decode_ok() != 0 {
        return 0;     // Continue: upstream reports the decode error
    }
    if zt_kind == 1 {
        return 0;
    }
    let t = zt_tw(27);
    if zt_kind == 4 || zt_kind == 6 {
        za_addr(t, 0);
        if w_eq(t, caller) {
            return 0;
        }
        return zq_sel(0x82b42900);
    }
    if zt_kind == 5 {
        za_addr(t, 0);
        if w_eq(t, caller) {
            return 0;
        }
        za_addr(t, 32);
        if w_eq(t, caller) {
            return 0;
        }
        return zq_sel(0x82b42900);
    }
    if zt_kind == 3 {
        if gas_tempo >= TEMPO_T12 {
            return zq_sel(0x82b42900);
        }
        return 0;
    }
    return zq_sel(0x82b42900);
}

// TIP20Rules::fixed_gas: transfer, transferFrom, transferWithMemo,
// transferFromWithMemo, approve, permit -> 100000.
fn zt_fixed_gas(inp: u64, n: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    let sel = zc_sel(inp);
    if sel == 0xa9059cbb || sel == 0x23b872dd || sel == 0x95777d59 || sel == 0x929c2539 || sel == 0x095ea7b3 || sel == 0xd505accf {
        return 100000;
    }
    return 0;
}

// Encodes a string read from storage slot as the ABI return (string).
fn zt_ret_string(tok: u64, slot: u64) -> u64 {
    let s = zt_tw(28);
    w_set64(s, slot);
    let r = zs_read_string(tok, s, zt_s, ZT_SCAP);
    if r != 0 {
        return r;
    }
    zo_reset();
    zo_u64(32);
    return zo_dyn(zt_s, zs_slen);
}

fn zt_ret_word(w: u64) -> u64 {
    zo_reset();
    return zo_word(w);
}

fn zt_ret_slot(tok: u64, slot: u64) -> u64 {
    let v = zt_tw(29);
    let r = zt_read(tok, slot, v);
    if r != 0 {
        return r;
    }
    return zt_ret_word(v);
}

// TIP20Token::call(calldata, msg_sender) for the entry points a zone can
// reach (the rest are rejected by zt_admit before this runs). Output in
// zc_out on success; returns 0 or a ZQ_* kind.
fn zt_call(tok: u64, inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    let ini = zt_is_initialized(tok);
    if ini >= 256 {
        if gas_tempo >= TEMPO_T4 {
            return ini >> 8;
        }
        ini = 0;
    }
    if ini == 0 {
        return zq_sel(0x1c72fad4);       // Uninitialized
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    if zt_known(sel) == 0 {
        return zc_unknown_selector(inp);
    }
    let gate = zt_desc >> 56;
    if gate != 0 {
        let f = TEMPO_T2;
        if gate == 5 {
            f = TEMPO_T5;
        } else if gate == 12 {
            f = TEMPO_T12;
        }
        if gas_tempo < f {
            return zc_unknown_selector(inp);
        }
    }
    za_begin(inp, n);
    if zt_decode_ok() != 0 {
        return zq_rev_empty();
    }
    let t = zt_tw(27);
    if sel == 0x06fdde03 {
        return zt_ret_string(tok, ZT_SLOT_NAME);
    }
    if sel == 0x95d89b41 {
        return zt_ret_string(tok, ZT_SLOT_SYMBOL);
    }
    if sel == 0xe5a6b10f {
        return zt_ret_string(tok, ZT_SLOT_CURRENCY);
    }
    if sel == 0x6bb38b28 {
        return zt_ret_string(tok, ZT_SLOT_LOGO);
    }
    if sel == 0x313ce567 {
        w_set64(t, 6);
        return zt_ret_word(t);
    }
    if sel == 0x18160ddd {
        return zt_ret_slot(tok, ZT_SLOT_TOTAL);
    }
    if sel == 0x8f770ad0 {
        return zt_ret_slot(tok, ZT_SLOT_CAP);
    }
    if sel == 0x217a4b70 {
        return zt_ret_slot(tok, ZT_SLOT_QUOTE);
    }
    if sel == 0x5c975abb {
        let v = zt_tw(29);
        let rp = zt_read(tok, ZT_SLOT_PAUSED, v);
        if rp != 0 {
            return rp;
        }
        if w_fits64(v) == 0 || load64(v) > 1 {
            return zq_overflow();
        }
        return zt_ret_word(v);
    }
    if sel == 0x7d0819b7 {
        let s = zt_tw(28);
        w_set64(s, ZT_SLOT_NEXT_QUOTE);
        let v2 = zt_tw(29);
        let rq = zs_read_packed(tok, s, 0, 20, v2);
        if rq != 0 {
            return rq;
        }
        return zt_ret_word(v2);
    }
    if sel == 0x9c4bad29 {
        let pid = zt_tw(26);
        let rpid = zt_policy_id(tok, pid);
        if rpid != 0 {
            return rpid;
        }
        w_set64(t, load64(pid));
        return zt_ret_word(t);
    }
    if sel == 0x389ed267 {
        zc_w4(t, 0x139c2898040ef169, 0x10dc9f44dc697df7, 0x9363da767d8bc92f, 0x2e310312b816e46d);
        return zt_ret_word(t);
    }
    if sel == 0x309756fb {
        zc_w4(t, 0x265b220c5a8891ef, 0xdd9e1b1b7fa72f25, 0x7bd5169f8d87e319, 0xcf3dad6ff52b94ae);
        return zt_ret_word(t);
    }
    if sel == 0x82aefa24 {
        return zt_ret_word(zt_issuer);
    }
    if sel == 0x32ad9be8 {
        zc_w4(t, 0x7408fdc0d31c7bcb, 0x349eab611f5d1168, 0xacd4303574993f8c, 0xdc98b1cd18c41cae);
        return zt_ret_word(t);
    }
    if sel == 0xc6990381 {
        zc_w4(t, 0x39f6ee57cf2acaf8, 0xeab1056c2dcc3068, 0xf1f3d6a61e4777cf, 0x2bfdad7b1df90a27);
        return zt_ret_word(t);
    }
    if sel == 0x70a08231 {
        za_addr(t, 0);
        let s3 = zt_tw(28);
        zt_bal_slot(s3, t);
        let v3 = zt_tw(29);
        let rb = zs_sload(tok, s3, v3);
        if rb != 0 {
            return rb;
        }
        return zt_ret_word(v3);
    }
    if sel == 0xdd62ed3e {
        let o = zt_tw(25);
        za_addr(o, 0);
        za_addr(t, 32);
        let s4 = zt_tw(28);
        zt_allow_slot(s4, o, t);
        let v4 = zt_tw(29);
        let ra = zs_sload(tok, s4, v4);
        if ra != 0 {
            return ra;
        }
        return zt_ret_word(v4);
    }
    if sel == 0x7ecebe00 {
        za_addr(t, 0);
        let s5 = zt_tw(28);
        zc_map64(s5, t, ZT_SLOT_NONCES);
        let v5 = zt_tw(29);
        let rn = zs_sload(tok, s5, v5);
        if rn != 0 {
            return rn;
        }
        return zt_ret_word(v5);
    }
    if sel == 0xac4ab3fb {
        let acct = zt_tw(25);
        za_addr(acct, 0);
        za_word(t, 32);
        let s6 = zt_tw(28);
        zt_role_slot(s6, acct, t);
        let v6 = zt_tw(29);
        let rh = zs_sload(tok, s6, v6);
        if rh != 0 {
            return rh;
        }
        if w_fits64(v6) == 0 || load64(v6) > 1 {
            return zq_overflow();
        }
        return zt_ret_word(v6);
    }
    if sel == 0x248a9ca3 {
        za_word(t, 0);
        let s7 = zt_tw(28);
        zc_map64(s7, t, ZT_SLOT_ROLE_ADMINS);
        let v7 = zt_tw(29);
        let rr = zs_sload(tok, s7, v7);
        if rr != 0 {
            return rr;
        }
        return zt_ret_word(v7);
    }
    if sel == 0x095ea7b3 {
        if zc_static {
            return zc_reject_static();
        }
        let sp = zt_tw(25);
        za_addr(sp, 0);
        let am = zt_tw(24);
        za_word(am, 32);
        let s8 = zt_tw(28);
        zt_allow_slot(s8, caller, sp);
        let old = zt_tw(23);
        let rl = zs_sload(tok, s8, old);
        if rl != 0 {
            return rl;
        }
        let rk = zk_authorize_approve(caller, tok, old, am);
        if rk != 0 {
            return rk;
        }
        let s9 = zt_tw(28);
        zt_allow_slot(s9, caller, sp);
        let rs = zs_sstore(tok, s9, am);
        if rs != 0 {
            return rs;
        }
        let re = zt_emit_approval(tok, caller, sp, am);
        if re != 0 {
            return re;
        }
        w_set64(t, 1);
        return zt_ret_word(t);
    }
    if sel == 0x3644e515 {
        let ds = zt_tw(22);
        let rd = zt_domain_separator(tok, ds);
        if rd != 0 {
            return rd;
        }
        return zt_ret_word(ds);
    }
    if sel == 0xd505accf {
        if zc_static {
            return zc_reject_static();
        }
        let rpm = zt_permit(tok);
        if rpm != 0 {
            return rpm;
        }
        zo_reset();
        return 0;
    }
    if sel == 0x9803f216 {
        return zc_unknown_selector(inp);   // pre-T12 burnAt (gated above at T12+ by zt_admit)
    }
    // Every other entry point is rejected by TIP20Rules before dispatch.
    return zq_fatal_set(51);
}

// domain_separator(): keccak(EIP712_DOMAIN_TYPEHASH, keccak(name), VERSION_HASH, chainId, token).
fn zt_domain_separator(tok: u64, out: u64) -> u64 {
    let s = zt_tw(21);
    w_set64(s, ZT_SLOT_NAME);
    let r = zs_read_string(tok, s, zt_s, ZT_SCAP);
    if r != 0 {
        return r;
    }
    let nh = zt_tw(20);
    let r1 = zs_keccak_w(nh, zt_s, zs_slen);
    if r1 != 0 {
        return r1;
    }
    let b = zt_s;
    zc_be32c(b, 0x8b73c3c69bb8fe3d, 0x512ecc4cf759cc79, 0x239f7b179b0ffaca, 0xa9a75d522b39400f);
    w_to_be(b, 32, nh);
    zc_be32c(b + 64, 0xc89efdaa54c0f20c, 0x7adf612882df0950, 0xf5a951637e0307cd, 0xcb4c672f298b8bc6);
    let cid = zt_tw(19);
    w_set64(cid, zc_chain_id());
    w_to_be(b, 96, cid);
    w_to_be(b, 128, tok);
    return zs_keccak_w(out, b, 160);
}

// permit(owner, spender, value, deadline, v, r, s) (EIP-2612, T2+).
fn zt_permit(tok: u64) -> u64 {
    let owner = zt_tw(10);
    za_addr(owner, 0);
    let spender = zt_tw(11);
    za_addr(spender, 32);
    let value = zt_tw(12);
    za_word(value, 64);
    let deadline = zt_tw(13);
    za_word(deadline, 96);
    let vv = za_un(128, 8);
    if w_gt(zc_timestamp_w(), deadline) {
        return zq_sel(0x1a15a3cc);       // PermitExpired
    }
    let ns = zt_tw(14);
    zc_map64(ns, owner, ZT_SLOT_NONCES);
    let nonce = zt_tw(15);
    let r = zs_sload(tok, ns, nonce);
    if r != 0 {
        return r;
    }
    let b = zt_s + 256;
    zc_be32c(b, 0x6e71edae12b1b97f, 0x4d1f60370fef1010, 0x5fa2faae0126114a, 0x169c64845d6126c9);
    w_to_be(b, 32, owner);
    w_to_be(b, 64, spender);
    w_to_be(b, 96, value);
    w_to_be(b, 128, nonce);
    w_to_be(b, 160, deadline);
    let sh = zt_tw(16);
    let r1 = zs_keccak_w(sh, b, 192);
    if r1 != 0 {
        return r1;
    }
    let ds = zt_tw(17);
    let r2 = zt_domain_separator(tok, ds);
    if r2 != 0 {
        return r2;
    }
    let m = zt_s + 512;
    store8(m, 0x19);
    store8(m + 1, 0x01);
    w_to_be(m, 2, ds);
    w_to_be(m, 34, sh);
    let dg = zt_tw(18);
    let r3 = zs_keccak_w(dg, m, 66);
    if r3 != 0 {
        return r3;
    }
    // recover_signer: ECRECOVER_GAS, v in {27, 28}, low-s secp256k1 recovery, non-zero signer
    let r4 = zc_use(3000);
    if r4 != 0 {
        return r4;
    }
    if vv != 27 && vv != 28 {
        return zq_sel(0x8baa579f);       // InvalidSignature
    }
    let signer = zt_tw(19);
    if zc_recover(dg, za_p + 160, za_p + 192, vv - 27, signer) == 0 {
        return zq_sel(0x8baa579f);
    }
    if w_eq(signer, owner) == 0 {
        return zq_sel(0x8baa579f);
    }
    let one = zt_tw(20);
    w_set64(one, 1);
    if w_add_c(nonce, nonce, one) != 0 {
        return zq_overflow();
    }
    let ns2 = zt_tw(14);
    zc_map64(ns2, owner, ZT_SLOT_NONCES);
    let r5 = zs_sstore(tok, ns2, nonce);
    if r5 != 0 {
        return r5;
    }
    let asl = zt_tw(21);
    zt_allow_slot(asl, owner, spender);
    let r6 = zs_sstore(tok, asl, value);
    if r6 != 0 {
        return r6;
    }
    return zt_emit_approval(tok, owner, spender, value);
}

// ---- rewards (rewards.rs), active before T8 ----

// Reads user_reward_info[holder] into words b, b+32, b+64 (recipient, reward_per_token, reward_balance).
fn zt_uri_read(tok: u64, holder: u64, b: u64) -> u64 {
    let s = zt_tw(26);
    zc_map64(s, holder, ZT_SLOT_URI);
    let k = 0;
    while k < 3 fuel 3 {
        let r = zs_sload(tok, s, b + 32 * k);
        if r != 0 {
            return r;
        }
        zc_add64(s, s, 1);
        k = k + 1;
    }
    store64(b + 24, 0);
    store64(b + 16, load64(b + 16) & 0xffffffff);
    return 0;
}

// Struct store of user_reward_info[holder] (pre-T4: each slot group loaded first).
fn zt_uri_write(tok: u64, holder: u64, b: u64) -> u64 {
    let s = zt_tw(26);
    zc_map64(s, holder, ZT_SLOT_URI);
    let k = 0;
    while k < 3 fuel 3 {
        if gas_tempo < TEMPO_T4 && k == 0 {
            let t = zt_tw(25);
            let r0 = zs_sload(tok, s, t);
            if r0 != 0 {
                return r0;
            }
        }
        let r = zs_sstore(tok, s, b + 32 * k);
        if r != 0 {
            return r;
        }
        zc_add64(s, s, 1);
        k = k + 1;
    }
    return 0;
}

var zt_rb: u64;   // reward scratch: holder info (3 words), delegate info (3 words), 4 temps

// update_rewards(holder): delegate address into out; no-op from T8.
fn zt_update_rewards(tok: u64, holder: u64, out: u64) -> u64 {
    w_zero(out);
    if gas_tempo >= TEMPO_T8 {
        return 0;
    }
    let info = zt_rb;
    let r = zt_uri_read(tok, holder, info);
    if r != 0 {
        return r;
    }
    let g = zt_rb + 192;
    let r1 = zt_read(tok, ZT_SLOT_GRPT, g);
    if r1 != 0 {
        return r1;
    }
    if w_lt(g, info + 32) {
        return zq_overflow();
    }
    let delta = zt_rb + 224;
    w_sub(delta, g, info + 32);
    if w_is_zero(delta) == 0 {
        if w_is_zero(info) == 0 {
            let s = zt_tw(7);
            zt_bal_slot(s, holder);
            let bal = zt_rb + 256;
            let r2 = zs_sload(tok, s, bal);
            if r2 != 0 {
                return r2;
            }
            let prod = zt_rb + 288;
            w_mul(prod, bal, delta);
            if w_is_zero(bal) == 0 {
                let chk = zt_tw(25);
                w_div(chk, prod, bal);
                if w_eq(chk, delta) == 0 {
                    return zq_overflow();
                }
            }
            let acc = zt_tw(25);
            w_set64(acc, 1000000000000000000);
            w_div(prod, prod, acc);
            if w_eq(info, holder) {
                if w_add_c(info + 64, info + 64, prod) != 0 {
                    return zq_overflow();
                }
            } else {
                let di = zt_rb + 96;
                let dlg = zt_tw(24);
                w_copy(dlg, info);
                let r3 = zt_uri_read(tok, dlg, di);
                if r3 != 0 {
                    return r3;
                }
                if w_add_c(di + 64, di + 64, prod) != 0 {
                    return zq_overflow();
                }
                let r4 = zt_uri_write(tok, dlg, di);
                if r4 != 0 {
                    return r4;
                }
            }
        }
        w_copy(info + 32, g);
        let r5 = zt_uri_write(tok, holder, info);
        if r5 != 0 {
            return r5;
        }
    }
    w_copy(out, info);
    return 0;
}

// opted_in_supply += / -= amount (u128, checked; a stored value > u128 is a panic).
fn zt_opted_adjust(tok: u64, amount: u64, add: u64) -> u64 {
    let v = zt_tw(23);
    let r = zt_read(tok, ZT_SLOT_OPTED, v);
    if r != 0 {
        return r;
    }
    if zc_fits_bits(v, 128) == 0 {
        return zq_overflow();
    }
    if add {
        if w_add_c(v, v, amount) != 0 {
            return zq_overflow();
        }
    } else {
        if w_lt(v, amount) {
            return zq_overflow();
        }
        w_sub(v, v, amount);
    }
    if zc_fits_bits(v, 128) == 0 {
        return zq_overflow();
    }
    return zs_sstore64(tok, ZT_SLOT_OPTED, v);
}

fn zt_rewards_on_mint(tok: u64, to: u64, amount: u64) -> u64 {
    if gas_tempo >= TEMPO_T8 {
        return 0;
    }
    let d = zt_tw(22);
    let r = zt_update_rewards(tok, to, d);
    if r != 0 {
        return r;
    }
    if w_is_zero(d) {
        return 0;
    }
    return zt_opted_adjust(tok, amount, 1);
}

fn zt_rewards_on_transfer(tok: u64, from: u64, to: u64, amount: u64) -> u64 {
    if gas_tempo >= TEMPO_T8 {
        return 0;
    }
    let fd = zt_tw(21);
    let td = zt_tw(22);
    let tt = zt_tw(20);
    w_copy(tt, to);
    let r = zt_update_rewards(tok, from, fd);
    if r != 0 {
        return r;
    }
    let fz = w_is_zero(fd);
    let r1 = zt_update_rewards(tok, tt, td);
    if r1 != 0 {
        return r1;
    }
    let tz = w_is_zero(td);
    if fz == 0 {
        if tz {
            return zt_opted_adjust(tok, amount, 0);
        }
    } else if tz == 0 {
        return zt_opted_adjust(tok, amount, 1);
    }
    return 0;
}
@legacy;
