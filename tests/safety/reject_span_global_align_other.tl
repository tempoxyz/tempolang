// Another global's carve-out: g_big's store aligns inside the small
// array, whose 64 - 63 = 1 byte is not g_big's 880. tl0c: error 65 line 9.
@span(880) var g_big: u64;
@span(1) var g_one: u64;
var b_big: [u8; 960];
var b_small: [u8; 64];
fn init() -> u64 {
    g_one = (bufaddr(b_small) + 63) & 18446744073709551552;
    g_big = (bufaddr(b_small) + 63) & 18446744073709551552;
    store8(bufaddr(b_big), 0);
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
