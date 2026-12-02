// tl0c/insize.tl: input-facing entries and the size class of each
// allocation site (docs/ARCHITECTURE.md, "Memory bounds", "Input growth"),
// for scripts/meter.d/input_growth.sh: " input" on check0's fn lines, the
// "size fixed" or "size input" column of its runalloc and lazy lines, and
// the runalloc report that prints them (sf_alloc_report).
//
// Nothing here decides a check0 verdict: it only reads what safety.tl,
// taint.tl and cost.tl computed and prints (no t0_fail, sf_viol or other
// violation; its fail_at(1, 0) lines are index guards that stop the
// compiler, as everywhere in tl0c). So no docs/claims.list row trusts it
// and it is in no row's tcb. @input's place (beside @run or @run(report),
// else error 60) is checked in safety.tl sf_attrs.

// What @input entries reach (sf_ir; safety.tl sf_attrs sets sf_inp, @input
// per function symbol, from attribute word 57); per function, the parameters
// that size an allocation with no fixed bound in it or its callees (sf_zsp,
// bits as gens.tl gn_pbit), whether it or a callee allocates such a size of
// its own (sf_zown), and the parameters some caller passes such a value for
// (sf_zhit); sf_zarg's argument end (sf_zae).
var sf_ir: [u8; SF_FN];
var sf_zsp: [u64; SF_FN];
var sf_zown: [u8; SF_FN];
var sf_zhit: [u64; SF_FN];
var sf_zae: u64;
var sf_ztx2: [u8; 32] = " size \0fixed\0input\0 input\0";

// ---- input-facing entries and allocation sizes ----
//
// @input marks a run-phase entry (beside @run or @run(report)) where bytes
// from outside the process enter: an RPC request, a peer's message, a block
// or transaction to import. sf_ir is what such entries reach, " input" on
// the fn line. Every runalloc and lazy line ends with "size fixed" or "size
// input": what the site allocates per call is fixed when its size is a
// constant expression or a real walk proved it at most SF_ZCAP (an @range
// or @capacity var, a parameter under @pre(n <= K), a guard before it), and
// input otherwise. A size that derives from its function's parameters is
// input only where some caller passes a value with no such bound for them
// (sf_zhit; an entry's parameters are input); a call of a function that may
// allocate is input when the callee allocates such a size of its own
// (sf_zown) or the call passes such a value for a parameter that sizes the
// callee's allocations (sf_zsp). Masks are taint.tl's (tn_emask: through
// lets, assignments, arithmetic and the calls whose result a parameter
// reaches).
const SF_ZCAP = 4294967296;     // taint.tl's TN_CAP: a fixed size is proven at most 2^32

