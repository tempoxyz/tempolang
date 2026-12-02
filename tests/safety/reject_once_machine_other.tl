// A machine guard set to another machine's state (a cast of Other.Done):
// the set must be g's own terminal state, read through sf_once_setval (73;
// 261 too).
machine Once {
    Unset, Ready;
    Unset -> Ready;
}
machine Other {
    Idle, Done;
    Idle -> Done;
}
var g: Once;
var tab: u64;
@once fn init(a: u64) -> u64 {
    if g == Once.Ready {
        return 0;
    }
    g = Once(Other.Done);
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
