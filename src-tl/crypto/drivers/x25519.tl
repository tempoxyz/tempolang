// Test driver for src-tl/crypto/x25519.tl (build: tlc build0 rt.tl
// crypto/x25519.tl crypto/drivers/x25519.tl -o x2). Self-checking: one
// vector per line on stdin, hex fields, its expected result last; '#' lines
// are comments:
//   x SCALAR U SHARED     x25519 must give SHARED, and return 1 exactly
//                         when SHARED is all zero
//   b SCALAR PUBLIC       x25519_base
//   i N K                 RFC 7748 5.2 iteration: k = u = 9, N times
//                         (k, u) = (x25519(k, u), k); must end at K
// Prints MISMATCH lines and "x25519: ok / total vectors"; exit 1 unless all
// pass. "x2 bench N" runs N scalar multiplications.

var xd_arg: [u8; 16];
var xd_ts: [u64; 8];
var xd_te: [u64; 8];
var xd_nt: u64;
var xd_ok: u64;
var xd_total: u64;
var xd_line: u64;
var xd_mem: u64;
var xd_top: u64;

fn xd_hx(c: u64) -> u64 {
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

fn xd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into xd_ts/xd_te (at most 8 tokens).
fn xd_split(s: u64, e: u64) -> u64 {
    xd_nt = 0;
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
        if xd_nt < 8 {
            xd_ts[xd_nt] = p;
            xd_te[xd_nt] = q;
        }
        xd_nt = xd_nt + 1;
        p = q;
    }
    return xd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn xd_blen(k: u64) -> u64 {
    if xd_te[k] - xd_ts[k] == 1 && src[xd_ts[k]] == '-' {
        return 0;
    }
    return (xd_te[k] - xd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn xd_bytes(k: u64) -> u64 {
    let n = xd_blen(k);
    let a = xd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, xd_hx(src[xd_ts[k] + 2 * i]) * 16 + xd_hx(src[xd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    xd_top = xd_top + n + 64;
    return a;
}

fn xd_alloc(n: u64) -> u64 {
    let a = xd_top;
    xd_top = xd_top + n + 64;
    return a;
}

fn xd_num(k: u64) -> u64 {
    let v = 0;
    let p = xd_ts[k];
    while p < xd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn xd_isfail(k: u64) -> u64 {
    return xd_te[k] - xd_ts[k] == 4 && src[xd_ts[k]] == 'f' && src[xd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn xd_eq(a: u64, n: u64, k: u64) -> u64 {
    if xd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = xd_hx(src[xd_ts[k] + 2 * i]) * 16 + xd_hx(src[xd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn xd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(xd_nib(load8(a + i) >> 4));
        put(xd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var xd_m_bad: [u8; 16] = "MISMATCH line ";
var xd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn xd_check(good: u64, a: u64, n: u64) -> u64 {
    xd_total = xd_total + 1;
    if good == 1 {
        xd_ok = xd_ok + 1;
        return 0;
    }
    let i = 0;
    while xd_m_bad[i] != 0 fuel 16 {
        put(xd_m_bad[i]);
        i = i + 1;
    }
    put_num(xd_line);
    i = 0;
    while xd_m_got[i] != 0 fuel 8 {
        put(xd_m_got[i]);
        i = i + 1;
    }
    xd_puthex(a, n);
    put('\n');
    return 0;
}

fn xd_argnum() -> u64 {
    argv(2, xd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while xd_arg[j] >= '0' && xd_arg[j] <= '9' fuel 16 {
        n = n * 10 + xd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var xd_m_sum: [u8; 32] = "x25519: ";
var xd_m_vec: [u8; 16] = " vectors";

// Runs xd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn xd_run() -> u64 {
    read_all();
    xd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        xd_line = xd_line + 1;
        xd_top = xd_mem;
        if e > pos && src[pos] != '#' {
            xd_split(pos, e);
            xd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while xd_m_sum[i] != 0 fuel 32 {
        put(xd_m_sum[i]);
        i = i + 1;
    }
    put_num(xd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(xd_total);
    i = 0;
    while xd_m_vec[i] != 0 fuel 16 {
        put(xd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if xd_ok != xd_total || xd_total == 0 {
        return 1;
    }
    return 0;
}

fn xd_iszero(a: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn xd_vec() -> u64 {
    let c = src[xd_ts[0]];
    let o = xd_alloc(32);
    if c == 'x' {
        let z = x25519(o, xd_bytes(1), xd_bytes(2));
        return xd_check(xd_eq(o, 32, 3) && z == xd_iszero(o), o, 32);
    }
    if c == 'b' {
        x25519_base(o, xd_bytes(1));
        return xd_check(xd_eq(o, 32, 2), o, 32);
    }
    if c == 'i' {
        let n = xd_num(1);
        let k = xd_alloc(32);
        let u = xd_alloc(32);
        let i = 0;
        while i < 32 fuel 32 {
            store8(k + i, 0);
            store8(u + i, 0);
            i = i + 1;
        }
        store8(k, 9);
        store8(u, 9);
        let r = 0;
        while r < n fuel 1000000 {
            x25519(o, k, u);
            i = 0;
            while i < 32 fuel 32 {
                store8(u + i, load8(k + i));
                store8(k + i, load8(o + i));
                i = i + 1;
            }
            r = r + 1;
        }
        return xd_check(xd_eq(k, 32, 2), k, 32);
    }
    exit(5);
    return 0;
}

fn x25519_drv_main() -> u64 {
    if argc() >= 3 {
        let n = xd_argnum();
        let k = arena_alloc(64);
        let i = 0;
        while i < n fuel 1000000 {
            x25519_base(k, k);
            i = i + 1;
        }
        return 0;
    }
    return xd_run();
}
@legacy;
