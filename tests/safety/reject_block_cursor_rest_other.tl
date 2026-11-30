// rem is m - off for an m that is not the span's length: p + off is no span of rem bytes, so the load is not proven.
// Expected: tl0c: error 65 line 13
var tail: [u8; 16];

@total @span(p, n) fn rest(p: u64, n: u64, m: u64, off: u64) -> u64 {
    if off > m {
        return 0;
    }
    let rem = m - off;
    let acc = 0;
    let i = 0;
    while i < rem && i < 64 fuel 64 {
        acc = acc ^ load8(p + off + i);
        i = i + 1;
    }
    return acc;
}

fn main() -> u64 {
    return rest(bufaddr(tail), 16, 32, 0) & 1;
}
