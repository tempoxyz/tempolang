// SPF zone precompiles: entry points. zone_precompiles() (zones
// crates/precompiles/src/lib.rs) lookup order and execution.rs's
// create_precompile wrapper (delegate-call rejection, input-cost and
// fixed-gas prechecks, CallRules admission, fixed-gas output) around each
// precompile's dispatch.
//
// Exports (docs/ARCHITECTURE.md, Zone SPF): zpc_init, zpc_is_precompile, zpc_call and its
// result globals, plus the seams in zpc_l1.tl (L1State), zpc_fee.tl (fee
// hooks) and zpc_keychain.tl (keychain tx context).

const ZPC_TIP20 = 1;
const ZPC_TEMPO_STATE = 2;
const ZPC_INBOX = 3;
const ZPC_OUTBOX = 4;
const ZPC_FEE = 5;
const ZPC_TIP403 = 6;
const ZPC_NONCE = 7;
const ZPC_KEYCHAIN = 8;
const ZPC_RPG = 9;
const ZPC_CREDITS = 10;

const ZPC_OK = 0;
const ZPC_REVERT = 1;
const ZPC_HALT = 2;
const ZPC_FATAL = 3;

// Fatal reason codes (zpc_fatal): 30/31 invalid storage credits state,
// 40-42 invalid stored string, 51 unreachable dispatch, 60 L1 StorageUnavailable, 61 L1
// AnchorConflict, 62 L1 AdvanceTempoConflict, 63 L1 storage is read-only,
// 70 invalid Tempo genesis header, 80 entry point not ported.
var zpc_out: u64;
var zpc_out_len: u64;
var zpc_gas_used: u64;
var zpc_refund: u64;
var zpc_fatal: u64;

var zm_inited: u64;
var zm_caller: u64;   // caller word of the running call

fn zpc_init() -> u64 {
    if zm_inited == 1 {
        return 0;
    }
    zm_inited = 1;
    zc_init();
    zp_init();
    zk_init();
    zt_init();
    zl_init();
    zts_init();
    zi_init();
    zw_init();
    zf_init();
    zr_init();
    zm_caller = arena_alloc(32);
    zpc_out = zc_out;
    return 0;
}

// zone_precompiles() lookup: the precompile id for address word a, or 0
// (Ethereum built-ins are the zone EVM's; other Tempo L1 precompiles are
// plain accounts on a zone).
fn zpc_is_precompile(a: u64) -> u64 {
    if load64(a + 24) != 0 {
        return 0;
    }
    let hi = load64(a + 16);
    let mid = load64(a + 8);
    let lo = load64(a);
    if hi == 0x1c000000 && mid == 0 && lo == 2 {
        return ZPC_OUTBOX;
    }
    if hi == 0x20C00000 && mid == 0 {
        return ZPC_TIP20;
    }
    if hi == 0x1c000000 && mid == 0 && lo == 0 {
        return ZPC_TEMPO_STATE;
    }
    if hi == 0x1c000000 && mid == 0 && lo == 1 {
        return ZPC_INBOX;
    }
    if hi == 0xfeec0000 && mid == 0 && lo == 1 {
        return ZPC_FEE;
    }
    if hi == 0x403C0000 && mid == 0 && lo == 0 {
        return ZPC_TIP403;
    }
    if hi == 0x4E4F4E43 && mid == 0x4500000000000000 && lo == 0 {
        return ZPC_NONCE;
    }
    if hi == 0xAAAAAAAA && mid == 0 && lo == 0 {
        return ZPC_KEYCHAIN;
    }
    if hi == 0xB10C0000 && mid == 0 && lo == 0 {
        return ZPC_RPG;
    }
    if hi == 0x10600000 && mid == 0 && lo == 0 {
        return ZPC_CREDITS;
    }
    return 0;
}

// ---- dispatch helpers shared by the precompiles (tempo-precompiles dispatch.rs) ----

fn zc_input_cost(n: u64) -> u64 {
    let per = 6;
    if gas_tempo >= TEMPO_T11 {
        per = 30;
    }
    return (n + 31) / 32 * per;
}

