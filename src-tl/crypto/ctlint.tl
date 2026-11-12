// ctlint: a constant-time lint for tl0 sources (build: tlc build0 rt.tl
// crypto/ctlint.tl -o ctlint; run: cat FILES | ctlint). It checks every
// function whose name starts with ct_ and prints one line per violation:
// "ctlint: <fn> line <n>: <rule>", then a summary; the exit code is 1 when
// any rule is broken.
//
// Model. A value is public when it is computed only from number literals,
// consts, loop counters, public parameters and public locals; everything
// else (array reads, call results, other parameters and locals) may be
// secret. Parameters are secret unless the comment line right before the fn
// says "// ct-public: a b ..." (slot numbers, offsets, lengths).
//
// Rules inside ct_ functions:
//   branch     no if, &&, ||, break or continue
//   return     a single return, as the last statement
//   loop       while COUNTER < PUBLIC fuel N, COUNTER a public local
//   index      every a[e] has a public e (no secret-dependent addresses)
//   div        / and % only on public operands (div time depends on data)
//   addr       load64/load8/store64/store8 addresses are public
//   call       calls only ct_ functions and wadd wsub wmul neg load64 load8
//              store64 store8
//   taint      a ct-public parameter is never assigned a secret value
// A local is public when every assignment to it is public (a greatest fixed
// point, flow-insensitive), so "let c = 0; c = a[i];" makes c secret.
//
// tl0's checked + - * and bounds checks compile to never-taken branches to a
// trap, so they do not make timing depend on data while no trap fires.

const MAXT = 400000;
const T_ID = 1;
const T_NUM = 2;
const T_P = 3;
const T_STR = 4;
const T_ANN = 5;
const MAXP = 4096;

var tk: [u64; MAXT];
var ts: [u64; MAXT];
var te: [u64; MAXT];
var tl: [u64; MAXT];
var nt: u64;
var pub_s: [u64; MAXP];
var pub_e: [u64; MAXP];
var pub_pin: [u64; MAXP];
var npub: u64;
var con_s: [u64; MAXP];
var con_e: [u64; MAXP];
var ncon: u64;
var cur_fn: u64;
var nviol: u64;
var nfn: u64;
var line: u64;

