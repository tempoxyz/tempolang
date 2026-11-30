// w = x / 8 but the remainder is taken against 16 * w: it may borrow.
// Expected: tl0c: error 65 line 5
@total @pre(x <= 1024) fn f(x: u64) -> u64 {
    let w = x / 8;
    return x - 16 * w;
}

fn main() -> u64 {
    return f(8);
}
