// rd runs among the start-up calls, ahead of init: it may run before h is
// stored, so it gets no start-up fact. tl0c: error 65 line 13.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
@total fn rd() -> u64 {
    return load64(h + 8);
}
fn main() -> u64 {
    rd();
    init();
    return rd();
}
