// tl0 runtime shared by every src-tl program: the source buffer read from
// stdin, a buffered stdout, and decimal output. stage0 concatenates the
// files it is given (tlc build0 rt.tl lex.tl ... -o out), so this file is
// the first of each build.

const MAX_SRC = 1048576;
const OUT_CAP = 65536;
const STEPS = 4194304;

var src: [u8; MAX_SRC];
var len: u64;
var out: [u8; OUT_CAP];
var n_out: u64;

fn flush() -> u64 {
    write(1, out, 0, n_out);
    n_out = 0;
    return 0;
}

fn put(c: u64) -> u64 {
    if n_out == OUT_CAP {
        flush();
    }
    out[n_out] = c;
    n_out = n_out + 1;
    return 0;
}

fn put_num(v: u64) -> u64 {
    if v >= 10 {
        put_num(v / 10);
    }
    put('0' + v % 10);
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

fn read_all() -> u64 {
    while 1 fuel 1048577 {
        let r = read(0, src, len, MAX_SRC - len);
        if r == 0 {
            break;
        }
        if r > MAX_SRC {
            exit(2);
        }
        len = len + r;
        if len == MAX_SRC {
            exit(3);
        }
    }
    return 0;
}

// Runtime hooks for shared library code (tl-exec): an abort with an exit code
// and a fresh zeroed mapping. The SPF core builds with src-tl/spf/rt_core.tl
// instead, where rt_fatal traps and rt_mmap bumps the arena (no syscalls).
fn rt_fatal(code: u64) -> u64 {
    exit(code);
    return 0;
}

fn rt_mmap(n: u64) -> u64 {
    return mmap(n);
}
