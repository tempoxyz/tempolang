// wb trees: the ATerm dump of a wb/parse.tl tree and the printer that
// turns any tree (parsed, desugared or renamed) back into text from the
// same productions.
//
// The printer walks a node's production symbol by symbol: a literal
// prints its text, a child prints itself. Kept lines (wq_keep): a token
// goes on its source line (synthesized ones on the current line), so
// the text relexes to the source's tokens on the source's lines, which
// tests/wb checks with tl0c's own lexer. Brackets (a production marked
// {bracket}, such as tl0's parentheses): wq_paren 0 prints them as
// parsed; 1 prints every operator node in brackets (the precedence
// oracle); 2 drops parsed brackets and adds them only where the priority
// levels need them (an operand whose level is below what its place
// needs); 3 keeps parsed brackets and adds them where levels need them,
// so a tree a desugaring built prints correctly.

const WQ_DEPTH = 4000;

var wq_line: u64;
var wq_used: u64;
var wq_cur: u64;
var wq_keep: u64;
var wq_paren: u64;
// The bracket production of each sort (+ 1, 0 none).
var wq_br: [u64; WG_NAMES];
// Renaming (wb/bind.tl): per token, a new name id + 1 (0: unchanged).
var wq_ren: [u64; WT_CAP];
var wq_renon: u64;

@total fn wq_init() -> u64 {
    let p = 0;
    while p < n_gp && p < WG_PRODS fuel WG_PRODS {
        let s = gp_sort[p];
        if gp_br[p] && s < WG_NAMES {
            wq_br[s] = p + 1;
        }
        p = p + 1;
    }
    wq_line = 1;
    wq_used = 0;
    wq_cur = 0;
    return 0;
}

// Before text that starts on source line ln (0: synthesized): newlines to
// reach it when lines are kept, else a separating space.
@total fn wq_at(ln: u64) -> u64 {
    if wq_keep && ln != 0 {
        let it = 0;
        while wq_line < ln && it < MAX_SRC fuel MAX_SRC {
            it = it + 1;
            put('\n');
            wq_line = wq_line + 1;
            wq_used = 0;
        }
    }
    if wq_used {
        put(' ');
    }
    wq_used = 1;
    return 0;
}

@total fn wq_count_lines(s: u64, e: u64) -> u64 {
    let n = wl_lines(s, e);
    wq_line = wadd(wq_line, n);
    return 0;
}

// Print literal l; it stands for the source token wq_cur when the node
// came from the source (src 1).
@total fn wq_lit(l: u64, src1: u64) -> u64 {
    let ln = 0;
    let t = wq_cur;
    if src1 && t < n_wt && t < WT_CAP {
        ln = wt_line[t];
        wq_cur = t + 1;
    }
    wq_at(ln);
    if l < WG_LITS {
        wg_putp(gl_s[l], gl_l[l]);
    }
    return 0;
}

// The printed form of renamed name id k (wb/bind.tl's).
var wq_rn_s: [u64; WT_CAP];
var wq_rn_l: [u64; WT_CAP];

@total fn wq_tok(t: u64) -> u64 {
    if t >= n_wt || t >= WT_CAP {
        return 0;
    }
    wq_at(wt_line[t]);
    wq_cur = t + 1;
    let r = wq_ren[t];
    if wq_renon && r != 0 && r <= WT_CAP {
        let k = r - 1;
        if k < WT_CAP {
            wg_putp(wq_rn_s[k], wq_rn_l[k]);
            return 0;
        }
    }
    put_src(wt_s[t], wt_e[t]);
    wq_count_lines(wt_s[t], wt_e[t]);
    return 0;
}

// The priority level of node n (0: not an operator).
@total fn wq_level(n: u64) -> u64 {
    if n >= WN_CAP {
        return 0;
    }
    let p = wn_p[n];
    if p >= WG_PRODS || p >= n_gp {
        return 0;
    }
    if gp_op[p] == GP_PLAIN {
        return 0;
    }
    return gp_lv[p];
}

