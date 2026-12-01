// init is the right operand of &&, which may not run: no fact after it.
// tl0c: error 65 line 14.
var g: u64;
var q: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
    }
    return 0;
}
fn main() -> u64 {
    if q != 0 && init() == 0 {
    }
    store64(g + 8, 1);
    return 0;
}
