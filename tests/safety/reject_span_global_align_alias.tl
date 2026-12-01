// A local copy of the aligned address keeps its span, but a second global
// set from that copy plus an offset has fewer bytes than it declares.
// tl0c: error 65 line 10.
@span(64) var g: u64;
@span(64) var h: u64;
var b: [u8; 128];
fn init() -> u64 {
    g = (bufaddr(b) + 63) & 18446744073709551552;
    let p = g;
    h = p + 8;
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
