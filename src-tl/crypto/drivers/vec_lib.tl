// Vector files of the self-checking hash drivers (drivers/ripemd160.tl,
// blake2f.tl, blake3.tl, hmac.tl and transcript.tl), over rt.tl's src after
// read_all: one vector per line, fields separated by blanks, hex fields
// ("-" is empty) decoded on demand into one VL_TOKCAP-byte slot per field;
// '#' lines and empty lines are skipped. Counts vectors, prints "MISMATCH
// line L got HEX" for each failure and the "NAME: ok / total vectors" line
// the parent (drivers/ci_lib.tl ci_self) reads. Test code: no secrets, not
// constant time. Names vl_.

const VL_NTOK = 8;
const VL_TOKCAP = 65536;
const VL_MAXV = 4294967296;

// Token k of the current line: src[vl_ts[k] .. vl_ts[k] + vl_tl[k]).
@range(MAX_SRC) var vl_ts: [u64; VL_NTOK];
@range(MAX_SRC) var vl_tl: [u64; VL_NTOK];
@range(VL_NTOK) var vl_nt: u64;
var vl_tok: [u8; 524288];
var vl_pos: u64;
@capacity(VL_MAXV, drop) var vl_line: u64;
@capacity(VL_MAXV, drop) var vl_ok: u64;
@capacity(VL_MAXV, drop) var vl_total: u64;

fn vl_hx(c: u64) -> u64 {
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

fn vl_nib(v: u64) -> u64 {
    let x = v & 15;
    if x < 10 {
        return '0' + x;
    }
    return 'a' + x - 10;
}

// The NUL-terminated string in the n bytes at s.
@span(s, n) fn vl_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel MAX_SRC {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

// Split src[s .. e) on blanks into the tokens (more than VL_NTOK is an
// error).
fn vl_split(s: u64, e: u64) -> u64 {
    vl_nt = 0;
    let p = s;
    let it = 0;
    while p < e && p < len && it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        if src[p] == ' ' {
            p = p + 1;
        } else {
            let q = p;
            while q < e && q < len && src[q] != ' ' fuel MAX_SRC {
                q = q + 1;
            }
            if vl_nt >= VL_NTOK {
                exit(5);
            }
            vl_ts[vl_nt] = p;
            vl_tl[vl_nt] = 0;
            if q > p {
                vl_tl[vl_nt] = q - p;
            }
            vl_nt = vl_nt + 1;
            p = q;
        }
    }
    return vl_nt;
}

// The next vector line, split into tokens (vl_line its number): 1, or 0
// at the end of src.
fn vl_next() -> u64 {
    let it = 0;
    while vl_pos < len && it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        let pos = vl_pos;
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        if vl_line < VL_MAXV {
            vl_line = vl_line + 1;
        }
        vl_pos = e + 1;
        if e > pos && src[pos] != '#' {
            vl_split(pos, e);
            return 1;
        }
    }
    return 0;
}

// The first byte of token 0 (the vector's kind).
fn vl_c0() -> u64 {
    if vl_nt == 0 {
        exit(5);
    }
    let s = vl_ts[0];
    if s >= len {
        exit(5);
    }
    return src[s];
}

// The first byte of token k.
fn vl_char(k: u64) -> u64 {
    if k >= vl_nt {
        exit(5);
    }
    let s = vl_ts[k];
    if s >= len {
        exit(5);
    }
    return src[s];
}

// Byte length of token k's hex ("-" is empty), at most VL_TOKCAP.
fn vl_blen(k: u64) -> u64 {
    if k >= vl_nt {
        exit(5);
    }
    let s = vl_ts[k];
    let n = vl_tl[k];
    if n == 1 && s < len {
        if src[s] == '-' {
            return 0;
        }
    }
    let b = n / 2;
    if b <= VL_TOKCAP {
        return b;
    }
    exit(5);
    return 0;
}

