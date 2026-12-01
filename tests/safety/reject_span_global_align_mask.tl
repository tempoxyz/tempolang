// An alignment mask that is not ~(A - 1) for a power of two A: ~47 can
// clear bits the slack of 47 does not cover, so the result may fall below
// the array's base. tl0c: error 65 line 7.
@span(64) var g: u64;
var b: [u8; 160];
fn init() -> u64 {
    g = (bufaddr(b) + 47) & 18446744073709551568;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
