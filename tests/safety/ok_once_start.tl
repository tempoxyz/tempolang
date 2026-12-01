// Start-up once-set globals (tl0c/safety.tl sf_once_start): main's body
// opens with calls "f();", so every function they do not reach starts after
// they returned, and the guard and span globals of each @once one are
// nonzero at its entry. put reads g, h and w with no call of init in sight,
// across a call (sf_gstay); other runs first too but reads nothing.
// Runs: exit 0.
var g: u64;
var h: u64;
var w: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
@total @once fn init2() -> u64 {
    if w != 0 {
        return 0;
    }
    w = mmap(4096);
    return 0;
}
@total fn other() -> u64 {
    return 0;
}
@total fn put(x: u64) -> u64 {
    store64(g + 56, x);
    other();
    store64(h + 24, x);
    store8(w + 4095, 3);
    return load64(g + 56);
}
fn main() -> u64 {
    init();
    other();
    init2();
    if put(1) != 1 {
        return 1;
    }
    return 0;
}
