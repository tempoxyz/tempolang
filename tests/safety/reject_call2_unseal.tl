// mprotect(..., 5) followed by mprotect(..., 3) unseals the page before returning.
@call2(64, 0) var g: u64;
var buf: [u8; 64];
@trusted("unsealed page") fn emit_unseal() -> u64 {
    let p = mmap(4096);
    mprotect(p, 4096, 5);
    mprotect(p, 4096, 3);
    return p;
}
@jit(8, "unsealed target") @span(c, 64) fn f(c: u64) -> u64 {
    if g == 0 { return 0; }
    return call2(g, c, 1);
}
fn main() -> u64 { g = emit_unseal(); return f(bufaddr(buf)); }
