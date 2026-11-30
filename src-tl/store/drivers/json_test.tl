// Re-serializes the JSON on stdin as minified JSON with keys in input
// order, strings escaped like Python's json.dumps(ensure_ascii=False) and
// numbers copied verbatim. Build: rt.tl lib/json.tl
// store/drivers/json_test.tl. tests/store/json_test.sh diffs it against
// python3 json.dumps(separators=(",",":"), ensure_ascii=False).

fn jt_str() -> u64 {
    let n = js_str();
    if n > JS_CAP {
        js_fail();
        return 0;
    }
    put(34);
    let k = 0;
    while k < n && k < JS_CAP fuel JS_STEPS {
        let b = span_ld8(js_sb(), JS_CAP, k);
        if b == 34 || b == 92 {
            put(92);
            put(b);
        } else if b == 10 {
            put(92);
            put('n');
        } else if b == 13 {
            put(92);
            put('r');
        } else if b == 9 {
            put(92);
            put('t');
        } else if b == 8 {
            put(92);
            put('b');
        } else if b == 12 {
            put(92);
            put('f');
        } else if b < 32 {
            put(92);
            put('u');
            put('0');
            put('0');
            js_put_hex(b);
        } else {
            put(b);
        }
        k = k + 1;
    }
    put(34);
    return 0;
}

// dep counts the levels left: JT_REC at the top, so a value more than
// JS_DEPTH deep fails at the same token as the old d > JS_DEPTH check.
const JT_REC = 513;

@rec(JT_REC) fn jt_value(dep: u64) -> u64 {
    if dep == 0 {
        js_pos = js_t0;
        js_fail();
        return 0;
    }
    let t = js_tok;
    if t == JS_STR {
        jt_str();
        js_next();
        return 0;
    }
    if t == JS_NUM || t == JS_TRUE || t == JS_FALSE || t == JS_NULL {
        js_put_raw(js_s, js_e);
        js_next();
        return 0;
    }
    if t == JS_LBRACK {
        put('[');
        js_next();
        if js_tok == JS_RBRACK {
            put(']');
            js_next();
            return 0;
        }
        let lp = 0;
        while lp < JS_STEPS fuel JS_STEPS {
            lp = lp + 1;
            jt_value(dep - 1);
            if js_tok == JS_COMMA {
                put(',');
                js_next();
                continue;
            }
            js_want(JS_RBRACK);
            put(']');
            return 0;
        }
    }
    if t == JS_LBRACE {
        put('{');
        js_next();
        if js_tok == JS_RBRACE {
            put('}');
            js_next();
            return 0;
        }
        let lp = 0;
        while lp < JS_STEPS fuel JS_STEPS {
            lp = lp + 1;
            if js_tok != JS_STR {
                js_pos = js_t0;
                js_fail();
            }
            jt_str();
            js_next();
            js_want(JS_COLON);
            put(':');
            jt_value(dep - 1);
            if js_tok == JS_COMMA {
                put(',');
                js_next();
                continue;
            }
            js_want(JS_RBRACE);
            put('}');
            return 0;
        }
    }
    js_pos = js_t0;
    js_fail();
    return 0;
}

fn main() -> u64 {
    js_init();
    jt_value(JT_REC);
    js_end();
    put(10);
    flush();
    return 0;
}
@kinds("a test or tool driver: compares its JS_ kinds as numbers");
