// tl0c slot regions (docs/ARCHITECTURE.md, "tl0 safety: past bug classes
// as compile errors"): owners for the slots of shared scratch arrays such
// as secp256k1.tl's k6v, so that two modules' use of one slot fails to
// compile. The constant-time ECDH ladder once cleared k6v slots 37..39,
// which secp256k1_jit.tl keeps p, n and its argument words in, and the next
// ecrecover never finished its inversion.
//
//     @slots(A, N) const R = S;      R owns slots S .. S + N - 1 of A
//     @slots(A, N, P) const R = S;   R is a part of region P (its owner's
//                                    scratch: parts of one region may
//                                    overlap each other)
//     @slots(A, p, q, ...) fn f(...) f's parameters p, q, ... are slots
//                                    of A
//
// The checks (run with the others in sf_check, on by default):
//     96  two regions of A that are not parts of one another overlap
//     97  a part is not inside its region (or P is not a region of A)
//     98  R + K with a literal or const K at least R's N
//     99  a call passes a slot parameter of A a literal, or a const that
//         is not a region of A (or R + K for such a const)
// A slot argument that is a local or any other expression is not checked
// (counted in ow_nun); R and R + K arguments are (ow_nck).

const OW_CAP = 4096;
var ow_rn: [u64; OW_CAP];
var ow_ra: [u64; OW_CAP];
var ow_rs: [u64; OW_CAP];
var ow_rl: [u64; OW_CAP];
var ow_rp: [u64; OW_CAP];
var ow_rt: [u64; OW_CAP];
var ow_nr: u64;
var ow_fs: [u64; OW_CAP];
var ow_ft: [u64; OW_CAP];
var ow_nf: u64;
// Per symbol: its region + 1, its function's slot array + 1, and the slot
// parameter mask.
var ow_ri: [u64; SYM_CAP];
var ow_fa: [u64; SYM_CAP];
var ow_fm: [u64; SYM_CAP];
var ow_nck: u64;
var ow_nun: u64;

// sf_attrs: @slots's "(" + 1 before the item at token j (const or fn).
fn ow_note(j: u64, p: u64) -> u64 {
    if ow_nr == OW_CAP || ow_nf == OW_CAP {
        t0_fail(45);
    }
    if sf_iskw(j, S_CONST) {
        ow_rn[ow_nr] = tok_val[j + 1];
        ow_rt[ow_nr] = p;
        ow_nr = ow_nr + 1;
    } else {
        ow_fs[ow_nf] = tok_val[j + 1];
        ow_ft[ow_nf] = p;
        ow_nf = ow_nf + 1;
    }
    return 0;
}

// The index of parameter name s in function token t's list, or SF_NONE.
fn ow_param(t: u64, s: u64) -> u64 {
    let k = 0;
    let e = sf_find_p(t, P_LB);
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_COLON) {
            if tok_val[t] == s {
                return k;
            }
            k = k + 1;
        }
        t = t + 1;
    }
    return SF_NONE;
}

// Read the regions' and the functions' attributes.
fn ow_read() -> u64 {
    let i = 0;
    while i < ow_nr fuel OW_CAP {
        tp = ow_rt[i];
        let line = tok_line[tp];
        let a = tok_val[tp];
        if tok_kind[tp] != TK_IDENT || gv_def[a] == 0 || !sf_isp(tp + 1, P_COMMA) {
            fail_at(60, line);
        }
        tp = tp + 2;
        ow_ra[i] = a;
        ow_rl[i] = ce_value(ce_expr(1));
        ow_rs[i] = cn_val[ow_rn[i]];
        ow_rp[i] = SF_NONE;
        if eat_p(P_COMMA) {
            ow_rp[i] = p_ident();
        }
        want_p(P_RP);
        if ow_ri[ow_rn[i]] != 0 || ow_rl[i] == 0 || ow_rs[i] > T0_U64_MAX - ow_rl[i] {
            fail_at(60, line);
        }
        ow_ri[ow_rn[i]] = i + 1;
        i = i + 1;
    }
    i = 0;
    while i < ow_nf fuel OW_CAP {
        tp = ow_ft[i];
        let line = tok_line[tp];
        let a = tok_val[tp];
        let f = ow_fs[i];
        if tok_kind[tp] != TK_IDENT || gv_def[a] == 0 || ow_fa[f] != 0 {
            fail_at(60, line);
        }
        tp = tp + 1;
        ow_fa[f] = a + 1;
        while eat_p(P_COMMA) fuel 64 {
            let k = ow_param(fl_tok[sf_fi[f] - 1], p_ident());
            if k >= 64 {
                fail_at(60, line);
            }
            ow_fm[f] = ow_fm[f] | (1 << k);
        }
        want_p(P_RP);
        i = i + 1;
    }
    return 0;
}

