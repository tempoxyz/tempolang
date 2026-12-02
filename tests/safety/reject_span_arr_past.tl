// A local loaded from a 20-byte declared span array read at byte 20 (one
// past K).
// tl0c: error 65 line 14.
@span(20) var g_dst: [u64; 4];

@span(return, n) fn t_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn main() -> u64 {
    g_dst[0] = t_alloc(20);
    let p = g_dst[0];
    if p == 0 { return 0; }
    return load8(p + 20) & 0;
}
