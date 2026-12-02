// k == m - f held for the old k: k reassigned after its let is not stable.
// Expected: tl0c: error 65 line 21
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

@total @span(p, m) fn top(p: u64, m: u64, f: u64, n: u64) -> u64 {
    if f > m { return 0; }
    let k = m - f;
    if k > 65536 { return 0; }
    k = k + 1;
    if n <= k {
        return sum8(p + f, n);
    }
    return 0;
}

fn main() -> u64 { return 0; }
