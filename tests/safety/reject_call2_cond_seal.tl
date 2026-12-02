// mprotect(..., 5) inside a conditional branch does not prove the returned page is sealed.
@call2(64, 0) var g: u64;
var buf: [u8; 64];
@trusted("conditional seal") fn emit_cond(fl: u64) -> u64 {
    let p = mmap(4096);
    if fl != 0 { mprotect(p, 4096, 5); }
    return p;
}
@jit(8, "cond target") @span(c, 64) fn f(c: u64) -> u64 {
    if g == 0 { return 0; }
    return call2(g, c, 1);
}
fn main() -> u64 { g = emit_cond(0); return f(bufaddr(buf)); }
