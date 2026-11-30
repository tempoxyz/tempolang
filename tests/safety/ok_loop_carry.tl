// exec/tempo.tl's px_eqb (tl0c/safety.tl sf_rel_carry, sf_inc_multi): a
// word at a time while the bytes agree, the word branch stepping i by 8 and
// continuing, so every pass steps i up and the fuel of 32 bounds it; that
// branch always leaves, so i < n from the loop's head still holds for the
// byte loads after it. Runs: exit 42.
@span(a, n, b, n) @pre(n <= 32) fn eqb(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        if n - i >= 8 && load64(a + i) == load64(b + i) { i = i + 8; continue; }
        if load8(a + i) != load8(b + i) { return 0; }
        i = i + 1;
    }
    return 1;
}

var xa: [u8; 32];
var xb: [u8; 32];

fn main() -> u64 {
    store8(bufaddr(xb) + 19, 1);
    return 40 + eqb(bufaddr(xa), bufaddr(xa), 20) + eqb(bufaddr(xa), bufaddr(xb), 20) + eqb(bufaddr(xa), bufaddr(xb), 19);
}
