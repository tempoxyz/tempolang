// Test-only ztx stand-in: "decodes" a 1-byte tx id into canned fields.
var ztx_type: u64;
var ztx_nonce: u64;
var ztx_gas_limit: u64;
var ztx_gas_price: u64;
var ztx_max_fee: u64;
var ztx_max_priority: u64;
var ztx_to: u64;
var ztx_value: u64;
var ztx_sender: u64;
var ztx_is_create: u64;
var ztx_input: u64;
var ztx_input_len: u64;
var ztx_nal: u64;
var ztx_nauth: u64;
var ztx_hash: u64;
var ztx_chain_id_set: u64;
var ztx_chain_id: u64;
var ztx_nonce_key: u64;
var ztx_ncalls: u64;
var ztx_fee_payer_state: u64;
var ztx_fee_payer: u64;
var ztx_fee_token_set: u64;
var ztx_fee_token: u64;
var ztx_sig_kind: u64;
var ztx_has_key_auth: u64;
var ztx_valid_after: u64;
var ztx_valid_before: u64;
var ztx_sig_gas: u64;
var ztx_unique_id: u64;
var ztx_key_id_ok: u64;
var ztx_key_id: u64;
var ztx_sig_inner_kind: u64;
var ztx_ka_key_id: u64;
var ztx_ka_key_type: u64;
var ztx_ka_is_admin: u64;
var ztx_ka_has_account: u64;
var ztx_ka_account: u64;
var ztx_ka_expiry: u64;
var ztx_ka_has_limits: u64;
var ztx_ka_has_calls: u64;
var ztx_ka_limits_n: u64;
var ztx_ka_chain_id: u64;
var ztx_ka_has_witness: u64;
var ztx_ka_sig_kind: u64;
var ztx_ka_sig_p: u64;
var ztx_ka_sig_len: u64;
var zt_txs: u64;      // per id: sender word, to word, gas limit, gas price, nonce
fn ztx_init() -> u64 {
    ztx_gas_price = arena_alloc(32);
    ztx_max_fee = arena_alloc(32);
    ztx_max_priority = arena_alloc(32);
    ztx_to = arena_alloc(32);
    ztx_value = arena_alloc(32);
    ztx_sender = arena_alloc(32);
    ztx_hash = arena_alloc(32);
    zt_txs = arena_alloc(128 * 16);
    ztx_nonce_key = arena_alloc(32);
    ztx_fee_payer = arena_alloc(32);
    ztx_fee_token = arena_alloc(32);
    ztx_unique_id = arena_alloc(32);
    return 0;
}
fn ztx_decode(a: u64, n: u64) -> u64 {
    let id = load8(a);
    if id == 0xff {
        return 1;
    }
    let r = zt_txs + 128 * id;
    ztx_type = load64(r + 88);
    ztx_chain_id_set = 1;
    ztx_chain_id = 421700001;
    ztx_ncalls = 2;
    w_set64(ztx_max_fee, load64(r + 72));
    w_set64(ztx_max_priority, load64(r + 72));
    w_copy(ztx_sender, r);
    w_copy(ztx_to, r + 32);
    ztx_gas_limit = load64(r + 64);
    w_set64(ztx_gas_price, load64(r + 72));
    ztx_nonce = load64(r + 80);
    w_zero(ztx_value);
    ztx_input = a + 1;
    ztx_input_len = n - 1;
    keccak256(a, n, ztx_hash);
    return 0;
}
fn ztx_recover() -> u64 {
    return 0;
}
fn ztx_al_addr(j: u64) -> u64 { return 0; }
fn ztx_al_nkeys(j: u64) -> u64 { return 0; }
fn ztx_al_key(j: u64, q: u64) -> u64 { return 0; }

fn ztx_call_create(k: u64) -> u64 { return 0; }
fn ztx_call_to(k: u64) -> u64 { return ztx_to; }
fn ztx_call_value(k: u64) -> u64 { return ztx_value; }
fn ztx_call_input(k: u64) -> u64 { return ztx_input; }
fn ztx_call_input_len(k: u64) -> u64 { return ztx_input_len; }
fn ztx_ka_recover(o: u64) -> u64 { return 1; }
fn ztx_ka_limit(i: u64, t: u64, l: u64) -> u64 { return 0; }
// No call scopes.
var ztx_ka_calls_n: u64;
var ztx_ka_rule_nrecip: u64;
fn ztx_ka_call(i: u64, t: u64) -> u64 { return 0; }
fn ztx_ka_rule(i: u64, j: u64) -> u64 { return 0; }
@legacy;
