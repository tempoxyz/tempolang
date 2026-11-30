// tests/intrin/lib.tl: shared helpers of the differential tests of the
// syscall contracts in src-tl/tl0c/intrinsics.tl (tests/intrin/README.md).
// Each program checks a contract against the running kernel: a buffer of
// exactly the contract's size ending at a PROT_NONE page (gbuf), the
// syscall, and the result. The programs issue raw syscall6 sites on
// purpose (they test the contract the checker trusts, so they cannot lean
// on it): the file is @trusted as a whole.
//
// Output, one line per check: "NR CASE RESULT VERDICT", RESULT signed
// (-errno as -N), VERDICT ok, tight (one byte less than the contract
// faulted, as it must), BAD, or SKIP (the kernel lacks the feature or
// refuses it, so the buffer was never reached). The exit status is 1 when
// any check is BAD, 2 when the setup failed (NR 999), 3 when nothing ran,
// else 0. tests/intrin/run.sh folds the lines per NR.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

const EFAULT = 18446744073709551602;
const ENOSYS = 18446744073709551578;
const EPERM = 18446744073709551615;
const EINVAL = 18446744073709551594;
const EAGAIN = 18446744073709551605;
const ENOMEM = 18446744073709551604;
const EACCES = 18446744073709551603;
const ENAMETOOLONG = 18446744073709551580;
const ETIMEDOUT = 18446744073709551506;
// The -errno range: 2^64 - 4095 up.
const ERR_LO = 18446744073709547521;
const LIM47 = 140737488355328;
const NOFD = 18446744073709551615;

var lo_buf: [u8; 128];
var lo_n: u64;
var lo_bad: u64;
var lo_count: u64;

fn lo_c(c: u64) -> u64 {
    if lo_n < 120 {
        lo_buf[lo_n] = c;
        lo_n = lo_n + 1;
    }
    return 0;
}

fn lo_u(v: u64) -> u64 {
    let d = 1;
    let t = v;
    while t >= 10 fuel 20 {
        d = d * 10;
        t = t / 10;
    }
    while d > 0 fuel 20 {
        lo_c('0' + (v / d) % 10);
        d = d / 10;
    }
    return 0;
}

fn lo_s(v: u64) -> u64 {
    if v >= ERR_LO {
        lo_c('-');
        return lo_u(neg(v));
    }
    return lo_u(v);
}

// One check's line: verdict 0 ok, 1 BAD, 2 SKIP, 3 tight.
fn line(nr: u64, c: u64, r: u64, verdict: u64) -> u64 {
    lo_n = 0;
    lo_u(nr);
    lo_c(' ');
    lo_u(c);
    lo_c(' ');
    lo_s(r);
    lo_c(' ');
    if verdict == 0 {
        lo_c('o');
        lo_c('k');
    } else if verdict == 1 {
        lo_c('B');
        lo_c('A');
        lo_c('D');
        lo_bad = lo_bad + 1;
    } else if verdict == 3 {
        lo_c('t');
        lo_c('i');
        lo_c('g');
        lo_c('h');
        lo_c('t');
    } else {
        lo_c('S');
        lo_c('K');
        lo_c('I');
        lo_c('P');
    }
    lo_c(10);
    write(1, lo_buf, 0, lo_n);
    lo_count = lo_count + 1;
    return r;
}

// The kernel stayed inside the buffer: not -EFAULT.
fn in_(nr: u64, c: u64, r: u64) -> u64 {
    if r == EFAULT {
        return line(nr, c, r, 1);
    }
    return line(nr, c, r, 0);
}

// The kernel stayed inside and succeeded (a result below the -errno range).
fn ok_(nr: u64, c: u64, r: u64) -> u64 {
    if r >= ERR_LO {
        return line(nr, c, r, 1);
    }
    return line(nr, c, r, 0);
}

// Exactly v.
fn eq_(nr: u64, c: u64, r: u64, v: u64) -> u64 {
    if r != v {
        return line(nr, c, r, 1);
    }
    return line(nr, c, r, 0);
}

// Tight: one byte less than the contract and the kernel faults.
fn tight(nr: u64, c: u64, r: u64) -> u64 {
    if r != EFAULT {
        return line(nr, c, r, 1);
    }
    return line(nr, c, r, 3);
}

// A condition that must hold (1) as a check.
fn yes(nr: u64, c: u64, cond: u64, r: u64) -> u64 {
    if cond == 0 {
        return line(nr, c, r, 1);
    }
    return line(nr, c, r, 0);
}

fn skip(nr: u64, c: u64, r: u64) -> u64 {
    return line(nr, c, r, 2);
}

// Whether r says the kernel refused the call before reading any argument
// memory (no such syscall, a seccomp or sysctl refusal).
fn refused(r: u64) -> u64 {
    return r == ENOSYS || r == EPERM || r == EACCES;
}

fn setup_fail(code: u64) -> u64 {
    line(999, code, 0, 1);
    exit(2);
    return 0;
}

// n zeroed read-write bytes that end where a PROT_NONE page starts: the
// whole pages before it, with the buffer at their end.
fn gbuf(n: u64) -> u64 {
    let pages = (n + 4095) / 4096;
    let len = (pages + 1) * 4096;
    let p = syscall6(9, 0, len, 3, 34, NOFD, 0);
    if p >= ERR_LO {
        setup_fail(9001);
    }
    if syscall6(10, p + pages * 4096, 4096, 0, 0, 0, 0) != 0 {
        setup_fail(9002);
    }
    return p + pages * 4096 - n;
}

// n bytes of v at a.
fn fill(a: u64, n: u64, v: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        store8(a + i, v);
        i = i + 1;
    }
    return 0;
}

// Whether the n bytes at a all equal v.
fn all(a: u64, n: u64, v: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != v {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// A fresh memfd (raw: memfd_create reads a name to its NUL).
var lo_name: [u8; 8];
fn memfd() -> u64 {
    lo_name[0] = 't';
    lo_name[1] = 0;
    let fd = syscall6(319, bufaddr(lo_name), 1, 0, 0, 0, 0);
    if fd >= ERR_LO {
        setup_fail(9003);
    }
    return fd;
}

// The end of a program: exit 1 when a check was BAD.
fn finish() -> u64 {
    if lo_bad > 0 {
        exit(1);
    }
    if lo_count == 0 {
        exit(3);
    }
    exit(0);
    return 0;
}
