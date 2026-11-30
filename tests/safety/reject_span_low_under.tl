// Off by one below: K = 9 exceeds i's lower bound 8.
// Expected: tl0c: error 65 line 6 (the load8)
@total @span(src, n) @pre(n <= 4096) fn sum(src: u64, n: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        s = s ^ load8(src + i - 9);
        i = i + 8;
    }
    return s;
}

fn main() -> u64 { return 0; }
