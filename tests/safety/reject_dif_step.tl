// A head relation the body breaks: the step is 16 but the condition only
// gives off + 8 <= n, so off <= n need not hold at the next head and
// n - off can borrow.
// Expected: tl0c: error 65 line 9 (the head's n - off)
var buf: [u8; 64];

@total @span(src, n) fn f(src: u64, n: u64) -> u64 {
    let off = 0;
    while n - off >= 8 fuel 140737488355328 {
        off = off + 16;
    }
    return off;
}

fn main() -> u64 { return f(bufaddr(buf), 40) & 1; }
