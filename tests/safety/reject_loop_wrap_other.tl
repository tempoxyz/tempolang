// The reset is on another local's test (i == 8), so nv is not kept
// below 8: thresholds come from comparisons of nv itself.
// Expected: tl0c: error 65 line 9 (check0 also lists line 10)
var tab: [u64; 8];
@total fn wrap(n: u64) -> u64 {
    let nv = 0;
    let i = 0;
    while i < n && i < 100 fuel 100 {
        tab[nv] = i;
        nv = nv + 1;
        if i == 8 {
            nv = 0;
        }
        i = i + 1;
    }
    return nv;
}
fn main() -> u64 {
    return wrap(5) - 5;
}
@legacy;
