// expect: exit 0
// Conditions a local's bound decides (gen.tl t0_cmp_known) are compiled as
// their truth, and the other operands keep their order and short circuit.
var calls: u64;
fn side(v: u64) -> u64 {
    calls = calls + 1;
    return v;
}
fn g(id: u64, k: u64) -> u64 {
    if id >= 1000 - 16 || k >= 160 {
        return 7;
    }
    return id + k;
}
fn main() -> u64 {
    let k = 3;
    let r = 0;
    // k <= 3: k >= 10 false, k < 10 true
    if k >= 10 || side(1) == 1 {
        r = r + 1;
    }
    if k >= 10 || side(0) == 1 {
        r = r + 100;
    }
    if k < 10 && side(1) == 1 {
        r = r + 10;
    }
    if side(1) == 0 || k > 3 {
        r = r + 1000;
    }
    if k < 4 {
        r = r + 20;
    }
    if k > 5 {
        r = r + 5000;
    }
    if r != 31 || calls != 4 {
        return 1;
    }
    if g(5, 1) != 6 || g(984, 1) != 7 || g(3, 160) != 7 {
        return 2;
    }
    // inlined with a constant k: the k test is dropped, the id test kept
    if g(983, 0) != 983 || g(984, 0) != 7 {
        return 3;
    }
    // a while whose condition the bound decides false never runs
    let n = 0;
    while k > 3 fuel 10 {
        n = n + 1;
    }
    if n != 0 {
        return 4;
    }
    return 0;
}
@legacy;
