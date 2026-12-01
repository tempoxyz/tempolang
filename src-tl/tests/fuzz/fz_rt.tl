// fz_rt: the fuzzing runtime of a tl0 harness (fuzz/README.md). It speaks
// the AFL++ forkserver protocol (version 1, what LibAFL's
// ForkserverExecutor and afl-fuzz 4.20+ talk) over fds 198/199, takes test
// cases from stdin (the fuzzer's input file) or a file named by argv[1], and
// calls the harness's fz_one(p, n) on each. Every function here is checked
// code: buffers are global arrays and arena spans, syscalls are the typed
// ones (tl0c/intrinsics.tl's contracts), loops are bounded.
//
// A harness defines
//     @span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64
// p is n bytes of input in a fresh arena allocation (under TL_ASAN=1 a
// read past p + n lands in a poisoned redzone), and calls fz_fail(code) on
// a property violation (a codec that does not round-trip): that aborts the
// process with SIGABRT, which the fuzzer records as a crash. A tl0 trap
// (overflow, bounds, ud2) is a crash too (SIGILL).
//
// Coverage: TL_COV=1 tlc build0 (src-tl/tl0c/san.tl) emits an edge counter
// into the FZ_MAP bytes of the coverage map at every function entry, then /
// else arm, loop body and loop exit of the code under test (none in fz_
// functions but fz_one), and its _start attaches the fuzzer's map
// (__AFL_SHM_ID) over the counters before main runs: this file never
// touches the map.
//
// Run by hand:  ./harness crash-file      (or ./harness < crash-file)
// Env (set by the fuzzer): __AFL_SHM_ID (coverage map, read by _start),
// __AFL_PERSISTENT (up to FZ_PLOOP cases in one child). Test cases come
// through the fuzzer's input file on stdin: fz_rt does not offer shared-
// memory test cases, so the fuzzer writes each case to that file.

const FZ_MAP = 262144;
const FZ_MAX_IN = 1048576;
const FZ_PLOOP = 1000;
const FZ_FD_CTL = 198;
const FZ_FD_ST = 199;
const FZ_VERSION = 1095126017;
const FZ_OPT_MAPSIZE = 1;
const FZ_SYS_GETPID = 39;
const FZ_SYS_KILL = 62;
const FZ_SYS_FORK = 57;
const FZ_SYS_WAIT4 = 61;
const FZ_SYS_CLOSE = 3;
const FZ_SYS_OPEN = 2;
const FZ_SYS_LSEEK = 8;
const FZ_SIGABRT = 6;
const FZ_SIGSTOP = 19;
const FZ_SIGCONT = 18;
const FZ_WUNTRACED = 2;
const FZ_SIGKILL = 9;
const FZ_SYS_PRCTL = 157;
const FZ_PR_SET_PDEATHSIG = 1;
const FZ_NONE = 18446744073709551615;

var fz_envp: [u8; 24] = "/proc/self/environ\0";
var fz_env: [u8; 65536];
var fz_env_n: u64;
var fz_k_pers: [u8; 24] = "__AFL_PERSISTENT=";
var fz_w: [u8; 32];
var fz_st: [u8; 8];
var fz_path: [u8; 4096];
var fz_in: [u8; 1048576];
var fz_cmdp: [u8; 24] = "/proc/self/cmdline\0";
var fz_cmd: [u8; 8192];
var fz_msg: [u8; 40] = "fz_fail: property violated, code ";

// Abort the process (SIGABRT), saying which property: the fuzzer records a
// crash.
fn fz_fail(code: u64) -> ! {
    write(2, fz_msg, 0, 33);
    // the decimal digits, most significant first, no leading zeros, into
    // fz_w[0..20], a newline after them
    let v = code;
    let pw = 10000000000000000000;
    let nd = 0;
    let k = 0;
    while k < 20 fuel 20 {
        if pw == 0 {
            break;
        }
        let q = v / pw;
        let d = q % 10;
        if (d != 0 || nd != 0 || k == 19) && nd < 20 {
            fz_w[nd] = '0' + d;
            nd = nd + 1;
        }
        pw = pw / 10;
        k = k + 1;
    }
    fz_w[nd] = 10;
    write(2, fz_w, 0, nd + 1);
    let pid = syscall6(FZ_SYS_GETPID, 0, 0, 0, 0, 0, 0);
    syscall6(FZ_SYS_KILL, pid, FZ_SIGABRT, 0, 0, 0, 0);
    exit(134);
    return 0;
}

