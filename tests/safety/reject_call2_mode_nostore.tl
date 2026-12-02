// mode(40, 0, 8, 200) rejects arg2 == 0 when neither mode 1 nor length 0 was stored.
@call2(64, mode(40, 0, 8, 200), 8, 32) var g: u64;
var ctl: [u8; 64];
var dst: [u8; 32];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8, "missing mode store") @span(d, 32) fn f(d: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    store64(c + 8, d);
    return call2(g, c, 0);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(dst)); }
