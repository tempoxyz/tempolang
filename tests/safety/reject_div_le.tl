// i <= w: at i == w, p + 8 * w reads up to 8 bytes past the whole words.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 64) fn f(p: u64, n: u64) -> u64 {
    let w = n / 8;
    let acc = 0;
    let i = 0;
    while i <= w fuel 9 { acc = acc ^ load64(p + 8 * i); i = i + 1; }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 60) & 1;
}
