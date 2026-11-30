// Slot regions: a - j with j a local is not followed (only minus a
// literal or const), nor is a slot parameter minus anything.
// Expected: tl0c: error 100 line 18 (check0 also lists line 24)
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
        k6_copy(a, a - l);
        l = l + 1;
    }
    return 0;
}
@slots(k6v, d) fn back(d: u64) -> u64 {
    return k6_copy(d, d - 1);
}
fn main() -> u64 {
    back(K6_B + 1);
    return run();
}
@legacy;
