// A divisor that is a parameter: c may be 0 (the division traps, but no
// fact is kept) or anything, so (n / c) * c is not known below n.
// Expected: tl0c: error 65 line 11
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(p, n) @pre(c >= 1 && c <= 64) fn f(p: u64, n: u64, c: u64) -> u64 {
    return sp(p, (n / c) * c);
}

fn main() -> u64 {
    return f(bufaddr(buf), 64, 8) & 1;
}
