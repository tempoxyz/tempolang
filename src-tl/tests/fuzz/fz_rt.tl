// fz_rt: the fuzzing runtime of a tl0 harness (fuzz/README.md). It speaks
// the AFL++ forkserver protocol (version 1, what LibAFL's
// ForkserverExecutor and afl-fuzz 4.20+ talk) over fds 198/199 with raw
// syscalls, attaches the fuzzer's coverage map at FZ_MAP_ADDR, takes test
// cases from the fuzzer's shared memory (or a file / stdin when run by
// hand), and calls the harness's fz_one(p, n) on each.
//
// A harness defines
//     fn fz_one(p: u64, n: u64) -> u64
// p is n bytes of input in a fresh arena allocation (under TL_ASAN=1 a
// read past p + n lands in a poisoned redzone), and calls fz_fail(code) on
// a property violation (a codec that does not round-trip): that aborts the
// process with SIGABRT, which the fuzzer records as a crash. A tl0 trap
// (overflow, bounds, ud2) is a crash too (SIGILL).
//
// Coverage: TL_COV=1 tlc build0 (src-tl/tl0c/san.tl) emits an edge counter
// into the FZ_MAP bytes at FZ_MAP_ADDR at every function entry, then / else
// arm, loop body and loop exit of the code under test (none in fz_
// functions but fz_one).
//
// Run by hand:  ./harness crash-file      (or ./harness < crash-file)
// Env (set by the fuzzer): __AFL_SHM_ID (coverage map), __AFL_SHM_FUZZ_ID
// (test cases), __AFL_PERSISTENT (up to FZ_PLOOP cases in one child).

const FZ_MAP = 262144;
const FZ_MAX_IN = 1048576;
const FZ_PLOOP = 1000;
const FZ_FD_CTL = 198;
const FZ_FD_ST = 199;
const FZ_VERSION = 1095126017;
const FZ_OPT_MAPSIZE = 1;
const FZ_OPT_SHDMEM = 2;
const FZ_SHM_REMAP = 16384;
const FZ_SHM_RDONLY = 4096;
const FZ_SYS_SHMAT = 30;
const FZ_SYS_GETPID = 39;
const FZ_SYS_KILL = 62;
const FZ_SYS_FORK = 57;
const FZ_SYS_WAIT4 = 61;
const FZ_SYS_CLOSE = 3;
const FZ_SYS_OPEN = 2;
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
var fz_k_shm: [u8; 16] = "__AFL_SHM_ID=";
var fz_k_in: [u8; 24] = "__AFL_SHM_FUZZ_ID=";
var fz_k_pers: [u8; 24] = "__AFL_PERSISTENT=";
var fz_w: [u8; 32];
var fz_st: [u8; 8];
var fz_path: [u8; 4096];
var fz_in_shm: u64;
var fz_n: u64;
var fz_msg: [u8; 40] = "fz_fail: property violated, code ";

// The coverage map's address: TL_COV code adds into FZ_MAP bytes there
// (tl0c/san.tl TS_MAP_ADDR, which _start maps).
const FZ_MAP_ADDR = 251658240;
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_map_base() -> u64 {
    return FZ_MAP_ADDR;
}

// Abort the process (SIGABRT), saying which property: the fuzzer records a
// crash.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_fail(code: u64) -> ! {
    write(2, fz_msg, 0, 33);
    let v = code;
    let nd = 0;
    while nd < 20 fuel 20 {
        fz_w[19 - nd] = '0' + v % 10;
        v = v / 10;
        nd = nd + 1;
        if v == 0 {
            break;
        }
    }
    fz_w[20] = 10;
    write(2, fz_w, 20 - nd, nd + 1);
    let pid = syscall6(FZ_SYS_GETPID, 0, 0, 0, 0, 0, 0);
    syscall6(FZ_SYS_KILL, pid, FZ_SIGABRT, 0, 0, 0, 0);
    exit(134);
    return 0;
}

// Read /proc/self/environ into fz_env (NUL-separated entries).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_env_load() -> u64 {
    fz_env_n = 0;
    let fd = syscall6(FZ_SYS_OPEN, bufaddr(fz_envp), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let it = 0;
    while it < 64 && fz_env_n < 65536 fuel 64 {
        it = it + 1;
        let r = syscall6(0, fd, bufaddr(fz_env) + fz_env_n, 65536 - fz_env_n, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > 65536 - fz_env_n {
            break;
        }
        fz_env_n = fz_env_n + r;
    }
    syscall6(FZ_SYS_CLOSE, fd, 0, 0, 0, 0, 0);
    return fz_env_n;
}

// The decimal value of the variable whose "NAME=" prefix is the kl bytes
// at key; FZ_NONE when it is missing or not a number.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_env_num(key: u64, kl: u64) -> u64 {
    let n = fz_env_n;
    if n > 65536 || kl == 0 || kl > 32 {
        return FZ_NONE;
    }
    let i = 0;
    while i < n fuel 65536 {
        let m = 1;
        let j = 0;
        while j < kl fuel 32 {
            if i + j >= n || fz_env[i + j] != load8(key + j) {
                m = 0;
                break;
            }
            j = j + 1;
        }
        if m == 1 {
            let v = 0;
            let k = i + kl;
            let nd = 0;
            while k < n && nd < 19 && fz_env[k] >= '0' && fz_env[k] <= '9' fuel 20 {
                v = v * 10 + (fz_env[k] - '0');
                k = k + 1;
                nd = nd + 1;
            }
            if nd == 0 {
                return FZ_NONE;
            }
            return v;
        }
        while i < n && fz_env[i] != 0 fuel 65536 {
            i = i + 1;
        }
        i = i + 1;
    }
    return FZ_NONE;
}

