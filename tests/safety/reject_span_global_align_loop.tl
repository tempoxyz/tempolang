// The read comes first in the loop's body: on the first trip the store
// has not run, so the loop head joins g's unknown entry value.
// tl0c: error 65 line 9.
@span(64) var g: u64;
var b: [u8; 128];
fn init() -> u64 {
    let i = 0;
    while i < 2 fuel 2 {
        store64(g + 8, i);
        g = (bufaddr(b) + 63) & 18446744073709551552;
        i = i + 1;
    }
    return 0;
}
fn main() -> u64 {
    init();
    return 0;
}
