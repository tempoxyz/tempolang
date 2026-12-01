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
