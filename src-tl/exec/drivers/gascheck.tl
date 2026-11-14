// Gas schedule totality: for every (fork, tempo) row, gas_check() passes
// and the opcode count is the fork's. Prints one line per row; exits 1 on
// any failure.
fn row(fork: u64, tempo: u64, want: u64) -> u64 {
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
    bad = bad + row(FORK_CANCUN, TEMPO_NONE, 149);
    bad = bad + row(FORK_PRAGUE, TEMPO_NONE, 149);
    bad = bad + row(FORK_OSAKA, TEMPO_NONE, 150);
    bad = bad + row(FORK_OSAKA, TEMPO_T0, 151);
    bad = bad + row(FORK_OSAKA, TEMPO_T1, 151);
    bad = bad + row(FORK_OSAKA, TEMPO_T1A, 151);
    bad = bad + row(FORK_OSAKA, TEMPO_T1B, 151);
    let t = TEMPO_T1C;
    while t <= TEMPO_T13 fuel 32 {
        bad = bad + row(FORK_OSAKA, t, 150);
        t = t + 1;
    }
    bad = bad + row(FORK_OSAKA, TEMPO_T14, 151);
    bad = bad + row(FORK_OSAKA, TEMPO_T15, 151);
    flush();
    if bad != 0 {
        return 1;
    }
    return 0;
}
@legacy;
