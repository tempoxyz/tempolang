// wb parser: a generic recursive-descent parser over the productions
// wb/gram.tl read, producing an abstract tree (wn_*: one node table for
// every language). A sort's productions are tried in order (the first
// that matches wins, with backtracking); its left-recursive productions
// (Exp "+" Exp, Exp "[" Exp "]") are operators applied by precedence
// climbing over the levels of the priority lines, and a prefix operator
// ("-" Exp) takes an operand at its own level. A production with a
// constructor makes a node whose children are its non-literal symbols, in
// order; one without (an injection) passes its single child through.
//
// Nodes: wn_p is the production, or WN_TOK (a token leaf: wn_a the token),
// WN_LIST (a list: its children) or WN_NONE (an absent optional). The
// children of node n are wk[wn_a[n] .. wn_a[n] + wn_n[n]].

const WN_CAP = 8388608;
const WK_CAP = 8388608;
const WS_CAP = 1048576;
const WN_TOK = 1048576;
const WN_LIST = 1048577;
const WN_NONE = 1048578;
const WP_DEPTH = 4000;
// wp_sym's result for a matched literal (no child).
const WP_LIT = 18446744073709551614;

var wn_p: [u64; WN_CAP];
var wn_a: [u64; WN_CAP];
var wn_n: [u64; WN_CAP];
var wn_t0: [u64; WN_CAP];
var wn_t1: [u64; WN_CAP];
@capacity(WN_CAP, fatal) var n_wn: u64;
var wk: [u64; WK_CAP];
var n_wk: u64;
var ws: [u64; WS_CAP];
@capacity(WS_CAP, fatal) var n_ws: u64;
// The cursor (a token index) and the furthest token any match reached.
@range(WT_CAP) var wtp: u64;
var wt_far: u64;

var wp_msg: [u8; 32] = "wb: parse error line ";

@total fn wp_fail_at(t: u64) -> u64 {
    flush();
    let i = 0;
    while i < 21 fuel 21 {
        put(wp_msg[i]);
        i = i + 1;
    }
    let line = 0;
    if t < n_wt && t < WT_CAP {
        line = wt_line[t];
    }
    put_num(line);
    put('\n');
    flush();
    exit(1);
    return 0;
}

@total fn wp_go(t: u64) -> u64 {
    if t > WT_CAP {
        wp_fail_at(0);
    }
    wtp = t;
    if t > wt_far {
        wt_far = t;
    }
    return 0;
}

@total fn wp_push(x: u64) -> u64 {
    let n = n_ws;
    if n >= WS_CAP {
        wp_fail_at(wtp);
    }
    ws[n] = x;
    n_ws = n + 1;
    return 0;
}

// A node of production p over the children ws[base..n_ws] (popped), the
// tokens t0..wtp.
@total fn wn_make(p: u64, base: u64, t0: u64) -> u64 {
    let top = n_ws;
    if base > top || top > WS_CAP {
        wp_fail_at(wtp);
    }
    let k = n_wk;
    let nk = top - base;
    if k > WK_CAP || nk > WK_CAP - k {
        wp_fail_at(wtp);
    }
    let i = 0;
    while i < nk && i < WS_CAP fuel WS_CAP {
        let a = base + i;
        let b = k + i;
        if a >= WS_CAP || b >= WK_CAP {
            wp_fail_at(wtp);
        }
        wk[b] = ws[a];
        i = i + 1;
    }
    n_wk = k + nk;
    if base > WS_CAP {
        wp_fail_at(wtp);
    }
    n_ws = base;
    let n = n_wn;
    if n >= WN_CAP {
        wp_fail_at(wtp);
    }
    wn_p[n] = p;
    wn_a[n] = k;
    wn_n[n] = nk;
    wn_t0[n] = t0;
    wn_t1[n] = wtp;
    n_wn = n + 1;
    return n;
}

@total fn wn_leaf(p: u64, a: u64, t0: u64, t1: u64) -> u64 {
    let n = n_wn;
    if n >= WN_CAP {
        wp_fail_at(wtp);
    }
    wn_p[n] = p;
    wn_a[n] = a;
    wn_n[n] = 0;
    wn_t0[n] = t0;
    wn_t1[n] = t1;
    n_wn = n + 1;
    return n;
}

