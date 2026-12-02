// Variable inside stored expression is reassigned before call2: tracked store must be dropped.
@call2(64, at(16) * 64) var g: u64;
var ctl: [u8; 64];
var buf: [u8; 256];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8 + m, "moved expr var") @span(p, m) fn f(p: u64, m: u64, k: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    let n = k;
    store64(c + 16, n / 64);
    n = m;
    return call2(g, c, p);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf), 128, 10000); }
