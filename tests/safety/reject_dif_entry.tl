// A head relation that fails on entry: off starts at 5 and n may be 0, so
// the first n - off can borrow.
// Expected: tl0c: error 65 line 8 (the head's n - off)
var buf: [u8; 64];

@total @span(src, n) fn f(src: u64, n: u64) -> u64 {
    let off = 5;
    while n - off >= 8 fuel 140737488355328 {
        off = off + 8;
    }
    return off;
}

fn main() -> u64 { return f(bufaddr(buf), 40) & 1; }
