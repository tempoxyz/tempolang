// @modifies of span parameters: fill lists only its count, yet stores
// through its span buf.
// Expected: tl0c: error 131 line 11: @modifies of fill does not list span buf, written or passed on in fill
var mem: [u8; 16];
var fills: u64;

@span(buf, n)
@modifies(fills)
fn fill(buf: u64, n: u64) -> u64 {
    let v = load64(buf);
    if n >= 16 {
        store64(buf + 8, v);
    }
    return 0;
}

fn main() -> u64 {
    let b = bufaddr(mem);
    return fill(b, 16);
}
