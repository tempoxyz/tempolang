// The store check on a declared span array runs in @trusted functions too.
// tl0c: error 65 line 6.
@span(20) var g_dst: [u64; 4];

@trusted("caller passes 20 bytes") fn put(p: u64) -> u64 {
    g_dst[0] = p;
    return 0;
}

fn main() -> u64 {
    put(4096);
    let p = g_dst[0];
    if p == 0 { return 0; }
    return load8(p + 19) & 0;
}
