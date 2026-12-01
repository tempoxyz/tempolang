// init stores h only in a branch: h is not surely set when init returns,
// so put gets no fact for it. tl0c: error 65 line 16.
var g: u64;
var h: u64;
var c: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        if c == 0 {
            h = arena_alloc(32);
        }
    }
    return 0;
}
@total fn put() -> u64 {
    return load64(h + 8);
}
fn main() -> u64 {
    init();
    return put();
}
