// SPF zone precompiles: TIP-403 registry (tempo-precompiles
// tip403_registry/mod.rs) as TIP-20 and the inbox use it internally, the
// TIP-1022 address registry's recipient resolution, and the zone call rule
// of tip403_proxy (zones crates/precompiles/src/tip403_proxy): an external
// call is admitted only for caller 0, and then forwarded to the registry's
// dispatch (not ported: see zp_dispatch).
//
// Registry layout (contract at 0x403C..): 0 policy_id_counter u64,
// 1 policy_records[u64] -> {base: {policy_type u8 @0, admin @1}, compound:
// {sender u64 @0, recipient u64 @8, mint_recipient u64 @16}}, 2 policy_set
// [u64][address] bool, 3 receive_policies[address] -> {config: {has u8 @0,
// sender_policy_id u64 @1, sender_policy_type u8 @9, token_filter_id u64 @10,
// token_filter_type u8 @18, recovery_mode u8 @19}, recovery_address},
// 4 token_transfer_policies[address] -> {policy_id u64 @0, is_set bool @8}.

const ZP_ROLE_TRANSFER = 0;
const ZP_ROLE_SENDER = 1;
const ZP_ROLE_RECIPIENT = 2;
const ZP_ROLE_MINT = 3;

var zp_reg: u64;      // TIP403_REGISTRY_ADDRESS word
var zp_w: u64;        // scratch words (16)
var zp_res: u64;      // last bool result

fn zp_init() -> u64 {
    zp_reg = arena_alloc(32);
    zc_addr3(zp_reg, 0x403C0000, 0, 0);
    zp_w = arena_alloc(32 * 16);
    zp_cfg = arena_alloc(32);
    zp_recovery = arena_alloc(32);
    return 0;
}

fn zp_tw(k: u64) -> u64 {
    return zp_w + 32 * k;
}

// AuthRole::sender() etc. (pre-T2: Transfer).
fn zp_role(r: u64) -> u64 {
    if gas_tempo >= TEMPO_T2 {
        return r;
    }
    return ZP_ROLE_TRANSFER;
}

// registered_token_transfer_policy_id: returns 1 + policy id, or 0 when unset.
fn zp_registered(token: u64, st: u64) -> u64 {
    let s = zp_tw(0);
    zc_map64(s, token, 4);
    let v = zp_tw(1);
    let r = zs_sload(zp_reg, s, v);
    store64(st, r);
    if r != 0 {
        return 0;
    }
    let is_set = (load64(v + 8) & 255) != 0;
    if is_set {
        return 1 + load64(v);
    }
    return 0;
}

// token_transfer_policies[token].write({policy_id, is_set: true}): struct
// store, one packed slot written whole (T4+: from zero).
fn zp_set_token_policy(token: u64, policy: u64) -> u64 {
    let s = zp_tw(0);
    zc_map64(s, token, 4);
    let v = zp_tw(1);
    if gas_tempo >= TEMPO_T4 {
        w_zero(v);
    } else {
        let r = zs_sload(zp_reg, s, v);
        if r != 0 {
            return r;
        }
    }
    store64(v, policy);
    store64(v + 8, (load64(v + 8) & 0xffffffffffffff00) | 1);
    return zs_sstore(zp_reg, s, v);
}

// get_policy_data: zp_ptype / zp_padmin_zero set; status.
var zp_ptype: u64;
var zp_pdefault: u64;

fn zp_counter(out: u64) -> u64 {
    let c = zp_tw(2);
    let r = zs_sload64(zp_reg, 0, c);
    if r != 0 {
        return r;
    }
    let v = load64(c);   // u64 field alone in slot 0
    if v < 2 {
        v = 2;
    }
    store64(out, v);
    return 0;
}

fn zp_record_slot(d: u64, id: u64) -> u64 {
    let k = zp_tw(3);
    w_set64(k, id);
    return zc_map64(d, k, 1);
}