fn ow_regions() -> u64 {
    let i = 0;
    while i < ow_nr fuel OW_CAP {
        let line = tok_line[ow_rt[i]];
        if ow_rp[i] != SF_NONE {
            let q = ow_ri[ow_rp[i]];
            if q == 0 || ow_ra[q - 1] != ow_ra[i] || ow_rs[i] < ow_rs[q - 1] || ow_rs[i] + ow_rl[i] > ow_rs[q - 1] + ow_rl[q - 1] {
                sf_viol(97, line);
            }
        } else {
            let j = 0;
            while j < i fuel OW_CAP {
                if ow_rp[j] == SF_NONE && ow_ra[j] == ow_ra[i] && ow_rs[i] < ow_rs[j] + ow_rl[j] && ow_rs[j] < ow_rs[i] + ow_rl[i] {
                    sf_viol(96, line);
                    break;
                }
                j = j + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn ow_tight(t: u64) -> u64 {
    return sf_isp(t, P_STAR) || sf_isp(t, P_SLASH) || sf_isp(t, P_PCT) || sf_isp(t, P_SHL) || sf_isp(t, P_SHR);
}

// A literal or const at t: its value, or SF_NONE.
fn ow_num(t: u64) -> u64 {
    if tok_kind[t] == TK_NUM {
        return tok_val[t];
    }
    if tok_kind[t] == TK_IDENT && cn_def[tok_val[t]] {
        return cn_val[tok_val[t]];
    }
    return SF_NONE;
}

// A slot argument of array a in tokens s..e.
fn ow_arg(a: u64, s: u64, e: u64, line: u64) -> u64 {
    let n = e - s;
    if !(n == 1 || (n == 3 && sf_isp(s + 1, P_PLUS))) || (tok_kind[s] != TK_NUM && !(tok_kind[s] == TK_IDENT && cn_def[tok_val[s]])) {
        ow_nun = ow_nun + 1;
        return 0;
    }
    ow_nck = ow_nck + 1;
    let r = 0;
    if tok_kind[s] == TK_IDENT {
        r = ow_ri[tok_val[s]];
    }
    if r == 0 || ow_ra[r - 1] != a {
        sf_viol(99, line);
    }
    return 0;
}

// Calls with slot parameters, and R + K, in function i's body.
fn ow_body(i: u64) -> u64 {
    let t = sf_bs[i];
    let e = sf_be[i];
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && ow_ri[tok_val[t]] != 0 && sf_isp(t + 1, P_PLUS) && !ow_tight(t - 1) && !ow_tight(t + 3) {
            let k = ow_num(t + 2);
            let r = ow_ri[tok_val[t]] - 1;
            if k != SF_NONE && k >= ow_rl[r] {
                sf_viol(98, tok_line[t]);
            }
        }
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && ow_fa[tok_val[t]] != 0 && fn_def[tok_val[t]] != 0 {
            let f = tok_val[t];
            let a = ow_fa[f] - 1;
            let m = ow_fm[f];
            let close = sf_match(t + 1);
            let s = t + 2;
            let k = 0;
            let u = s;
            while u <= close fuel MAX_TOK {
                if u == close || sf_isp(u, P_COMMA) {
                    if k < 64 && ((m >> k) & 1) == 1 && u > s {
                        ow_arg(a, s, u, tok_line[t]);
                    }
                    k = k + 1;
                    s = u + 1;
                } else if sf_isp(u, P_LP) || sf_isp(u, P_LS) {
                    u = sf_match(u);
                }
                u = u + 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

fn ow_check() -> u64 {
    if ow_nr == 0 && ow_nf == 0 {
        return 0;
    }
    let save = tp;
    ow_read();
    tp = save;
    ow_regions();
    let i = 0;
    while i < n_fl fuel SF_FN {
        ow_body(i);
        i = i + 1;
    }
    return 0;
}
@legacy;
