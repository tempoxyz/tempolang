// Test driver for src-tl/crypto/ripemd160.tl (build: tlc build0 rt.tl
// crypto/ripemd160.tl crypto/drivers/ripemd160.tl -o rmd). Self-checking:
// one vector per line on stdin, hex fields ("-" empty), its expected result
// last; '#' lines are comments:
//   r MSG DIGEST             ripemd160_to (20 bytes)
//   p MSG WORD               ripemd160_precompile (32 bytes, left-padded)
//   R COUNT BYTE DIGEST      COUNT copies of the byte BYTE (hex)
// Prints MISMATCH lines and "ripemd160: ok / total vectors"; exit 1 unless
// all pass. "rmd bench N" hashes 1 MiB N times.

var rmdd_arg: [u8; 16];
var rmdd_ts: [u64; 8];
var rmdd_te: [u64; 8];
var rmdd_nt: u64;
var rmdd_ok: u64;
var rmdd_total: u64;
var rmdd_line: u64;
var rmdd_mem: u64;
var rmdd_top: u64;

fn rmdd_hx(c: u64) -> u64 {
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

fn rmdd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into rmdd_ts/rmdd_te (at most 8 tokens).
fn rmdd_split(s: u64, e: u64) -> u64 {
    rmdd_nt = 0;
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
        if rmdd_nt < 8 {
            rmdd_ts[rmdd_nt] = p;
            rmdd_te[rmdd_nt] = q;
        }
        rmdd_nt = rmdd_nt + 1;
        p = q;
    }
    return rmdd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn rmdd_blen(k: u64) -> u64 {
    if rmdd_te[k] - rmdd_ts[k] == 1 && src[rmdd_ts[k]] == '-' {
        return 0;
    }
    return (rmdd_te[k] - rmdd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn rmdd_bytes(k: u64) -> u64 {
    let n = rmdd_blen(k);
    let a = rmdd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, rmdd_hx(src[rmdd_ts[k] + 2 * i]) * 16 + rmdd_hx(src[rmdd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    rmdd_top = rmdd_top + n + 64;
    return a;
}

fn rmdd_alloc(n: u64) -> u64 {
    let a = rmdd_top;
    rmdd_top = rmdd_top + n + 64;
    return a;
}

fn rmdd_num(k: u64) -> u64 {
    let v = 0;
    let p = rmdd_ts[k];
    while p < rmdd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn rmdd_isfail(k: u64) -> u64 {
    return rmdd_te[k] - rmdd_ts[k] == 4 && src[rmdd_ts[k]] == 'f' && src[rmdd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn rmdd_eq(a: u64, n: u64, k: u64) -> u64 {
    if rmdd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = rmdd_hx(src[rmdd_ts[k] + 2 * i]) * 16 + rmdd_hx(src[rmdd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn rmdd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(rmdd_nib(load8(a + i) >> 4));
        put(rmdd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var rmdd_m_bad: [u8; 16] = "MISMATCH line ";
var rmdd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn rmdd_check(good: u64, a: u64, n: u64) -> u64 {
    rmdd_total = rmdd_total + 1;
    if good == 1 {
        rmdd_ok = rmdd_ok + 1;
        return 0;
    }
    let i = 0;
    while rmdd_m_bad[i] != 0 fuel 16 {
        put(rmdd_m_bad[i]);
        i = i + 1;
    }
    put_num(rmdd_line);
    i = 0;
    while rmdd_m_got[i] != 0 fuel 8 {
        put(rmdd_m_got[i]);
        i = i + 1;
    }
    rmdd_puthex(a, n);
    put('\n');
    return 0;
}

fn rmdd_argnum() -> u64 {
    argv(2, rmdd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while rmdd_arg[j] >= '0' && rmdd_arg[j] <= '9' fuel 16 {
        n = n * 10 + rmdd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var rmdd_m_sum: [u8; 32] = "ripemd160: ";
var rmdd_m_vec: [u8; 16] = " vectors";

// Runs rmdd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn rmdd_run() -> u64 {
    read_all();
    rmdd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        rmdd_line = rmdd_line + 1;
        rmdd_top = rmdd_mem;
        if e > pos && src[pos] != '#' {
            rmdd_split(pos, e);
            rmdd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while rmdd_m_sum[i] != 0 fuel 32 {
        put(rmdd_m_sum[i]);
        i = i + 1;
    }
    put_num(rmdd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(rmdd_total);
    i = 0;
    while rmdd_m_vec[i] != 0 fuel 16 {
        put(rmdd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if rmdd_ok != rmdd_total || rmdd_total == 0 {
        return 1;
    }
    return 0;
}


fn rmdd_vec() -> u64 {
    let c = src[rmdd_ts[0]];
    if c == 'r' || c == 'p' {
        let m = rmdd_bytes(1);
        let n = rmdd_blen(1);
        let o = rmdd_alloc(32);
        if c == 'r' {
            ripemd160_to(m, n, o);
            return rmdd_check(rmdd_eq(o, 20, 2), o, 20);
        }
        let w = ripemd160_precompile(m, n, o);
        return rmdd_check(w == 32 && rmdd_eq(o, 32, 2), o, 32);
    }
    if c == 'R' {
        // R COUNT BYTEHEX DIGEST: COUNT copies of one byte
        let k = rmdd_num(1);
        let b = rmdd_bytes(2);
        let m = arena_alloc(k + 64);
        let i = 0;
        while i < k fuel 1073741824 {
            store8(m + i, load8(b));
            i = i + 1;
        }
        let o = rmdd_alloc(32);
        ripemd160_to(m, k, o);
        return rmdd_check(rmdd_eq(o, 20, 3), o, 20);
    }
    exit(5);
    return 0;
}

fn ripemd160_drv_main() -> u64 {
    if argc() >= 3 {
        let n = rmdd_argnum();
        let buf = arena_alloc(1048576 + 64);
        let i = 0;
        while i < n fuel 100000 {
            ripemd160_to(buf, 1048576, buf);
            i = i + 1;
        }
        return 0;
    }
    return rmdd_run();
}
@legacy;
