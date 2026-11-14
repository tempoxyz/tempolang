// Harness for the Rust-free, Python-free crypto checks (src-tl/tests/
// crypto_*.tl, run by scripts/test.sh from the repository root with no
// arguments): each check forks, the child runs a crypto driver's main (the
// copies in drivers/*_lib.tl, main renamed) with a frozen vector file
// (tests/crypto/<suite>/frozen/) on fd 0 and a memfd on fd 1; the parent
// waits, reads the memfd back and compares it line by line (optionally one
// whitespace-separated field of each line) with the expected file. Uses
// syscall6/bufaddr (open, read, close, lseek, dup2, fork, wait4, memfd_create,
// getdents64). Not constant time: test code only, no secrets. Names ci_.

const CI_CAP = 4194304;

var ci_st: [u8; 16];
var ci_mname: [u8; 8] = "ci";
var ci_buf: u64;
var ci_n: u64;
var ci_got: u64;
var ci_ngot: u64;
var ci_mfd: u64;
var ci_infd: u64;
var ci_code: u64;
var ci_fs: u64;
var ci_fe: u64;
var ci_pass: u64;
var ci_total: u64;
var ci_fail: u64;
var ci_first: u64;

fn ci_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 4096 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn ci_err(msg: u64, path: u64) -> u64 {
    ci_puts(msg);
    put(' ');
    ci_puts(path);
    put('\n');
    flush();
    exit(1);
    return 0;
}

var ci_m_open: [u8; 24] = "FAIL cannot open";
var ci_m_sys: [u8; 24] = "FAIL syscall";

fn ci_neg(v: u64) -> u64 {
    return v >= 0x8000000000000000;
}

fn ci_open_raw(path: u64) -> u64 {
    let fd = syscall6(2, path, 0, 0, 0, 0, 0);
    if ci_neg(fd) {
        ci_err(bufaddr(ci_m_open), path);
    }
    return fd;
}

var ci_gz1: [u8; 16] = "/usr/bin/gzip";
var ci_gz2: [u8; 16] = "/bin/gzip";
var ci_gzn: [u8; 8] = "gzip";
var ci_gza: [u8; 8] = "-dc";
var ci_m_gz: [u8; 24] = "FAIL gzip -dc";

