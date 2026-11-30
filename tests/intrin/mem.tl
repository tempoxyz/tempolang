// tests/intrin/mem.tl: mmap (9), madvise (28), mlock (149), munlock (150)
// and mbind (237) against their contracts (src-tl/tl0c/intrinsics.tl).
// A fresh mmap: page-aligned, below 2^47, n bytes readable (and writable
// with PROT_WRITE); a failure in the -errno range (2^64 - 4095 up). Its
// six arguments reach rdi, rsi, rdx, r10, r8, r9 (a file mapping at an
// offset reads the file's bytes there). MAP_FIXED over pages the program
// owns replaces those pages and leaves the guard page after them guarded;
// a zeroing madvise acts on its n bytes, keeping hints keep every byte.
// The page-multiple assumption: a length that is not a multiple of 4096
// acts on whole pages (cases 30 and up show the kernel does round up,
// which is why the checker takes a constant length only as a multiple).
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

var tsb: [u8; 16];

// Whether the page at g still faults: a FUTEX_WAIT_PRIVATE on its first
// word with a zero timeout only reads it, and is -EFAULT exactly when the
// page is not readable (else -EAGAIN or -ETIMEDOUT at once).
fn guarded(g: u64) -> u64 {
    return syscall6(202, g, 128, 0, bufaddr(tsb), 0, 0) == EFAULT;
}

// A fresh mapping of n bytes: page-aligned below 2^47, n bytes of zero,
// written through when w.
fn fresh(c: u64, n: u64, prot: u64, flags: u64, fd: u64, w: u64) -> u64 {
    let p = syscall6(9, 0, n, prot, flags, fd, 0);
    yes(9, c, p < LIM47 && (p & 4095) == 0, p);
    if p >= LIM47 {
        return 0;
    }
    yes(9, c + 1, all(p, n, 0), 0);
    if w {
        fill(p, n, 'w');
        yes(9, c + 2, all(p, n, 'w'), 0);
    }
    return p;
}

