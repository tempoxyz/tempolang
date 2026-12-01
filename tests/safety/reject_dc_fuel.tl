// The down cursor from n to 8 * w runs up to 7 trips: fuel 6 is too little.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) fn f(p: u64, n: u64) -> u64 {
    let w = n / 8;
    let t = 0;
    let j = n;
    while j > 8 * w fuel 6 {
        j = j - 1;
        t = t ^ load8(p + j);
    }
    return t;
}

fn main() -> u64 {
    return f(bufaddr(buf), 15) & 1;
}
