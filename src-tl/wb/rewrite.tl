// wb rewriting: desugarings as tree rewrite rules (a .ds file, docs/
// WORKBENCH.md), applied to a wb/parse.tl tree before printing. A rule
// matches a node by pattern and builds its replacement from a template;
// the printer (wb/tree.tl, brackets by level) turns the result into
// plain text. Lines:
//
//     Stmt.AddAssign(p, e) -> Stmt.Assign(p, Exp.Add(p, e))
//     step: Stmt.Continue -> list(Stmt.Assign(..), Stmt.Continue)
//     stop step Stmt.While Stmt.For
//
// Terms: Sort.Ctor(t, ...) (Sort.Ctor alone: no children), a variable
// (a word; bound by the pattern, the same subtree wherever it is used),
// _ (anything), "text" (a token with that text: in a pattern, a token
// spelled so; in a template, a new token of the token sort its place
// needs), None (an absent optional), list(t, ...) (a list; a rule whose
// template is a list, in a list, is spliced into it), cat(l, ...) (lists
// joined) and rewrite(t, SET) (t rewritten top-down by the rules of SET,
// which see this rule's variables, not descending into SET's stop
// constructors). Rules without a set name are the main set, applied
// bottom-up over the whole tree; the first matching rule wins.

const RW_T = 65536;
const RW_RULES = 1024;
const RW_VARS = 256;
const RW_SETS = 64;
const RW_DEPTH = 3000;

const RT_CTOR = 1;
const RT_VAR = 2;
const RT_ANY = 3;
const RT_STR = 4;
const RT_NONE = 5;
const RT_LIST = 6;
const RT_CAT = 7;
const RT_RW = 8;

var rt_k: [u8; RW_T];
var rt_a: [u64; RW_T];
var rt_b: [u64; RW_T];
var rt_k0: [u64; RW_T];
var rt_n: [u64; RW_T];
var rt_kids: [u64; RW_T];
@capacity(RW_T, fatal) var n_rt: u64;
var n_rtk: u64;

var rl_set: [u64; RW_RULES];
var rl_pat: [u64; RW_RULES];
var rl_tm: [u64; RW_RULES];
@capacity(RW_RULES, fatal) var n_rl: u64;

var rv_s: [u64; RW_VARS];
var rv_l: [u64; RW_VARS];
@capacity(RW_VARS, fatal) var n_rv: u64;
var rv_env: [u64; RW_VARS];

var rs_s: [u64; RW_SETS];
var rs_l: [u64; RW_SETS];
var rs_stop: [u64; 4096];
@capacity(RW_SETS, fatal) var n_rs: u64;
// Whether a list node is a template's whole result (spliced into its
// parent list).
var wn_splice: [u8; WN_CAP];
// Where synthesized token text goes in src (after the program).
var rw_src: u64;
var rw_n: u64;

@total fn rw_err(code: u64) -> u64 {
    bn_fail(200 + code, wg_line());
    return 0;
}

// The meta word at t is the text "w" of length l at wm_kw-free storage:
// compare with a literal spelled in rw_words.
var rw_words: [u8; 64] = "list cat rewrite None stop _ ";

