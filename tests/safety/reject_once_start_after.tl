// main opens with a statement other than a call "f();": init is no
// start-up call, so put's read gets no fact. tl0c: error 65 line 13.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
@total fn put() -> u64 {
    return load64(h + 8);
}
fn main() -> u64 {
    if argc() > 9 {
        return put();
    }
    init();
    return put();
}
