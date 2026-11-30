// ok_loop_carry.tl's eqb with the word branch leaving only when w is set:
// it can fall through with i stepped by 8, so i < n no longer holds at the
// byte loads after it (error 65 line 11). The fuel still bounds the loop.
@span(a, n, b, n) @pre(n <= 32) fn eqb(a: u64, b: u64, n: u64, w: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        if n - i >= 8 && load64(a + i) == load64(b + i) {
            i = i + 8;
            if w == 1 { continue; }
        }
        if load8(a + i) != load8(b + i) { return 0; }
        i = i + 1;
    }
    return 1;
}

var xa: [u8; 32];

fn main() -> u64 {
    return eqb(bufaddr(xa), bufaddr(xa), 20, 0) + 41;
}
