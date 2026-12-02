// tests/node/fatal: a fatal exit names its code and site, and a parent
// names a child that failed (src-tl/rt.tl rt_fatal, rt_child; tl0c/gen.tl
// t0_fatal_rt under TL_FATAL=1). Linked after src-tl/rt.tl. The mode is
// the argument count: none, rt_fatal(77) from fx_site; 1, a child that
// exits 7, reaped; 2, a child killed by SIGKILL, reaped; 3, exit 0; 4, a
// raw exit_group(5) (syscall6(231, 5, ..)).
var fx_st: [u8; 16];

@halts("test: the fatal under test") fn fx_site(code: u64) -> u64 {
    if code != 0 {
        rt_fatal(code);
    }
    return 0;
}

@halts("test: forks and reaps one child") fn fx_child(kill: u64) -> u64 {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        if kill == 1 {
            syscall6(62, syscall6(39, 0, 0, 0, 0, 0, 0), 9, 0, 0, 0, 0);
        }
        exit(7);
    }
    let r = syscall6(61, pid, bufaddr(fx_st), 0, 0, 0, 0);
    rt_child(RT_CH_R3, pid, r, load64(bufaddr(fx_st)) & 4294967295);
    return 0;
}

@halts("test: the modes") fn main() -> u64 {
    let n = argc();
    if n == 1 {
        fx_site(77);
    }
    if n == 2 {
        fx_child(0);
    }
    if n == 3 {
        fx_child(1);
    }
    if n == 5 {
        syscall6(231, 5, 0, 0, 0, 0, 0);
    }
    return 0;
}
