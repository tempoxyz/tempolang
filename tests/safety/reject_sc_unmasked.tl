// "o = c * K" gives o + K <= N (tl0c/ensures.tl es_sc_let) only with
// c bounded by the scaled fact's m: c = w & 4095 is not bounded by mask,
// so o < tb is not known; p, from w & mask, is.
// Expected: tl0c: error 72 line 15
@pre(o < tb) fn inside(o: u64, tb: u64) -> u64 {
    return 1;
}

@pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn f(mask: u64, tb: u64, w: u64) -> u64 {
    let c = w & 4095;
    let o = c * 32;
    let m = w & mask;
    let p = m * 32;
    let a = inside(p, tb);
    return wadd(a, inside(o, tb)); // <- error
}

@trusted("an unchecked caller") fn main() -> u64 {
    return f(argc() * 7, argc() * 256, argc());
}
