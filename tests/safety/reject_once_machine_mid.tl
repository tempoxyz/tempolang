// A machine guard whose region stores a state that is not the terminal
// one: Ready is terminal (Unset's only edge leads to it), Busy is not,
// so "g = Once.Busy" is no set and the region can run again (73).
machine Once {
    Unset, Busy, Ready;
    Unset -> Ready;
    Ready -> Ready;
    Busy -> Busy;
}
var g: Once;
var tab: u64;

@once fn init(a: u64) -> u64 {
    if g == Once.Ready {
        return 0;
    }
    g = Once.Busy;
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
