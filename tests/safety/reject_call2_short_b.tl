// arg2 span is n * 32, shorter than @call2(64, at(16) * 64).
@call2(64, at(16) * 64) var g: u64;
var ctl: [u8; 64];
var buf: [u8; 128];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8 + n, "short arg2 scale") @span(p, n * 32) fn f(p: u64, n: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    store64(c + 16, n);
    return call2(g, c, p);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf), 2); }
