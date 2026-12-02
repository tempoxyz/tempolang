// @call2 global called without proving nonzero.
@call2(64, 0) var g: u64;
var buf: [u8; 64];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8, "unchecked null target") @span(c, 64) fn f(c: u64, n: u64) -> u64 {
    return call2(g, c, n);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf), 1); }
