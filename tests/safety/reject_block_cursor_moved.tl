// The body lowers n: off <= n need not hold at the loop's head.
// Expected: tl0c: error 65 line 8
var tail: [u8; 64];

@total fn blocks(n: u64) -> u64 {
    let acc = 0;
    let off = 0;
    while n - off >= 16 fuel 4096 {
        acc = acc + 1;
        off = off + 16;
        if n >= 8 {
            n = n - 8;
        }
    }
    return acc;
}

fn main() -> u64 {
    return blocks(48) & 1;
}