// Read /proc/self/environ into fz_env (NUL-separated entries).
fn fz_env_load() -> u64 {
    fz_env_n = 0;
    let i = 0;
    while i < 19 fuel 19 {
        fz_path[i] = fz_envp[i];
        i = i + 1;
    }
    let fd = syscall6(FZ_SYS_OPEN, bufaddr(fz_path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let e = bufaddr(fz_env);
    let got = 0;
    let it = 0;
    while it < 64 && got < 65536 fuel 64 {
        it = it + 1;
        let r = syscall6(0, fd, e + got, 65536 - got, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > 65536 - got {
            break;
        }
        got = got + r;
    }
    syscall6(FZ_SYS_CLOSE, fd, 0, 0, 0, 0, 0);
    fz_env_n = got;
    return got;
}

// The decimal value of the variable whose "NAME=" prefix is the kl bytes
// at key; FZ_NONE when it is missing or not a number.
@span(key, kl) fn fz_env_num(key: u64, kl: u64) -> u64 {
    let n = fz_env_n;
    if n > 65536 || kl == 0 || kl > 32 {
        return FZ_NONE;
    }
    // i: the start of the entry being read
    let i = 0;
    let it = 0;
    while it < 65536 && i < n fuel 65536 {
        it = it + 1;
        let m = 1;
        let j = 0;
        while j < kl fuel 32 {
            let x = i + j;
            if x >= n || x >= 65536 {
                m = 0;
                break;
            }
            if fz_env[x] != load8(key + j) {
                m = 0;
                break;
            }
            j = j + 1;
        }
        if m == 1 {
            let v = 0;
            let k = i + kl;
            let nd = 0;
            while nd < 19 && k < n fuel 19 {
                let c = fz_env[k];
                if c < '0' || c > '9' {
                    break;
                }
                v = wadd(wmul(v, 10), c - '0');
                k = k + 1;
                nd = nd + 1;
            }
            if nd == 0 {
                return FZ_NONE;
            }
            return v;
        }
        // past this entry's NUL
        let s = 0;
        while s < 65536 && i < n && fz_env[i] != 0 fuel 65536 {
            s = s + 1;
            i = i + 1;
        }
        i = i + 1;
    }
    return FZ_NONE;
}

// 4 bytes to fd, 1 when all were written.
fn fz_put32(fd: u64, v: u64) -> u64 {
    fz_w[0] = v & 255;
    fz_w[1] = (v >> 8) & 255;
    fz_w[2] = (v >> 16) & 255;
    fz_w[3] = (v >> 24) & 255;
    let r = syscall6(1, fd, bufaddr(fz_w), 4, 0, 0, 0);
    return r == 4;
}

// 4 bytes from fd (little-endian), FZ_NONE on a short read.
fn fz_get32(fd: u64) -> u64 {
    let r = syscall6(0, fd, bufaddr(fz_w), 4, 0, 0, 0);
    if r != 4 {
        return FZ_NONE;
    }
    return fz_w[0] | (fz_w[1] << 8) | (fz_w[2] << 16) | (fz_w[3] << 24);
}

// The forkserver: handshake, then a child per request (or SIGCONT to a
// stopped persistent child). Returns 1 in each child, which then runs test
// cases; 0 when no fuzzer is on fd 199 (run by hand). The server itself
// never returns.
fn fz_forkserver(pers: u64) -> u64 {
    if fz_put32(FZ_FD_ST, FZ_VERSION) == 0 {
        return 0;
    }
    let back = fz_get32(FZ_FD_CTL);
    if back != (FZ_VERSION ^ 4294967295) {
        exit(1);
    }
    // the map's size only: no shared-memory test cases (stdin)
    fz_put32(FZ_FD_ST, FZ_OPT_MAPSIZE);
    fz_put32(FZ_FD_ST, FZ_MAP);
    fz_put32(FZ_FD_ST, FZ_VERSION);
    let child = 0;
    let stopped = 0;
    let it = 0;
    while it < 18446744073709551614 fuel 18446744073709551615 {
        it = it + 1;
        let killed = fz_get32(FZ_FD_CTL);
        if killed == FZ_NONE {
            // the fuzzer is gone: take a stopped persistent child with us
            if stopped == 1 {
                syscall6(FZ_SYS_KILL, child, FZ_SIGKILL, 0, 0, 0, 0);
                syscall6(FZ_SYS_WAIT4, child, bufaddr(fz_st), 0, 0, 0, 0);
            }
            exit(0);
        }
        if stopped == 1 && killed != 0 {
            // the fuzzer timed the stopped child out: make sure it is dead
            // (a SIGTERM may have raced its SIGSTOP), then reap it
            syscall6(FZ_SYS_KILL, child, FZ_SIGKILL, 0, 0, 0, 0);
            syscall6(FZ_SYS_WAIT4, child, bufaddr(fz_st), 0, 0, 0, 0);
            stopped = 0;
        }
        if stopped == 1 {
            syscall6(FZ_SYS_KILL, child, FZ_SIGCONT, 0, 0, 0, 0);
            stopped = 0;
        } else {
            child = syscall6(FZ_SYS_FORK, 0, 0, 0, 0, 0, 0);
            if slt(child, 0) == 1 {
                exit(1);
            }
            if child == 0 {
                // dies with the forkserver
                syscall6(FZ_SYS_PRCTL, FZ_PR_SET_PDEATHSIG, FZ_SIGKILL, 0, 0, 0, 0);
                syscall6(FZ_SYS_CLOSE, FZ_FD_CTL, 0, 0, 0, 0, 0);
                syscall6(FZ_SYS_CLOSE, FZ_FD_ST, 0, 0, 0, 0, 0);
                return 1;
            }
        }
        fz_put32(FZ_FD_ST, child);
        let wf = 0;
        if pers {
            wf = FZ_WUNTRACED;
        }
        let w = syscall6(FZ_SYS_WAIT4, child, bufaddr(fz_st), wf, 0, 0, 0);
        if slt(w, 0) == 1 {
            exit(1);
        }
        let status = fz_st[0] | (fz_st[1] << 8) | (fz_st[2] << 16) | (fz_st[3] << 24);
        if (status & 255) == 127 {
            stopped = 1;
        }
        fz_put32(FZ_FD_ST, status);
    }
    exit(0);
    return 0;
}

// argv[1], NUL-terminated, into fz_path, read from /proc/self/cmdline
// (NUL-separated arguments); 0 when it is missing or 4096 bytes or longer.
fn fz_arg1() -> u64 {
    let i = 0;
    while i < 19 fuel 19 {
        fz_path[i] = fz_cmdp[i];
        i = i + 1;
    }
    let fd = syscall6(FZ_SYS_OPEN, bufaddr(fz_path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let c = bufaddr(fz_cmd);
    let got = 0;
    let it = 0;
    while it < 64 && got < 8192 fuel 64 {
        it = it + 1;
        let r = syscall6(0, fd, c + got, 8192 - got, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > 8192 - got {
            break;
        }
        got = got + r;
    }
    syscall6(FZ_SYS_CLOSE, fd, 0, 0, 0, 0, 0);
    if got > 8192 {
        return 0;
    }
    // past argv[0]'s NUL
    let k = 0;
    while k < got && k < 8192 && fz_cmd[k] != 0 fuel 8192 {
        k = k + 1;
    }
    k = k + 1;
    let l = 0;
    while l < 4095 && k < got && k < 8192 fuel 4095 {
        let ch = fz_cmd[k];
        if ch == 0 {
            fz_path[l] = 0;
            return 1;
        }
        fz_path[l] = ch;
        l = l + 1;
        k = k + 1;
    }
    return 0;
}

// The test case into fz_in: the file named by argv[1], else stdin (under
// the fuzzer its input file, rewritten for each case: read from its start,
// as persistent children share the descriptor's offset). Returns its length.
fn fz_read() -> u64 {
    let fd = 0;
    if argc() >= 2 {
        // by hand: the file named by argv[1]
        if fz_arg1() == 0 {
            exit(2);
        }
        fd = syscall6(FZ_SYS_OPEN, bufaddr(fz_path), 0, 0, 0, 0, 0);
        if slt(fd, 0) == 1 {
            exit(2);
        }
    } else {
        // a pipe has no offset: the error is ignored
        syscall6(FZ_SYS_LSEEK, 0, 0, 0, 0, 0, 0);
    }
    let b = bufaddr(fz_in);
    let n = 0;
    let it = 0;
    while it < FZ_MAX_IN && n < FZ_MAX_IN fuel FZ_MAX_IN {
        it = it + 1;
        let r = syscall6(0, fd, b + n, FZ_MAX_IN - n, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > FZ_MAX_IN - n {
            break;
        }
        n = n + r;
    }
    if fd != 0 {
        syscall6(FZ_SYS_CLOSE, fd, 0, 0, 0, 0, 0);
    }
    return n;
}

// fz_in's first n bytes to the n bytes at p.
@span(p, n) @pre(n <= 1048576) fn fz_copy(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel FZ_MAX_IN {
        store8(p + i, fz_in[i]);
        i = i + 1;
    }
    return 0;
}

// One test case: read, copied into a fresh arena allocation of n bytes (at
// least the redzone under TL_ASAN), handed to the harness.
fn fz_case() -> u64 {
    let n = fz_read();
    if n > FZ_MAX_IN {
        return 0;
    }
    let p = arena_alloc(n);
    fz_copy(p, n);
    fz_one(p, n);
    return 0;
}

fn main() -> u64 {
    return fz_main();
}

// The runtime's entry (no counters: fz_ functions are not instrumented).
fn fz_main() -> u64 {
    // the forkserver dies with the fuzzer
    syscall6(FZ_SYS_PRCTL, FZ_PR_SET_PDEATHSIG, FZ_SIGKILL, 0, 0, 0, 0);
    fz_env_load();
    let pers = fz_env_num(bufaddr(fz_k_pers), 17) != FZ_NONE;
    let child = fz_forkserver(pers);
    if child == 1 && pers {
        let k = 0;
        while k < FZ_PLOOP fuel FZ_PLOOP {
            fz_case();
            k = k + 1;
            if k < FZ_PLOOP {
                let pid = syscall6(FZ_SYS_GETPID, 0, 0, 0, 0, 0, 0);
                syscall6(FZ_SYS_KILL, pid, FZ_SIGSTOP, 0, 0, 0, 0);
            }
        }
        return 0;
    }
    fz_case();
    return 0;
}