@total fn sf_zput(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 32 fuel 32 {
        if sf_ztx2[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 32 && sf_ztx2[i] != 0 fuel 32 {
        put(sf_ztx2[i]);
        i = i + 1;
    }
    return 0;
}

// The size column of a runalloc or lazy line: " size input" for class c 1,
// " size fixed" for 0.
fn sf_zcol(c: u64) -> u64 {
    sf_zput(0);
    if c {
        sf_zput(2);
    } else {
        sf_zput(1);
    }
    return 0;
}

// " input" on function i's fn line when an @input entry reaches it.
fn sf_zin(i: u64) -> u64 {
    if i < SF_FN && sf_ir[i] != 0 {
        sf_zput(3);
    }
    return 0;
}

// Mark what the @input entries reach (sf_ir), over the edges sf_reach_m
// follows (sf_stk as the queue).
fn sf_ireach() -> u64 {
    let nq = 0;
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        sf_ir[i] = 0;
        if sf_inp[sf_fs(i)] != 0 && sf_rr[i] != 0 {
            sf_ir[i] = 1;
            if nq >= SF_FN {
                fail_at(1, 0);
            }
            sf_stk[nq] = i;
            nq = nq + 1;
        }
        i = i + 1;
    }
    let h = 0;
    while h < nq && h < SF_FN fuel SF_FN {
        let x = sf_stk[h];
        h = h + 1;
        if x >= SF_FN {
            fail_at(1, 0);
        }
        let e = sf_ef[x];
        let e_end = sf_eend(x);
        while e < e_end fuel SF_MAXE {
            let y = sf_edge[e];
            if y >= SF_FN {
                fail_at(1, 0);
            }
            if sf_ir[y] == 0 && sf_eon[e] == 0 {
                sf_ir[y] = 1;
                if nq >= SF_FN {
                    fail_at(1, 0);
                }
                sf_stk[nq] = y;
                nq = nq + 1;
            }
            e = e + 1;
        }
    }
    return 0;
}

// The first token of argument k of the call whose "(" is at lp, SF_NONE
// when it has fewer; the argument's end token in sf_zae.
fn sf_zarg(lp: u64, k: u64) -> u64 {
    let rp = sf_match(lp);
    if rp >= MAX_TOK {
        fail_at(1, 0);
    }
    let j = lp + 1;
    let q = 0;
    while j < rp && q < 4096 fuel 4096 {
        let e = gn_arg_end(j, rp);
        if e >= MAX_TOK {
            fail_at(1, 0);
        }
        if q == k {
            sf_zae = e;
            return j;
        }
        j = e + 1;
        q = q + 1;
    }
    return SF_NONE;
}

// Which argument of the intrinsic call at t is its size: arena_alloc's,
// arena_reserve's and mmap's first, a syscall6's third (mmap's length, also
// for a number that is no literal), SF_NONE for another.
fn sf_zsz_arg(t: u64) -> u64 {
    let n = sf_tv(t);
    if n == S_ARENA || n == S_MMAP || n == S_ARENA_RESERVE {
        return 0;
    }
    if n == S_SYSCALL6 {
        return 2;
    }
    return SF_NONE;
}

// Whether the size [a, e) has no fixed bound: no real walk proved it at
// most SF_ZCAP (cost.tl ic_ahi: the walks' largest bound + 1) and it is no
// constant expression (numbers, consts and operators).
fn sf_zunb(i: u64, a: u64, e: u64) -> u64 {
    if a >= e || e > MAX_TOK {
        return 1;
    }
    let h = ic_ahi[a];
    if h != 0 && h <= SF_ZCAP + 1 {
        return 0;
    }
    sf_gi = i;
    let t = a;
    while t < e fuel MAX_TOK {
        let k = sf_tk(t);
        if k == TK_IDENT {
            if sf_isp(t + 1, P_LP) || sf_const_at(sf_tv(t), t) == 0 {
                return 1;
            }
        } else if k != TK_NUM && k != TK_P {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// The parameters of function i the expression [a, e) derives from.
fn sf_zpm(i: u64, a: u64, e: u64) -> u64 {
    if tn_cur != i + 1 {
        tn_fn_begin(i);
    }
    return tn_emask(a, e) & GN_PMASK;
}

// The call at t in function i (its callee j) passes a value with no fixed
// bound for a parameter that sizes j's allocations: with all, whether any
// such value is input in i (no parameter of i, or one sf_zhit has), else
// the parameters of i it derives from, or SF_NONE for one that derives
// from none.
fn sf_zargs(i: u64, t: u64, j: u64, all: u64) -> u64 {
    if j >= SF_FN {
        fail_at(1, 0);
    }
    let m = sf_zsp[j];
    let r = 0;
    let k = 0;
    while m != 0 && k < 48 fuel 48 {
        if (m & gn_pbit(k)) != 0 {
            let a = sf_zarg(t + 1, k);
            if a != SF_NONE {
                let ae = sf_zae;
                if sf_zunb(i, a, ae) {
                    let pm = sf_zpm(i, a, ae);
                    if all {
                        if pm == 0 || (pm & sf_zhit[i]) != 0 {
                            return 1;
                        }
                    } else if pm == 0 {
                        return SF_NONE;
                    } else {
                        r = r | pm;
                    }
                }
            }
        }
        k = k + 1;
    }
    return r;
}

// The size class of the allocation or call at token t in function i: 1
// input, 0 fixed (above).
fn sf_zsite(i: u64, t: u64) -> u64 {
    let s = sf_tv(t);
    if sf_user(s) {
        let j = sf_fn_of(s);
        if sf_zown[j] != 0 {
            return 1;
        }
        return sf_zargs(i, t, j, 1);
    }
    let k = sf_zsz_arg(t);
    if k == SF_NONE {
        return 1;
    }
    let a = sf_zarg(t + 1, k);
    if a == SF_NONE {
        return 1;
    }
    let ae = sf_zae;
    if sf_zunb(i, a, ae) == 0 {
        return 0;
    }
    let pm = sf_zpm(i, a, ae);
    return pm == 0 || (pm & sf_zhit[i]) != 0;
}

// Function i's direct allocations (runalloc): 1 when any is input.
fn sf_zdirect(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    if t == 0 || e >= MAX_TOK - 1 {
        return 1;
    }
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && sf_user(tok_val[t]) == 0 && sf_alloc_at_in(i, t) && sf_zsite(i, t) {
            return 1;
        }
        t = t + 1;
    }
    return 0;
}

// Function i's sizes from its own allocations and calls (sf_zsp,
// sf_zown); whether either changed.
fn sf_zsum(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    if t == 0 || e >= MAX_TOK - 1 {
        return 0;
    }
    let sp = sf_zsp[i];
    let own = sf_zown[i];
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) {
            let s = tok_val[t];
            if sf_user(s) {
                let j = sf_fn_of(s);
                if sf_zown[j] != 0 {
                    own = 1;
                }
                let r = sf_zargs(i, t, j, 0);
                if r == SF_NONE {
                    own = 1;
                } else {
                    sp = sp | r;
                }
            } else if sf_alloc_any(i, t) {
                let k = sf_zsz_arg(t);
                let a = SF_NONE;
                if k != SF_NONE {
                    a = sf_zarg(t + 1, k);
                }
                if a == SF_NONE {
                    own = 1;
                } else {
                    let ae = sf_zae;
                    if sf_zunb(i, a, ae) {
                        let pm = sf_zpm(i, a, ae);
                        if pm == 0 {
                            own = 1;
                        } else {
                            sp = sp | pm;
                        }
                    }
                }
            }
        }
        t = t + 1;
    }
    let ch = sp != sf_zsp[i] || own != sf_zown[i];
    sf_zsp[i] = sp;
    sf_zown[i] = own;
    return ch;
}

// Function i's calls mark the parameters their callees take a value with
// no fixed bound for, where that value is input in i (sf_zhit); whether
// any changed.
fn sf_zdown(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    if t == 0 || e >= MAX_TOK - 1 {
        return 0;
    }
    let ch = 0;
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) && sf_user(tok_val[t]) {
            let j = sf_fn_of(tok_val[t]);
            let m = sf_zsp[j];
            let k = 0;
            while m != 0 && k < 48 fuel 48 {
                let b = gn_pbit(k);
                if (m & b) != 0 && (sf_zhit[j] & b) == 0 {
                    let a = sf_zarg(t + 1, k);
                    if a != SF_NONE {
                        let ae = sf_zae;
                        if sf_zunb(i, a, ae) {
                            let pm = sf_zpm(i, a, ae);
                            if pm == 0 || (pm & sf_zhit[i]) != 0 {
                                sf_zhit[j] = sf_zhit[j] | b;
                                ch = 1;
                            }
                        }
                    }
                }
                k = k + 1;
            }
        }
        t = t + 1;
    }
    return ch;
}

