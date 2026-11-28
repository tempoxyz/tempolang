// expect: trap
// load64(p + 8) on the right of an operator with a + the checker does not
// prove keeps its carry check (tl0c/gen.tl t0_rhs_ld wants sf_pvs 4 at the
// "+"): p = 2^64 - 4 carries and traps before any load.
// pv_store_loc.tl has the proven form.
@trusted("test: an address nothing bounds") fn peek(a: u64, p: u64) -> u64 {
    return a ^ load64(p + 8);
}

@trusted("test: an unchecked caller") fn main() -> u64 {
    return peek(argc(), 18446744073709551612);
}
