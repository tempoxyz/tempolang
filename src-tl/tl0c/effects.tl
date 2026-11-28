// tl0c effect capabilities (docs/ARCHITECTURE.md, "tl0 safety: past bug
// classes as compile errors"): a function that does something only some
// callers may do names it, and every direct caller must hold it.
//
//     @effect(name)      calling this function is the effect name: every
//                     function that calls it must carry @effect(name) too
//                     (the effect passes up) or @grant(name) (90)
//     @grant(name)    this function is where name is allowed: it checked
//                     what the effect needs (a finalized block, a dealing
//                     that matches the one acked), and its callers need
//                     nothing
//
// A function carries at most one @effect and one @grant (a second, or a name
// that is not one identifier, is 60). The check is over the direct call
// graph (call2 through a function pointer is a raw site, as for @total), so
// every path to an effect passes through a grant: the grants are the audit
// list (tlc check0 reports caps, grants and the call sites checked).
//
// Bugs it would have stopped: a block's transactions left the mempool when
// the block was verified, not finalized (a nullified block lost them), and
// a dealer's dealing that differs from the one we acked got that ack again.

var ef_cap: [u64; SYM_CAP];     // @effect name symbol + 1 per function
var ef_grant: [u64; SYM_CAP];   // @grant name symbol + 1 per function
var ef_pc: u64;                 // pending, while pass 1 reads them
var ef_pg: u64;
var ef_ncap: u64;               // functions with @effect
var ef_ngrant: u64;             // functions with @grant
var ef_nsite: u64;              // call sites of @effect functions checked

// sf_attrs read @effect (g 0) or @grant (g 1); tp is at its "(".
@total fn ef_attr(g: u64) -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_IDENT {
        t0_fail(60);
    }
    let v0 = tok_val[t];
    if v0 >= T0_U64_MAX {
        fail_at(1, 0);
    }
    let v = v0 + 1;
    tp = t + 1;
    want_p(P_RP);
    if g == 0 {
        ef_pc = v;
    } else {
        ef_pg = v;
    }
    return 0;
}

// decl_fn: function name's @effect and @grant.
@total fn ef_attr_fn(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    ef_cap[name] = ef_pc;
    ef_grant[name] = ef_pg;
    if ef_pc != 0 {
        let c = ef_ncap;
        if c >= T0_U64_MAX {
            fail_at(1, 0);
        }
        ef_ncap = c + 1;
    }
    if ef_pg != 0 {
        let g = ef_ngrant;
        if g >= T0_U64_MAX {
            fail_at(1, 0);
        }
        ef_ngrant = g + 1;
    }
    ef_pc = 0;
    ef_pg = 0;
    return 0;
}

// After sf_graph: every call to a @effect(c) function is in a function with
// @effect(c) or @grant(c), else 90 at the call's line.
@total fn ef_check() -> u64 {
    if ef_ncap == 0 {
        return 0;
    }
    let i = 0;
    while i < n_fl fuel SF_FN {
        let me = fl_sym[i];
        let t = sf_bs[i];
        let e = sf_be[i];
        while t < e fuel MAX_TOK {
            if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) {
                let s = tok_val[t];
                if s >= SYM_CAP {
                    fail_at(1, 0);
                }
                if sf_user(s) && ef_cap[s] != 0 {
                    let ns = ef_nsite;
                    if ns >= T0_U64_MAX {
                        fail_at(1, 0);
                    }
                    ef_nsite = ns + 1;
                    if me >= SYM_CAP {
                        fail_at(1, 0);
                    }
                    if ef_cap[me] != ef_cap[s] && ef_grant[me] != ef_cap[s] {
                        sf_viol(90, tok_line[t]);
                    }
                }
            }
            t = t + 1;
        }
        i = i + 1;
    }
    return 0;
}

var ef_txt: [u8; 40] = "effects caps \0 grants \0 sites \0";

@total fn ef_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 40 fuel 40 {
        if ef_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 40 && ef_txt[i] != 0 fuel 40 {
        put(ef_txt[i]);
        i = i + 1;
    }
    return 0;
}

// tlc check0's line for programs that use @effect or @grant.
@total fn ef_report() -> u64 {
    if ef_ncap == 0 && ef_ngrant == 0 {
        return 0;
    }
    ef_putw(0);
    put_num(ef_ncap);
    ef_putw(1);
    put_num(ef_ngrant);
    ef_putw(2);
    put_num(ef_nsite);
    put('\n');
    return 0;
}

// ---- @budget: a hot-path function's time budget (no codegen effect) ----
//
//     @budget(us_per_tx = X, stage = NAME)   X microseconds per transaction
//     @budget(ns_per_tx = X, stage = NAME)   X nanoseconds (for sub-us budgets)
//
// X is a positive integer literal (no decimals: write ns_per_tx = 300 for
// 0.3 us) and NAME one identifier, the bench stage it is measured in; the
// two keys come in either order, each exactly once, else 60 (as for any
// malformed attribute). The build does not change (the ELF is byte for
// byte the one without it): the budget is metadata for the bench gates,
// which read it from tlc build0 syms (a function's line gets
// " budget stage=NAME ns_per_tx=N") and tlc check0 ("budgets fns N").

