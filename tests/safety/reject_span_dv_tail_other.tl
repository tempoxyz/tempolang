// q is the quotient of another length, not of p's m.
// Expected: tl0c: error 65 line 18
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

@total @span(p, m) fn tail(p: u64, m: u64, x: u64) -> u64 {
    let q = x / 64;
    if q > 65536 { return 0; }
    return sum8(p + 64 * q, m - 64 * q);
}

fn main() -> u64 { return 0; }