// charge_input_cost: deducts the input cost or halts OutOfGas.
fn zc_charge_input(n: u64) -> u64 {
    return zc_use(zc_input_cost(n));
}

// missing_selector_result: revert with empty data from T1, else halt.
fn zc_missing_selector() -> u64 {
    if gas_tempo >= TEMPO_T1 {
        return zq_rev_empty();
    }
    zq_kind = ZQ_HALT;
    return ZQ_HALT;
}

// unknown_selector_result: UnknownFunctionSelector(bytes4).
fn zc_unknown_selector(inp: u64) -> u64 {
    zq_sel(0xaa4bc69a);
    zc_bzero(zq_buf + 4, 32);
    zc_bcopy(zq_buf + 4, inp, 4);
    zq_len = 36;
    return ZQ_REV;
}

// typed::mutate's static-call rejection.
fn zc_reject_static() -> u64 {
    if gas_tempo < TEMPO_T12 {
        return zq_sel(0xbeaba5b7);       // StaticCallNotAllowed()
    }
    zq_kind = ZQ_STATIC;
    return ZQ_STATIC;
}

// secp256k1 recovery of (digest word, r, s at 32-byte big-endian pointers,
// recid 0/1) into the address word out: 1 ok, 0 invalid (high s rejected,
// as alloy's recover_signer, and a zero signer).
fn zc_recover(dg: u64, rp: u64, sp: u64, recid: u64, out: u64) -> u64 {
    let t = zc_b + 160;
    w_to_be(t, 0, dg);
    let i = 0;
    while i < 32 fuel 32 {
        ec_in[i] = load8(t + i);
        ec_in[32 + i] = load8(rp + i);
        ec_in[64 + i] = load8(sp + i);
        i = i + 1;
    }
    if ecrecover_address(27 + recid) == 0 {
        return 0;
    }
    if ec_low_s == 0 {
        return 0;
    }
    let j = 0;
    while j < 20 fuel 20 {
        store8(t + j, ec_addr[j]);
        j = j + 1;
    }
    zc_addr_load(out, t);
    if w_is_zero(out) {
        return 0;
    }
    return 1;
}

// ---- CallRules ----

// fixed_gas(selector) per precompile (0 = none).
fn zm_fixed_gas(id: u64, inp: u64, n: u64) -> u64 {
    if id == ZPC_TIP20 {
        return zt_fixed_gas(inp, n);
    }
    if id == ZPC_RPG {
        if n >= 4 && zc_sel(inp) == ZR_CLAIM_SEL {
            return 100000;
        }
    }
    return 0;
}

// admit(data, caller): 0 Continue, else a ZQ_* kind (revert data set, or an error).
fn zm_admit(id: u64, inp: u64, n: u64, caller: u64) -> u64 {
    if id == ZPC_TIP20 {
        return zt_admit(inp, n, caller);
    }
    if id == ZPC_TIP403 {
        if w_is_zero(caller) {
            return 0;
        }
        return zq_sel(0x7253b902);       // OnlyPrecompiles()
    }
    if id == ZPC_NONCE {
        return zn_admit(inp, n, caller);
    }
    if id == ZPC_KEYCHAIN {
        return zk_admit(inp, n, caller);
    }
    if id == ZPC_RPG {
        return zr_admit(inp, n, caller);
    }
    if id == ZPC_CREDITS {
        return zsc_admit(inp, n, caller);
    }
    return 0;
}

// The precompile's own call (Precompile::call / call_with_l1_state).
fn zm_execute(id: u64, a: u64, inp: u64, n: u64, caller: u64) -> u64 {
    if id == ZPC_TIP20 {
        return zt_call(a, inp, n, caller);
    }
    if id == ZPC_TEMPO_STATE {
        return zts_call(inp, n, caller);
    }
    if id == ZPC_INBOX {
        return zi_call(inp, n, caller);
    }
    if id == ZPC_OUTBOX {
        return zw_call(inp, n, caller);
    }
    if id == ZPC_FEE {
        return zf_call(inp, n);
    }
    if id == ZPC_TIP403 {
        return zp_call(inp, n, caller);
    }
    if id == ZPC_NONCE {
        return zn_call(inp, n, caller);
    }
    if id == ZPC_KEYCHAIN {
        return zk_call(inp, n, caller);
    }
    if id == ZPC_RPG {
        return zr_call(inp, n, caller);
    }
    return zsc_call(inp, n, caller);
}

