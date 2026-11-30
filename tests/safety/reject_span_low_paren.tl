// The proof needs the one expression p + i - K: (p + i) in a let loses
// the relation, so p + i stays the far end of the span.
// Expected: tl0c: error 65 line 8 (the load64)
@total @span(src, n) @pre(n <= 4096) fn sum(src: u64, n: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        let e = src + i;
        s = s ^ load64(e - 8);
        i = i + 8;
    }
    return s;
}

fn main() -> u64 { return 0; }
