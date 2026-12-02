// @call2 global assigned a non-JIT address (arena_alloc, not sealed RX).
@call2(64, 0) var g: u64;
var buf: [u8; 64];
@jit(8, "bad target") @span(c, 64) fn f(c: u64) -> u64 {
    if g == 0 { return 0; }
    return call2(g, c, 1);
}
fn main() -> u64 { g = arena_alloc(64); return f(bufaddr(buf)); }
