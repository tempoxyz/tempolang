// SPF zone precompiles: core (zones crates/precompiles at d62366c5 over
// tempo-precompiles at tempo 446e948e). Everything every zone precompile
// shares: the per-call gas tracker of EvmPrecompileStorageProvider
// (storage/evm.rs), metered journaled storage through src-tl/exec/state.tl
// (the same journal the zone EVM's frames use), events through logs.tl,
// TempoPrecompileError as status codes, Solidity storage helpers (mapping
// slots, packed fields, short/long strings) and ABI helpers.
//
// Conventions (see src-tl/exec/abi.tl): words are 32-byte little-endian-limb
// arena values; an address is a word whose top 12 bytes are zero. A fallible
// function returns 0 on success or a ZQ_* error kind (revert data, when the
// kind carries any, is zq_buf[0..zq_len]).
//
// Hardfork: gas_tempo (gas.tl, TEMPO_*). The zone runs a Tempo fork >= T8
// (zones crates/chainspec), so rewards hooks are no-ops and the post-T8
// _transfer path applies; pre-T4 / pre-T8 variants are kept only where cheap.

const ZQ_REV = 1;        // business revert (data in zq_buf)
const ZQ_PANIC = 2;      // Panic(uint256) revert, a system error
const ZQ_OOG = 3;        // halt OutOfGas
const ZQ_STATIC = 4;     // halt: state change during static call
const ZQ_FATAL = 5;      // PrecompileError::Fatal: aborts block execution
const ZQ_HALT = 6;       // other halt (missing selector before T1)

const ZC_MAX = 18446744073709551615;
const ZC_OUT_CAP = 1048576;
const ZC_ERR_CAP = 4096;
const ZC_NW = 64;        // scratch words
const ZC_CREDIT_VALUE = 245000;   // STORAGE_CREDIT_VALUE

const PANIC_UNDER_OVERFLOW = 17;
const PANIC_ENUM = 33;
const PANIC_OOB = 50;

var zc_inited: u64;
var zc_w: u64;           // ZC_NW scratch words (zc_tw(k))
var zc_b: u64;           // 256 scratch bytes
var zc_out: u64;         // output buffer (ZC_OUT_CAP)
var zc_out_len: u64;
var zq_buf: u64;         // revert data (ZC_ERR_CAP)
var zq_len: u64;
var zq_kind: u64;
var zq_fatal: u64;       // fatal reason code (zpc_main.tl ZF_*)

// Gas tracker of the running precompile call (GasTracker: limit, remaining,
// refund). Fee hooks and system helpers run with limit ZC_MAX.
var zc_limit: u64;
var zc_rem: u64;
var zc_refund: u64;      // i64 as u64 (wrapping)
var zc_static: u64;
var zc_credits: u64;     // tip1060_storage_credits_enabled
var zc_minting: u64;     // tip1060_storage_credit_minting_enabled
var zc_t1tab: u64;       // T1+ inline key authorization: the handler's reduced gas table (only
                         // warm_storage_read_cost and sstore_set_without_load_cost are nonzero)
var zc_code_ef: u64;     // [0xef] (__initialize bytecode)

// NonCreditableSlots (storage_credits/mod.rs:271), set by the zone handler.
var zc_nc_on: u64;
var zc_nc_payer: u64;
var zc_nc_token: u64;
var zc_nc_haskey: u64;
var zc_nc_key: u64;
var zc_nc_s1: u64;       // fee balance slot
var zc_nc_s2: u64;       // keychain limit slot

fn zc_init() -> u64 {
    if zc_inited == 1 {
        return 0;
    }
    zc_inited = 1;
    zc_w = arena_alloc(32 * ZC_NW);
    zc_b = arena_alloc(256);
    zc_out = arena_alloc(ZC_OUT_CAP);
    zq_buf = arena_alloc(ZC_ERR_CAP);
    zc_code_ef = arena_alloc(8);
    store8(zc_code_ef, 0xef);
    zc_nc_payer = arena_alloc(32);
    zc_nc_token = arena_alloc(32);
    zc_nc_key = arena_alloc(32);
    zc_nc_s1 = arena_alloc(32);
    zc_nc_s2 = arena_alloc(32);
    zs_pres = arena_alloc(32);
    zs_orig = arena_alloc(32);
    zs_cw = arena_alloc(128);
    zs_under = arena_alloc(32);
    zc_minting = 1;
    zc_shw = arena_alloc(32);
    return 0;
}

fn zc_tw(k: u64) -> u64 {
    return zc_w + 32 * k;
}

fn zc_spec() -> u64 {
    return gas_tempo;
}

fn zc_since(f: u64) -> u64 {
    return gas_tempo >= f;
}

// ---- block env (evm.tl ev_env, tempo.tl tp_millis) ----

fn zc_block_number() -> u64 {
    return w_low64(ev_env + 32 * ENV_NUMBER);
}

fn zc_timestamp_w() -> u64 {
    return ev_env + 32 * ENV_TIMESTAMP;
}

fn zc_timestamp() -> u64 {
    return w_low64(ev_env + 32 * ENV_TIMESTAMP);
}

// The zone block's timestamp_millis_part, set by the zone EVM per block.
var zc_millis: u64;

fn zpc_set_millis(m: u64) -> u64 {
    zc_millis = m;
    return 0;
}

fn zc_millis_part() -> u64 {
    return zc_millis;
}

fn zc_chain_id() -> u64 {
    return w_low64(ev_env + 32 * ENV_CHAINID);
}

// ---- gas tracker ----

