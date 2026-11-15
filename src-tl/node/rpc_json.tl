// JSON for the node's Ethereum JSON-RPC (node/rpc.tl): a response writer
// (rj_*) and a tolerant request reader (rq_*). Nothing here exits on bad
// input: a malformed request gets a JSON-RPC error, never a dead node.
// Keys and literals are NUL-terminated global arrays ("var k: [u8; 8] =
// "hash";", passed by name).

const RJ_CAP = 67108864;        // one response (a batch included)

var rj: u64;                    // mmap RJ_CAP
var rj_n: u64;
var rj_need: u64;               // the next element of the open container needs a comma
var rj_afterkey: u64;           // a key was written; its value follows
var rj_full: u64;               // the response outgrew RJ_CAP (dropped, error sent)

var rj_buf: u64;                // the first buffer (rpc_writer swaps rj)

@total @once fn rj_buf_once() -> u64 {
    if rj_buf == 0 {
        rj_buf = nd_mmap(RJ_CAP);
    }
    return 0;
}

@total fn rj_init() -> u64 {
    if rj == 0 {
        rj_buf_once();
        rj = rj_buf;
    }
    rj_n = 0;
    rj_need = 0;
    rj_afterkey = 0;
    rj_full = 0;
    return 0;
}

@trusted("raw store into rj, guarded by rj_n < RJ_CAP - 16") fn rj_b(c: u64) -> u64 {
    if rj_n >= RJ_CAP - 16 {
        rj_full = 1;
        return 0;
    }
    store8(rj + rj_n, c);
    rj_n = rj_n + 1;
    return 0;
}

fn rj_raw(a: u64, n: u64) -> u64 {
    if rj_n + n >= RJ_CAP - 16 {
        rj_full = 1;
        return 0;
    }
    mem_copy(rj + rj_n, a, n);
    rj_n = rj_n + n;
    return 0;
}

// A NUL-terminated literal, raw.
@trusted("raw loads of a NUL-terminated literal in the program image") fn rj_lit(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        rj_b(load8(s + i));
        i = i + 1;
    }
    return 0;
}

// Before a value: the comma between elements (not after a key).
@total fn rj_pre() -> u64 {
    if rj_afterkey == 1 {
        rj_afterkey = 0;
    } else if rj_need == 1 {
        rj_b(',');
    }
    rj_need = 1;
    return 0;
}

@total fn rj_obj() -> u64 {
    rj_pre();
    rj_b('{');
    rj_need = 0;
    return 0;
}

@total fn rj_end_obj() -> u64 {
    rj_b('}');
    rj_need = 1;
    rj_afterkey = 0;
    return 0;
}

@total fn rj_arr() -> u64 {
    rj_pre();
    rj_b('[');
    rj_need = 0;
    return 0;
}

@total fn rj_end_arr() -> u64 {
    rj_b(']');
    rj_need = 1;
    rj_afterkey = 0;
    return 0;
}

// "k": (k a NUL-terminated literal).
@total fn rj_key(k: u64) -> u64 {
    if rj_need == 1 {
        rj_b(',');
    }
    rj_b('"');
    rj_lit(k);
    rj_b('"');
    rj_b(':');
    rj_afterkey = 1;
    rj_need = 1;
    return 0;
}

@total @pre(d <= 15) fn rj_nib(d: u64) -> u64 {
    if d < 10 {
        return rj_b('0' + d);
    }
    return rj_b('a' + d - 10);
}

// "0x" + the n bytes at a, as data (every byte, leading zeros kept).
fn rj_hex(a: u64, n: u64) -> u64 {
    rj_pre();
    if rj_n + 2 * n + 4 >= RJ_CAP - 16 {
        rj_full = 1;
        return 0;
    }
    store8(rj + rj_n, '"');
    store8(rj + rj_n + 1, '0');
    store8(rj + rj_n + 2, 'x');
    let p = rj + rj_n + 3;
    let i = 0;
    while i < n fuel 268435456 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 {
            store8(p, '0' + h);
        } else {
            store8(p, 'a' + h - 10);
        }
        if l < 10 {
            store8(p + 1, '0' + l);
        } else {
            store8(p + 1, 'a' + l - 10);
        }
        p = p + 2;
        i = i + 1;
    }
    store8(p, '"');
    rj_n = rj_n + 2 * n + 4;
    return 0;
}

