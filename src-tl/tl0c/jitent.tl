// tl0c JIT entries (docs/ARCHITECTURE.md, "JIT entries with a model"): a
// call2 into generated code is checked like a direct call of the tl0
// function the code computes, instead of being a raw site (65).
//
//     @entry(B, M) var g: u64;       g holds an entry point builder B
//     @entry(B, M, G) var g: u64;    returned; M is the checked tl0 function
//                                    its code computes; G (optional) a
//                                    guard global: G != 0 means g != 0
//
// A call2(g, x, y) site then counts as M(x, f1, f2, ..) with y = f1 |
// (f2 << 16) | (f3 << 32) | .. (M's first parameter in rdi, the others as
// 16-bit fields of rsi, low first): M's @pre (72), its @slots (tl0c/own.tl:
// 99, 100), refined parameters and region contracts are proven at the site
// as at a direct call of M, and the call does not count as a raw site. What
// stays trusted is the builder's contract, one line per builder in the
// intrinsic registry with its differential test: the code at an entry B
// returned is nonzero and computes M on the decoded arguments, writing only
// what M writes.
//
//     140 a store to an entry other than "g = B(..);" or "g = 0;" (no 0 for
//         a guarded entry), bufaddr(g), a local or parameter named g (it
//         would shadow the entry at a call2), or a declaration whose builder or
//         model is not a function, whose model is @trusted or has no
//         parameters (or more than 9), or whose entry or guard is not a u64
//         global
//     141 a store to a guard that is neither a number nor a restore (a
//         local x whose one declaration in the function is "let x = G;"
//         and that is never assigned again: a value G held before),
//         bufaddr of a guard, a local or parameter named G, or a nonzero
//         number stored in a function
//         that does not first set every entry the guard covers: "g =
//         B(..);" among the function's top-level statements before the
//         store, or a top-level call of a function that has it among its
//         own top-level statements before any return. Entries are never
//         reset to 0 (140), so by induction G != 0 means every entry it
//         covers holds what B returned.
//     142 call2(g, x, y) whose y is not f1 | (f2 << 16) | .. with one field
//         per parameter of M after the first, each a local, parameter or
//         number proven below 2^16
//     143 call2(g, ..) where neither g != 0 nor g's guard != 0 is proven
//
// A call2 whose target is not an entry stays a raw site. In a @trusted
// function a call2 into an entry that fails 142 or 143 is a raw site too
// (counted, not an error), as before. tlc check0 prints "jit entries E
// calls C" after the summary when the program declares an entry: C counts
// the call2 sites checked against their model.

const JE_MAX = 512;
const JE_MF = 8;                  // fields of rsi: M has at most 1 + JE_MF parameters
var je_m: [u64; SYM_CAP];         // per entry global: its model's symbol + 1
var je_b: [u64; SYM_CAP];         // its builder's symbol + 1
var je_g: [u64; SYM_CAP];         // its guard's symbol + 1, 0: none
var je_isg: [u8; SYM_CAP];        // 1 when the symbol guards an entry
var je_list: [u64; JE_MAX];
var je_line: [u64; JE_MAX];
@capacity(JE_MAX, fatal) var je_n: u64;
var je_pm: u64;                   // pending (pass 1): model, builder, guard symbol + 1
var je_pb: u64;
var je_pg: u64;
var je_ncall: u64;
// je_decode's result: the token ranges [je_ds[k], je_de[k]) of M's
// arguments, je_dn of them; the fields are one token each.
var je_ds: [u64; 16];
var je_de: [u64; 16];
var je_dn: u64;
// je_pre's verdict for the call2 being walked: its target is proven nonzero.
var je_nz: u64;
var je_txt: [u8; 24] = "jit entries \0 calls \0";

@total fn je_reset_p() -> u64 {
    je_pm = 0;
    je_pb = 0;
    je_pg = 0;
    return 0;
}

// Pass 1, after "@entry": "(B, M)" or "(B, M, G)", names that may be
// declared later (je_check resolves them).
@total fn je_attr() -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    let k = 0;
    while k < 3 fuel 3 {
        let t = tp;
        if t >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[t] != TK_IDENT {
            t0_fail(60);
        }
        let s = tok_val[t];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if k == 0 {
            je_pb = s + 1;
        } else if k == 1 {
            je_pm = s + 1;
        } else {
            je_pg = s + 1;
        }
        tp = t + 1;
        k = k + 1;
        if k >= 2 && eat_p(P_COMMA) == 0 {
            break;
        }
        if k < 2 {
            want_p(P_COMMA);
        }
    }
    want_p(P_RP);
    return 0;
}

