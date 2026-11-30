// wbref: tl0c's own reading of a tl0 program (tests/wb compares wb's
// generated front end against it). Built from tlc's files without tlc.tl
// (src-tl/tests/wbref.files), so it reads exactly what tl0c reads:
//
//   wbref tokens    every token after tl0c's lexer (src-tl/tl0c/lex.tl,
//                   sugar rewritten first): line, kind (I N S P $), value
//                   (an identifier's spelling, a number's value, a
//                   string's bytes, a punctuator's text)
//   wbref scope     every identifier after tl0c's file scopes
//                   (src-tl/tl0c/scope.tl): ordinal, line, symbol

// flow.tl's diagnostics flush; tlc.tl, which defines it for tlc, is not in
// this build.
@total fn tlc_eflush() -> u64 {
    sys_write_part(2, bufaddr(out), 0, n_out);
    n_out = 0;
    return 0;
}

var wr_cmds: [u8; 16] = "tokens scope ";
var wr_punct: [u8; 96] = "->==!=<=>=<<>>&&||(){}[];:,.+-*/%&|^!<>=@";

@total fn wr_is(a: u64, k: u64) -> u64 {
    if a > 140737488355328 {
        return 0;
    }
    let o = 0;
    let l = 6;
    if k == 1 {
        o = 7;
        l = 5;
    }
    let j = 0;
    while j < l && j < 8 fuel 8 {
        let x = o + j;
        if x >= 16 {
            return 0;
        }
        if load8(a + j) != wr_cmds[x] {
            return 0;
        }
        j = j + 1;
    }
    return load8(a + l) == 0;
}

@total fn wr_sym(y: u64) -> u64 {
    if y >= SYM_CAP {
        return 0;
    }
    let s = sym_start[y];
    let l = sym_len[y];
    if s > POOL_CAP {
        return 0;
    }
    let j = 0;
    while j < l && j < 4096 fuel 4096 {
        let p = s + j;
        if p >= POOL_CAP {
            return 0;
        }
        put(sym_pool[p]);
        j = j + 1;
    }
    return 0;
}

@total fn wr_hex(c: u64) -> u64 {
    let h = (c >> 4) & 15;
    let l = c & 15;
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

fn wr_tokens() -> u64 {
    let i = 0;
    while i < t0_n_tok && i < MAX_TOK fuel MAX_TOK {
        put_num(tok_line[i]);
        put(' ');
        let k = tok_kind[i];
        let v = tok_val[i];
        if k == TK_IDENT {
            put('I');
            put(' ');
            wr_sym(v);
        } else if k == TK_NUM {
            put('N');
            put(' ');
            put_num(v);
        } else if k == TK_STR {
            put('S');
            put(' ');
            let n = tok_len[i];
            if v <= STR_CAP {
                let j = 0;
                while j < n && j < STR_CAP fuel STR_CAP {
                    let p = v + j;
                    if p >= STR_CAP {
                        break;
                    }
                    wr_hex(str_pool[p]);
                    j = j + 1;
                }
            }
        } else if k == TK_P {
            put('P');
            put(' ');
            // P_ARROW..P_OROR are two bytes, the rest one.
            if v <= P_OROR {
                let o = 2 * v;
                if o + 1 < 96 {
                    put(wr_punct[o]);
                    put(wr_punct[o + 1]);
                }
            } else if v <= P_AT {
                let o = 18 + v - P_LP;
                if o < 96 {
                    put(wr_punct[o]);
                }
            }
        } else {
            put('$');
        }
        put('\n');
        i = i + 1;
    }
    return 0;
}

fn wr_scope() -> u64 {
    t0_scope();
    let n = 0;
    let i = 0;
    while i < t0_n_tok && i < MAX_TOK fuel MAX_TOK {
        if tok_kind[i] == TK_IDENT {
            put_num(n);
            put(' ');
            put_num(tok_line[i]);
            put(' ');
            put_num(tok_val[i]);
            put('\n');
            if n < MAX_TOK {
                n = n + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(2);
    }
    let cmd = sys_argv(1);
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    if wr_is(cmd, 0) {
        wr_tokens();
    } else if wr_is(cmd, 1) {
        wr_scope();
    } else {
        exit(2);
    }
    flush();
    return 0;
}
