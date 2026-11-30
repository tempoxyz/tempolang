// tvx: ld strict
// tvx: ld4 strict
// tvx: g strict
// tvx: main strict
// Strict from the region-end entry check: g (@trusted) leaves ld's and
// ld4's @spans unproven, so each checks on entry that its region ends
// below 2^47; the checker drops the carry traps of p + i (i < n) and
// q + 3 from its region facts, and tvx validates them strict from the
// entry check's own outcome (tvx/src.tl tvs_span), no checker fact
// assumed.
var buf: [u8; 64];

@total @span(p, n) fn ld(p: u64, n: u64, i: u64) -> u64 {
    if i >= n {
        return 0;
    }
    return load8(p + i);
}

@total @span(q, 4) fn ld4(q: u64) -> u64 {
    return load8(q + 3);
}

@trusted("test: unproven spans") fn g(a: u64, n: u64, i: u64) -> u64 {
    return ld(a, n, i) + ld4(a);
}

fn main() -> u64 {
    return g(bufaddr(buf), 8, 3) + 42;
}