// A quantity from big-endian bytes: "0x" + hex without leading zeros, "0x0"
// for zero.
@span(a, n) @pre(n <= 4096) fn rj_qty_be(a: u64, n: u64) -> u64 {
    rj_pre();
    rj_b('"');
    rj_b('0');
    rj_b('x');
    let i = 0;
    while i < n && load8(a + i) == 0 fuel 4096 {
        i = i + 1;
    }
    if i >= n {
        rj_b('0'); // i == n
    } else {
        let b = load8(a + i);
        if b >= 16 {
            rj_nib(b >> 4);
        }
        rj_nib(b & 15);
        i = i + 1;
        while i < n fuel 4096 {
            b = load8(a + i);
            rj_nib(b >> 4);
            rj_nib(b & 15);
            i = i + 1;
        }
    }
    rj_b('"');
    return 0;
}

var rj_w8: [u8; 8];
fn rj_qty(v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        rj_w8[i] = (v >> (56 - 8 * i)) & 255;
        i = i + 1;
    }
    return rj_qty_be(rj_w8, 8);
}

// A decimal number (unquoted).
var rj_dd: [u8; 24];
fn rj_num(v: u64) -> u64 {
    rj_pre();
    let k = 0;
    if v == 0 {
        return rj_b('0');
    }
    while v > 0 && k < 24 fuel 24 {
        rj_dd[k] = '0' + v % 10;
        v = v / 10;
        k = k + 1;
    }
    while k > 0 fuel 24 {
        k = k - 1;
        if k < 24 {
            rj_b(rj_dd[k]);
        }
    }
    return 0;
}

var rj_lnull: [u8; 8] = "null";
var rj_ltrue: [u8; 8] = "true";
var rj_lfalse: [u8; 8] = "false";

@total fn rj_null() -> u64 {
    rj_pre();
    return rj_lit(rj_lnull);
}

@total fn rj_bool(v: u64) -> u64 {
    rj_pre();
    if v != 0 {
        return rj_lit(rj_ltrue);
    }
    return rj_lit(rj_lfalse);
}

// A string value of raw bytes (escaping '"', '\' and control bytes).
@total @span(a, n) @pre(n <= 268435456) fn rj_str(a: u64, n: u64) -> u64 {
    rj_pre();
    rj_b('"');
    let i = 0;
    while i < n fuel 268435456 {
        let c = load8(a + i);
        if c == '"' || c == 92 {
            rj_b(92);
            rj_b(c);
        } else if c < 32 {
            rj_b(92);
            rj_b('u');
            rj_b('0');
            rj_b('0');
            rj_nib(c >> 4);
            rj_nib(c & 15);
        } else {
            rj_b(c);
        }
        i = i + 1;
    }
    rj_b('"');
    return 0;
}

// A string value from a NUL-terminated literal.
@total fn rj_strz(s: u64) -> u64 {
    rj_pre();
    rj_b('"');
    rj_lit(s);
    rj_b('"');
    return 0;
}

// A raw JSON value copied as is (an id).
fn rj_json(a: u64, n: u64) -> u64 {
    rj_pre();
    return rj_raw(a, n);
}

// ---- request reader -------------------------------------------------------
// rq_skip(p, e) -> the end of the JSON value at p (after whitespace), or 0
// when it is malformed or runs past e. rq_ws skips whitespace.

fn rq_ws(p: u64, e: u64) -> u64 {
    while p < e fuel 268435456 {
        let c = load8(p);
        if c != ' ' && c != 9 && c != 10 && c != 13 {
            return p;
        }
        p = p + 1;
    }
    return p;
}

