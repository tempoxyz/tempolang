// The step 2 can pass 0 (j = 1): the carried j + 2 <= n does not prove j - 2.
// Expected: tl0c: error 65 line 9
var buf: [u8; 64];

@total @span(p, n) @pre(n <= 64) fn f(p: u64, n: u64) -> u64 {
    let acc = 0;
    let j = n;
    while j > 0 fuel 64 {
        j = j - 2;
        acc = acc ^ load8(p + j);
    }
    return acc;
}

fn main() -> u64 {
    return f(bufaddr(buf), 7) & 1;
}