fn zc_gas_begin(limit: u64, is_static: u64) -> u64 {
    zc_limit = limit;
    zc_rem = limit;
    zc_refund = 0;
    zc_static = is_static;
    zc_credits = gas_tempo >= Fork.T7;
    zc_minting = 1;
    zc_t1tab = 0;
    return 0;
}

fn zc_gas_used() -> u64 {
    return zc_limit - zc_rem;
}

// deduct_gas: OutOfGas when remaining < cost (remaining unchanged).
fn zc_use(g: u64) -> u64 {
    if zc_rem < g {
        return ZQ_OOG;
    }
    zc_rem = zc_rem - g;
    return 0;
}

fn zc_refund_add(r: u64) -> u64 {
    zc_refund = wadd(zc_refund, r);
    return 0;
}

// ---- errors ----

fn zq_none() -> u64 {
    zq_len = 0;
    return 0;
}

// A business revert with the 4-byte selector sel (packed big-endian in the low 32 bits).
fn zq_sel(sel: u64) -> u64 {
    store8(zq_buf, (sel >> 24) & 255);
    store8(zq_buf + 1, (sel >> 16) & 255);
    store8(zq_buf + 2, (sel >> 8) & 255);
    store8(zq_buf + 3, sel & 255);
    zq_len = 4;
    zq_kind = ZQ_REV;
    return ZQ_REV;
}

// Appends a 32-byte big-endian word argument to the revert data.
fn zq_arg(w: u64) -> u64 {
    w_to_be(zq_buf, zq_len, w);
    zq_len = zq_len + 32;
    return ZQ_REV;
}

fn zq_arg64(v: u64) -> u64 {
    let t = zc_tw(63);
    w_set64(t, v);
    return zq_arg(t);
}

fn zq_rev_empty() -> u64 {
    zq_len = 0;
    zq_kind = ZQ_REV;
    return ZQ_REV;
}

fn zq_panic(code: u64) -> u64 {
    zq_sel(0x4e487b71);
    zq_arg64(code);
    zq_kind = ZQ_PANIC;
    return ZQ_PANIC;
}

fn zq_overflow() -> u64 {
    return zq_panic(PANIC_UNDER_OVERFLOW);
}

fn zq_fatal_set(code: u64) -> u64 {
    zq_fatal = code;
    zq_kind = ZQ_FATAL;
    return ZQ_FATAL;
}

fn zq_is_system(k: u64) -> u64 {
    return k == ZQ_PANIC || k == ZQ_OOG || k == ZQ_STATIC || k == ZQ_FATAL;
}

// ---- words and bytes ----

fn zc_bcopy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn zc_bzero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

fn zc_beq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// d = the address at 20 big-endian bytes p.
fn zc_addr_load(d: u64, p: u64) -> u64 {
    return w_from_be(d, p, 0, 20);
}

// Writes address word a as 20 big-endian bytes at p.
fn zc_addr_store(p: u64, a: u64) -> u64 {
    let t = zc_b + 224;
    w_to_be(t, 0, a);
    return zc_bcopy(p, t + 12, 20);
}

fn zc_is_addr(w: u64) -> u64 {
    return load64(w + 24) == 0 && (load64(w + 16) >> 32) == 0;
}

// Address word from a 160-bit constant given as (top 4 bytes, middle 8, low 8).
fn zc_addr3(d: u64, hi: u64, mid: u64, lo: u64) -> u64 {
    return w_store4(d, lo, mid, hi, 0);
}

fn zc_addr_eq3(a: u64, hi: u64, mid: u64, lo: u64) -> u64 {
    return load64(a) == lo && load64(a + 8) == mid && load64(a + 16) == hi && load64(a + 24) == 0;
}

fn zc_set64(d: u64, v: u64) -> u64 {
    return w_set64(d, v);
}

// 1 when w < 2^bits (bits multiple of 8, <= 256).
fn zc_fits_bits(w: u64, bits: u64) -> u64 {
    if bits >= 256 {
        return 1;
    }
    let l = bits / 64;
    let r = bits % 64;
    let k = 3;
    while k > l fuel 4 {
        if load64(w + 8 * k) != 0 {
            return 0;
        }
        k = k - 1;
    }
    if r == 0 {
        return load64(w + 8 * l) == 0;
    }
    return (load64(w + 8 * l) >> r) == 0;
}

// Saturating u128 / u64 helpers over words.
fn zc_lo128_is(w: u64) -> u64 {
    return zc_fits_bits(w, 128);
}

// ---- keccak and slots ----

// d = keccak256(src[0..n)) as a word (unmetered; mapping slots are unmetered).
fn zc_keccak_w(d: u64, src: u64, n: u64) -> u64 {
    let o = zc_b + 192;
    keccak256(src, n, o);
    return w_from_be(d, o, 0, 32);
}

// Metered StorageCtx::keccak256: 30 + 6 per word.
fn zs_keccak_w(d: u64, src: u64, n: u64) -> u64 {
    let r = zc_use(30 + 6 * ((n + 31) / 32));
    if r != 0 {
        return r;
    }
    zc_keccak_w(d, src, n);
    return 0;
}

// d = keccak256(be32(key) || be32(slot)): Solidity mapping slot (StorageKey::mapping_slot).
fn zc_map(d: u64, key: u64, slot: u64) -> u64 {
    let b = zc_b;
    w_to_be(b, 0, key);
    w_to_be(b, 32, slot);
    return zc_keccak_w(d, b, 64);
}

fn zc_map64(d: u64, key: u64, slot: u64) -> u64 {
    let s = zc_tw(62);
    w_set64(s, slot);
    return zc_map(d, key, s);
}

