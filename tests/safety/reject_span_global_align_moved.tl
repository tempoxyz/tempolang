// The global moved past its start after the aligned store: g + 16 has
// 48 of the 64 bytes. tl0c: error 65 line 8.
@span(64) var g: u64;
var b: [u8; 128];
fn init() -> u64 {
    g = (bufaddr(b) + 63) & 18446744073709551552;
    store64(g + 56, 1);
    g = g + 16;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
