// tvx: nib ok
// tvx: xnib ok
// A u8 store of an OR (or XOR) of a nibble and a masked byte, which gen
// stores with no check: the path's bounds must rule out its trap.

var nb: [u8; 32];

fn nib(p: u64, x: u64) -> u64 {
    if x < 16 && p < 32 {
        let old = nb[p];
        nb[p] = (old & 240) | x;
    }
    return 0;
}

fn xnib(p: u64, x: u64) -> u64 {
    if x < 16 && p < 32 {
        let old = nb[p];
        nb[p] = (old & 240) ^ x;
    }
    return 0;
}

fn main() -> u64 {
    nib(argc(), argc() + 1);
    xnib(argc(), argc() + 2);
    return 0;
}
