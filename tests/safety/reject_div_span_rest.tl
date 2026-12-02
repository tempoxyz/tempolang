// The rest from p = n - t holds t bytes, but r is unrelated to t: r may
// be more than n - p.
// Expected: tl0c: error 65 line 15
var buf: [u8; 4096];

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    return q ^ m;
}

@total @span(src, n) @pre(r < 1024) fn f(src: u64, n: u64, t: u64, r: u64) -> u64 {
    if t > n {
        return 0;
    }
    let p = n - t;
    return sp(src + p, (r / 256) * 256);
}

fn main() -> u64 {
    return f(bufaddr(buf), 64, 8, 512) & 1;
}
