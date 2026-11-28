// expect: trap
// A @pre sum the checker proves (x < 100) in a function an unchecked
// caller reaches (this file is @legacy): the caller need not meet the @pre,
// so the sum keeps its carry check (tl0c/safety.tl sf_pv_final) and the
// overflow traps instead of wrapping.
@pre(x < 100) fn bump(x: u64) -> u64 {
    return x + 18446744073709551515;
}

fn main() -> u64 {
    return bump(argc() + 999);
}
@legacy;
