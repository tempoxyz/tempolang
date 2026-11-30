// Now that a checked function checks a @span some call leaves unproven at
// its entry (gen.tl t0_span_entry), gset is checked rather than marked and
// both loads are proven; pv_taint_global_copy_u.tl has the marks below with
// gset unchecked.
// Taint rule 5 per span global through a copy: g is unsound (as in
// pv_taint_global_per), and h = g; copies its region, so h is too: both
// loads keep their jb traps. Runs: exit 42.
var buf: [u8; 64];
var buf2: [u8; 64];
var g: u64;
var h: u64;
@total @span(p, 64, return, 64) fn keep(p: u64) -> u64 {
    return p;
}

@total @span(p, 64) fn gset(p: u64) -> u64 {
    g = keep(p);
    h = g;
    return 0;
}

@trusted("test: a pointer with no span") fn tset(a: u64) -> u64 {
    return gset(a);
}

@total fn hload() -> u64 {
    if h == 0 {
        return 0;
    }
    return load8(h + 9);
}

fn main() -> u64 {
    tset(bufaddr(buf));
    return hload() ^ 42;
}