fn rq_str_end(p: u64, e: u64) -> u64 {
    // p at the opening quote
    p = p + 1;
    while p < e fuel 268435456 {
        let c = load8(p);
        if c == '"' {
            return p + 1;
        }
        if c == 92 {
            p = p + 1;
        }
        p = p + 1;
    }
    return 0;
}

// Containers by a depth counter over strings (no recursion).
fn rq_skip(p: u64, e: u64) -> u64 {
    p = rq_ws(p, e);
    if p >= e {
        return 0;
    }
    let c = load8(p);
    if c == '"' {
        return rq_str_end(p, e);
    }
    if c == '{' || c == '[' {
        let d = 0;
        while p < e fuel 268435456 {
            c = load8(p);
            if c == '"' {
                p = rq_str_end(p, e);
                if p == 0 {
                    return 0;
                }
                continue;
            }
            if c == '{' || c == '[' {
                d = d + 1;
                if d > 64 {
                    return 0;
                }
            } else if c == '}' || c == ']' {
                if d == 0 {
                    return 0;
                }
                d = d - 1;
                if d == 0 {
                    return p + 1;
                }
            }
            p = p + 1;
        }
        return 0;
    }
    if c == '}' || c == ']' || c == ',' || c == ':' {
        return 0;
    }
    // number, true, false, null
    let q = p;
    while q < e fuel 268435456 {
        c = load8(q);
        if c == ',' || c == '}' || c == ']' || c == ' ' || c == 9 || c == 10 || c == 13 {
            break;
        }
        q = q + 1;
    }
    if q == p {
        return 0;
    }
    return q;
}

// Whether the span a..a+n equals the NUL-terminated literal s.
fn rq_eq(a: u64, n: u64, s: u64) -> u64 {
    let i = 0;
    while i < n fuel 65536 {
        if load8(s + i) != load8(a + i) {
            return 0;
        }
        i = i + 1;
    }
    return load8(s + n) == 0;
}

// In the object spanning o..oe, the value of key k (a literal): sets
// rq_vo/rq_vn (the raw value span; for a string, quotes included) and
// returns 1, or 0 when absent or malformed.
var rq_vo: u64;
var rq_vn: u64;
fn rq_get(o: u64, oe: u64, k: u64) -> u64 {
    let p = rq_ws(o, oe);
    if p >= oe || load8(p) != '{' {
        return 0;
    }
    p = rq_ws(p + 1, oe);
    if p < oe && load8(p) == '}' {
        return 0;
    }
    while p < oe fuel 65536 {
        p = rq_ws(p, oe);
        if p >= oe || load8(p) != '"' {
            return 0;
        }
        let ke = rq_str_end(p, oe);
        if ke == 0 {
            return 0;
        }
        let hit = rq_eq(p + 1, ke - p - 2, k);
        p = rq_ws(ke, oe);
        if p >= oe || load8(p) != ':' {
            return 0;
        }
        let vs = rq_ws(p + 1, oe);
        let ve = rq_skip(vs, oe);
        if ve == 0 {
            return 0;
        }
        if hit == 1 {
            rq_vo = vs;
            rq_vn = ve - vs;
            return 1;
        }
        p = rq_ws(ve, oe);
        if p >= oe || load8(p) != ',' {
            return 0;
        }
        p = p + 1;
    }
    return 0;
}

// The elements of the array spanning a..ae into rq_eo/rq_en (the first 64);
// returns the count, or 0xffffffff when malformed.
var rq_eo: [u64; 64];
var rq_en: [u64; 64];
fn rq_elems(a: u64, ae: u64) -> u64 {
    let p = rq_ws(a, ae);
    if p >= ae || load8(p) != '[' {
        return 4294967295;
    }
    p = rq_ws(p + 1, ae);
    if p < ae && load8(p) == ']' {
        return 0;
    }
    let n = 0;
    while p < ae fuel 1048576 {
        let vs = rq_ws(p, ae);
        let ve = rq_skip(vs, ae);
        if ve == 0 {
            return 4294967295;
        }
        if n < 64 {
            rq_eo[n] = vs;
            rq_en[n] = ve - vs;
        }
        n = n + 1;
        p = rq_ws(ve, ae);
        if p >= ae {
            return 4294967295;
        }
        if load8(p) == ']' {
            return n;
        }
        if load8(p) != ',' {
            return 4294967295;
        }
        p = p + 1;
    }
    return 4294967295;
}