// The var item name's @entry.
fn je_attr_var(name: u64) -> u64 {
    if je_pm != 0 {
        if je_n == JE_MAX {
            t0_fail(45);
        }
        let t = tp;
        if name >= SYM_CAP || t == 0 || t > MAX_TOK {
            fail_at(1, 0);
        }
        if je_m[name] != 0 {
            t0_fail(60);
        }
        je_m[name] = je_pm;
        je_b[name] = je_pb;
        je_g[name] = je_pg;
        let g = je_pg;
        if g != 0 {
            if g > SYM_CAP {
                fail_at(1, 0);
            }
            je_isg[g - 1] = 1;
        }
        je_list[je_n] = name;
        je_line[je_n] = tok_line[t - 1];
        je_n = je_n + 1;
    }
    je_reset_p();
    return 0;
}

// Whether s is a u64 global.
@total fn je_u64g(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if gv_def[s] == 0 {
        return 0;
    }
    let ty = gv_ty[s];
    if ty >= MAX_TY {
        fail_at(1, 0);
    }
    return ty_kind[ty] == TYK_U64;
}

// The entry symbol of the call2 whose "(" is at t (call2(g, ..) with g a
// bare entry global), or SF_NONE.
@total fn je_target(t: u64) -> u64 {
    if je_n == 0 || t >= MAX_TOK - 2 {
        return SF_NONE;
    }
    if !sf_isp(t, P_LP) || tok_kind[t + 1] != TK_IDENT || !sf_isp(t + 2, P_COMMA) {
        return SF_NONE;
    }
    let g = tok_val[t + 1];
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    if je_m[g] == 0 {
        return SF_NONE;
    }
    return g;
}

// det.tl: whether the call2 named at token t runs an entry's code.
@total fn je_call_at(t: u64) -> u64 {
    if t >= MAX_TOK - 1 {
        return 0;
    }
    return je_target(t + 1) != SF_NONE;
}

// A field of rsi: one token, a local or parameter or a number.
@total fn je_term(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    return tok_kind[t] == TK_IDENT || tok_kind[t] == TK_NUM;
}

// Decodes call2(g, x, y) at its "(" t into M's arguments (je_ds, je_de,
// je_dn): x, then y's fields f1 | (f2 << 16) | ..; 0 when y has another
// shape.
@total fn je_decode(t: u64) -> u64 {
    je_dn = 0;
    if je_target(t) == SF_NONE {
        return 0;
    }
    let close = sf_match(t);
    if close >= MAX_TOK {
        fail_at(1, 0);
    }
    // x: up to the next comma outside parentheses and brackets
    let xs = t + 3;
    let u = xs;
    let st = 0;
    while st < MAX_TOK && u < close && !sf_isp(u, P_COMMA) fuel MAX_TOK {
        st = st + 1;
        if sf_isp(u, P_LP) || sf_isp(u, P_LS) {
            u = sf_match(u);
        }
        if u >= MAX_TOK - 1 {
            fail_at(1, 0);
        }
        u = u + 1;
    }
    if u >= close || u == xs {
        return 0;
    }
    je_ds[0] = xs;
    je_de[0] = u;
    // y: f1 then "| (fk << 16 (k - 1))" for k = 2, 3, ..
    let v = u + 1;
    if v >= close || !je_term(v) {
        return 0;
    }
    je_ds[1] = v;
    je_de[1] = v + 1;
    let n = 2;
    v = v + 1;
    let it = 0;
    while it < 64 && v < close fuel 64 {
        it = it + 1;
        if n > JE_MF || n >= 16 || v + 6 > close {
            return 0;
        }
        if !sf_isp(v, P_PIPE) || !sf_isp(v + 1, P_LP) || !je_term(v + 2) || !sf_isp(v + 3, P_SHL) || tok_kind[v + 4] != TK_NUM || !sf_isp(v + 5, P_RP) {
            return 0;
        }
        if tok_val[v + 4] != 16 * (n - 1) {
            return 0;
        }
        je_ds[n] = v + 2;
        je_de[n] = v + 3;
        n = n + 1;
        v = v + 6;
    }
    je_dn = n;
    return 1;
}

// The model's symbol for entry g (je_m holds it + 1).
@total fn je_model(g: u64) -> u64 {
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    let m = je_m[g];
    if m == 0 || m > SYM_CAP {
        fail_at(1, 0);
    }
    return m - 1;
}

