// fuzz target json: lib/json.tl (the strict RFC 8259 lexer js_* and node
// tree j_*) against node/rpc_json.tl (the node's response writer rj_* and
// tolerant request reader rq_*).
//
// lib/json rejects by exiting (js_fail: exit 1, j_fail: exit 2), so the
// harness parses the input first (a rejection ends the run with exit 1,
// not a finding) and runs every later step, including the re-parses that
// must accept, in a forked child: the parent turns the child's exit into
// fz_fail (code by the phase it was in, kept in a shared page) or re-raises
// its signal (a trap in the code under test stays a crash).
//
// Input: byte 0 >= 0xf8 selects generation mode; otherwise the whole input
// is one JSON text.
//   text mode: j_parse(input) -> tree T1; then in the child:
//     serialize T1 compactly (raw tokens) to B1, j_parse(B1) -> T2 must
//     accept and equal T1; serialize T2 -> B2 == B1 (canonical); rq_skip of
//     every node in B1 lands on its end, rq_elems / rq_get find every array
//     element and every object key's first value (nodes nested at most 64
//     deep, rq's limit), rq_str_end every string's end; 0x strings decode
//     the same through rq_hex / rq_word / rq_qty and j_hex_bytes /
//     j_hex_word / j_hex_u64; every string decoded by js_str, written by
//     rj_str and re-parsed decodes to the same bytes. Also rq_skip over the
//     raw input ends where the top-level value ends.
//   generation mode: the input describes a value written with rj_*
//     (objects, arrays, quantities, hex data, strings with escapes, numbers,
//     literals, deep nesting); j_parse must accept it, every leaf must read
//     back as written (j_hex_u64 / rq_qty, j_hex_bytes / rq_hex, js_str,
//     j_num, rq_word), then the text-mode checks run on it.
//
// fz_fail codes:
//   1  rq_skip(input) does not end where the strict parse's top value ends
//   3  child: serialization of an accepted tree rejected by j_parse (phase 2)
//   4  child: j_fail (table / hex error, exit 2) in any phase
//   5  T2 != T1
//   6  serialize(T2) != serialize(T1)
//   7  rq_skip(node) != node end
//   8  rq_get(object, key) misses the key's first value
//   9  rq_elems count != array length
//   10 rq_elems element span != element span
//   11 rq_str_end(string) != string end
//   12 rq_hex bytes != j_hex_bytes (or wrong byte count)
//   13 rq_hex_digits != digit count
//   14 rq_word != j_hex_word (or verdict wrong)
//   15 rq_qty value != j_hex_u64
//   16 rq_qty bad flag != (no digits, > 64 digits or >= 2^64)
//   17 js_seek to a string node's quote does not lex a string
//   18 js_str -> rj_str -> j_parse -> js_str differs (phase 3 rejects: 33)
//   20 generated rj_* document rejected by j_parse (phase 10)
//   21 rj_qty text wrong; 22 rq_qty / j_hex_u64 of rj_qty(v) != v
//   23 rj_hex text / j_hex_bytes / rq_hex of rj_hex(b) != b
//   24 js_str of rj_str(b) != b
//   25 j_num of rj_num(v) != v
//   26 literal kind; 27 key bytes; 28 container kind or count
//   29 rj_qty_be text / rq_word wrong
//   31 child died without a status


const JZ_NONE = 18446744073709551615;
const JZ_BCAP = 8388608;           // serialization / generation buffers
const JZ_IDS = 8388608;            // node ids with spans
const JZ_LOG = 262144;             // generated leaves
const JZ_DLB = 16777216;           // jz_dl bytes: JZ_BCAP * 2
const JZ_DLW = 2097152;            // jz_dl words
const JZ_SPB = 201326592;          // jz_sp bytes: JZ_IDS * 24
const JZ_SPW = 25165824;           // jz_sp words: 3 per node id
const JZ_MAXK = 33554432;          // child words of a container: 2 * J_STACK_CAP

var jz_inited: u64;
@span(4096) var jz_shm: u64;       // shared page: [0] phase
var jz_st: [u8; 8];
@span(JZ_BCAP) var jz_b1: u64;
@span(JZ_BCAP) var jz_b2: u64;
@span(JZ_BCAP) var jz_g: u64;      // the generated document, copied out of rj
@span(JZ_BCAP) var jz_dec: u64;    // decoded strings, concatenated
@span(JZ_DLB) var jz_dl: u64;      // their (offset, length), 2 words each
@span(JZ_SPB) var jz_sp: u64;      // per node id: start, end, height in B1
@span(JZ_BCAP) var jz_hx: u64;     // hex scratch
var jz_w32: [u8; 32];
var jz_wl: [u8; 32];
var jz_key: [u8; 4104];
@span(JZ_BCAP) var jz_w: u64;      // the buffer jz_ser writes and its length
var jz_wn: u64;
var jz_rec: u64;                   // 1: jz_ser records spans
var jz_ix: u64;                    // generation mode: next input byte

// generation log
var jz_lk: [u64; 262144];
var jz_lv: [u64; 262144];
var jz_lo: [u64; 262144];
var jz_ll: [u64; 262144];
var jz_ln: u64;
@span(JZ_BCAP) var jz_lb: u64;     // log bytes
var jz_lbn: u64;
var jz_tmp: [u8; 4096];

var jz_k0: [u8; 8] = "a";
var jz_k1: [u8; 8] = "b";
var jz_k2: [u8; 8] = "hash";
var jz_k3: [u8; 8] = "";
var jz_k4: [u8; 8] = "id";
var jz_k5: [u8; 8] = "params";
var jz_k6: [u8; 8] = "0x1";
var jz_k7: [u8; 8] = "a b";

