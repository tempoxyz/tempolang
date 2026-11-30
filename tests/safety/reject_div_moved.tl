// x moved after w = x / 8: x - 8 * w may borrow (x = 8: 7 - 8).
// Expected: tl0c: error 65 line 7
@total @pre(x >= 1) fn f(x: u64) -> u64 {
    let y = x;
    let w = y / 8;
    y = y - 1;
    return y - 8 * w;
}

fn main() -> u64 {
    return f(8);
}
