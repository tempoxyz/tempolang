// The start-up call is boot, which is not @once: init's call inside it
// gives facts only after it in boot, not at put's entry.
// tl0c: error 65 line 18.
var g: u64;
var h: u64;
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        h = arena_alloc(32);
    }
    return 0;
}
@total fn boot() -> u64 {
    init();
    return 0;
}
@total fn put() -> u64 {
    return load64(h + 8);
}
fn main() -> u64 {
    boot();
    return put();
}
