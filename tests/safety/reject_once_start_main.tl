// Something calls main, so main's start-up calls may not have run when
// put starts: no start-up facts. tl0c: error 65 line 13.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
fn put(x: u64) -> u64 {
    let v = load64(h + 8);
    if x == 0 {
        return main();
    }
    return v;
}
fn main() -> u64 {
    init();
    return put(1);
}
