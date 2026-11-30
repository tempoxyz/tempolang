// A trip bound one short: n <= 71 lets "while n - off >= 8" step 8 bytes
// floor((71 - 8) / 8) + 1 = 8 times, past fuel 7.
// Expected: tl0c: error 65 line 9 (the loop's fuel)
var buf: [u8; 128];

@total @span(src, n) @pre(n <= 71) fn f(src: u64, n: u64) -> u64 {
    let off = 0;
    let s = 0;
    while n - off >= 8 fuel 7 {
        s = s ^ load64(src + off);
        off = off + 8;
    }
    return s;
}

fn main() -> u64 { return f(bufaddr(buf), 71) & 1; }
