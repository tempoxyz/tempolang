// tl0c checks on by default (docs/ARCHITECTURE.md, "Checks on by
// default"): every function is checked unless it is @trusted("reason") or
// its file carries the transitional @legacy; marker. A checked function
// gets the @total checks of tl0c/safety.tl: every trap site in it proven
// unreachable (65; raw memory and syscall sites count), it calls only
// checked or @trusted functions (66) and it is not recursive without a
// proven @rec depth (67).
//
// Module attributes are attributes followed by ";" instead of an item, at
// item level anywhere in a file, and apply to the whole file:
//
//     @legacy;              transitional: the file's functions are not
//                           checked (only its @total ones are); counted as
//                           legacy-unchecked by scripts/meter.sh
//     @trusted("reason");   every function of the file is trusted (its
//                           @total ones are still checked)
//
// Any other module attribute, or @legacy before an item, is 60.
//
// More passes over checked functions (range, invariants, atomic reverts,
// cost bounds, information flow, ...) go in their own files and are run
// from sf_passes, each on the functions where sf_is_checked(i).
//
// tlc meter0 (tl0c_meter0) reads one file and prints its function lines by
// mode for scripts/meter.sh.

const SF_M_LEGACY = 1;
const SF_M_TRUSTED = 2;

// Per file (tl0c/scope.tl's file index): its module mode bits.
var sf_fmode: [u8; MAX_FILES1];
// Pending while pass 1 reads attributes: @legacy, @trusted's reason token
// + 1; per function symbol, its @trusted reason token + 1.
var sf_plg: u64;
var sf_ptr: u64;
var sf_trs: [u64; SYM_CAP];
// Per function (fl_*): checked because of the default, not an attribute.
var sf_dflt: [u8; SF_FN];

// The file token t is in: the number of file breaks at or before it.
@total fn sf_file_of(t: u64) -> u64 {
    let lo = 0;
    let hi = n_fs;
    let k = 0;
    while k < 64 && lo < hi fuel 64 {
        if lo > MAX_FILES || hi > MAX_FILES {
            fail_at(1, 0);
        }
        let m = (lo + hi) >> 1;
        if m >= MAX_FILES {
            fail_at(1, 0);
        }
        if fs_tok[m] <= t {
            lo = m + 1;
        } else {
            hi = m;
        }
        k = k + 1;
    }
    return lo;
}

// sf_attrs read attributes followed by ";": a module attribute. Only
// @legacy and @trusted("reason") are; the file gets their mode.
@total fn sf_module_attr() -> u64 {
    if (sf_pa & (255 - SF_A_TRUSTED)) != 0 || sf_pr != 0 {
        t0_fail(60);
    }
    let f = sf_file_of(tp);
    dt_module_attr(f);
    if sf_phalt {
        // @halts("reason");: the file's @total functions may halt.
        if f >= MAX_FILES1 {
            fail_at(1, 0);
        }
        sf_fileh[f] = 1;
        sf_phalt = 0;
    }
    if sf_plg {
        if f >= MAX_FILES1 {
            fail_at(1, 0);
        }
        sf_fmode[f] = sf_fmode[f] | SF_M_LEGACY;
    }
    if (sf_pa & SF_A_TRUSTED) != 0 {
        if f >= MAX_FILES1 {
            fail_at(1, 0);
        }
        sf_fmode[f] = sf_fmode[f] | SF_M_TRUSTED;
    }
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = t + 1;
    sf_pa = 0;
    sf_pb = 0;
    sf_prr = 0;
    sf_ppre = 0;
    sf_plg = 0;
    sf_ptr = 0;
    return 1;
}

