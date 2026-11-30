// The array is short by one byte of the alignment slack: 126 - 63 = 63
// bytes are left past the aligned address, not the 64 declared.
// tl0c: error 65 line 7.
@span(64) var g: u64;
var b: [u8; 126];
fn init() -> u64 {
    g = (bufaddr(b) + 63) & 18446744073709551552;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
