// An @once function guarded by a machine (docs/TYPESTATE.md, "Machines";
// tl0c/safety.tl sf_once_setval): its set value is the machine's terminal
// state, the one the zero state's only edge leads to, found by structure.
// Both guard shapes, and the once-set facts (sf_once_sets): after a call
// of init the span global h is nonzero, as with a u64 guard. Runs: exit 0.
machine Once {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var g: Once;
var w: Once;
var h: u64;
@total @once fn init() -> u64 {
    if g == Once.Ready {
        return 0;
    }
    g = Once.Ready;
    h = arena_alloc(64);
    return 0;
}
@total @once fn init2() -> u64 {
    if w == Once.Unset {
        w = Once.Ready;
        }
    return 0;
}
@total fn other() -> u64 {
    return 0;
}
@total fn use(x: u64) -> u64 {
    init();
    other();
    store64(h + 56, x);
    init2();
    init();
    return load64(h + 56);
}
fn main() -> u64 {
    if use(1) != 1 {
        return 1;
    }
    return 0;
}
