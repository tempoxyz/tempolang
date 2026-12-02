// c * (x / d) with c wider than d: 2 * (n / 1) is 2n bytes, past n.
// Expected: tl0c: error 65 line 10
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(p, n) @pre(n <= 2048) fn f(p: u64, n: u64) -> u64 {
    return sp(p, 2 * (n / 1));
}

fn main() -> u64 {
    return f(bufaddr(buf), 2048) & 1;
}
