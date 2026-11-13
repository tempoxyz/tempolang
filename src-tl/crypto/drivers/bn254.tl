// Test driver for src-tl/crypto/bn254_precompile.tl over crypto/bn254.tl
// (build: tlc build0 rt.tl crypto/bn254.tl crypto/bn254_precompile.tl
// crypto/drivers/bn254.tl -o bn). Self-checking: one vector per line on
// stdin, hex fields ("-" empty), its expected result last; '#' lines are
// comments:
//   a IN OUT     ecAdd (0x06), OUT 64 bytes or "fail"
//   m IN OUT     ecMul (0x07), OUT 64 bytes or "fail"
//   p IN OUT     ecPairing (0x08), OUT the 32-byte 0/1 word or "fail"
// Prints MISMATCH lines and "bn254: ok / total vectors"; exit 1 unless all
// pass. "bn bench N" runs every vector N times (timing).

var bnd_arg: [u8; 16];
var bnd_ts: [u64; 8];
var bnd_te: [u64; 8];
var bnd_nt: u64;
var bnd_ok: u64;
var bnd_total: u64;
var bnd_line: u64;
var bnd_mem: u64;
var bnd_top: u64;
var bnd_rep: u64;

fn bnd_hx(c: u64) -> u64 {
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

fn bnd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into bnd_ts/bnd_te (at most 8 tokens).
fn bnd_split(s: u64, e: u64) -> u64 {
    bnd_nt = 0;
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
        if bnd_nt < 8 {
            bnd_ts[bnd_nt] = p;
            bnd_te[bnd_nt] = q;
        }
        bnd_nt = bnd_nt + 1;
        p = q;
    }
    return bnd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn bnd_blen(k: u64) -> u64 {
    if bnd_te[k] - bnd_ts[k] == 1 && src[bnd_ts[k]] == '-' {
        return 0;
    }
    return (bnd_te[k] - bnd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn bnd_bytes(k: u64) -> u64 {
    let n = bnd_blen(k);
    let a = bnd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, bnd_hx(src[bnd_ts[k] + 2 * i]) * 16 + bnd_hx(src[bnd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    bnd_top = bnd_top + n + 64;
    return a;
}

fn bnd_alloc(n: u64) -> u64 {
    let a = bnd_top;
    bnd_top = bnd_top + n + 64;
    return a;
}

fn bnd_num(k: u64) -> u64 {
    let v = 0;
    let p = bnd_ts[k];
    while p < bnd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn bnd_isfail(k: u64) -> u64 {
    return bnd_te[k] - bnd_ts[k] == 4 && src[bnd_ts[k]] == 'f' && src[bnd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn bnd_eq(a: u64, n: u64, k: u64) -> u64 {
    if bnd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = bnd_hx(src[bnd_ts[k] + 2 * i]) * 16 + bnd_hx(src[bnd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bnd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(bnd_nib(load8(a + i) >> 4));
        put(bnd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var bnd_m_bad: [u8; 16] = "MISMATCH line ";
var bnd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn bnd_check(good: u64, a: u64, n: u64) -> u64 {
    bnd_total = bnd_total + 1;
    if good == 1 {
        bnd_ok = bnd_ok + 1;
        return 0;
    }
    let i = 0;
    while bnd_m_bad[i] != 0 fuel 16 {
        put(bnd_m_bad[i]);
        i = i + 1;
    }
    put_num(bnd_line);
    i = 0;
    while bnd_m_got[i] != 0 fuel 8 {
        put(bnd_m_got[i]);
        i = i + 1;
    }
    bnd_puthex(a, n);
    put('\n');
    return 0;
}

fn bnd_argnum() -> u64 {
    argv(2, bnd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while bnd_arg[j] >= '0' && bnd_arg[j] <= '9' fuel 16 {
        n = n * 10 + bnd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var bnd_m_sum: [u8; 32] = "bn254: ";
var bnd_m_vec: [u8; 16] = " vectors";

// Runs bnd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn bnd_run() -> u64 {
    read_all();
    bnd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        bnd_line = bnd_line + 1;
        bnd_top = bnd_mem;
        if e > pos && src[pos] != '#' {
            bnd_split(pos, e);
            bnd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while bnd_m_sum[i] != 0 fuel 32 {
        put(bnd_m_sum[i]);
        i = i + 1;
    }
    put_num(bnd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(bnd_total);
    i = 0;
    while bnd_m_vec[i] != 0 fuel 16 {
        put(bnd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if bnd_ok != bnd_total || bnd_total == 0 {
        return 1;
    }
    return 0;
}

// Runs the precompile named by token 0 on token 1's bytes and compares with
// token 2 (the output hex, or "fail" for an invalid input).
fn bnd_vec() -> u64 {
    let c = src[bnd_ts[0]];
    let inp = bnd_bytes(1);
    let n = bnd_blen(1);
    let o = bnd_alloc(64);
    let r = 0;
    let rep = 0;
    while rep < bnd_rep fuel 1000000 {
        if c == 'a' {
            r = bn254_add_precompile(inp, n, o);
        } else {
            if c == 'm' {
                r = bn254_mul_precompile(inp, n, o);
            } else {
                if c == 'p' {
                    r = bn254_pairing_precompile(inp, n, o);
                } else {
                    exit(5);
                }
            }
        }
        rep = rep + 1;
    }
    if bnd_isfail(2) == 1 {
        return bnd_check(r == 0, o, r);
    }
    return bnd_check(r != 0 && bnd_eq(o, r, 2), o, r);
}

fn main() -> u64 {
    bnd_rep = 1;
    if argc() >= 3 {
        bnd_rep = bnd_argnum();
    }
    return bnd_run();
}
