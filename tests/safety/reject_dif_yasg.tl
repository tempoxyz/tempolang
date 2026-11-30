// No trip bound when the far end moves: the body steps n up with off, so
// n - off never shrinks.
// Expected: tl0c: error 65 line 8 (the loop's fuel)
@total @pre(n <= 1024) fn f(n: u64) -> u64 {
    let off = 0;
    let m = n;
    let c = 0;
    while m - off >= 8 && c < 100 fuel 64 {
        off = off + 8;
        m = m + 8;
        c = c + 1;
    }
    return c;
}

fn main() -> u64 { return f(100) & 1; }
