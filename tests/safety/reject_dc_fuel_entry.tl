// j starts at m, not at most n: the trip bound from n - 8 * w does not apply.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) @pre(m <= 64) fn f(p: u64, n: u64, m: u64) -> u64 {
    let w = n / 8;
    let t = 0;
    let j = m;
    while j > 8 * w fuel 8 {
        j = j - 1;
        t = t ^ j;
    }
    return t;
}

fn main() -> u64 {
    return f(bufaddr(buf), 8, 64) & 1;
}
