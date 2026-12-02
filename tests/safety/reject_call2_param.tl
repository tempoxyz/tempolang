// call2 target is a parameter, not a verified @call2 global.
var buf: [u8; 64];
@jit(8, "param target") @span(c, 64) fn f(p: u64, c: u64) -> u64 {
    if p == 0 { return 0; }
    return call2(p, c, 1);
}
fn main() -> u64 { return f(0, bufaddr(buf)); }
