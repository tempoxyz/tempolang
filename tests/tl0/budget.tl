// expect: exit 42
// @budget(us_per_tx = X, stage = NAME) or (ns_per_tx = X, ...): metadata
// for the bench gates (tlc build0 syms, check0), no effect on the code.
@budget(us_per_tx = 2, stage = select) fn pick(x: u64) -> u64 {
    return x + 1;
}

@total @budget(stage = admit, ns_per_tx = 300) fn admit(x: u64) -> u64 {
    if x > 1000 {
        return 0;
    }
    return x * 2;
}

fn main() -> u64 {
    return admit(pick(20));
}
