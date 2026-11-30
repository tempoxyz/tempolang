// tvx: f strict
// tvx: h strict
// tvx: g strict
// tvx: main strict
// The region-end entry checks (tl0c/gen.tl t0_span_entry): f and h are
// checked and g (@trusted) leaves their @spans unproven, so each checks on
// entry that its region ends below 2^47 (p + n * K with its carry, and
// p < 2^47 - m for a constant length), which tvx's source side models
// (tvx/src.tl tvs_span).
var buf: [u8; 64];

@total @span(src, n, dst, 32) fn f(src: u64, n: u64, dst: u64) -> u64 {
    store64(dst, n);
    return 0;
}

@total @span(p, n * 8) fn h(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return load64(p);
}

@trusted("test: unproven spans") fn g(a: u64, n: u64) -> u64 {
    f(a, n, a);
    return h(a, n);
}

fn main() -> u64 {
    g(bufaddr(buf), 8);
    return 42;
}
