// w moved after w = x / 8: x - 8 * w may borrow.
// Expected: tl0c: error 65 line 6
@total @pre(x <= 1024) fn f(x: u64) -> u64 {
    let w = x / 8;
    w = w + 1;
    return x - 8 * w;
}

fn main() -> u64 {
    return f(8);
}