fn is_alpha(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

fn is_digit(c: u64) -> u64 {
    return c >= '0' && c <= '9';
}

fn push_tok(k: u64, s: u64, e: u64) -> u64 {
    if nt == MAXT {
        exit(6);
    }
    tk[nt] = k;
    ts[nt] = s;
    te[nt] = e;
    tl[nt] = line;
    nt = nt + 1;
    return 0;
}

fn starts(i: u64, a: u64, b: u64, c: u64) -> u64 {
    return at(i) == a && at(i + 1) == b && at(i + 2) == c;
}

fn lex_all() -> u64 {
    line = 1;
    let i = 0;
    while i < len fuel MAX_SRC {
        let c = src[i];
        if c == '\n' {
            line = line + 1;
            i = i + 1;
        } else if c == ' ' || c == '\t' || c == '\r' {
            i = i + 1;
        } else if c == '/' && at(i + 1) == '/' {
            let s = i;
            while i < len && src[i] != '\n' fuel MAX_SRC {
                i = i + 1;
            }
            // "// ct-public:" annotations become tokens.
            if starts(s + 2, ' ', 'c', 't') && starts(s + 5, '-', 'p', 'u') && starts(s + 8, 'b', 'l', 'i') && starts(s + 11, 'c', ':', ' ') {
                push_tok(T_ANN, s + 13, i);
            }
        } else if is_alpha(c) {
            let s = i;
            while i < len && (is_alpha(src[i]) || is_digit(src[i])) fuel MAX_SRC {
                i = i + 1;
            }
            push_tok(T_ID, s, i);
        } else if is_digit(c) {
            let s = i;
            while i < len && (is_alpha(src[i]) || is_digit(src[i])) fuel MAX_SRC {
                i = i + 1;
            }
            push_tok(T_NUM, s, i);
        } else if c == '"' || c == 39 {
            let s = i;
            i = i + 1;
            while i < len && src[i] != c fuel MAX_SRC {
                if src[i] == 92 {
                    i = i + 1;
                }
                i = i + 1;
            }
            i = i + 1;
            if c == 39 {
                push_tok(T_NUM, s, i);
            } else {
                push_tok(T_STR, s, i);
            }
        } else {
            let d = at(i + 1);
            if (d == '=' && (c == '=' || c == '!' || c == '<' || c == '>')) || (c == '&' && d == '&') || (c == '|' && d == '|') || (c == '<' && d == '<') || (c == '>' && d == '>') {
                push_tok(T_P, i, i + 2);
                i = i + 2;
            } else {
                push_tok(T_P, i, i + 1);
                i = i + 1;
            }
        }
    }
    return 0;
}

// Token t is the punctuation (or keyword) of one or two chars a b (b = 0
// for one char).
fn is_p(t: u64, a: u64, b: u64) -> u64 {
    if t >= nt || tk[t] != T_P {
        return 0;
    }
    if b == 0 {
        return te[t] - ts[t] == 1 && src[ts[t]] == a;
    }
    return te[t] - ts[t] == 2 && src[ts[t]] == a && src[ts[t] + 1] == b;
}

fn same(s1: u64, e1: u64, s2: u64, e2: u64) -> u64 {
    if e1 - s1 != e2 - s2 {
        return 0;
    }
    let i = 0;
    while i < e1 - s1 fuel MAX_SRC {
        if src[s1 + i] != src[s2 + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

var kw: [u8; 256] = "if while fuel return break continue let fn const var struct else wadd wsub wmul neg load64 load8 store64 store8 ";

// Is identifier token t the word w, given as a run of kw[ws..we]?
fn id_is(t: u64, w: u64) -> u64 {
    if t >= nt || tk[t] != T_ID {
        return 0;
    }
    // w-th word of kw
    let i = 0;
    let k = 0;
    while k < w fuel 256 {
        while kw[i] != ' ' fuel 256 {
            i = i + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    let j = 0;
    let n = te[t] - ts[t];
    while j < n fuel 256 {
        if kw[i + j] != src[ts[t] + j] {
            return 0;
        }
        j = j + 1;
    }
    return kw[i + n] == ' ';
}

const W_IF = 0;
const W_WHILE = 1;
const W_FUEL = 2;
const W_RETURN = 3;
const W_BREAK = 4;
const W_CONTINUE = 5;
const W_LET = 6;
const W_FN = 7;
const W_CONST = 8;
const W_ELSE = 11;
const W_WADD = 12;
const W_STORE8 = 19;
const W_LOAD64 = 16;

fn is_pub_id(t: u64) -> u64 {
    let i = 0;
    while i < npub fuel MAXP {
        if same(ts[t], te[t], pub_s[i], pub_e[i]) {
            return 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < ncon fuel MAXP {
        if same(ts[t], te[t], con_s[i], con_e[i]) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn add_pub(t: u64) -> u64 {
    if is_pub_id(t) {
        return 0;
    }
    if npub == MAXP {
        exit(7);
    }
    pub_s[npub] = ts[t];
    pub_e[npub] = te[t];
    pub_pin[npub] = 0;
    npub = npub + 1;
    return 0;
}

// Drop identifier t from the public locals; a pinned (ct-public) parameter
// that gets a secret value is a taint violation.
fn drop_pub(t: u64) -> u64 {
    let i = 0;
    while i < npub fuel MAXP {
        if same(ts[t], te[t], pub_s[i], pub_e[i]) {
            if pub_pin[i] {
                viol(t, R_TAINT);
            }
            npub = npub - 1;
            pub_s[i] = pub_s[npub];
            pub_e[i] = pub_e[npub];
            pub_pin[i] = pub_pin[npub];
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The statement-start assignment at t: returns the first RHS token, or 0
// when t starts no assignment ("let x = e;" or "x = e;").
fn assign_rhs(t: u64, body: u64) -> u64 {
    if id_is(t, W_LET) {
        let r = t + 2;
        while r < nt && !is_p(r, '=', 0) fuel 8 {
            r = r + 1;
        }
        return r + 1;
    }
    if tk[t] == T_ID && is_p(t + 1, '=', 0) && (t == body + 1 || is_p(t - 1, ';', 0) || is_p(t - 1, '{', 0) || is_p(t - 1, '}', 0)) {
        return t + 2;
    }
    return 0;
}

// Flow-insensitive taint: a local is public when every assignment to it is
// public, computed as a greatest fixed point from "all lets public".
fn prepass(body: u64, end: u64) -> u64 {
    let t = body + 1;
    while t < end fuel MAXT {
        if id_is(t, W_LET) {
            add_pub(t + 1);
        }
        t = t + 1;
    }
    let changed = 1;
    while changed fuel 4096 {
        changed = 0;
        t = body + 1;
        while t < end fuel MAXT {
            let r = assign_rhs(t, body);
            if r != 0 {
                let x = t;
                if id_is(t, W_LET) {
                    x = t + 1;
                }
                if is_pub_id(x) && !pub_range(r, stmt_end(r)) {
                    drop_pub(x);
                    changed = 1;
                }
            }
            t = t + 1;
        }
    }
    return 0;
}

// Tokens a..b (exclusive) form a public expression.
fn pub_range(a: u64, b: u64) -> u64 {
    let t = a;
    while t < b fuel MAXT {
        if tk[t] == T_ID {
            if is_p(t + 1, '(', 0) || is_p(t + 1, '[', 0) {
                return 0;
            }
            if !is_pub_id(t) {
                return 0;
            }
        } else if tk[t] == T_STR {
            return 0;
        }
        t = t + 1;
    }
    return 1;
}

fn put_tok(t: u64) -> u64 {
    return put_src(ts[t], te[t]);
}

fn viol(t: u64, rule: u64) -> u64 {
    nviol = nviol + 1;
    put('c');
    put('t');
    put('l');
    put('i');
    put('n');
    put('t');
    put(':');
    put(' ');
    put_tok(cur_fn);
    put(' ');
    put('l');
    put('i');
    put('n');
    put('e');
    put(' ');
    put_num(tl[t]);
    put(':');
    put(' ');
    put_word(rule);
    put('\n');
    return 0;
}

var rules: [u8; 128] = "branch return loop index div addr call taint ";

fn put_word(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w fuel 128 {
        while rules[i] != ' ' fuel 128 {
            i = i + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    while rules[i] != ' ' fuel 128 {
        put(rules[i]);
        i = i + 1;
    }
    return 0;
}

const R_BRANCH = 0;
const R_RETURN = 1;
const R_LOOP = 2;
const R_INDEX = 3;
const R_DIV = 4;
const R_ADDR = 5;
const R_CALL = 6;
const R_TAINT = 7;

// The token after the matching closer of the opener at t.
fn skip_group(t: u64) -> u64 {
    let d = 0;
    let i = t;
    while i < nt fuel MAXT {
        if is_p(i, '(', 0) || is_p(i, '[', 0) || is_p(i, '{', 0) {
            d = d + 1;
        } else if is_p(i, ')', 0) || is_p(i, ']', 0) || is_p(i, '}', 0) {
            d = d - 1;
            if d == 0 {
                return i + 1;
            }
        }
        i = i + 1;
    }
    return nt;
}

// The index of the next ';' at depth 0 from t.
fn stmt_end(t: u64) -> u64 {
    let i = t;
    while i < nt fuel MAXT {
        if is_p(i, ';', 0) {
            return i;
        }
        if is_p(i, '(', 0) || is_p(i, '[', 0) {
            i = skip_group(i);
        } else {
            i = i + 1;
        }
    }
    return nt;
}

fn starts_ct(t: u64) -> u64 {
    return te[t] - ts[t] > 3 && src[ts[t]] == 'c' && src[ts[t] + 1] == 't' && src[ts[t] + 2] == '_';
}

fn allowed_intrinsic(t: u64) -> u64 {
    let w = W_WADD;
    while w <= W_STORE8 fuel 8 {
        if id_is(t, w) {
            return 1;
        }
        w = w + 1;
    }
    return 0;
}

// Check the expression tokens a..b for index, div, call and addr rules;
// pub_stmt says the whole statement is public (div then allowed).
fn check_expr(a: u64, b: u64, pub_stmt: u64) -> u64 {
    let t = a;
    while t < b fuel MAXT {
        if is_p(t, '&', '&') || is_p(t, '|', '|') {
            viol(t, R_BRANCH);
        }
        if (is_p(t, '/', 0) || is_p(t, '%', 0)) && !pub_stmt {
            viol(t, R_DIV);
        }
        if is_p(t, '[', 0) {
            let e = skip_group(t);
            if !pub_range(t + 1, e - 1) {
                viol(t, R_INDEX);
            }
            t = e;
        } else if tk[t] == T_ID && is_p(t + 1, '(', 0) {
            let e = skip_group(t + 1);
            if !starts_ct(t) && !allowed_intrinsic(t) {
                viol(t, R_CALL);
            }
            if id_is(t, W_LOAD64) || id_is(t, W_LOAD64 + 1) || id_is(t, W_LOAD64 + 2) || id_is(t, W_STORE8) {
                // the first argument is the address
                let c = t + 2;
                while c < e - 1 && !is_p(c, ',', 0) fuel MAXT {
                    if is_p(c, '(', 0) || is_p(c, '[', 0) {
                        c = skip_group(c);
                    } else {
                        c = c + 1;
                    }
                }
                if !pub_range(t + 2, c) {
                    viol(t, R_ADDR);
                }
            }
            check_expr(t + 2, e - 1, pub_stmt);
            t = e;
        } else {
            t = t + 1;
        }
    }
    return 0;
}

// Check the ct_ function whose name is token f; returns the token after it.
fn check_fn(f: u64) -> u64 {
    cur_fn = f;
    nfn = nfn + 1;
    npub = 0;
    // parameters named by a ct-public annotation right before "fn"
    if f >= 2 && tk[f - 2] == T_ANN {
        let p = f + 2;
        let close = skip_group(f + 1) - 1;
        while p < close fuel MAXT {
            if tk[p] == T_ID && is_p(p + 1, ':', 0) {
                let s = ts[f - 2];
                while s < te[f - 2] fuel MAX_SRC {
                    let e = s;
                    while e < te[f - 2] && (is_alpha(src[e]) || is_digit(src[e])) fuel MAX_SRC {
                        e = e + 1;
                    }
                    if e > s && same(s, e, ts[p], te[p]) {
                        add_pub(p);
                        pub_pin[npub - 1] = 1;
                    }
                    s = e + 1;
                }
            }
            p = p + 1;
        }
    }
    let body = skip_group(f + 1);
    while body < nt && !is_p(body, '{', 0) fuel MAXT {
        body = body + 1;
    }
    let end = skip_group(body) - 1;
    prepass(body, end);
    let t = body + 1;
    let returns = 0;
    while t < end fuel MAXT {
        if is_p(t, '{', 0) || is_p(t, '}', 0) {
            t = t + 1;
        } else if id_is(t, W_IF) || id_is(t, W_ELSE) || id_is(t, W_BREAK) || id_is(t, W_CONTINUE) {
            viol(t, R_BRANCH);
            t = t + 1;
        } else if id_is(t, W_WHILE) {
            let fu = t + 1;
            while fu < end && !id_is(fu, W_FUEL) fuel MAXT {
                fu = fu + 1;
            }
            if !(tk[t + 1] == T_ID && is_pub_id(t + 1) && is_p(t + 2, '<', 0) && pub_range(t + 3, fu)) {
                viol(t, R_LOOP);
            }
            check_expr(t + 1, fu, 1);
            t = fu + 2;
        } else if id_is(t, W_RETURN) {
            let e = stmt_end(t);
            returns = returns + 1;
            if e + 1 != end {
                viol(t, R_RETURN);
            }
            check_expr(t + 1, e, 0);
            t = e + 1;
        } else if id_is(t, W_LET) {
            let e = stmt_end(t);
            let rhs = t + 2;
            while rhs < e && !is_p(rhs, '=', 0) fuel 8 {
                rhs = rhs + 1;
            }
            check_expr(rhs + 1, e, is_pub_id(t + 1));
            t = e + 1;
        } else {
            let e = stmt_end(t);
            if tk[t] == T_ID && is_p(t + 1, '=', 0) {
                check_expr(t + 2, e, is_pub_id(t));
            } else {
                check_expr(t, e, 0);
            }
            t = e + 1;
        }
    }
    if returns != 1 {
        viol(end, R_RETURN);
    }
    return end + 1;
}

fn main() -> u64 {
    read_all();
    lex_all();
    // consts are public everywhere
    let t = 0;
    while t < nt fuel MAXT {
        if id_is(t, W_CONST) && t + 1 < nt && tk[t + 1] == T_ID {
            con_s[ncon] = ts[t + 1];
            con_e[ncon] = te[t + 1];
            ncon = ncon + 1;
        }
        t = t + 1;
    }
    t = 0;
    while t < nt fuel MAXT {
        if id_is(t, W_FN) && t + 1 < nt && tk[t + 1] == T_ID && starts_ct(t + 1) {
            t = check_fn(t + 1);
        } else {
            t = t + 1;
        }
    }
    put('c');
    put('t');
    put('l');
    put('i');
    put('n');
    put('t');
    put(':');
    put(' ');
    put_num(nfn);
    put(' ');
    put('f');
    put('n');
    put(' ');
    put_num(nviol);
    put(' ');
    put('v');
    put('\n');
    flush();
    if nviol != 0 {
        return 1;
    }
    return 0;
}
