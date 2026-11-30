// The narrowing holds until v is assigned: v = v + 100 moves it past it.
// Expected: tl0c: error 65 line 7
@total fn recid(v0: u64) -> u64 {
    let v = v0;
    if v == 27 || v == 28 {
        v = v0 + 0;
        return v - 27;
    }
    return 0;
}
fn main() -> u64 {
    return recid(27);
}
@legacy;
