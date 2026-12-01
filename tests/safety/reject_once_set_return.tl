// The region may return after setting the guard but before h's store: a
// later call finds g set and h still 0. tl0c: error 65 line 19.
var g: u64;
var h: u64;
var q: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        if q != 0 {
            return 0;
        }
        h = arena_alloc(32);
    }
    return 0;
}
fn main() -> u64 {
    q = 1;
    init();
    init(); store64(h + 8, 1);
    return 0;
}