// Whether node n is a parsed bracket (a production marked {bracket}).
@total fn wq_isbr(n: u64) -> u64 {
    if n >= WN_CAP {
        return 0;
    }
    let p = wn_p[n];
    if p >= WG_PRODS || p >= n_gp {
        return 0;
    }
    return gp_br[p];
}

// Print node n where its place needs level min (0: anything).
@rec(WQ_DEPTH) fn wq_node(dep: u64, n: u64, min: u64) -> u64 {
    if dep == 0 || n >= WN_CAP || n >= n_wn {
        return 0;
    }
    let p = wn_p[n];
    let src1 = wn_t0[n] != WG_NONE;
    if src1 && wq_keep {
        wq_cur = wn_t0[n];
    }
    if p == WN_TOK {
        return wq_tok(wn_a[n]);
    }
    if p == WN_NONE {
        return 0;
    }
    if p == WN_LIST {
        return wq_list(dep - 1, n, WG_NONE, 0);
    }
    if p >= WG_PRODS || p >= n_gp {
        return 0;
    }
    if wq_paren == 2 && gp_br[p] {
        // A parsed bracket: its operand alone, bracketed again only if
        // its place needs it.
        return wq_node(dep - 1, wn_kid(n, 0), min);
    }
    let lv = gp_lv[p];
    let s = gp_sort[p];
    let wrap = 0;
    if gp_op[p] != GP_PLAIN && s < WG_NAMES && wq_br[s] != 0 {
        if wq_paren == 1 || (wq_paren >= 2 && lv < min) {
            wrap = wq_br[s];
        }
    }
    if wrap != 0 {
        wq_open(wrap - 1);
    }
    let y0 = gp_y0[p];
    let ny = gp_ny[p];
    let j = 0;
    let kid = 0;
    while j < ny && j < WG_SYMS fuel WG_SYMS {
        let y = y0 + j;
        if y >= WG_SYMS {
            return 0;
        }
        let k = gy_k[y];
        if k == GY_LIT {
            wq_lit(gy_a[y], src1);
        } else {
            let c = wn_kid(n, kid);
            if kid < WK_CAP {
                kid = kid + 1;
            }
            let m = 0;
            if lv != 0 && gp_op[p] != GP_PLAIN {
                if j == 0 && gp_op[p] == GP_LEFT {
                    m = lv;
                    if gp_as[p] == GA_RIGHT && lv < WG_PRODS {
                        m = lv + 1;
                    }
                } else if j + 1 == ny && k == GY_NAME && gy_a[y] == s {
                    m = lv;
                    if gp_op[p] == GP_LEFT && gp_as[p] != GA_RIGHT && lv < WG_PRODS {
                        m = lv + 1;
                    }
                }
            }
            if k == GY_OPT && gy_lit[y] && c < WN_CAP && wn_p[c] == WN_TOK {
                // An optional literal that is present.
                wq_lit(gy_a[y], src1);
            } else if (k == GY_SSTAR || k == GY_SPLUS) && c < WN_CAP && wn_p[c] == WN_LIST {
                if src1 && wq_keep && wn_t0[c] != WG_NONE {
                    wq_cur = wn_t0[c];
                }
                wq_list(dep - 1, c, gy_sep[y], gy_sepn[y]);
            } else {
                wq_node(dep - 1, c, m);
            }
        }
        j = j + 1;
    }
    if wrap != 0 {
        wq_close(wrap - 1);
    }
    return 0;
}

// After a kept-lines print: newlines up to the end-of-input token's line,
// so the text ends on the line the source ends on.
@total fn wq_finish() -> u64 {
    let n = n_wt;
    if n == 0 || n > WT_CAP {
        put('\n');
        return 0;
    }
    let ln = wt_line[n - 1];
    let it = 0;
    while wq_line < ln && it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        put('\n');
        wq_line = wq_line + 1;
    }
    if it == 0 {
        put('\n');
    }
    return 0;
}

