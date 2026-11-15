// JSON in tl0, shared by tl-exec (state tests) and tl-store (vectors,
// genesis). One strict RFC 8259 lexer (js_*) and a node tree over it (j_*).
// Build after rt.tl (it prints with put and reads through rt's src).
//
// ---- lexer (js_*) ----
// Input: stdin into an mmap'd buffer of up to JS_CAP (256 MiB) bytes.
//
// Use: js_init() reads stdin to EOF and loads the first token. js_next()
// moves to the next token and sets js_tok (JS_*), js_t0 (first byte of the
// raw token, the opening quote for a string) and js_s..js_e (the raw bytes;
// for a string, inside the quotes). Value helpers (js_skip_value, js_want)
// take js_tok at a value's first token and leave it at the token after.
// Malformed input is rejected as soon as it is seen: js_fail prints
// "json: error at byte N" on stderr and exits 1. Strict means: no comments,
// no trailing commas, no NaN/Infinity, no leading zeros or '+', control
// bytes below 0x20 must be escaped, strings must be valid UTF-8 (no
// overlongs, no surrogates) and \u escapes may not leave lone surrogates.

const JS_CAP = 268435456;     // input bytes (mmap'd), and decoded-string scratch
const JS_STEPS = 268435457;
const JS_DEPTH = 512;

const JS_EOF = 0;
const JS_LBRACE = 1;
const JS_RBRACE = 2;
const JS_LBRACK = 3;
const JS_RBRACK = 4;
const JS_COLON = 5;
const JS_COMMA = 6;
const JS_STR = 7;
const JS_NUM = 8;
const JS_TRUE = 9;
const JS_FALSE = 10;
const JS_NULL = 11;
const JS_ERR = 12;

var js_in: u64;     // input bytes (mmap'd, JS_CAP)
var js_len: u64;
var js_pos: u64;
var js_tok: u64;
var js_t0: u64;
var js_s: u64;
var js_e: u64;
// 1 when the current string token holds a backslash escape.
var js_esc: u64;
// JS_CAP bytes of mmap'd memory for decoded strings (decoded <= raw length).
var js_scratch: u64;
var js_msg: [u8; 64];

fn js_fail() -> u64 {
    flush();
    let m = 0;
    js_msg[0] = 'j';
    js_msg[1] = 's';
    js_msg[2] = 'o';
    js_msg[3] = 'n';
    js_msg[4] = ':';
    js_msg[5] = ' ';
    js_msg[6] = 'e';
    js_msg[7] = 'r';
    js_msg[8] = 'r';
    js_msg[9] = 'o';
    js_msg[10] = 'r';
    js_msg[11] = ' ';
    js_msg[12] = 'a';
    js_msg[13] = 't';
    js_msg[14] = ' ';
    js_msg[15] = 'b';
    js_msg[16] = 'y';
    js_msg[17] = 't';
    js_msg[18] = 'e';
    js_msg[19] = ' ';
    m = 20;
    let v = js_pos;
    let d = 1;
    while v / d >= 10 fuel 20 {
        d = d * 10;
    }
    while d > 0 fuel 20 {
        js_msg[m] = '0' + (v / d) % 10;
        m = m + 1;
        d = d / 10;
    }
    js_msg[m] = 10;
    write(2, js_msg, 0, m + 1);
    exit(1);
    return 0;
}

// All of stdin into js_in, through rt.tl's src as the read buffer.
fn js_read_all() -> u64 {
    if js_in == 0 {
        js_in = mmap(JS_CAP);
    }
    js_len = 0;
    while 1 fuel JS_STEPS {
        let r = read(0, src, 0, MAX_SRC);
        if r == 0 {
            break;
        }
        if r > MAX_SRC {
            exit(2);
        }
        if r >= JS_CAP - js_len {
            // Full: the input may be longer than the buffer.
            exit(3);
        }
        let p = js_in + js_len;
        let i = 0;
        while i < r fuel MAX_SRC {
            store8(p + i, src[i]);
            i = i + 1;
        }
        js_len = js_len + r;
    }
    return 0;
}

// The byte at i, or 256 past the end.
fn js_at(i: u64) -> u64 {
    if i < js_len {
        return load8(js_in + i);
    }
    return 256;
}

@total fn js_digit(c: u64) -> u64 {
    return c >= '0' && c <= '9';
}

// 0..15 for a hex digit, 16 otherwise.
@total fn js_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

// The 4 hex digits at i as a value, or 65536 if one is not a hex digit.
fn js_hex4(i: u64) -> u64 {
    let v = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let h = js_hexval(js_at(i + k));
        if h == 16 {
            return 65536;
        }
        v = v * 16 + h;
        k = k + 1;
    }
    return v;
}