// A path ending in ".gz" (the bigger frozen vector files) opens as a
// rewound memfd holding its decompressed bytes: a forked child runs the
// system's gzip -dc with the file on stdin and the memfd on stdout.
fn ci_open(path: u64) -> u64 {
    let n = 0;
    while load8(path + n) != 0 fuel 4096 {
        n = n + 1;
    }
    let gz = n > 3 && load8(path + n - 3) == '.' && load8(path + n - 2) == 'g' && load8(path + n - 1) == 'z';
    let fd = ci_open_raw(path);
    if gz == 0 {
        return fd;
    }
    let mfd = syscall6(319, bufaddr(ci_mname), 0, 0, 0, 0, 0);
    if ci_neg(mfd) {
        ci_err(bufaddr(ci_m_sys), path);
    }
    flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if ci_neg(pid) {
        ci_err(bufaddr(ci_m_sys), path);
    }
    if pid == 0 {
        syscall6(33, fd, 0, 0, 0, 0, 0);
        syscall6(33, mfd, 1, 0, 0, 0, 0);
        let av = arena_alloc(32);
        store64(av, bufaddr(ci_gzn));
        store64(av + 8, bufaddr(ci_gza));
        store64(av + 16, 0);
        syscall6(59, bufaddr(ci_gz1), av, av + 16, 0, 0, 0);
        syscall6(59, bufaddr(ci_gz2), av, av + 16, 0, 0, 0);
        exit(127);
    }
    let r = syscall6(61, pid, bufaddr(ci_st), 0, 0, 0, 0);
    if r != pid || ci_st[0] != 0 || ci_st[1] != 0 {
        ci_err(bufaddr(ci_m_gz), path);
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    syscall6(8, mfd, 0, 0, 0, 0, 0);
    return mfd;
}

// The rest of fd into a fresh arena buffer: ci_buf, ci_n bytes.
fn ci_slurp(fd: u64) -> u64 {
    ci_buf = arena_alloc(CI_CAP);
    ci_n = 0;
    while 1 fuel CI_CAP {
        let r = syscall6(0, fd, ci_buf + ci_n, CI_CAP - ci_n, 0, 0, 0);
        if ci_neg(r) {
            ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
        }
        if r == 0 {
            break;
        }
        ci_n = ci_n + r;
        if ci_n == CI_CAP {
            ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
        }
    }
    return ci_buf;
}

fn ci_file(path: u64) -> u64 {
    let fd = ci_open(path);
    ci_slurp(fd);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return ci_buf;
}

// A memfd holding the n bytes at a, rewound: an input made in memory.
fn ci_memin(a: u64, n: u64) -> u64 {
    let fd = syscall6(319, bufaddr(ci_mname), 0, 0, 0, 0, 0);
    let p = 0;
    while p < n fuel CI_CAP {
        let w = syscall6(1, fd, a + p, n - p, 0, 0, 0);
        if ci_neg(w) || w == 0 {
            ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
        }
        p = p + w;
    }
    syscall6(8, fd, 0, 0, 0, 0, 0);
    return fd;
}

// Fork with infd on the child's stdin and a fresh memfd on its stdout;
// returns 0 in the child (which then runs the driver and exits with its
// result) and the pid in the parent.
fn ci_spawn(infd: u64) -> u64 {
    flush();
    ci_infd = infd;
    ci_mfd = syscall6(319, bufaddr(ci_mname), 0, 0, 0, 0, 0);
    if ci_neg(ci_mfd) {
        ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if ci_neg(pid) {
        ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
    }
    if pid == 0 {
        syscall6(33, infd, 0, 0, 0, 0, 0);
        syscall6(33, ci_mfd, 1, 0, 0, 0, 0);
        return 0;
    }
    return pid;
}

// Wait for the child: ci_code (exit status, or 128 + signal) and its
// stdout in ci_got, ci_ngot bytes.
fn ci_join(pid: u64) -> u64 {
    let r = syscall6(61, pid, bufaddr(ci_st), 0, 0, 0, 0);
    if r != pid {
        ci_err(bufaddr(ci_m_sys), bufaddr(ci_m_sys));
    }
    let s = ci_st[0] + 256 * ci_st[1];
    if (s & 127) == 0 {
        ci_code = (s >> 8) & 255;
    } else {
        ci_code = 128 + (s & 127);
    }
    syscall6(8, ci_mfd, 0, 0, 0, 0, 0);
    ci_slurp(ci_mfd);
    ci_got = ci_buf;
    ci_ngot = ci_n;
    syscall6(3, ci_mfd, 0, 0, 0, 0, 0);
    syscall6(3, ci_infd, 0, 0, 0, 0, 0);
    return ci_code;
}

fn ci_ws(c: u64) -> u64 {
    return c == ' ' || c == 9 || c == 13;
}

// Field k (1-based, runs of blanks separate, as awk) of the line a..e, or
// the whole line for k = 0: ci_fs..ci_fe (empty past the last field).
fn ci_field(a: u64, e: u64, k: u64) -> u64 {
    if k == 0 {
        ci_fs = a;
        ci_fe = e;
        return 0;
    }
    let p = a;
    let f = 0;
    while p < e fuel CI_CAP {
        while p < e && ci_ws(load8(p)) fuel CI_CAP {
            p = p + 1;
        }
        if p == e {
            break;
        }
        let s = p;
        while p < e && ci_ws(load8(p)) == 0 fuel CI_CAP {
            p = p + 1;
        }
        f = f + 1;
        if f == k {
            ci_fs = s;
            ci_fe = p;
            return 0;
        }
    }
    ci_fs = e;
    ci_fe = e;
    return 0;
}

fn ci_eol(p: u64, e: u64) -> u64 {
    while p < e && load8(p) != '\n' fuel CI_CAP {
        p = p + 1;
    }
    return p;
}

// Compare field gk of each line of the child's output with field ek of the
// same line of the n bytes at ex; returns the number of expected lines that
// match, and ci_first the 1-based first differing line (0 if none). Extra
// output lines count as a mismatch of line count + 1.
var ci_nlines: u64;

fn ci_cmp(gk: u64, ex: u64, n: u64, ek: u64) -> u64 {
    let gp = ci_got;
    let ge = ci_got + ci_ngot;
    let ep = ex;
    let ee = ex + n;
    let ok = 0;
    let line = 0;
    ci_first = 0;
    while ep < ee fuel CI_CAP {
        line = line + 1;
        let el = ci_eol(ep, ee);
        let gl = ci_eol(gp, ge);
        ci_field(ep, el, ek);
        let es = ci_fs;
        let en = ci_fe - ci_fs;
        let same = 0;
        if gp < ge {
            ci_field(gp, gl, gk);
            if ci_fe - ci_fs == en {
                same = 1;
                let i = 0;
                while i < en fuel CI_CAP {
                    if load8(ci_fs + i) != load8(es + i) {
                        same = 0;
                        break;
                    }
                    i = i + 1;
                }
            }
        }
        if same == 1 {
            ok = ok + 1;
        } else if ci_first == 0 {
            ci_first = line;
        }
        ep = el + 1;
        gp = gl + 1;
        if gp > ge {
            gp = ge;
        }
    }
    ci_nlines = line;
    if gp < ge && ci_first == 0 {
        ci_first = line + 1;
    }
    return ok;
}

var ci_m_pass: [u8; 8] = "PASS ";
var ci_m_fail: [u8; 8] = "FAIL ";
var ci_m_vec: [u8; 16] = " vectors";
var ci_m_exit: [u8; 16] = ", exit ";
var ci_m_line: [u8; 32] = ", first bad line ";

// One result line "PASS|FAIL label: ok/total vectors[, exit N][, first bad
// line L]"; adds to the totals.
fn ci_report(label: u64, ok: u64, total: u64) -> u64 {
    let good = ok == total && ci_code == 0 && ci_first == 0;
    if good {
        ci_puts(bufaddr(ci_m_pass));
    } else {
        ci_puts(bufaddr(ci_m_fail));
        ci_fail = ci_fail + 1;
    }
    ci_puts(label);
    put(':');
    put(' ');
    put_num(ok);
    put('/');
    put_num(total);
    ci_puts(bufaddr(ci_m_vec));
    if ci_code != 0 {
        ci_puts(bufaddr(ci_m_exit));
        put_num(ci_code);
    }
    if ci_first != 0 {
        ci_puts(bufaddr(ci_m_line));
        put_num(ci_first);
    }
    put('\n');
    flush();
    ci_pass = ci_pass + ok;
    ci_total = ci_total + total;
    return good;
}

// The child's output against the expected file, fields gk and ek.
fn ci_expect(label: u64, path: u64, gk: u64, ek: u64) -> u64 {
    let ex = ci_file(path);
    let ok = ci_cmp(gk, ex, ci_n, ek);
    return ci_report(label, ok, ci_nlines);
}

// Self-checking drivers (p256, webauthn, bls): pass is exit 0; ok/total
// are the driver's own counts; prints the driver's last line too.
fn ci_self(label: u64, ok: u64, total: u64) -> u64 {
    ci_first = 0;
    let r = ci_report(label, ok, total);
    let e = ci_ngot;
    if e > 0 && load8(ci_got + e - 1) == '\n' {
        e = e - 1;
    }
    let s = e;
    while s > 0 && load8(ci_got + s - 1) != '\n' fuel CI_CAP {
        s = s - 1;
    }
    put(' ');
    put(' ');
    let i = s;
    while i < e fuel CI_CAP {
        put(load8(ci_got + i));
        i = i + 1;
    }
    put('\n');
    flush();
    return r;
}

// The decimal number that starts field k of the child's last line.
fn ci_lastnum(k: u64) -> u64 {
    let e = ci_ngot;
    if e > 0 && load8(ci_got + e - 1) == '\n' {
        e = e - 1;
    }
    let s = e;
    while s > 0 && load8(ci_got + s - 1) != '\n' fuel CI_CAP {
        s = s - 1;
    }
    ci_field(ci_got + s, ci_got + e, k);
    let v = 0;
    let p = ci_fs;
    while p < ci_fe && load8(p) >= '0' && load8(p) <= '9' fuel 20 {
        v = v * 10 + load8(p) - '0';
        p = p + 1;
    }
    return v;
}

var ci_m_sum: [u8; 16] = "crypto ";
var ci_m_of: [u8; 32] = " vectors pass, failed checks: ";

fn ci_done(label: u64) -> u64 {
    ci_puts(bufaddr(ci_m_sum));
    ci_puts(label);
    put(':');
    put(' ');
    put_num(ci_pass);
    put('/');
    put_num(ci_total);
    ci_puts(bufaddr(ci_m_of));
    put_num(ci_fail);
    put('\n');
    flush();
    return ci_fail != 0;
}
@legacy;
