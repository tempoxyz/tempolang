// tl0c region facts (docs/ARCHITECTURE.md, "Region facts"): raw memory
// sites (load64, store64, load8, store8) proven inside a mapped region, so
// code over arena and global memory can be checked without rewriting it.
//
// Every address expression gets a form next to its interval (rg_xk):
//
//     RG_NONE    nothing known
//     RG_AVAIL   value = some base whose bytes [base, base + L) are mapped,
//                plus an offset, with rg_xv = L - offset bytes left: an
//                arena_alloc(n) result (n >= lo(n); arena_alloc traps past
//                the arena's end), a global array's address, or one of
//                these plus a proven offset
//     RG_PARAM   value = parameter rg_xr of this function plus an offset
//                at most rg_xv; the function then requires that parameter
//                to have rg_xv + width bytes mapped (rg_req), a summary
//                every call site proves (from its own avail, or as a
//                requirement on its own parameter), bottom-up over the
//                call graph
//
// A + the interval prover cannot prove whose base is such a parameter
// becomes an overflow need instead (rg_ovf): each call proves it by the
// argument's interval (p <= 2^64 - 1 - k), its region, or as the same need
// on its own parameter.
//
// Forms live only on stable locals: a parameter the body never assigns, or
// a let the body declares once and never assigns, so a form never goes
// stale. Parameters get forms only in a function that is not on a call
// cycle and whose name is never used as a value (call2 targets have
// callers the call graph does not see). Every mapped region lies below
// 2^47, so p + k inside p's region does not overflow either: when the
// interval prover cannot prove that +, the region does (or it becomes a
// requirement). A site that needs more than the form gives stays a raw
// site (or, at a call, an unproven site).
const RG_NONE = 0;
const RG_AVAIL = 1;
const RG_PARAM = 2;
const RG_PMAX = 8;
// The expression form of the last sf_expr / sf_unary result.
var rg_xk: u64;
var rg_xv: u64;
var rg_xr: u64;
// Per symbol, valid while rg_sep[s] == rg_ep: assignments + lets in the
// current function, parameter index + 1; a stable local's form while
// rg_fep[s] == rg_ep.
var rg_ep: u64;
var rg_sep: [u64; SYM_CAP];
var rg_cnt: [u64; SYM_CAP];
var rg_par: [u64; SYM_CAP];
var rg_fep: [u64; SYM_CAP];
var rg_fk: [u8; SYM_CAP];
var rg_fv: [u64; SYM_CAP];
var rg_fr: [u64; SYM_CAP];
// Per function (fl_*): bytes each of its first RG_PMAX parameters must
// have mapped (0: none), and whether its name is used as a value.
var rg_req: [u64; 524288];
// Per function and parameter: the largest addend a + of it needs to not
// overflow (0: none), which a call proves by the argument's interval, its
// region, or as the same need on its own parameter.
var rg_ovf: [u64; 524288];
var rg_addr: [u8; SF_FN];
// Per function: the bytes every return value has mapped (0: unknown),
// a summary its callers' results get; and, while walking one, the least
// so far (rg_rmin) or that a return had no region (rg_rbad).
var rg_ret: [u64; SF_FN];
var rg_rmin: u64;
var rg_rbad: u64;
// Arguments' forms, beside safety.tl's argument stack.
var rg_ak: [u64; SF_ARGS];
var rg_av: [u64; SF_ARGS];
var rg_ar: [u64; SF_ARGS];
// Counts for the report.
var rg_nraw: u64;
var rg_nadd: u64;
var rg_ncall: u64;

fn rg_none() -> u64 {
    rg_xk = RG_NONE;
    rg_xv = 0;
    rg_xr = 0;
    return 0;
}

