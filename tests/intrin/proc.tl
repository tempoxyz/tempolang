// tests/intrin/proc.tl: the process syscalls against their contracts
// (src-tl/tl0c/intrinsics.tl): no memory for sched_yield (24), getpid
// (39), getppid (110), setpgid (109), setpriority (141), alarm (37), fork
// (57), clone (56), exit (60), exit_group (231), kill (62) and prctl
// PR_SET_PDEATHSIG (157); 4 bytes of status for wait4 (61); 144 bytes for
// getrusage (98); 16 for getrlimit (97) and setrlimit (160); n bytes for
// sched_getaffinity (204) and sched_setaffinity (203). Buffers end at a
// guard page; the tight checks start one byte later.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> ! {
    eq_(24, 1, syscall6(24, 0, 0, 0, 0, 0, 0), 0);
    let me = ok_(39, 1, syscall6(39, 0, 0, 0, 0, 0, 0));
    ok_(110, 1, syscall6(110, 0, 0, 0, 0, 0, 0));
    in_(109, 1, syscall6(109, 0, 0, 0, 0, 0, 0));
    eq_(37, 1, syscall6(37, 0, 0, 0, 0, 0, 0), 0);
    eq_(62, 1, syscall6(62, me, 0, 0, 0, 0, 0), 0);
    eq_(157, 1, syscall6(157, 1, 0, 0, 0, 0, 0), 0);
    eq_(157, 2, syscall6(157, 36, 0, 0, 0, 0, 0), 0);
    // fork, the child exits 5 (exit); wait4 writes 4 bytes of status
    let st = gbuf(4);
    let c1 = syscall6(57, 0, 0, 0, 0, 0, 0);
    if c1 == 0 {
        syscall6(60, 5, 0, 0, 0, 0, 0);
    }
    ok_(57, 1, c1);
    eq_(61, 1, syscall6(61, c1, st, 0, 0, 0, 0), c1);
    eq_(60, 1, load64(st - 4) >> 32, 1280);
    // clone(SIGCHLD | CLONE_FILES), the child exits 6 (exit_group)
    let c2 = syscall6(56, 1041, 0, 0, 0, 0, 0);
    if c2 == 0 {
        syscall6(231, 6, 0, 0, 0, 0, 0);
    }
    ok_(56, 1, c2);
    eq_(61, 2, syscall6(61, c2, st, 0, 0, 0, 0), c2);
    eq_(231, 1, load64(st - 4) >> 32, 1536);
    // clone(SIGCHLD): a fork; status 3 bytes before the page faults
    let c3 = syscall6(56, 17, 0, 0, 0, 0, 0);
    if c3 == 0 {
        syscall6(60, 0, 0, 0, 0, 0, 0);
    }
    ok_(56, 2, c3);
    tight(61, 3, syscall6(61, c3, st + 1, 0, 0, 0, 0));
    // the child was reaped all the same
    yes(61, 4, syscall6(61, c3, st, 1, 0, 0, 0) >= ERR_LO, 0);
    // getrusage(who, ru): 144 bytes, self and children
    let ru = gbuf(144);
    eq_(98, 1, syscall6(98, 0, ru, 0, 0, 0, 0), 0);
    eq_(98, 2, syscall6(98, 18446744073709551615, ru, 0, 0, 0, 0), 0);
    tight(98, 3, syscall6(98, 0, ru + 1, 0, 0, 0, 0));
    // getrlimit / setrlimit(RLIMIT_NOFILE, rl): 16 bytes, read back as set
    let rl = gbuf(16);
    eq_(97, 1, syscall6(97, 7, rl, 0, 0, 0, 0), 0);
    yes(97, 2, load64(rl) != 0 && load64(rl) <= load64(rl + 8), load64(rl));
    eq_(160, 1, syscall6(160, 7, rl, 0, 0, 0, 0), 0);
    // (a faulting copy may still write the bytes before the page: last)
    tight(160, 2, syscall6(160, 7, rl + 1, 0, 0, 0, 0));
    tight(97, 3, syscall6(97, 7, rl + 1, 0, 0, 0, 0));
    // sched_getaffinity(pid, n, m): writes the CPU mask's k bytes (k <= n)
    let big = gbuf(1024);
    let k = ok_(204, 1, syscall6(204, 0, 1024, big, 0, 0, 0));
    if k >= 8 && k <= 1024 {
        let m = gbuf(k);
        eq_(204, 2, syscall6(204, 0, k, m, 0, 0, 0), k);
        // sched_setaffinity reads k bytes (of n): set the mask it read
        eq_(203, 1, syscall6(203, 0, k, m, 0, 0, 0), 0);
        eq_(203, 3, syscall6(203, 0, 1024, big, 0, 0, 0), 0);
        tight(203, 2, syscall6(203, 0, k, m + 1, 0, 0, 0));
        // (a faulting copy may still write the bytes before the page: last)
        tight(204, 3, syscall6(204, 0, k, m + 1, 0, 0, 0));
    }
    // setpriority(PRIO_PROCESS, 0, 10): last, as it slows this process
    in_(141, 1, syscall6(141, 0, 0, 10, 0, 0, 0));
    return finish();
}
