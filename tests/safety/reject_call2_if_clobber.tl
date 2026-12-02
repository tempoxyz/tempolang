// Branch clears tracked stores via call and stores an oversized count: slot must not alias pre-if slot.
@call2(64, at(16) * 64) var g: u64;
var ctl: [u8; 64];
var buf: [u8; 128];
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}
fn nop() -> u64 { return 0; }
@jit(8 + n, "branch clobber") @span(p, n * 64) fn f(p: u64, n: u64, fl: u64) -> u64 {
    if g == 0 { return 0; }
    let c = bufaddr(ctl);
    store64(c + 16, n);
    if fl != 0 {
        nop();
        store64(c + 16, 999);
    }
    return call2(g, c, p);
}
fn main() -> u64 { g = emit_zero(); return f(bufaddr(buf), 2, 1); }