var bg_ns: [u64; SYM_CAP];      // the budget in ns per tx per function (0: none)
var bg_stage: [u64; SYM_CAP];   // its stage name symbol + 1
var bg_pn: u64;                 // pending, while pass 1 reads them
var bg_ps: u64;
var bg_n: u64;                  // functions with @budget
var bg_keys: [u8; 32] = "us_per_tx ns_per_tx stage \0";

// The key symbol s spells: 1 us_per_tx, 2 ns_per_tx, 3 stage, or 0.
@total fn bg_key(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let n = sym_len[s];
    let st = sym_start[s];
    let w = 1;
    let ws = 0;
    let i = 0;
    while i < 32 && bg_keys[i] != 0 fuel 32 {
        if bg_keys[i] == ' ' {
            if i >= ws && i - ws == n {
                let k = 0;
                let same = 1;
                while k < n && k < 32 fuel 32 {
                    let p = st + k;
                    let q = ws + k;
                    if p >= POOL_CAP || q >= 32 {
                        fail_at(1, 0);
                    }
                    if sym_pool[p] != bg_keys[q] {
                        same = 0;
                    }
                    k = k + 1;
                }
                if same {
                    return w;
                }
            }
            if w >= 8 {
                return 0;
            }
            w = w + 1;
            ws = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// sf_attrs read @budget; tp is at its "(".
@total fn bg_attr() -> u64 {
    if eat_p(P_LP) == 0 {
        t0_fail(60);
    }
    let seen = 0;
    let k = 0;
    while k < 2 fuel 2 {
        let t = tp;
        if t >= MAX_TOK - 3 {
            fail_at(1, 0);
        }
        if tok_kind[t] != TK_IDENT {
            t0_fail(60);
        }
        let key = bg_key(tok_val[t]);
        // us_per_tx and ns_per_tx are one key (the budget) given in two units.
        let bit = 1;
        if key == 3 {
            bit = 2;
        }
        if key == 0 || (seen & bit) != 0 {
            t0_fail(60);
        }
        seen = seen | bit;
        tp = t + 1;
        if eat_p(P_EQ) == 0 {
            t0_fail(60);
        }
        let v = tp;
        if v >= MAX_TOK {
            fail_at(1, 0);
        }
        if key == 3 {
            if tok_kind[v] != TK_IDENT {
                t0_fail(60);
            }
            let s = tok_val[v];
            if s >= SYM_CAP {
                fail_at(1, 0);
            }
            bg_ps = s + 1;
        } else {
            if tok_kind[v] != TK_NUM {
                t0_fail(60);
            }
            let x = tok_val[v];
            // a positive budget, at most 10^12 us (no overflow in ns)
            if x == 0 || x > 1000000000000 {
                t0_fail(60);
            }
            if key == 1 {
                x = x * 1000;
            }
            bg_pn = x;
        }
        tp = v + 1;
        if k == 0 && eat_p(P_COMMA) == 0 {
            t0_fail(60);
        }
        k = k + 1;
    }
    if eat_p(P_RP) == 0 {
        t0_fail(60);
    }
    return 0;
}

// decl_fn: function name's @budget.
@total fn bg_attr_fn(name: u64) -> u64 {
    if name >= SYM_CAP {
        fail_at(1, 0);
    }
    bg_ns[name] = bg_pn;
    bg_stage[name] = bg_ps;
    if bg_pn != 0 {
        let n = bg_n;
        if n >= T0_U64_MAX {
            fail_at(1, 0);
        }
        bg_n = n + 1;
    }
    bg_pn = 0;
    bg_ps = 0;
    return 0;
}

// The spelling of symbol s.
@total fn bg_put_sym(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let n = sym_len[s];
    let b = sym_start[s];
    if n > MAX_SRC || b > POOL_CAP {
        fail_at(1, 0);
    }
    let k = 0;
    while k < n fuel MAX_SRC {
        let q = b + k;
        if q >= POOL_CAP {
            fail_at(1, 0);
        }
        put(sym_pool[q]);
        k = k + 1;
    }
    return 0;
}

var bg_txt: [u8; 48] = " budget stage=\0 ns_per_tx=\0budgets fns \0";

@total fn bg_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 48 fuel 48 {
        if bg_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 48 && bg_txt[i] != 0 fuel 48 {
        put(bg_txt[i]);
        i = i + 1;
    }
    return 0;
}

// tlc build0 syms: the rest of function s's line when it has a budget.
@total fn bg_syms(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let st = bg_stage[s];
    if bg_ns[s] == 0 || st == 0 {
        return 0;
    }
    bg_putw(0);
    bg_put_sym(st - 1);
    bg_putw(1);
    put_num(bg_ns[s]);
    return 0;
}

// tlc check0's line for programs that use @budget.
@total fn bg_report() -> u64 {
    if bg_n == 0 {
        return 0;
    }
    bg_putw(2);
    put_num(bg_n);
    put('\n');
    return 0;
}

