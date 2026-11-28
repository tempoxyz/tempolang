// expect: trap
// A @span contract an unchecked caller does not meet: main (@trusted)
// passes a base 16 bytes below 2^64 as 100 mapped bytes. at's p + i is
// proven only by that span, which some call does not prove, so at checks
// on entry that p + n does not wrap (tl0c/safety.tl sf_pv_rck, gen.tl
// t0_rg_entry) and traps instead of wrapping.
@span(p, n) fn at(p: u64, n: u64, i: u64) -> u64 {
    if i < n {
        return p + i;
    }
    return 0;
}

@trusted("test: an unchecked caller passing past at's @span") fn main() -> u64 {
    return at(18446744073709551599 + argc(), 100, 50) & 1;
}