@total fn rw_isw(t: u64, k: u64) -> u64 {
    if t >= WG_MT || wm_kind(t) != MT_WORD {
        return 0;
    }
    let i = 0;
    let n = 0;
    let s = 0;
    while i < 64 fuel 64 {
        let c = rw_words[i];
        if c == 0 {
            return 0;
        }
        if c == ' ' {
            if n == k {
                let a = mt_s[t];
                let e = mt_e[t];
                if e < a || i < s || a > WG_TXT {
                    return 0;
                }
                if e - a != i - s {
                    return 0;
                }
                let j = 0;
                while j < 16 && s + j < i fuel 16 {
                    let x = s + j;
                    if x >= 64 || wg_at(a + j) != rw_words[x] {
                        return 0;
                    }
                    j = j + 1;
                }
                return 1;
            }
            if n < 64 {
                n = n + 1;
            }
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

@total fn rt_new(k: u64, a: u64) -> u64 {
    let n = n_rt;
    if n >= RW_T {
        rw_err(1);
    }
    rt_k[n] = k & 255;
    rt_a[n] = a;
    rt_b[n] = 0;
    rt_k0[n] = 0;
    rt_n[n] = 0;
    n_rt = n + 1;
    return n;
}

// The variable named by meta word t (made on first use).
@total fn rw_var(t: u64) -> u64 {
    if t >= WG_MT {
        rw_err(2);
    }
    let s = mt_s[t];
    let e = mt_e[t];
    if e < s {
        rw_err(2);
    }
    let i = 0;
    while i < n_rv && i < RW_VARS fuel RW_VARS {
        if rv_l[i] == e - s && wg_eq_txt(rv_s[i], e - s, s) {
            return i;
        }
        i = i + 1;
    }
    let n = n_rv;
    if n >= RW_VARS {
        rw_err(2);
    }
    rv_s[n] = wg_intern_text(s, e);
    rv_l[n] = e - s;
    n_rv = n + 1;
    return n;
}

@total fn rw_set(t: u64) -> u64 {
    if t >= WG_MT {
        rw_err(3);
    }
    let s = mt_s[t];
    let e = mt_e[t];
    if e < s {
        rw_err(3);
    }
    let i = 0;
    while i < n_rs && i < RW_SETS fuel RW_SETS {
        if rs_l[i] == e - s && wg_eq_txt(rs_s[i], e - s, s) {
            return i;
        }
        i = i + 1;
    }
    let n = n_rs;
    if n >= RW_SETS {
        rw_err(3);
    }
    rs_s[n] = wg_intern_text(s, e);
    rs_l[n] = e - s;
    n_rs = n + 1;
    return n;
}

// Children terms "(" t, ... ")" of term x (the opening bracket at mp).
var rw_stk: [u64; 4096];
var n_rwstk: u64;
@rec(64) fn rw_args(dep: u64, x: u64) -> u64 {
    if dep == 0 || x >= RW_T {
        rw_err(4);
    }
    let base = n_rwstk;
    wm_wantp('(');
    if wm_eatp(')') == 0 {
        let it = 0;
        while it < 256 fuel 256 {
            it = it + 1;
            let c = rw_term(dep - 1);
            let m = n_rwstk;
            if m >= 4096 {
                rw_err(4);
            }
            rw_stk[m] = c;
            n_rwstk = m + 1;
            if wm_eatp(',') == 0 {
                break;
            }
        }
        wm_wantp(')');
    }
    let top = n_rwstk;
    if top < base || top > 4096 {
        rw_err(4);
    }
    let k0 = n_rtk;
    let i = base;
    while i < top && i < 4096 fuel 4096 {
        let k = n_rtk;
        if k >= RW_T {
            rw_err(4);
        }
        rt_kids[k] = rw_stk[i];
        n_rtk = k + 1;
        i = i + 1;
    }
    rt_k0[x] = k0;
    rt_n[x] = top - base;
    n_rwstk = base;
    return x;
}

// One term at mp.
@rec(64) fn rw_term(dep: u64) -> u64 {
    if dep == 0 {
        rw_err(5);
    }
    let t = mp;
    let k = wm_kind(t);
    if k == MT_STR {
        if t >= WG_MT {
            rw_err(5);
        }
        let p = wg_intern_text(mt_s[t], mt_e[t]);
        if wg_npool < p {
            rw_err(5);
        }
        let x = rt_new(RT_STR, p);
        rt_b[x] = wg_npool - p;
        wm_go(t + 1);
        return x;
    }
    if k != MT_WORD {
        rw_err(6);
    }
    if wm_isp(t + 1, '.') {
        let p = gp_named();
        let x = rt_new(RT_CTOR, p);
        if wm_isp(mp, '(') {
            rw_args(dep - 1, x);
        }
        return x;
    }
    if rw_isw(t, 0) {
        wm_go(t + 1);
        return rw_args(dep - 1, rt_new(RT_LIST, 0));
    }
    if rw_isw(t, 1) {
        wm_go(t + 1);
        return rw_args(dep - 1, rt_new(RT_CAT, 0));
    }
    if rw_isw(t, 2) {
        wm_go(t + 1);
        wm_wantp('(');
        let x = rt_new(RT_RW, 0);
        rt_b[x] = rw_term(dep - 1);
        wm_wantp(',');
        rt_a[x] = rw_set(mp);
        wm_go(mp + 1);
        wm_wantp(')');
        return x;
    }
    if rw_isw(t, 3) {
        wm_go(t + 1);
        return rt_new(RT_NONE, 0);
    }
    if rw_isw(t, 5) {
        wm_go(t + 1);
        return rt_new(RT_ANY, 0);
    }
    let v = rw_var(t);
    wm_go(t + 1);
    return rt_new(RT_VAR, v);
}

// Read the .ds text in wg_txt[0..wg_len].
fn rw_read() -> u64 {
    wm_lex();
    wm_go(0);
    // The main set is set 0.
    if n_rs == 0 {
        n_rs = 1;
    }
    let it = 0;
    while it < WG_MT fuel WG_MT {
        it = it + 1;
        let k = wm_kind(mp);
        if k == MT_EOF {
            break;
        }
        if k == MT_NL {
            wm_go(mp + 1);
        } else if rw_isw(mp, 4) {
            wm_go(mp + 1);
            let s = rw_set(mp);
            wm_go(mp + 1);
            let it2 = 0;
            while it2 < 4096 && wm_kind(mp) == MT_WORD fuel 4096 {
                it2 = it2 + 1;
                let p = gp_named();
                if s < RW_SETS && p < WG_PRODS {
                    let w = s * 64 + (p & 63);
                    if w < 4096 {
                        rs_stop[w] = p + 1;
                    }
                }
            }
            wm_endline();
        } else {
            let set = 0;
            if wm_kind(mp) == MT_WORD && wm_isp(mp + 1, ':') {
                set = rw_set(mp);
                wm_go(mp + 2);
            }
            let pat = rw_term(64);
            wm_wantp('-');
            wm_wantp('>');
            let tm = rw_term(64);
            let n = n_rl;
            if n >= RW_RULES {
                rw_err(7);
            }
            rl_set[n] = set;
            rl_pat[n] = pat;
            rl_tm[n] = tm;
            n_rl = n + 1;
            wm_endline();
        }
    }
    return 0;
}

fn rw_load(path: u64) -> u64 {
    let n = sys_read_file(path, bufaddr(wg_txt), WG_TXT);
    if n == U64_ALL || n >= WG_TXT {
        bn_fail(6, 0);
    }
    wg_len = n;
    rw_read();
    return 0;
}

// Whether production p stops set s.
@total fn rw_stops(s: u64, p: u64) -> u64 {
    if s >= RW_SETS || p >= WG_PRODS {
        return 0;
    }
    let w = s * 64 + (p & 63);
    if w >= 4096 {
        return 0;
    }
    return rs_stop[w] == p + 1;
}

// ---- matching ----

@total fn rw_tok_is(t: u64, p: u64, l: u64) -> u64 {
    if t >= WT_CAP || t >= n_wt {
        return 0;
    }
    let s = wt_s[t];
    let e = wt_e[t];
    if p > WG_POOL || s > MAX_SRC {
        return 0;
    }
    if e < s || e - s != l {
        return 0;
    }
    let j = 0;
    while j < l && j < 4096 fuel 4096 {
        let q = p + j;
        if q >= WG_POOL || wg_pool[q] != wl_src(s + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

@rec(RW_DEPTH) fn rw_match(dep: u64, x: u64, n: u64) -> u64 {
    if dep == 0 || x >= RW_T || n >= WN_CAP || n >= n_wn {
        return 0;
    }
    let k = rt_k[x];
    if k == RT_ANY {
        return 1;
    }
    if k == RT_VAR {
        let v = rt_a[x];
        if v < RW_VARS {
            rv_env[v] = n;
        }
        return 1;
    }
    if k == RT_STR {
        return wn_p[n] == WN_TOK && rw_tok_is(wn_a[n], rt_a[x], rt_b[x]);
    }
    if k == RT_NONE {
        return wn_p[n] == WN_NONE;
    }
    if k != RT_CTOR || wn_p[n] != rt_a[x] || wn_n[n] != rt_n[x] {
        return 0;
    }
    let i = 0;
    let nk = rt_n[x];
    while i < nk && i < RW_T fuel RW_T {
        let a = rt_k0[x] + i;
        if a >= RW_T {
            return 0;
        }
        if rw_match(dep - 1, rt_kids[a], wn_kid(n, i)) == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- building ----

// A new token of name (token sort) s with pool text p, length l, appended
// to src past the program.
@total fn rw_token(s: u64, p: u64, l: u64) -> u64 {
    let a = rw_src;
    if a > MAX_SRC || l > 4096 || p > WG_POOL {
        rw_err(8);
    }
    let j = 0;
    while j < l && j < 4096 fuel 4096 {
        let q = p + j;
        let d = a + j;
        if q >= WG_POOL || d >= MAX_SRC {
            rw_err(8);
        }
        src[d] = wg_pool[q];
        j = j + 1;
    }
    rw_src = a + l;
    let t = n_wt;
    if t >= WT_CAP {
        rw_err(8);
    }
    wt_k[t] = s;
    wt_s[t] = a;
    wt_e[t] = a + l;
    wt_line[t] = 0;
    wt_lit[t] = WG_NONE;
    n_wt = t + 1;
    return wn_leaf(WN_TOK, t, WG_NONE, WG_NONE);
}

// The token sort that child i of production p holds, or WG_NONE.
@total fn rw_kid_sort(p: u64, i: u64) -> u64 {
    if p >= WG_PRODS {
        return WG_NONE;
    }
    let y0 = gp_y0[p];
    let ny = gp_ny[p];
    let j = 0;
    let c = 0;
    while j < ny && j < WG_SYMS fuel WG_SYMS {
        let y = y0 + j;
        if y >= WG_SYMS {
            return WG_NONE;
        }
        if gy_k[y] != GY_LIT {
            if c == i {
                let a = gy_a[y];
                if a < WG_NAMES && gs_kind[a] == GS_LEX {
                    return a;
                }
                return WG_NONE;
            }
            if c < WG_SYMS {
                c = c + 1;
            }
        }
        j = j + 1;
    }
    return WG_NONE;
}

// Append node c to ws, its children instead when it is a list to splice
// (or always, flat 1).
@total fn rw_push_flat(c: u64, flat: u64) -> u64 {
    if c < WN_CAP && wn_p[c] == WN_LIST && (flat || wn_splice[c]) {
        let i = 0;
        let nk = wn_n[c];
        while i < nk && i < WK_CAP fuel WK_CAP {
            wp_push(wn_kid(c, i));
            i = i + 1;
        }
        return 0;
    }
    wp_push(c);
    return 0;
}

// Instantiate template x (sort s for a string: the token sort its place
// holds).
@rec(RW_DEPTH) fn rw_build(dep: u64, x: u64, s: u64) -> u64 {
    if dep == 0 || x >= RW_T {
        rw_err(9);
    }
    let k = rt_k[x];
    if k == RT_VAR {
        let v = rt_a[x];
        if v >= RW_VARS {
            rw_err(9);
        }
        return rv_env[v];
    }
    if k == RT_NONE {
        return wn_leaf(WN_NONE, 0, WG_NONE, WG_NONE);
    }
    if k == RT_STR {
        if s == WG_NONE {
            rw_err(10);
        }
        return rw_token(s, rt_a[x], rt_b[x]);
    }
    if k == RT_RW {
        let n = rw_build(dep - 1, rt_b[x], s);
        return rw_top(dep - 1, n, rt_a[x]);
    }
    let base = n_ws;
    let nk = rt_n[x];
    let p = rt_a[x];
    let i = 0;
    while i < nk && i < RW_T fuel RW_T {
        let a = rt_k0[x] + i;
        if a >= RW_T {
            rw_err(9);
        }
        let ks = WG_NONE;
        if k == RT_CTOR {
            ks = rw_kid_sort(p, i);
        }
        let c = rw_build(dep - 1, rt_kids[a], ks);
        if k == RT_CAT {
            rw_push_flat(c, 1);
        } else if k == RT_LIST {
            rw_push_flat(c, 0);
        } else {
            wp_push(c);
        }
        i = i + 1;
    }
    if k == RT_CTOR {
        return wn_make(p, base, WG_NONE);
    }
    return wn_make(WN_LIST, base, WG_NONE);
}

// Apply the first rule of set s that matches node n: its result, or
// WG_NONE.
@rec(RW_DEPTH) fn rw_apply(dep: u64, n: u64, s: u64) -> u64 {
    if dep == 0 || dep > RW_DEPTH || n >= WN_CAP {
        return WG_NONE;
    }
    let r = 0;
    while r < n_rl && r < RW_RULES fuel RW_RULES {
        if rl_set[r] == s && rw_match(dep - 1, rl_pat[r], n) {
            let x = rw_build(dep - 1, rl_tm[r], WG_NONE);
            if x < WN_CAP && wn_p[x] == WN_LIST {
                wn_splice[x] = 1;
            }
            return x;
        }
        r = r + 1;
    }
    return WG_NONE;
}

// Rewrite n's children with the main set (bottom-up), or with set s
// top-down (rw_top): a node whose children changed is copied.
@rec(RW_DEPTH) fn rw_kids(dep: u64, n: u64, s: u64, top: u64) -> u64 {
    if dep == 0 || n >= WN_CAP || n >= n_wn {
        return n;
    }
    let p = wn_p[n];
    if p == WN_TOK || p == WN_NONE {
        return n;
    }
    let nk = wn_n[n];
    let base = n_ws;
    let changed = 0;
    let i = 0;
    while i < nk && i < WK_CAP fuel WK_CAP {
        let c = wn_kid(n, i);
        let d = c;
        if top {
            d = rw_top(dep - 1, c, s);
        } else {
            d = rw_bottom(dep - 1, c);
        }
        if d != c {
            changed = 1;
        }
        if p == WN_LIST {
            rw_push_flat(d, 0);
        } else {
            wp_push(d);
        }
        i = i + 1;
    }
    if changed == 0 {
        if base > WS_CAP {
            rw_err(11);
        }
        n_ws = base;
        return n;
    }
    let m = wn_make(p, base, wn_t0[n]);
    if m < WN_CAP {
        wn_t1[m] = wn_t1[n];
    }
    return m;
}

@rec(RW_DEPTH) fn rw_bottom(dep: u64, n: u64) -> u64 {
    if dep == 0 {
        rw_err(12);
    }
    let m = rw_kids(dep - 1, n, 0, 0);
    if m >= WN_CAP || wn_p[m] >= WN_TOK {
        return m;
    }
    let x = rw_apply(dep - 1, m, 0);
    if x == WG_NONE {
        return m;
    }
    rw_n = wadd(rw_n, 1);
    return x;
}

@rec(RW_DEPTH) fn rw_top(dep: u64, n: u64, s: u64) -> u64 {
    if dep == 0 || n >= WN_CAP || n >= n_wn {
        return n;
    }
    let p = wn_p[n];
    if p < WN_TOK && rw_stops(s, p) {
        return n;
    }
    if p < WN_TOK {
        let x = rw_apply(dep - 1, n, s);
        if x != WG_NONE {
            rw_n = wadd(rw_n, 1);
            return x;
        }
    }
    return rw_kids(dep - 1, n, s, 1);
}

// Desugar tree r with the main set: the new root.
fn rw_run(r: u64) -> u64 {
    rw_src = len;
    let x = rw_bottom(RW_DEPTH, r);
    // Synthesized tokens read like the program's.
    if rw_src <= MAX_SRC {
        len = rw_src;
    }
    return x;
}
