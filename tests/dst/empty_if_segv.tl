// Checker-accepted; tlc dst dies with SIGSEGV on its second op in every
// generator mode (seed 7, 1 seed, 2 ops, mode 0), while tlc run (the
// interpreter) runs it. Open: no .run line until gen.tl is fixed; then add
// "7 2 2000 0 < tests/dst/empty_if_segv.tl" to src-tl/tests/dst.run.
ledger fz;
state m: map[address] u256;
state s0: u256;
op o0(p: address, q: address, a: u64, b: u128, c: u256) {
    let x1 = c;
    require x1 <= m[p] else E4;
    require x1 <= s0 else E5;
    if (a + b) <= s0 {
    }
    m[p] -= x1;
    s0 -= x1;
    if ((s0 / 1) / 3) > a * b {
    }
}