// Once per program, after sf_graph: functions whose name appears as a
// value (not followed by "(") are address-taken.
fn rg_scan_addr() -> u64 {
    let t = 0;
    while t < t0_n_tok fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) == 0 {
            let s = tok_val[t];
            if s < SYM_CAP && sf_fi[s] != 0 {
                rg_addr[sf_fi[s] - 1] = 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

fn rg_bump(s: u64) -> u64 {
    if rg_sep[s] != rg_ep {
        rg_sep[s] = rg_ep;
        rg_cnt[s] = 0;
        rg_par[s] = 0;
    }
    rg_cnt[s] = rg_cnt[s] + 1;
    return 0;
}

// Before function i's parameters: a new epoch, and every name the body
// assigns or declares counted.
fn rg_begin(i: u64) -> u64 {
    rg_ep = rg_ep + 1;
    rg_none();
    rg_rmin = T0_U64_MAX;
    rg_rbad = 0;
    let t = sf_bs[i];
    let e = sf_be[i];
    while t < e fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && t > 0 {
            if (sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT)) || sf_iskw(t - 1, S_LET) {
                rg_bump(tok_val[t]);
            }
        }
        t = t + 1;
    }
    return 0;
}

// Parameter p, the k-th, of function i.
fn rg_param(i: u64, p: u64, k: u64) -> u64 {
    if rg_sep[p] != rg_ep {
        rg_sep[p] = rg_ep;
        rg_cnt[p] = 0;
    }
    rg_par[p] = k + 1;
    if k < RG_PMAX && rg_cnt[p] == 0 && sf_cyc[i] == 0 && rg_addr[i] == 0 && (sf_attr[fl_sym[i]] & SF_A_TRUSTED) == 0 {
        rg_fep[p] = rg_ep;
        rg_fk[p] = RG_PARAM;
        rg_fv[p] = 0;
        rg_fr[p] = k;
    }
    return 0;
}

// "let n = <expr>;" just walked, its form in rg_x*.
fn rg_let(n: u64) -> u64 {
    if rg_xk != RG_NONE && rg_sep[n] == rg_ep && rg_cnt[n] == 1 && rg_par[n] == 0 {
        rg_fep[n] = rg_ep;
        rg_fk[n] = rg_xk;
        rg_fv[n] = rg_xv;
        rg_fr[n] = rg_xr;
    }
    return 0;
}

// A name as an expression.
fn rg_name(n: u64) -> u64 {
    rg_none();
    if sf_loc[n] != 0 {
        if rg_fep[n] == rg_ep && rg_ep != 0 {
            rg_xk = rg_fk[n];
            rg_xv = rg_fv[n];
            rg_xr = rg_fr[n];
        }
        return 0;
    }
    if gv_def[n] && ty_kind[gv_ty[n]] == TYK_ARR {
        rg_xk = RG_AVAIL;
        rg_xv = ty_size(gv_ty[n]);
    }
    return 0;
}

// arena_alloc(n) with n at least lo.
fn rg_arena(lo: u64) -> u64 {
    rg_none();
    rg_xk = RG_AVAIL;
    rg_xv = lo;
    return 0;
}

// "return <expr>;" just walked, its form in rg_x*.
fn rg_return() -> u64 {
    if rg_xk == RG_AVAIL {
        rg_rmin = sf_min(rg_rmin, rg_xv);
    } else {
        rg_rbad = 1;
    }
    return 0;
}

// After function i's body: its return summary.
fn rg_end(i: u64) -> u64 {
    if sf_quiet == 0 && rg_rbad == 0 && rg_rmin != T0_U64_MAX && sf_cyc[i] == 0 {
        rg_ret[i] = rg_rmin;
    }
    return 0;
}

// The result of a call of function j.
fn rg_result(j: u64) -> u64 {
    rg_none();
    if sf_done[j] && rg_ret[j] != 0 {
        rg_xk = RG_AVAIL;
        rg_xv = rg_ret[j];
    }
    return 0;
}

// Function sf_cur needs parameter r to have n bytes mapped.
fn rg_need(r: u64, n: u64) -> u64 {
    let x = sf_cur * RG_PMAX + r;
    if rg_req[x] < n {
        rg_req[x] = n;
    }
    return 0;
}

// Whether a value of form (k, v, r) has w bytes mapped at it; a
// parameter's form becomes a requirement.
fn rg_has(k: u64, v: u64, r: u64, w: u64) -> u64 {
    if k == RG_AVAIL {
        return v >= w;
    }
    if k == RG_PARAM {
        if v > SF_ADDR_TOP || w > SF_ADDR_TOP {
            return 0;
        }
        rg_need(r, v + w);
        return 1;
    }
    return 0;
}

