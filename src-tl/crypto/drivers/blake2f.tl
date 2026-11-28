// Test driver for src-tl/crypto/blake2f.tl (build: tlc build0 rt.tl
// crypto/blake2f.tl crypto/drivers/blake2f.tl -o b2f). Self-checking: one
// vector per line on stdin, hex fields ("-" empty), its expected result
// last; '#' lines are comments:
//   b INPUT OUTPUT           blake2f_precompile (EIP-152) returns 64 and
//                            OUTPUT, and blake2f on INPUT's fields agrees
//   b INPUT fail             blake2f_precompile rejects INPUT (returns 0)
// Prints MISMATCH lines and "blake2f: ok / total vectors"; exit 1 unless
// all pass. "b2f bench R" runs one F with R rounds.

var b2fd_arg: [u8; 16];
var b2fd_ts: [u64; 8];
var b2fd_te: [u64; 8];
var b2fd_nt: u64;
var b2fd_ok: u64;
var b2fd_total: u64;
var b2fd_line: u64;
var b2fd_mem: u64;
var b2fd_top: u64;

fn b2fd_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    exit(4);
    return 0;
}

fn b2fd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into b2fd_ts/b2fd_te (at most 8 tokens).
fn b2fd_split(s: u64, e: u64) -> u64 {
    b2fd_nt = 0;
    let p = s;
    while p < e fuel MAX_SRC {
        while p < e && src[p] == ' ' fuel MAX_SRC {
            p = p + 1;
        }
        if p == e {
            break;
        }
        let q = p;
        while q < e && src[q] != ' ' fuel MAX_SRC {
            q = q + 1;
        }
        if b2fd_nt < 8 {
            b2fd_ts[b2fd_nt] = p;
            b2fd_te[b2fd_nt] = q;
        }
        b2fd_nt = b2fd_nt + 1;
        p = q;
    }
    return b2fd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn b2fd_blen(k: u64) -> u64 {
    if b2fd_te[k] - b2fd_ts[k] == 1 && src[b2fd_ts[k]] == '-' {
        return 0;
    }
    return (b2fd_te[k] - b2fd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn b2fd_bytes(k: u64) -> u64 {
    let n = b2fd_blen(k);
    let a = b2fd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, b2fd_hx(src[b2fd_ts[k] + 2 * i]) * 16 + b2fd_hx(src[b2fd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    b2fd_top = b2fd_top + n + 64;
    return a;
}

fn b2fd_alloc(n: u64) -> u64 {
    let a = b2fd_top;
    b2fd_top = b2fd_top + n + 64;
    return a;
}

fn b2fd_num(k: u64) -> u64 {
    let v = 0;
    let p = b2fd_ts[k];
    while p < b2fd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn b2fd_isfail(k: u64) -> u64 {
    return b2fd_te[k] - b2fd_ts[k] == 4 && src[b2fd_ts[k]] == 'f' && src[b2fd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn b2fd_eq(a: u64, n: u64, k: u64) -> u64 {
    if b2fd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = b2fd_hx(src[b2fd_ts[k] + 2 * i]) * 16 + b2fd_hx(src[b2fd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn b2fd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(b2fd_nib(load8(a + i) >> 4));
        put(b2fd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var b2fd_m_bad: [u8; 16] = "MISMATCH line ";
var b2fd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn b2fd_check(good: u64, a: u64, n: u64) -> u64 {
    b2fd_total = b2fd_total + 1;
    if good == 1 {
        b2fd_ok = b2fd_ok + 1;
        return 0;
    }
    let i = 0;
    while b2fd_m_bad[i] != 0 fuel 16 {
        put(b2fd_m_bad[i]);
        i = i + 1;
    }
    put_num(b2fd_line);
    i = 0;
    while b2fd_m_got[i] != 0 fuel 8 {
        put(b2fd_m_got[i]);
        i = i + 1;
    }
    b2fd_puthex(a, n);
    put('\n');
    return 0;
}

fn b2fd_argnum() -> u64 {
    argv(2, b2fd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while b2fd_arg[j] >= '0' && b2fd_arg[j] <= '9' fuel 16 {
        n = n * 10 + b2fd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var b2fd_m_sum: [u8; 32] = "blake2f: ";
var b2fd_m_vec: [u8; 16] = " vectors";

// Runs b2fd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn b2fd_run() -> u64 {
    read_all();
    b2fd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        b2fd_line = b2fd_line + 1;
        b2fd_top = b2fd_mem;
        if e > pos && src[pos] != '#' {
            b2fd_split(pos, e);
            b2fd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while b2fd_m_sum[i] != 0 fuel 32 {
        put(b2fd_m_sum[i]);
        i = i + 1;
    }
    put_num(b2fd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(b2fd_total);
    i = 0;
    while b2fd_m_vec[i] != 0 fuel 16 {
        put(b2fd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if b2fd_ok != b2fd_total || b2fd_total == 0 {
        return 1;
    }
    return 0;
}


fn b2fd_vec() -> u64 {
    let c = src[b2fd_ts[0]];
    if c == 'b' {
        // b INPUT OUTPUT|fail: blake2f_precompile, then (valid inputs) the
        // same through blake2f on the unpacked fields with h in place
        let in = b2fd_bytes(1);
        let n = b2fd_blen(1);
        let o = b2fd_alloc(64);
        let w = blake2f_precompile(in, n, o);
        if b2fd_isfail(2) == 1 {
            return b2fd_check(w == 0, o, 0);
        }
        let good = w == 64 && b2fd_eq(o, 64, 2);
        let h = b2fd_alloc(64);
        let i = 0;
        while i < 64 fuel 64 {
            store8(h + i, load8(in + 4 + i));
            i = i + 1;
        }
        let rounds = (load8(in) << 24) | (load8(in + 1) << 16) | (load8(in + 2) << 8) | load8(in + 3);
        blake2f(rounds, h, in + 68, in + 196, load8(in + 212));
        return b2fd_check(good && b2fd_eq(h, 64, 2), o, 64);
    }
    exit(5);
    return 0;
}

fn blake2f_drv_main() -> u64 {
    if argc() >= 3 {
        // b2f bench R: one F call with R rounds
        let r = b2fd_argnum();
        let h = arena_alloc(256);
        blake2f(r, h, h + 64, h + 192, 1);
        return 0;
    }
    return b2fd_run();
}
@legacy;
