// One call passes fill() n = 9, so idx's stores reach 8 and idx[x] no
// longer indexes small: the join covers every caller, @trusted or not.
// Expected: tl0c: error 65 line 16
var idx: [u64; 16];
var small: [u64; 8];
@trusted("a test of the prepass: fills idx[0..n)")
fn fill(n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1000 {
        idx[i] = i;
        i = i + 1;
    }
    return 0;
}
@total fn pick(x: u64) -> u64 {
    return small[idx[x & 15]];
}
fn main() -> u64 {
    fill(8);
    fill(9);
    return pick(2) - 0;
}
@legacy;
