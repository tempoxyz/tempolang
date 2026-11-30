// The only step before the continue is inside an inner loop, which may run
// no pass, so the continue can be reached without a step (error 65 line 8,
// the loop).
@span(a, n) @pre(n <= 32) fn scan(a: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let s = 0;
    let j = 0;
    while i < n fuel 32 {
        j = 0;
        while j < k && j < 4 fuel 4 { i = i + 1; j = j + 1; }
        if s == 0 { continue; }
        s = s + 1;
        i = i + 1;
    }
    return s;
}

var xa: [u8; 32];

fn main() -> u64 {
    return scan(bufaddr(xa), 20, 0) + 42;
}