// a + b where a has form (lk, lv, lr) and b is at most bhi: sets rg_x*,
// and returns whether a + b stays inside a's region (so cannot overflow).
fn rg_add(lk: u64, lv: u64, lr: u64, bhi: u64) -> u64 {
    rg_none();
    if lk == RG_AVAIL && bhi <= lv {
        rg_xk = RG_AVAIL;
        rg_xv = lv - bhi;
        return 1;
    }
    if lk == RG_PARAM && lv <= SF_ADDR_TOP && bhi <= SF_ADDR_TOP {
        rg_xk = RG_PARAM;
        rg_xv = lv + bhi;
        rg_xr = lr;
        return 1;
    }
    return 0;
}

// After rg_add, for a + the interval prover could not prove: proven when
// the sum stays in the region (a parameter's becomes a requirement).
fn rg_add_ok() -> u64 {
    if sf_quiet {
        return 0;
    }
    if rg_xk == RG_PARAM {
        let x = sf_cur * RG_PMAX + rg_xr;
        if rg_ovf[x] < rg_xv {
            rg_ovf[x] = rg_xv;
        }
    }
    if rg_xk != RG_NONE {
        rg_nadd = rg_nadd + 1;
        return 1;
    }
    return 0;
}

// A raw access of w bytes at the argument at stack index a.
fn rg_raw(a: u64, w: u64) -> u64 {
    if sf_quiet {
        return 0;
    }
    if rg_has(rg_ak[a], rg_av[a], rg_ar[a], w) {
        rg_nraw = rg_nraw + 1;
        return 1;
    }
    return 0;
}

// Whether the argument at stack index a plus q cannot overflow.
fn rg_ovf_ok(a: u64, q: u64) -> u64 {
    if sf_ash[a] <= T0_U64_MAX - q {
        return 1;
    }
    if rg_ak[a] == RG_AVAIL {
        // Mapped memory lies below 2^47.
        return q <= T0_U64_MAX - SF_ADDR_TOP;
    }
    if rg_ak[a] == RG_PARAM && rg_av[a] <= SF_ADDR_TOP && q <= SF_ADDR_TOP {
        let x = sf_cur * RG_PMAX + rg_ar[a];
        if rg_ovf[x] < rg_av[a] + q {
            rg_ovf[x] = rg_av[a] + q;
        }
        return 1;
    }
    return 0;
}

// A call of function j with na arguments from stack index base: each
// argument its requirement names must have that many bytes mapped, and
// each its overflow need names must take that addend.
fn rg_call(j: u64, base: u64, na: u64, line: u64) -> u64 {
    let k = 0;
    while k < na && k < RG_PMAX fuel RG_PMAX {
        let q = rg_req[j * RG_PMAX + k];
        if q != 0 {
            let a = base + k;
            if sf_quiet == 0 {
                rg_ncall = rg_ncall + 1;
            }
            sf_site(rg_has(rg_ak[a], rg_av[a], rg_ar[a], q), line);
        }
        let o = rg_ovf[j * RG_PMAX + k];
        if o != 0 {
            if sf_quiet == 0 {
                rg_ncall = rg_ncall + 1;
            }
            sf_site(rg_ovf_ok(base + k, o), line);
        }
        k = k + 1;
    }
    return 0;
}

var rg_txt: [u8; 128] = "region: \0 raw sites and \0 additions proven, \0 call sites checked, \0 functions with requirements\n\0";

fn rg_putw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 128 fuel 128 {
        if rg_txt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 128 && rg_txt[i] != 0 fuel 128 {
        put(rg_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn rg_report() -> u64 {
    let nf = 0;
    let i = 0;
    while i < n_fl fuel SF_FN {
        let k = 0;
        let any = 0;
        while k < RG_PMAX fuel RG_PMAX {
            if rg_req[i * RG_PMAX + k] != 0 || rg_ovf[i * RG_PMAX + k] != 0 {
                any = 1;
            }
            k = k + 1;
        }
        nf = nf + any;
        i = i + 1;
    }
    if rg_nraw + rg_nadd + rg_ncall == 0 {
        return 0;
    }
    rg_putw(0);
    put_num(rg_nraw);
    rg_putw(1);
    put_num(rg_nadd);
    rg_putw(2);
    put_num(rg_ncall);
    rg_putw(3);
    put_num(nf);
    rg_putw(4);
    return 0;
}

@legacy;