// Token k's hex decoded into the cap bytes at dst: its byte length (more
// than cap is an error).
@span(dst, cap) fn vl_hex_to(k: u64, dst: u64, cap: u64) -> u64 {
    let n = vl_blen(k);
    if n > cap {
        exit(5);
    }
    let s = vl_ts[k];
    let i = 0;
    while i < n && i < cap fuel VL_TOKCAP {
        let a = s + 2 * i;
        if a + 1 >= len {
            exit(5);
        }
        store8(dst + i, vl_hx(src[a]) * 16 + vl_hx(src[a + 1]));
        i = i + 1;
    }
    return n;
}

// Token k's slot of vl_tok (VL_TOKCAP bytes), not decoded.
@span(return, VL_TOKCAP) fn vl_slot(k: u64) -> u64 {
    if k >= VL_NTOK {
        exit(5);
    }
    return bufaddr(vl_tok) + k * VL_TOKCAP;
}

// Token k's hex decoded into its slot: the slot's address (vl_blen(k)
// bytes hold the token).
@span(return, VL_TOKCAP) fn vl_bytes(k: u64) -> u64 {
    let a = vl_slot(k);
    vl_hex_to(k, a, VL_TOKCAP);
    return a;
}

// Token k's bytes from j0 on as a decimal number (at most 12 digits).
fn vl_num_from(k: u64, j0: u64) -> u64 {
    if k >= vl_nt {
        exit(5);
    }
    let s = vl_ts[k];
    let n = vl_tl[k];
    let v = 0;
    let j = j0;
    let d = 0;
    while j < n && d < 12 fuel 12 {
        d = d + 1;
        let a = s + j;
        if a >= len || v >= 100000000000 {
            exit(5);
        }
        let c = src[a];
        if c < '0' || c > '9' {
            exit(5);
        }
        v = v * 10 + c - '0';
        j = j + 1;
    }
    return v;
}

// Token k as a decimal number (at most 12 digits).
fn vl_num(k: u64) -> u64 {
    return vl_num_from(k, 0);
}

// 1 when token k is the word "fail".
fn vl_isfail(k: u64) -> u64 {
    if k >= vl_nt {
        exit(5);
    }
    let s = vl_ts[k];
    if vl_tl[k] != 4 || s + 1 >= len {
        return 0;
    }
    return src[s] == 'f' && src[s + 1] == 'a';
}

// 1 when the n bytes at a equal token k's bytes and token k holds exactly
// n bytes.
@span(a, n) fn vl_eq(a: u64, n: u64, k: u64) -> u64 {
    let m = vl_blen(k);
    if m != n {
        return 0;
    }
    let b = vl_bytes(k);
    let i = 0;
    while i < n && i < m fuel VL_TOKCAP {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(a, n) fn vl_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(vl_nib(load8(a + i) >> 4));
        put(vl_nib(load8(a + i)));
        i = i + 1;
    }
    return 0;
}

var vl_m_bad: [u8; 16] = "MISMATCH line ";
var vl_m_got: [u8; 8] = " got ";
var vl_m_vec: [u8; 16] = " vectors";

// Count one vector (good: 1 when it passed); on a failure print its line
// number and the n bytes at a.
@span(a, n) fn vl_check(good: u64, a: u64, n: u64) -> u64 {
    if vl_total < VL_MAXV {
        vl_total = vl_total + 1;
    }
    if good == 1 {
        if vl_ok < VL_MAXV {
            vl_ok = vl_ok + 1;
        }
        return 0;
    }
    vl_puts(bufaddr(vl_m_bad), 16);
    put_num(vl_line);
    vl_puts(bufaddr(vl_m_got), 8);
    vl_puthex(a, n);
    put('\n');
    return 0;
}

// Prints "NAME: ok / total vectors" (s: "NAME: " in the n bytes at s);
// 1 unless there were vectors and all passed.
@span(s, n) fn vl_done(s: u64, n: u64) -> u64 {
    vl_puts(s, n);
    put_num(vl_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(vl_total);
    vl_puts(bufaddr(vl_m_vec), 16);
    put('\n');
    flush();
    if vl_ok != vl_total || vl_total == 0 {
        return 1;
    }
    return 0;
}
