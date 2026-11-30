// A branch that sets the index back before its continue: every assignment
// must be a step up, so the fuel does not bound the loop (error 65 line 7;
// a reset to 0 runs the loop forever when the byte loads agree).
@span(a, n) @pre(n <= 32) fn scan(a: u64, n: u64) -> u64 {
    let i = 0;
    let s = 0;
    while i < n fuel 32 {
        s = s + load8(a + i);
        if s == 5 { i = 0; continue; }
        i = i + 1;
    }
    return s;
}

var xa: [u8; 32];

fn main() -> u64 {
    return scan(bufaddr(xa), 20) + 42;
}
