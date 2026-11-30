// std::u256: 256-bit unsigned words in memory, four u64 limbs least
// significant first at a 32-byte address (exec/word.tl's layout).
//
// Contract:
//   - std_u256_set64(d, v)       d = v
//   - std_u256_add(d, a, b)      d = a + b mod 2^256; returns the carry (0 or 1),
//                                1 exactly when a + b >= 2^256
//   - std_u256_sub(d, a, b)      d = a - b mod 2^256; returns the borrow (0 or 1),
//                                1 exactly when a < b
//   - std_u256_cmp(a, b)         0 when a < b, 1 when a == b, 2 when a > b
// Zero and equality tests are std::bytes's std_bytes_is_zero32 and
// std_bytes_eq32 (the same 32 bytes), not repeated here.
// Every function reads all its sources before it writes d, so d may alias a
// or b. Proven by tlc check0: @total, @span(_, 32) on every word; the adc
// and sbb carries are 0 or 1 (the only way they could trap). The arithmetic
// identities are tests/std/t_u256.tl's (edge values against u64 references).

use std::bytes;

@total @span(d, 32) fn std_u256_set64(d: u64, v: u64) -> u64 {
    store64(d, v);
    store64(d + 8, 0);
    store64(d + 16, 0);
    store64(d + 24, 0);
    return 0;
}

@total @span(d, 32, a, 32, b, 32) fn std_u256_add(d: u64, a: u64, b: u64) -> u64 {
    let a0 = load64(a);
    let a1 = load64(a + 8);
    let a2 = load64(a + 16);
    let a3 = load64(a + 24);
    let b0 = load64(b);
    let b1 = load64(b + 8);
    let b2 = load64(b + 16);
    let b3 = load64(b + 24);
    let s0 = adc(a0, b0, 0);
    let c = carry();
    let s1 = adc(a1, b1, c);
    c = carry();
    let s2 = adc(a2, b2, c);
    c = carry();
    let s3 = adc(a3, b3, c);
    c = carry();
    store64(d, s0);
    store64(d + 8, s1);
    store64(d + 16, s2);
    store64(d + 24, s3);
    return c;
}

@total @span(d, 32, a, 32, b, 32) fn std_u256_sub(d: u64, a: u64, b: u64) -> u64 {
    let a0 = load64(a);
    let a1 = load64(a + 8);
    let a2 = load64(a + 16);
    let a3 = load64(a + 24);
    let b0 = load64(b);
    let b1 = load64(b + 8);
    let b2 = load64(b + 16);
    let b3 = load64(b + 24);
    let s0 = sbb(a0, b0, 0);
    let w = carry();
    let s1 = sbb(a1, b1, w);
    w = carry();
    let s2 = sbb(a2, b2, w);
    w = carry();
    let s3 = sbb(a3, b3, w);
    w = carry();
    store64(d, s0);
    store64(d + 8, s1);
    store64(d + 16, s2);
    store64(d + 24, s3);
    return w;
}

@total @span(a, 32, b, 32) fn std_u256_cmp(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        let x = load64(a + 24 - 8 * i);
        let y = load64(b + 24 - 8 * i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}
