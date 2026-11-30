// expect: exit 42
// The same call with a region that ends below 2^47 passes at's entry check
// and runs (pv_span_end_trap is the failing one).
var buf: [u8; 64];

@span(p, n) fn at(p: u64, n: u64, i: u64) -> u64 {
    if i < n {
        return load8(p + i);
    }
    return 0;
}

@trusted("test: an unchecked caller passing a mapped region") fn main() -> u64 {
    store8(bufaddr(buf) + 3, 42);
    return at(bufaddr(buf), 64, 3);
}
