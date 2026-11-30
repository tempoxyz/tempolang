// got steps by 1 inside an inner loop: it can step 4 times a pass, so the
// outer fuel (8) does not cap it at 8: got + 1 and tab[got] stay trap sites.
// Expected: tl0c: error 65 line 13 (check0 also lists line 17)
var tab: [u64; 9];
var hits: [u64; 64];
@total fn count() -> u64 {
    let got = 0;
    let i = 0;
    while i < 8 fuel 8 {
        let j = 0;
        while j < 4 fuel 4 {
            if hits[8 * i + j] == 1 {
                got = got + 1;
            }
            j = j + 1;
        }
        tab[got] = i;
        i = i + 1;
    }
    return got;
}
fn main() -> u64 {
    return count();
}
@legacy;