fn zm_result(r: u64) -> u64 {
    if r == 0 {
        return ZPC_OK;
    }
    if r == ZQ_REV || r == ZQ_PANIC {
        return ZPC_REVERT;
    }
    if r == ZQ_FATAL {
        zpc_fatal = zq_fatal;
        return ZPC_FATAL;
    }
    return ZPC_HALT;
}

// Copies the revert data to the output.
fn zm_out_err() -> u64 {
    zc_bcopy(zc_out, zq_buf, zq_len);
    zc_out_len = zq_len;
    return 0;
}

// Runs the zone precompile at address word a for caller word caller with
// calldata inp[0..n) and gas. is_static: STATICCALL context; is_direct: 0
// for DELEGATECALL / CALLCODE into it. Returns ZPC_OK / ZPC_REVERT /
// ZPC_HALT / ZPC_FATAL with zpc_out[0..zpc_out_len), zpc_gas_used (meaningful
// for OK / REVERT; a halt consumes the frame's gas) and zpc_refund (OK only).
// State changes of a failed call are reverted here too.
fn zpc_call(a: u64, caller: u64, inp: u64, n: u64, gas: u64, is_static: u64, is_direct: u64) -> u64 {
    let id = zpc_is_precompile(a);
    zpc_out = zc_out;
    zpc_out_len = 0;
    zpc_gas_used = 0;
    zpc_refund = 0;
    zc_out_len = 0;
    zq_len = 0;
    if id == 0 {
        return ZPC_FATAL;
    }
    if is_direct == 0 {
        zq_sel(0x0d89438e);              // DelegateCallNotAllowed()
        zm_out_err();
        zpc_out_len = zc_out_len;
        return ZPC_REVERT;
    }
    if gas < zc_input_cost(n) {
        return ZPC_HALT;
    }
    let fixed = zm_fixed_gas(id, inp, n);
    if fixed != 0 && gas < fixed {
        return ZPC_HALT;
    }
    let limit = gas;
    if fixed != 0 {
        limit = ZC_MAX;
    }
    zc_gas_begin(limit, is_static);
    if fixed != 0 {
        zc_credits = 0;
    }
    let snap = jr_n;
    w_copy(zm_caller, caller);
    let r = zm_admit(id, inp, n, zm_caller);
    let from_admit = r != 0;
    if r == 0 {
        r = zm_execute(id, a, inp, n, zm_caller);
    } else if r != ZQ_FATAL {
        // add_input_cost after an admission revert / error
        let ri = zc_charge_input(n);
        if ri != 0 {
            r = ri;
        }
    }
    let st = zm_result(r);
    if st == ZPC_REVERT {
        if id == ZPC_TIP20 && zq_len >= 4 && load8(zq_buf) == 0x83 && load8(zq_buf + 1) == 0x2f && load8(zq_buf + 2) == 0x98 && load8(zq_buf + 3) == 0xb5 {
            zq_sel(0xf4d678b8);          // redact: InsufficientBalance()
        }
        zm_out_err();
    }
    if from_admit == 0 && st == ZPC_OK && gas_tempo >= TEMPO_T4 {
        zpc_refund = zc_refund;
    }
    zpc_gas_used = zc_gas_used();
    if fixed != 0 && (st == ZPC_OK || st == ZPC_REVERT || st == ZPC_HALT) {
        zpc_gas_used = fixed;
        zpc_refund = 0;
    }
    if st != ZPC_OK {
        jr_revert(snap);
    }
    zpc_out = zc_out;
    zpc_out_len = zc_out_len;
    return st;
}
@legacy;