// d = keccak256(be32(base)): first data slot of a dynamic array / long string.
fn zc_data_slot(d: u64, base: u64) -> u64 {
    let b = zc_b;
    w_to_be(b, 0, base);
    return zc_keccak_w(d, b, 32);
}

fn zc_add64(d: u64, a: u64, v: u64) -> u64 {
    let t = zc_tw(61);
    w_set64(t, v);
    return w_add(d, a, t);
}

// ---- metered journaled storage (storage/evm.rs) ----

// Storage entry of (address word, key word) in the state journal, warming
// the account like revm's load_account_mut. Returns entry index.
@grant(rawstate) fn zs_entry(a: u64, k: u64) -> u64 {
    let i = sx_slot(a);
    sx_warm_acct(i);
    return sx_sfind(0, i, k, 1) - 1;
}

fn zs_cold_extra() -> u64 {
    if zc_t1tab {
        return 0;
    }
    return gp(GP_COLD_SLOAD) - gp(GP_WARM);
}

// Raw journaled SLOAD (sload_journal): out = present value, returns
// 1 + is_cold, or 0 when skip_cold and the slot is cold (ColdLoadSkipped).
@grant(rawstate) fn zs_sload_raw(a: u64, k: u64, out: u64, skip_cold: u64) -> u64 {
    let i = sx_slot(a);
    let cold_acct = sx_warm[i] == 0;
    let e = sx_sfind(0, i, k, 1) - 1;
    let wa = sx_ent(e) + 104;
    if load64(wa) != 1 && skip_cold {
        return 0;
    }
    if cold_acct {
        sx_warm_acct(i);
    }
    let cold = sx_warm_slot(e);
    w_copy(out, sx_ent(e) + 40);
    return 1 + cold;
}

// sload_inner: metered SLOAD of slot k of account a into out.
fn zs_sload(a: u64, k: u64, out: u64) -> u64 {
    let add = zs_cold_extra();
    let skip = 0;
    if gas_tempo >= Fork.T4 {
        let r = zc_use(gp(GP_WARM));
        if r != 0 {
            return r;
        }
        skip = zc_rem < add;
    }
    let c = zs_sload_raw(a, k, out, skip);
    if c == 0 {
        return ZQ_OOG;
    }
    if gas_tempo < Fork.T4 {
        let r2 = zc_use(gp(GP_WARM));
        if r2 != 0 {
            return r2;
        }
    }
    if c == 2 {
        return zc_use(add);
    }
    return 0;
}

fn zs_sload64(a: u64, k64: u64, out: u64) -> u64 {
    let kw = zc_tw(60);
    w_set64(kw, k64);
    return zs_sload(a, kw, out);
}

// Total SSTORE cost (static + dynamic, EIP-2200/2929 with Tempo's gas
// params, as ev_sstore) and refund for (orig, cur, val, cold).
var zs_rf: u64;

fn zs_sstore_cost(orig: u64, cur: u64, val: u64, cold: u64) -> u64 {
    let g = 0;
    if cold {
        g = gp(GP_COLD_SLOAD);
    }
    let warm = gp(GP_WARM);
    let rf = 0;
    if w_eq(cur, val) {
        g = g + warm;
    } else if w_eq(orig, cur) {
        if w_is_zero(orig) {
            g = g + gp(GP_SSTORE_SET);
        } else {
            g = g + gp(GP_SSTORE_RESET);
            if w_is_zero(val) {
                rf = gp(GP_SSTORE_CLEAR_REFUND);
            }
        }
    } else {
        g = g + warm;
        if w_is_zero(orig) == 0 {
            if w_is_zero(cur) {
                rf = neg(gp(GP_SSTORE_CLEAR_REFUND));
            } else if w_is_zero(val) {
                rf = gp(GP_SSTORE_CLEAR_REFUND);
            }
        }
        if w_eq(orig, val) {
            if w_is_zero(orig) {
                rf = wadd(rf, gp(GP_SSTORE_SET_REFUND));
            } else {
                rf = wadd(rf, gp(GP_SSTORE_RESET) - warm);
            }
        }
    }
    zs_rf = rf;
    return g;
}

var zs_pres: u64;    // scratch: present value before a store
var zs_orig: u64;

// sstore_inner: metered SSTORE (with TIP-1060 credits when enabled).
@grant(rawstate) fn zs_sstore(a: u64, k: u64, v: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    if gas_tempo >= Fork.T12 && zc_rem <= gp(GP_SSTORE_STIPEND) {
        return ZQ_OOG;
    }
    let stat = gp(GP_WARM);
    if zc_t1tab {
        stat = 0;
    }
    let skip = 0;
    if gas_tempo >= Fork.T4 {
        let r = zc_use(stat);
        if r != 0 {
            return r;
        }
        skip = zc_rem < zs_cold_extra();
    }
    let i = sx_slot(a);
    let cold_acct = sx_warm[i] == 0;
    let e = sx_sfind(0, i, k, 1) - 1;
    let ea = sx_ent(e);
    if load64(ea + 104) != 1 && skip {
        return ZQ_OOG;
    }
    if cold_acct {
        sx_warm_acct(i);
    }
    let cold = sx_warm_slot(e);
    let pres = zs_pres;
    let orig = zs_orig;
    w_copy(pres, ea + 40);
    w_copy(orig, ea + 72);
    if w_eq(pres, v) == 0 {
        sx_sto_write(e, v);
    }
    if gas_tempo < Fork.T4 {
        let r1 = zc_use(stat);
        if r1 != 0 {
            return r1;
        }
    }
    if zc_credits {
        let rc = zs_credits(a, k, orig, pres, v);
        if rc != 0 {
            return rc;
        }
    }
    if zc_t1tab {
        // sstore_dynamic_gas with only sstore_set_without_load_cost nonzero; no refunds
        if w_eq(pres, v) == 0 && w_eq(orig, pres) && w_is_zero(orig) {
            return zc_use(gp(GP_SSTORE_SET) - gp(GP_WARM));
        }
        return 0;
    }
    let total = zs_sstore_cost(orig, pres, v, cold);
    let r2 = zc_use(total - stat);
    if r2 != 0 {
        return r2;
    }
    zc_refund_add(zs_rf);
    return 0;
}

