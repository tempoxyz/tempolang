// init's region calls peek before it stores h: peek is reached from the
// start-up call, so it gets no start-up fact (h is still 0 there).
// tl0c: error 65 line 7.
var g: u64;
var h: u64;
@total fn peek() -> u64 {
    return load64(h + 8);
}
@total @once fn init() -> u64 {
    if g == 0 {
        g = arena_alloc(64);
        peek();
        h = arena_alloc(32);
    }
    return 0;
}
fn main() -> u64 {
    init();
    return peek();
}
