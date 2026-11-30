// expect: trap
// A region a caller does not verify is checked where it enters checked code
// (gen.tl t0_span_entry): main (@trusted) hands at's @span(p, n) a base
// whose region would end past 2^47 (no wrap: 2^47 - 8 + 100). at's entry
// compares p + n with 2^47 and traps, so at is not marked (sf_pv_taint)
// and its region-proven p + i compiles without a carry check.
@span(p, n) fn at(p: u64, n: u64, i: u64) -> u64 {
    if i < n {
        return p + i;
    }
    return 0;
}

@trusted("test: an unchecked caller passing a region past 2^47") fn main() -> u64 {
    return at(140737488355320 + argc(), 100, 50) & 1;
}
