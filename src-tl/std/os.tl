// std::os: the operating system's clocks, one copy of the clock_gettime
// wrapper that node, store, xe, net and exec files each carried under
// their own prefix (cr_now, xo_now, r3s_clock, dd_now_ms, ...). Its world
// (tl0c/det.tl) is the seam: a call of std_os_clock_ns ends the
// determinism reach, and a simulation build defines the same function.
//
// Contract (what an auditor checks instead of the body):
//   - std_os_clock_ns(clk, ts)   clock_gettime(clk) into the 16 bytes at
//                                ts; returns its seconds * 10^9 plus its
//                                nanoseconds (wrapping), the 16 bytes left
//                                as the kernel wrote them
// Proven by tlc check0 (tests/std/run.sh): @total, with @span(ts, 16), so
// a checked caller proves the 16 bytes are mapped (error 65 otherwise), and
// the syscall meets its registry contract (tl0c/intrinsics.tl: syscall 228
// writes 16 bytes at ts). No @trusted, no loops.

world std_os { clock: std_os_clock_ns; }

@total @span(ts, 16) fn std_os_clock_ns(clk: u64, ts: u64) -> u64 {
    syscall6(228, clk, ts, 0, 0, 0, 0);
    return wadd(wmul(load64(ts), 1000000000), load64(ts + 8));
}

// The process's own id, a file descriptor's close, a sleep and plain reads
// and writes: one copy of each syscall the node, store, xe and net files
// wrapped under their own prefixes (nd_getpid, v2r_close, fpx_nap,
// dd_sys_read, ...).
//   - std_os_getpid()            getpid(2)
//   - std_os_close(fd)           close(2): 0 or a negative errno
//   - std_os_nanosleep(ts)       nanosleep(2) for the 16-byte timespec at
//                                ts (no remainder): 0 or a negative errno
//   - std_os_read(fd, p, n)      read(2) of at most n bytes into p[0..n)
//   - std_os_write(fd, p, n)     write(2) of p[0..n)
// Each is @total, its address arguments @span, and each syscall meets its
// registry contract (tl0c/intrinsics.tl: 39 and 3 touch no memory, 35 reads
// 16 bytes at req, 0 and 1 n bytes at b).

world std_os_proc { spawn: std_os_getpid; clock: std_os_nanosleep; disk: std_os_close, std_os_read, std_os_write; }

@total fn std_os_getpid() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

@total fn std_os_close(fd: u64) -> u64 {
    return syscall6(3, fd, 0, 0, 0, 0, 0);
}

@total @span(ts, 16) fn std_os_nanosleep(ts: u64) -> u64 {
    return syscall6(35, ts, 0, 0, 0, 0, 0);
}

@total @span(p, n) fn std_os_read(fd: u64, p: u64, n: u64) -> u64 {
    return syscall6(0, fd, p, n, 0, 0, 0);
}

@total @span(p, n) fn std_os_write(fd: u64, p: u64, n: u64) -> u64 {
    return syscall6(1, fd, p, n, 0, 0, 0);
}