fn jz_init() -> u64 {
    if jz_inited == 1 {
        return 0;
    }
    jz_inited = 1;
    j_init();
    let m = syscall6(9, 0, 4096, 3, 33, 18446744073709551615, 0);
    if m >= 140737488355328 {
        fz_fail(31);
    }
    jz_shm = m;
    jz_b1 = rt_mmap(JZ_BCAP);
    jz_b2 = rt_mmap(JZ_BCAP);
    jz_g = rt_mmap(JZ_BCAP);
    jz_dec = rt_mmap(JZ_BCAP);
    jz_dl = rt_mmap(JZ_DLB);
    jz_sp = rt_mmap(JZ_SPB);
    jz_hx = rt_mmap(JZ_BCAP);
    jz_lb = rt_mmap(JZ_BCAP);
    return 0;
}

// The mappings jz_init made (halts before it).
@span(return, 4096) fn jz_shmp() -> u64 {
    if jz_shm == 0 { fz_fail(31); return 0; }
    return jz_shm;
}

@span(return, JZ_BCAP) fn jz_b1p() -> u64 {
    if jz_b1 == 0 { fz_fail(31); return 0; }
    return jz_b1;
}

@span(return, JZ_BCAP) fn jz_b2p() -> u64 {
    if jz_b2 == 0 { fz_fail(31); return 0; }
    return jz_b2;
}

@span(return, JZ_BCAP) fn jz_gp() -> u64 {
    if jz_g == 0 { fz_fail(31); return 0; }
    return jz_g;
}

@span(return, JZ_BCAP) fn jz_decp() -> u64 {
    if jz_dec == 0 { fz_fail(31); return 0; }
    return jz_dec;
}

@span(return, JZ_DLB) fn jz_dlp() -> u64 {
    if jz_dl == 0 { fz_fail(31); return 0; }
    return jz_dl;
}

@span(return, JZ_SPB) fn jz_spp() -> u64 {
    if jz_sp == 0 { fz_fail(31); return 0; }
    return jz_sp;
}

@span(return, JZ_BCAP) fn jz_hxp() -> u64 {
    if jz_hx == 0 { fz_fail(31); return 0; }
    return jz_hx;
}

@span(return, JZ_BCAP) fn jz_lbp() -> u64 {
    if jz_lb == 0 { fz_fail(31); return 0; }
    return jz_lb;
}

@span(return, JZ_BCAP) fn jz_wp() -> u64 {
    if jz_w == 0 { fz_fail(31); return 0; }
    return jz_w;
}

fn jz_phase(k: u64) -> u64 {
    let s = jz_shmp();
    store64(s, k);
    return 0;
}

// Points the lexer and the tree at buffer b (n bytes).
fn jz_src(b: u64, n: u64) -> u64 {
    // js_in, js_len, j_in, j_n are @range globals: stores proven in range
    if b >= 140737488355328 || n >= 268435456 {
        fz_fail(31);
    }
    let bb = b % 140737488355328;
    let nn = n % 268435456;
    js_in = bb;
    js_len = nn;
    j_in = bb;
    j_n = nn;
    return 0;
}

fn jz_jin(b: u64) -> u64 {
    if b >= 140737488355328 {
        fz_fail(31);
    }
    j_in = b % 140737488355328;
    return 0;
}

fn jz_parse(b: u64, n: u64) -> u64 {
    jz_src(b, n);
    return j_parse();
}

// ---- node records -----------------------------------------------------------

fn jz_kind(id: u64) -> u64 {
    return j_kind(id);
}

fn jz_a(id: u64) -> u64 {
    return span_ld64(j_node(id), 4, 1);
}

fn jz_b(id: u64) -> u64 {
    return span_ld64(j_node(id), 4, 2);
}

// Byte length of string or number node id, whose bytes [a, b) lie in the
// sn bytes of its source (a parsed tree's always do).
@span(src, sn) fn jz_lin(id: u64, src: u64, sn: u64) -> u64 {
    let a = jz_a(id);
    let b = jz_b(id);
    if b < a || b > sn || b > JS_SMAX {
        fz_fail(31);
    }
    return b - a;
}

// Children words of a container (an object: 2 per pair).
fn jz_nk(id: u64) -> u64 {
    let k = jz_kind(id);
    if k == 1 || k == 2 {
        let a = jz_a(id);
        if a > J_STACK_CAP {
            fz_fail(31);
        }
        if k == 1 {
            return 2 * a;
        }
        return a;
    }
    return 0;
}

fn jz_spw(id: u64, f: u64) -> u64 {
    if id >= JZ_IDS || f > 2 {
        fz_fail(31);
    }
    return span_ld64(jz_spp(), JZ_SPW, id * 3 + f);
}

fn jz_setsp(id: u64, f: u64, v: u64) -> u64 {
    if id >= JZ_IDS || f > 2 {
        fz_fail(31);
    }
    span_st64(jz_spp(), JZ_SPW, id * 3 + f, v);
    return 0;
}

fn jz_put(c: u64) -> u64 {
    let n = jz_wn;
    if n >= JZ_BCAP {
        fz_fail(31);
    }
    let w = jz_wp();
    store8(w + n, c);
    jz_wn = n + 1;
    return 0;
}

