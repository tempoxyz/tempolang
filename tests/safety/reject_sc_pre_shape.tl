// A scaled @pre conjunct bounds its product from above: "(p + C) * K <= q"
// or "< q" (or q on the left with >= or >), p a parameter, C and K numbers
// or consts, q a parameter, number or const (tl0c/ensures.tl
// es_sc_pre_ok). A lower bound on a product is no such fact: 60, as for
// any other @pre conjunct the checker cannot read.
// Expected: tl0c: error 60 line 7
@pre((mask + 1) * 32 >= tb) fn f(mask: u64, tb: u64) -> u64 {
    return 1;
}

@trusted("an unchecked caller") fn main() -> u64 {
    return f(argc(), argc());
}
