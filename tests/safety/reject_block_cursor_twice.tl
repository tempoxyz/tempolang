// off steps twice in one trip (16 + 8 past a 16-byte guard): it may pass n, so n - off may borrow at the loop's head.
// Expected: tl0c: error 65 line 8
var tail: [u8; 64];

@total fn blocks(n: u64, c: u64) -> u64 {
    let acc = 0;
    let off = 0;
    while n - off >= 16 fuel 4096 {
        acc = acc + 1;
        off = off + 16;
        if c != 0 {
            off = off + 8;
        }
    }
    return acc;
}

fn main() -> u64 {
    return blocks(40, 1) & 1;
}