// The sizes, before the report: sf_zsp and sf_zown over the functions that
// may allocate, callees first, to a fixed point; then sf_zhit from the
// run-phase entries (every parameter input) down the run-phase reach.
fn sf_zprep() -> u64 {
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        sf_zsp[i] = 0;
        sf_zown[i] = 0;
        sf_zhit[i] = 0;
        if (sf_attr[sf_fs(i)] & SF_A_RUN) != 0 {
            sf_zhit[i] = GN_PMASK;
        }
        i = i + 1;
    }
    let ch = 1;
    let round = 0;
    while ch && round < 64 fuel 64 {
        ch = 0;
        let k = 0;
        while k < sf_nord && k < SF_FN fuel SF_FN {
            let x = sf_ord[k];
            if x >= SF_FN {
                fail_at(1, 0);
            }
            if sf_mal[x] != 0 && sf_zsum(x) {
                ch = 1;
            }
            k = k + 1;
        }
        round = round + 1;
    }
    ch = 1;
    round = 0;
    while ch && round < 64 fuel 64 {
        ch = 0;
        let k = sf_nord;
        while k > 0 && k <= SF_FN fuel SF_FN {
            k = k - 1;
            let x = sf_ord[k];
            if x >= SF_FN {
                fail_at(1, 0);
            }
            if sf_rr[x] != 0 && sf_mal[x] != 0 && sf_zdown(x) {
                ch = 1;
            }
        }
        round = round + 1;
    }
    tn_locals_clear();
    tn_cur = 0;
    return 0;
}

// tlc check0's runalloc and lazy lines.
fn sf_alloc_report() -> u64 {
    sf_zprep();
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        let dal = sf_dal[i];
        if sf_rr[i] == 2 && dal != 0 {
            sf_zputw(0);
            sf_put_name(fl_sym[i]);
            sf_putn(1, dal - 1);
            sf_zcol(sf_zdirect(i));
            sf_putw(24);
        }
        if sf_rr[i] != 0 {
            sf_lazy_fn(i, 1);
        }
        let pe = sf_rpe[i];
        if (sf_attr[sf_fs(i)] & SF_A_RUN) != 0 && pe != 0 && (sf_nrr2 != 0 || sf_nlzf != 0 || sf_nwarm != 0) {
            sf_zputw(15);
            sf_put_name(fl_sym[i]);
            sf_putn(1, pe - 1);
            sf_putw(24);
        }
        i = i + 1;
    }
    return 0;
}