fn zp_policy_data(id: u64) -> u64 {
    let s = zp_tw(4);
    zp_record_slot(s, id);
    let v = zp_tw(5);
    let r = zs_sload(zp_reg, s, v);
    if r != 0 {
        return r;
    }
    zp_ptype = load64(v) & 255;
    // admin = bytes 1..21
    let a = zp_tw(6);
    zc_extract(a, v, 1, 20);
    zp_pdefault = zp_ptype == 0 && w_is_zero(a);
    if gas_tempo >= TEMPO_T2 && zp_pdefault {
        let cnt = zp_tw(7);
        let r2 = zp_counter(cnt);
        if r2 != 0 {
            return r2;
        }
        if id >= load64(cnt) {
            return zq_sel(0x720caa4f);   // PolicyNotFound
        }
    }
    return 0;
}

// PolicyData::policy_type() validity: 0 ok (zp_ptype in 0..2), else error.
fn zp_check_type() -> u64 {
    let t2 = gas_tempo >= TEMPO_T2;
    if zp_ptype <= 2 && (t2 || zp_ptype < 2) {
        return 0;
    }
    if t2 {
        return zq_sel(0xcb9f942f);       // InvalidPolicyType
    }
    return zq_overflow();
}

// is_authorized_simple_inner (policy_set read first, then the type).
fn zp_simple_inner(id: u64, user: u64) -> u64 {
    let k = zp_tw(3);
    w_set64(k, id);
    let s1 = zp_tw(8);
    zc_map64(s1, k, 2);
    let s2 = zp_tw(9);
    zc_map(s2, user, s1);
    let v = zp_tw(10);
    let r = zs_sload(zp_reg, s2, v);
    if r != 0 {
        return r;
    }
    let in_set = w_is_zero(v) == 0;
    let r2 = zp_check_type();
    if r2 != 0 {
        return r2;
    }
    if zp_ptype == 0 {
        zp_res = in_set;
    } else if zp_ptype == 1 {
        zp_res = 1 - in_set;
    } else {
        return zq_sel(0xf1011ef5);       // IncompatiblePolicyType
    }
    return 0;
}

// is_authorized_simple with no cached data; result in zp_res.
fn zp_simple(id: u64, user: u64) -> u64 {
    if id == 1 {
        zp_res = 1;
        return 0;
    }
    if id == 0 {
        zp_res = 0;
        return 0;
    }
    let r = zp_policy_data(id);
    if r != 0 {
        return r;
    }
    return zp_simple_inner(id, user);
}

// is_authorized_as(policy_id, user, role); result in zp_res.
fn zp_is_authorized_as(id: u64, user: u64, role: u64) -> u64 {
    if gas_tempo >= TEMPO_T6 && zc_addr_eq3(user, 0xB10C0000, 0, 0) {
        zp_res = 1;
        return 0;
    }
    if id == 1 {
        zp_res = 1;
        return 0;
    }
    if id == 0 {
        zp_res = 0;
        return 0;
    }
    let r = zp_policy_data(id);
    if r != 0 {
        return r;
    }
    if zp_ptype == 2 {
        let s = zp_tw(4);
        zp_record_slot(s, id);
        zc_add64(s, s, 1);
        let v = zp_tw(11);
        let r2 = zs_sload(zp_reg, s, v);
        if r2 != 0 {
            return r2;
        }
        let sp = load64(v);
        let rp = load64(v + 8);
        let mp = load64(v + 16);
        if role == ZP_ROLE_SENDER {
            return zp_simple(sp, user);
        }
        if role == ZP_ROLE_RECIPIENT {
            return zp_simple(rp, user);
        }
        if role == ZP_ROLE_MINT {
            return zp_simple(mp, user);
        }
        let r3 = zp_simple(sp, user);
        if r3 != 0 {
            return r3;
        }
        let sa = zp_res;
        if gas_tempo >= TEMPO_T2 && sa == 0 {
            zp_res = 0;
            return 0;
        }
        let r4 = zp_simple(rp, user);
        if r4 != 0 {
            return r4;
        }
        zp_res = sa && zp_res;
        return 0;
    }
    return zp_simple_inner(id, user);
}

// is_authorized_simple(policy_id, user, Some(cached {policy_type: t, admin: 0})).
fn zp_simple_cached(id: u64, user: u64, t: u64) -> u64 {
    if id == 1 {
        zp_res = 1;
        return 0;
    }
    if id == 0 {
        zp_res = 0;
        return 0;
    }
    zp_ptype = t;
    return zp_simple_inner(id, user);
}