// 4 bytes to fd, 1 when all were written.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_put32(fd: u64, v: u64) -> u64 {
    fz_w[0] = v & 255;
    fz_w[1] = (v >> 8) & 255;
    fz_w[2] = (v >> 16) & 255;
    fz_w[3] = (v >> 24) & 255;
    let r = syscall6(1, fd, bufaddr(fz_w), 4, 0, 0, 0);
    return r == 4;
}

// 4 bytes from fd (little-endian), FZ_NONE on a short read.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_get32(fd: u64) -> u64 {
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
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_forkserver(pers: u64) -> u64 {
    if fz_put32(FZ_FD_ST, FZ_VERSION) == 0 {
        return 0;
    }
    let back = fz_get32(FZ_FD_CTL);
    if back != (FZ_VERSION ^ 4294967295) {
        exit(1);
    }
    let opts = FZ_OPT_MAPSIZE;
    if fz_in_shm != 0 {
        opts = opts | FZ_OPT_SHDMEM;
    }
    fz_put32(FZ_FD_ST, opts);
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

// The test case: from the fuzzer's shared memory, else the file named by
// argv[1], else stdin; copied into a fresh arena allocation of n bytes (at
// least the redzone under TL_ASAN). Returns the address; its length in fz_n.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_input() -> u64 {
    if fz_in_shm != 0 {
        let n = load32(fz_in_shm);
        if n > FZ_MAX_IN {
            n = FZ_MAX_IN;
        }
        let p = arena_alloc(n);
        let i = 0;
        while i < n fuel FZ_MAX_IN {
            store8(p + i, load8(fz_in_shm + 4 + i));
            i = i + 1;
        }
        fz_n = n;
        return p;
    }
    let fd = 0;
    if argc() >= 2 {
        // by hand: the file named by argv[1]
        let l = argv(1, fz_path, 0, 4095);
        if l > 4095 {
            exit(2);
        }
        fz_path[l] = 0;
        fd = syscall6(FZ_SYS_OPEN, bufaddr(fz_path), 0, 0, 0, 0, 0);
        if slt(fd, 0) == 1 {
            exit(2);
        }
    }
    let tmp = arena_alloc(FZ_MAX_IN);
    let n = 0;
    let it = 0;
    while it < 1048576 && n < FZ_MAX_IN fuel 1048576 {
        it = it + 1;
        let r = syscall6(0, fd, tmp + n, FZ_MAX_IN - n, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > FZ_MAX_IN - n {
            break;
        }
        n = n + r;
    }
    let p = arena_alloc(n);
    let i = 0;
    while i < n fuel FZ_MAX_IN {
        store8(p + i, load8(tmp + i));
        i = i + 1;
    }
    fz_n = n;
    return p;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn main() -> u64 {
    return fz_main();
}

// The runtime's entry (no counters: fz_ functions are not instrumented).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_main() -> u64 {
    // the forkserver dies with the fuzzer
    syscall6(FZ_SYS_PRCTL, FZ_PR_SET_PDEATHSIG, FZ_SIGKILL, 0, 0, 0, 0);
    fz_env_load();
    let shm = fz_env_num(bufaddr(fz_k_shm), 13);
    if shm != FZ_NONE {
        let a = syscall6(FZ_SYS_SHMAT, shm, fz_map_base(), FZ_SHM_REMAP, 0, 0, 0);
        if a != fz_map_base() {
            exit(1);
        }
    }
    let ins = fz_env_num(bufaddr(fz_k_in), 18);
    if ins != FZ_NONE {
        let b = syscall6(FZ_SYS_SHMAT, ins, 0, FZ_SHM_RDONLY, 0, 0, 0);
        if slt(b, 0) == 1 {
            exit(1);
        }
        fz_in_shm = b;
    }
    let pers = fz_env_num(bufaddr(fz_k_pers), 17) != FZ_NONE;
    let child = fz_forkserver(pers);
    if child == 1 && pers {
        let k = 0;
        while k < FZ_PLOOP fuel FZ_PLOOP {
            let p = fz_input();
            fz_one(p, fz_n);
            k = k + 1;
            if k < FZ_PLOOP {
                let pid = syscall6(FZ_SYS_GETPID, 0, 0, 0, 0, 0, 0);
                syscall6(FZ_SYS_KILL, pid, FZ_SIGSTOP, 0, 0, 0, 0);
            }
        }
        return 0;
    }
    let p = fz_input();
    fz_one(p, fz_n);
    return 0;
}
