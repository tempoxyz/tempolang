// The registry's syscall contracts beyond the first table (tl0c/intrinsics.tl):
// futex wait and wake on an 8-byte word (a wait's timeout 16 bytes or none),
// fresh anonymous and shared mmaps whose results are spans (a stable length
// or a constant, once the -errno range is ruled out), madvise hints and a
// zeroing advice over whole pages, prctl(PR_SET_PDEATHSIG), getrusage,
// rlimits, sched_setaffinity, mbind, mlock, fdatasync, flock, fallocate,
// fadvise64, setpriority, setpgid, stat, unlink, getsockopt(SO_ERROR),
// getsockname, getpeername, accept and accept4 with an address, and
// io_uring_setup. These @total functions hold no raw site. Runs: exit 0.
var word: [u8; 8];
var ts: [u8; 16];
var ru: [u8; 144];
var rl: [u8; 16];
var mask: [u8; 128];
var nodes: [u8; 8];
var path: [u8; 4096];
var st: [u8; 144];
var soe: [u8; 4];
var sol: [u8; 4];
var urp: [u8; 128];
var sa: [u8; 128];
var sal: [u8; 4];

@total fn socks(fd: u64) -> u64 {
    syscall6(51, fd, bufaddr(sa), bufaddr(sal), 0, 0, 0);
    syscall6(52, fd, bufaddr(sa), bufaddr(sal), 0, 0, 0);
    syscall6(43, fd, bufaddr(sa), bufaddr(sal), 0, 0, 0);
    return syscall6(288, fd, bufaddr(sa), bufaddr(sal), 2048, 0, 0);
}

@total fn futexes() -> u64 {
    syscall6(202, bufaddr(word), 1, 1, 0, 0, 0);
    syscall6(202, bufaddr(word), 129, 1, 0, 0, 0);
    syscall6(202, bufaddr(word), 128, 1, bufaddr(ts), 0, 0);
    return syscall6(202, bufaddr(word), 0, 1, 0, 0, 0);
}

@total @span(return, n) fn shm(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
    if p > 18446744073709547520 {
        exit(70);
    }
    return p;
}

@total @span(return, 4096) fn page() -> u64 {
    let p = syscall6(9, 0, 4096, 3, 34, 18446744073709551615, 0);
    if p >= 140737488355328 {
        exit(71);
    }
    syscall6(28, p, 4096, 18, 0, 0, 0);
    syscall6(28, p, 4096, 4, 0, 0, 0);
    return p;
}

@total fn process() -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    syscall6(98, 0, bufaddr(ru), 0, 0, 0, 0);
    syscall6(97, 7, bufaddr(rl), 0, 0, 0, 0);
    syscall6(203, 0, 128, bufaddr(mask), 0, 0, 0);
    syscall6(141, 0, 0, 10, 0, 0, 0);
    syscall6(109, 0, 0, 0, 0, 0, 0);
    return 0;
}

@total @span(a, n) fn mem(a: u64, n: u64) -> u64 {
    syscall6(28, a, n, 14, 0, 0, 0);
    syscall6(28, a, n, 23, 0, 0, 0);
    syscall6(149, a, n, 0, 0, 0, 0);
    syscall6(237, a, n, 1, bufaddr(nodes), 64, 0);
    return 0;
}

@total fn files(fd: u64) -> u64 {
    syscall6(75, fd, 0, 0, 0, 0, 0);
    syscall6(73, fd, 8, 0, 0, 0, 0);
    syscall6(285, fd, 0, 0, 4096, 0, 0);
    syscall6(221, fd, 0, 0, 4, 0, 0);
    syscall6(4, bufaddr(path), bufaddr(st), 0, 0, 0, 0);
    syscall6(87, bufaddr(path), 0, 0, 0, 0, 0);
    syscall6(55, fd, 1, 4, bufaddr(soe), bufaddr(sol), 0);
    return syscall6(425, 8, bufaddr(urp), 0, 0, 0, 0);
}

fn main() -> u64 {
    futexes();
    let p = shm(65536);
    page();
    process();
    mem(p, 65536);
    files(4294967295);
    socks(4294967295);
    return 0;
}
