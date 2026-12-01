// rem is n - off, but off moves to n after it: p + off is no span of rem bytes, so the load is not proven.
// Expected: tl0c: error 65 line 14
var tail: [u8; 16];

@total @span(p, n) fn rest(p: u64, n: u64, off: u64) -> u64 {
    if off > n {
        return 0;
    }
    let rem = n - off;
    off = n;
    let acc = 0;
    let i = 0;
    while i < rem && i < 64 fuel 64 {
        acc = acc ^ load8(p + off + i);
        i = i + 1;
    }
    return acc;
}

fn main() -> u64 {
    return rest(bufaddr(tail), 16, 0) & 1;
}
