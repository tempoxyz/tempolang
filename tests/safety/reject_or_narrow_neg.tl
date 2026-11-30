// Assumed false, v != 27 && v != 2 leaves v in 2 or 27: the join [2, 27]
// does not cover v - 27.
// Expected: tl0c: error 65 line 8
@total fn recid(v: u64) -> u64 {
    if v != 27 && v != 2 {
        return 0;
    }
    return v - 27;
}
fn main() -> u64 {
    return recid(27);
}
@legacy;
