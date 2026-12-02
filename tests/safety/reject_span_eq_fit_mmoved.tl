// f + n <= m for the old m; m grew after the let, past p's bytes.
// Expected: tl0c: error 65 line 22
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

@total @span(p, cap) fn top(p: u64, cap: u64, f: u64, n: u64) -> u64 {
    let m = cap;
    if f > m { return 0; }
    let k = m - f;
    if m > 65536 { return 0; }
    m = m + 8;
    if n <= k {
        return sum8(p + f, n);
    }
    return 0;
}

fn main() -> u64 { return 0; }
