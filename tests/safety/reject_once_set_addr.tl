// A bufaddr argument names the guard, so a raw store could set it without
// the region running: no once-set facts. tl0c: error 65 line 16.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = 1;
        h = arena_alloc(32);
    }
    return 0;
}
fn main() -> u64 {
    if bufaddr(g) == 0 {
        return 1;
    }
    init(); store64(h + 8, 1);
    return 0;
}