// Child i of node n.
@total fn wn_kid(n: u64, i: u64) -> u64 {
    if n >= WN_CAP || i >= wn_n[n] {
        return WG_NONE;
    }
    let b = wn_a[n];
    if b > WK_CAP {
        return WG_NONE;
    }
    let a = b + i;
    if a >= WK_CAP {
        return WG_NONE;
    }
    return wk[a];
}

// Whether the token at wtp is literal l.
@total fn wp_is_lit(l: u64) -> u64 {
    let t = wtp;
    if l >= WG_LITS {
        return 0;
    }
    if t >= n_wt || t >= WT_CAP {
        return 0;
    }
    let k = wt_k[t];
    if k == WT_LIT0 + l {
        return 1;
    }
    return k < WT_LIT0 && wt_lit[t] == l;
}

// Match one occurrence of name-or-literal a (lit 1: a literal): WP_LIT for
// a literal, a node for a sort or a token sort, WG_NONE on no match.
@rec(WP_DEPTH) fn wp_one(dep: u64, a: u64, lit: u64, min: u64) -> u64 {
    if dep == 0 {
        wp_fail_at(wtp);
    }
    let t = wtp;
    if lit {
        if wp_is_lit(a) {
            wp_go(t + 1);
            return WP_LIT;
        }
        return WG_NONE;
    }
    if a >= WG_NAMES {
        return WG_NONE;
    }
    if gs_kind[a] == GS_LEX {
        if t >= n_wt || t >= WT_CAP {
            return WG_NONE;
        }
        if wt_k[t] != a {
            return WG_NONE;
        }
        let l = wt_lit[t];
        if l < WG_LITS && gl_res[l] {
            return WG_NONE;
        }
        wp_go(t + 1);
        return wn_leaf(WN_TOK, t, t, t + 1);
    }
    return wp_sort(dep - 1, a, min);
}

// Match symbol y: WP_LIT (a literal, no child), a node, or WG_NONE.
// min is the level a trailing operand of an operator needs.
@rec(WP_DEPTH) fn wp_sym(dep: u64, y: u64, min: u64) -> u64 {
    if dep == 0 || y >= WG_SYMS {
        wp_fail_at(wtp);
    }
    let k = gy_k[y];
    let a = gy_a[y];
    let lit = gy_lit[y];
    let t0 = wtp;
    if k == GY_LIT || k == GY_NAME {
        return wp_one(dep - 1, a, lit, min);
    }
    if k == GY_OPT {
        let x = wp_one(dep - 1, a, lit, 0);
        if x == WG_NONE {
            return wn_leaf(WN_NONE, 0, t0, t0);
        }
        if x == WP_LIT {
            return wn_leaf(WN_TOK, t0, t0, t0 + 1);
        }
        return x;
    }
    // Lists: STAR PLUS (no separator), SSTAR SPLUS (separated).
    let base = n_ws;
    let sep = gy_sep[y];
    let it = 0;
    while it < WT_CAP fuel WT_CAP {
        it = it + 1;
        let at = wtp;
        let save_n = n_wn;
        let save_k = n_wk;
        if (k == GY_SSTAR || k == GY_SPLUS) && n_ws > base {
            if y >= WG_SYMS {
                break;
            }
            if gy_sepn[y] {
                if at >= n_wt || at >= WT_CAP {
                    break;
                }
                if wt_k[at] != sep {
                    break;
                }
            } else if sep >= WG_LITS || wp_is_lit(sep) == 0 {
                break;
            }
            wp_go(at + 1);
        }
        let x = wp_one(dep - 1, a, lit, 0);
        if x == WG_NONE || (wtp == at && x != WP_LIT) {
            wp_go(at);
            n_wn = save_n;
            n_wk = save_k;
            break;
        }
        if x == WP_LIT {
            x = wn_leaf(WN_TOK, at, at, at + 1);
        }
        wp_push(x);
    }
    if (k == GY_PLUS || k == GY_SPLUS) && n_ws == base {
        return WG_NONE;
    }
    return wn_make(WN_LIST, base, t0);
}

