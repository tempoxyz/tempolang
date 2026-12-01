// The region calls helper before h's store, and helper calls init again:
// the guard is set, init returns at once and h is still 0 (init is on a
// call cycle, so its region gives no facts past the guard).
// tl0c: error 65 line 8.
var g: u64;
var h: u64;
fn helper() -> u64 {
    init(); store64(h + 8, 1);
    return 0;
}
@once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        helper();
        h = arena_alloc(32);
    }
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
