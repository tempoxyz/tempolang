// The key itself flowing into output: 208.
// Expected: tl0c: error 208 line 8
@deterministic;
const N = 64;
var k: u64;
@keyed(k) var tab: [u64; N];
fn leak() -> u64 {
    return k & 1;
}
fn main() -> u64 { k = 7; return leak() - 1; }
@keyed(k) fn home(x: u64) -> u64 { return (x ^ k) & (N - 1); }
@legacy;
