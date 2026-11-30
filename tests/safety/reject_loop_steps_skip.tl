// ok_loop_carry.tl's eqb with the word branch's step in a block of its own
// before the continue's: the continue is reached without a step when the
// first condition fails and the second holds, so the fuel does not bound the
// loop (error 65 line 8).
@span(a, n, b, n) @pre(n <= 32) fn eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < n fuel 32 {
        if n - i >= 8 && load64(a + i) == load64(b + i) { i = i + 8; }
        if w == 1 { continue; }
        if i < n && load8(a + i) != load8(b + i) { return 0; }
        i = i + 1;
    }
    return 1;
}

var xa: [u8; 32];

fn main() -> u64 {
    return eqb(bufaddr(xa), bufaddr(xa), 20) + 41;
}
