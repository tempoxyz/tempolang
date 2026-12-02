// One byte past the whole 256-byte groups: (n / 256) * 256 + 1 may be
// n + 1 (n a multiple of 256), past p's n bytes.
// Expected: tl0c: error 65 line 11
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(p, n) @pre(n <= 4096) fn f(p: u64, n: u64) -> u64 {
    return sp(p, (n / 256) * 256 + 1);
}

fn main() -> u64 {
    return f(bufaddr(buf), 512) & 1;
}
