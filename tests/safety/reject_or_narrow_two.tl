// The parts compare two different locals: neither is narrowed.
// Expected: tl0c: error 65 line 5
@total fn recid(v: u64, w: u64) -> u64 {
    if v == 27 || w == 28 {
        return v - 27;
    }
    return 0;
}
fn main() -> u64 {
    return recid(27, 28);
}
@legacy;
