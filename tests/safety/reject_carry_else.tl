// The else branch leaves and the then branch steps i: the then branch is
// the path that goes on, so i < n from the head does not hold after the if
// (error 65 line 10).
@span(a, n) @pre(n <= 32) fn scan(a: u64, n: u64) -> u64 {
    let i = 0;
    let s = 0;
    while i < n fuel 32 {
        if s < 100 { i = i + 8; } else { return s; }
        s = s + 1;
        s = s + load8(a + i);
        i = i + 1;
    }
    return s;
}

var xa: [u8; 32];

fn main() -> u64 {
    return scan(bufaddr(xa), 20) + 42;
}
