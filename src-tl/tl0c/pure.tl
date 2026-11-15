// tl0c pure results (docs/ARCHITECTURE.md, "tl0 safety: past bug classes
// as compile errors"), on by default for every function: the result of a
// call to a function without effects is its only output, so a call that
// throws it away does nothing and is a bug (the trace replay called
// imp_zero, a test, where it meant hd_zero, a store). Dropping it in an
// expression statement (f(x); or f(x) == 0;) is 95. (A local bound to it
// and never read is not checked: generated and hand-written code keep
// such dead locals, which do nothing wrong; @must checks that form.)
//
// A function whose body is only "return K;" for a literal or const K is
// a hook's stub (another build links the hook with an effect), so it
// counts as having one. Otherwise a function has an effect when its body
// assigns anything but its own locals and parameters (a var, an element
// or a field: any "=" whose statement does not start with let or a local
// of the function; a local named like a global counts as the global),
// calls an
// intrinsic that writes or does I/O (exit, read, write, arena_alloc,
// arena_reserve, mmap, mprotect, store64, store8, argv, call2, syscall6,
// adc and sbb, which set the carry), or calls a function with an effect.
// Other intrinsics (load64, load8, wadd, mulhi, carry, ...) are pure, and
// dropping their result is 90 too. A function's traps are not effects.
// Recursion is solved as a fixed point from "pure": a cycle is pure when
// nothing on it has an effect.

var pu_imp: [u8; SF_FN];
var pu_lm: [u64; SYM_CAP];
var pu_np: u64;

@total fn pu_intrinsic_pure(n: u64) -> u64 {
    return n == S_WADD || n == S_WSUB || n == S_WMUL || n == S_SAR || n == S_SLT || n == S_NEG || n == S_LOAD64 || n == S_LOAD8 || n == S_ARGC || n == S_BUFADDR || n == S_MULHI || n == S_CARRY || n == S_ROTL || n == S_ROTR || n == S_NOT;
}

// Whether a call to the name n has no effect.
@total fn pu_pure(n: u64) -> u64 {
    if n >= SYM_CAP {
        fail_at(1, 0);
    }
    if sf_user(n) {
        let f = sf_fi[n];
        if f == 0 || f > SF_FN {
            fail_at(1, 0);
        }
        return pu_imp[f - 1] == 0;
    }
    return fn_def[n] == 0 && pu_intrinsic_pure(n);
}

// Function i's own effects (calls to program functions aside).
fn pu_scan(i: u64) -> u64 {
    let m = i + 1;
    let t = fl_tok[i];
    let bs = sf_bs[i];
    while t < bs fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_COLON) {
            pu_lm[tok_val[t]] = m;
        }
        t = t + 1;
    }
    let e = sf_be[i];
    // { return K; }: a stub of a hook that another build links with an
    // effect (consensus/hooks_stub.tl), counted as having one.
    if e == bs + 4 && sf_iskw(bs + 1, S_RETURN) && (tok_kind[bs + 2] == TK_NUM || (tok_kind[bs + 2] == TK_IDENT && cn_def[tok_val[bs + 2]])) {
        return 1;
    }
    t = bs + 1;
    while t < e fuel MAX_TOK {
        if sf_iskw(t, S_LET) && tok_kind[t + 1] == TK_IDENT {
            pu_lm[tok_val[t + 1]] = m;
        } else if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) {
            let n = tok_val[t];
            if sf_user(n) == 0 && pu_intrinsic_pure(n) == 0 {
                return 1;
            }
        } else if sf_isp(t, P_EQ) {
            // The statement's first token.
            let s = t - 1;
            while s > bs && !(sf_isp(s - 1, P_SEMI) || sf_isp(s - 1, P_LB) || sf_isp(s - 1, P_RB)) fuel MAX_TOK {
                s = s - 1;
            }
            // A name that is also a global counts as the global: a let in
            // an inner block shadows it only to that block's end.
            if !sf_iskw(s, S_LET) && !(s + 1 == t && tok_kind[s] == TK_IDENT && pu_lm[tok_val[s]] == m && gv_def[tok_val[s]] == 0) {
                return 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

// After sf_graph: pu_imp per function, to the least fixed point.
fn pu_compute() -> u64 {
    let i = 0;
    while i < n_fl fuel SF_FN {
        pu_imp[i] = pu_scan(i);
        i = i + 1;
    }
    let changed = 1;
    while changed fuel SF_FN {
        changed = 0;
        i = 0;
        while i < n_fl fuel SF_FN {
            if pu_imp[i] == 0 {
                let e = sf_ef[i];
                while e < sf_ef[i] + sf_en[i] fuel SF_MAXE {
                    if pu_imp[sf_edge[e]] != 0 {
                        pu_imp[i] = 1;
                        changed = 1;
                        break;
                    }
                    e = e + 1;
                }
            }
            i = i + 1;
        }
    }
    pu_np = 0;
    i = 0;
    while i < n_fl fuel SF_FN {
        if pu_imp[i] == 0 {
            pu_np = pu_np + 1;
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
