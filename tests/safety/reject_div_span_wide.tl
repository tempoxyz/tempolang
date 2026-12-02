// (n / 1024) * 1025 bytes: more than n for n = 1024.
// Expected: tl0c: error 65 line 11
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(p, n) @pre(n <= 4096) fn f(p: u64, n: u64) -> u64 {
    let h = n / 1024;
    return sp(p, h * 1025);
}

fn main() -> u64 {
    return f(bufaddr(buf), 1024) & 1;
}