fn js_cont(i: u64, lo: u64, hi: u64) -> u64 {
    let c = js_at(i);
    return c >= lo && c <= hi;
}

// Length of the well-formed UTF-8 sequence at i (lead byte >= 0x80), or 0.
fn js_utf8_len(i: u64) -> u64 {
    let c = js_at(i);
    if c >= 194 && c <= 223 {
        if js_cont(i + 1, 128, 191) {
            return 2;
        }
        return 0;
    }
    if c >= 224 && c <= 239 {
        let lo = 128;
        let hi = 191;
        if c == 224 {
            lo = 160;
        }
        if c == 237 {
            hi = 159;
        }
        if js_cont(i + 1, lo, hi) && js_cont(i + 2, 128, 191) {
            return 3;
        }
        return 0;
    }
    if c >= 240 && c <= 244 {
        let lo = 128;
        let hi = 191;
        if c == 240 {
            lo = 144;
        }
        if c == 244 {
            hi = 143;
        }
        if js_cont(i + 1, lo, hi) && js_cont(i + 2, 128, 191) && js_cont(i + 3, 128, 191) {
            return 4;
        }
        return 0;
    }
    return 0;
}

fn js_lex_str() -> u64 {
    let i = js_pos + 1;
    js_esc = 0;
    while 1 fuel JS_STEPS {
        let c = js_at(i);
        if c == 256 || c < 32 {
            js_pos = i;
            js_fail();
        }
        if c == 34 {
            break;
        }
        if c == 92 {
            js_esc = 1;
            let e = js_at(i + 1);
            if e == 34 || e == 92 || e == '/' || e == 'b' || e == 'f' || e == 'n' || e == 'r' || e == 't' {
                i = i + 2;
            } else if e == 'u' {
                let u = js_hex4(i + 2);
                if u == 65536 || (u >= 56320 && u <= 57343) {
                    js_pos = i;
                    js_fail();
                }
                if u >= 55296 && u <= 56319 {
                    let w = js_hex4(i + 8);
                    if js_at(i + 6) != 92 || js_at(i + 7) != 'u' || w < 56320 || w > 57343 {
                        js_pos = i;
                        js_fail();
                    }
                    i = i + 12;
                } else {
                    i = i + 6;
                }
            } else {
                js_pos = i;
                js_fail();
            }
        } else if c < 128 {
            i = i + 1;
        } else {
            let n = js_utf8_len(i);
            if n == 0 {
                js_pos = i;
                js_fail();
            }
            i = i + n;
        }
    }
    js_s = js_pos + 1;
    js_e = i;
    js_pos = i + 1;
    js_tok = JS_STR;
    return 0;
}

fn js_lex_num() -> u64 {
    let i = js_pos;
    if js_at(i) == '-' {
        i = i + 1;
    }
    if js_at(i) == '0' {
        i = i + 1;
    } else if js_at(i) >= '1' && js_at(i) <= '9' {
        while js_digit(js_at(i)) fuel JS_STEPS {
            i = i + 1;
        }
    } else {
        js_pos = i;
        js_fail();
    }
    if js_at(i) == '.' {
        i = i + 1;
        if !js_digit(js_at(i)) {
            js_pos = i;
            js_fail();
        }
        while js_digit(js_at(i)) fuel JS_STEPS {
            i = i + 1;
        }
    }
    if js_at(i) == 'e' || js_at(i) == 'E' {
        i = i + 1;
        if js_at(i) == '+' || js_at(i) == '-' {
            i = i + 1;
        }
        if !js_digit(js_at(i)) {
            js_pos = i;
            js_fail();
        }
        while js_digit(js_at(i)) fuel JS_STEPS {
            i = i + 1;
        }
    }
    js_s = js_pos;
    js_e = i;
    js_pos = i;
    js_tok = JS_NUM;
    return 0;
}

// The literal of n (4 or 5) bytes a b c d e at js_pos, as token t.
fn js_lex_lit(t: u64, n: u64, a: u64, b: u64, c: u64, d: u64, e: u64) -> u64 {
    let p = js_pos;
    if js_at(p) != a || js_at(p + 1) != b || js_at(p + 2) != c || js_at(p + 3) != d {
        js_fail();
    }
    if n == 5 && js_at(p + 4) != e {
        js_fail();
    }
    js_s = p;
    js_e = p + n;
    js_pos = p + n;
    js_tok = t;
    return 0;
}

fn js_punct(t: u64) -> u64 {
    js_s = js_pos;
    js_e = js_pos + 1;
    js_pos = js_pos + 1;
    js_tok = t;
    return 0;
}

