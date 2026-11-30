// j starts at m, unrelated to n: p + j may be past the span.
// Expected: tl0c: error 65 line 10
var buf: [u8; 64];

@total @span(p, n) @pre(m <= 64) fn f(p: u64, n: u64, m: u64) -> u64 {
    let acc = 0;
    let j = m;
    while j > 0 fuel 64 {
        j = j - 1;
        acc = acc ^ load8(p + j);
    }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 8, 64) & 1;
}