fn zs_sstore64(a: u64, k64: u64, v: u64) -> u64 {
    let kw = zc_tw(59);
    w_set64(kw, k64);
    return zs_sstore(a, kw, v);
}

// NonCreditableSlots::is_non_creditable_slot.
fn zs_noncred(owner: u64, k: u64) -> u64 {
    if zc_nc_on == 0 || w_is_zero(zc_nc_token) {
        return 0;
    }
    if w_eq(owner, zc_nc_token) && w_eq(k, zc_nc_s1) {
        return 1;
    }
    if zc_nc_haskey && zc_addr_eq3(owner, 0xAAAAAAAA, 0, 0) && w_eq(k, zc_nc_s2) {
        return 1;
    }
    return 0;
}

var zs_cw: u64;   // credit scratch words (4)

// storage_credits/accounting.rs sstore_storage_credits for the precompile
// backend (after the write is journaled). orig/pres/val: original, present
// before the write, new value.
@grant(rawstate) fn zs_credits(owner: u64, k: u64, orig: u64, pres: u64, val: u64) -> u64 {
    let pz = w_is_zero(pres);
    let nz = w_is_zero(val);
    if pz == nz {
        return 0;
    }
    if zc_addr_eq3(owner, 0x10600000, 0, 0) {
        return 0;
    }
    let r = zc_use(gp(GP_WARM));
    if r != 0 {
        return r;
    }
    let ca = zs_cw;
    zc_addr3(ca, 0x10600000, 0, 0);
    let skip = zc_rem < zs_cold_extra();
    let cw = zs_cw + 32;
    let c = zs_sload_raw(ca, owner, cw, skip);
    if c == 0 {
        return ZQ_OOG;
    }
    if c == 2 {
        let r2 = zc_use(zs_cold_extra());
        if r2 != 0 {
            return r2;
        }
    }
    if w_fits64(cw) == 0 {
        return zq_fatal_set(30);
    }
    let credit = w_low64(cw);
    let changed = 0;
    if pz == 0 {
        if zs_noncred(owner, k) {
            return 0;
        }
        if zc_minting {
            if credit != ZC_MAX {
                credit = credit + 1;
            }
            changed = 1;
        }
    } else {
        let ci = sx_slot(ca);
        let te = sx_sfind(1, ci, owner, 1) - 1;
        let tw = sx_tent(te) + 40;
        let mode = load64(tw) & 255;
        let budget = load64(tw + 8);
        let pend = load64(tw + 24);
        if mode > 2 {
            return zq_fatal_set(31);
        }
        if mode == 2 && credit > 0 && budget > 0 {
            credit = credit - 1;
            changed = 1;
            if budget != ZC_MAX {
                if zc_static {
                    return ZQ_STATIC;
                }
                let nw = zs_cw + 64;
                w_store4(nw, mode, budget - 1, 0, pend);
                sx_t_write(te, nw);
            }
        } else if mode == 0 {
            let r3 = zc_use(ZC_CREDIT_VALUE);
            if r3 != 0 {
                return r3;
            }
            if pend != ZC_MAX {
                pend = pend + 1;
            }
            if zc_static {
                return ZQ_STATIC;
            }
            let nw2 = zs_cw + 64;
            w_store4(nw2, mode, budget, 0, pend);
            sx_t_write(te, nw2);
        } else {
            let r4 = zc_use(ZC_CREDIT_VALUE);
            if r4 != 0 {
                return r4;
            }
        }
    }
    if changed {
        if zc_static {
            return ZQ_STATIC;
        }
        let i = sx_slot(ca);
        let e = sx_sfind(0, i, owner, 1) - 1;
        let ea = sx_ent(e);
        let nv = zs_cw + 96;
        w_set64(nv, credit);
        let ch = w_eq(ea + 40, nv) == 0;
        let clean = ch && w_eq(ea + 72, ea + 40);
        if ch {
            sx_sto_write(e, nv);
        }
        if clean {
            let r5 = zc_use(gp(GP_SSTORE_RESET) - gp(GP_WARM));
            if r5 != 0 {
                return r5;
            }
        }
    }
    return 0;
}

// sinc / sdec (storage/evm.rs): metered load, checked add / sub, metered store.
fn zs_sinc(a: u64, k: u64, delta: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    let cur = zc_tw(58);
    let r = zs_sload(a, k, cur);
    if r != 0 {
        return r;
    }
    let nv = zc_tw(57);
    if w_add_c(nv, cur, delta) != 0 {
        return zq_overflow();
    }
    let kk = zc_tw(56);
    w_copy(kk, k);
    return zs_sstore(a, kk, nv);
}

var zs_under: u64;   // StorageDeltaUnderflow current value (word)

