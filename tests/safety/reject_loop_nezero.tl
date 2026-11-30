// l != 0 counts down from 9: nine passes, past fuel 8.
// Expected: tl0c: error 65 line 7 (check0 also lists line 9)
var tab: [u64; 9];
@total fn down() -> u64 {
    let l = 9;
    let s = 0;
    while l != 0 fuel 8 {
        l = l - 1;
        s = s + tab[l];
    }
    return s;
}
fn main() -> u64 {
    return down();
}
@legacy;
