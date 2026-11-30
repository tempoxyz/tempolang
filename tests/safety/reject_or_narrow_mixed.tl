// A part that is not a one-token comparison (v + 0 == 28) stops the
// narrowing: v keeps its interval.
// Expected: tl0c: error 65 line 6
@total fn recid(v: u64) -> u64 {
    if v == 27 || v + 0 == 28 {
        return v - 27;
    }
    return 0;
}
fn main() -> u64 {
    return recid(27);
}
@legacy;
