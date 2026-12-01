// Another @once region sets the same guard first (pre), so init's region
// never runs and h stays 0: h is once-set only when every assignment of
// the guard is in init's region. tl0c: error 65 line 20.
var g: u64;
var h: u64;
@total @once fn pre() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
    }
    return 0;
}
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
fn main() -> u64 {
    pre(); init(); store64(h + 8, 1);
    return 0;
}
