// init runs on one branch only: after the join g may be 0.
// tl0c: error 65 line 15.
var g: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
    }
    return 0;
}
fn main() -> u64 {
    let x = 0;
    if x != 0 {
        init();
    }
    store64(g + 8, 1);
    return 0;
}
