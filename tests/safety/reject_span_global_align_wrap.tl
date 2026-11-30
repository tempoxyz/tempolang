// A wrapping offset: 2^64 - 1 added to the base is no offset inside the
// array, so the aligned result has no span. tl0c: error 65 line 6.
@span(64) var g: u64;
var b: [u8; 128];
fn init() -> u64 {
    g = (bufaddr(b) + 18446744073709551615 + 64) & 18446744073709551552;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
