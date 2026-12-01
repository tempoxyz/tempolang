// A read before the @once call: g may still be 0. tl0c: error 65 line 12.
var g: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
    }
    return 0;
}
fn main() -> u64 {
    let x = 0;
    if x == 0 {
        store64(g + 8, 1);
    }
    init();
    return 0;
}
