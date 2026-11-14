// tlc_caps PROGRAM ARGS...: runs PROGRAM with ARGS (execve, the same stdin,
// stdout and stderr), for src-tl/tests/tlc_caps.run's runs of $B/tlc_caps:
// tlc built by scripts/test.sh with check.tl's capacity bounds lowered
// (CK_NT, CK_NREC, CK_KEYS, CK_KST, CK_ROWS) and prover.tl's (MAX_ROWS), so that small programs reach
// each limit diagnostic a real program's size does not.

fn main() -> u64 {
    let n = argc();
    if n < 2 {
        exit(2);
    }
    let av = arena_alloc(n * 8);
    let i = 1;
    while i < n fuel 64 {
        store64(av + (i - 1) * 8, sys_argv(i));
        i = i + 1;
    }
    store64(av + (n - 1) * 8, 0);
    let envp = arena_alloc(8);
    store64(envp, 0);
    syscall6(SYS_EXECVE, load64(av), av, envp, 0, 0, 0);
    exit(127);
    return 0;
}
@legacy;
