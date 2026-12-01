// Start-up once-set globals with machine guards (tl0c/safety.tl
// sf_once_start, sf_once_lo): main's body opens with calls of two @once
// functions guarded by machine places, so at put's entry the span globals
// their regions store are nonzero, and each guard holds at least its set
// value (sf_once_setval: Once.Ready), as with a u64 guard. Runs: exit 0.
machine Once {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var g: Once;
var w: Once;
var h: u64;
var p: u64;
@total @once fn init() -> u64 {
    if g == Once.Unset {
        g = Once.Ready;
        h = arena_alloc(32);
    }
    return 0;
}
@total @once fn init2() -> u64 {
    if w != Once.Unset {
        return 0;
    }
    w = Once.Ready;
    p = mmap(4096);
    return 0;
}
@total fn other() -> u64 {
    return 0;
}
@total fn put(x: u64) -> u64 {
    store64(h + 24, x);
    other();
    store8(p + 4095, 3);
    return load64(h + 24);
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
