// A declared span array stored a block shorter than K: 16 bytes into a
// 32-byte element span.
// tl0c: error 65 line 11.
@span(32) var g_tab: [u64; 4];

@span(return, n) fn t_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn main() -> u64 {
    g_tab[0] = t_alloc(16);
    let p = g_tab[0];
    if p == 0 { return 0; }
    return load8(p + 31) & 0;
}
