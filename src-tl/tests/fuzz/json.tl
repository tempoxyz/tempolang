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

var jz_inited: u64;
var jz_shm: u64;                   // shared page: [0] phase
var jz_st: [u8; 8];
var jz_b1: u64;
var jz_b2: u64;
var jz_g: u64;                     // the generated document, copied out of rj
var jz_dec: u64;                   // decoded strings, concatenated
var jz_dl: u64;                    // their (offset, length), 2 words each
var jz_sp: u64;                    // per node id: start, end, height in B1
var jz_hx: u64;                    // hex scratch
var jz_w32: [u8; 32];
var jz_wl: [u8; 32];
var jz_key: [u8; 4104];
var jz_w: u64;                     // the buffer jz_ser writes and its length
var jz_wn: u64;
var jz_rec: u64;                   // 1: jz_ser records spans
var jz_ip: u64;
var jz_ie: u64;

// generation log
var jz_lk: [u64; 262144];
var jz_lv: [u64; 262144];
var jz_lo: [u64; 262144];
var jz_ll: [u64; 262144];
var jz_ln: u64;
var jz_lb: u64;                    // log bytes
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_init() -> u64 {
    if jz_inited == 1 {
        return 0;
    }
    jz_inited = 1;
    j_init();
    jz_shm = syscall6(9, 0, 4096, 3, 33, 18446744073709551615, 0);
    jz_b1 = rt_mmap(JZ_BCAP);
    jz_b2 = rt_mmap(JZ_BCAP);
    jz_g = rt_mmap(JZ_BCAP);
    jz_dec = rt_mmap(JZ_BCAP);
    jz_dl = rt_mmap(JZ_BCAP * 2);
    jz_sp = rt_mmap(JZ_IDS * 24);
    jz_hx = rt_mmap(JZ_BCAP);
    jz_lb = rt_mmap(JZ_BCAP);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_phase(k: u64) -> u64 {
    store64(jz_shm, k);
    return 0;
}

// Points the lexer and the tree at buffer b (n bytes).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_src(b: u64, n: u64) -> u64 {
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_jin(b: u64) -> u64 {
    if b >= 140737488355328 {
        fz_fail(31);
    }
    j_in = b % 140737488355328;
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_parse(b: u64, n: u64) -> u64 {
    jz_src(b, n);
    return j_parse();
}

// ---- node records -----------------------------------------------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_kind(id: u64) -> u64 {
    return j_kind(id);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_a(id: u64) -> u64 {
    return span_ld64(j_node(id), 4, 1);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_b(id: u64) -> u64 {
    return span_ld64(j_node(id), 4, 2);
}

// Children words of a container (an object: 2 per pair).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_nk(id: u64) -> u64 {
    let k = jz_kind(id);
    if k == 1 {
        return 2 * jz_a(id);
    }
    if k == 2 {
        return jz_a(id);
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_spw(id: u64, f: u64) -> u64 {
    if id >= JZ_IDS {
        fz_fail(31);
    }
    return load64(jz_sp + id * 24 + f * 8);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_setsp(id: u64, f: u64, v: u64) -> u64 {
    if id >= JZ_IDS {
        fz_fail(31);
    }
    store64(jz_sp + id * 24 + f * 8, v);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_put(c: u64) -> u64 {
    if jz_wn >= JZ_BCAP {
        fz_fail(31);
    }
    store8(jz_w + jz_wn, c);
    jz_wn = wadd(jz_wn, 1);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_copy(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 268435456 {
        jz_put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

// Writes node id of a tree over source src compactly to jz_w; returns its
// height (containers on the deepest path); with jz_rec, its span and height.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_ser(dep: u64, id: u64, src: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let s = jz_wn;
    let k = jz_kind(id);
    let h = 0;
    if k == 3 {
        jz_put(34);
        jz_copy(src + jz_a(id), jz_b(id) - jz_a(id));
        jz_put(34);
    } else if k == 4 {
        jz_copy(src + jz_a(id), jz_b(id) - jz_a(id));
    } else if k == 5 {
        jz_put('t'); jz_put('r'); jz_put('u'); jz_put('e');
    } else if k == 6 {
        jz_put('f'); jz_put('a'); jz_put('l'); jz_put('s'); jz_put('e');
    } else if k == 7 {
        jz_put('n'); jz_put('u'); jz_put('l'); jz_put('l');
    } else if k == 2 {
        jz_put('[');
        let m = jz_a(id);
        let i = 0;
        while i < m fuel 16777216 {
            if i > 0 {
                jz_put(',');
            }
            let hc = jz_ser(dep - 1, j_kid(id, i), src);
            if hc > h {
                h = hc;
            }
            i = i + 1;
        }
        jz_put(']');
        h = h + 1;
    } else if k == 1 {
        jz_put('{');
        let m2 = jz_a(id);
        let j = 0;
        while j < m2 fuel 16777216 {
            if j > 0 {
                jz_put(',');
            }
            jz_ser(dep - 1, j_kid(id, 2 * j), src);
            jz_put(':');
            let hv = jz_ser(dep - 1, j_kid(id, 2 * j + 1), src);
            if hv > h {
                h = hv;
            }
            j = j + 1;
        }
        jz_put('}');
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_bytes_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 268435456 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Trees x (over source sx) and y (over sy) are equal.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_eq(dep: u64, x: u64, sx: u64, y: u64, sy: u64) -> u64 {
    if dep == 0 {
        return 0;
    }
    let k = jz_kind(x);
    if k != jz_kind(y) {
        return 0;
    }
    if k == 3 || k == 4 {
        let lx = jz_b(x) - jz_a(x);
        if lx != jz_b(y) - jz_a(y) {
            return 0;
        }
        return jz_bytes_eq(sx + jz_a(x), sy + jz_a(y), lx);
    }
    if k == 1 || k == 2 {
        let m = jz_nk(x);
        if m != jz_nk(y) {
            return 0;
        }
        let i = 0;
        while i < m fuel 33554432 {
            if jz_eq(dep - 1, j_kid(x, i), sx, j_kid(y, i), sy) == 0 {
                return 0;
            }
            i = i + 1;
        }
    }
    return 1;
}

// ---- hex and quantities: rq_* against j_hex_* ------------------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_ishex(c: u64) -> u64 {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return c - 'A' + 10;
}

// String node id (raw bytes in src) checked as a 0x hex string, its quoted
// form at q (qn bytes, quotes included) in some buffer.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_hexck(id: u64, src: u64, q: u64, qn: u64) -> u64 {
    let r = src + jz_a(id);
    let l = jz_b(id) - jz_a(id);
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
    let nb = (d + 1) / 2;
    if nb > JZ_BCAP {
        return 0;
    }
    jz_jin(src);
    let got = rq_hex(q, qn, jz_hx, JZ_BCAP);
    if got != nb {
        fz_fail(12);
    }
    if rq_hex_digits != d {
        fz_fail(13);
    }
    let jb = j_hex_bytes(id);
    if jz_bytes_eq(jb, jz_hx, nb) == 0 {
        fz_fail(12);
    }
    // significant digits
    let z = 0;
    while z < d && load8(r + 2 + z) == '0' fuel 268435456 {
        z = z + 1;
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_rq(dep: u64, id: u64, src: u64, b: u64, bl: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let s = jz_spw(id, 0);
    let e = jz_spw(id, 1);
    let h = jz_spw(id, 2);
    let k = jz_kind(id);
    if h <= 64 {
        if rq_skip(b + s, bl - s) != b + e {
            fz_fail(7);
        }
    }
    if k == 3 {
        if rq_str_end(b + s, bl - s) != b + e {
            fz_fail(11);
        }
        jz_hexck(id, src, b + s, e - s);
    }
    if k == 2 {
        let m = jz_a(id);
        if h <= 64 {
            let c = rq_elems(b + s, e - s);
            if c != m {
                fz_fail(9);
            }
            let i = 0;
            while i < m && i < 64 fuel 64 {
                let kid = j_kid(id, i);
                if rq_eo[i] != b + jz_spw(kid, 0) || rq_en[i] != jz_spw(kid, 1) - jz_spw(kid, 0) {
                    fz_fail(10);
                }
                i = i + 1;
            }
        }
        let j = 0;
        while j < m fuel 16777216 {
            jz_rq(dep - 1, j_kid(id, j), src, b, bl);
            j = j + 1;
        }
    }
    if k == 1 {
        let m2 = jz_a(id);
        if h <= 64 {
            let p = 0;
            while p < m2 && p < 64 fuel 64 {
                jz_getck(id, p, src, b, bl);
                p = p + 1;
            }
        }
        let q = 0;
        while q < 2 * m2 fuel 33554432 {
            jz_rq(dep - 1, j_kid(id, q), src, b, bl);
            q = q + 1;
        }
    }
    return 0;
}

// rq_get of pair p's key in object id finds the first pair with that key.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_getck(id: u64, p: u64, src: u64, b: u64, bl: u64) -> u64 {
    let key = j_kid(id, 2 * p);
    let ka = src + jz_a(key);
    let kl = jz_b(key) - jz_a(key);
    if kl > 4096 {
        return 0;
    }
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
    while f < p fuel 64 {
        let k2 = j_kid(id, 2 * f);
        if jz_b(k2) - jz_a(k2) == kl && jz_bytes_eq(src + jz_a(k2), ka, kl) == 1 {
            break;
        }
        f = f + 1;
    }
    let val = j_kid(id, 2 * f + 1);
    let s = jz_spw(id, 0);
    let e = jz_spw(id, 1);
    if rq_get(b + s, e - s, bufaddr(jz_key)) != 1 {
        fz_fail(8);
    }
    if rq_vo != b + jz_spw(val, 0) || rq_vn != jz_spw(val, 1) - jz_spw(val, 0) {
        fz_fail(8);
    }
    return 0;
}

// ---- string decoding round trip ------------------------------------------------

var jz_ns: u64;

// Decodes every string node of the tree (source src, sn bytes) into jz_dec
// and writes each decoded string with rj_str into one rj array.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_decs(dep: u64, id: u64, src: u64, sn: u64) -> u64 {
    if dep == 0 {
        fz_fail(31);
    }
    let k = jz_kind(id);
    if k == 3 {
        jz_src(src, sn);
        js_seek(jz_a(id) - 1);
        if js_tok != 7 {
            fz_fail(17);
        }
        let m = js_str();
        let o = 0;
        if jz_ns > 0 {
            o = load64(jz_dl + (jz_ns - 1) * 16) + load64(jz_dl + (jz_ns - 1) * 16 + 8);
        }
        if o + m > JZ_BCAP || jz_ns >= JZ_BCAP / 16 {
            fz_fail(31);
        }
        let i = 0;
        while i < m fuel 268435456 {
            store8(jz_dec + o + i, span_ld8(js_sb(), JS_CAP, i));
            i = i + 1;
        }
        store64(jz_dl + jz_ns * 16, o);
        store64(jz_dl + jz_ns * 16 + 8, m);
        jz_ns = wadd(jz_ns, 1);
        rj_str(jz_dec + o, m);
        return 0;
    }
    let n = jz_nk(id);
    let j = 0;
    while j < n fuel 33554432 {
        jz_decs(dep - 1, j_kid(id, j), src, sn);
        j = j + 1;
    }
    return 0;
}

// ---- the checks after an accepted parse (run in the child) -------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_doc(src: u64, sn: u64, root: u64) -> u64 {
    // serialize T1 -> B1 with spans
    jz_w = jz_b1;
    jz_wn = 0;
    jz_rec = 1;
    jz_ser(600, root, src);
    jz_rec = 0;
    let n1 = jz_wn;
    jz_phase(2);
    let r2 = jz_parse(jz_b1, n1);
    jz_phase(0);
    if jz_eq(600, root, src, r2, jz_b1) == 0 {
        fz_fail(5);
    }
    jz_w = jz_b2;
    jz_wn = 0;
    jz_ser(600, r2, jz_b1);
    if jz_wn != n1 || jz_bytes_eq(jz_b1, jz_b2, n1) == 0 {
        fz_fail(6);
    }
    jz_rq(600, root, src, jz_b1, n1);
    // strings: js_str -> rj_str -> j_parse -> js_str
    jz_ns = 0;
    rj_init();
    rj_arr();
    jz_decs(600, root, src, sn);
    rj_end_arr();
    if rj_full == 1 {
        return 0;
    }
    let rb = rj;
    let rn = rj_n;
    jz_phase(3);
    let r3 = jz_parse(rb, rn);
    jz_phase(0);
    if jz_kind(r3) != 2 || jz_a(r3) != jz_ns {
        fz_fail(18);
    }
    let i = 0;
    while i < jz_ns fuel 16777216 {
        let sn3 = j_kid(r3, i);
        jz_src(rb, rn);
        js_seek(jz_a(sn3) - 1);
        let m = js_str();
        let o = load64(jz_dl + i * 16);
        if m != load64(jz_dl + i * 16 + 8) {
            fz_fail(18);
        }
        let c = 0;
        while c < m fuel 268435456 {
            if span_ld8(js_sb(), JS_CAP, c) != load8(jz_dec + o + c) {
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
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_wait(pid: u64) -> u64 {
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
    let ph = load64(jz_shm);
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_rb() -> u64 {
    if jz_ip < jz_ie {
        let v = load8(jz_ip);
        jz_ip = wadd(jz_ip, 1);
        return v;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_more() -> u64 {
    return jz_ip < jz_ie && jz_ln < JZ_LOG - 8 && rj_n < JZ_BCAP / 2 && jz_lbn < JZ_BCAP - 8192;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_log(k: u64, v: u64, o: u64, l: u64) -> u64 {
    if jz_ln >= JZ_LOG {
        fz_fail(31);
    }
    jz_lk[jz_ln] = k;
    jz_lv[jz_ln] = v;
    jz_lo[jz_ln] = o;
    jz_ll[jz_ln] = l;
    jz_ln = wadd(jz_ln, 1);
    return jz_ln - 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_keyp(i: u64) -> u64 {
    if i == 0 { return bufaddr(jz_k0); }
    if i == 1 { return bufaddr(jz_k1); }
    if i == 2 { return bufaddr(jz_k2); }
    if i == 3 { return bufaddr(jz_k3); }
    if i == 4 { return bufaddr(jz_k4); }
    if i == 5 { return bufaddr(jz_k5); }
    if i == 6 { return bufaddr(jz_k6); }
    return bufaddr(jz_k7);
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_u64() -> u64 {
    let e = jz_rb();
    if e < 16 { return 0; }
    if e < 32 { return 1; }
    if e < 48 { return 18446744073709551615; }
    if e < 64 { return 9223372036854775808; }
    let v = 0;
    let n = 1 + e % 8;
    let i = 0;
    while i < n fuel 8 {
        v = (v << 8) | jz_rb();
        i = i + 1;
    }
    return v;
}

// n log bytes from the input (kind 0: raw, 1: UTF-8 text with escapes).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_lbytes(n: u64, text: u64) -> u64 {
    let o = jz_lbn;
    let i = 0;
    while i < n fuel 4096 {
        let c = jz_rb();
        if text == 0 {
            store8(jz_lb + jz_lbn, c);
            jz_lbn = wadd(jz_lbn, 1);
        } else if c < 0xc0 {
            let a = c & 127;
            if c >= 0x60 && c < 0x80 {
                a = c - 0x60;          // control bytes
            }
            store8(jz_lb + jz_lbn, a);
            jz_lbn = wadd(jz_lbn, 1);
        } else if c < 0xe0 {
            store8(jz_lb + jz_lbn, 0xc3);
            store8(jz_lb + jz_lbn + 1, 0x80 + (c & 63));
            jz_lbn = wadd(jz_lbn, 2);
        } else if c < 0xf0 {
            store8(jz_lb + jz_lbn, 0xe2);
            store8(jz_lb + jz_lbn + 1, 0x80 + (c & 15));
            store8(jz_lb + jz_lbn + 2, 0x80 + (c & 63));
            jz_lbn = wadd(jz_lbn, 3);
        } else {
            store8(jz_lb + jz_lbn, 0xf0);
            store8(jz_lb + jz_lbn + 1, 0x9f);
            store8(jz_lb + jz_lbn + 2, 0x98);
            store8(jz_lb + jz_lbn + 3, 0x80 + (c & 15));
            jz_lbn = wadd(jz_lbn, 4);
        }
        i = i + 1;
    }
    return o;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_gv(dep: u64) -> u64 {
    let c = jz_rb();
    let t = c % 10;
    if dep == 0 || jz_more() == 0 {
        t = 2 + c % 6;
    }
    if t == 0 {
        let n = jz_rb() % 6;
        jz_log(1, n, 0, 0);
        rj_obj();
        let i = 0;
        while i < n fuel 8 {
            let ki = jz_rb() % 8;
            rj_key(jz_keyp(ki));
            jz_log(9, ki, 0, 0);
            jz_gv(dep - 1);
            i = i + 1;
        }
        rj_end_obj();
        return 0;
    }
    if t == 1 {
        let m = jz_rb();
        if m < 250 {
            m = m % 6;
        } else {
            m = (m - 249) * 30;
        }
        jz_log(2, m, 0, 0);
        rj_arr();
        let j = 0;
        while j < m fuel 256 {
            jz_gv(dep - 1);
            j = j + 1;
        }
        rj_end_arr();
        return 0;
    }
    if t == 2 {
        let v = jz_u64();
        jz_log(3, v, 0, 0);
        rj_qty(v);
        return 0;
    }
    if t == 3 {
        let hn = jz_rb() % 48;
        let o = jz_lbytes(hn, 0);
        jz_log(4, 0, o, hn);
        rj_hex(jz_lb + o, hn);
        return 0;
    }
    if t == 4 {
        let sn = jz_rb() % 40;
        let o2 = jz_lbytes(sn, 1);
        jz_log(5, 0, o2, jz_lbn - o2);
        rj_str(jz_lb + o2, jz_lbn - o2);
        return 0;
    }
    if t == 5 {
        let v2 = jz_u64();
        jz_log(6, v2, 0, 0);
        rj_num(v2);
        return 0;
    }
    if t == 6 {
        let bv = jz_rb() & 1;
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
        let qn = jz_rb() % 40;
        let o3 = jz_lbytes(qn, 0);
        jz_log(10, 0, o3, qn);
        rj_qty_be(jz_lb + o3, qn);
        return 0;
    }
    // a deep chain of arrays around one value
    let d = jz_rb() % 90;
    jz_log(11, d, 0, 0);
    let a = 0;
    while a < d fuel 128 {
        rj_arr();
        a = a + 1;
    }
    jz_gv(0);
    a = 0;
    while a < d fuel 128 {
        rj_end_arr();
        a = a + 1;
    }
    return 0;
}

// "0x" + minimal lowercase hex of the be bytes at a (n), as a string
// node's raw bytes r (rl): 1 when equal.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_qtext(r: u64, rl: u64, a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(a + i) == 0 fuel 4096 {
        i = i + 1;
    }
    let k = 0;
    jz_tmp[0] = '0';
    jz_tmp[1] = 'x';
    k = 2;
    if i == n {
        jz_tmp[2] = '0';
        k = 3;
    } else {
        let first = 1;
        while i < n fuel 4096 {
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
    return jz_bytes_eq(r, bufaddr(jz_tmp), k);
}

var jz_li: u64;
var jz_be: [u8; 8];

// Walks tree id (over src, sn bytes) in document order against the log.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_gck(dep: u64, id: u64, src: u64, sn: u64) -> u64 {
    if dep == 0 || jz_li >= jz_ln {
        fz_fail(28);
    }
    let i = jz_li;
    jz_li = wadd(jz_li, 1);
    let lk = jz_lk[i];
    let k = jz_kind(id);
    let r = src + jz_a(id);
    let rl = wsub(jz_b(id), jz_a(id));   // a string's length (containers: unused)
    let q = wsub(r, 1);
    let qn = wadd(rl, 2);
    if lk == 1 {
        if k != 1 || jz_a(id) != jz_lv[i] {
            fz_fail(28);
        }
        let p = 0;
        while p < jz_lv[i] fuel 8 {
            let key = j_kid(id, 2 * p);
            let kp = jz_keyp(jz_lv[jz_li]);
            jz_li = wadd(jz_li, 1);
            let kl = 0;
            while load8(kp + kl) != 0 fuel 8 {
                kl = kl + 1;
            }
            if jz_kind(key) != 3 || jz_b(key) - jz_a(key) != kl || jz_bytes_eq(src + jz_a(key), kp, kl) == 0 {
                fz_fail(27);
            }
            jz_gck(dep - 1, j_kid(id, 2 * p + 1), src, sn);
            p = p + 1;
        }
        return 0;
    }
    if lk == 2 {
        if k != 2 || jz_a(id) != jz_lv[i] {
            fz_fail(28);
        }
        let e = 0;
        while e < jz_lv[i] fuel 256 {
            jz_gck(dep - 1, j_kid(id, e), src, sn);
            e = e + 1;
        }
        return 0;
    }
    if lk == 11 {
        let d = jz_lv[i];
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
        let v = jz_lv[i];
        let b = 0;
        while b < 8 fuel 8 {
            jz_be[b] = (v >> (56 - 8 * b)) & 255;
            b = b + 1;
        }
        if k != 3 || jz_qtext(r, rl, bufaddr(jz_be), 8) == 0 {
            fz_fail(21);
        }
        jz_jin(src);
        if j_hex_u64(id) != v {
            fz_fail(22);
        }
        let rv = rq_qty(q, qn);
        if rq_bad != 0 || rv != v {
            fz_fail(22);
        }
        return 0;
    }
    if lk == 4 {
        let o = jz_lo[i];
        let n = jz_ll[i];
        if k != 3 || rl != 2 + 2 * n || load8(r) != '0' || load8(r + 1) != 'x' {
            fz_fail(23);
        }
        let c = 0;
        while c < n fuel 64 {
            let bt = load8(jz_lb + o + c);
            if load8(r + 2 + 2 * c) != hex_nib(bt >> 4) || load8(r + 3 + 2 * c) != hex_nib(bt & 15) {
                fz_fail(23);
            }
            c = c + 1;
        }
        jz_jin(src);
        if jz_bytes_eq(j_hex_bytes(id), jz_lb + o, n) == 0 {
            fz_fail(23);
        }
        if rq_hex(q, qn, jz_hx, 4096) != n || jz_bytes_eq(jz_hx, jz_lb + o, n) == 0 {
            fz_fail(23);
        }
        return 0;
    }
    if lk == 5 {
        if k != 3 {
            fz_fail(24);
        }
        jz_src(src, sn);
        js_seek(jz_a(id) - 1);
        let m = js_str();
        let n2 = jz_ll[i];
        if m != n2 {
            fz_fail(24);
        }
        let c2 = 0;
        while c2 < m fuel 4096 {
            if span_ld8(js_sb(), JS_CAP, c2) != load8(jz_lb + jz_lo[i] + c2) {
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
        if j_num(id) != jz_lv[i] {
            fz_fail(25);
        }
        return 0;
    }
    if lk == 7 {
        if (jz_lv[i] == 1 && k != 5) || (jz_lv[i] == 0 && k != 6) {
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
        let o4 = jz_lo[i];
        let n4 = jz_ll[i];
        if k != 3 || jz_qtext(r, rl, jz_lb + o4, n4) == 0 {
            fz_fail(29);
        }
        // rq_word: the value left-padded to 32 bytes (n4 < 40: more than 64
        // significant digits fail)
        let z = 0;
        while z < n4 && load8(jz_lb + o4 + z) == 0 fuel 64 {
            z = z + 1;
        }
        let w = rq_word(q, qn, bufaddr(jz_w32));
        if n4 - z > 32 {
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
            if b2 >= 32 - (n4 - z) {
                want = load8(jz_lb + o4 + z + b2 - (32 - (n4 - z)));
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn jz_genmode(p: u64, n: u64) -> u64 {
    jz_ip = p + 1;
    jz_ie = p + n;
    jz_ln = 0;
    jz_lbn = 0;
    rj_init();
    jz_gv(24);
    if rj_full == 1 || rj_n >= JZ_BCAP {
        return 0;
    }
    let gn = rj_n;
    let i = 0;
    while i < gn fuel 8388608 {
        store8(jz_g + i, load8(rj + i));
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
    let root = jz_parse(jz_g, gn);
    jz_phase(0);
    jz_li = 0;
    jz_gck(200, root, jz_g, gn);
    if jz_li != jz_ln {
        fz_fail(28);
    }
    jz_doc(jz_g, gn, root);
    exit(0);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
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
        let c = load8(p + e - 1);
        if c != 32 && c != 9 && c != 10 && c != 13 {
            break;
        }
        e = e - 1;
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid != 0 {
        if pid > 18446744073709547520 {
            fz_fail(31);
        }
        return jz_wait(pid);
    }
    // child: heights first (jz_ser records them), then rq_skip(input)
    jz_w = jz_b1;
    jz_wn = 0;
    jz_rec = 1;
    let h = jz_ser(600, root, p);
    jz_rec = 0;
    if h <= 64 && re != p + e {
        fz_fail(1);
    }
    jz_doc(p, n, root);
    exit(0);
    return 0;
}
