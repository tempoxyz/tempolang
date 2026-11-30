// Off by one above: i - 7 leaves 7 bytes of the span, not the 8 a load64
// reads.
// Expected: tl0c: error 65 line 7 (the load64)
@total @span(src, n) @pre(n <= 4096) fn sum(src: u64, n: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        s = s ^ load64(src + i - 7);
        i = i + 8;
    }
    return s;
}

fn main() -> u64 { return 0; }
