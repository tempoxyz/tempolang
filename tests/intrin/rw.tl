// tests/intrin/rw.tl: read (0), write (1), pread64 (17), pwrite64 (18) and
// getrandom (318) against their contracts (src-tl/tl0c/intrinsics.tl): n
// bytes at b, or the rest of a span (b = x + y, n = m - y). The kernel
// may stop early (a short count), so these show it stays inside n bytes;
// one byte less gives a short count rather than -EFAULT, so no tight check.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> u64 {
    let fds = gbuf(8);
    if syscall6(293, fds, 0, 0, 0, 0, 0) != 0 {
        setup_fail(1);
    }
    let rfd = load64(fds) & 4294967295;
    let wfd = load64(fds) >> 32;
    // n bytes, the buffer ending at the guard page
    let n = 1000;
    let b = gbuf(n);
    fill(b, n, 'a');
    eq_(1, 1, syscall6(1, wfd, b, n, 0, 0, 0), n);
    let d = gbuf(n);
    eq_(0, 1, syscall6(0, rfd, d, n, 0, 0, 0), n);
    yes(0, 2, all(d, n, 'a'), 0);
    // a whole page
    let pg = gbuf(4096);
    fill(pg, 4096, 'p');
    eq_(1, 2, syscall6(1, wfd, pg, 4096, 0, 0, 0), 4096);
    let pr = gbuf(4096);
    eq_(0, 3, syscall6(0, rfd, pr, 4096, 0, 0, 0), 4096);
    yes(0, 4, all(pr, 4096, 'p'), 0);
    // the rest of a span: x + y with m - y
    let m = 300;
    let x = gbuf(m);
    fill(x, m, 'b');
    eq_(1, 3, syscall6(1, wfd, x + 100, m - 100, 0, 0, 0), 200);
    let xr = gbuf(m);
    eq_(0, 5, syscall6(0, rfd, xr + 100, m - 100, 0, 0, 0), 200);
    yes(0, 6, all(xr + 100, 200, 'b') && all(xr, 100, 0), 0);
    // pwrite64 / pread64 on a memfd at an offset
    let fd = memfd();
    eq_(18, 1, syscall6(18, fd, b, n, 4096, 0, 0), n);
    eq_(18, 2, syscall6(18, fd, x + 100, m - 100, 0, 0, 0), 200);
    let d2 = gbuf(n);
    eq_(17, 1, syscall6(17, fd, d2, n, 4096, 0, 0), n);
    yes(17, 2, all(d2, n, 'a'), 0);
    let d3 = gbuf(m);
    eq_(17, 3, syscall6(17, fd, d3 + 100, m - 100, 0, 0, 0), 200);
    yes(17, 4, all(d3 + 100, 200, 'b'), 0);
    // getrandom(b, n, flags): n bytes at b
    let g = gbuf(64);
    eq_(318, 1, syscall6(318, g, 64, 0, 0, 0, 0), 64);
    let gp = gbuf(4096);
    eq_(318, 2, syscall6(318, gp, 4096, 0, 0, 0, 0), 4096);
    yes(318, 3, all(gp, 4096, 0) == 0, 0);
    eq_(318, 4, syscall6(318, gp + 4000, 96, 0, 0, 0, 0), 96);
    return finish();
}
