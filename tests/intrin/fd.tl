// tests/intrin/fd.tl: the file-descriptor syscalls against their contracts
// (src-tl/tl0c/intrinsics.tl): no memory for close (3), lseek (8), fsync
// (74), fdatasync (75), ftruncate (77), fallocate (285), fadvise64 (221),
// flock (73), fcntl (72, commands 1..4), dup2 (33), eventfd2 (290) and
// epoll_create1 (291); 8 bytes per pollfd for poll (7); 8 bytes for pipe2
// (293); 12 bytes at ev for epoll_ctl (233) and 12 per event for
// epoll_wait (232). Buffers end at a guard page; the tight checks start
// one byte later.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> u64 {
    let fd = memfd();
    // no memory: scalar arguments only, and the result is not -EFAULT
    eq_(77, 1, syscall6(77, fd, 8192, 0, 0, 0, 0), 0);
    eq_(8, 1, syscall6(8, fd, 100, 0, 0, 0, 0), 100);
    eq_(74, 1, syscall6(74, fd, 0, 0, 0, 0, 0), 0);
    eq_(75, 1, syscall6(75, fd, 0, 0, 0, 0, 0), 0);
    in_(285, 1, syscall6(285, fd, 0, 0, 4096, 0, 0));
    in_(221, 1, syscall6(221, fd, 0, 4096, 4, 0, 0));
    eq_(73, 1, syscall6(73, fd, 2, 0, 0, 0, 0), 0);
    eq_(73, 2, syscall6(73, fd, 8, 0, 0, 0, 0), 0);
    ok_(72, 1, syscall6(72, fd, 1, 0, 0, 0, 0));
    eq_(72, 2, syscall6(72, fd, 2, 1, 0, 0, 0), 0);
    let fl = ok_(72, 3, syscall6(72, fd, 3, 0, 0, 0, 0));
    eq_(72, 4, syscall6(72, fd, 4, fl | 2048, 0, 0, 0), 0);
    eq_(33, 1, syscall6(33, fd, 200, 0, 0, 0, 0), 200);
    eq_(3, 1, syscall6(3, 200, 0, 0, 0, 0, 0), 0);
    in_(3, 2, syscall6(3, 200, 0, 0, 0, 0, 0));
    // pipe2(fds, flags): 8 bytes, both fds written
    let fds = gbuf(8);
    eq_(293, 1, syscall6(293, fds, 524288, 0, 0, 0, 0), 0);
    let wfd = load64(fds) >> 32;
    // (a faulting copy may still write the bytes before the page)
    tight(293, 2, syscall6(293, fds + 1, 524288, 0, 0, 0, 0));
    // poll(fds, k, ms): 8 bytes per pollfd, read and written back
    let p = gbuf(16);
    store64(p, wfd | 17179869184);
    store64(p + 8, 4294967295);
    eq_(7, 1, syscall6(7, p, 2, 0, 0, 0, 0), 1);
    yes(7, 2, (load8(p + 6) & 4) == 4, load8(p + 6));
    tight(7, 3, syscall6(7, p + 1, 2, 0, 0, 0, 0));
    // k = 1024, the contract's bound: 8192 bytes of ignored pollfds (fd -1)
    let big = gbuf(8192);
    fill(big, 8192, 255);
    let r = syscall6(7, big, 1024, 0, 0, 0, 0);
    if r == EINVAL {
        // RLIMIT_NOFILE below 1024: the kernel refuses before reading
        skip(7, 4, r);
    } else {
        eq_(7, 4, r, 0);
        tight(7, 5, syscall6(7, big + 8, 1024, 0, 0, 0, 0));
    }
    // eventfd2, epoll_create1: no memory
    let efd = ok_(290, 1, syscall6(290, 0, 524288, 0, 0, 0, 0));
    let ep = ok_(291, 1, syscall6(291, 524288, 0, 0, 0, 0, 0));
    // epoll_ctl(ep, op, fd, ev): 12 bytes at ev (packed epoll_event), or 0
    let ev = gbuf(12);
    store8(ev, 1);
    store8(ev + 4, 77);
    eq_(233, 1, syscall6(233, ep, 1, efd, ev, 0, 0), 0);
    tight(233, 2, syscall6(233, ep, 3, efd, ev + 1, 0, 0));
    eq_(233, 3, syscall6(233, ep, 2, efd, 0, 0, 0), 0);
    eq_(233, 4, syscall6(233, ep, 1, efd, ev, 0, 0), 0);
    // make efd readable, then epoll_wait(ep, ev, k, ms): 12 bytes per event
    let one = gbuf(8);
    store8(one, 1);
    eq_(1, 10, syscall6(1, efd, one, 8, 0, 0, 0), 8);
    let evs = gbuf(12);
    eq_(232, 1, syscall6(232, ep, evs, 1, 0, 0, 0), 1);
    yes(232, 2, load8(evs + 4) == 77 && (load8(evs) & 1) == 1, load8(evs + 4));
    tight(232, 3, syscall6(232, ep, evs + 1, 1, 0, 0, 0));
    let evb = gbuf(12288);
    eq_(232, 4, syscall6(232, ep, evb, 1024, 0, 0, 0), 1);
    let evp = gbuf(4092);
    eq_(232, 5, syscall6(232, ep, evp, 341, 0, 0, 0), 1);
    eq_(3, 3, syscall6(3, ep, 0, 0, 0, 0, 0), 0);
    return finish();
}