// Before the walks: every function of a file without a module mode that is
// not @trusted is checked, as if @total.
@total fn sf_default_checks() -> u64 {
    let i = 0;
    while i < n_fl fuel SF_FN {
        let s = fl_sym[i];
        let fi = sf_file_of(fl_tok[i]);
        if s >= SYM_CAP || fi >= MAX_FILES1 {
            fail_at(1, 0);
        }
        if sf_fmode[fi] == 0 && (sf_attr[s] & (SF_A_TRUSTED | SF_A_TOTAL)) == 0 {
            sf_attr[s] = sf_attr[s] | SF_A_TOTAL;
            sf_dflt[i] = 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether function i (fl_*) is checked: by default or by @total.
@total fn sf_is_checked(i: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    return (sf_attr[s] & SF_A_TOTAL) != 0;
}

// The passes after safety.tl's (one call each). Most run over checked
// functions only; effects (tl0c/effects.tl, 90) runs over every function,
// @legacy and @trusted ones too: an effect is a call-graph rule, never
// trusted away, so an unchecked caller of an @effect function still needs
// the @effect or the @grant.
fn sf_passes() -> u64 {
    sf_roots();
    // units and sealed types (tl0c/units.tl): in every function, reported
    // through sf_viol in the checked ones
    un_check();
    // determinism (tl0c/det.tl): over every function, like effects
    dt_check();
    return 0;
}

// ---- tlc meter0 ----

// Per function of the file: its first and last line, symbol, whether it
// is @total (or @consensus), and whether @trusted (its reason token + 2,
// 1 without one).
var mt_l0: [u64; SF_FN];
var mt_l1: [u64; SF_FN];
var mt_sym: [u64; SF_FN];
var mt_tot: [u8; SF_FN];
var mt_tr: [u64; SF_FN];
// Whether it carries @halts("reason") (checked like @total, may halt).
var mt_h: [u8; SF_FN];
var mt_det: [u8; SF_FN];        // 1 @deterministic, 2 @nondeterministic (tl0c/det.tl)
// @refines(REF, ABS): REF's token + 1 and ABS's (0: none); @unrefined:
// its reason's token + 1 (scripts/meter.sh's refinement lines)
var mt_rf: [u64; SF_FN];
var mt_ra: [u64; SF_FN];
var mt_ru: [u64; SF_FN];
@capacity(SF_FN, fatal) var mt_n: u64;
var mt_w: [u8; 16] = "meter0";

// Whether the NUL-terminated argument at a is "meter0".
@span(a, 8) fn mt_is_meter0(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        if load8(a + i) != mt_w[i] {
            return 0;
        }
        if mt_w[i] == 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// A string token's text (t1 = token + 1; 0 prints "-").
@total fn mt_str(t1: u64) -> u64 {
    if t1 == 0 {
        put('-');
        return 0;
    }
    let t = t1 - 1;
    let k = 0;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    let n = tok_len[t];
    let b = tok_val[t];
    if n > STR_CAP || b > STR_CAP {
        fail_at(1, 0);
    }
    while k < n fuel STR_CAP {
        let p = b + k;
        if p >= STR_CAP {
            fail_at(1, 0);
        }
        let c = str_pool[p];
        if c == '|' || c == 10 {
            c = ' ';
        }
        put(c);
        k = k + 1;
    }
    return 0;
}

// An identifier token's name.
@total fn mt_tok_sym(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    return mt_sym_put(un_tv(t));
}

@total fn mt_sym_put(s: u64) -> u64 {
    let k = 0;
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let n = sym_len[s];
    let b = sym_start[s];
    if n > POOL_CAP || b > POOL_CAP {
        fail_at(1, 0);
    }
    while k < n fuel POOL_CAP {
        let p = b + k;
        if p >= POOL_CAP {
            fail_at(1, 0);
        }
        put(sym_pool[p]);
        k = k + 1;
    }
    return 0;
}

// One file on stdin (lexed only: the builds check what it claims). Prints
//
//     C <checked lines> T <trusted lines> L <legacy lines>
//     t <function> <reason>      each @trusted function not @total
//     m <reason>                 a @trusted("reason"); module
//     r <function> <REF> <ABS>   each @refines(REF, ABS) ("-" without ABS)
//     u <function> <reason>      each @unrefined("reason")
//
// where a function's lines run from its first attribute (or fn) to its
// closing brace; lines outside functions are not counted.
fn tl0c_meter0() -> u64 {
    read_all();
    lx_init();
    t0_lex();
    let t = 0;
    let depth = 0;
    let mode = 0;
    let mrs = 0;
    let pl = 0;
    let ptot = 0;
    let ptr = 0;
    let prs = 0;
    let pdet = 0;
    let prf = 0;
    let pra = 0;
    let pru = 0;
    let ph = 0;
    let dmode = 0;
    mt_n = 0;
    // Each pass consumes a token and the EOF token is below MAX_TOK, so
    // k and t < MAX_TOK never end the loop (checked after it).
    let k = 0;
    while k < MAX_TOK && t < MAX_TOK && tok_kind[t] != TK_EOF fuel MAX_TOK {
        k = k + 1;
        if depth == 0 && sf_isp(t, P_AT) {
            if pl == 0 {
                pl = tok_line[t];
            }
            // Each pass consumes two tokens or more.
            let a = 0;
            while a < MAX_TOK && sf_isp(t, P_AT) fuel MAX_TOK {
                a = a + 1;
                // sf_isp fails there first.
                if t >= MAX_TOK {
                    fail_at(1, 0);
                }
                let w = 0;
                if un_tk(t + 1) == TK_IDENT {
                    w = sf_word_of(un_tv(t + 1));
                }
                t = t + 2;
                if sf_isp(t, P_LP) {
                    if t >= MAX_TOK {
                        fail_at(1, 0);
                    }
                    if w == 10 && un_tk(t + 1) == TK_STR {
                        prs = t + 2;
                    }
                    // @refines(REF[, ABS]), @unrefined("reason"): the
                    // build (safety.tl) checks their shape
                    if w == 41 && un_tk(t + 1) == TK_IDENT {
                        prf = t + 2;
                        if t + 3 < MAX_TOK && sf_isp(t + 2, P_COMMA) && un_tk(t + 3) == TK_IDENT {
                            pra = t + 4;
                        }
                    }
                    if w == 42 && un_tk(t + 1) == TK_STR {
                        pru = t + 2;
                    }
                    t = sf_match(t) + 1;
                }
                if w == 4 || w == 6 {
                    ptot = 1;
                }
                if w == 46 {
                    ptot = 1;
                    ph = 1;
                }
                if w == 10 {
                    ptr = 1;
                }
                if w == 11 {
                    mode = mode | SF_M_LEGACY;
                }
                if w == 32 {
                    pdet = 1;
                }
                if w == 33 {
                    pdet = 2;
                }
            }
            if a >= MAX_TOK {
                fail_at(1, 0);
            }
            if sf_isp(t, P_SEMI) {
                if t >= MAX_TOK {
                    fail_at(1, 0);
                }
                if ptr {
                    mode = mode | SF_M_TRUSTED;
                    mrs = prs;
                }
                if pdet != 0 {
                    dmode = dmode | pdet;
                }
                pdet = 0;
                pl = 0;
                ptot = 0;
                ph = 0;
                ptr = 0;
                prs = 0;
                t = t + 1;
            }
        } else if depth == 0 && dt_item_at(t) != 0 {
            // a world item (tl0c/det.tl): its names are this file's seams
            // (the world's, not counted as deterministic)
            let len = dt_item_at(t);
            if len > MAX_TOK || t >= MAX_TOK - len {
                fail_at(1, 0);
            }
            let e = t + len;
            let j = t + 3;
            let it = 0;
            while it < MAX_TOK && j < e fuel MAX_TOK {
                it = it + 1;
                let y = dt_id(j);
                if y < SYM_CAP && (dt_isp(j + 1, P_COMMA) || dt_isp(j + 1, P_SEMI)) {
                    dt_seam[y] = 1;
                }
                j = j + 1;
            }
            pl = 0;
            pdet = 0;
            t = e;
        } else if depth == 0 && tok_kind[t] == TK_IDENT && tok_val[t] == S_FN && un_tk(t + 1) == TK_IDENT {
            if mt_n == SF_FN {
                t0_lim(7);
            }
            if pl == 0 {
                pl = tok_line[t];
            }
            mt_l0[mt_n] = pl;
            mt_sym[mt_n] = un_tv(t + 1);
            // ptot is 0 or 1.
            mt_tot[mt_n] = ptot != 0;
            mt_h[mt_n] = ph != 0;
            ph = 0;
            mt_det[mt_n] = pdet & 3;
            pdet = 0;
            mt_rf[mt_n] = prf;
            mt_ra[mt_n] = pra;
            mt_ru[mt_n] = pru;
            prf = 0;
            pra = 0;
            pru = 0;
            mt_tr[mt_n] = 0;
            if ptr {
                // prs is a token index.
                if prs >= MAX_TOK {
                    fail_at(1, 0);
                }
                mt_tr[mt_n] = prs + 1;
            }
            let b = t;
            while b < MAX_TOK && tok_kind[b] != TK_EOF && sf_isp(b, P_LB) == 0 fuel MAX_TOK {
                b = b + 1;
            }
            let e = sf_match(b);
            if mt_n >= SF_FN {
                t0_lim(7);
            }
            // sf_match returns a token index.
            if e >= MAX_TOK {
                fail_at(1, 0);
            }
            mt_l1[mt_n] = tok_line[e];
            mt_n = mt_n + 1;
            pl = 0;
            ptot = 0;
            ptr = 0;
            prs = 0;
            t = e + 1;
        } else {
            if sf_isp(t, P_LB) {
                // depth counts tokens.
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if sf_isp(t, P_RB) && depth > 0 {
                depth = depth - 1;
            } else if depth == 0 && tok_kind[t] == TK_IDENT && tok_val[t] < S_FN {
                // Another item (const, struct, var): attributes before it
                // were not a function's.
                pl = 0;
                pdet = 0;
                prf = 0;
                pra = 0;
                pru = 0;
            }
            t = t + 1;
        }
    }
    if k >= MAX_TOK || t >= MAX_TOK {
        fail_at(1, 0);
    }
    let nc = 0;
    let nt = 0;
    let nl = 0;
    let nd = 0;
    let ne = 0;
    let nef = 0;
    let ns = 0;
    let i = 0;
    while i < mt_n fuel SF_FN {
        let l0 = mt_l0[i];
        let l1 = mt_l1[i];
        // A function ends on or after its first line, and lines number
        // at most MAX_SRC. Functions share at most a line with each other,
        // so each sum stays at most MAX_SRC + SF_FN < 2^32.
        if l0 > l1 || l1 > MAX_SRC || nc >= 4294967296 || nt >= 4294967296 || nl >= 4294967296 || nd >= 4294967296 || ne >= 4294967296 || nef >= 4294967296 || ns >= 4294967296 {
            fail_at(1, 0);
        }
        let n = l1 - l0 + 1;
        let y = mt_sym[i];
        if y >= SYM_CAP {
            fail_at(1, 0);
        }
        if mt_det[i] == 2 {
            ne = ne + n;
            nef = nef + 1;
        } else if (dmode == 1 || mt_det[i] == 1) && (dmode & 2) == 0 {
            if dt_seam[y] != 0 {
                ns = ns + n;
            } else {
                nd = nd + n;
            }
        }
        if mt_tot[i] || (mode == 0 && mt_tr[i] == 0) {
            nc = nc + n;
        } else if mt_tr[i] != 0 || (mode & SF_M_LEGACY) == 0 {
            nt = nt + n;
        } else {
            nl = nl + n;
        }
        i = i + 1;
    }
    put('C');
    put(' ');
    put_num(nc);
    put(' ');
    put('T');
    put(' ');
    put_num(nt);
    put(' ');
    put('L');
    put(' ');
    put_num(nl);
    put(10);
    // D <deterministic lines> <1 if the file carries the escape>
    // <escaped functions> <their lines> <seam function lines> <the file's
    // mode: 0 none, 1 @deterministic;, 2 @nondeterministic(..);, 3 both>
    // (tl0c/det.tl; scripts/meter.sh)
    put('D');
    put(' ');
    put_num(nd);
    put(' ');
    put_num((dmode >> 1) & 1);
    put(' ');
    put_num(nef);
    put(' ');
    put_num(ne);
    put(' ');
    put_num(ns);
    put(' ');
    put_num(dmode);
    put(10);
    i = 0;
    while i < mt_n fuel SF_FN {
        let r = mt_tr[i];
        if r != 0 && mt_tot[i] == 0 {
            put('t');
            put(' ');
            mt_sym_put(mt_sym[i]);
            put(' ');
            mt_str(r - 1);
            put(10);
        }
        i = i + 1;
    }
    i = 0;
    while i < mt_n fuel SF_FN {
        let f = mt_rf[i];
        let u = mt_ru[i];
        if f != 0 {
            put('r');
            put(' ');
            mt_sym_put(mt_sym[i]);
            put(' ');
            mt_tok_sym(f - 1);
            put(' ');
            let a = mt_ra[i];
            if a == 0 {
                put('-');
            } else {
                mt_tok_sym(a - 1);
            }
            put(10);
        }
        if u != 0 {
            put('u');
            put(' ');
            mt_sym_put(mt_sym[i]);
            put(' ');
            mt_str(u);
            put(10);
        }
        i = i + 1;
    }
    // h <first line> <last line> <1 if @halts>: each checked function,
    // for scripts/meter.sh's halt count (calls of exit and of "-> !"
    // functions in its lines).
    i = 0;
    while i < mt_n fuel SF_FN {
        if mt_tot[i] || (mode == 0 && mt_tr[i] == 0) {
            put('h');
            put(' ');
            put_num(mt_l0[i]);
            put(' ');
            put_num(mt_l1[i]);
            put(' ');
            put_num(mt_h[i]);
            put(10);
        }
        i = i + 1;
    }
    if (mode & SF_M_TRUSTED) != 0 && (mode & SF_M_LEGACY) == 0 {
        put('m');
        put(' ');
        mt_str(mrs);
        put(10);
    }
    // U and V: the domain-name rule (tl0c/units.tl un_meter0)
    un_meter0();
    // S rows: the implicit-state facts (ist_meter0, below)
    ist_meter0();
    flush();
    return 0;
}

// ---- tlc meter0: implicit state (scripts/meter.d/state.sh) ----
//
// The facts of the implicit_state meter (docs/ARCHITECTURE.md, "Implicit
// state"), lexing only, one file at a time: scripts/meter.d/state.sh joins
// them across files by name and applies the rule. After the U row:
//
//     SV <line> <name> <u64|u8> <0|1 array> <init>   a top-level var of u64 or u8 elements
//     SK <line> <name> <value>          a top-level const, or an enum's variant (E.V)
//     SM <line> <name>                  a machine declaration
//     SS <line> <name> <how> <value>    a store "name = RHS;" or "name[..] = RHS;"
//     SW <line> <off> <how> <value>     a store64, store32, store64_nt or store8 whose address has "+ off"
//     SB <line> <name> <how> <value>    name or name[..] tested in an if, while or match condition
//     SL <line> <off> <how> <value>     a load64, load32 or load8 there whose address has "+ off"
//     SA <line> <name>                  bufaddr(name): the place's address taken
//     SX <line> <name>                  name or name[..] an operand of + - * / % << >>, or compared with no constant
//     SP <line> <name>                  name a whole argument of a call (an array's address)
//     SN <line> <name>                  a let or a parameter of that name: the file's local
//     SQ <line> <name>                  a "parks name;" line of a session item (its park table)
//
// (SX, SP and SN once a name and file, at the first).
//
// A value is a number, a name, E.V, ? (another expression) or - (none). A
// store's how: c (its RHS is one constant operand: a number, a name or
// E.V), | or & (the place itself | or & one: a flag set or cleared; for a
// shared word, its own loadN(..) | or & one), o (anything else). A test's
// how: c (compared, == != < > <= >=, with a constant operand), b (a bare
// condition: alone, under !, or an operand of && or ||), a (place &
// constant there), m (a match scrutinee). Whether a name is a const, a
// variable or a place the rule counts is state.sh's join.
var ist_w: [u8; 32] = "matchenummachinesessionparks";
// per symbol: the SN (1), SX (2) and SP (4) rows printed (one each a file)
var ist_once: [u8; SYM_CAP];
// the constant operand ist_how found: its first token and its length
var ist_vt: u64;
var ist_vn: u64;

// Whether symbol s is ist_w[o..o + n].
@total fn ist_is(s: u64, o: u64, n: u64) -> u64 {
    if s >= SYM_CAP || sym_len[s] != n {
        return 0;
    }
    let k = 0;
    while k < n && k < 8 fuel 8 {
        let q = o + k;
        if q >= 32 {
            return 0;
        }
        if un_nb(s, k) != ist_w[q] {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Token t's line (0 past the tokens).
@total fn ist_line(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return tok_line[t];
}

// Whether token t is the contextual word whose symbol + 1 is w.
@total fn ist_word(t: u64, w: u64) -> u64 {
    return w != 0 && un_tk(t) == TK_IDENT && un_tv(t) == w - 1;
}

// A name token: an identifier that is not a builtin word.
@total fn ist_name(t: u64) -> u64 {
    return un_tk(t) == TK_IDENT && un_tv(t) > S_NW_LAST;
}

// The length in tokens of the constant operand at t (a number, a name,
// E.V; not a call or an index): 1, 3, or 0 when there is none.
@total fn ist_cop(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    if un_tk(t) == TK_NUM {
        return 1;
    }
    if ist_name(t) == 0 || un_tp(t + 1, P_LP) || un_tp(t + 1, P_LS) {
        return 0;
    }
    if un_tp(t + 1, P_DOT) {
        if ist_name(t + 2) && un_tp(t + 3, P_LP) == 0 && un_tp(t + 3, P_LS) == 0 && un_tp(t + 3, P_DOT) == 0 {
            return 3;
        }
        return 0;
    }
    return 1;
}

// Prints the constant operand of n tokens at t (? when n is 0).
@total fn ist_put_cop(t: u64, n: u64) -> u64 {
    if n == 0 || t >= MAX_TOK {
        put('?');
        return 0;
    }
    if un_tk(t) == TK_NUM {
        put_num(un_tv(t));
        return 0;
    }
    mt_sym_put(un_tv(t));
    if n == 3 {
        put('.');
        mt_sym_put(un_tv(t + 2));
    }
    return 0;
}

// Whether token t can come right before a tested operand: if, while,
// match (w), (, &&, || or !.
@total fn ist_pre(t: u64, w: u64) -> u64 {
    if un_tk(t) == TK_IDENT {
        let v = un_tv(t);
        return v == S_IF || v == S_WHILE || ist_word(t, w);
    }
    return un_tp(t, P_LP) || un_tp(t, P_ANDAND) || un_tp(t, P_OROR) || un_tp(t, P_BANG);
}

// Whether token t can come right after one: ), &&, ||, { or fuel.
@total fn ist_post(t: u64) -> u64 {
    return un_tp(t, P_RP) || un_tp(t, P_ANDAND) || un_tp(t, P_OROR) || un_tp(t, P_LB) || (un_tk(t) == TK_IDENT && un_tv(t) == S_FUEL);
}

@total fn ist_cmp(t: u64) -> u64 {
    return un_tp(t, P_EQEQ) || un_tp(t, P_NE) || un_tp(t, P_LE) || un_tp(t, P_GE) || un_tp(t, P_LT) || un_tp(t, P_GT);
}

@total fn ist_arith(t: u64) -> u64 {
    return un_tp(t, P_PLUS) || un_tp(t, P_MINUS) || un_tp(t, P_STAR) || un_tp(t, P_SLASH) || un_tp(t, P_PCT) || un_tp(t, P_SHL) || un_tp(t, P_SHR);
}

// Whether symbol s's row of bit b is still to print (marks it printed).
@total fn ist_first(s: u64, b: u64) -> u64 {
    if s >= SYM_CAP || b > 4 {
        return 0;
    }
    if (ist_once[s] & b) != 0 {
        return 0;
    }
    ist_once[s] = ist_once[s] | b;
    return 1;
}

// The use of the name at t (inside a function, not a field or a call):
// SX when it is an operand of arithmetic, SP when it is a whole argument
// of a call.
@total fn ist_use(t: u64) -> u64 {
    if t < 2 || t >= MAX_TOK - 8 {
        return 0;
    }
    let e = ist_opend(t);
    if e >= MAX_TOK - 8 {
        return 0;
    }
    if ist_arith(t - 1) || ist_arith(e) {
        if ist_first(un_tv(t), 2) == 0 {
            return 0;
        }
        ist_head('S', 'X', ist_line(t));
        mt_sym_put(un_tv(t));
        put(10);
        return 0;
    }
    let pa = (un_tp(t - 1, P_LP) && ist_name(t - 2)) || un_tp(t - 1, P_COMMA);
    if e == t + 1 && pa && (un_tp(e, P_COMMA) || un_tp(e, P_RP)) && ist_first(un_tv(t), 4) {
        ist_head('S', 'P', ist_line(t));
        mt_sym_put(un_tv(t));
        put(10);
    }
    return 0;
}

// The token after the operand that starts with the name at t: past its
// [index] when it has one.
@total fn ist_opend(t: u64) -> u64 {
    if t >= MAX_TOK - 2 {
        return MAX_TOK;
    }
    if un_tp(t + 1, P_LS) {
        let e = sf_match(t + 1);
        if e >= MAX_TOK - 1 {
            return MAX_TOK;
        }
        return e + 1;
    }
    return t + 1;
}

// How the operand at tokens i .. e - 1 (e the token after it) is tested
// in a condition: 0 not, 1 compared with the constant after it, 2 with
// the constant before it, 3 bare, 4 & a constant, 5 a match scrutinee
// (w: match's symbol + 1). Sets ist_vt and ist_vn to the constant.
@total fn ist_how(i: u64, e: u64, w: u64) -> u64 {
    ist_vt = 0;
    ist_vn = 0;
    if i == 0 || i >= MAX_TOK || e >= MAX_TOK - 8 {
        return 0;
    }
    let p = i - 1;
    if ist_pre(p, w) {
        if ist_word(p, w) {
            if un_tp(e, P_LB) {
                return 5;
            }
            return 0;
        }
        if ist_post(e) {
            return 3;
        }
        let am = un_tp(e, P_AMP);
        if ist_cmp(e) || am {
            let n = ist_cop(e + 1);
            if n != 0 && (ist_post(e + 1 + n) || (am && ist_cmp(e + 1 + n))) {
                ist_vt = e + 1;
                ist_vn = n;
                if am {
                    return 4;
                }
                return 1;
            }
        }
        return 0;
    }
    if p >= 4 && ist_cmp(p) && ist_post(e) {
        if ist_cop(p - 1) == 1 && ist_pre(p - 2, w) {
            ist_vt = p - 1;
            ist_vn = 1;
            return 2;
        }
        if ist_cop(p - 3) == 3 && ist_pre(p - 4, w) {
            ist_vt = p - 3;
            ist_vn = 3;
            return 2;
        }
    }
    return 0;
}

// Prints " <how> <value>\n" for ist_how's h.
@total fn ist_put_how(h: u64) -> u64 {
    put(' ');
    if h == 1 || h == 2 {
        put('c');
    } else if h == 3 {
        put('b');
    } else if h == 4 {
        put('a');
    } else {
        put('m');
    }
    put(' ');
    if h == 1 || h == 2 || h == 4 {
        ist_put_cop(ist_vt, ist_vn);
    } else {
        put('-');
    }
    put(10);
    return 0;
}

// Prints "<tag> <line> " (tag two letters).
@total fn ist_head(a: u64, b: u64, line: u64) -> u64 {
    put(a);
    put(b);
    put(' ');
    put_num(line);
    put(' ');
    return 0;
}

// Prints a row for each offset name in the address tokens a .. b - 1 (a
// name next to a +), then " <how> <value>" from ist_put_how (h) or, for a
// store (h 0), the store's how s and value at vt (vn tokens).
@total fn ist_offs(tag: u64, a: u64, b: u64, line: u64, h: u64, s: u64, vt: u64, vn: u64) -> u64 {
    if b > MAX_TOK - 2 {
        return 0;
    }
    let j = a;
    while j < b fuel MAX_TOK {
        if j >= 1 && ist_name(j) && un_tp(j - 1, P_DOT) == 0 && un_tp(j + 1, P_LP) == 0 && un_tp(j + 1, P_LS) == 0 && un_tp(j + 1, P_DOT) == 0 && (un_tp(j - 1, P_PLUS) || un_tp(j + 1, P_PLUS)) {
            ist_head('S', tag, line);
            mt_sym_put(un_tv(j));
            if h != 0 {
                ist_put_how(h);
            } else {
                put(' ');
                put(s);
                put(' ');
                if s == 'o' {
                    put('-');
                } else {
                    ist_put_cop(vt, vn);
                }
                put(10);
            }
        }
        j = j + 1;
    }
    return 0;
}

// The end of the condition after the if, while or match at t: the token
// of its block's { (or of fuel) outside parentheses and brackets.
@total fn ist_cond_end(t: u64) -> u64 {
    let j = t + 1;
    let d = 0;
    if t >= MAX_TOK - 1 {
        return MAX_TOK;
    }
    while j < MAX_TOK && un_tk(j) != TK_EOF fuel MAX_TOK {
        if un_tp(j, P_LP) || un_tp(j, P_LS) {
            if d >= MAX_TOK {
                return MAX_TOK;
            }
            d = d + 1;
        } else if un_tp(j, P_RP) || un_tp(j, P_RS) {
            if d == 0 {
                return j;
            }
            d = d - 1;
        } else if d == 0 && (un_tp(j, P_LB) || un_tp(j, P_SEMI) || (un_tk(j) == TK_IDENT && un_tv(j) == S_FUEL)) {
            return j;
        }
        j = j + 1;
    }
    return j;
}

// The SB and SL rows of the condition t + 1 .. ce - 1.
@total fn ist_cond(t: u64, ce: u64, w: u64) -> u64 {
    if ce > MAX_TOK - 2 {
        return 0;
    }
    let i = t + 1;
    while i < ce fuel MAX_TOK {
        let v = un_tv(i);
        if ist_name(i) && un_tp(i - 1, P_DOT) == 0 && un_tp(i + 1, P_LP) == 0 && un_tp(i + 1, P_DOT) == 0 {
            let e = ist_opend(i);
            let h = ist_how(i, e, w);
            if h != 0 {
                ist_head('S', 'B', ist_line(i));
                mt_sym_put(v);
                ist_put_how(h);
            } else if (ist_cmp(i - 1) || ist_cmp(e)) && ist_first(v, 2) {
                // compared with something else than a constant: a quantity
                ist_head('S', 'X', ist_line(i));
                mt_sym_put(v);
                put(10);
            }
        } else if un_tk(i) == TK_IDENT && (v == S_LOAD64 || v == S_LOAD32 || v == S_LOAD8) && un_tp(i + 1, P_LP) {
            let c = sf_match(i + 1);
            if c < MAX_TOK - 1 {
                let h = ist_how(i, c + 1, w);
                if h != 0 {
                    ist_offs('L', i + 2, c, ist_line(i), h, 0, 0, 0);
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// The how of a store's RHS at r .. (its ;) into the place named v: 'c',
// '|', '&' or 'o'; sets ist_vt and ist_vn to its constant.
@total fn ist_rhs(r: u64, v: u64) -> u64 {
    ist_vt = 0;
    ist_vn = 0;
    if r >= MAX_TOK - 8 {
        return 'o';
    }
    let n = ist_cop(r);
    if n != 0 && un_tp(r + n, P_SEMI) {
        ist_vt = r;
        ist_vn = n;
        return 'c';
    }
    if ist_name(r) && un_tv(r) == v {
        let k = ist_opend(r);
        if k < MAX_TOK - 8 && (un_tp(k, P_PIPE) || un_tp(k, P_AMP)) {
            let m = ist_cop(k + 1);
            if m != 0 && un_tp(k + 1 + m, P_SEMI) {
                ist_vt = k + 1;
                ist_vn = m;
                if un_tp(k, P_PIPE) {
                    return '|';
                }
                return '&';
            }
        }
    }
    if n != 0 && (un_tp(r + n, P_PIPE) || un_tp(r + n, P_AMP)) && ist_name(r + n + 1) && un_tv(r + n + 1) == v && un_tp(ist_opend(r + n + 1), P_SEMI) {
        ist_vt = r;
        ist_vn = n;
        if un_tp(r + n, P_PIPE) {
            return '|';
        }
        return '&';
    }
    return 'o';
}

// The store builtin at t: an SW row per offset name in its address.
@total fn ist_store(t: u64) -> u64 {
    if t >= MAX_TOK - 2 || un_tp(t + 1, P_LP) == 0 {
        return 0;
    }
    let c = sf_match(t + 1);
    if c >= MAX_TOK - 8 {
        return 0;
    }
    // the comma between the address and the value
    let j = t + 2;
    let d = 0;
    while j < c && (d != 0 || un_tp(j, P_COMMA) == 0) fuel MAX_TOK {
        if un_tp(j, P_LP) || un_tp(j, P_LS) {
            if d >= MAX_TOK {
                return 0;
            }
            d = d + 1;
        } else if (un_tp(j, P_RP) || un_tp(j, P_RS)) && d > 0 {
            d = d - 1;
        }
        j = j + 1;
    }
    if j >= c {
        return 0;
    }
    let s = 'o';
    let n = ist_cop(j + 1);
    let vt = j + 1;
    if n != 0 && j + 1 + n == c {
        s = 'c';
    } else {
        n = 0;
        let l = un_tv(j + 1);
        if un_tk(j + 1) == TK_IDENT && (l == S_LOAD64 || l == S_LOAD32 || l == S_LOAD8) && un_tp(j + 2, P_LP) {
            let lc = sf_match(j + 2);
            if lc < MAX_TOK - 8 && (un_tp(lc + 1, P_PIPE) || un_tp(lc + 1, P_AMP)) {
                let m = ist_cop(lc + 2);
                if m != 0 && lc + 2 + m == c {
                    vt = lc + 2;
                    n = m;
                    s = '&';
                    if un_tp(lc + 1, P_PIPE) {
                        s = '|';
                    }
                }
            }
        }
    }
    ist_offs('W', t + 2, j, ist_line(t), 0, s, vt, n);
    return 0;
}

// An enum's or machine's declaration at t (the word, then its name): SK
// rows for an enum's variants (values as tl0c/enum.tl gives them: 0, 1,
// ... or = N, ? after one it cannot read), SM for a machine. Returns the
// token after its closing brace (t + 1 when it is not one).
@total fn ist_decl(t: u64, mach: u64) -> u64 {
    if t >= MAX_TOK - 80 || ist_name(t + 1) == 0 {
        return t + 1;
    }
    let b = t + 2;
    let k = 0;
    while k < 62 && un_tp(b, P_LB) == 0 && un_tp(b, P_SEMI) == 0 && un_tk(b) != TK_EOF fuel 64 {
        k = k + 1;
        b = b + 1;
    }
    if un_tp(b, P_LB) == 0 {
        return t + 1;
    }
    let e = sf_match(b);
    if e >= MAX_TOK - 8 {
        return t + 1;
    }
    let y = un_tv(t + 1);
    if mach {
        ist_head('S', 'M', ist_line(t));
        mt_sym_put(y);
        put(10);
        return e + 1;
    }
    let j = b + 1;
    let val = 0;
    let known = 1;
    // Each pass consumes a token or more.
    let it = 0;
    while it < MAX_TOK && j < e fuel MAX_TOK {
        it = it + 1;
        if ist_name(j) {
            if un_tp(j + 1, P_EQ) {
                known = 0;
                if un_tk(j + 2) == TK_NUM && (un_tp(j + 3, P_COMMA) || j + 3 == e) {
                    val = un_tv(j + 2);
                    known = 1;
                }
            }
            ist_head('S', 'K', ist_line(j));
            mt_sym_put(y);
            put('.');
            mt_sym_put(un_tv(j));
            put(' ');
            if known {
                put_num(val);
            } else {
                put('?');
            }
            put(10);
            val = wadd(val, 1);
        }
        // to the next variant
        let d = 0;
        while j < e && (d != 0 || un_tp(j, P_COMMA) == 0) fuel MAX_TOK {
            if un_tp(j, P_LP) || un_tp(j, P_LS) || un_tp(j, P_LB) {
                if d >= MAX_TOK {
                    return e + 1;
                }
                d = d + 1;
            } else if (un_tp(j, P_RP) || un_tp(j, P_RS) || un_tp(j, P_RB)) && d > 0 {
                d = d - 1;
            }
            j = j + 1;
        }
        j = j + 1;
    }
    return e + 1;
}

// A top-level var at t ("var NAME: T" or "var NAME: [T; K]"): its SV row
// when T is u64 or u8. A top-level const: its SK row.
@total fn ist_item(t: u64) -> u64 {
    if t >= MAX_TOK - 80 || ist_name(t + 1) == 0 {
        return 0;
    }
    let v = un_tv(t);
    if v == S_CONST {
        let j = t + 2;
        let k = 0;
        while k < 62 && un_tp(j, P_EQ) == 0 && un_tp(j, P_SEMI) == 0 && un_tk(j) != TK_EOF fuel 64 {
            k = k + 1;
            j = j + 1;
        }
        if un_tp(j, P_EQ) == 0 {
            return 0;
        }
        ist_head('S', 'K', ist_line(t));
        mt_sym_put(un_tv(t + 1));
        put(' ');
        let n = ist_cop(j + 1);
        if n != 0 && un_tp(j + 1 + n, P_SEMI) {
            ist_put_cop(j + 1, n);
        } else {
            put('?');
        }
        put(10);
        return 0;
    }
    if un_tp(t + 2, P_COLON) == 0 {
        return 0;
    }
    let ty = t + 3;
    let arr = 0;
    if un_tp(ty, P_LS) {
        ty = t + 4;
        arr = 1;
    }
    let tv = un_tv(ty);
    if un_tk(ty) != TK_IDENT || (tv != S_U64 && tv != S_U8) {
        return 0;
    }
    let e = t + 4;
    if arr {
        let c = sf_match(t + 3);
        if c >= MAX_TOK - 8 {
            return 0;
        }
        e = c + 1;
    }
    ist_head('S', 'V', ist_line(t));
    mt_sym_put(un_tv(t + 1));
    put(' ');
    mt_sym_put(tv);
    put(' ');
    put_num(arr);
    put(' ');
    if un_tp(e, P_EQ) {
        let n = ist_cop(e + 1);
        if n != 0 && un_tp(e + 1 + n, P_SEMI) {
            ist_put_cop(e + 1, n);
        } else {
            put('?');
        }
    } else {
        put('-');
    }
    put(10);
    return 0;
}

// SN rows for a function's parameters, from the token after its (.
@total fn ist_params(t: u64) -> u64 {
    let q = t;
    let k = 0;
    while k < 64 && q < MAX_TOK - 8 && ist_name(q) && un_tp(q + 1, P_COLON) fuel 64 {
        k = k + 1;
        if ist_first(un_tv(q), 1) {
            ist_head('S', 'N', ist_line(q));
            mt_sym_put(un_tv(q));
            put(10);
        }
        // to the next parameter: past its type
        let j = q + 2;
        let m = 0;
        let d = 0;
        while m < 64 && j < MAX_TOK - 8 && (d != 0 || (un_tp(j, P_COMMA) == 0 && un_tp(j, P_RP) == 0)) && un_tk(j) != TK_EOF fuel 64 {
            m = m + 1;
            if un_tp(j, P_LS) || un_tp(j, P_LP) {
                if d >= 64 {
                    return 0;
                }
                d = d + 1;
            } else if (un_tp(j, P_RS) || un_tp(j, P_RP)) && d > 0 {
                d = d - 1;
            }
            j = j + 1;
        }
        if un_tp(j, P_COMMA) == 0 || j >= MAX_TOK - 8 {
            return 0;
        }
        q = j + 1;
    }
    return 0;
}

// A session item at t ("session NAME { ... }"): an SQ row for each of its
// "parks T;" lines (w: the symbol of "parks" + 1).
@total fn ist_session(t: u64, w: u64) -> u64 {
    if t >= MAX_TOK - 8 || ist_name(t + 1) == 0 || un_tp(t + 2, P_LB) == 0 {
        return 0;
    }
    let e = sf_match(t + 2);
    if e >= MAX_TOK - 8 {
        return 0;
    }
    let j = t + 3;
    while j < e fuel MAX_TOK {
        if ist_word(j, w) && (un_tp(j - 1, P_SEMI) || un_tp(j - 1, P_LB)) && ist_name(j + 1) && un_tp(j + 2, P_SEMI) {
            ist_head('S', 'Q', ist_line(j));
            mt_sym_put(un_tv(j + 1));
            put(10);
        }
        j = j + 1;
    }
    return 0;
}

// From tl0c_meter0, on the file's tokens: the rows above.
@total fn ist_meter0() -> u64 {
    let wm = 0;
    let we = 0;
    let wn = 0;
    let ws = 0;
    let wp = 0;
    let y = S_NW_LAST + 1;
    while y < n_sym && y < SYM_CAP fuel SYM_CAP {
        if ist_is(y, 0, 5) {
            wm = y + 1;
        } else if ist_is(y, 5, 4) {
            we = y + 1;
        } else if ist_is(y, 9, 7) {
            wn = y + 1;
        } else if ist_is(y, 16, 7) {
            ws = y + 1;
        } else if ist_is(y, 23, 5) {
            wp = y + 1;
        }
        y = y + 1;
    }
    let t = 0;
    let d = 0;
    // Each pass consumes a token or more.
    let it = 0;
    while it < MAX_TOK && t < MAX_TOK - 8 && un_tk(t) != TK_EOF fuel MAX_TOK {
        it = it + 1;
        let v = un_tv(t);
        let nx = t + 1;
        if d > 0 && t >= 1 && ist_name(t) && un_tp(t - 1, P_DOT) == 0 && un_tp(t + 1, P_LP) == 0 && un_tp(t + 1, P_DOT) == 0 {
            ist_use(t);
        }
        if d > 0 && un_tk(t) == TK_IDENT && v == S_LET && ist_name(t + 1) && ist_first(un_tv(t + 1), 1) {
            ist_head('S', 'N', ist_line(t));
            mt_sym_put(un_tv(t + 1));
            put(10);
        }
        if d == 0 && un_tk(t) == TK_IDENT && v == S_FN && ist_name(t + 1) && un_tp(t + 2, P_LP) {
            ist_params(t + 3);
        }
        if un_tp(t, P_LB) {
            if d < MAX_TOK {
                d = d + 1;
            }
        } else if un_tp(t, P_RB) {
            if d > 0 {
                d = d - 1;
            }
        } else if d == 0 && un_tk(t) == TK_IDENT && (v == S_VAR || v == S_CONST) {
            ist_item(t);
        } else if d == 0 && (ist_word(t, we) || ist_word(t, wn)) {
            nx = ist_decl(t, ist_word(t, wn));
        } else if d == 0 && ist_word(t, ws) {
            ist_session(t, wp);
        } else if d > 0 && un_tk(t) == TK_IDENT && (v == S_IF || v == S_WHILE || ist_word(t, wm)) {
            ist_cond(t, ist_cond_end(t), wm);
        } else if d > 0 && un_tk(t) == TK_IDENT && (v == S_STORE64 || v == S_STORE32 || v == S_STORE8 || v == S_STORE64_NT) {
            ist_store(t);
        } else if un_tk(t) == TK_IDENT && v == S_BUFADDR && un_tp(t + 1, P_LP) && ist_name(t + 2) {
            ist_head('S', 'A', ist_line(t));
            mt_sym_put(un_tv(t + 2));
            put(10);
        } else if d > 0 && t >= 1 && ist_name(t) && (un_tp(t - 1, P_SEMI) || un_tp(t - 1, P_LB) || un_tp(t - 1, P_RB)) {
            let j = ist_opend(t);
            if j < MAX_TOK - 8 && un_tp(j, P_EQ) && un_tp(j + 1, P_GT) == 0 {
                let s = ist_rhs(j + 1, v);
                ist_head('S', 'S', ist_line(t));
                mt_sym_put(v);
                put(' ');
                put(s);
                put(' ');
                if s == 'o' {
                    put('-');
                } else {
                    ist_put_cop(ist_vt, ist_vn);
                }
                put(10);
            }
        }
        if nx <= t {
            nx = t + 1;
        }
        t = nx;
    }
    return 0;
}
@halts("the compiler: a bad program or a full table stops it with its error code");
