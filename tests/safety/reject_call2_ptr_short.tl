// Indirect pointer stored at c + 0 has 8 bytes instead of arg2 (n) bytes.
@call2(16, 0, 0, arg2, 8, arg2) var g: u64;
var ctl: [u8; 16];
var a: [u8; 64];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8 + n, "short indirect ptr") @span(dst, 8, src, n) fn f(dst: u64, src: u64, n: u64) -> u64 {
    if g == 0 { return 0; }
    store64(bufaddr(ctl), dst);
    store64(bufaddr(ctl) + 8, src);
    return call2(g, bufaddr(ctl), n);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(a), bufaddr(a), 32); }