// A JSON string "0x<hex>" at a..a+n as bytes into dst (at most max bytes,
// an odd digit count left-padded); returns the byte count, or 0xffffffff
// when it is not such a string or too long. rq_hex_digits: its digit count.
var rq_hex_digits: u64;
@span(a, n, dst, max) @pre(n <= 268435456) fn rq_hex(a: u64, n: u64, dst: u64, max: u64) -> u64 {
    if n < 4 {
        return 4294967295;
    }
    let last = n - 1;
    if load8(a) != '"' || load8(a + last) != '"' || load8(a + 1) != '0' {
        return 4294967295;
    }
    if load8(a + 2) != 'x' && load8(a + 2) != 'X' {
        return 4294967295;
    }
    let d = n - 4;
    rq_hex_digits = d;
    let nb = (d + 1) / 2;
    if nb > max {
        return 4294967295;
    }
    let p = a + 3;
    let i = 0;
    let o = 0;
    if d % 2 == 1 {
        let v = hex_val(load8(p));
        if v > 15 || max == 0 {
            return 4294967295;
        }
        store8(dst, v);
        i = 1;
        o = 1;
    }
    while i < d fuel 268435456 {
        // never taken: i and d have the same parity, and o < nb <= max
        if i + 5 >= n {
            return 4294967295; // i + 1 >= d
        }
        if o >= max {
            return 4294967295;
        }
        let j = i + 3;
        let j2 = i + 4;
        if j >= n || j2 >= n {
            return 4294967295; // never: i + 5 < n here
        }
        let h = hex_val(load8(a + j));
        let l = hex_val(load8(a + j2));
        if h > 15 || l > 15 {
            return 4294967295;
        }
        store8(dst + o, h * 16 + l);
        o = o + 1;
        i = i + 2;
    }
    return nb;
}

// A quantity "0x.." into a u64; rq_bad = 1 when malformed or above 2^64-1.
var rq_bad: u64;
var rq_qb: [u8; 40];
@span(a, n) @pre(n <= 268435456) fn rq_qty(a: u64, n: u64) -> u64 {
    rq_bad = 0;
    let nb = rq_hex(a, n, bufaddr(rq_qb), 32);
    if nb == 4294967295 || rq_hex_digits == 0 {
        rq_bad = 1;
        return 0;
    }
    let v = 0;
    let i = 0;
    while i < nb && i < 32 fuel 32 {
        if nb - i > 8 && rq_qb[i] != 0 {
            rq_bad = 1;
            return 0;
        }
        v = (v << 8) | rq_qb[i];
        i = i + 1;
    }
    return v;
}

// A quantity "0x.." as a 32-byte big-endian word at dst; 1 when malformed.
@span(a, n, dst, 32) @pre(n <= 268435456) fn rq_word(a: u64, n: u64, dst: u64) -> u64 {
    let nb = rq_hex(a, n, bufaddr(rq_qb), 32);
    if nb == 4294967295 || rq_hex_digits == 0 || rq_hex_digits > 64 {
        return 1;
    }
    if nb > 32 {
        return 1; // never: rq_hex returns at most its max
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, 0);
        i = i + 1;
    }
    mem_copy(dst + (32 - nb), bufaddr(rq_qb), nb);
    return 0;
}

// Whether the raw value a..a+n is the JSON string of the literal s.
fn rq_is_str(a: u64, n: u64, s: u64) -> u64 {
    if n < 2 || load8(a) != '"' || load8(a + n - 1) != '"' {
        return 0;
    }
    return rq_eq(a + 1, n - 2, s);
}
@legacy;
