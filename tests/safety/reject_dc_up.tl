// j also steps up by 2 in the body: j may pass n, so p + j is unbounded.
// Expected: tl0c: error 65 line 12
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 64) fn f(p: u64, n: u64) -> u64 {
    let acc = 0;
    let k = 0;
    let j = n;
    while j > 0 && k < 64 fuel 64 {
        k = k + 1;
        j = j - 1;
        acc = acc ^ load8(p + j);
        if acc == 3 && j < 64 {
            j = j + 2;
        }
    }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 8) & 1;
}
