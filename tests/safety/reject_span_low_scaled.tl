// The offset is i * 8 in a span of n bytes: i <= n bounds i, not i * 8.
// Expected: tl0c: error 65 line 6 (the load64)
@total @span(src, n) @pre(n <= 4096) fn sum(src: u64, n: u64) -> u64 {
    let s = 0; let i = 1;
    while i <= n fuel 4096 {
        s = s ^ load64(src + i * 8 - 8);
        i = i + 1;
    }
    return s;
}

fn main() -> u64 { return 0; }
