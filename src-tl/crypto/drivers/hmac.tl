// Test driver for src-tl/crypto/hmac_sha256.tl (build: tlc build0 rt.tl
// crypto/sha256.tl crypto/hmac_sha256.tl crypto/drivers/hmac.tl -o hm).
// Self-checking: one vector per line on stdin, hex fields ("-" empty), its
// expected result last; '#' lines are comments:
//   h KEY MSG TAG            HMAC-SHA256, one-shot and streamed in 1- and
//                            7-byte pieces
//   t KEY MSG TAGPREFIX      the same, comparing the first bytes only
//   x SALT IKM PRK           HKDF-Extract
//   e PRK INFO L OKM         HKDF-Expand
//   k SALT IKM INFO L OKM    HKDF (extract then expand)
// Prints MISMATCH lines and "hmac: ok / total vectors"; exit 1 unless all
// pass. "hm bench N" MACs 1 MiB N times.

var hd_arg: [u8; 16];
var hd_ts: [u64; 8];
var hd_te: [u64; 8];
var hd_nt: u64;
var hd_ok: u64;
var hd_total: u64;
var hd_line: u64;
var hd_mem: u64;
var hd_top: u64;

fn hd_hx(c: u64) -> u64 {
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

fn hd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into hd_ts/hd_te (at most 8 tokens).
fn hd_split(s: u64, e: u64) -> u64 {
    hd_nt = 0;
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
        if hd_nt < 8 {
            hd_ts[hd_nt] = p;
            hd_te[hd_nt] = q;
        }
        hd_nt = hd_nt + 1;
        p = q;
    }
    return hd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn hd_blen(k: u64) -> u64 {
    if hd_te[k] - hd_ts[k] == 1 && src[hd_ts[k]] == '-' {
        return 0;
    }
    return (hd_te[k] - hd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn hd_bytes(k: u64) -> u64 {
    let n = hd_blen(k);
    let a = hd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, hd_hx(src[hd_ts[k] + 2 * i]) * 16 + hd_hx(src[hd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    hd_top = hd_top + n + 64;
    return a;
}

fn hd_alloc(n: u64) -> u64 {
    let a = hd_top;
    hd_top = hd_top + n + 64;
    return a;
}

fn hd_num(k: u64) -> u64 {
    let v = 0;
    let p = hd_ts[k];
    while p < hd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn hd_isfail(k: u64) -> u64 {
    return hd_te[k] - hd_ts[k] == 4 && src[hd_ts[k]] == 'f' && src[hd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn hd_eq(a: u64, n: u64, k: u64) -> u64 {
    if hd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = hd_hx(src[hd_ts[k] + 2 * i]) * 16 + hd_hx(src[hd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn hd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(hd_nib(load8(a + i) >> 4));
        put(hd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var hd_m_bad: [u8; 16] = "MISMATCH line ";
var hd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn hd_check(good: u64, a: u64, n: u64) -> u64 {
    hd_total = hd_total + 1;
    if good == 1 {
        hd_ok = hd_ok + 1;
        return 0;
    }
    let i = 0;
    while hd_m_bad[i] != 0 fuel 16 {
        put(hd_m_bad[i]);
        i = i + 1;
    }
    put_num(hd_line);
    i = 0;
    while hd_m_got[i] != 0 fuel 8 {
        put(hd_m_got[i]);
        i = i + 1;
    }
    hd_puthex(a, n);
    put('\n');
    return 0;
}

fn hd_argnum() -> u64 {
    argv(2, hd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while hd_arg[j] >= '0' && hd_arg[j] <= '9' fuel 16 {
        n = n * 10 + hd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var hd_m_sum: [u8; 32] = "hmac: ";
var hd_m_vec: [u8; 16] = " vectors";

// Runs hd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn hd_run() -> u64 {
    read_all();
    hd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        hd_line = hd_line + 1;
        hd_top = hd_mem;
        if e > pos && src[pos] != '#' {
            hd_split(pos, e);
            hd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while hd_m_sum[i] != 0 fuel 32 {
        put(hd_m_sum[i]);
        i = i + 1;
    }
    put_num(hd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(hd_total);
    i = 0;
    while hd_m_vec[i] != 0 fuel 16 {
        put(hd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if hd_ok != hd_total || hd_total == 0 {
        return 1;
    }
    return 0;
}

fn hd_pieces(key: u64, kl: u64, m: u64, n: u64, piece: u64, o: u64) -> u64 {
    hm_begin(key, kl);
    let p = 0;
    while p < n fuel MAX_SRC {
        let k = piece;
        if n - p < k {
            k = n - p;
        }
        hm_update(m + p, k);
        p = p + k;
    }
    return hm_end(o);
}

fn hd_vec() -> u64 {
    let c = src[hd_ts[0]];
    if c == 'h' || c == 't' {
        let key = hd_bytes(1);
        let kl = hd_blen(1);
        let m = hd_bytes(2);
        let n = hd_blen(2);
        let tl = hd_blen(3);
        let o = hd_alloc(32);
        let o1 = hd_alloc(32);
        let o7 = hd_alloc(32);
        hm_sha256(key, kl, m, n, o);
        hd_pieces(key, kl, m, n, 1, o1);
        hd_pieces(key, kl, m, n, 7, o7);
        let same = 1;
        let i = 0;
        while i < 32 fuel 32 {
            if load8(o1 + i) != load8(o + i) || load8(o7 + i) != load8(o + i) {
                same = 0;
            }
            i = i + 1;
        }
        return hd_check(same && (c == 't' || tl == 32) && hd_eq(o, tl, 3), o, 32);
    }
    if c == 'x' {
        let o = hd_alloc(32);
        hk_extract(hd_bytes(1), hd_blen(1), hd_bytes(2), hd_blen(2), o);
        return hd_check(hd_eq(o, 32, 3), o, 32);
    }
    if c == 'e' {
        let l = hd_num(3);
        let o = hd_alloc(l);
        let r = hk_expand(hd_bytes(1), hd_blen(1), hd_bytes(2), hd_blen(2), l, o);
        return hd_check(r == 0 && hd_eq(o, l, 4), o, l);
    }
    if c == 'k' {
        let l = hd_num(4);
        let prk = hd_alloc(32);
        let o = hd_alloc(l);
        hk_extract(hd_bytes(1), hd_blen(1), hd_bytes(2), hd_blen(2), prk);
        let r = hk_expand(prk, 32, hd_bytes(3), hd_blen(3), l, o);
        return hd_check(r == 0 && hd_eq(o, l, 5), o, l);
    }
    exit(5);
    return 0;
}

fn hmac_drv_main() -> u64 {
    if argc() >= 3 {
        let n = hd_argnum();
        let buf = arena_alloc(1048576);
        let i = 0;
        while i < n fuel 100000 {
            hm_sha256(buf, 32, buf, 1048576, buf);
            i = i + 1;
        }
        return 0;
    }
    return hd_run();
}
@legacy;
