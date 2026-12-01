// w = n / 4 counts 4-byte words: p + 8 * i under i < w reads 8w bytes, past n.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 64) fn f(p: u64, n: u64) -> u64 {
    let w = n / 4;
    let acc = 0;
    let i = 0;
    while i < w fuel 16 { acc = acc ^ load64(p + 8 * i); i = i + 1; }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 64) & 1;
}
