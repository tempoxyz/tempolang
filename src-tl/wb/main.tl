// wb: the language workbench's command line (docs/WORKBENCH.md). Every
// command reads a language definition (a .syn file, and a .bind file for
// the binding commands) and a program on stdin:
//
//   wb gen SYN              the tables the definition generates: the lexer
//                           table, the productions with their levels
//   wb tokens SYN           the tokens: line, kind, text
//   wb parse SYN            the tree, as an ATerm
//   wb check SYN            parse only: "ok TOKENS NODES"
//   wb print SYN            the tree printed back, every token on its
//                           source line (tests/wb relexes it with tl0c)
//   wb parens SYN           the same, every operator in brackets
//   wb unparen SYN          the same, brackets only where levels need them
//   wb emit SYN             the tables as a tl0 module (wb/emit.tl), which
//                           wb/embed.tl loads: src-tl/wb/gen/<language>.tl
//
// The binding and desugaring commands are wb_cli2's (wb/cli.tl).

var wb_cmds: [u8; 64] = "gen tokens parse check print parens unparen emit ";
var wb_cmo: [u64; 16];
var wb_cml: [u64; 16];

@total fn wb_cmd_init() -> u64 {
    let i = 0;
    let k = 0;
    let s = 0;
    while i < 64 && k < 16 fuel 64 {
        let c = wb_cmds[i];
        if c == 0 {
            break;
        }
        if c == ' ' {
            if i < s {
                return 0;
            }
            wb_cmo[k] = s;
            wb_cml[k] = i - s;
            k = k + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether the NUL-terminated string at a is command k of wb_cmds.
@total fn wb_is(a: u64, k: u64) -> u64 {
    if k >= 16 || a > 140737488355328 {
        return 0;
    }
    let o = wb_cmo[k];
    let l = wb_cml[k];
    if o > 64 || l > 16 {
        return 0;
    }
    let j = 0;
    while j < l && j < 16 fuel 16 {
        let x = o + j;
        if x >= 64 {
            return 0;
        }
        if load8(a + j) != wb_cmds[x] {
            return 0;
        }
        j = j + 1;
    }
    return load8(a + l) == 0;
}

// The definition's tables.
fn wb_gen() -> u64 {
    let i = 0;
    while i < n_gs && i < WG_NAMES fuel WG_NAMES {
        if gs_kind[i] == GS_LEX {
            put('t');
            put(' ');
            wg_putp(gs_s[i], gs_l[i]);
            put(' ');
            put_num(i);
            put('\n');
        }
        i = i + 1;
    }
    let k = 0;
    while k < n_gl && k < WG_LITS fuel WG_LITS {
        put('l');
        put(' ');
        put_num(WT_LIT0 + k);
        put(' ');
        wg_putp(gl_s[k], gl_l[k]);
        if gl_word[k] {
            put(' ');
            put('w');
        }
        if gl_res[k] {
            put(' ');
            put('r');
        }
        put('\n');
        k = k + 1;
    }
    let p = 0;
    while p < n_gp && p < WG_PRODS fuel WG_PRODS {
        put('p');
        put(' ');
        let s = gp_sort[p];
        if s < WG_NAMES {
            wg_putp(gs_s[s], gs_l[s]);
        }
        put('.');
        wg_putp(gp_cs[p], gp_cl[p]);
        put(' ');
        put('o');
        put_num(gp_op[p]);
        put(' ');
        put('l');
        put_num(gp_lv[p]);
        put(' ');
        put('a');
        put_num(gp_as[p]);
        put('\n');
        p = p + 1;
    }
    return 0;
}

fn wb_tokens() -> u64 {
    let i = 0;
    while i < n_wt && i < WT_CAP fuel WT_CAP {
        put_num(wt_line[i]);
        put(' ');
        let k = wt_k[i];
        if k == WT_EOF {
            put('$');
        } else if k >= WT_LIT0 {
            put('l');
        } else if k < WG_NAMES {
            wg_putp(gs_s[k], gs_l[k]);
        }
        put(' ');
        wl_put_tok(i);
        put('\n');
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    wb_cmd_init();
    if argc() < 3 {
        exit(2);
    }
    let cmd = sys_argv(1);
    wg_load(sys_argv(2));
    if wb_is(cmd, 0) {
        wb_gen();
        flush();
        return 0;
    }
    if wb_is(cmd, 7) {
        we_emit();
        flush();
        return 0;
    }
    read_all();
    wl_lex();
    if wb_is(cmd, 1) {
        wb_tokens();
        flush();
        return 0;
    }
    let r = wp_parse();
    wq_init();
    if wb_is(cmd, 2) {
        wd_node(WQ_DEPTH, r);
        put('\n');
    } else if wb_is(cmd, 3) {
        put('o');
        put('k');
        put(' ');
        put_num(n_wt);
        put(' ');
        put_num(n_wn);
        put('\n');
    } else if wb_is(cmd, 4) || wb_is(cmd, 5) || wb_is(cmd, 6) {
        wq_keep = 1;
        if wb_is(cmd, 5) {
            wq_paren = 1;
        }
        if wb_is(cmd, 6) {
            wq_paren = 2;
        }
        wq_node(WQ_DEPTH, r, 0);
        wq_finish();
    } else {
        return wb_cli2(cmd, r);
    }
    flush();
    return 0;
}