// Returns ZQ_PANIC with zs_under = current on underflow (StorageDeltaUnderflow).
fn zs_sdec(a: u64, k: u64, delta: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    let cur = zc_tw(58);
    let r = zs_sload(a, k, cur);
    if r != 0 {
        return r;
    }
    if w_lt(cur, delta) {
        w_copy(zs_under, cur);
        zq_panic(PANIC_UNDER_OVERFLOW);
        return ZQ_PANIC + 100;     // StorageDeltaUnderflow: callers map it, else it is a panic
    }
    let nv = zc_tw(57);
    w_sub(nv, cur, delta);
    let kk = zc_tw(56);
    w_copy(kk, k);
    return zs_sstore(a, kk, nv);
}

// Normalizes a raw status (maps StorageDeltaUnderflow to its panic kind).
fn zq_norm(r: u64) -> u64 {
    if r == ZQ_PANIC + 100 {
        return ZQ_PANIC;
    }
    return r;
}

// Transient storage (tload/tstore charge a warm read).
@grant(rawstate) fn zs_tload(a: u64, k: u64, out: u64) -> u64 {
    let r = zc_use(gp(GP_WARM));
    if r != 0 {
        return r;
    }
    let i = zs_tslot(a);
    let e = sx_sfind(1, i, k, 0);
    if e == 0 {
        w_zero(out);
    } else {
        w_copy(out, sx_tent(e - 1) + 40);
    }
    return 0;
}

@grant(rawstate) fn zs_tload_raw(a: u64, k: u64, out: u64) -> u64 {
    let i = zs_tslot(a);
    let e = sx_sfind(1, i, k, 0);
    if e == 0 {
        w_zero(out);
    } else {
        w_copy(out, sx_tent(e - 1) + 40);
    }
    return 0;
}

// Account slot for transient storage only: no witness load (zevm's zx_soft).
fn zs_tslot(a: u64) -> u64 {
    let sv = zx_soft;
    zx_soft = 1;
    let i = sx_slot(a);
    zx_soft = sv;
    return i;
}

@grant(rawstate) fn zs_tstore_raw(a: u64, k: u64, v: u64) -> u64 {
    let i = zs_tslot(a);
    let e = sx_sfind(1, i, k, 1) - 1;
    if w_eq(sx_tent(e) + 40, v) == 0 {
        sx_t_write(e, v);
    }
    return 0;
}

fn zs_tstore(a: u64, k: u64, v: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    let r = zc_use(gp(GP_WARM));
    if r != 0 {
        return r;
    }
    return zs_tstore_raw(a, k, v);
}

// Event: topics = ntop 32-byte big-endian words at tb, data[0..n).
// Charges LOG(375) + 375 per topic + 8 per data byte.
fn zs_emit(a: u64, ntop: u64, tb: u64, data: u64, n: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    let g = 375 + 375 * ntop + 8 * n;
    if zc_t1tab {
        g = 375;                         // gas::LOG + log_cost (logdata / logtopic are 0)
    }
    let r = zc_use(g);
    if r != 0 {
        return r;
    }
    lg_emit(a, ntop, tb, 32 * ntop, data, n);
    return 0;
}

// set_code (storage/evm.rs): code deposit 200 per byte, then the code.
fn zs_set_code(a: u64, code: u64, n: u64) -> u64 {
    if zc_static {
        return ZQ_STATIC;
    }
    let r = zc_use(gp(GP_CODE_DEPOSIT) * n);
    if r != 0 {
        return r;
    }
    let i = sx_slot(a);
    sx_warm_acct(i);
    sx_make_live(i);
    sx_set_code(i, code, n);
    return 0;
}

// __initialize(): code [0xef].
fn zs_initialize(a: u64) -> u64 {
    return zs_set_code(a, zc_code_ef, 1);
}

// with_loaded_account: metered account load; returns 1 + has_code_hash
// (is_initialized: code hash not the empty hash), or an error kind << 8.
fn zs_is_initialized(a: u64) -> u64 {
    let add = gp(GP_COLD_ACCOUNT) - gp(GP_WARM);
    let skip = 0;
    if gas_tempo >= Fork.T4 {
        let r = zc_use(gp(GP_WARM));
        if r != 0 {
            return r << 8;
        }
        skip = zc_rem < add;
    }
    let i = sx_slot(a);
    if sx_warm[i] == 0 && skip {
        return ZQ_OOG << 8;
    }
    let cold = sx_warm_acct(i);
    if gas_tempo < Fork.T4 {
        let r2 = zc_use(gp(GP_WARM));
        if r2 != 0 {
            return r2 << 8;
        }
    }
    if cold {
        let r3 = zc_use(add);
        if r3 != 0 {
            return r3 << 8;
        }
    }
    if zx_has_code(i) {
        return 2;
    }
    return 1;
}

// ---- packed fields (Solidity layout, offset in bytes from the low end) ----

// d = (w >> 8*off) & (2^(8*size) - 1).
fn zc_extract(d: u64, w: u64, off: u64, size: u64) -> u64 {
    let t = zc_tw(55);
    zc_shr(t, 8 * off, w);
    if size < 32 {
        let m = zc_tw(54);
        w_set64(m, 1);
        zc_shl(m, 8 * size, m);
        let one = zc_tw(53);
        w_set64(one, 1);
        w_sub(m, m, one);
        w_and(t, t, m);
    }
    return w_copy(d, t);
}

