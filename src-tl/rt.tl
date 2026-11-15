// tl0 runtime shared by every src-tl program: the source buffer read from
// stdin, a buffered stdout, and decimal output. stage0 concatenates the
// files it is given (tlc build0 rt.tl lex.tl ... -o out), so this file is
// the first of each build.

const MAX_SRC = 16777216;
const OUT_CAP = 65536;
const STEPS = 4194304;

var src: [u8; MAX_SRC];
var len: u64;
var out: [u8; OUT_CAP];
@capacity(OUT_CAP, drop) var n_out: u64;

// Whether a raw read or write result r on fd should be retried: EINTR
// (-4), or EAGAIN (-11) from a descriptor some other process made
// non-blocking (a shared pipe or terminal), after poll waits until fd is
// ready (events 1 for reading, 4 for writing).
var rt_pfd: [u8; 8];
fn rt_retry(r: u64, fd: u64, events: u64) -> u64 {
    if r == wsub(0, 4) {
        return 1;
    }
    if r == wsub(0, 11) {
        store64(bufaddr(rt_pfd), fd | (events << 32));
        syscall6(7, bufaddr(rt_pfd), 1, 4294967295, 0, 0, 0);
        return 1;
    }
    return 0;
}

// Write out[0..n_out] to stdout, looping on short writes, EINTR and EAGAIN;
// exits 2 on any other error.
fn flush() -> u64 {
    let k = 0;
    while k < n_out fuel 1073741824 {
        let r = write(1, out, k, n_out - k);
        if slt(r, 0) == 1 || r == 0 {
            if rt_retry(r, 1, 4) == 0 {
                exit(2);
            }
        } else {
            k = k + r;
        }
    }
    n_out = 0;
    return 0;
}

fn put(c: u64) -> u64 {
    if n_out == OUT_CAP {
        flush();
    }
    if n_out < OUT_CAP {
        out[n_out] = c;
        n_out = n_out + 1;
    }
    return 0;
}

// v in decimal; a loop rather than recursion, so callers keep a finite
// cost bound (tl0c/safety.tl).
fn put_num(v: u64) -> u64 {
    let p = 1;
    while v / p >= 10 fuel 19 {
        p = p * 10;
    }
    while p > 0 fuel 20 {
        put('0' + v / p % 10);
        p = p / 10;
    }
    return 0;
}

// The source bytes s..e.
fn put_src(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel MAX_SRC {
        put(src[i]);
        i = i + 1;
    }
    return 0;
}

// The byte at i, or 0 past the end.
fn at(i: u64) -> u64 {
    if i < len {
        return src[i];
    }
    return 0;
}

// Exit with code 2 (stdin cannot be read) or 3 (stdin fills src, MAX_SRC
// bytes), saying which on stderr.
var rt_msg: [u8; 64] = "error: cannot read stdin\n\0error: input exceeds MAX_SRC bytes\n";
fn rt_die(code: u64) -> u64 {
    if code == 2 {
        write(2, rt_msg, 0, 25);
    } else {
        write(2, rt_msg, 26, 35);
    }
    exit(code);
    return 0;
}

// Read stdin into src until end of file, looping on short reads, EINTR
// and EAGAIN; exits 2 on any other read error and 3 when it fills src.
fn read_all() -> u64 {
    while 1 fuel 1073741824 {
        let r = read(0, src, len, MAX_SRC - len);
        if r == 0 {
            break;
        }
        if r > MAX_SRC {
            if rt_retry(r, 0, 1) == 0 {
                rt_die(2);
            }
        } else {
            len = len + r;
            if len == MAX_SRC {
                rt_die(3);
            }
        }
    }
    return 0;
}

// Runtime hooks for shared library code (tl-exec, crypto): an abort with an
// exit code, a fresh zeroed mapping and a call into generated code. The SPF
// core builds with src-tl/spf/rt_core.tl instead, where rt_fatal traps,
// rt_mmap bumps the arena and rt_call2 traps (no syscalls, no generated code).
@trusted("exits the process with code: it never returns") fn rt_fatal(code: u64) -> u64 {
    exit(code);
    return 0;
}

fn rt_mmap(n: u64) -> u64 {
    return mmap(n);
}

fn rt_call2(f: u64, a: u64, b: u64) -> u64 {
    return call2(f, a, b);
}
@legacy;
