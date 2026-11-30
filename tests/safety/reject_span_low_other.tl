// i is bounded by a's length, but the read is from b, whose length m may
// be smaller.
// Expected: tl0c: error 65 line 7 (the load64)
@total @span(a, n, b, m) @pre(n <= 4096 && m <= 4096) fn sum(a: u64, n: u64, b: u64, m: u64) -> u64 {
    let s = 0; let i = 8;
    while i <= n fuel 4096 {
        s = s ^ load64(a + i - 8) ^ load64(b + i - 8);
        i = i + 8;
    }
    return s;
}

fn main() -> u64 { return 0; }