// w = w with bytes [off, off+size) replaced by v (v < 2^(8*size)).
fn zc_insert(w: u64, v: u64, off: u64, size: u64) -> u64 {
    let m = zc_tw(54);
    w_set64(m, 1);
    if size < 32 {
        zc_shl(m, 8 * size, m);
        let one = zc_tw(53);
        w_set64(one, 1);
        w_sub(m, m, one);
    } else {
        w_zero(m);
        w_not(m, m);
    }
    zc_shl(m, 8 * off, m);
    let nm = zc_tw(52);
    w_not(nm, m);
    w_and(w, w, nm);
    let t = zc_tw(51);
    zc_shl(t, 8 * off, v);
    w_and(t, t, m);
    return w_or(w, w, t);
}

// Packed read: out = field (off, size) of slot k of account a.
fn zs_read_packed(a: u64, k: u64, off: u64, size: u64, out: u64) -> u64 {
    let t = zc_tw(50);
    let r = zs_sload(a, k, t);
    if r != 0 {
        return r;
    }
    zc_extract(out, t, off, size);
    return 0;
}

// Packed write (Storable::store with a packed ctx): load, insert, store.
fn zs_write_packed(a: u64, k: u64, off: u64, size: u64, v: u64) -> u64 {
    let t = zc_tw(49);
    let kk = zc_tw(48);
    w_copy(kk, k);
    let vv = zc_tw(47);
    w_copy(vv, v);
    let r = zs_sload(a, kk, t);
    if r != 0 {
        return r;
    }
    zc_insert(t, vv, off, size);
    return zs_sstore(a, kk, t);
}

// ---- Solidity strings / bytes in storage (bytes_like.rs) ----

// Reads the string at base slot into dst (capacity cap); sets zs_slen.
var zs_slen: u64;

fn zs_read_string(a: u64, base: u64, dst: u64, cap: u64) -> u64 {
    let v = zc_tw(46);
    let bb = zc_tw(45);
    w_copy(bb, base);
    let r = zs_sload(a, bb, v);
    if r != 0 {
        return r;
    }
    let b0 = load64(v) & 255;
    if (b0 & 1) == 0 {
        let len = b0 / 2;
        if len > 31 {
            return zq_fatal_set(40);
        }
        let t = zc_b + 128;
        w_to_be(t, 0, v);
        if len > cap {
            return zq_fatal_set(41);
        }
        zc_bcopy(dst, t, len);
        zs_slen = len;
        return 0;
    }
    // long: length = (v - 1) / 2 (calc_string_length: must fit usize)
    if load64(v + 8) != 0 || load64(v + 16) != 0 || load64(v + 24) != 0 {
        return zq_fatal_set(42);
    }
    let len2 = (load64(v) - 1) / 2;
    if len2 > cap {
        return zq_fatal_set(41);
    }
    let ds = zc_tw(44);
    zc_data_slot(ds, bb);
    let chunks = (len2 + 31) / 32;
    let j = 0;
    while j < chunks fuel 1048576 {
        let cv = zc_tw(43);
        let r2 = zs_sload(a, ds, cv);
        if r2 != 0 {
            return r2;
        }
        let t2 = zc_b + 128;
        w_to_be(t2, 0, cv);
        let take = 32;
        if j == chunks - 1 {
            take = len2 - 32 * j;
        }
        zc_bcopy(dst + 32 * j, t2, take);
        zc_add64(ds, ds, 1);
        j = j + 1;
    }
    zs_slen = len2;
    return 0;
}

// store_bytes_like with a FULL ctx (stale-tail cleanup from T5) or an INIT
// ctx (skip_cleanup = 1).
fn zs_write_string(a: u64, base: u64, src: u64, n: u64, skip_cleanup: u64) -> u64 {
    let bb = zc_tw(42);
    w_copy(bb, base);
    let have_ds = 0;
    let ds = zc_tw(41);
    if skip_cleanup == 0 && gas_tempo >= Fork.T5 {
        let prev = zc_tw(40);
        let r = zs_sload(a, bb, prev);
        if r != 0 {
            return r;
        }
        if (load64(prev) & 1) == 1 {
            if load64(prev + 8) != 0 || load64(prev + 16) != 0 || load64(prev + 24) != 0 {
                return zq_fatal_set(42);
            }
            let pl = (load64(prev) - 1) / 2;
            let pc = (pl + 31) / 32;
            let nc = 0;
            if n > 31 {
                nc = (n + 31) / 32;
            }
            if pc > nc {
                zc_data_slot(ds, bb);
                have_ds = 1;
                let i = nc;
                while i < pc fuel 1048576 {
                    let s = zc_tw(39);
                    zc_add64(s, ds, i);
                    let z = zc_tw(38);
                    w_zero(z);
                    let r2 = zs_sstore(a, s, z);
                    if r2 != 0 {
                        return r2;
                    }
                    i = i + 1;
                }
            }
        }
    }
    let v = zc_tw(37);
    if n <= 31 {
        let t = zc_b + 128;
        zc_bzero(t, 32);
        zc_bcopy(t, src, n);
        store8(t + 31, 2 * n);
        w_from_be(v, t, 0, 32);
        return zs_sstore(a, bb, v);
    }
    w_set64(v, 2 * n + 1);
    let r3 = zs_sstore(a, bb, v);
    if r3 != 0 {
        return r3;
    }
    if have_ds == 0 {
        zc_data_slot(ds, bb);
    }
    let chunks = (n + 31) / 32;
    let j = 0;
    while j < chunks fuel 1048576 {
        let t2 = zc_b + 128;
        zc_bzero(t2, 32);
        let take = 32;
        if j == chunks - 1 {
            take = n - 32 * j;
        }
        zc_bcopy(t2, src + 32 * j, take);
        let cv = zc_tw(36);
        w_from_be(cv, t2, 0, 32);
        let s2 = zc_tw(35);
        zc_add64(s2, ds, j);
        let r4 = zs_sstore(a, s2, cv);
        if r4 != 0 {
            return r4;
        }
        j = j + 1;
    }
    return 0;
}