// The first and last literal of bracket production b.
@total fn wq_open(b: u64) -> u64 {
    if b >= WG_PRODS {
        return 0;
    }
    let y = gp_y0[b];
    if y >= WG_SYMS {
        return 0;
    }
    let l = gy_a[y];
    if gy_k[y] == GY_LIT && l < WG_LITS {
        wq_at(0);
        wg_putp(gl_s[l], gl_l[l]);
        wq_used = 0;
    }
    return 0;
}

@total fn wq_close(b: u64) -> u64 {
    if b >= WG_PRODS {
        return 0;
    }
    let ny = gp_ny[b];
    let y0 = gp_y0[b];
    if ny == 0 || y0 > WG_SYMS || ny > WG_SYMS {
        return 0;
    }
    let y = y0 + ny - 1;
    if y < WG_SYMS && gy_k[y] == GY_LIT {
        let l = gy_a[y];
        if l < WG_LITS {
            wg_putp(gl_s[l], gl_l[l]);
        }
    }
    return 0;
}

// A list node: its children, with separator literal sep between them
// (WG_NONE: none; sepn 1: sep is a token sort whose source tokens print).
@rec(WQ_DEPTH) fn wq_list(dep: u64, n: u64, sep: u64, sepn: u64) -> u64 {
    if dep == 0 || n >= WN_CAP {
        return 0;
    }
    let src1 = wn_t0[n] != WG_NONE;
    let nk = wn_n[n];
    let i = 0;
    while i < nk && i < WK_CAP fuel WK_CAP {
        if i > 0 && sep != WG_NONE {
            if sepn {
                let t = wq_cur;
                if src1 && t < n_wt && t < WT_CAP {
                    wq_tok(t);
                } else {
                    // A synthesized token separator: a newline.
                    put('\n');
                    wq_line = wadd(wq_line, 1);
                    wq_used = 0;
                }
            } else {
                wq_lit(sep, src1);
            }
        }
        wq_node(dep - 1, wn_kid(n, i), 0);
        i = i + 1;
    }
    return 0;
}

// ---- the ATerm dump ----

@total fn wd_str(s: u64, e: u64) -> u64 {
    put('"');
    let i = s;
    while i < e && i < MAX_SRC fuel MAX_SRC {
        let c = src[i];
        if c == '"' || c == '\\' {
            put('\\');
        }
        if c == '\n' {
            put('\\');
            put('n');
        } else {
            put(c);
        }
        i = i + 1;
    }
    put('"');
    return 0;
}

// Node n as an ATerm: Ctor(kid, ...), [kid, ...], "token", None.
@rec(WQ_DEPTH) fn wd_node(dep: u64, n: u64) -> u64 {
    if dep == 0 || n >= WN_CAP || n >= n_wn {
        return 0;
    }
    let p = wn_p[n];
    if p == WN_TOK {
        let t = wn_a[n];
        if t < n_wt && t < WT_CAP {
            let rr = wq_ren[t];
            if wq_renon && rr != 0 && rr <= WT_CAP {
                let k = rr - 1;
                put('"');
                if k < WT_CAP {
                    wg_putp(wq_rn_s[k], wq_rn_l[k]);
                }
                put('"');
                return 0;
            }
            wd_str(wt_s[t], wt_e[t]);
        }
        return 0;
    }
    if p == WN_NONE {
        put('N');
        put('o');
        put('n');
        put('e');
        return 0;
    }
    let close = ')';
    if p == WN_LIST {
        put('[');
        close = ']';
    } else {
        if p >= WG_PRODS {
            return 0;
        }
        wg_putp(gp_cs[p], gp_cl[p]);
        put('(');
    }
    let nk = wn_n[n];
    let i = 0;
    while i < nk && i < WK_CAP fuel WK_CAP {
        if i > 0 {
            put(',');
        }
        wd_node(dep - 1, wn_kid(n, i));
        i = i + 1;
    }
    put(close);
    return 0;
}
