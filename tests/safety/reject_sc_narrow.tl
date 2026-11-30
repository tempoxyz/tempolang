// "o = c * K0" with c <= m and (m + C) * K <= N gives o + K <= N only
// for K0 <= K (tl0c/ensures.tl es_sc_let): 32-byte steps under a 16-byte
// fact give nothing. Rule mutation (no K0 <= K test) proved it.
// Expected: tl0c: error 72 line 12
@pre(o < tb) fn inside(o: u64, tb: u64) -> u64 {
    return 1;
}

@pre(mask < 4294967296 && (mask + 1) * 16 <= tb) fn f(mask: u64, tb: u64, w: u64) -> u64 {
    let c = w & mask;
    let o = c * 32;
    return inside(o, tb); // <- error
}

@trusted("an unchecked caller") fn main() -> u64 {
    return f(argc() * 7, argc() * 256, argc());
}
