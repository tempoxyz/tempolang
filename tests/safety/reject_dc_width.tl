// A down cursor from n leaves j + 1 <= n: an 8-byte read at p + j is past.
// Expected: tl0c: error 65 line 10
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 64) fn f(p: u64, n: u64) -> u64 {
    let acc = 0;
    let j = n;
    while j > 0 fuel 64 {
        j = j - 1;
        acc = acc ^ load64(p + j);
    }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 8) & 1;
}
