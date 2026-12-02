// Quotient spans: with "let h = n / 1024;", K * (n / K) <= n for unsigned
// division (it rounds down), so the span of h * 1024 bytes at p, or of h
// groups of 1024 (@span(q, h * 1024)), fits p's n bytes; and with
// "let p = n - r;" (the "-" traps unless r <= n) the rest at src + p is a
// span of r bytes, so (r / 256) * 256 bytes there (or r / 256 groups of
// 256) fit too, also written inline as src + (n - r). (n / K) * K is at
// most n, so it cannot overflow even for an unbounded n (mulq). These are
// the JIT call wrappers' shapes (a stream of 1 KiB groups, then whole
// 256-byte groups of the rest).
// Expected: builds and checks clean. Runs: exit 205.
var buf: [u8; 4096];
var out: [u8; 4096];

@total @span(q, h * 1024, d, h * 1024) @pre(h <= 16) fn blk(q: u64, d: u64, h: u64) -> u64 {
    let acc = 0;
    let i = 0;
    while i < h fuel 16 {
        acc = acc ^ load8(q + 1024 * i);
        store8(d + 1024 * i, 1);
        i = i + 1;
    }
    return acc;
}

@total @span(q, g * 256) @pre(g <= 4) fn grp(q: u64, g: u64) -> u64 {
    let acc = 0;
    let i = 0;
    while i < g fuel 4 {
        acc = acc ^ load8(q + 256 * i);
        i = i + 1;
    }
    return acc;
}

@total @span(q, m) fn sp(q: u64, m: u64) -> u64 {
    let acc = m;
    if m >= 8 {
        acc = acc ^ load64(q);
    }
    return acc;
}

@total fn mulq(n: u64) -> u64 {
    let h = n / 1024;
    return h * 1024 ^ (n / 256) * 256;
}

@total @span(src, n, dst, n) @pre(n <= 16384) fn whole(src: u64, n: u64, dst: u64) -> u64 {
    let h = n / 1024;
    let a = 0;
    if h > 0 {
        a = blk(src, dst, h);
    }
    return a ^ sp(src, h * 1024) ^ sp(dst, 1024 * h) ^ sp(src, (n / 256) * 256) ^ sp(src, 8 * (n / 64));
}

@total @span(src, n) @pre(r < 1024) fn rest(src: u64, n: u64, r: u64) -> u64 {
    if r > n {
        return 0;
    }
    let p = n - r;
    let g = r / 256;
    let a = 0;
    if g > 0 {
        a = grp(src + p, g);
    }
    return a ^ sp(src + p, (r / 256) * 256) ^ sp(src + p, g * 256);
}

@total @span(src, n) fn resti(src: u64, n: u64, r: u64) -> u64 {
    if r > n {
        return 0;
    }
    return sp(src + (n - r), (r / 256) * 256) ^ sp(src + (n - r), r);
}

fn main() -> u64 {
    let k = 0;
    while k < 4096 fuel 4096 {
        buf[k] = k & 7;
        k = k + 1;
    }
    let a = whole(bufaddr(buf), 3000, bufaddr(out));
    let b = rest(bufaddr(buf), 3000, 700);
    let c = resti(bufaddr(buf), 3000, 700);
    let d = mulq(18446744073709551615) & 255;
    return (a ^ b ^ c ^ d ^ out[2048]) & 255;
}
