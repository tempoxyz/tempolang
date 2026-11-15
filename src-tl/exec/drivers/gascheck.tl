// Gas schedule totality: for every (fork, tempo) row, gas_check() passes
// and the opcode count is the fork's. Prints one line per row; exits 1 on
// any failure.
fn row(fork: u64, tempo: Fork, want: u64) -> u64 {
    gas_set_fork(fork, tempo);
    let c = gas_check();
    let n = gas_op_count();
    put_num(fork);
    put(' ');
    put_num(tempo);
    put(' ');
    put_num(n);
    put(' ');
    put_num(c);
    put('\n');
    if c != 0 || n != want {
        return 1;
    }
    return 0;
}

fn main() -> u64 {
    exec_init();
    let bad = 0;
    bad = bad + row(FORK_CANCUN, Fork.None, 149);
    bad = bad + row(FORK_PRAGUE, Fork.None, 149);
    bad = bad + row(FORK_OSAKA, Fork.None, 150);
    bad = bad + row(FORK_OSAKA, Fork.T0, 151);
    bad = bad + row(FORK_OSAKA, Fork.T1, 151);
    bad = bad + row(FORK_OSAKA, Fork.T1A, 151);
    bad = bad + row(FORK_OSAKA, Fork.T1B, 151);
    let t = Fork.T1C;
    while t <= Fork.T13 fuel 32 {
        bad = bad + row(FORK_OSAKA, t, 150);
        t = Fork(t + 1);
    }
    bad = bad + row(FORK_OSAKA, Fork.T14, 151);
    bad = bad + row(FORK_OSAKA, Fork.T15, 151);
    flush();
    if bad != 0 {
        return 1;
    }
    return 0;
}
@legacy;
