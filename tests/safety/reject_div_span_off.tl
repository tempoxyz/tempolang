// The tail rule needs its pointer at the base of a span: q = src + 8 has
// n - 8 bytes, so q + (n - r) may leave fewer than r.
// Expected: tl0c: error 65 line 15
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(src, n) @pre(n >= 8) fn f(src: u64, n: u64, r: u64) -> u64 {
    if r > n {
        return 0;
    }
    let q = src + 8;
    return sp(q + (n - r), (r / 256) * 256);
}

fn main() -> u64 {
    return f(bufaddr(buf), 4096, 4096) & 1;
}
