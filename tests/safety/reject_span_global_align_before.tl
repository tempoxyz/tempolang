// A read before the store: g may still be 0 there. tl0c: error 65 line 8.
@span(64) var g: u64;
var b: [u8; 128];
fn init() -> u64 {
    if g != 0 {
        return 0;
    }
    store64(g + 8, 1);
    g = (bufaddr(b) + 63) & 18446744073709551552;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
