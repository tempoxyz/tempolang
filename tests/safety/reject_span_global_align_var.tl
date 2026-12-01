// A mask from a variable, not a constant: nothing says it is ~(A - 1).
// tl0c: error 65 line 8.
@span(64) var g: u64;
var b: [u8; 128];
var m: u64;
fn init() -> u64 {
    m = 18446744073709551552;
    g = (bufaddr(b) + 63) & (m ^ load8(bufaddr(b)));
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
