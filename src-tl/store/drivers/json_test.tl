// Re-serializes the JSON on stdin as minified JSON with keys in input
// order, strings escaped like Python's json.dumps(ensure_ascii=False) and
// numbers copied verbatim. Build: rt.tl lib/json.tl
// store/drivers/json_test.tl. tests/store/json_test.sh diffs it against
// python3 json.dumps(separators=(",",":"), ensure_ascii=False).

fn jt_err(p: u64) -> u64 {
    flush();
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
    let n = 1;
    let t = p / 10;
    while n < 20 && t > 0 fuel 20 {
        t = t / 10;
        n = n + 1;
    }
    let v = p;
    let j = 0;
    while j < n fuel 20 {
        js_msg[19 + (n - j)] = '0' + v % 10;
        v = v / 10;
        j = j + 1;
    }
    js_msg[20 + n] = 10;
    js_ewrite(21 + n);
    return 1;
}

fn jt_str() -> u64 {
    let n = js_str();
    if n > JS_CAP {
        return jt_err(js_pos);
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
        return jt_err(js_pos);
    }
    let t = js_tok;
    if t == JsTok.Str {
        if jt_str() != 0 { return 1; }
        js_next();
        return 0;
    }
    if t == JsTok.Num || t == JsTok.True || t == JsTok.False || t == JsTok.Null {
        js_put_raw(js_s, js_e);
        js_next();
        return 0;
    }
    if t == JsTok.LBrack {
        put('[');
        js_next();
        if js_tok == JsTok.RBrack {
            put(']');
            js_next();
            return 0;
        }
        let lp = 0;
        while lp < JS_STEPS fuel JS_STEPS {
            lp = lp + 1;
            if jt_value(dep - 1) != 0 { return 1; }
            if js_tok == JsTok.Comma {
                put(',');
                js_next();
                continue;
            }
            js_want(JsTok.RBrack);
            put(']');
            return 0;
        }
    }
    if t == JsTok.LBrace {
        put('{');
        js_next();
        if js_tok == JsTok.RBrace {
            put('}');
            js_next();
            return 0;
        }
        let lp = 0;
        while lp < JS_STEPS fuel JS_STEPS {
            lp = lp + 1;
            if js_tok != JsTok.Str {
                js_pos = js_t0;
                return jt_err(js_pos);
            }
            if jt_str() != 0 { return 1; }
            js_next();
            js_want(JsTok.Colon);
            put(':');
            if jt_value(dep - 1) != 0 { return 1; }
            if js_tok == JsTok.Comma {
                put(',');
                js_next();
                continue;
            }
            js_want(JsTok.RBrace);
            put('}');
            return 0;
        }
    }
    js_pos = js_t0;
    return jt_err(js_pos);
}

fn main() -> u64 {
    js_init();
    if jt_value(JT_REC) != 0 {
        return 1;
    }
    js_end();
    put(10);
    flush();
    return 0;
}
