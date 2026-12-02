// arg1 span is 32 bytes, shorter than @call2(64, 0).
@call2(64, 0) var g: u64;
var buf: [u8; 32];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8, "short arg1") @span(c, 32) fn f(c: u64) -> u64 {
    if g == 0 { return 0; }
    return call2(g, c, 1);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf)); }
