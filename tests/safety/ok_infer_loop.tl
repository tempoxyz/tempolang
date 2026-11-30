// The inference prepass finds loop invariants as the real walk does, and
// a @trusted function's parameters take what its callers pass there: the
// links prev[i] = last (last = i + 1 under i < n, n at most 256) and the
// indexes idx[k] = i that fill() stores under i < n with n at most 8 are
// bounded, so prev[x] - 1 and idx[x] index 256- and 8-entry tables.
// Runs: exit 0.
var tab: [u64; 256];
var prev: [u64; 256];
var idx: [u64; 8];
var small: [u64; 8];
@total fn link(n0: u64) -> u64 {
    let n = n0;
    if n > 256 {
        n = 256;
    }
    let last = 0;
    let i = 0;
    while i < n fuel 256 {
        if tab[i] == 1 {
            prev[i] = last;
            last = i + 1;
        }
        i = i + 1;
    }
    return last;
}
@total fn back(x: u64) -> u64 {
    let p = prev[x & 255];
    if p == 0 {
        return 0;
    }
    return tab[p - 1];
}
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
    return small[idx[x & 7]];
}
fn main() -> u64 {
    tab[2] = 1;
    tab[5] = 1;
    fill(8);
    fill(3);
    return link(10) + back(5) + pick(2) - 7;
}
@legacy;
