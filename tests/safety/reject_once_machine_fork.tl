// A machine guard whose zero state has two edges out: no state is the one
// a set leads to, so the machine has no set value (73).
machine Once {
    Unset, Ready, Failed;
    Unset -> Ready | Failed;
    Ready -> Ready;
    Failed -> Failed;
}
var g: Once;
var tab: u64;

@once fn init(a: u64) -> u64 {
    if g == Once.Ready {
        return 0;
    }
    g = Once.Ready;
    tab = arena_alloc(64);
    return a;
}

@run fn on_msg(a: u64) -> u64 {
    init(a);
    store64(tab, a);
    return load64(tab);
}

fn main() -> u64 {
    return on_msg(1);
}
