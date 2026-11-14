// zpc test stand-in for ztx.tl's key-authorization globals (drivers only).
var ztx_ka_is_admin: u64;
var ztx_ka_key_id: u64;
var ztx_ka_expiry: u64;
var ztx_ka_has_limits: u64;
var ztx_ka_limits_n: u64;
var ztx_ka_has_calls: u64;
var ztx_ka_calls_n: u64;
var ztx_ka_has_witness: u64;
var ztx_ka_witness: u64;
var ztx_ka_key_type: u64;
var zks_lim: u64;      // limits: token word, amount word, period (u64) per entry (72 bytes)

fn zks_init() -> u64 {
    ztx_ka_key_id = arena_alloc(32);
    ztx_ka_witness = arena_alloc(32);
    zks_lim = arena_alloc(72 * 64);
    return 0;
}

fn ztx_ka_limit(i: u64, token_w: u64, limit_w: u64) -> u64 {
    let e = zks_lim + 72 * i;
    w_copy(token_w, e);
    w_copy(limit_w, e + 32);
    return load64(e + 64);
}

// Batch calls (none in the probe scripts).
var ztx_ncalls: u64;

fn ztx_call_create(i: u64) -> u64 {
    return 0;
}

fn ztx_call_to(i: u64) -> u64 {
    return zks_lim;
}

fn ztx_call_input(i: u64) -> u64 {
    return zks_lim;
}

fn ztx_call_input_len(i: u64) -> u64 {
    return 0;
}

// Call scopes (none in the probe scripts: ztx_ka_calls_n stays 0).
var ztx_ka_rule_nrecip: u64;

fn ztx_ka_call(i: u64, target_w: u64) -> u64 {
    return 0;
}

fn ztx_ka_rule(i: u64, j: u64) -> u64 {
    ztx_ka_rule_nrecip = 0;
    return 0;
}

fn ztx_ka_recipient(i: u64, j: u64, k: u64, w: u64) -> u64 {
    return 0;
}
@legacy;
