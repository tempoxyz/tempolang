// spf drivers/stub_zpc.tl: compile-time stand-in for the zone precompiles
// (src-tl/spf/zpc_main.tl and friends) until that lane lands them (docs/ARCHITECTURE.md, Zone SPF). NEVER in the
// core lists: tests/spf/files.sh --stubs appends it only while zpc_main.tl is not listed in
// src-tl/spf/build.d. Every zone precompile call is a FATAL (the block fails), so only
// fixtures that stop before execution can pass with it. Owner: driver+assembly lane.

var zpc_out: u64;
var zpc_out_len: u64;
var zpc_gas_used: u64;
var zpc_refund: u64;
var zpc_fatal: u64;

fn zpc_init() -> u64 {
    return 0;
}

fn zpc_is_precompile(a: u64) -> u64 {
    if load64(a + 24) == 0 && load64(a + 16) == 0x1c000000 && load64(a + 8) == 0 && load64(a) < 3 {
        return 1;
    }
    return 0;
}

fn zpc_call(a: u64, c: u64, inp: u64, n: u64, gas: u64, st: u64, direct: u64) -> u64 {
    zpc_out = inp + (a & 0) + (c & 0) + (n & 0) + (gas & 0) + (st & 0) + (direct & 0);
    zpc_out_len = 0;
    zpc_gas_used = 0;
    zpc_refund = 0;
    zpc_fatal = 80;
    return 3;
}

fn zpc_l1_reset() -> u64 {
    return 0;
}
fn zpc_l1_anchor_get() -> u64 {
    return 0;
}
fn zpc_l1_read_unmetered(a20: u64, s32: u64, b: u64, out: u64) -> u64 {
    return 2 + (a20 & 0) + (s32 & 0) + (b & 0) + (out & 0);
}
fn zpc_set_tx(h: u64, p: u64) -> u64 {
    return (h & 0) + (p & 0);
}
fn zpc_clear_tx() -> u64 {
    return 0;
}
fn zpc_set_millis(m: u64) -> u64 {
    return m & 0;
}
fn zpc_keychain_set_tx_origin(w: u64) -> u64 {
    return w & 0;
}
fn zpc_fm_default_fee_token(out: u64) -> u64 {
    return 1 + (out & 0);
}
fn zpc_tip20_is_initialized(w: u64) -> u64 {
    return w & 0;
}
fn zpc_tip20_balance_slot(holder: u64, out: u64) -> u64 {
    return 1 + (holder & 0) + (out & 0);
}
fn zpc_fm_collect_pre(p: u64, t: u64, amt: u64, b: u64) -> u64 {
    return 1 + (p & 0) + (t & 0) + (amt & 0) + (b & 0);
}
fn zpc_fm_collect_post(p: u64, t: u64, a: u64, r: u64, b: u64) -> u64 {
    return 1 + (p & 0) + (t & 0) + (a & 0) + (r & 0) + (b & 0);
}
fn zpc_nc_init(p: u64, t: u64, hk: u64, k: u64) -> u64 {
    return 1 + (p & 0) + (t & 0) + (hk & 0) + (k & 0);
}
fn zpc_nonce_get(a: u64, k: u64, out: u64) -> u64 {
    w_zero(out);
    return 1 + (a & 0) + (k & 0);
}
fn zpc_nonce_increment(a: u64, k: u64) -> u64 {
    return 1 + (a & 0) + (k & 0);
}
fn zpc_expiring_nonce_check(h: u64, vb: u64) -> u64 {
    return 1 + (h & 0) + (vb & 0);
}
@legacy;
