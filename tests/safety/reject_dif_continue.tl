// No head relation through a continue: the continue goes back to the
// head with off past n, so n - off can borrow there.
// Expected: tl0c: error 65 line 9 (the head's n - off)
var buf: [u8; 64];

@total @span(src, n) fn f(src: u64, n: u64) -> u64 {
    let off = 0;
    let c = 0;
    while n - off >= 8 && c < 64 fuel 64 {
        c = c + 1;
        if c == 3 {
            off = off + 100;
            continue;
        }
        off = off + 8;
    }
    return off;
}

fn main() -> u64 { return f(bufaddr(buf), 40) & 1; }
