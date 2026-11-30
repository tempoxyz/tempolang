// Slot regions (src-tl/tl0c/own.tl): a local let once from a region
// (a = K6_B + 4 * l) passed as a - 3 names the same region, as
// K6_B + 4 * l - 3 written out would.
// Runs: exit 0.
var k6v: [u64; 256];
@slots(k6v, 32) const K6_B = 16;
@slots(k6v, d, a) fn k6_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        k6v[d * 4 + i] = k6v[a * 4 + i];
        i = i + 1;
    }
    return 0;
}
fn run() -> u64 {
    let l = 1;
    while l < 8 fuel 7 {
        let a = K6_B + 4 * l;
        k6_copy(a, a - 3);
        l = l + 1;
    }
    return 0;
}
fn main() -> u64 {
    return run();
}
@legacy;
