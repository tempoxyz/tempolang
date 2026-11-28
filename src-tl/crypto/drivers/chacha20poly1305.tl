// Test driver for src-tl/crypto/chacha20poly1305.tl (build: tlc build0
// rt.tl crypto/chacha20poly1305.tl crypto/drivers/chacha20poly1305.tl -o
// cp). Self-checking: one vector per line on stdin, its expected result
// last; hex fields, "-" for empty, '#' lines are comments:
//   b KEY NONCE CTR BLOCK           ChaCha20 block (RFC 8439 2.3, A.1)
//   c KEY NONCE CTR PT CT           ChaCha20 stream (2.4, A.2)
//   k KEY NONCE OTK                 Poly1305 key generation (2.6, A.4)
//   p KEY MSG TAG                   Poly1305 (2.5, A.3)
//   s KEY NONCE AAD PT CT||TAG      seal must give CT||TAG, open it back
//                                   to PT, and in place too
//   o KEY NONCE AAD CT||TAG PT|fail open (Wycheproof invalid tags: fail)
// Prints MISMATCH lines and "chacha20poly1305: ok / total vectors"; exit 1
// unless all pass. "cp bench N" seals 1 MiB N times.

var cd_arg: [u8; 16];
var cd_ts: [u64; 8];
var cd_te: [u64; 8];
var cd_nt: u64;
var cd_ok: u64;
var cd_total: u64;
var cd_line: u64;
var cd_mem: u64;
var cd_top: u64;

fn cd_hx(c: u64) -> u64 {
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

fn cd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into cd_ts/cd_te (at most 8 tokens).
fn cd_split(s: u64, e: u64) -> u64 {
    cd_nt = 0;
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
        if cd_nt < 8 {
            cd_ts[cd_nt] = p;
            cd_te[cd_nt] = q;
        }
        cd_nt = cd_nt + 1;
        p = q;
    }
    return cd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn cd_blen(k: u64) -> u64 {
    if cd_te[k] - cd_ts[k] == 1 && src[cd_ts[k]] == '-' {
        return 0;
    }
    return (cd_te[k] - cd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn cd_bytes(k: u64) -> u64 {
    let n = cd_blen(k);
    let a = cd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, cd_hx(src[cd_ts[k] + 2 * i]) * 16 + cd_hx(src[cd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    cd_top = cd_top + n + 64;
    return a;
}

fn cd_alloc(n: u64) -> u64 {
    let a = cd_top;
    cd_top = cd_top + n + 64;
    return a;
}

fn cd_num(k: u64) -> u64 {
    let v = 0;
    let p = cd_ts[k];
    while p < cd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn cd_isfail(k: u64) -> u64 {
    return cd_te[k] - cd_ts[k] == 4 && src[cd_ts[k]] == 'f' && src[cd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn cd_eq(a: u64, n: u64, k: u64) -> u64 {
    if cd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = cd_hx(src[cd_ts[k] + 2 * i]) * 16 + cd_hx(src[cd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn cd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(cd_nib(load8(a + i) >> 4));
        put(cd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var cd_m_bad: [u8; 16] = "MISMATCH line ";
var cd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn cd_check(good: u64, a: u64, n: u64) -> u64 {
    cd_total = cd_total + 1;
    if good == 1 {
        cd_ok = cd_ok + 1;
        return 0;
    }
    let i = 0;
    while cd_m_bad[i] != 0 fuel 16 {
        put(cd_m_bad[i]);
        i = i + 1;
    }
    put_num(cd_line);
    i = 0;
    while cd_m_got[i] != 0 fuel 8 {
        put(cd_m_got[i]);
        i = i + 1;
    }
    cd_puthex(a, n);
    put('\n');
    return 0;
}

fn cd_argnum() -> u64 {
    argv(2, cd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while cd_arg[j] >= '0' && cd_arg[j] <= '9' fuel 16 {
        n = n * 10 + cd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var cd_m_sum: [u8; 32] = "chacha20poly1305: ";
var cd_m_vec: [u8; 16] = " vectors";

// Runs cd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn cd_run() -> u64 {
    read_all();
    cd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        cd_line = cd_line + 1;
        cd_top = cd_mem;
        if e > pos && src[pos] != '#' {
            cd_split(pos, e);
            cd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while cd_m_sum[i] != 0 fuel 32 {
        put(cd_m_sum[i]);
        i = i + 1;
    }
    put_num(cd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(cd_total);
    i = 0;
    while cd_m_vec[i] != 0 fuel 16 {
        put(cd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if cd_ok != cd_total || cd_total == 0 {
        return 1;
    }
    return 0;
}

fn cd_vec() -> u64 {
    let c = src[cd_ts[0]];
    if c == 'b' {
        let o = cd_alloc(64);
        cp_block(cd_bytes(1), cd_bytes(2), cd_num(3), o);
        return cd_check(cd_eq(o, 64, 4), o, 64);
    }
    if c == 'c' {
        let n = cd_blen(4);
        let o = cd_alloc(n);
        cp_chacha20(cd_bytes(1), cd_bytes(2), cd_num(3), cd_bytes(4), n, o);
        return cd_check(cd_eq(o, n, 5), o, n);
    }
    if c == 'k' {
        let o = cd_alloc(64);
        cp_block(cd_bytes(1), cd_bytes(2), 0, o);
        return cd_check(cd_eq(o, 32, 3), o, 32);
    }
    if c == 'p' {
        let o = cd_alloc(16);
        cp_poly1305(cd_bytes(1), cd_bytes(2), cd_blen(2), o);
        return cd_check(cd_eq(o, 16, 3), o, 16);
    }
    let key = cd_bytes(1);
    let nonce = cd_bytes(2);
    let aad = cd_bytes(3);
    let an = cd_blen(3);
    if c == 's' {
        let n = cd_blen(4);
        let pt = cd_bytes(4);
        let o = cd_alloc(n + 16);
        let r = cp_seal(key, nonce, aad, an, pt, n, o, o + n);
        let good = r == n + 16 && cd_eq(o, n + 16, 5);
        let back = cd_alloc(n);
        let m = cp_open(key, nonce, aad, an, o, n, o + n, back);
        good = good && m == n && cd_eq(back, n, 4);
        // in place: seal over pt, open over it again
        cp_seal(key, nonce, aad, an, pt, n, pt, pt + n);
        good = good && cd_eq(pt, n + 16, 5);
        m = cp_open(key, nonce, aad, an, pt, n, pt + n, pt);
        good = good && m == n && cd_eq(pt, n, 4);
        return cd_check(good, o, n + 16);
    }
    if c == 'o' {
        let n = cd_blen(4);
        let ct = cd_bytes(4);
        let o = cd_alloc(n);
        let m = CP_FAIL;
        if n >= 16 {
            m = cp_open(key, nonce, aad, an, ct, n - 16, ct + n - 16, o);
        }
        if cd_isfail(5) {
            return cd_check(m == CP_FAIL, o, 0);
        }
        return cd_check(m != CP_FAIL && cd_eq(o, m, 5), o, m);
    }
    exit(5);
    return 0;
}

fn chacha20poly1305_drv_main() -> u64 {
    if argc() >= 3 {
        let n = cd_argnum();
        let buf = arena_alloc(1048576 + 64);
        let k = arena_alloc(64);
        let i = 0;
        while i < n fuel 100000 {
            cp_seal(k, k + 32, k, 16, buf, 1048576 - 16, buf, buf + 1048576 - 16);
            i = i + 1;
        }
        return 0;
    }
    return cd_run();
}
@legacy;