@span(a, n) fn jz_copy(a: u64, n: u64) -> u64 {
    if n > JS_CAP {
        fz_fail(31);
    }
    let i = 0;
    while i < n fuel 268435456 {
        jz_put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

// Writes node id of a tree over source src (sn bytes) compactly to jz_w;
// returns its height (containers on the deepest path); with jz_rec, its
// span and height.
@rec(600) @span(src, sn) fn jz_ser(dep: u64, id: u64, src: u64, sn: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let s = jz_wn;
    let k = jz_kind(id);
    let h = 0;
    if k == 3 {
        jz_put(34);
        let l = jz_lin(id, src, sn);
        jz_copy(mem_sl(src, sn, jz_a(id), l), l);
        jz_put(34);
    } else if k == 4 {
        let l2 = jz_lin(id, src, sn);
        jz_copy(mem_sl(src, sn, jz_a(id), l2), l2);
    } else if k == 5 {
        jz_put('t'); jz_put('r'); jz_put('u'); jz_put('e');
    } else if k == 6 {
        jz_put('f'); jz_put('a'); jz_put('l'); jz_put('s'); jz_put('e');
    } else if k == 7 {
        jz_put('n'); jz_put('u'); jz_put('l'); jz_put('l');
    } else if k == 2 {
        jz_put('[');
        let m = jz_a(id);
        if m > J_STACK_CAP {
            fz_fail(31);
        }
        let i = 0;
        while i < m fuel 16777216 {
            if i > 0 {
                jz_put(',');
            }
            let hc = jz_ser(dep - 1, j_kid(id, i), src, sn);
            if hc > h {
                h = hc;
            }
            i = i + 1;
        }
        jz_put(']');
        if h >= 1024 {
            fz_fail(31);
        }
        h = h + 1;
    } else if k == 1 {
        jz_put('{');
        let m2 = jz_a(id);
        if m2 > J_STACK_CAP {
            fz_fail(31);
        }
        let j = 0;
        while j < m2 fuel 16777216 {
            if j > 0 {
                jz_put(',');
            }
            jz_ser(dep - 1, j_kid(id, 2 * j), src, sn);
            jz_put(':');
            let hv = jz_ser(dep - 1, j_kid(id, 2 * j + 1), src, sn);
            if hv > h {
                h = hv;
            }
            j = j + 1;
        }
        jz_put('}');
        if h >= 1024 {
            fz_fail(31);
        }
        h = h + 1;
    } else {
        fz_fail(31);
    }
    if jz_rec == 1 {
        jz_setsp(id, 0, s);
        jz_setsp(id, 1, jz_wn);
        jz_setsp(id, 2, h);
    }
    return h;
}

@span(a, n, b, n) fn jz_bytes_eq(a: u64, b: u64, n: u64) -> u64 {
    if n > JS_CAP {
        fz_fail(31);
    }
    let i = 0;
    while i < n fuel 268435456 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Trees x (over source sx, sxn bytes) and y (over sy, syn bytes) are equal.
@rec(600) @span(sx, sxn, sy, syn) fn jz_eq(dep: u64, x: u64, sx: u64, sxn: u64, y: u64, sy: u64, syn: u64) -> u64 {
    if dep == 0 {
        return 0;
    }
    let k = jz_kind(x);
    if k != jz_kind(y) {
        return 0;
    }
    if k == 3 || k == 4 {
        let lx = jz_lin(x, sx, sxn);
        if lx != jz_lin(y, sy, syn) {
            return 0;
        }
        return jz_bytes_eq(mem_sl(sx, sxn, jz_a(x), lx), mem_sl(sy, syn, jz_a(y), lx), lx);
    }
    if k == 1 || k == 2 {
        let m = jz_nk(x);
        if m != jz_nk(y) {
            return 0;
        }
        if m > JZ_MAXK {
            fz_fail(31);
        }
        let i = 0;
        while i < m fuel 33554432 {
            if jz_eq(dep - 1, j_kid(x, i), sx, sxn, j_kid(y, i), sy, syn) == 0 {
                return 0;
            }
            i = i + 1;
        }
    }
    return 1;
}

// ---- hex and quantities: rq_* against j_hex_* ------------------------------

fn jz_ishex(c: u64) -> u64 {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

// String node id (raw bytes in src, sn bytes) checked as a 0x hex string,
// its quoted form at q (qn bytes, quotes included) in some buffer.
@span(src, sn, q, qn) fn jz_hexck(id: u64, src: u64, sn: u64, q: u64, qn: u64) -> u64 {
    let l = jz_lin(id, src, sn);
    let r = mem_sl(src, sn, jz_a(id), l);
    if l < 2 || load8(r) != '0' || (load8(r + 1) != 'x' && load8(r + 1) != 'X') {
        return 0;
    }
    let i = 2;
    while i < l fuel 268435456 {
        if jz_ishex(load8(r + i)) == 0 {
            return 0;
        }
        i = i + 1;
    }
    let d = l - 2;
    let rd = mem_sl(r, l, 2, d);
    let nb = (d + 1) / 2;
    if nb > JZ_BCAP {
        return 0;
    }
    if qn > JS_CAP {
        fz_fail(31);
    }
    jz_jin(src);
    let hx = jz_hxp();
    let got = rq_hex(q, qn, hx, JZ_BCAP);
    if got != nb {
        fz_fail(12);
    }
    if rq_hex_digits != d {
        fz_fail(13);
    }
    let jb = jz_hexb(id, nb, 12);
    if jz_bytes_eq(jb, hx, nb) == 0 {
        fz_fail(12);
    }
    // significant digits
    let z = 0;
    while z < d && load8(rd + z) == '0' fuel 268435456 {
        z = z + 1;
    }
    if z > d {
        fz_fail(31);
    }
    let sig = d - z;
    if d <= 64 {
        let wr = rq_word(q, qn, bufaddr(jz_w32));
        if d == 0 {
            if wr != 1 {
                fz_fail(14);
            }
        } else {
            if wr != 0 {
                fz_fail(14);
            }
            j_hex_word(id, bufaddr(jz_wl));
            let b = 0;
            while b < 32 fuel 32 {
                // byte b of the big-endian word: limb (31 - b) / 8, byte (31 - b) % 8
                if jz_w32[b] != jz_wl[31 - b] {
                    fz_fail(14);
                }
                b = b + 1;
            }
        }
    }
    let v = rq_qty(q, qn);
    let bad = 0;
    if d == 0 || d > 64 || sig > 16 {
        bad = 1;
    }
    if rq_bad != bad {
        fz_fail(16);
    }
    if bad == 0 && v != j_hex_u64(id) {
        fz_fail(15);
    }
    return 1;
}

// ---- rq_* over the compact serialization B (bl bytes) of tree T1 ------------

// Node id's span [s, e) in B (bl bytes): s with e checked inside B.
fn jz_s(id: u64, bl: u64) -> u64 {
    let s = jz_spw(id, 0);
    let e = jz_spw(id, 1);
    if s > e || e > bl {
        fz_fail(31);
    }
    return s;
}

fn jz_e(id: u64, bl: u64) -> u64 {
    let s = jz_spw(id, 0);
    let e = jz_spw(id, 1);
    if s > e || e > bl {
        fz_fail(31);
    }
    return e;
}

@rec(600) @span(src, sn, b, bl) fn jz_rq(dep: u64, id: u64, src: u64, sn: u64, b: u64, bl: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let s = jz_spw(id, 0);
    let e = jz_spw(id, 1);
    let h = jz_spw(id, 2);
    if s > e || e > bl || s > bl {
        fz_fail(31);
    }
    let k = jz_kind(id);
    let be = mem_at(b, bl, e);
    let rest = bl - s;
    let tail = mem_sl(b, bl, s, rest);
    let en = e - s;
    let nd = mem_sl(b, bl, s, en);
    if h <= 64 {
        if rq_skip(tail, rest) != be {
            fz_fail(7);
        }
    }
    if k == 3 {
        if rq_str_end(tail, rest) != be {
            fz_fail(11);
        }
        jz_hexck(id, src, sn, nd, en);
    }
    if k == 2 {
        let m = jz_a(id);
        if m > J_STACK_CAP {
            fz_fail(31);
        }
        if h <= 64 {
            let c = rq_elems(nd, en);
            if c != m {
                fz_fail(9);
            }
            let i = 0;
            while i < m && i < 64 fuel 64 {
                let kid = j_kid(id, i);
                let ks = jz_s(kid, bl);
                let ke = jz_e(kid, bl);
                if ks > ke || ke > bl || ks > bl {
                    fz_fail(31);
                }
                if rq_eo[i] != mem_at(b, bl, ks) || rq_en[i] != ke - ks {
                    fz_fail(10);
                }
                i = i + 1;
            }
        }
        let j = 0;
        while j < m fuel 16777216 {
            jz_rq(dep - 1, j_kid(id, j), src, sn, b, bl);
            j = j + 1;
        }
    }
    if k == 1 {
        let m2 = jz_a(id);
        if m2 > J_STACK_CAP {
            fz_fail(31);
        }
        if h <= 64 {
            let p = 0;
            while p < m2 && p < 64 fuel 64 {
                jz_getck(id, p, src, sn, b, bl);
                p = p + 1;
            }
        }
        let mw = 2 * m2;
        let q = 0;
        while q < mw fuel 33554432 {
            jz_rq(dep - 1, j_kid(id, q), src, sn, b, bl);
            q = q + 1;
        }
    }
    return 0;
}

// The two calls into code under test whose contracts no span can state
// from here (they stay @trusted, the only ones in this harness):
// j_hex_bytes (lib/json.tl) returns a raw pointer to j_hex_len(id) bytes,
// with no @span on its return; rq_get (node/rpc_json.tl) takes its key as
// @cstr, which the checker proves only for constant strings, and jz_key is
// written at run time (jz_getck copies the key and its NUL). A span or a
// key-length rq_get in those files would retire both, but they are linked
// into the node.
@trusted("j_hex_bytes(id) returns j_hex_len(id) bytes (its contract in lib/json.tl, which states no @span); halts with code c unless n is that length") @span(return, n) fn jz_hexb(id: u64, n: u64, c: u64) -> u64 {
    if n != j_hex_len(id) {
        fz_fail(c);
    }
    return j_hex_bytes(id);
}

@trusted("jz_key is NUL-terminated within its 4104 bytes: jz_getck writes at most 4096 key bytes and the NUL after them before this call; rq_get's @cstr(k, 65536) reads only up to that NUL") @span(o, n) fn jz_rq_get(o: u64, n: u64) -> u64 {
    return rq_get(o, n, bufaddr(jz_key));
}

// rq_get of pair p's key in object id finds the first pair with that key.
@span(src, sn, b, bl) fn jz_getck(id: u64, p: u64, src: u64, sn: u64, b: u64, bl: u64) -> u64 {
    let key = j_kid(id, 2 * p);
    let kl = jz_lin(key, src, sn);
    if kl > 4096 {
        return 0;
    }
    let ka = mem_sl(src, sn, jz_a(key), kl);
    let i = 0;
    while i < kl fuel 4096 {
        let c = load8(ka + i);
        if c == 0 || c == 92 {
            return 0;
        }
        jz_key[i] = c;
        i = i + 1;
    }
    jz_key[kl] = 0;
    let f = 0;
    while f < p && f < 64 fuel 64 {
        let k2 = j_kid(id, 2 * f);
        if jz_lin(k2, src, sn) == kl && jz_bytes_eq(mem_sl(src, sn, jz_a(k2), kl), ka, kl) == 1 {
            break;
        }
        f = f + 1;
    }
    let val = j_kid(id, 2 * f + 1);
    let s = jz_s(id, bl);
    let e = jz_e(id, bl);
    if s > e || e > bl {
        fz_fail(31);
    }
    let en = e - s;
    let ob = mem_sl(b, bl, s, en);
    if jz_rq_get(ob, en) != 1 {
        fz_fail(8);
    }
    let vs = jz_s(val, bl);
    let ve = jz_e(val, bl);
    if vs > ve || ve > bl || vs > bl {
        fz_fail(31);
    }
    if rq_vo != mem_at(b, bl, vs) || rq_vn != ve - vs {
        fz_fail(8);
    }
    return 0;
}

// ---- string decoding round trip ------------------------------------------------

var jz_ns: u64;

// Re-lexes the string whose first byte is at offset a of the current
// source (its quote at a - 1) and decodes it into js_sb; returns its length.
fn jz_lex_str(a: u64) -> u64 {
    if a == 0 || a > JS_CAP {
        fz_fail(31);
    }
    js_seek(a - 1);
    return js_tok;
}

fn jz_dstr() -> u64 {
    let m = js_str();
    if m > JS_CAP {
        fz_fail(31);
    }
    return m;
}

// Decodes every string node of the tree (source src, sn bytes) into jz_dec
// and writes each decoded string with rj_str into one rj array.
@rec(600) @span(src, sn) fn jz_decs(dep: u64, id: u64, src: u64, sn: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let k = jz_kind(id);
    if k == 3 {
        jz_src(src, sn);
        if jz_lex_str(jz_a(id)) != 7 {
            fz_fail(17);
        }
        let m = js_str();
        let ns = jz_ns;
        if ns >= JZ_BCAP / 16 || m > JS_CAP {
            fz_fail(31);
        }
        let dl = jz_dlp();
        let o = 0;
        if ns > 0 {
            o = wadd(span_ld64(dl, JZ_DLW, (ns - 1) * 2), span_ld64(dl, JZ_DLW, (ns - 1) * 2 + 1));
        }
        if o > JZ_BCAP || m > JZ_BCAP - o {
            fz_fail(31);
        }
        let d = mem_sl(jz_decp(), JZ_BCAP, o, m);
        let sb = js_sb();
        let i = 0;
        while i < m fuel 268435456 {
            store8(d + i, span_ld8(sb, JS_CAP, i));
            i = i + 1;
        }
        span_st64(dl, JZ_DLW, ns * 2, o);
        span_st64(dl, JZ_DLW, ns * 2 + 1, m);
        jz_ns = ns + 1;
        rj_str(d, m);
        return 0;
    }
    let n = jz_nk(id);
    if n > JZ_MAXK {
        fz_fail(31);
    }
    let j = 0;
    while j < n fuel 33554432 {
        jz_decs(dep - 1, j_kid(id, j), src, sn);
        j = j + 1;
    }
    return 0;
}

// ---- the checks after an accepted parse (run in the child) -------------------

@span(src, sn) fn jz_doc(src: u64, sn: u64, root: u64) -> u64 {
    // serialize T1 -> B1 with spans
    let b1 = jz_b1p();
    jz_w = b1;
    jz_wn = 0;
    jz_rec = 1;
    jz_ser(600, root, src, sn);
    jz_rec = 0;
    let n1 = jz_wn;
    if n1 > JZ_BCAP {
        fz_fail(31);
    }
    jz_phase(2);
    let r2 = jz_parse(b1, n1);
    jz_phase(0);
    if jz_eq(600, root, src, sn, r2, b1, n1) == 0 {
        fz_fail(5);
    }
    let b2 = jz_b2p();
    jz_w = b2;
    jz_wn = 0;
    jz_ser(600, r2, b1, n1);
    if jz_wn != n1 || jz_bytes_eq(b1, b2, n1) == 0 {
        fz_fail(6);
    }
    jz_rq(600, root, src, sn, b1, n1);
    // strings: js_str -> rj_str -> j_parse -> js_str
    jz_ns = 0;
    rj_init();
    rj_arr();
    jz_decs(600, root, src, sn);
    rj_end_arr();
    if rj_full == 1 {
        return 0;
    }
    let rb = rj_mem();
    let rn = rj_n;
    jz_phase(3);
    let r3 = jz_parse(rb, rn);
    jz_phase(0);
    let ns = jz_ns;
    if jz_kind(r3) != 2 || jz_a(r3) != ns {
        fz_fail(18);
    }
    if ns > JZ_BCAP / 16 {
        fz_fail(31);
    }
    let dl = jz_dlp();
    let dec = jz_decp();
    let i = 0;
    while i < ns fuel 16777216 {
        let sn3 = j_kid(r3, i);
        jz_src(rb, rn);
        jz_lex_str(jz_a(sn3));
        let m = jz_dstr();
        let o = span_ld64(dl, JZ_DLW, i * 2);
        if m != span_ld64(dl, JZ_DLW, i * 2 + 1) {
            fz_fail(18);
        }
        if o > JZ_BCAP || m > JZ_BCAP - o {
            fz_fail(31);
        }
        let d = mem_sl(dec, JZ_BCAP, o, m);
        let sb = js_sb();
        let c = 0;
        while c < m fuel 268435456 {
            if span_ld8(sb, JS_CAP, c) != load8(d + c) {
                fz_fail(18);
            }
            c = c + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- fork / wait ----------------------------------------------------------------

// In the parent: waits for child pid and turns its end into a verdict.
fn jz_wait(pid: u64) -> u64 {
    let w = syscall6(61, pid, bufaddr(jz_st), 0, 0, 0, 0);
    if w != pid {
        fz_fail(31);
    }
    let st = jz_st[0] | (jz_st[1] << 8) | (jz_st[2] << 16) | (jz_st[3] << 24);
    let sig = st & 127;
    if sig != 0 {
        // the child died of a signal: die of the same one
        let me = syscall6(39, 0, 0, 0, 0, 0, 0);
        syscall6(62, me, sig, 0, 0, 0, 0);
        exit(128 + sig);
    }
    let code = (st >> 8) & 255;
    if code == 0 {
        return 0;
    }
    let ph = load64(jz_shmp());
    if code == 2 {
        fz_fail(4);
    }
    if ph == 2 {
        fz_fail(3);
    }
    if ph == 3 {
        fz_fail(33);
    }
    if ph == 10 {
        fz_fail(20);
    }
    fz_fail(31);
    return 0;
}

// ---- generation mode --------------------------------------------------------------

// The next input byte (the input is p, n bytes), 0 past its end.
@span(p, n) fn jz_rb(p: u64, n: u64) -> u64 {
    let i = jz_ix;
    if i < n {
        let v = load8(p + i);
        jz_ix = i + 1;
        return v;
    }
    return 0;
}

fn jz_more(n: u64) -> u64 {
    return jz_ix < n && jz_ln < JZ_LOG - 8 && rj_n < JZ_BCAP / 2 && jz_lbn < JZ_BCAP - 8192;
}

fn jz_log(k: u64, v: u64, o: u64, l: u64) -> u64 {
    let i = jz_ln;
    if i >= JZ_LOG {
        fz_fail(31);
    }
    jz_lk[i] = k;
    jz_lv[i] = v;
    jz_lo[i] = o;
    jz_ll[i] = l;
    jz_ln = i + 1;
    return i;
}

@span(return, 8) fn jz_keyp(i: u64) -> u64 {
    if i == 0 { return bufaddr(jz_k0); }
    if i == 1 { return bufaddr(jz_k1); }
    if i == 2 { return bufaddr(jz_k2); }
    if i == 3 { return bufaddr(jz_k3); }
    if i == 4 { return bufaddr(jz_k4); }
    if i == 5 { return bufaddr(jz_k5); }
    if i == 6 { return bufaddr(jz_k6); }
    return bufaddr(jz_k7);
}

// Length of key i's string (the bytes before its 0).
fn jz_keyl(i: u64) -> u64 {
    if i == 0 || i == 1 { return 1; }
    if i == 2 { return 4; }
    if i == 3 { return 0; }
    if i == 4 { return 2; }
    if i == 5 { return 6; }
    return 3;
}

@span(p, n) fn jz_u64(p: u64, n: u64) -> u64 {
    let e = jz_rb(p, n);
    if e < 16 { return 0; }
    if e < 32 { return 1; }
    if e < 48 { return 18446744073709551615; }
    if e < 64 { return 9223372036854775808; }
    let v = 0;
    let c = 1 + e % 8;
    let i = 0;
    while i < c fuel 8 {
        v = (v << 8) | jz_rb(p, n);
        i = i + 1;
    }
    return v;
}

// c log bytes from the input (kind 0: raw, 1: UTF-8 text with escapes).
@span(p, n) fn jz_lbytes(p: u64, n: u64, c: u64, text: u64) -> u64 {
    let lb = jz_lbp();
    let o = jz_lbn;
    let i = 0;
    while i < c && i < 4096 fuel 4096 {
        let b = jz_rb(p, n);
        let w = jz_lbn;
        if w > JZ_BCAP - 4 {
            fz_fail(31);
        }
        if text == 0 {
            store8(lb + w, b);
            jz_lbn = w + 1;
        } else if b < 0xc0 {
            let a = b & 127;
            if b >= 0x60 && b < 0x80 {
                a = b - 0x60;          // control bytes
            }
            store8(lb + w, a);
            jz_lbn = w + 1;
        } else if b < 0xe0 {
            store8(lb + w, 0xc3);
            store8(lb + w + 1, 0x80 + (b & 63));
            jz_lbn = w + 2;
        } else if b < 0xf0 {
            store8(lb + w, 0xe2);
            store8(lb + w + 1, 0x80 + (b & 15));
            store8(lb + w + 2, 0x80 + (b & 63));
            jz_lbn = w + 3;
        } else {
            store8(lb + w, 0xf0);
            store8(lb + w + 1, 0x9f);
            store8(lb + w + 2, 0x98);
            store8(lb + w + 3, 0x80 + (b & 15));
            jz_lbn = w + 4;
        }
        i = i + 1;
    }
    return o;
}

// The log bytes [o, jz_lbn) as a length (checked inside the log buffer).
fn jz_lblen(o: u64) -> u64 {
    let e = jz_lbn;
    if o > e || e > JZ_BCAP {
        fz_fail(31);
    }
    return e - o;
}

// Writes one value (leaf: only a leaf, as at depth 0).
@rec(25) @span(p, n) fn jz_gv(dep: u64, leaf: u64, p: u64, n: u64) -> u64 {
    let c = jz_rb(p, n);
    let t = c % 10;
    if dep == 0 || leaf == 1 || jz_more(n) == 0 {
        t = 2 + c % 6;
    }
    if t == 0 {
        if dep == 0 {
            fz_fail(31);
        }
        let m0 = jz_rb(p, n) % 6;
        jz_log(1, m0, 0, 0);
        rj_obj();
        let i = 0;
        while i < m0 fuel 8 {
            let ki = jz_rb(p, n) % 8;
            let kl = jz_keyl(ki);
            if kl > 8 {
                fz_fail(31);
            }
            rj_keyn(mem_sl(jz_keyp(ki), 8, 0, kl), kl);
            jz_log(9, ki, 0, 0);
            jz_gv(dep - 1, 0, p, n);
            i = i + 1;
        }
        rj_end_obj();
        return 0;
    }
    if t == 1 {
        if dep == 0 {
            fz_fail(31);
        }
        let m = jz_rb(p, n);
        if m < 250 {
            m = m % 6;
        } else {
            m = (m - 249) * 30;
        }
        jz_log(2, m, 0, 0);
        rj_arr();
        let j = 0;
        while j < m fuel 256 {
            jz_gv(dep - 1, 0, p, n);
            j = j + 1;
        }
        rj_end_arr();
        return 0;
    }
    if t == 2 {
        let v = jz_u64(p, n);
        jz_log(3, v, 0, 0);
        rj_qty(v);
        return 0;
    }
    if t == 3 {
        let hn = jz_rb(p, n) % 48;
        let o = jz_lbytes(p, n, hn, 0);
        let hl = jz_lblen(o);
        jz_log(4, 0, o, hn);
        if hl != hn {
            fz_fail(31);
        }
        rj_hex(mem_sl(jz_lbp(), JZ_BCAP, o, hn), hn);
        return 0;
    }
    if t == 4 {
        let sn = jz_rb(p, n) % 40;
        let o2 = jz_lbytes(p, n, sn, 1);
        let sl = jz_lblen(o2);
        jz_log(5, 0, o2, sl);
        rj_str(mem_sl(jz_lbp(), JZ_BCAP, o2, sl), sl);
        return 0;
    }
    if t == 5 {
        let v2 = jz_u64(p, n);
        jz_log(6, v2, 0, 0);
        rj_num(v2);
        return 0;
    }
    if t == 6 {
        let bv = jz_rb(p, n) & 1;
        jz_log(7, bv, 0, 0);
        rj_bool(bv);
        return 0;
    }
    if t == 7 {
        jz_log(8, 0, 0, 0);
        rj_null();
        return 0;
    }
    if t == 8 {
        let qn = jz_rb(p, n) % 40;
        let o3 = jz_lbytes(p, n, qn, 0);
        let ql = jz_lblen(o3);
        jz_log(10, 0, o3, qn);
        if ql != qn {
            fz_fail(31);
        }
        rj_qty_be(mem_sl(jz_lbp(), JZ_BCAP, o3, qn), qn);
        return 0;
    }
    // a deep chain of arrays around one value
    if dep == 0 {
        fz_fail(31);
    }
    let d = jz_rb(p, n) % 90;
    jz_log(11, d, 0, 0);
    let a = 0;
    while a < d fuel 128 {
        rj_arr();
        a = a + 1;
    }
    jz_gv(dep - 1, 1, p, n);
    a = 0;
    while a < d fuel 128 {
        rj_end_arr();
        a = a + 1;
    }
    return 0;
}

// "0x" + minimal lowercase hex of the be bytes at a (n), as a string
// node's raw bytes r (rl): 1 when equal.
@span(r, rl, a, n) fn jz_qtext(r: u64, rl: u64, a: u64, n: u64) -> u64 {
    if n > 2000 {
        fz_fail(31);
    }
    let i = 0;
    while i < n && load8(a + i) == 0 fuel 4096 {
        i = i + 1;
    }
    let k = 0;
    jz_tmp[0] = '0';
    jz_tmp[1] = 'x';
    k = 2;
    if i >= n {
        jz_tmp[2] = '0';
        k = 3;
    } else {
        let first = 1;
        while i < n fuel 4096 {
            if k >= 4094 {
                fz_fail(31);
            }
            let b = load8(a + i);
            if first == 0 || b >= 16 {
                jz_tmp[k] = hex_nib(b >> 4);
                k = k + 1;
            }
            jz_tmp[k] = hex_nib(b & 15);
            k = k + 1;
            first = 0;
            i = i + 1;
        }
    }
    if k != rl {
        return 0;
    }
    if k > 4096 {
        fz_fail(31);
    }
    return jz_bytes_eq(r, bufaddr(jz_tmp), k);
}

var jz_li: u64;
var jz_be: [u8; 8];

// The next log entry's index (fails 28 past the log).
fn jz_lnext() -> u64 {
    let i = jz_li;
    if i >= jz_ln || i >= JZ_LOG {
        fz_fail(28);
    }
    jz_li = i + 1;
    return i;
}

// String node id's quote-to-quote bytes in src (sn bytes): the start.
@span(src, sn) fn jz_qs(id: u64, src: u64, sn: u64) -> u64 {
    let a = jz_a(id);
    if a == 0 {
        fz_fail(31);
    }
    return a - 1;
}

// Walks tree id (over src, sn bytes) in document order against the log.
@rec(200) @span(src, sn) fn jz_gck(dep: u64, id: u64, src: u64, sn: u64) -> u64 {
    if dep == 0 || jz_li >= jz_ln {
        fz_fail(28);
    }
    let i = jz_lnext();
    let lk = jz_lk[i];
    let lv = jz_lv[i];
    let lo = jz_lo[i];
    let ll = jz_ll[i];
    let k = jz_kind(id);
    if lk == 1 {
        if k != 1 || jz_a(id) != lv {
            fz_fail(28);
        }
        if lv > 8 {
            fz_fail(28);
        }
        let p = 0;
        while p < lv fuel 8 {
            let key = j_kid(id, 2 * p);
            let ki = jz_lv[jz_lnext()];
            let kl = jz_keyl(ki);
            if kl > 8 {
                fz_fail(31);
            }
            let kp = mem_sl(jz_keyp(ki), 8, 0, kl);
            if jz_kind(key) != 3 {
                fz_fail(27);
            }
            if jz_lin(key, src, sn) != kl || jz_bytes_eq(mem_sl(src, sn, jz_a(key), kl), kp, kl) == 0 {
                fz_fail(27);
            }
            jz_gck(dep - 1, j_kid(id, 2 * p + 1), src, sn);
            p = p + 1;
        }
        return 0;
    }
    if lk == 2 {
        if k != 2 || jz_a(id) != lv {
            fz_fail(28);
        }
        if lv > 256 {
            fz_fail(28);
        }
        let e = 0;
        while e < lv fuel 256 {
            jz_gck(dep - 1, j_kid(id, e), src, sn);
            e = e + 1;
        }
        return 0;
    }
    if lk == 11 {
        let d = lv;
        if d > 128 {
            fz_fail(28);
        }
        let x = id;
        let a = 0;
        while a < d fuel 128 {
            if jz_kind(x) != 2 || jz_a(x) != 1 {
                fz_fail(28);
            }
            x = j_kid(x, 0);
            a = a + 1;
        }
        return jz_gck(dep - 1, x, src, sn);
    }
    if lk == 3 {
        let v = lv;
        let b = 0;
        while b < 8 fuel 8 {
            jz_be[b] = (v >> (56 - 8 * b)) & 255;
            b = b + 1;
        }
        if k != 3 {
            fz_fail(21);
        }
        let rl = jz_lin(id, src, sn);
        let r = mem_sl(src, sn, jz_a(id), rl);
        if jz_qtext(r, rl, bufaddr(jz_be), 8) == 0 {
            fz_fail(21);
        }
        jz_jin(src);
        if j_hex_u64(id) != v {
            fz_fail(22);
        }
        let qn = rl + 2;
        let q = mem_sl(src, sn, jz_qs(id, src, sn), qn);
        let rv = rq_qty(q, qn);
        if rq_bad != 0 || rv != v {
            fz_fail(22);
        }
        return 0;
    }
    if lk == 4 {
        let o = lo;
        let n = ll;
        if k != 3 || n > 64 {
            fz_fail(23);
        }
        let rl2 = jz_lin(id, src, sn);
        let r2 = mem_sl(src, sn, jz_a(id), rl2);
        if rl2 != 2 + 2 * n || load8(r2) != '0' || load8(r2 + 1) != 'x' {
            fz_fail(23);
        }
        let lbs = mem_sl(jz_lbp(), JZ_BCAP, o, n);
        let c = 0;
        while c < n fuel 64 {
            let bt = load8(lbs + c);
            let j0 = 2 + 2 * c;
            let j1 = j0 + 1;
            if j0 >= rl2 || j1 >= rl2 {
                fz_fail(31);
            }
            if load8(r2 + j0) != hex_nib(bt >> 4) || load8(r2 + j1) != hex_nib(bt & 15) {
                fz_fail(23);
            }
            c = c + 1;
        }
        jz_jin(src);
        if jz_bytes_eq(jz_hexb(id, n, 23), lbs, n) == 0 {
            fz_fail(23);
        }
        let hx = jz_hxp();
        let qn2 = rl2 + 2;
        let q2 = mem_sl(src, sn, jz_qs(id, src, sn), qn2);
        if rq_hex(q2, qn2, hx, 4096) != n || jz_bytes_eq(hx, lbs, n) == 0 {
            fz_fail(23);
        }
        return 0;
    }
    if lk == 5 {
        if k != 3 {
            fz_fail(24);
        }
        jz_src(src, sn);
        jz_lex_str(jz_a(id));
        let m = js_str();
        let n2 = ll;
        if m != n2 {
            fz_fail(24);
        }
        if m > 4096 {
            fz_fail(24);
        }
        let lbs2 = mem_sl(jz_lbp(), JZ_BCAP, lo, m);
        let sb = js_sb();
        let c2 = 0;
        while c2 < m fuel 4096 {
            if span_ld8(sb, JS_CAP, c2) != load8(lbs2 + c2) {
                fz_fail(24);
            }
            c2 = c2 + 1;
        }
        return 0;
    }
    if lk == 6 {
        if k != 4 {
            fz_fail(25);
        }
        jz_jin(src);
        if j_num(id) != lv {
            fz_fail(25);
        }
        return 0;
    }
    if lk == 7 {
        if (lv == 1 && k != 5) || (lv == 0 && k != 6) {
            fz_fail(26);
        }
        return 0;
    }
    if lk == 8 {
        if k != 7 {
            fz_fail(26);
        }
        return 0;
    }
    if lk == 10 {
        let o4 = lo;
        let n4 = ll;
        if k != 3 || n4 > 64 {
            fz_fail(29);
        }
        let rl4 = jz_lin(id, src, sn);
        let r4 = mem_sl(src, sn, jz_a(id), rl4);
        let lbs4 = mem_sl(jz_lbp(), JZ_BCAP, o4, n4);
        if jz_qtext(r4, rl4, lbs4, n4) == 0 {
            fz_fail(29);
        }
        // rq_word: the value left-padded to 32 bytes (n4 < 40: more than 64
        // significant digits fail)
        let z = 0;
        while z < n4 && load8(lbs4 + z) == 0 fuel 64 {
            z = z + 1;
        }
        if z > n4 {
            fz_fail(31);
        }
        let qn4 = rl4 + 2;
        let q4 = mem_sl(src, sn, jz_qs(id, src, sn), qn4);
        let w = rq_word(q4, qn4, bufaddr(jz_w32));
        let sig = n4 - z;
        if sig > 32 {
            if w != 1 {
                fz_fail(29);
            }
            return 0;
        }
        if w != 0 {
            fz_fail(29);
        }
        let b2 = 0;
        while b2 < 32 fuel 32 {
            let want = 0;
            if b2 >= 32 - sig {
                let ix = wsub(z + b2 + sig, 32);
                if ix >= n4 {
                    fz_fail(31);
                }
                want = load8(lbs4 + ix);
            }
            if jz_w32[b2] != want {
                fz_fail(29);
            }
            b2 = b2 + 1;
        }
        return 0;
    }
    fz_fail(28);
    return 0;
}

@span(p, n) @pre(n <= 1048576) fn jz_genmode(p: u64, n: u64) -> u64 {
    jz_ix = 1;
    jz_ln = 0;
    jz_lbn = 0;
    rj_init();
    jz_gv(24, 0, p, n);
    let gn = rj_n;
    if rj_full == 1 || gn >= JZ_BCAP {
        return 0;
    }
    let g = jz_gp();
    let rm = rj_mem();
    let i = 0;
    while i < gn fuel 8388608 {
        store8(g + i, load8(rm + i));
        i = i + 1;
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid != 0 {
        if pid > 18446744073709547520 {
            fz_fail(31);
        }
        return jz_wait(pid);
    }
    jz_phase(10);
    let root = jz_parse(g, gn);
    jz_phase(0);
    jz_li = 0;
    jz_gck(200, root, g, gn);
    if jz_li != jz_ln {
        fz_fail(28);
    }
    jz_doc(g, gn, root);
    exit(0);
    return 0;
}

@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
    jz_init();
    j_count = 1;
    j_sp = 0;
    j_kpos = 0;
    jz_phase(0);
    if n > 0 && load8(p) >= 0xf8 {
        return jz_genmode(p, n);
    }
    // rq_skip over the raw input, before the strict parse can exit
    let re = 0;
    if n > 0 {
        re = rq_skip(p, n);
    }
    let root = jz_parse(p, n);
    // accepted: the top value ends before trailing whitespace
    let e = n;
    while e > 0 fuel 1048576 {
        if e > n {
            fz_fail(31);
        }
        let c = load8(p + e - 1);
        if c != 32 && c != 9 && c != 10 && c != 13 {
            break;
        }
        e = e - 1;
    }
    if e > n {
        fz_fail(31);
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid != 0 {
        if pid > 18446744073709547520 {
            fz_fail(31);
        }
        return jz_wait(pid);
    }
    // child: heights first (jz_ser records them), then rq_skip(input)
    jz_w = jz_b1p();
    jz_wn = 0;
    jz_rec = 1;
    let h = jz_ser(600, root, p, n);
    jz_rec = 0;
    if h <= 64 && re != mem_at(p, n, e) {
        fz_fail(1);
    }
    jz_doc(p, n, root);
    exit(0);
    return 0;
}
