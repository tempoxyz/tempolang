// The == threshold on nv is only a guess: nv wraps at 9, past tab's 8
// entries, and the walk that checks the guess finds nv up to 8.
// Expected: tl0c: error 65 line 9
var tab: [u64; 8];
@total fn wrap(n: u64) -> u64 {
    let nv = 0;
    let i = 0;
    while i < n && i < 100 fuel 100 {
        tab[nv] = i;
        nv = nv + 1;
        if nv == 9 {
            nv = 0;
        }
        i = i + 1;
    }
    return nv;
}
fn main() -> u64 {
    return wrap(10) - 2;
}
@legacy;
