// One part leaves v unbounded below 27 (v < 30), so the join is [0, 29]
// and v - 27 stays a trap site.
// Expected: tl0c: error 65 line 6
@total fn recid(v: u64) -> u64 {
    if v == 27 || v < 30 {
        return v - 27;
    }
    return 0;
}
fn main() -> u64 {
    return recid(28) - 1;
}
@legacy;
