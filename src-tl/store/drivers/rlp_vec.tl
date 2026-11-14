// RLPTests (ethereum/tests RLPTests/rlptest.json, invalidRLPTest.json,
// RandomRLPTests/*.json) on stdin to lines. Build: rt.tl lib/json.tl
// store/drivers/rlp_vec.tl. Per test: 'T <name>'; for a valid test whose
// "in" is a value (not the string "VALID"), 'I <tree>', the input to
// encode: a byte string in hex ('-' when empty; strings are their bytes,
// integers and "#<decimal>" big integers their minimal big-endian bytes) or
// '[' items ']', tokens separated by one space; then 'V <out hex>' for a
// valid test or 'X <out hex>' when "in" is "INVALID" (out must fail to
// decode).

fn rv_tree(d: u64) -> u64 {
    if d > JS_DEPTH {
        js_pos = js_t0;
        js_fail();
    }
    if js_tok == JS_NUM {
        js_put_quantity(0);
        js_next();
        return 0;
    }
    if js_tok == JS_STR {
        let n = js_str();
        if n >= 1 && load8(js_scratch) == '#' {
            js_put_quantity(1);
        } else {
            js_put_bytes(js_scratch, n);
        }
        js_next();
        return 0;
    }
    js_want(JS_LBRACK);
    put('[');
    if js_tok != JS_RBRACK {
        while 1 fuel JS_STEPS {
            put(' ');
            rv_tree(d + 1);
            if js_tok == JS_COMMA {
                js_next();
                continue;
            }
            break;
        }
    }
    js_want(JS_RBRACK);
    put(' ');
    put(']');
    return 0;
}

fn rv_test() -> u64 {
    let name = js_t0;
    js_want(JS_STR);
    js_want(JS_COLON);
    let in_at = JS_NONE;
    let out_at = JS_NONE;
    js_want(JS_LBRACE);
    if js_tok != JS_RBRACE {
        while 1 fuel JS_STEPS {
            let k_in = js_str_is(2, js_w('i', 'n', 0, 0, 0, 0, 0, 0));
            let k_out = js_str_is(3, js_w('o', 'u', 't', 0, 0, 0, 0, 0));
            js_want(JS_STR);
            js_want(JS_COLON);
            if k_in {
                in_at = js_t0;
            }
            if k_out {
                out_at = js_t0;
            }
            js_skip_value();
            if js_tok == JS_COMMA {
                js_next();
                continue;
            }
            break;
        }
    }
    js_want(JS_RBRACE);
    let resume = js_t0;
    if in_at == JS_NONE || out_at == JS_NONE {
        js_pos = resume;
        js_fail();
    }
    js_seek(name);
    put('T');
    put(' ');
    js_put_text();
    put(10);
    js_seek(in_at);
    let invalid = js_str_is(7, js_w('I', 'N', 'V', 'A', 'L', 'I', 'D', 0));
    let marker = js_str_is(5, js_w('V', 'A', 'L', 'I', 'D', 0, 0, 0));
    if !invalid && !marker {
        put('I');
        put(' ');
        rv_tree(0);
        put(10);
    }
    js_seek(out_at);
    if invalid {
        put('X');
    } else {
        put('V');
    }
    put(' ');
    js_put_hexstr();
    put(10);
    js_seek(resume);
    return 0;
}

fn main() -> u64 {
    js_init();
    js_want(JS_LBRACE);
    if js_tok != JS_RBRACE {
        while 1 fuel JS_STEPS {
            rv_test();
            if js_tok == JS_COMMA {
                js_next();
                continue;
            }
            break;
        }
    }
    js_want(JS_RBRACE);
    js_end();
    flush();
    return 0;
}
@legacy;
