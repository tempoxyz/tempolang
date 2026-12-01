// A call between the store and the read may reset the global (drop
// stores 0): the store's nonzero fact is gone. tl0c: error 65 line 14.
@span(64) var g: u64;
var b: [u8; 128];
fn drop() -> u64 {
    g = 0;
    return 0;
}
fn init() -> u64 {
    if g != 0 {
        return 0;
    }
    g = (bufaddr(b) + 63) & 18446744073709551552;
    drop(); store64(g + 8, 1);
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
