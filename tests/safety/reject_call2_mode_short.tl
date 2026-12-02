// mode(40, 0, 8, 200) in mode 1 rejects a 32-byte dst (needs 200 bytes).
@call2(64, mode(40, 0, 8, 200), 8, 32) var g: u64;
var ctl: [u8; 64];
var dst: [u8; 32];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
@jit(8, "short mode 1 dst") @modifies_assumed("emitted page stores no tl0 global") @span(d, 32) fn f(d: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    store64(c + 8, d);
    store64(c + 40, 1);
    call2(g, c, 0);
    store64(c + 40, 0);
    return 0;
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(dst)); }