// delete_bytes_like.
fn zs_delete_string(a: u64, base: u64) -> u64 {
    let bb = zc_tw(42);
    w_copy(bb, base);
    let v = zc_tw(40);
    let r = zs_sload(a, bb, v);
    if r != 0 {
        return r;
    }
    if (load64(v) & 1) == 1 {
        if load64(v + 8) != 0 || load64(v + 16) != 0 || load64(v + 24) != 0 {
            return zq_fatal_set(42);
        }
        let len = (load64(v) - 1) / 2;
        let ds = zc_tw(41);
        zc_data_slot(ds, bb);
        let chunks = (len + 31) / 32;
        let i = 0;
        while i < chunks fuel 1048576 {
            let s = zc_tw(39);
            zc_add64(s, ds, i);
            let z = zc_tw(38);
            w_zero(z);
            let r2 = zs_sstore(a, s, z);
            if r2 != 0 {
                return r2;
            }
            i = i + 1;
        }
    }
    let z2 = zc_tw(38);
    w_zero(z2);
    return zs_sstore(a, bb, z2);
}

// ---- output (ABI encoding into zc_out) ----

fn zo_reset() -> u64 {
    zc_out_len = 0;
    return 0;
}

fn zo_word(w: u64) -> u64 {
    if zc_out_len + 32 > ZC_OUT_CAP {
        rt_fatal(97);
    }
    w_to_be(zc_out, zc_out_len, w);
    zc_out_len = zc_out_len + 32;
    return 0;
}

fn zo_u64(v: u64) -> u64 {
    let t = zc_tw(34);
    w_set64(t, v);
    return zo_word(t);
}

// Writes word w at byte offset off of the output (must be < zc_out_len).
fn zo_put_at(off: u64, w: u64) -> u64 {
    w_to_be(zc_out, off, w);
    return 0;
}

fn zo_u64_at(off: u64, v: u64) -> u64 {
    let t = zc_tw(34);
    w_set64(t, v);
    return zo_put_at(off, t);
}

// Appends bytes padded to a multiple of 32 (no length word).
fn zo_bytes_padded(src: u64, n: u64) -> u64 {
    let p = (n + 31) / 32 * 32;
    if zc_out_len + p > ZC_OUT_CAP {
        rt_fatal(97);
    }
    zc_bzero(zc_out + zc_out_len, p);
    zc_bcopy(zc_out + zc_out_len, src, n);
    zc_out_len = zc_out_len + p;
    return 0;
}

// Appends a dynamic bytes/string body: length word then padded data.
fn zo_dyn(src: u64, n: u64) -> u64 {
    zo_u64(n);
    return zo_bytes_padded(src, n);
}

// ---- calldata (ABI decoding helpers) ----

// The decoding context: calldata body (after the selector) and its length.
var za_p: u64;
var za_n: u64;
var za_strict: u64;    // T11+: strict (validated, canonical) decoding
var za_trail: u64;     // T12+: trailing bytes allowed in strict mode

fn za_begin(inp: u64, n: u64) -> u64 {
    za_p = inp + 4;
    za_n = n - 4;
    za_strict = gas_tempo >= Fork.T11;
    za_trail = gas_tempo >= Fork.T12;
    return 0;
}

// 1 when the body holds k head words (and, strict without trailing bytes, exactly).
fn za_static_len_ok(k: u64) -> u64 {
    if za_n < 32 * k {
        return 0;
    }
    if za_strict && za_trail == 0 && za_n != 32 * k {
        return 0;
    }
    return 1;
}

// d = word at body offset off (caller checked bounds).
fn za_word(d: u64, off: u64) -> u64 {
    return w_from_be(d, za_p, off, 32);
}

// Keeps the low 20 bytes of an address word (what the non-validating decoder reads).
fn zc_clean_addr(d: u64) -> u64 {
    store64(d + 24, 0);
    store64(d + 16, load64(d + 16) & 0xffffffff);
    return 0;
}

// Address argument at body offset off: 0 ok, 1 invalid (strict dirty bits).
fn za_addr(d: u64, off: u64) -> u64 {
    za_word(d, off);
    if zc_is_addr(d) == 0 {
        if za_strict {
            return 1;
        }
        store64(d + 24, 0);
        store64(d + 16, load64(d + 16) & 0xffffffff);
    }
    return 0;
}

// uintN argument (N bits): 0 ok, 1 invalid.
fn za_uint(d: u64, off: u64, bits: u64) -> u64 {
    za_word(d, off);
    if zc_fits_bits(d, bits) == 0 {
        if za_strict {
            return 1;
        }
        if bits < 256 {
            let t = zc_tw(33);
            zc_extract(t, d, 0, bits / 8);
            w_copy(d, t);
        }
    }
    return 0;
}

fn za_bool(d: u64, off: u64) -> u64 {
    za_word(d, off);
    if zc_fits_bits(d, 8) == 0 || load64(d) > 1 {
        if za_strict {
            return 1;
        }
    }
    return 0;
}

