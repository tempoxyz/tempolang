// The fact is about x, not y: y - 8 * w may borrow.
// Expected: tl0c: error 65 line 5
@total @pre(x <= 1024 && y <= 1024) fn f(x: u64, y: u64) -> u64 {
    let w = x / 8;
    return y - 8 * w;
}

fn main() -> u64 {
    return f(16, 8);
}
