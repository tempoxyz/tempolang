@trusted("passes its 32-byte word cell") fn w_store4(d: u64, l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    return w_store4_s(d, l0, l1, l2, l3);
}
@span(d, 32) fn w_store4_s(d: u64, l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    store64(d, l0);
    store64(d + 8, l1);
    store64(d + 16, l2);
    store64(d + 24, l3);
    return 0;
}
fn w_neg(d: u64, a: u64) -> u64 {
    return w_neg_s(d, a);
}
@span(d, 32, a, 32) fn w_neg_s(d: u64, a: u64) -> u64 {
    let l0 = load64(a);
    let l1 = load64(a + 8);
    let l2 = load64(a + 16);
    let l3 = load64(a + 24);
    let r0 = wsub(0, l0);
    let w = l0 != 0;
    let r1 = wsub(wsub(0, l1), w);
    w = (l1 | w) != 0;
    let r2 = wsub(wsub(0, l2), w);
    w = (l2 | w) != 0;
    let r3 = wsub(wsub(0, l3), w);
    return w_store4(d, r0, r1, r2, r3);
}
