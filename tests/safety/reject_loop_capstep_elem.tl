// cv adds an element of w, whose stores are not bounded (w[i] = v for any
// v), so no cap: cv + w[i] and cv + 1 stay trap sites.
// Expected: tl0c: error 65 line 15 (check0 also lists line 18)
var w: [u64; 16];
@total fn put(i: u64, v: u64) -> u64 {
    if i < 16 {
        w[i] = v;
    }
    return 0;
}
@total fn sum() -> u64 {
    let cv = 0;
    let i = 0;
    while i < 16 fuel 16 {
        cv = cv + w[i];
        i = i + 1;
    }
    return cv + 1;
}
fn main() -> u64 {
    put(1, 18446744073709551615);
    return sum();
}
@legacy;
