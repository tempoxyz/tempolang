// Test driver for src-tl/crypto/blake3.tl (build: tlc build0 rt.tl
// crypto/blake3.tl crypto/drivers/blake3.tl -o b3).
// Self-checking: one vector per line on stdin, hex fields ("-" empty), its
// expected result last; '#' lines are comments. IN is hex or "pN", the
// official vectors' input (N bytes, byte i = i mod 251):
//   h IN OUT          BLAKE3 hash, len(OUT) bytes of output
//   k KEY IN OUT      keyed_hash, KEY 32 bytes
//   d CTX IN OUT      derive_key, CTX the context string
// Each is checked one-shot, streamed in 1- (inputs up to 8 KiB), 63-,
// 1024- and 1025-byte pieces, and read back from an XOF offset of a third
// of the output. Prints MISMATCH lines and "blake3: ok / total vectors";
// exit 1 unless all pass. "b3 bench N" hashes 1 MiB N times.

var bd_arg: [u8; 16];
var bd_ts: [u64; 8];
var bd_te: [u64; 8];
var bd_nt: u64;
var bd_ok: u64;
var bd_total: u64;
var bd_line: u64;
var bd_mem: u64;
var bd_top: u64;

fn bd_hx(c: u64) -> u64 {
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

fn bd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into bd_ts/bd_te (at most 8 tokens).
fn bd_split(s: u64, e: u64) -> u64 {
    bd_nt = 0;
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
        if bd_nt < 8 {
            bd_ts[bd_nt] = p;
            bd_te[bd_nt] = q;
        }
        bd_nt = bd_nt + 1;
        p = q;
    }
    return bd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn bd_blen(k: u64) -> u64 {
    if bd_te[k] - bd_ts[k] == 1 && src[bd_ts[k]] == '-' {
        return 0;
    }
    return (bd_te[k] - bd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn bd_bytes(k: u64) -> u64 {
    let n = bd_blen(k);
    let a = bd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, bd_hx(src[bd_ts[k] + 2 * i]) * 16 + bd_hx(src[bd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    bd_top = bd_top + n + 64;
    return a;
}

fn bd_alloc(n: u64) -> u64 {
    let a = bd_top;
    bd_top = bd_top + n + 64;
    return a;
}

fn bd_num(k: u64) -> u64 {
    let v = 0;
    let p = bd_ts[k];
    while p < bd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn bd_isfail(k: u64) -> u64 {
    return bd_te[k] - bd_ts[k] == 4 && src[bd_ts[k]] == 'f' && src[bd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn bd_eq(a: u64, n: u64, k: u64) -> u64 {
    if bd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = bd_hx(src[bd_ts[k] + 2 * i]) * 16 + bd_hx(src[bd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(bd_nib(load8(a + i) >> 4));
        put(bd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var bd_m_bad: [u8; 16] = "MISMATCH line ";
var bd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn bd_check(good: u64, a: u64, n: u64) -> u64 {
    bd_total = bd_total + 1;
    if good == 1 {
        bd_ok = bd_ok + 1;
        return 0;
    }
    let i = 0;
    while bd_m_bad[i] != 0 fuel 16 {
        put(bd_m_bad[i]);
        i = i + 1;
    }
    put_num(bd_line);
    i = 0;
    while bd_m_got[i] != 0 fuel 8 {
        put(bd_m_got[i]);
        i = i + 1;
    }
    bd_puthex(a, n);
    put('\n');
    return 0;
}

fn bd_argnum() -> u64 {
    argv(2, bd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while bd_arg[j] >= '0' && bd_arg[j] <= '9' fuel 16 {
        n = n * 10 + bd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var bd_m_sum: [u8; 32] = "blake3: ";
var bd_m_vec: [u8; 16] = " vectors";

// Runs bd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn bd_run() -> u64 {
    read_all();
    bd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        bd_line = bd_line + 1;
        bd_top = bd_mem;
        if e > pos && src[pos] != '#' {
            bd_split(pos, e);
            bd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while bd_m_sum[i] != 0 fuel 32 {
        put(bd_m_sum[i]);
        i = i + 1;
    }
    put_num(bd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(bd_total);
    i = 0;
    while bd_m_vec[i] != 0 fuel 16 {
        put(bd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if bd_ok != bd_total || bd_total == 0 {
        return 1;
    }
    return 0;
}


// Token k as input bytes: "pN" is the official vectors' pattern (byte i =
// i mod 251) of N bytes, otherwise hex. Sets bd_n.
var bd_n: u64;
fn bd_input(k: u64) -> u64 {
    if src[bd_ts[k]] == 'p' {
        let v = 0;
        let p = bd_ts[k] + 1;
        while p < bd_te[k] fuel 20 {
            v = v * 10 + src[p] - '0';
            p = p + 1;
        }
        let a = bd_alloc(v);
        let i = 0;
        while i < v fuel MAX_SRC {
            store8(a + i, i % 251);
            i = i + 1;
        }
        bd_n = v;
        return a;
    }
    bd_n = bd_blen(k);
    return bd_bytes(k);
}

var bd_mode: u64;
var bd_kaddr: u64;
var bd_kn: u64;

fn bd_begin() -> u64 {
    if bd_mode == 'k' {
        return b3_init_keyed(bd_kaddr);
    }
    if bd_mode == 'd' {
        return b3_init_derive(bd_kaddr, bd_kn);
    }
    return b3_init();
}

// Streamed in pieces of the given size; 1 when the output matches o.
fn bd_pieces(m: u64, n: u64, piece: u64, o: u64, outn: u64) -> u64 {
    let x = bd_alloc(outn);
    bd_begin();
    let p = 0;
    while p < n fuel MAX_SRC {
        let k = piece;
        if n - p < k {
            k = n - p;
        }
        b3_update(m + p, k);
        p = p + k;
    }
    b3_finalize(x, outn);
    let i = 0;
    while i < outn fuel MAX_SRC {
        if load8(x + i) != load8(o + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bd_vec() -> u64 {
    let c = src[bd_ts[0]];
    bd_mode = c;
    let f = 1;
    if c == 'k' || c == 'd' {
        bd_kaddr = bd_bytes(1);
        bd_kn = bd_blen(1);
        f = 2;
    } else if c != 'h' {
        exit(5);
    }
    let m = bd_input(f);
    let n = bd_n;
    let outn = bd_blen(f + 1);
    let o = bd_alloc(outn);
    if c == 'h' {
        b3_hash(m, n, o, outn);
    } else if c == 'k' {
        b3_keyed(bd_kaddr, m, n, o, outn);
    } else {
        b3_derive(bd_kaddr, bd_kn, m, n, o, outn);
    }
    let same = 1;
    if n <= 8192 {
        same = same & bd_pieces(m, n, 1, o, outn);
    }
    same = same & bd_pieces(m, n, 63, o, outn);
    same = same & bd_pieces(m, n, 1024, o, outn);
    same = same & bd_pieces(m, n, 1025, o, outn);
    // the XOF read from an offset matches the tail of the full output
    let h = outn / 3;
    let t = bd_alloc(outn);
    bd_begin();
    b3_update(m, n);
    b3_finalize_seek(t, outn - h, h);
    let i = 0;
    while i < outn - h fuel MAX_SRC {
        if load8(t + i) != load8(o + h + i) {
            same = 0;
        }
        i = i + 1;
    }
    return bd_check(same && bd_eq(o, outn, f + 1), o, outn);
}

fn blake3_drv_main() -> u64 {
    if argc() >= 3 {
        let n = bd_argnum();
        let buf = arena_alloc(1048576);
        let i = 0;
        while i < n fuel 100000 {
            b3_hash(buf, 1048576, buf, 32);
            i = i + 1;
        }
        return 0;
    }
    return bd_run();
}
@legacy;
