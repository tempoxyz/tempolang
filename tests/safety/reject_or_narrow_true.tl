// Assumed true, v != 27 && v != 28 is a conjunction, not a disjunction:
// v is any value but those two, and the join must not be taken there.
// Expected: tl0c: error 65 line 6
@total fn recid(v: u64) -> u64 {
    if v != 27 && v != 28 {
        return v - 27;
    }
    return 0;
}
fn main() -> u64 {
    return recid(29) - 2;
}
@legacy;
