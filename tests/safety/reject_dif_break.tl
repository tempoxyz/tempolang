// A break that leaves with off past n: nothing proves n - off after the
// loop (and the if's join drops off <= n at the body's end, so the head's
// n - off is unproven too).
// Expected: tl0c: error 65 line 10 (the head's n - off; check0 lists line 18 too)
var buf: [u8; 64];

@total @span(src, n) fn f(src: u64, n: u64) -> u64 {
    let off = 0;
    let c = 0;
    while n - off >= 8 && c < 64 fuel 64 {
        c = c + 1;
        if c == 3 {
            off = n + 1;
            break;
        }
        off = off + 8;
    }
    return n - off;
}

fn main() -> u64 { return f(bufaddr(buf), 40) & 1; }
