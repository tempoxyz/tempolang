// A span offset carries a lower bound as well as an upper one: top =
// stk + 32 * sp after 'sp >= 2' is at least 64 bytes into the span, so
// top - 32 and top - 64 cannot underflow and stay inside it (EVM stack
// operands read below the stack top).
// Expected: builds and checks clean.
const STKB = 32800;
var stk0: [u8; 32800];

@total @span(stk, n) fn pop2(stk: u64, n: u64, sp: u64) -> u64 {
    if n < STKB || sp < 2 || sp > 1024 {
        return 0;
    }
    let top = stk + 32 * sp;
    let a = top - 32;
    let b = top - 64;
    store64(b, load64(a) ^ 1);
    return load64(b);
}

fn main() -> u64 {
    return pop2(stk0, STKB, 2) & 1;
}
