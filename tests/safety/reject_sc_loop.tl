// A loop keeps c <= m at its head (tl0c/ensures.tl es_lp_pre) only when
// every assignment of c in its body is "c = A & m;": with c = (c + 1) &
// 4095 on one branch the second iteration's c may pass mask (p, masked in
// the body, still bounds q). Rule mutation (es_lp_all always 1) proved it.
// Expected: tl0c: error 72 line 16
@pre(o < tb) fn inside(o: u64, tb: u64) -> u64 {
    return 1;
}

@pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn f(mask: u64, tb: u64, w: u64) -> u64 {
    let c = w & mask;
    let it = 0;
    let s = 0;
    while it < 2 fuel 2 {
        let o = c * 32;
        s = wadd(s, inside(o, tb)); // <- error
        let p = (c + 1) & mask;
        let q = p * 32;
        s = wadd(s, inside(q, tb));
        if w > 3 {
            c = (c + 1) & mask;
        } else {
            c = (c + 1) & 4095;
        }
        it = it + 1;
    }
    return s;
}

@trusted("an unchecked caller") fn main() -> u64 {
    return f(argc() * 7, argc() * 256, argc());
}