// bytesN (N < 32): low 32 - N bytes must be zero when strict.
fn za_fixed_bytes(off: u64, nb: u64) -> u64 {
    if za_strict == 0 {
        return 0;
    }
    let i = nb;
    while i < 32 fuel 32 {
        if load8(za_p + off + i) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// uintN / enum argument (N <= 64) at body offset off as decoded: the low N bits (the
// non-validating pre-T11 decoder truncates; strict callers validated it already).
fn za_un(off: u64, bits: u64) -> u64 {
    let t = zc_tw(32);
    za_uint(t, off, bits);
    let v = w_low64(t);
    if bits < 64 {
        v = v & ((1 << bits) - 1);
    }
    return v;
}

// Reads u64 at big-endian word at body offset off; 2^64+ yields ZC_MAX.
fn za_u64_at(off: u64) -> u64 {
    let t = zc_tw(32);
    za_word(t, off);
    if w_fits64(t) == 0 {
        return ZC_MAX;
    }
    return w_low64(t);
}

// Writes 32 bytes big-endian given as four u64 (most significant first).
fn zc_be8(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn zc_be32c(p: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    zc_be8(p, a);
    zc_be8(p + 8, b);
    zc_be8(p + 16, c);
    zc_be8(p + 24, d);
    return 0;
}

// Word from four u64 (most significant first).
fn zc_w4(d: u64, a: u64, b: u64, c: u64, e: u64) -> u64 {
    return w_store4(d, e, c, b, a);
}

// ---- dynamic ABI decoding (strict canonical layout from T11) ----

var za_next: u64;     // expected start of the next tail (strict canonical order)
var za_bp: u64;       // last decoded bytes: pointer
var za_bl: u64;       // last decoded bytes: length

fn za_head(nargs: u64) -> u64 {
    za_next = 32 * nargs;
    return 0;
}

// Reads a u64-sized offset / length word at body position pos (ZC_MAX on overflow or out of bounds).
fn za_len_at(pos: u64) -> u64 {
    if pos > za_n || za_n - pos < 32 {
        return ZC_MAX;
    }
    return za_u64_at(pos);
}

// bytes / string body at absolute body position pos: sets za_bp/za_bl and
// returns the position after its padded data, or ZC_MAX on a decode error.
fn za_bytes_body(pos: u64) -> u64 {
    let len = za_len_at(pos);
    if len == ZC_MAX || len > za_n - pos - 32 {
        return ZC_MAX;
    }
    let padded = (len + 31) / 32 * 32;
    let end = pos + 32 + padded;
    if za_strict {
        if padded > za_n - pos - 32 {
            return ZC_MAX;
        }
        let j = len;
        while j < padded fuel 32 {
            if load8(za_p + pos + 32 + j) != 0 {
                return ZC_MAX;
            }
            j = j + 1;
        }
    } else if end > za_n {
        end = za_n;
    }
    za_bp = za_p + pos + 32;
    za_bl = len;
    return end;
}

// Offset word at head position hpos relative to base: the absolute tail
// position, checked canonical against expect (relative) when strict.
fn za_tail(base: u64, hpos: u64, expect: u64) -> u64 {
    let o = za_len_at(hpos);
    if o == ZC_MAX {
        return ZC_MAX;
    }
    if za_strict && o != expect {
        return ZC_MAX;
    }
    if o > za_n - base {
        return ZC_MAX;
    }
    return base + o;
}

// Top-level bytes argument at head index i: za_bp/za_bl; 0 ok, 1 error.
fn za_arg_bytes(i: u64) -> u64 {
    let pos = za_tail(0, 32 * i, za_next);
    if pos == ZC_MAX {
        return 1;
    }
    let end = za_bytes_body(pos);
    if end == ZC_MAX {
        return 1;
    }
    za_next = end;
    return 0;
}

// bytes[] whose body (count word) starts at absolute pos: fills the pair
// table (ptr, len) and returns the count; sets za_end to the end position.
var za_end: u64;

fn za_bytes_array_body(pos: u64, tab: u64, cap: u64) -> u64 {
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
        let e = za_bytes_body(tp);
        if e == ZC_MAX {
            return ZC_MAX;
        }
        store64(tab + 16 * j, za_bp);
        store64(tab + 16 * j + 8, za_bl);
        expect = e - base;
        if e > end {
            end = e;
        }
        j = j + 1;
    }
    za_end = end;
    return c;
}

// Top-level bytes[] argument at head index i of nargs (others static):
// count or ZC_MAX; checks full consumption.
fn za_bytes_array(i: u64, nargs: u64, tab: u64, cap: u64) -> u64 {
    if za_n < 32 * nargs {
        return ZC_MAX;
    }
    za_head(nargs);
    let pos = za_tail(0, 32 * i, za_next);
    if pos == ZC_MAX {
        return ZC_MAX;
    }
    let c = za_bytes_array_body(pos, tab, cap);
    if c == ZC_MAX {
        return ZC_MAX;
    }
    za_next = za_end;
    if za_end_ok() == 0 {
        return ZC_MAX;
    }
    return c;
}

// Strict, no trailing bytes: the body must end at za_next.
fn za_end_ok() -> u64 {
    if za_strict && za_trail == 0 && za_n != za_next {
        return 0;
    }
    return 1;
}

// Shifts by an integer amount (word.tl's take the shift as a word).
var zc_shw: u64;

fn zc_shl(d: u64, n: u64, v: u64) -> u64 {
    if zc_shw == 0 {
        zc_shw = arena_alloc(32);
    }
    w_set64(zc_shw, n);
    return w_shl(d, zc_shw, v);
}

fn zc_shr(d: u64, n: u64, v: u64) -> u64 {
    if zc_shw == 0 {
        zc_shw = arena_alloc(32);
    }
    w_set64(zc_shw, n);
    return w_shr(d, zc_shw, v);
}
@legacy;
