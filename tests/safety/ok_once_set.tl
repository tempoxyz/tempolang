// Once-set globals (tl0c/safety.tl sf_once_sets, sf_once_post): when a
// call of an @once function returns, its guard var and every span global its
// region surely stores ahead of any return are nonzero, and since no store
// can leave them 0 again, later calls keep that (sf_gstay). Both guard
// shapes, a store after a non-call statement, a read after another call,
// and a read after the call in a branch. Runs: exit 0.
var g: u64;
var h: u64;
var w: u64;
var n: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        n = 7;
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
@total fn use(x: u64) -> u64 {
    init();
    store64(g + 56, 1);
    other();
    store64(h + 24, 2);
    if x != 0 {
        init2();
        store8(w + 4095, 3);
    }
    init2();
    store8(w, 4);
    return load64(g + 56);
}
fn main() -> u64 {
    if use(1) != 1 {
        return 1;
    }
    return 0;
}
