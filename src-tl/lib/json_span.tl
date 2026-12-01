// Checked span accessors over lib/json.tl for code that holds no raw
// pointers (the fuzz harness src-tl/tests/fuzz/json.tl). A file of its own:
// tl0c emits every function it is given, so these stay out of the node
// builds (which link lib/json.tl) and leave their ELFs unchanged.

// The "0x.." node n's bytes as a span of m bytes: when m == j_hex_len(n),
// the bytes j_hex_bytes(n) returns, decoded by checked code into a fresh
// arena buffer (an odd digit count gets a leading 0 nibble); for any other
// m, a fresh m-byte buffer left undecoded (no halt: callers compare
// j_hex_len(n) first).
@span(return, m) fn j_hex_span(n: u64, m: u64) -> u64 {
    let d = j_hex_digits(n);
    let buf = arena_alloc(m);
    if m != j_hex_len(n) || d > JS_CAP {
        return buf;
    }
    let p = j_sptr(n, 2, d);
    let odd = d % 2;
    let o = 0;
    while o < m && o <= JS_CAP fuel J_STEPS {
        let q = 2 * o + 1 - odd;     // the low nibble's digit
        let v = 0;
        if q < d {
            v = js_hexval(span_ld8(p, d, q)) & 15;
        }
        if q >= 1 {
            let h = q - 1;           // the high nibble's digit
            if h < d {
                v = v + (js_hexval(span_ld8(p, d, h)) & 15) * 16;
            }
        }
        span_st8(buf, m, o, v);
        o = o + 1;
    }
    return buf;
}
