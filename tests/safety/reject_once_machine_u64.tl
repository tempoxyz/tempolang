// A u64 guard tested against a machine's state: a plain guard's set value
// is the number 1, and only a number names it (73).
machine Once {
    Unset, Ready;
    Unset -> Ready;
}
var g: u64;
var tab: u64;
@once fn init(a: u64) -> u64 {
    if g == Once.Ready {
        return 0;
    }
    g = 1;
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
