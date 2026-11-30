// tests/intrin/uring.tl: io_uring_setup (425) against its contract
// (src-tl/tl0c/intrinsics.tl): 120 bytes at p (struct io_uring_params),
// read and written back. A kernel without io_uring, or one that refuses it
// (sysctl kernel.io_uring_disabled, seccomp), refuses before reading p:
// SKIP.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> ! {
    let p = gbuf(120);
    let r = syscall6(425, 1, p, 0, 0, 0, 0);
    if refused(r) || r == ENOMEM {
        skip(425, 1, r);
    } else {
        ok_(425, 1, r);
        yes(425, 2, load8(p) == 1, load8(p));
        syscall6(3, r, 0, 0, 0, 0, 0);
        let q = gbuf(120);
        tight(425, 3, syscall6(425, 1, q + 1, 0, 0, 0, 0));
    }
    return finish();
}
