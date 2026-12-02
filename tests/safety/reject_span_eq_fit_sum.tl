// "let k = m + f" is no difference: no f + n <= m.
// Expected: tl0c: error 65 line 19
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
    if m > 65536 || f > 65536 { return 0; }
    let k = m + f;
    if n <= k {
        return sum8(p + f, n);
    }
    return 0;
}

fn main() -> u64 { return 0; }
