// h is stored 0 elsewhere (drop), so a call can make it 0 again after
// init set it: no once-set fact. tl0c: error 65 line 17.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
fn drop() -> u64 {
    h = 0;
    return 0;
}
fn main() -> u64 {
    init(); drop(); store64(h + 8, 1);
    return 0;
}