// check_receive_policy(token, sender, receiver): 0 = no block (zp_res = 0),
// or blocked (zp_res = 1 + reason: 0 TOKEN_FILTER, 1 RECEIVE_POLICY; the
// recovery address in zp_recovery).
var zp_recovery: u64;
var zp_cfg: u64;

fn zp_check_receive(token: u64, sender: u64, receiver: u64) -> u64 {
    let s = zp_tw(12);
    zc_map64(s, receiver, 3);
    let v = zp_cfg;
    let r = zs_sload(zp_reg, s, v);
    if r != 0 {
        return r;
    }
    let lo = load64(v);
    let has = lo & 255;
    if has == 0 {
        zp_res = 0;
        return 0;
    }
    let f = zp_tw(13);
    zc_extract(f, v, 10, 8);
    let filter_id = load64(f);
    zc_extract(f, v, 18, 1);
    let filter_t = load64(f);
    zc_extract(f, v, 1, 8);
    let sender_id = load64(f);
    zc_extract(f, v, 9, 1);
    let sender_t = load64(f);
    zc_extract(f, v, 19, 1);
    let mode = load64(f);
    let tok = zp_tw(14);
    w_copy(tok, token);
    let snd = zp_tw(15);
    w_copy(snd, sender);
    let r2 = zp_simple_cached(filter_id, tok, filter_t);
    if r2 != 0 {
        return r2;
    }
    if zp_res == 0 {
        let r3 = zp_recovery_of(receiver, mode);
        if r3 != 0 {
            return r3;
        }
        zp_res = 1;
        return 0;
    }
    let r4 = zp_simple_cached(sender_id, snd, sender_t);
    if r4 != 0 {
        return r4;
    }
    if zp_res == 0 {
        let r5 = zp_recovery_of(receiver, mode);
        if r5 != 0 {
            return r5;
        }
        zp_res = 2;
        return 0;
    }
    zp_res = 0;
    return 0;
}

// receive_policy_recovery: RecoveryMode 0 Originator (RECOVERY_ORIGINATOR),
// 1 Receiver, 2 ThirdParty (stored address). Other values: the enum load
// already failed in the reference (Panic EnumConversionError).
fn zp_recovery_of(account: u64, mode: u64) -> u64 {
    if mode == 0 {
        zc_rpg_originator(zp_recovery);
        return 0;
    }
    if mode == 1 {
        w_copy(zp_recovery, account);
        return 0;
    }
    if mode == 2 {
        let s = zp_tw(12);
        zc_map64(s, account, 3);
        zc_add64(s, s, 1);
        return zs_sload(zp_reg, s, zp_recovery);
    }
    return zq_panic(PANIC_ENUM);
}

// ---- TIP-1022 address registry (0xFDC0..): resolve_recipient ----

// d = effective recipient of to; zp_virtual = 1 when to was virtual.
var zp_virtual: u64;

fn zp_resolve(d: u64, to: u64) -> u64 {
    zp_virtual = 0;
    w_copy(d, to);
    if gas_tempo < TEMPO_T3 {
        return 0;
    }
    // bytes 4..14 == 0xFD * 10: limb1 (bytes 4..11) all FD, limb0 top 2 bytes (12, 13) FD.
    if load64(to + 8) != 0xFDFDFDFDFDFDFDFD || (load64(to) >> 48) != 0xFDFD {
        return 0;
    }
    let mid = zp_tw(14);
    w_set64(mid, load64(to + 16) & 0xffffffff);
    let reg = zp_tw(13);
    zc_addr3(reg, 0xFDC00000, 0, 0);
    let s = zp_tw(12);
    zc_map64(s, mid, 0);
    let v = zp_tw(15);
    let r = zs_sload(reg, s, v);
    if r != 0 {
        return r;
    }
    let m = zp_tw(11);
    zc_extract(m, v, 0, 20);
    if w_is_zero(m) {
        return zq_sel(0xda56842c);       // VirtualAddressUnregistered
    }
    w_copy(d, m);
    zp_virtual = 1;
    return 0;
}

// RECOVERY_ORIGINATOR = address(0) (receive_policy_guard/mod.rs:28).
fn zc_rpg_originator(d: u64) -> u64 {
    return w_zero(d);
}
@legacy;
