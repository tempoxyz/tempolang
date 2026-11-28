// expect: exit 42
// A right operand x * 2^k or C1 * C2 (tl0c/gen.tl t0_rhs2, t0_gen_r2mul):
// x * 16 whose product the checker proves fits (x < 1024) is shl rcx, 4
// with no trap, C1 * C2 an immediate, and adds of proven constants one
// add (t0_gen_op_simple). pv_mul_rhs_trap.tl keeps the check where the
// product is not proven.
const BASE = 4096;
const OFF = 64;
var tab: [u8; 32768];

@pre(i < 1024) fn cell(p: u64, i: u64) -> u64 {
    return p + BASE + OFF + 16 * i;
}

fn main() -> u64 {
    let p = bufaddr(tab);
    let a = wsub(cell(p, 3), p);      // 4096 + 64 + 48
    let b = wsub(cell(p, 1023), p);   // 4096 + 64 + 16368
    let c = (a & 65535) + 8 * 4 + 2 * 3;   // 4246
    if a == 4208 && b == 20528 && c == 4246 {
        return 42;
    }
    return 1;
}