// sf_call_d, before a call2's havoc of the tracked globals (sf_gh_call):
// whether its target (arguments at base) is proven nonzero, by its own
// value or by its guard's.
fn je_pre(base: u64, na: u64) -> u64 {
    je_nz = 0;
    if je_n == 0 || na != 3 || base >= SF_ARGS {
        return 0;
    }
    let t = rg_at[base];
    if t == 0 || t >= MAX_TOK {
        return 0;
    }
    let g = je_target(t - 1);
    if g == SF_NONE {
        return 0;
    }
    if g >= SYM_CAP {
        fail_at(1, 0);
    }
    if sf_asl[base] >= 1 {
        je_nz = 1;
        return 0;
    }
    let gd = je_g[g];
    if gd != 0 {
        if gd > SYM_CAP {
            fail_at(1, 0);
        }
        let s = gd - 1;
        if sf_loc[s] == 3 && sf_vlo[s] >= 1 {
            je_nz = 1;
        }
    }
    return 0;
}

// The value interval of the one-token field at t: sf_rlo, sf_rhi and its
// local in sf_rsym (SF_NONE for a number); 0 when it is neither.
@total fn je_field(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    sf_rsym = SF_NONE;
    if tok_kind[t] == TK_NUM {
        sf_rlo = tok_val[t];
        sf_rhi = sf_rlo;
        return 1;
    }
    let s = tok_val[t];
    if tok_kind[t] != TK_IDENT || s >= SYM_CAP {
        return 0;
    }
    if sf_loc[s] == 0 {
        return 0;
    }
    sf_rlo = sf_vlo[s];
    sf_rhi = sf_vhi[s];
    sf_rsym = s;
    return 1;
}

// sf_call_d's call2 with arguments at base (na of them) on line line:
// 1 when it calls an entry and is checked as a call of the entry's model
// (no raw site), 0 when it stays a raw site.
fn je_site(base: u64, na: u64, line: u64) -> u64 {
    if je_n == 0 || na != 3 || base >= SF_ARGS - 3 {
        return 0;
    }
    let t0 = rg_at[base];
    if t0 == 0 || t0 >= MAX_TOK {
        return 0;
    }
    let g = je_target(t0 - 1);
    if g == SF_NONE {
        return 0;
    }
    let m = je_model(g);
    if fn_def[m] == 0 || sf_fi[m] == 0 {
        // je_check reports the declaration (140)
        return 0;
    }
    let j = sf_fn_of(m);
    let np = fn_np[m];
    if np == 0 || np > JE_MF + 1 {
        return 0;
    }
    if je_nz == 0 {
        if sf_ctot == 0 {
            return 0;
        }
        sf_viol(143, line);
        return 1;
    }
    if je_decode(t0 - 1) == 0 || je_dn != np {
        if sf_ctot == 0 {
            return 0;
        }
        sf_viol(142, line);
        return 1;
    }
    // M's arguments after the call2's own three: x as walked, then the
    // fields from their locals' facts.
    let nb = base + 3;
    let top = nb + np;
    if top >= SF_ARGS {
        t0_lim(18);
        return 0;
    }
    sf_asl[nb] = sf_asl[base + 1];
    sf_ash[nb] = sf_ash[base + 1];
    sf_ass[nb] = sf_ass[base + 1];
    rg_ak[nb] = rg_ak[base + 1];
    rg_av[nb] = rg_av[base + 1];
    rg_ar[nb] = rg_ar[base + 1];
    rg_at[nb] = rg_at[base + 1];
    let k = 1;
    while k < np && k < 16 fuel 16 {
        let ft = je_ds[k];
        if je_field(ft) == 0 || sf_rhi > 65535 {
            if sf_ctot == 0 {
                return 0;
            }
            sf_viol(142, line);
            return 1;
        }
        let ix = nb + k;
        if ix >= SF_ARGS {
            fail_at(1, 0);
        }
        sf_asl[ix] = sf_rlo;
        sf_ash[ix] = sf_rhi;
        sf_ass[ix] = sf_rsym;
        rg_ak[ix] = 0;
        rg_av[ix] = 0;
        rg_ar[ix] = 0;
        rg_at[ix] = ft;
        k = k + 1;
    }
    let save = sf_asp;
    sf_asp = top;
    let a = sf_attr[m];
    if sf_ctot && (a & (SF_A_TOTAL | SF_A_TRUSTED)) == 0 && in_callee_ok(j) == 0 {
        sf_viol(66, line);
    }
    if (a & SF_A_PRE) != 0 {
        sf_pre_site(j, nb, np, line);
    }
    md_ty_site(j, nb, np, line);
    rg_call(j, nb, np, line);
    sf_asp = save;
    if sf_quiet == 0 && sf_infer == 0 {
        je_ncall = wadd(je_ncall, 1);
    }
    return 1;
}