// Match production p from symbol index "from" (1 when the first child, a
// left operand, is already on ws at base): its node, or WG_NONE with the
// state restored.
@rec(WP_DEPTH) fn wp_prod(dep: u64, p: u64, from: u64, base: u64, t0: u64) -> u64 {
    if dep == 0 || p >= WG_PRODS {
        wp_fail_at(wtp);
    }
    let at = wtp;
    let save_n = n_wn;
    let save_k = n_wk;
    let y0 = gp_y0[p];
    let ny = gp_ny[p];
    let s = gp_sort[p];
    let lv = gp_lv[p];
    let j = from;
    while j < ny && j < WG_SYMS fuel WG_SYMS {
        let y = y0 + j;
        if y >= WG_SYMS {
            wp_fail_at(wtp);
        }
        let min = 0;
        if lv != 0 && j + 1 == ny && gy_k[y] == GY_NAME && gy_a[y] == s {
            min = lv;
            if gp_op[p] == GP_LEFT && gp_as[p] != GA_RIGHT && lv < WG_PRODS {
                min = lv + 1;
            }
        }
        let x = wp_sym(dep - 1, y, min);
        if x == WG_NONE || base > WS_CAP {
            wp_go(at);
            if base > WS_CAP {
                wp_fail_at(wtp);
            }
            n_ws = base;
            n_wn = save_n;
            n_wk = save_k;
            return WG_NONE;
        }
        if x != WP_LIT {
            wp_push(x);
        }
        j = j + 1;
    }
    if gp_cl[p] == 0 {
        // An injection: its single child.
        if base >= WS_CAP || n_ws != base + 1 {
            wp_fail_at(wtp);
        }
        let c = ws[base];
        if base > WS_CAP {
            wp_fail_at(wtp);
        }
        n_ws = base;
        return c;
    }
    return wn_make(p, base, t0);
}

// Parse sort s at level min (0: any): a primary, then every operator of
// level min or above that follows.
@rec(WP_DEPTH) fn wp_sort(dep: u64, s: u64, min: u64) -> u64 {
    if dep == 0 || s >= WG_NAMES {
        wp_fail_at(wtp);
    }
    let t0 = wtp;
    let base = n_ws;
    let node = WG_NONE;
    let p = gs_p0[s];
    let it = 0;
    while p != WG_NONE && it < WG_PRODS fuel WG_PRODS {
        it = it + 1;
        if p >= WG_PRODS {
            wp_fail_at(wtp);
        }
        if gp_op[p] != GP_LEFT {
            let y0 = gp_y0[p];
            let skip = 0;
            if y0 < WG_SYMS && gy_k[y0] == GY_LIT && wp_is_lit(gy_a[y0]) == 0 {
                skip = 1;
            }
            if skip == 0 {
                node = wp_prod(dep - 1, p, 0, base, t0);
                if node != WG_NONE {
                    break;
                }
            }
        }
        p = gp_next[p];
    }
    if node == WG_NONE {
        return WG_NONE;
    }
    // Operators.
    let it2 = 0;
    while it2 < WT_CAP fuel WT_CAP {
        it2 = it2 + 1;
        let q = gs_p0[s];
        let got = WG_NONE;
        let it3 = 0;
        while q != WG_NONE && it3 < WG_PRODS fuel WG_PRODS {
            it3 = it3 + 1;
            if q >= WG_PRODS {
                wp_fail_at(wtp);
            }
            if gp_op[q] == GP_LEFT && gp_lv[q] >= min {
                let y1 = gp_y0[q] + 1;
                let skip = 0;
                if y1 < WG_SYMS && gy_k[y1] == GY_LIT && wp_is_lit(gy_a[y1]) == 0 {
                    skip = 1;
                }
                if skip == 0 {
                    wp_push(node);
                    got = wp_prod(dep - 1, q, 1, base, t0);
                    if got != WG_NONE {
                        break;
                    }
                    if base > WS_CAP {
                        wp_fail_at(wtp);
                    }
                    n_ws = base;
                }
            }
            q = gp_next[q];
        }
        if got == WG_NONE {
            break;
        }
        node = got;
    }
    return node;
}

// Parse the whole token table as the start sort: the root node.
fn wp_parse() -> u64 {
    n_wn = 0;
    n_wk = 0;
    n_ws = 0;
    wt_far = 0;
    wp_go(0);
    let r = wp_sort(WP_DEPTH, g_start, 0);
    let t = wtp;
    if r == WG_NONE || t >= n_wt || t >= WT_CAP {
        wp_fail_at(wt_far);
    }
    if wt_k[t] != WT_EOF {
        wp_fail_at(wt_far);
    }
    return r;
}
