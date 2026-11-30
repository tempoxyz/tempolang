// i moves after the guard, so i <= n no longer holds at the load.
// Expected: tl0c: error 65 line 7 (the load64)
@total @span(src, n) @pre(n <= 4096) fn sum(src: u64, n: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        i = i + 8;
        s = s ^ load64(src + i - 8);
    }
    return s;
}

fn main() -> u64 { return 0; }
