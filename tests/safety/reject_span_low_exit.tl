// After the loop i > n: the guard's fact is gone.
// Expected: tl0c: error 65 line 8 (the load64)
@total @span(src, n) @pre(n <= 4096) fn last(src: u64, n: u64) -> u64 {
    let i = 8;
    while i <= n fuel 4096 {
        i = i + 8;
    }
    return load64(src + i - 8);
}

fn main() -> u64 { return 0; }
