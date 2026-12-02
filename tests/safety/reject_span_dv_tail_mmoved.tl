// q == m / 64 for the old m; m grew after it, past p's bytes.
// Expected: tl0c: error 65 line 20
const SPAN_MAX = 140737488355328;

@total @span(p, n) fn sum8(p: u64, n: u64) -> u64 {
    let s = 0;
    let i = 0;
    while i < n fuel SPAN_MAX {
        s = s ^ load8(p + i);
        i = i + 1;
    }
    return s;
}

@total @span(p, cap) fn tail(p: u64, cap: u64) -> u64 {
    let m = cap;
    let q = m / 64;
    if m > 65536 { return 0; }
    m = m + 8;
    return sum8(p + 64 * q, m - 64 * q);
}

fn main() -> u64 { return 0; }
