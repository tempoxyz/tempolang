// An offset below the slack (off by one: + 62 under a 64-byte mask):
// rounding down can land up to one byte below the array's base.
// tl0c: error 65 line 7.
@span(64) var g: u64;
var b: [u8; 256];
fn init() -> u64 {
    g = (bufaddr(b) + 62) & 18446744073709551552;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
