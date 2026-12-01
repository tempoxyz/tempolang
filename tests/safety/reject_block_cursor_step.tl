// The step (32) is past the guard's 16: off may pass n, so n - off may borrow at the loop's head.
// Expected: tl0c: error 65 line 8
var tail: [u8; 64];

@total @span(p, n) fn blocks(p: u64, n: u64) -> u64 {
    let acc = 0;
    let off = 0;
    while n - off >= 16 fuel 8796093022208 {
        acc = acc ^ load64(p + off + 8);
        off = off + 32;
    }
    return acc;
}

fn main() -> u64 {
    return blocks(bufaddr(tail), 48) & 1;
}
