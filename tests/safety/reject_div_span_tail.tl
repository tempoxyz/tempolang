// src + (m - r) with m unrelated to src's n bytes: the offset m - r may
// be past them.
// Expected: tl0c: error 65 line 14
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(src, n) @pre(m <= 4096) fn f(src: u64, n: u64, m: u64, r: u64) -> u64 {
    if r > m {
        return 0;
    }
    return sp(src + (m - r), (r / 256) * 256);
}

fn main() -> u64 {
    return f(bufaddr(buf), 64, 4096, 512) & 1;
}
