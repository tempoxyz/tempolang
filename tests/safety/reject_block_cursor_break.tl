// A break leaves before the step with n - off as large as n: the tail stays unbounded, so tail[i] is not proven.
// Expected: tl0c: error 65 line 13
var tail: [u8; 16];

@total @span(p, n) fn blocks(p: u64, n: u64) -> u64 {
    let off = 0;
    while n - off >= 16 fuel 8796093022208 {
        if load8(p + off) == 0 {
            break;
        }
        off = off + 16;
    }
    let rem = n - off;
    let i = 0;
    while i < rem && i < 64 fuel 64 {
        tail[i] = 1;
        i = i + 1;
    }
    return rem;
}

fn main() -> u64 {
    return blocks(bufaddr(tail), 16) & 1;
}