fn js_next() -> u64 {
    while js_pos < js_len fuel JS_STEPS {
        let w = load8(js_in + js_pos);
        if w != 32 && w != 9 && w != 10 && w != 13 {
            break;
        }
        js_pos = js_pos + 1;
    }
    js_t0 = js_pos;
    if js_pos >= js_len {
        js_s = js_pos;
        js_e = js_pos;
        js_tok = JS_EOF;
        return 0;
    }
    let c = load8(js_in + js_pos);
    if c == '{' {
        return js_punct(JS_LBRACE);
    }
    if c == '}' {
        return js_punct(JS_RBRACE);
    }
    if c == '[' {
        return js_punct(JS_LBRACK);
    }
    if c == ']' {
        return js_punct(JS_RBRACK);
    }
    if c == ':' {
        return js_punct(JS_COLON);
    }
    if c == ',' {
        return js_punct(JS_COMMA);
    }
    if c == 34 {
        return js_lex_str();
    }
    if c == '-' || js_digit(c) {
        return js_lex_num();
    }
    if c == 't' {
        return js_lex_lit(JS_TRUE, 4, 't', 'r', 'u', 'e', 0);
    }
    if c == 'f' {
        return js_lex_lit(JS_FALSE, 5, 'f', 'a', 'l', 's', 'e');
    }
    if c == 'n' {
        return js_lex_lit(JS_NULL, 4, 'n', 'u', 'l', 'l', 0);
    }
    js_tok = JS_ERR;
    js_fail();
    return 0;
}

// Reads stdin and loads the first token.
fn js_init() -> u64 {
    js_read_all();
    if js_scratch == 0 {
        js_scratch = mmap(JS_CAP);
    }
    js_pos = 0;
    js_next();
    return 0;
}

// Re-lexes from byte p (a js_t0 saved earlier).
fn js_seek(p: u64) -> u64 {
    js_pos = p;
    js_next();
    return 0;
}

// Requires token t and moves past it.
fn js_want(t: u64) -> u64 {
    if js_tok != t {
        js_pos = js_t0;
        js_fail();
    }
    js_next();
    return 0;
}

// cp as UTF-8 at dst; returns its length.
fn js_put_utf8(dst: u64, cp: u64) -> u64 {
    if cp < 128 {
        store8(dst, cp);
        return 1;
    }
    if cp < 2048 {
        store8(dst, 192 | (cp >> 6));
        store8(dst + 1, 128 | (cp & 63));
        return 2;
    }
    if cp < 65536 {
        store8(dst, 224 | (cp >> 12));
        store8(dst + 1, 128 | ((cp >> 6) & 63));
        store8(dst + 2, 128 | (cp & 63));
        return 3;
    }
    store8(dst, 240 | (cp >> 18));
    store8(dst + 1, 128 | ((cp >> 12) & 63));
    store8(dst + 2, 128 | ((cp >> 6) & 63));
    store8(dst + 3, 128 | (cp & 63));
    return 4;
}

// Decodes the current string token (already validated by js_lex_str) into
// dst; returns the decoded length in bytes.
fn js_str_decode(dst: u64) -> u64 {
    let i = js_s;
    let n = 0;
    while i < js_e fuel JS_STEPS {
        let c = load8(js_in + i);
        if c != 92 {
            store8(dst + n, c);
            n = n + 1;
            i = i + 1;
        } else {
            let e = load8(js_in + i + 1);
            if e == 'u' {
                let cp = js_hex4(i + 2);
                i = i + 6;
                if cp >= 55296 && cp <= 56319 {
                    let lo = js_hex4(i + 2);
                    i = i + 6;
                    cp = 65536 + ((cp - 55296) << 10) + (lo - 56320);
                }
                n = n + js_put_utf8(dst + n, cp);
            } else {
                let b = e;
                if e == 'b' {
                    b = 8;
                } else if e == 'f' {
                    b = 12;
                } else if e == 'n' {
                    b = 10;
                } else if e == 'r' {
                    b = 13;
                } else if e == 't' {
                    b = 9;
                }
                store8(dst + n, b);
                n = n + 1;
                i = i + 2;
            }
        }
    }
    return n;
}

// Decodes the current string into js_scratch; returns its length.
fn js_str() -> u64 {
    return js_str_decode(js_scratch);
}

