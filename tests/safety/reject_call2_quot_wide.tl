// Quotient divisor 64 < stride 136: (n / 64) * 136 may exceed n.
@call2(64, at(16) * 136) var g: u64;
var ctl: [u8; 64];
var buf: [u8; 256];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8 + n, "wide quotient") @span(p, n) fn f(p: u64, n: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    let nb = n / 64;
    store64(c + 16, nb);
    return call2(g, c, p);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf), 128); }
