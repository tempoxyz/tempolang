// expect: trap
// x * 16 the checker does not prove (x from an unchecked caller, unbounded)
// keeps its overflow check (tl0c/gen.tl t0_r2_mul_ok wants sf_pvs 4 at the
// "*"): the product of 2^60 + argc() and 16 overflows and traps.
// pv_mul_rhs.tl has the proven form.
@trusted("test: a product nothing bounds") fn cell(p: u64, i: u64) -> u64 {
    return p + 64 + 16 * i;
}

@trusted("test: a caller passing an index past 2^60") fn main() -> u64 {
    return cell(4096, 1152921504606846976 + argc());
}
