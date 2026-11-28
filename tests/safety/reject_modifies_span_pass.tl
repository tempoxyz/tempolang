// @modifies of span parameters: check lists nothing, and passes its span
// on to zero, which has no @modifies and writes it.
// Expected: tl0c: error 131 line 15: @modifies of check does not list span buf, written or passed on in check
var mem: [u8; 8];
@span(p, 8)
fn zero(p: u64) -> u64 {
    store64(p, 0);
    return 0;
}

@span(buf, n)
@modifies()
fn check(buf: u64, n: u64) -> u64 {
    let v = load64(buf);
    if v != 0 {
        return zero(buf);
    }
    return 1;
}

fn main() -> u64 {
    let b = bufaddr(mem);
    return check(b, 8);
}