fn main() -> u64 {
    // fresh: private, shared, noreserve, populate, read-only, file-backed
    fresh(1, 10000, 3, 34, NOFD, 1);
    fresh(4, 10000, 3, 33, NOFD, 1);
    fresh(7, 65536, 3, 16418, NOFD, 1);
    fresh(10, 8192, 3, 32802, NOFD, 1);
    fresh(13, 5000, 1, 34, NOFD, 0);
    let fd = memfd();
    if syscall6(77, fd, 8192, 0, 0, 0, 0) != 0 {
        setup_fail(2);
    }
    let src = gbuf(4096);
    fill(src, 4096, 'F');
    if syscall6(18, fd, src, 4096, 4096, 0, 0) != 4096 {
        setup_fail(3);
    }
    let s = fresh(16, 4096, 3, 1, fd, 0);
    // the file at offset 4096 through a private read-only mapping
    let f = syscall6(9, 0, 4096, 1, 2, fd, 4096);
    yes(9, 19, f < LIM47 && (f & 4095) == 0 && all(f, 4096, 'F'), f);
    // MAP_HUGETLB: a 2 MiB page if the system has any, else -errno
    let h = syscall6(9, 0, 2097152, 3, 262178, NOFD, 0);
    yes(9, 20, (h < LIM47 && (h & 4095) == 0) || h >= ERR_LO, h);
    // failures: -errno, never an address
    yes(9, 21, syscall6(9, 0, 0, 3, 34, NOFD, 0) >= ERR_LO, 0);
    yes(9, 22, syscall6(9, 0, 4611686018427387904, 3, 34, NOFD, 0) >= ERR_LO, 0);
    // MAP_FIXED | MAP_SHARED over a page the program owns, n = 4096: the
    // page now shows the file, the guard page after it still faults
    let q = gbuf(4096);
    yes(9, 23, guarded(q + 4096), 0);
    eq_(9, 24, syscall6(9, q, 4096, 3, 17, fd, 4096), q);
    yes(9, 25, all(q, 4096, 'F') && guarded(q + 4096), 0);
    eq_(9, 26, syscall6(9, q, 4096, 1, 18, fd, 0), q);
    yes(9, 27, all(q, 4096, 0) && guarded(q + 4096), 0);
    // the assumption's premise: 100 bytes act on the whole page (guard
    // kept), 4097 bytes act on two pages (the guard page is mapped)
    eq_(9, 30, syscall6(9, q, 100, 3, 17, fd, 4096), q);
    yes(9, 31, load8(q + 4095) == 'F' && guarded(q + 4096), 0);
    eq_(9, 32, syscall6(9, q, 4097, 3, 17, fd, 0), q);
    yes(9, 33, guarded(q + 4096) == 0, 0);
    // madvise hints that keep every byte, over two pages the program owns:
    // 0 or -EINVAL (not built into this kernel), never -EFAULT
    let a = gbuf(8192);
    fill(a, 8192, 'k');
    let adv = 0;
    while adv < 24 fuel 24 {
        if adv <= 3 || adv == 11 || (adv >= 14 && adv <= 17) || adv >= 19 {
            let r = syscall6(28, a, 8192, adv, 0, 0, 0);
            if r == EINVAL {
                skip(28, adv, r);
            } else {
                eq_(28, adv, r, 0);
            }
        }
        adv = adv + 1;
    }
    yes(28, 30, all(a, 8192, 'k') && guarded(a + 8192), 0);
    // zeroing advice: n bytes at a, a page ending at the guard page
    let z = gbuf(4096);
    fill(z, 4096, 'z');
    eq_(28, 31, syscall6(28, z, 4096, 4, 0, 0, 0), 0);
    yes(28, 32, all(z, 4096, 0) && guarded(z + 4096), 0);
    fill(z, 4096, 'z');
    eq_(28, 33, syscall6(28, z, 4096, 8, 0, 0, 0), 0);
    yes(28, 34, guarded(z + 4096), 0);
    let r18 = syscall6(28, z, 4096, 18, 0, 0, 0);
    if r18 == EINVAL {
        skip(28, 35, r18);
    } else {
        eq_(28, 35, r18, 0);
    }
    // MADV_REMOVE on shared memory (the memfd mapping s)
    if s != 0 {
        fill(s, 4096, 'r');
        eq_(28, 36, syscall6(28, s, 4096, 9, 0, 0, 0), 0);
        yes(28, 37, all(s, 4096, 0), 0);
    }
    // the assumption's premise: 1 byte of DONTNEED zeroes the whole page
    fill(z, 4096, 'z');
    eq_(28, 38, syscall6(28, z, 1, 4, 0, 0, 0), 0);
    yes(28, 39, load8(z + 4095) == 0, 0);
    // mlock / munlock: the bytes stay; -ENOMEM or -EPERM past RLIMIT_MEMLOCK
    let m = gbuf(4096);
    fill(m, 4096, 'm');
    in_(149, 1, syscall6(149, m, 4096, 0, 0, 0, 0));
    in_(150, 1, syscall6(150, m, 4096, 0, 0, 0, 0));
    yes(149, 2, all(m, 4096, 'm'), 0);
    // mbind(a, n, MPOL_DEFAULT, nm, maxnode, 0): 8 bytes of nm per 64 nodes
    let nm = gbuf(8);
    let r = syscall6(237, a, 8192, 0, nm, 64, 0);
    if refused(r) {
        skip(237, 1, r);
    } else {
        eq_(237, 1, r, 0);
        let nm2 = gbuf(512);
        eq_(237, 2, syscall6(237, a, 8192, 0, nm2, 4096, 0), 0);
        eq_(237, 3, syscall6(237, a, 8192, 0, 0, 0, 0), 0);
        let nm3 = gbuf(16);
        eq_(237, 4, syscall6(237, a, 8192, 0, nm3, 66, 0), 0);
        // the kernel reads whole words of maxnode - 1 bits: 64 nodes read
        // 8 bytes, 66 read 16 (65 read 8, where the contract allows 16)
        tight(237, 6, syscall6(237, a, 8192, 0, nm + 1, 64, 0));
        tight(237, 7, syscall6(237, a, 8192, 0, nm3 + 1, 66, 0));
    }
    yes(237, 5, all(a, 8192, 'k'), 0);
    return finish();
}
