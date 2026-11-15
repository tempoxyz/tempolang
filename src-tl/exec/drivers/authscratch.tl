// EIP-7702 authorization scratch (tx.tl tz_apply_auths): the r || s it
// hands to ecrecover stays inside tx.tl's scratch block, so the word after
// it (authorization 0's chain id, the next arena block) is unchanged. Exit
// 0 ok, 1 when that word changed.

fn main() -> u64 {
    exec_init();
    let a = tz_auth;
    w_zero(a);                       // chain id 0: any chain
    w_zero(a + 32);
    w_zero(a + 64);                  // nonce 0
    w_zero(a + 96);                  // y parity 0
    w_set64(a + 128, 1);             // r
    w_set64(a + 160, 1);             // s (below n / 2)
    tz_nauth = 1;
    let g = tz_t + 512;              // first word past the scratch block
    let k = 0;
    let before = 0;
    while k < 32 fuel 32 {
        before = wadd(before, wmul(span_ld8(g, 32, k), k + 1));
        k = k + 1;
    }
    tz_apply_auths();
    let after = 0;
    k = 0;
    while k < 32 fuel 32 {
        after = wadd(after, wmul(span_ld8(g, 32, k), k + 1));
        k = k + 1;
    }
    if after != before {
        return 1;
    }
    return 0;
}
