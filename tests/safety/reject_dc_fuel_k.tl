// w = n / 16: the down cursor to 16 * w runs up to 15 trips, past fuel 8.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) fn f(p: u64, n: u64) -> u64 {
    let w = n / 16;
    let t = 0;
    let j = n;
    while j > 16 * w fuel 8 {
        j = j - 1;
        t = t ^ load8(p + j);
    }
    return t;
}

fn main() -> u64 {
    return f(bufaddr(buf), 31) & 1;
}
