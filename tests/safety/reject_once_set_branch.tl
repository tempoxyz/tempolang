// h's store is inside a branch of the region, so a return from init does
// not mean it ran. tl0c: error 65 line 16.
var g: u64;
var h: u64;
var q: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        if q != 0 {
            h = arena_alloc(32);
        }
    }
    return 0;
}
fn main() -> u64 {
    init(); store64(h + 8, 1);
    return 0;
}
