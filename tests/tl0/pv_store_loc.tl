// expect: exit 42
// Stores at a local address and loads as a right operand (tl0c/gen.tl
// t0_st_loc / t0_st_emit, t0_rhs_ld): store64 / store8 at x or x + C (the
// + proven) take a computed value in rax and store it through x's register
// with no push / pop; load64(x + C) and load8(x + C) on the right of an
// operator load straight into rcx. Every load and store is still emitted,
// in source order. pv_store_loc_trap.tl and pv_rhs_ld_trap.tl keep the
// checks where nothing proves them.
var buf: [u8; 64];

@span(p, 64) fn fill(p: u64, k: u64) -> u64 {
    store64(p, wadd(k, 1));
    store64(p + 8, wmul(load64(p), 3));
    store8(p + 16, (k & 15) | 64);
    store64(p + 24, wadd(load64(p + 8), load8(p + 16)));
    return 0;
}

@span(p, 64, q, 64) fn same(p: u64, q: u64) -> u64 {
    if load64(p) != load64(q) || load64(p + 8) != load64(q + 8) || load8(p + 16) != load8(q + 16) {
        return 0;
    }
    return wadd(load64(p + 24), load8(q + 16));
}

fn main() -> u64 {
    let p = bufaddr(buf);
    fill(p, 4);
    // [p] 5, [p + 8] 15, [p + 16] 68, [p + 24] 83
    let s = same(p, p);
    if s == 151 && load8(p + 16) == 68 {
        return 42;
    }
    return 1;
}
