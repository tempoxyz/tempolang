// last = i + 1 under i < n reaches hi(n) = 256, one past hits' last
// index: the condition's bound is a threshold, not a proof.
// Expected: tl0c: error 65 line 16
var hits: [u64; 256];
@total fn lastof(n0: u64) -> u64 {
    let n = n0;
    if n > 256 {
        n = 256;
    }
    let last = 0;
    let i = 0;
    while i < n fuel 256 {
        if hits[i] == 1 {
            last = i + 1;
        }
        hits[last] = 0;
        i = i + 1;
    }
    return last;
}
fn main() -> u64 {
    return lastof(3);
}
@legacy;
