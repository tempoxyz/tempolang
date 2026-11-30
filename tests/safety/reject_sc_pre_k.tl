// A scaled @pre (tl0c/ensures.tl es_sc_pre) is proven at a call by the
// arguments' intervals or by the caller's own scaled fact on the same two
// locals with a scale at least as large: (mask + 1) * 16 <= tb does not
// give (mask + 1) * 32 <= tb. Rule mutation (es_sc_k taking any scale)
// proved it.
// Expected: tl0c: error 72 line 12
@pre((mask + 1) * 32 <= tb) fn cells32(mask: u64, tb: u64) -> u64 {
    return 1;
}

@pre(mask < 4294967296 && (mask + 1) * 16 <= tb) fn f(mask: u64, tb: u64) -> u64 {
    return cells32(mask, tb); // <- error
}

@trusted("an unchecked caller") fn main() -> u64 {
    return f(argc() * 7, argc() * 256);
}
