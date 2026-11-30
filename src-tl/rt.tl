// tl0 runtime shared by every src-tl program: the source buffer read from
// stdin, a buffered stdout, and decimal output. stage0 concatenates the
// files it is given (tlc build0 rt.tl lex.tl ... -o out), so this file is
// the first of each build.

const MAX_SRC = 16777216;
const OUT_CAP = 65536;
const STEPS = 4194304;
// The call-depth trap: tl0c's code traps past this many nested calls (the
// depth word at x86.tl's ASM_DEPTH_ADDR), which also bounds every @rec
// depth budget.
const ASM_MAX_DEPTH = 10000;

var src: [u8; MAX_SRC];
@range(MAX_SRC) var len: u64;
var out: [u8; OUT_CAP];
@capacity(OUT_CAP, drop) var n_out: u64;

// Whether a raw read or write result r on fd should be retried: EINTR
// (-4), or EAGAIN (-11) from a descriptor some other process made
// non-blocking (a shared pipe or terminal), after poll waits until fd is
// ready (events 1 for reading, 4 for writing).
var rt_pfd: [u8; 8];
@total fn rt_retry(r: u64, fd: u64, events: u64) -> u64 {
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
@total fn flush() -> u64 {
    let k = 0;
    let n = n_out;
    if n > OUT_CAP {
        exit(2);
    }
    let it = 0;
    while k < n && it < 1073741824 fuel 1073741824 {
        it = it + 1;
        let r = write(1, out, k, n - k);
        if slt(r, 0) == 1 || r == 0 {
            if rt_retry(r, 1, 4) == 0 {
                exit(2);
            }
        } else {
            if r > n - k {
                exit(2);
            }
            k = k + r;
        }
    }
    if k < n {
        exit(2);
    }
    n_out = 0;
    return 0;
}

@total fn put(c: u64) -> u64 {
    let i = n_out;
    if i >= OUT_CAP {
        flush();
        out[0] = c & 255;
        n_out = 1;
        return 0;
    }
    out[i] = c & 255;
    n_out = i + 1;
    return 0;
}

// v in decimal; a loop rather than recursion, so callers keep a finite
// cost bound (tl0c/safety.tl).
var rt_nd: [u8; 20];
@total fn put_num(v: u64) -> u64 {
    let n = 0;
    let x = v;
    while n < 20 fuel 20 {
        rt_nd[19 - n] = '0' + x % 10;
        n = n + 1;
        x = x / 10;
        if x == 0 {
            break;
        }
    }
    if n > 20 {
        return 0;
    }
    let i = 20 - n;
    while i < 20 fuel 20 {
        put(rt_nd[i]);
        i = i + 1;
    }
    return 0;
}

// The source bytes s..e.
@total fn put_src(s: u64, e: u64) -> u64 {
    if e > MAX_SRC {
        rt_fatal(1);
    }
    let i = s;
    while i < e fuel MAX_SRC {
        put(src[i]);
        i = i + 1;
    }
    return 0;
}

// The byte at i, or 0 past the end.
@total fn at(i: u64) -> u64 {
    if i < len {
        if i >= MAX_SRC {
            rt_fatal(1);
        }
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
    let it = 0;
    while it < 1073741824 fuel 1073741824 {
        it = it + 1;
        let l = len;
        if l >= MAX_SRC {
            rt_die(3);
        }
        let r = read(0, src, l, MAX_SRC - l);
        if r == 0 {
            break;
        }
        if r > MAX_SRC {
            if rt_retry(r, 0, 1) == 0 {
                rt_die(2);
            }
        } else {
            if r > MAX_SRC - l {
                rt_die(3);
            }
            l = l + r;
            if l >= MAX_SRC {
                rt_die(3);
            }
            len = l;
        }
    }
    if it >= 1073741824 {
        rt_die(3);
    }
    return 0;
}

// Runtime hooks for shared library code (tl-exec, crypto): an abort with an
// exit code, a fresh zeroed mapping and a call into generated code. The SPF
// core builds with src-tl/spf/rt_core.tl instead, where rt_fatal traps,
// rt_mmap bumps the arena and rt_call2 traps (no syscalls, no generated code).
@total fn rt_fatal(code: u64) -> u64 {
    exit(code);
    return 0;
}

@trusted("mmap(2) of n bytes") @span(return, n) fn rt_mmap(n: u64) -> u64 {
    return mmap(n);
}

// madvise(2) of [a, a + n) (page-aligned) with MADV_WIPEONFORK (18) or
// MADV_POPULATE_WRITE (23) only (node/hex.tl nd_wipeonfork, nd_populate).
@trusted("madvise(2) with advice 18 (MADV_WIPEONFORK: only a child forked later sees the pages zero-filled) or 23 (MADV_POPULATE_WRITE: pages already mapped read-write faulted in, fails harmlessly past them), halting on any other: both keep every page and its contents in this process") fn rt_madv(a: u64, n: u64, adv: u64) -> u64 {
    if adv == 18 { syscall6(28, a, n, 18, 0, 0, 0); return 0; }
    if adv != 23 { exit(81); }
    syscall6(28, a, n, 23, 0, 0, 0);
    return 0;
}

// n fresh bytes from the bump arena, as a span; arena_alloc halts when the arena is full.
@trusted("arena_alloc halts when the arena is full") @span(return, n) fn rt_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

@trusted("call into generated code: f is the entry of a JIT page the caller built and made executable") fn rt_call2(f: u64, a: u64, b: u64) -> u64 {
    return call2(f, a, b);
}