// 1 if the current string token decodes to the n (<= 8) bytes packed
// little-endian in w.
fn js_str_is(n: u64, w: u64) -> u64 {
    if js_tok != JS_STR {
        return 0;
    }
    if js_esc == 0 && js_e - js_s != n {
        return 0;
    }
    let m = js_str();
    if m != n {
        return 0;
    }
    let k = 0;
    while k < n fuel 8 {
        if load8(js_scratch + k) != (w >> (8 * k)) & 255 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Packs up to 8 ASCII bytes little-endian, for js_str_is.
@total fn js_w(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64) -> u64 {
    return a | (b << 8) | (c << 16) | (d << 24) | (e << 32) | (f << 40) | (g << 48) | (h << 56);
}

fn js_skip(d: u64) -> u64 {
    if d > JS_DEPTH {
        js_pos = js_t0;
        js_fail();
    }
    let t = js_tok;
    if t == JS_STR || t == JS_NUM || t == JS_TRUE || t == JS_FALSE || t == JS_NULL {
        js_next();
        return 0;
    }
    if t == JS_LBRACK {
        js_next();
        if js_tok == JS_RBRACK {
            js_next();
            return 0;
        }
        while 1 fuel JS_STEPS {
            js_skip(d + 1);
            if js_tok == JS_COMMA {
                js_next();
                continue;
            }
            js_want(JS_RBRACK);
            return 0;
        }
    }
    if t == JS_LBRACE {
        js_next();
        if js_tok == JS_RBRACE {
            js_next();
            return 0;
        }
        while 1 fuel JS_STEPS {
            js_want(JS_STR);
            js_want(JS_COLON);
            js_skip(d + 1);
            if js_tok == JS_COMMA {
                js_next();
                continue;
            }
            js_want(JS_RBRACE);
            return 0;
        }
    }
    js_pos = js_t0;
    js_fail();
    return 0;
}

// Skips the whole value starting at the current token.
fn js_skip_value() -> u64 {
    return js_skip(0);
}

// Requires the end of input after the top-level value.
fn js_end() -> u64 {
    return js_want(JS_EOF);
}

// Prints the raw bytes s..e of the input.
fn js_put_raw(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel JS_STEPS {
        put(load8(js_in + i));
        i = i + 1;
    }
    return 0;
}

@total fn js_put_hex(b: u64) -> u64 {
    let h = b >> 4;
    let l = b & 15;
    if h < 10 {
        put('0' + h);
    } else {
        put('a' + h - 10);
    }
    if l < 10 {
        put('0' + l);
    } else {
        put('a' + l - 10);
    }
    return 0;
}

// Converter helpers (used by store/drivers/*_vec.tl): print byte strings as
// lowercase hex, '-' for the empty string.

// A number below 2^512 as 64 big-endian bytes, for decimal input (RLPTests
// encode 2^256 itself).
const JS_NUMB = 64;
var js_num: [u8; JS_NUMB];

// js_num = the n decimal digits at addr; fails on a non-digit or on a value
// of 2^256 or more.
fn js_dec(addr: u64, n: u64) -> u64 {
    let i = 0;
    while i < JS_NUMB fuel JS_NUMB {
        js_num[i] = 0;
        i = i + 1;
    }
    if n == 0 {
        js_pos = js_t0;
        js_fail();
    }
    let k = 0;
    while k < n fuel JS_STEPS {
        let c = load8(addr + k);
        if !js_digit(c) {
            js_pos = js_t0;
            js_fail();
        }
        let carry = c - '0';
        let j = JS_NUMB;
        while j > 0 fuel JS_NUMB {
            j = j - 1;
            let v = js_num[j] * 10 + carry;
            js_num[j] = v & 255;
            carry = v >> 8;
        }
        if carry != 0 {
            js_pos = js_t0;
            js_fail();
        }
        k = k + 1;
    }
    return 0;
}

// js_num with leading zero bytes dropped, or '-' for zero.
@total fn js_put_num() -> u64 {
    let i = 0;
    while i < JS_NUMB && js_num[i] == 0 fuel JS_NUMB {
        i = i + 1;
    }
    if i == JS_NUMB {
        put('-');
    }
    while i < JS_NUMB fuel JS_NUMB {
        js_put_hex(js_num[i]);
        i = i + 1;
    }
    return 0;
}

// The n bytes at addr as hex, '-' when n is 0.
fn js_put_bytes(addr: u64, n: u64) -> u64 {
    if n == 0 {
        put('-');
    }
    let k = 0;
    while k < n fuel JS_STEPS {
        js_put_hex(load8(addr + k));
        k = k + 1;
    }
    return 0;
}

// Checks that the n bytes at addr are hex digits.
fn js_check_hex(addr: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel JS_STEPS {
        if js_hexval(load8(addr + k)) == 16 {
            js_pos = js_t0;
            js_fail();
        }
        k = k + 1;
    }
    return 0;
}

// Prints the n hex digits at addr in lowercase; with pad > 0, left-padded
// with zeros to pad digits (failing if longer, after dropping leading
// zeros); with min = 1, leading zero bytes dropped. An odd count gets a
// leading 0. Prints '-' for an empty result.
fn js_put_hexdigits(addr: u64, n: u64, pad: u64, min: u64) -> u64 {
    js_check_hex(addr, n);
    let a = addr;
    let m = n;
    if pad > 0 || min == 1 {
        while m > 0 && load8(a) == '0' fuel JS_STEPS {
            a = a + 1;
            m = m - 1;
        }
    }
    if pad > 0 {
        if m > pad {
            js_pos = js_t0;
            js_fail();
        }
        let z = pad - m;
        while z > 0 fuel JS_STEPS {
            put('0');
            z = z - 1;
        }
    } else if m == 0 {
        put('-');
        return 0;
    } else if m % 2 == 1 {
        put('0');
    }
    let k = 0;
    while k < m fuel JS_STEPS {
        let h = js_hexval(load8(a + k));
        if h < 10 {
            put('0' + h);
        } else {
            put('a' + h - 10);
        }
        k = k + 1;
    }
    return 0;
}

// 1 if the decoded string at js_scratch (length n) starts with 0x or 0X.
fn js_has_0x(n: u64) -> u64 {
    return n >= 2 && load8(js_scratch) == '0' && (load8(js_scratch + 1) == 'x' || load8(js_scratch + 1) == 'X');
}

// The current string token as bytes in hex: a 0x-prefixed string is hex
// (odd length left-padded), any other string is its own bytes.
fn js_put_data() -> u64 {
    if js_tok != JS_STR {
        js_pos = js_t0;
        js_fail();
    }
    let n = js_str();
    if js_has_0x(n) {
        return js_put_hexdigits(js_scratch + 2, n - 2, 0, 0);
    }
    return js_put_bytes(js_scratch, n);
}

// The current string token as hex digits (0x optional), left-padded to pad
// digits (pad > 0) or minimal (pad = 0).
fn js_put_hexfield(pad: u64) -> u64 {
    if js_tok != JS_STR {
        js_pos = js_t0;
        js_fail();
    }
    let n = js_str();
    if js_has_0x(n) {
        return js_put_hexdigits(js_scratch + 2, n - 2, pad, 1);
    }
    return js_put_hexdigits(js_scratch, n, pad, 1);
}

// Copies the raw bytes of the current token into js_scratch; returns n.
fn js_raw_to_scratch() -> u64 {
    let k = 0;
    while js_s + k < js_e fuel JS_STEPS {
        store8(js_scratch + k, load8(js_in + js_s + k));
        k = k + 1;
    }
    return js_e - js_s;
}

// A quantity (a JSON integer, a "0x" hex string or a decimal string; skip
// leading chars with off, e.g. 1 for RLPTests' "#123") as minimal
// big-endian hex, '-' for zero.
fn js_put_quantity(off: u64) -> u64 {
    if js_tok == JS_NUM {
        let n = js_raw_to_scratch();
        js_dec(js_scratch, n);
        return js_put_num();
    }
    if js_tok != JS_STR {
        js_pos = js_t0;
        js_fail();
    }
    let n = js_str();
    if n < off {
        js_pos = js_t0;
        js_fail();
    }
    if js_has_0x(n) {
        return js_put_hexdigits(js_scratch + 2, n - 2, 0, 1);
    }
    js_dec(js_scratch + off, n - off);
    return js_put_num();
}

// The current string token as hex digits (0x optional) kept whole: no
// leading bytes dropped, an odd count left-padded, '-' when empty.
fn js_put_hexstr() -> u64 {
    if js_tok != JS_STR {
        js_pos = js_t0;
        js_fail();
    }
    let n = js_str();
    if js_has_0x(n) {
        return js_put_hexdigits(js_scratch + 2, n - 2, 0, 0);
    }
    return js_put_hexdigits(js_scratch, n, 0, 0);
}

// The current string token decoded, as text.
fn js_put_text() -> u64 {
    let n = js_str();
    let k = 0;
    while k < n fuel JS_STEPS {
        put(load8(js_scratch + k));
        k = k + 1;
    }
    return 0;
}

const JS_NONE = 18446744073709551615;

// ---- tree (j_*) ----
// j_read_stdin() reads all of stdin (js_read_all), j_parse() lexes it with
// js_next (strict: malformed input is a js_fail, "json: error at byte N",
// exit 1) into a node table and returns the root node. Node 0 is "none", so a
// lookup that finds nothing returns 0. Every node is 4 words in the arena:
//   kind (J_x), a, b, c
//   J_OBJ: a = pair count, b = children (2 words per pair: key node, value node)
//   J_ARR: a = element count, b = children (1 word per element)
//   J_STR: a, b = input offsets of the bytes between the quotes (escapes are
//          kept as written: the test files hold none in the fields we read),
//          c = cached j_hex_bytes buffer (0 until first asked)
//   J_NUM: a, b = input offsets of the number's text
//   J_TRUE, J_FALSE, J_NULL: no payload
// Keys are matched against byte buffers: j_get_buf(obj, buf, n), or a
// registered name: j_name_add(buf, n) -> k once, then j_get(obj, k).
// Table overflow prints "error json <what> at <offset>" and exits 2; a
// non-hex string where hex is wanted prints "error hex ..." and exits 2.

const J_OBJ = 1;
const J_ARR = 2;
const J_STR = 3;
const J_NUM = 4;
const J_TRUE = 5;
const J_FALSE = 6;
const J_NULL = 7;

const J_STEPS = 268435456;       // fuel for loops over the input
const J_NODE_CAP = 16777216;     // nodes
const J_STACK_CAP = 16777216;    // child ids pending in open containers
const J_DEPTH = 512;
const J_NAMES = 256;

var j_in: u64;      // input bytes (js_in once read)
var j_n: u64;       // input length
var j_nodes: u64;   // node table (address)
@capacity(J_NODE_CAP, fatal) var j_count: u64;
var j_stk: u64;     // pending child ids (address)
@capacity(J_STACK_CAP, fatal) var j_sp: u64;
var j_kaddr: [u64; J_NAMES];
var j_klen: [u64; J_NAMES];
var j_nk: u64;
var j_msgs: [u8; 256] = "unexpected end|unexpected byte|bad string|bad number|bad literal|too deep|too many nodes|input too large|read failed|trailing bytes|not hex|too long|not a node";

const JE_EOF = 0;
const JE_BYTE = 1;
const JE_STRING = 2;
const JE_NUMBER = 3;
const JE_LITERAL = 4;
const JE_DEEP = 5;
const JE_NODES = 6;
const JE_LARGE = 7;
const JE_READ = 8;
const JE_TRAILING = 9;
const JE_HEX = 10;
const JE_LONG = 11;
const JE_NODE = 12;

// The k-th '|'-separated message of j_msgs.
fn j_put_msg(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 256 fuel 300 {
        let c = j_msgs[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            n = n + 1;
        } else if n == k {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn j_fail(what: u64, at: u64) -> u64 {
    put('e'); put('r'); put('r'); put('o'); put('r'); put(' ');
    if what == JE_HEX || what == JE_LONG {
        put('h'); put('e'); put('x');
    } else {
        put('j'); put('s'); put('o'); put('n');
    }
    put(' ');
    j_put_msg(what);
    put(' '); put('a'); put('t'); put(' ');
    put_num(at);
    put('\n');
    flush();
    exit(2);
    return 0;
}

fn j_init() -> u64 {
    j_nodes = mmap(J_NODE_CAP * 32);
    j_stk = mmap(J_STACK_CAP * 8);
    j_count = 1;
    j_sp = 0;
    j_nk = 0;
    return 0;
}

// All of stdin, read by the lexer (js_read_all).
fn j_read_stdin() -> u64 {
    js_read_all();
    j_in = js_in;
    j_n = js_len;
    return 0;
}

fn j_new(kind: u64, a: u64, b: u64) -> u64 {
    if j_count == J_NODE_CAP {
        j_fail(JE_NODES, js_pos);
    }
    let id = j_count;
    let p = j_nodes + id * 32;
    store64(p, kind);
    store64(p + 8, a);
    store64(p + 16, b);
    store64(p + 24, 0);
    j_count = j_count + 1;
    return id;
}

fn j_push(id: u64) -> u64 {
    if j_sp == J_STACK_CAP {
        j_fail(JE_NODES, js_pos);
    }
    store64(j_stk + j_sp * 8, id);
    j_sp = j_sp + 1;
    return 0;
}

// Pops the ids pushed since base into a fresh arena array.
fn j_pop_to(base: u64) -> u64 {
    if base > j_sp {
        j_fail(JE_NODES, js_pos);
    }
    let n = j_sp - base;
    let arr = arena_alloc(n * 8 + 8);
    let i = 0;
    while i < n fuel J_STACK_CAP {
        store64(arr + i * 8, load64(j_stk + (base + i) * 8));
        i = i + 1;
    }
    j_sp = base;
    return arr;
}

// The value at the lexer's current token (js_tok); leaves the lexer at the
// token after it. Strings keep their raw bytes (escapes as written).
fn j_value(depth: u64) -> u64 {
    if depth > J_DEPTH {
        j_fail(JE_DEEP, js_t0);
    }
    let t = js_tok;
    let id = 0;
    if t == JS_STR {
        id = j_new(J_STR, js_s, js_e);
    } else if t == JS_NUM {
        id = j_new(J_NUM, js_s, js_e);
    } else if t == JS_TRUE {
        id = j_new(J_TRUE, 0, 0);
    } else if t == JS_FALSE {
        id = j_new(J_FALSE, 0, 0);
    } else if t == JS_NULL {
        id = j_new(J_NULL, 0, 0);
    }
    if id != 0 {
        js_next();
        return id;
    }
    if t != JS_LBRACE && t != JS_LBRACK {
        js_pos = js_t0;
        js_fail();
    }
    let kind = J_OBJ;
    let close = JS_RBRACE;
    if t == JS_LBRACK {
        kind = J_ARR;
        close = JS_RBRACK;
    }
    js_next();
    let base = j_sp;
    if js_tok == close {
        js_next();
    } else {
        while 1 fuel J_STEPS {
            if kind == J_OBJ {
                if js_tok != JS_STR {
                    js_pos = js_t0;
                    js_fail();
                }
                j_push(j_new(J_STR, js_s, js_e));
                js_next();
                js_want(JS_COLON);
            }
            j_push(j_value(depth + 1));
            if js_tok == JS_COMMA {
                js_next();
            } else {
                js_want(close);
                break;
            }
        }
    }
    let n = j_sp - base;
    let arr = j_pop_to(base);
    if kind == J_OBJ {
        n = n / 2;
    }
    return j_new(kind, n, arr);
}

// Parses all of the input (j_read_stdin first); returns the root node.
fn j_parse() -> u64 {
    if js_scratch == 0 {
        js_scratch = mmap(JS_CAP);
    }
    js_pos = 0;
    js_next();
    let root = j_value(0);
    js_end();
    return root;
}

@trusted("node-table address; halts through j_fail on an id outside the table") fn j_node(n: u64) -> u64 {
    if n == 0 || n >= j_count {
        j_fail(JE_NODE, n);
    }
    return j_nodes + n * 32;
}

@trusted("raw node-table load of a node id j_node checks") fn j_kind(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return load64(j_node(n));
}

// Elements of an array, pairs of an object, bytes of a string; else 0.
@trusted("raw node-table load of a node id j_node checks") fn j_len(n: u64) -> u64 {
    let k = j_kind(n);
    if k == J_OBJ || k == J_ARR {
        return load64(j_node(n) + 8);
    }
    if k == J_STR {
        let p = j_node(n);
        return load64(p + 16) - load64(p + 8);
    }
    return 0;
}

@trusted("raw node-table load of a node id j_node checks") fn j_at(arr: u64, i: u64) -> u64 {
    if j_kind(arr) != J_ARR || i >= j_len(arr) {
        return 0;
    }
    return load64(load64(j_node(arr) + 16) + i * 8);
}

@trusted("raw node-table load of a node id j_node checks") fn j_key(obj: u64, i: u64) -> u64 {
    if j_kind(obj) != J_OBJ || i >= j_len(obj) {
        return 0;
    }
    return load64(load64(j_node(obj) + 16) + i * 16);
}

@trusted("raw node-table load of a node id j_node checks") fn j_val(obj: u64, i: u64) -> u64 {
    if j_kind(obj) != J_OBJ || i >= j_len(obj) {
        return 0;
    }
    return load64(load64(j_node(obj) + 16) + i * 16 + 8);
}

// Input offset of a string's (or number's) first byte.
@trusted("raw node-table load of a node id j_node checks") fn j_start(n: u64) -> u64 {
    return load64(j_node(n) + 8);
}

// 1 when string node s holds exactly buf[0..n].
@trusted("raw compare of a string node with buf[0..n]") fn j_str_eq(s: u64, buf: u64, n: u64) -> u64 {
    if j_kind(s) != J_STR || j_len(s) != n {
        return 0;
    }
    let p = j_in + j_start(s);
    let i = 0;
    while i < n fuel J_STEPS {
        if load8(p + i) != load8(buf + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total fn j_get_buf(obj: u64, buf: u64, n: u64) -> u64 {
    if j_kind(obj) != J_OBJ {
        return 0;
    }
    let m = j_len(obj);
    if m > J_STEPS {
        return 0;
    }
    let i = 0;
    while i < m fuel J_STEPS {
        if j_str_eq(j_key(obj, i), buf, n) {
            return j_val(obj, i);
        }
        i = i + 1;
    }
    return 0;
}

// Registers buf[0..n] as a key name; returns its id for j_get.
fn j_name_add(buf: u64, n: u64) -> u64 {
    let k = j_nk;
    j_kaddr[k] = buf;
    j_klen[k] = n;
    j_nk = j_nk + 1;
    return k;
}

@total fn j_get(obj: u64, k: u64) -> u64 {
    if k >= J_NAMES {
        return 0;
    }
    return j_get_buf(obj, j_kaddr[k], j_klen[k]);
}

// 1 when string node s equals registered name k.
@total fn j_is(s: u64, k: u64) -> u64 {
    if k >= J_NAMES {
        return 0;
    }
    return j_str_eq(s, j_kaddr[k], j_klen[k]);
}

// Decimal value of a non-negative integer number node.
fn j_num(n: u64) -> u64 {
    if j_kind(n) != J_NUM {
        j_fail(JE_NUMBER, n);
    }
    let p = j_node(n);
    let i = load64(p + 8);
    let e = load64(p + 16);
    let v = 0;
    while i < e fuel 32 {
        let c = load8(j_in + i);
        if c < '0' || c > '9' {
            j_fail(JE_NUMBER, i);
        }
        v = v * 10 + (c - '0');
        i = i + 1;
    }
    return v;
}

@total fn j_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

// Number of hex digits of a "0x.." string node (fails on anything else).
@trusted("raw loads of a string node's bytes, inside the input") fn j_hex_digits(n: u64) -> u64 {
    if j_kind(n) != J_STR {
        j_fail(JE_HEX, n);
    }
    let l = j_len(n);
    let p = j_in + j_start(n);
    if l < 2 || load8(p) != '0' || (load8(p + 1) != 'x' && load8(p + 1) != 'X') {
        j_fail(JE_HEX, j_start(n));
    }
    let i = 2;
    while i < l fuel J_STEPS {
        if j_hexval(load8(p + i)) == 16 {
            j_fail(JE_HEX, j_start(n) + i);
        }
        i = i + 1;
    }
    return l - 2;
}

// The "0x.." string node as a WORD at w (at most 64 digits, any count).
@trusted("raw stores of a 32-byte word cell from at most 64 hex digits") fn j_hex_word(n: u64, w: u64) -> u64 {
    let d = j_hex_digits(n);
    if d > 64 {
        j_fail(JE_LONG, j_start(n));
    }
    store64(w, 0);
    store64(w + 8, 0);
    store64(w + 16, 0);
    store64(w + 24, 0);
    let p = j_in + j_start(n) + 2;
    let k = 0;
    while k < d fuel 64 {
        // digit k from the right: limb k / 16, nibble k % 16.
        let v = j_hexval(load8(p + d - 1 - k));
        let a = w + (k / 16) * 8;
        store64(a, load64(a) | (v << ((k % 16) * 4)));
        k = k + 1;
    }
    return 0;
}

// The "0x.." node as a u64 (fails above 16 significant digits).
fn j_hex_u64(n: u64) -> u64 {
    let d = j_hex_digits(n);
    let p = j_in + j_start(n) + 2;
    let v = 0;
    let i = 0;
    while i < d fuel J_STEPS {
        if v >> 60 != 0 {
            j_fail(JE_LONG, j_start(n));
        }
        v = (v << 4) | j_hexval(load8(p + i));
        i = i + 1;
    }
    return v;
}

// Byte length of a "0x.." node's bytes (an odd digit count gets a leading 0).
@total fn j_hex_len(n: u64) -> u64 {
    return wadd(j_hex_digits(n), 1) / 2;
}

// The "0x.." node's bytes in an arena buffer of j_hex_len(n) bytes, decoded
// once and cached in the node.
@trusted("decodes into an arena buffer of j_hex_len bytes; raw loads of the node's digits") fn j_hex_bytes(n: u64) -> u64 {
    let d = j_hex_digits(n);
    let p = j_node(n);
    let c = load64(p + 24);
    if c != 0 {
        return c;
    }
    let m = (d + 1) / 2;
    let buf = arena_alloc(m + 8);
    let s = j_in + j_start(n) + 2;
    let i = 0;
    let o = 0;
    if d % 2 == 1 {
        store8(buf, j_hexval(load8(s)));
        i = 1;
        o = 1;
    }
    while i < d fuel J_STEPS {
        store8(buf + o, j_hexval(load8(s + i)) * 16 + j_hexval(load8(s + i + 1)));
        i = i + 2;
        o = o + 1;
    }
    store64(p + 24, buf);
    return buf;
}

// Prints string node s's bytes.
fn j_put_str(s: u64) -> u64 {
    let p = j_in + j_start(s);
    let l = j_len(s);
    let i = 0;
    while i < l fuel J_STEPS {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}
@legacy;
