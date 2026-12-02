// h = n / 1024 groups of 1025 bytes: h * 1025 is more than n for
// n = 1024 (the group is wider than the divisor).
// Expected: tl0c: error 65 line 12
var buf: [u8; 4096];

@total @span(q, h * 1025) @pre(h <= 4) fn g(q: u64, h: u64) -> u64 {
    return q ^ h;
}

@total @span(p, n) @pre(n <= 4096) fn f(p: u64, n: u64) -> u64 {
    let h = n / 1024;
    return g(p, h);
}

fn main() -> u64 {
    return f(bufaddr(buf), 1024) & 1;
}
