// The just-stored span is K bytes, no more: a store64 at K - 7 runs one
// byte past it. tl0c: error 65 line 7.
@span(64) var g: u64;
var b: [u8; 128];
fn init() -> u64 {
    g = (bufaddr(b) + 63) & 18446744073709551552;
    store64(g + 57, 1);
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