// own.tl's ow_body, at a call2 whose "(" is t in function i: M's slot
// parameters' arguments (x and the fields) must be followable (99, 100).
fn je_own(i: u64, t: u64) -> u64 {
    if je_decode(t) == 0 {
        return 0;
    }
    let g = je_target(t);
    let m = je_model(g);
    let fa = ow_fa[m];
    if fa == 0 || fn_def[m] == 0 {
        return 0;
    }
    let msk = ow_fm[m];
    let q = ow_fq[m];
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    let line = tok_line[t];
    let k = 0;
    while k < je_dn && k < 16 fuel 16 {
        if ((msk >> k) & 1) == 1 {
            ow_arg(i, fa - 1, je_ds[k], je_de[k], line);
        } else if ((q >> k) & 1) == 1 {
            let fb = ow_fb[m];
            if fb == 0 {
                fail_at(1, 0);
            }
            ow_arg(i, fb - 1, je_ds[k], je_de[k], line);
        }
        k = k + 1;
    }
    return 0;
}

// Whether "g = B(" is one of the top-level statements of function i in
// tokens before e; with nor, only when no return comes before it.
fn je_sets_top(i: u64, g: u64, b: u64, e: u64, nor: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let d = 0;
    let lim = sf_min(e, sf_be[i]);
    while t < lim && t < MAX_TOK fuel MAX_TOK {
        if t + 3 >= MAX_TOK {
            return 0;
        }
        if sf_isp(t, P_LB) {
            if d >= MAX_TOK {
                fail_at(1, 0);
            }
            d = d + 1;
        } else if sf_isp(t, P_RB) {
            if d == 0 {
                fail_at(1, 0);
            }
            d = d - 1;
        } else if nor && sf_iskw(t, S_RETURN) {
            return 0;
        } else if d == 1 && tok_kind[t] == TK_IDENT && tok_val[t] == g && sf_isp(t + 1, P_EQ) && sf_iskw(t + 2, b) && sf_isp(t + 3, P_LP) {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// Whether every entry guard s covers is set in function i before token e:
// at its top level, or by a top-level call (one level) of a function that
// sets it at its own top level before any return.
fn je_guard_ok(i: u64, s: u64, e: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let k = 0;
    while k < je_n fuel JE_MAX {
        let g = je_list[k];
        if g >= SYM_CAP {
            fail_at(1, 0);
        }
        if je_g[g] == s + 1 {
            let b = je_b[g];
            if b == 0 || b > SYM_CAP {
                fail_at(1, 0);
            }
            let found = je_sets_top(i, g, b - 1, e, 0);
            // top-level calls: a statement "h(" after "{", ";" or "}"
            let t0 = sf_bs[i];
            if t0 >= MAX_TOK {
                fail_at(1, 0);
            }
            let t = t0 + 1;
            let d = 1;
            while found == 0 && t < e && t < MAX_TOK - 1 fuel MAX_TOK {
                if sf_isp(t, P_LB) {
                    if d >= MAX_TOK {
                        fail_at(1, 0);
                    }
                    d = d + 1;
                } else if sf_isp(t, P_RB) {
                    if d == 0 {
                        fail_at(1, 0);
                    }
                    d = d - 1;
                } else if d == 1 && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && (sf_isp(t - 1, P_SEMI) || sf_isp(t - 1, P_LB) || sf_isp(t - 1, P_RB)) {
                    let h = tok_val[t];
                    if h >= SYM_CAP {
                        fail_at(1, 0);
                    }
                    let hf = sf_fi[h];
                    if hf != 0 && hf <= SF_FN && fn_def[h] != 0 {
                        found = je_sets_top(hf - 1, g, b - 1, MAX_TOK, 1);
                    }
                }
                t = t + 1;
            }
            if found == 0 {
                return 0;
            }
        }
        k = k + 1;
    }
    return 1;
}

// Whether local x in function i is a saved copy of guard s: its one
// declaration "let x = s;", never assigned again.
fn je_restore_ok(i: u64, x: u64, s: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    let nl = 0;
    while t < e && t < MAX_TOK fuel MAX_TOK {
        if t + 4 >= MAX_TOK || t == 0 {
            return 0;
        }
        if tok_kind[t] == TK_IDENT && tok_val[t] == x {
            if sf_iskw(t - 1, S_LET) {
                if !(sf_isp(t + 1, P_EQ) && sf_iskw(t + 2, s) && sf_isp(t + 3, P_SEMI)) {
                    return 0;
                }
                if nl != 0 {
                    return 0;
                }
                nl = 1;
            } else if sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT) {
                return 0;
            }
        }
        t = t + 1;
    }
    return nl == 1;
}

// After pass 2 (sf_check): the declarations, every store to an entry or a
// guard, and bufaddr of either, over every function body.
fn je_check() -> u64 {
    if je_n == 0 {
        return 0;
    }
    let k = 0;
    while k < je_n fuel JE_MAX {
        let g = je_list[k];
        if g >= SYM_CAP {
            fail_at(1, 0);
        }
        let m = je_model(g);
        let b = je_b[g];
        let gd = je_g[g];
        if b == 0 || b > SYM_CAP || gd > SYM_CAP {
            fail_at(1, 0);
        }
        let bad = je_u64g(g) == 0 || fn_def[b - 1] == 0 || fn_def[m] == 0 || fn_np[m] == 0 || fn_np[m] > 1 + JE_MF || (sf_attr[m] & SF_A_TRUSTED) != 0;
        if gd != 0 && je_u64g(gd - 1) == 0 {
            bad = 1;
        }
        if bad {
            sf_viol(140, je_line[k]);
        }
        k = k + 1;
    }
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        // from the parameter list: a parameter or local named as an entry
        // or a guard would shadow it
        let t = fl_tok[i];
        let e = sf_be[i];
        if t == 0 {
            fail_at(1, 0);
        }
        while t < e && t < MAX_TOK - 4 fuel MAX_TOK {
            if tok_kind[t] == TK_IDENT {
                let s = tok_val[t];
                if s >= SYM_CAP {
                    fail_at(1, 0);
                }
                let decl = sf_iskw(t - 1, S_LET) || (t < sf_bs[i] && sf_isp(t + 1, P_COLON));
                if decl && je_m[s] != 0 {
                    sf_viol(140, tok_line[t]);
                }
                if decl && je_isg[s] != 0 {
                    sf_viol(141, tok_line[t]);
                }
                let st = sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT) && !sf_iskw(t - 1, S_LET);
                if s == S_BUFADDR && sf_isp(t + 1, P_LP) && tok_kind[t + 2] == TK_IDENT {
                    let a = tok_val[t + 2];
                    if a >= SYM_CAP {
                        fail_at(1, 0);
                    }
                    if je_m[a] != 0 {
                        sf_viol(140, tok_line[t]);
                    }
                    if je_isg[a] != 0 {
                        sf_viol(141, tok_line[t]);
                    }
                }
                if st && je_m[s] != 0 {
                    let b = je_b[s];
                    if b == 0 || b > SYM_CAP {
                        fail_at(1, 0);
                    }
                    let zero = tok_kind[t + 2] == TK_NUM && tok_val[t + 2] == 0 && sf_isp(t + 3, P_SEMI);
                    let built = sf_iskw(t + 2, b - 1) && sf_isp(t + 3, P_LP) && sf_isp(sf_cadd(sf_match(t + 3), 1), P_SEMI);
                    if !(built || (zero && je_g[s] == 0)) {
                        sf_viol(140, tok_line[t]);
                    }
                }
                if st && je_isg[s] != 0 {
                    let rs = tok_kind[t + 2] == TK_IDENT && sf_isp(t + 3, P_SEMI);
                    if rs {
                        if je_restore_ok(i, tok_val[t + 2], s) == 0 {
                            sf_viol(141, tok_line[t]);
                        }
                    } else if tok_kind[t + 2] != TK_NUM || !sf_isp(t + 3, P_SEMI) {
                        sf_viol(141, tok_line[t]);
                    } else if tok_val[t + 2] != 0 && je_guard_ok(i, s, t) == 0 {
                        sf_viol(141, tok_line[t]);
                    }
                }
            }
            t = t + 1;
        }
        i = i + 1;
    }
    return 0;
}

@total fn je_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while i < 24 && k < w fuel 24 {
        if je_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 24 && je_txt[i] != 0 fuel 24 {
        put(je_txt[i]);
        i = i + 1;
    }
    return 0;
}

// check0's line after the summary.
@total fn je_report() -> u64 {
    if je_n == 0 {
        return 0;
    }
    je_putw(0);
    put_num(je_n);
    je_putw(1);
    put_num(je_ncall);
    sf_putw(24);
    return 0;
}
