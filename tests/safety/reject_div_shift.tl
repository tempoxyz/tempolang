// x - 9 * w is at most 8, not 7: a shift by 8 * 8 = 64 traps.
// Expected: tl0c: error 65 line 5
@total @pre(x <= 1024) fn f(x: u64) -> u64 {
    let w = x / 9;
    return 1 << (8 * (x - 9 * w));
}

fn main() -> u64 {
    return f(17) & 1;
}
