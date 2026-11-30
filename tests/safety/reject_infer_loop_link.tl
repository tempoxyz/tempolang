// prev[i] = last with last = i + 2 reaches 257: prev[x] - 1 can be 256,
// one past tab, and the prepass's invariant says so.
// Expected: tl0c: error 65 line 31
var tab: [u64; 256];
var prev: [u64; 256];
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
            last = i + 2;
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
    let q = p - 1;
    if q > 300 {
        return 0;
    }
    return tab[q];
}
fn main() -> u64 {
    tab[2] = 1;
    return link(10) + back(5);
}
@legacy;
