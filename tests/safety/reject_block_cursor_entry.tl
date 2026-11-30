// off enters as a parameter, not known at most n: n - off may borrow at the loop's head.
// Expected: tl0c: error 65 line 7
var tail: [u8; 16];

@total @span(p, n) fn blocks(p: u64, n: u64, off: u64) -> u64 {
    let acc = 0;
    while n - off >= 16 fuel 8796093022208 {
        acc = acc ^ load64(p + off + 8);
        off = off + 16;
    }
    return acc;
}

fn main() -> u64 {
    return blocks(bufaddr(tail), 16, 0) & 1;
}
