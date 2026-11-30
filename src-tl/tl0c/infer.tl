// tl0c inference (docs/ARCHITECTURE.md, "Checks on by default"): facts
// the checker would otherwise need by hand, found by abstract
// interpretation over the whole program, so unannotated functions check.
//
// @pre: every call is direct (tl0 has no function values; call2 runs
// generated machine code, never a tl0 function), so a function's callers
// are all known. Before the walks of tl0c/safety.tl, in_prepass walks every
// function once in reverse postorder of the call graph (callers before
// callees), quietly, with tl0c/safety.tl's interval prover, and joins each
// call's argument intervals per callee parameter. A function off every
// cycle that is called at least once then starts its walk (the prepass's
// and the real one) with each parameter in the join of what its callers
// pass, as if it carried that @pre (only when it carries no attribute: a
// written contract holds for any caller); on a cycle, or never called, a
// parameter is any u64. Callers come first, so a join is complete before
// its function is walked, and it holds at every call.
//
// @total: after its walk (postorder, so callees are done first), a
// function that is not @total or @trusted is inferred checked when every
// trap site in it is proven unreachable, it has no raw memory or syscall
// sites, it is off every cycle and every function it calls is checked
// (by default, @total, @trusted or inferred). Checked code may call it
// without 66. Facts only, but a + these walks prove cannot carry compiles
// without its jb trap (tl0c/safety.tl sf_pv_final).
//
// @range: a var without one is known in [0, hi] when every store to it
// in the program is (tl0c/safety.tl's stores report to in_store); the
// join is found by the prepass and used in the real walks.
//
// tlc infer0 prints each function's state and the totals (tl0c_infer0).

const IN_NP = 8;
const IN_PCAP = 524288;   // SF_FN * IN_NP

// Per callee parameter: the join of the argument intervals its calls pass;
// per function, its calls counted, whether it is inferred checked.
var in_lo: [u64; IN_PCAP];
var in_hi: [u64; IN_PCAP];
var in_nc: [u64; SF_FN];
var in_ok: [u8; SF_FN];
// The walked function called a function that is not checked.
var in_bad: u64;
// 1 while the prepass collects.
var in_on: u64;
// Per var: 1 + the upper bound its loads may assume, 0 no store seen,
// and whether it is unbounded; in_vr: 1 once loads may assume them (from
// the prepass's second round on). in_jhi, in_jtop: the same, joined over
// the stores of the round being walked. in_shi, in_stop: the first
// round's joins (loads assumed nothing), kept to fall back to.
var in_vhi: [u64; SYM_CAP];
var in_vtop: [u8; SYM_CAP];
var in_vr: u64;
var in_jhi: [u64; SYM_CAP];
var in_jtop: [u8; SYM_CAP];
var in_shi: [u64; SYM_CAP];
var in_stop: [u8; SYM_CAP];
// Per var: how often its guess was widened.
var in_wn: [u8; SYM_CAP];
// Widening thresholds: each const's value and that value - 1.
const IN_THR = 16384;
var in_thr: [u64; IN_THR];
@capacity(IN_THR, drop) var in_nthr: u64;
// Rounds that guess and check bounds (after the first), widenings per var.
const IN_ROUNDS = 12;
const IN_WIDEN = 3;
// Per function: the return interval its calls may assume in the prepass
// (in_raok 0: none), and how often it was widened.
var in_ralo: [u64; SF_FN];
var in_rahi: [u64; SF_FN];
var in_raok: [u8; SF_FN];
var in_rwn: [u8; SF_FN];
// The prepass's rounds walked, and 1 when its guesses were proven.
var in_nrnd: u64;
var in_proved: u64;

// Parameter k (from 0) of function i, symbol p: its interval on entry.
@total fn in_param(i: u64, k: u64, p: u64) -> u64 {
    let lo = 0;
    let hi = T0_U64_MAX;
    if i < SF_FN && k < IN_NP && sf_cyc[i] == 0 && in_nc[i] != 0 && in_open(i) {
        let q = i * IN_NP + k;
        if q < IN_PCAP {
            lo = in_lo[q];
            hi = in_hi[q];
        }
    }
    sf_assign(p, lo, hi);
    return 0;
}

// Whether function i's parameters may take inferred facts: only when it
// carries no attribute (checked by default or legacy). A written contract
// (@total, @bound, @run, @pre, @trusted, ...) must hold whoever calls it.
// In the prepass a @trusted function takes the join too: the stores and
// calls its body makes are then joined from the arguments its callers pass
// (every call is direct), which bounds what it hands on (an index table it
// fills, a callee's parameter). Its real walk, and so its sums, costs and
// budgets, still take any u64.
@total fn in_open(i: u64) -> u64 {
    if i >= SF_FN {
        fail_at(1, 0);
    }
    let fs = fl_sym[i];
    if fs >= SYM_CAP {
        fail_at(1, 0);
    }
    let a = sf_attr[fs];
    if sf_dflt[i] != 0 {
        if a < SF_A_TOTAL {
            fail_at(1, 0);
        }
        a = a - SF_A_TOTAL;
    }
    if in_on != 0 {
        return (a | SF_A_TRUSTED) == SF_A_TRUSTED;
    }
    return a == 0;
}

// A call to function j whose na argument intervals start at base.
fn in_call(j: u64, base: u64, na: u64) -> u64 {
    if j >= SF_FN {
        return 0;
    }
    let fs = fl_sym[j];
    if fs >= SYM_CAP {
        fail_at(1, 0);
    }
    let a = sf_attr[fs];
    if (a & (SF_A_TOTAL | SF_A_TRUSTED)) == 0 && in_ok[j] == 0 {
        in_bad = 1;
    }
    if in_on == 0 || in_mute() {
        return 0;
    }
    let nc = in_nc[j];
    let first = nc == 0;
    if nc >= T0_U64_MAX {
        fail_at(1, 0);
    }
    in_nc[j] = nc + 1;
    let k = 0;
    while k < na && k < IN_NP fuel IN_NP {
        let q = j * IN_NP + k;
        let b = base + k;
        if q < IN_PCAP && b < SF_ARGS {
            if first {
                in_lo[q] = sf_asl[b];
                in_hi[q] = sf_ash[b];
            } else {
                in_lo[q] = sf_min(in_lo[q], sf_asl[b]);
                in_hi[q] = sf_max(in_hi[q], sf_ash[b]);
            }
        }
        k = k + 1;
    }
    return 0;
}

// A nested quiet walk of the prepass (a loop's candidate invariant or its
// walk from any state, tl0c/safety.tl sf_pwalk 0): its states are guesses,
// so its stores and calls join nothing. The walk that follows from the
// invariant found (or the havoc) passes every store and call again.
@total fn in_mute() -> u64 {
    return sf_pwalk == 0;
}

// Whether a call to j needs no 66: it is checked or inferred.
@total fn in_callee_ok(j: u64) -> u64 {
    return j < SF_FN && in_ok[j] != 0;
}

// Place roots: the var a place expression indexes into (+ 1, 0 none)
// and whether a field was taken on the way; they follow sf_prng.
const IN_FLD = 4611686018427387904;
var in_pb: u64;
var in_pf: u64;

@total fn in_glob(s: u64) -> u64 {
    // A scalar global the walk tracks like a local (sf_loc 3) is still one.
    return s < SYM_CAP && (sf_loc[s] == 0 || sf_loc[s] == 3) && gv_def[s] != 0;
}

@total fn in_scalar(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let k = ty_kind[gv_ty[s]];
    return k == TYK_U8 || k == TYK_U64;
}

// The root of a lazy result about to be indexed or stored to, encoded.
@total fn in_root(k: u64) -> u64 {
    if k == SFK_NAME {
        if in_glob(sf_rsym) {
            let r = sf_rsym;
            if r >= T0_U64_MAX {
                fail_at(1, 0);
            }
            return r + 1;
        }
        return 0;
    }
    if k == SFK_PLACE {
        let b = in_pb;
        let f = in_pf;
        if f > 3 || b >= IN_FLD {
            fail_at(1, 0);
        }
        return b + f * IN_FLD;
    }
    return 0;
}

@total fn in_set_root(rt: u64) -> u64 {
    in_pf = rt / IN_FLD;
    in_pb = rt % IN_FLD;
    return 0;
}

// A field taken on lazy result k.
@total fn in_field(k: u64) -> u64 {
    if k != SFK_PLACE {
        in_pb = 0;
        if k == SFK_NAME && in_glob(sf_rsym) {
            let r = sf_rsym;
            if r >= T0_U64_MAX {
                fail_at(1, 0);
            }
            in_pb = r + 1;
        }
    }
    in_pf = 1;
    return 0;
}

// A store of a value at most hi to root rt (in_root's encoding).
@total fn in_store(rt: u64, hi: u64) -> u64 {
    if in_on == 0 || rt == 0 || in_mute() {
        return 0;
    }
    let m = rt % IN_FLD;
    if m == 0 {
        fail_at(1, 0);
    }
    let s = m - 1;
    if s >= SYM_CAP {
        return 0;
    }
    if hi >= T0_U64_MAX || rt >= IN_FLD {
        in_jtop[s] = 1;
    } else if in_jhi[s] < hi + 1 {
        in_jhi[s] = hi + 1;
    }
    return 0;
}

// A bare name passed to a call: a global array or struct passes its
// address, so anything may be stored into it.
@total fn in_escape(s: u64) -> u64 {
    if in_on != 0 && in_glob(s) && in_scalar(s) == 0 {
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        in_jtop[s] = 1;
    }
    return 0;
}

// The upper bound every store to var s kept (T0_U64_MAX unknown).
@total fn in_var_hi(s: u64) -> u64 {
    if in_vr == 0 || s >= SYM_CAP || in_vtop[s] != 0 {
        return T0_U64_MAX;
    }
    let v = in_vhi[s];
    if v == 0 {
        return T0_U64_MAX;
    }
    return v - 1;
}

// A load of global scalar s.
@total fn in_name_hi(s: u64) -> u64 {
    if in_glob(s) && in_scalar(s) {
        return in_var_hi(s);
    }
    return T0_U64_MAX;
}

// A load of the place just walked.
@total fn in_place_hi() -> u64 {
    if in_pf == 0 && in_pb != 0 {
        return in_var_hi(in_pb - 1);
    }
    return T0_U64_MAX;
}

// Before the walks of sf_check: callers first, quietly, collecting.
//
// Round 1 assumes nothing of loaded vars: its joins hold. Then the rounds
// guess and check: a var some store left unbounded is guessed at most 0,
// every round walks assuming the guesses for its loads and joins what its
// stores keep, and a var whose stores exceed its guess is widened to the
// next threshold (a const's value or that - 1, so a capacity N or an index
// below it), unbounded after IN_WIDEN widenings or past the largest. A
// round whose stores all keep within the guesses proves them (each store
// keeps its var's bound when every load does; a global starts at 0), and
// its joins, found under bounds that hold, hold too: they are the result.
// No such round within IN_ROUNDS: round 1's joins, walked once more so the
// parameter joins are found under bounds that hold.
fn in_prepass() -> u64 {
    in_thr_init();
    // Round 1's calls take the returns the walks before it found.
    let f0 = 0;
    while f0 < SF_FN fuel SF_FN {
        in_raok[f0] = sf_rtok[f0];
        in_ralo[f0] = sf_rtlo[f0];
        in_rahi[f0] = sf_rthi[f0];
        f0 = f0 + 1;
    }
    sf_quiet = 1;
    in_on = 1;
    in_vr = 0;
    in_round();
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        in_shi[s] = in_jhi[s];
        in_stop[s] = in_jtop[s];
        in_vhi[s] = in_jhi[s];
        in_vtop[s] = 0;
        if in_jtop[s] != 0 {
            in_vhi[s] = 1;
        }
        in_wn[s] = 0;
        s = s + 1;
    }
    let f = 0;
    while f < SF_FN fuel SF_FN {
        in_raok[f] = sf_rtok[f];
        in_ralo[f] = sf_rtlo[f];
        in_rahi[f] = sf_rthi[f];
        in_rwn[f] = 0;
        f = f + 1;
    }
    in_vr = 1;
    let ok = 0;
    let r = 0;
    while r < IN_ROUNDS && ok == 0 fuel IN_ROUNDS {
        in_round();
        ok = in_widen_all();
        r = r + 1;
    }
    in_nrnd = r + 1;
    in_proved = ok;
    s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if ok != 0 {
            in_vhi[s] = in_jhi[s];
            in_vtop[s] = in_jtop[s];
        } else {
            in_vhi[s] = in_shi[s];
            in_vtop[s] = in_stop[s];
        }
        s = s + 1;
    }
    if ok == 0 {
        f = 0;
        while f < SF_FN fuel SF_FN {
            in_raok[f] = 0;
            f = f + 1;
        }
        in_round();
    }
    in_on = 0;
    sf_quiet = 0;
    sf_asp = 0;
    return 0;
}

// One quiet walk of every function, callers first, joining each store's
// bound per var (in_jhi, in_jtop) and each call's arguments per parameter.
fn in_round() -> u64 {
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        in_jhi[s] = 0;
        in_jtop[s] = 0;
        s = s + 1;
    }
    let f = 0;
    while f < SF_FN fuel SF_FN {
        in_nc[f] = 0;
        // Calls take the assumed returns until their callee is walked.
        sf_rtok[f] = in_raok[f];
        sf_rtlo[f] = in_ralo[f];
        sf_rthi[f] = in_rahi[f];
        f = f + 1;
    }
    let v = 0;
    while v < n_vr fuel MAX_VR {
        let y = vr_sym[v];
        if vr_init[v] != 0 && y < SYM_CAP {
            in_jtop[y] = 1;
        }
        v = v + 1;
    }
    let k = sf_nord;
    while k > 0 fuel SF_FN {
        k = k - 1;
        // Loops take invariants as in the real walk (tl0c/safety.tl
        // sf_pwalk), so a store or call in one joins bounded values.
        sf_pwalk = 1;
        sf_walk(sf_ord[k]);
        sf_pwalk = 0;
    }
    return 0;
}

// After a guessing round: 1 when every var's stores kept within its
// guess, else widen the vars that did not and return 0.
fn in_widen_all() -> u64 {
    let ok = 1;
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        let vh = in_vhi[s];
        let wn = in_wn[s];
        if in_vtop[s] == 0 && vh != 0 {
            let g = vh - 1;
            let j = in_jhi[s];
            if in_jtop[s] != 0 || wn >= IN_WIDEN {
                if in_jtop[s] != 0 || (j != 0 && j - 1 > g) {
                    in_vtop[s] = 1;
                    ok = 0;
                }
            } else if j != 0 && j - 1 > g {
                let w = in_widen(j - 1);
                if w >= T0_U64_MAX {
                    in_vtop[s] = 1;
                } else {
                    in_vhi[s] = w + 1;
                }
                in_wn[s] = wn + 1;
                ok = 0;
            }
        }
        s = s + 1;
    }
    let f = 0;
    while f < SF_FN fuel SF_FN {
        if in_raok[f] != 0 && sf_rtok[f] != 0 {
            if sf_rtlo[f] < in_ralo[f] {
                in_ralo[f] = 0;
                ok = 0;
            }
            if sf_rthi[f] > in_rahi[f] {
                ok = 0;
                let w = in_widen(sf_rthi[f]);
                let rwn = in_rwn[f];
                if rwn >= IN_WIDEN || w >= T0_U64_MAX {
                    in_raok[f] = 0;
                } else {
                    in_rahi[f] = w;
                    in_rwn[f] = rwn + 1;
                }
            }
        }
        f = f + 1;
    }
    return ok;
}

// The least threshold at least x (T0_U64_MAX none).
@total fn in_widen(x: u64) -> u64 {
    let b = T0_U64_MAX;
    let i = 0;
    while i < in_nthr && i < IN_THR fuel IN_THR {
        let t = in_thr[i];
        if t >= x && t < b {
            b = t;
        }
        i = i + 1;
    }
    return b;
}

@total fn in_thr_add(c: u64) -> u64 {
    if in_nthr < IN_THR {
        in_thr[in_nthr] = c;
        in_nthr = in_nthr + 1;
    }
    return 0;
}

@total fn in_thr_init() -> u64 {
    in_nthr = 0;
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if cn_def[s] != 0 {
            let c = cn_val[s];
            if c < T0_U64_MAX {
                in_thr_add(c);
                if c > 0 {
                    in_thr_add(c - 1);
                }
            }
        }
        s = s + 1;
    }
    return 0;
}

// Before function i's real walk.
@total fn in_begin(i: u64) -> u64 {
    in_bad = 0;
    return 0;
}

// After function i's real walk (sf_func): is it inferred checked?
@total fn in_done(i: u64) -> u64 {
    if i >= SF_FN {
        return 0;
    }
    let fs = fl_sym[i];
    if fs >= SYM_CAP {
        fail_at(1, 0);
    }
    let a = sf_attr[fs];
    if (a & (SF_A_TOTAL | SF_A_TRUSTED)) == 0 && sf_nun[i] == 0 && sf_nraw[i] == 0 && sf_rec[i] == 0 && sf_cyc[i] == 0 && in_bad == 0 {
        in_ok[i] = 1;
    }
    return 0;
}

// ---- tlc infer0 ----

var in_cmd: [u8; 8] = "infer0";

@span(a, 8) fn in_is_infer0(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        if load8(a + i) != in_cmd[i] {
            return 0;
        }
        if in_cmd[i] == 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The same passes as check0; one line per function,
//
//     f <file> <first line> <last line> <state> <name>
//
// state C checked (by default or @total), T @trusted, I inferred checked,
// U unchecked; then "infer fns N C c T t I i U u lines C lc T lt I li U lu".
fn tl0c_infer0() -> u64 {
    sf_rep = 1;
    read_all();
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    gen_program();
    sf_check();
    let nc = 0;
    let nt = 0;
    let ni = 0;
    let nu = 0;
    let lc = 0;
    let lt = 0;
    let li = 0;
    let lu = 0;
    let i = 0;
    while i < n_fl && i < SF_FN fuel SF_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        let a = sf_attr[s];
        let ft = fl_tok[i];
        let bt = sf_be[i];
        if ft >= MAX_TOK || bt >= MAX_TOK {
            fail_at(1, 0);
        }
        let l0 = tok_line[ft];
        let l1 = tok_line[bt];
        if l1 < l0 {
            fail_at(1, 0);
        }
        let dl = l1 - l0;
        if dl >= MAX_SRC {
            fail_at(1, 0);
        }
        if nc >= SF_FN || nt >= SF_FN || ni >= SF_FN || nu >= SF_FN {
            fail_at(1, 0);
        }
        if lc >= 0x4000000000000000 || lt >= 0x4000000000000000 || li >= 0x4000000000000000 || lu >= 0x4000000000000000 {
            fail_at(1, 0);
        }
        let n = dl + 1;
        let c = 'U';
        if (a & SF_A_TOTAL) != 0 {
            c = 'C';
            nc = nc + 1;
            lc = lc + n;
        } else if (a & SF_A_TRUSTED) != 0 {
            c = 'T';
            nt = nt + 1;
            lt = lt + n;
        } else if in_ok[i] != 0 {
            c = 'I';
            ni = ni + 1;
            li = li + n;
        } else {
            nu = nu + 1;
            lu = lu + n;
        }
        put('f');
        put(' ');
        put_num(sf_file_of(fl_tok[i]));
        put(' ');
        put_num(l0);
        put(' ');
        put_num(l1);
        put(' ');
        put(c);
        put(' ');
        sf_put_name(s);
        put(10);
        i = i + 1;
    }
    put('i');
    put('n');
    put('f');
    put('e');
    put('r');
    put(' ');
    put_num(n_fl);
    put(' ');
    put_num(nc);
    put(' ');
    put_num(nt);
    put(' ');
    put_num(ni);
    put(' ');
    put_num(nu);
    put(' ');
    put_num(lc);
    put(' ');
    put_num(lt);
    put(' ');
    put_num(li);
    put(' ');
    put_num(lu);
    put(10);
    // "bounds R P B": the prepass's rounds, 1 when its guesses were
    // proven, the vars whose loads take a bound.
    let nb = 0;
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if in_vtop[s] == 0 && in_vhi[s] != 0 {
            if nb >= SYM_CAP {
                fail_at(1, 0);
            }
            nb = nb + 1;
        }
        s = s + 1;
    }
    put('b');
    put('o');
    put('u');
    put('n');
    put('d');
    put('s');
    put(' ');
    put_num(in_nrnd);
    put(' ');
    put_num(in_proved);
    put(' ');
    put_num(nb);
    put(10);
    flush();
    return 0;
}

// ---- array summaries: fills and accumulators ----
//
// docs/ARCHITECTURE.md, "Array summaries". A global array A whose every use
// in the program is an index A[...] (its address never escapes, so only
// its own stores change it) gets, inside one function walk, a bound on
// every cell (as_hi, plus one; 0 off: its var bound, @range or inferred,
// holds as before):
// - a fill at the function's top level, "while i < N fuel F { ... A[i] =
//   e; ... i = i + 1; }" with i == 0 on entry, N at least A's length, a
//   body with no break, continue, return, user call or other use of A,
//   stores every cell, so A's bound is then e's (a strong update);
// - a store A[x] = v anywhere else joins v's bound (a weak update);
// - a loop that stores an A with a bound (none with a user call or call2:
//   any call turns every bound off) holds A at its cap for its whole run:
//   max(entry bound, plain stores' bounds) + the sum over its
//   accumulations A[x] = A[x] + R of C * hi(R), C the additions one cell
//   can take from it in one run of the loop: the product of the fuels of
//   the loops from this one down to the store's, less the innermost one
//   when x is that loop's counter plus terms it does not assign (each run
//   of it then reaches a cell at most once). The hi(R) are found by quiet
//   walks of the body from its havoc'd head with the cap they give, until
//   no hi(R) passes its guess (AS_PASS walks, else off): then every
//   addition adds at most its guess, so no cell passes the cap within the
//   run, which bounds every load in it and A after it.
// Checks only: loads take the least of the var bound and this one.

const AS_NE = 256;
const AS_NA = 32;
const AS_PASS = 4;
const AS_BUDGET = 65536;
var as_el: [u8; SYM_CAP];
var as_hi: [u64; SYM_CAP];
var as_cap: [u8; SYM_CAP];
var as_on: [u64; SF_GL];
@capacity(SF_GL, drop) var as_non: u64;
var as_fbs: u64;
var as_bud: u64;
var as_act: u64;
var as_et: [u64; AS_NE];
var as_ea: [u64; AS_NE];
var as_ec: [u64; AS_NE];
var as_eg: [u64; AS_NE];
var as_eo: [u64; AS_NE];
var as_ne: u64;
var as_aa: [u64; AS_NA];
var as_ah: [u64; AS_NA];
var as_na: u64;
var as_plus: u64;
var as_semi: u64;
var as_rok: u64;
var as_rest: u64;
var as_fa: u64;
var as_fv: u64;
var as_pmv: [u64; SF_PM];

// Before a function's body: no array has a bound; bs is the body's "{".
@total fn as_begin(bs: u64) -> u64 {
    let k = 0;
    while k < as_non && k < SF_GL fuel SF_GL {
        let a = as_on[k];
        if a < SYM_CAP {
            as_hi[a] = 0;
            as_cap[a] = 0;
        }
        k = k + 1;
    }
    as_non = 0;
    as_fbs = bs;
    as_bud = AS_BUDGET;
    as_act = 0;
    as_na = 0;
    as_ne = 0;
    as_fa = 0;
    as_fv = 0;
    as_plus = SF_NONE;
    as_rok = 0;
    return 0;
}

// Every cell of a is at most h1 - 1 (h1 >= 1).
@total fn as_set(a: u64, h1: u64) -> u64 {
    if a >= SYM_CAP || h1 == 0 {
        return 0;
    }
    if as_hi[a] == 0 {
        if as_non >= SF_GL {
            return 0;
        }
        as_on[as_non] = a;
        as_non = as_non + 1;
    }
    as_hi[a] = h1;
    return 0;
}

// A call may store any array: every bound goes off.
@total fn as_kill() -> u64 {
    let k = 0;
    while k < as_non && k < SF_GL fuel SF_GL {
        let a = as_on[k];
        if a < SYM_CAP {
            as_hi[a] = 0;
        }
        k = k + 1;
    }
    return 0;
}

// Whether a is a global array of u64 or u8 whose every use is indexed.
fn as_elig(a: u64) -> u64 {
    if a >= SYM_CAP {
        return 0;
    }
    let e = as_el[a];
    if e != 0 {
        return e == 1;
    }
    as_el[a] = 2;
    if gv_def[a] == 0 || sf_tt_ok == 0 {
        return 0;
    }
    let t = gv_ty[a];
    if t >= MAX_TY || ty_kind[t] != TYK_ARR {
        return 0;
    }
    let et = ty_a[t];
    if et >= MAX_TY || (ty_kind[et] != TYK_U64 && ty_kind[et] != TYK_U8) {
        return 0;
    }
    let k = sf_ix_lb(SF_IX_ALL, a, 0);
    let ke = sf_ix_end(SF_IX_ALL, a);
    while k < ke fuel MAX_TOK {
        let p = sf_ix_at(SF_IX_ALL, k);
        if p == 0 || p >= MAX_TOK - 1 {
            return 0;
        }
        if !sf_iskw(p - 1, S_VAR) && (!sf_isp(p + 1, P_LS) || sf_isp(p - 1, P_DOT)) {
            return 0;
        }
        k = k + 1;
    }
    as_el[a] = 1;
    return 1;
}

// A load of the place just walked (tl0c/safety.tl sf_val).
@total fn as_place_hi() -> u64 {
    let b = in_pb;
    if in_pf == 0 && b != 0 && b <= SYM_CAP {
        let h = as_hi[b - 1];
        if h != 0 {
            return h - 1;
        }
    }
    return T0_U64_MAX;
}

// The "+" of "A[x] = A[x] + R;" at s0 (x the same tokens, no call or
// index in it), else SF_NONE.
fn as_acc_at(s0: u64) -> u64 {
    if s0 >= MAX_TOK - 8 || sf_tk(s0) != TK_IDENT || !sf_isp(s0 + 1, P_LS) {
        return SF_NONE;
    }
    let a = sf_ts(s0);
    let m = sf_match(s0 + 1);
    if m <= s0 + 1 || m >= MAX_TOK - 8 || !sf_isp(m + 1, P_EQ) || sf_tk(m + 2) != TK_IDENT || sf_tv(m + 2) != a || !sf_isp(m + 3, P_LS) {
        return SF_NONE;
    }
    let n = m - s0;
    let m2 = sf_match(m + 3);
    if m2 != m + 2 + n || m2 >= MAX_TOK - 2 || !sf_isp(m2 + 1, P_PLUS) {
        return SF_NONE;
    }
    let i = 1;
    while i < n fuel MAX_TOK {
        let x = s0 + 1 + i;
        let y = m + 3 + i;
        if sf_tk(x) != sf_tk(y) || sf_tv(x) != sf_tv(y) {
            return SF_NONE;
        }
        if sf_isp(x, P_LS) || (sf_tk(x) == TK_IDENT && sf_isp(x + 1, P_LP)) {
            return SF_NONE;
        }
        i = i + 1;
    }
    return m2 + 1;
}

// A statement starts at s0 (tl0c/safety.tl sf_stmt): note its
// accumulation's "+", whose right operand sf_expr_d reports (as_rhs).
fn as_stmt(s0: u64) -> u64 {
    as_plus = SF_NONE;
    as_rok = 0;
    if as_act == 0 {
        return 0;
    }
    let p = as_acc_at(s0);
    if p != SF_NONE {
        as_plus = p;
        as_semi = sf_find_p(p, P_SEMI);
    }
    return 0;
}

// The right operand of the "+" at opt was walked, ending at token t, in
// [_, hi].
@total fn as_rhs(opt: u64, t: u64, hi: u64) -> u64 {
    if opt == as_plus && t == as_semi {
        as_rok = 1;
        as_rest = hi;
    }
    return 0;
}

// A store of a value at most hi to root rt (tl0c/infer.tl in_root) at the
// "=" token eqt.
fn as_store(rt: u64, eqt: u64, hi: u64) -> u64 {
    if rt == 0 || rt > SYM_CAP {
        as_plus = SF_NONE;
        return 0;
    }
    let a = rt - 1;
    if as_act != 0 {
        let k = 0;
        while k < as_ne && k < AS_NE fuel AS_NE {
            if as_et[k] == eqt {
                let o = hi;
                if as_ec[k] != 0 {
                    o = T0_U64_MAX;
                    if as_rok != 0 {
                        o = as_rest;
                    }
                }
                let o1 = sf_add64(o, 1);
                if o1 > as_eo[k] {
                    as_eo[k] = o1;
                }
            }
            k = k + 1;
        }
    }
    as_plus = SF_NONE;
    as_rok = 0;
    if as_fa == rt {
        as_fv = sf_max(as_fv, sf_add64(hi, 1));
    }
    if as_cap[a] != 0 {
        return 0;
    }
    let h = as_hi[a];
    if h != 0 {
        if hi >= T0_U64_MAX - 1 {
            as_hi[a] = 0;
        } else {
            as_hi[a] = sf_max(h, hi + 1);
        }
    }
    return 0;
}

// Whether tokens s..e hold a call that may store an array (a program
// function or call2).
fn as_ucall(s: u64, e: u64) -> u64 {
    let t = sf_nct(s);
    if e > MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let q = 0;
    while t < e && q < MAX_TOK fuel MAX_TOK {
        q = q + 1;
        if tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LP) {
            let n = tok_val[t];
            if n < SYM_CAP && (sf_user(n) || n == S_CALL2) {
                return 1;
            }
        }
        t = sf_nct(t + 1);
    }
    return 0;
}

// The value of the fuel bound at token t (a number or a const).
@total fn as_fuel(t: u64) -> u64 {
    if sf_tk(t) == TK_NUM {
        return sf_tv(t);
    }
    if sf_tk(t) == TK_IDENT {
        let s = sf_ts(t);
        if cn_def[s] {
            return cn_val[s];
        }
    }
    return T0_U64_MAX;
}

// Whether tokens bs..be assign or declare x.
fn as_assigns(x: u64, bs: u64, be: u64) -> u64 {
    if be > MAX_TOK - 1 || bs == 0 {
        fail_at(1, 0);
    }
    let t = bs;
    while t < be fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_val[t] == x {
            if (sf_isp(t + 1, P_EQ) && !sf_isp(t - 1, P_DOT)) || sf_iskw(t - 1, S_LET) {
                return 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

// Whether index tokens x0..x1 (exclusive) are the counter of the loop
// with block bs..be plus terms that loop does not change: the counter c
// steps up by one top-level "c = c + K" (tl0c/safety.tl sf_inc_ok), appears
// once, added at the top level, and every other operator at the top level
// is + or -, so each run of the loop reaches a cell at most once.
fn as_inj(x0: u64, x1: u64, bs: u64, be: u64) -> u64 {
    if x1 > MAX_TOK - 1 || x0 == 0 || x0 >= x1 || bs == 0 || bs >= be || be >= MAX_TOK - 8 {
        return 0;
    }
    let c = SF_NONE;
    let d = 0;
    let t = x0;
    while t < x1 fuel MAX_TOK {
        if sf_isp(t, P_LP) {
            if d >= MAX_TOK {
                return 0;
            }
            d = d + 1;
        } else if sf_isp(t, P_RP) {
            if d == 0 {
                return 0;
            }
            d = d - 1;
        } else if sf_isp(t, P_LS) || sf_isp(t, P_RS) {
            return 0;
        } else if tok_kind[t] == TK_P {
            if d == 0 && !sf_isp(t, P_PLUS) && !sf_isp(t, P_MINUS) {
                return 0;
            }
        } else if tok_kind[t] == TK_IDENT {
            let x = tok_val[t];
            if sf_isp(t + 1, P_LP) || x >= SYM_CAP {
                return 0;
            }
            let lone = d == 0 && (t == x0 || sf_isp(t - 1, P_PLUS)) && (t + 1 == x1 || sf_isp(t + 1, P_PLUS) || sf_isp(t + 1, P_MINUS));
            if c == SF_NONE && lone && sf_inc_ok(x, bs, be, 0) != 0 {
                c = x;
            } else if as_assigns(x, bs, be) {
                return 0;
            }
        }
        t = t + 1;
    }
    return c != SF_NONE;
}

// The additions one cell can take from the accumulation whose array name
// is at token t (index tokens t + 2 .. m - 1) in one run of the loop with
// block bs..be and fuel fv; T0_U64_MAX when too many.
fn as_count(t: u64, m: u64, bs: u64, be: u64, fv: u64) -> u64 {
    if t >= MAX_TOK - 2 || bs >= t {
        fail_at(1, 0);
    }
    let n = 1;
    let ibs = bs;
    let ibe = be;
    let ifv = fv;
    let w = bs + 1;
    while w < t fuel MAX_TOK {
        if sf_iskw(w, S_WHILE) {
            let f = sf_find_kw(w + 1, S_FUEL);
            if f < t && f < MAX_TOK - 8 {
                let wb = f + 2;
                let we = sf_match(wb);
                if wb < t && sf_isp(wb, P_LB) && t < we && we < MAX_TOK - 8 {
                    n = sf_mul64(n, ifv);
                    ibs = wb;
                    ibe = we;
                    ifv = as_fuel(f + 1);
                }
            }
        }
        w = w + 1;
    }
    if as_inj(t + 2, m, ibs, ibe) == 0 {
        n = sf_mul64(n, ifv);
    }
    return n;
}

// One quiet walk of the loop body (tokens: st "while", condition cs..ce,
// block bs..be) from its head with every assigned local havoc'd, as a pass
// of tl0c/safety.tl sf_lw_fix_d.
@rec(ASM_MAX_DEPTH) fn as_walk(dep: u64, st: u64, cs: u64, ce: u64, bs: u64, be: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let t0 = tp;
    let m = sf_nlg;
    let rm = sf_nrl;
    let lx = sf_lastx;
    let ec = sf_ecost;
    let ijn = sf_ijn;
    let npm = sf_npm;
    let q = 0;
    while q < npm fuel SF_PM {
        as_pmv[q] = sf_pm[sf_pms[q]];
        q = q + 1;
    }
    let qu = sf_quiet;
    let io = in_on;
    let crl = sf_crlo;
    let crh = sf_crhi;
    let crr = sf_cretr;
    sf_quiet = 1;
    in_on = 0;
    sf_havoc(st, sf_cadd(be, 1));
    sf_gh_span(cs, be);
    tp = cs;
    sf_ecost = 0;
    sf_val(sf_expr(1));
    sf_assume(cs, ce, 1);
    tp = bs;
    let ob = sf_lcb;
    let ok = sf_lck;
    let ocs = sf_lccs;
    let oce = sf_lcce;
    let obe = sf_lcbe;
    let omv = sf_lcmv;
    let obb = sf_bkb;
    let obk = sf_bkk;
    sf_lck = 0;
    sf_bkk = 0;
    sf_block_d(dep - 1);
    sf_lcb = ob;
    sf_lck = ok;
    sf_lccs = ocs;
    sf_lcce = oce;
    sf_lcbe = obe;
    sf_lcmv = omv;
    sf_bkb = obb;
    sf_bkk = obk;
    sf_undo(m);
    sf_nrl = rm;
    sf_lastx = lx;
    sf_ecost = ec;
    sf_ijn = ijn;
    q = 0;
    while q < npm fuel SF_PM {
        sf_pm[sf_pms[q]] = as_pmv[q];
        q = q + 1;
    }
    tp = t0;
    sf_quiet = qu;
    in_on = io;
    sf_crlo = crl;
    sf_crhi = crh;
    sf_cretr = crr;
    return 0;
}

// Whether token t sits right inside the block opened at token b.
@total fn as_in1(t: u64, b: u64) -> u64 {
    if t >= MAX_TOK || b >= MAX_TOK {
        return 0;
    }
    let d = sf_bd[b];
    return d < T0_U64_MAX && sf_bd[t] == d + 1;
}

// A top-level fill (see above) of the loop: its array, plus one, else 0.
fn as_fill(st: u64, cs: u64, ce: u64, bs: u64, be: u64, fv: u64) -> u64 {
    if sf_tt_ok == 0 || st >= MAX_TOK || as_fbs >= MAX_TOK || ce != cs + 3 || be >= MAX_TOK - 1 {
        return 0;
    }
    if as_in1(st, as_fbs) == 0 || bs >= MAX_TOK - 1 {
        return 0;
    }
    if sf_tk(cs) != TK_IDENT || !sf_isp(cs + 1, P_LT) {
        return 0;
    }
    let i = sf_ts(cs);
    let nv = as_fuel(cs + 2);
    if sf_loc[i] != 1 || sf_vlo[i] != 0 || sf_vhi[i] != 0 || nv > fv {
        return 0;
    }
    if sf_has_kw(bs, be, S_BREAK) || sf_has_kw(bs, be, S_CONTINUE) || sf_has_kw(bs, be, S_RETURN) || sf_inc_ok(i, bs, be, 0) != 1 {
        return 0;
    }
    let t = bs + 1;
    while t < be fuel MAX_TOK {
        if t > 0 && t + 4 < be && as_in1(t, bs) && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LS) && sf_tk(t + 2) == TK_IDENT && sf_tv(t + 2) == i && sf_isp(t + 3, P_RS) && sf_isp(t + 4, P_EQ) && (sf_isp(t - 1, P_SEMI) || sf_isp(t - 1, P_LB) || sf_isp(t - 1, P_RB)) {
            let a = tok_val[t];
            if a < SYM_CAP && as_elig(a) {
                let ty = gv_ty[a];
                if ty >= MAX_TY {
                    fail_at(1, 0);
                }
                // Every cell, and no other use of A in the body.
                let k = sf_ix_lb(SF_IX_ALL, a, bs);
                let ke = sf_ix_lb(SF_IX_ALL, a, be);
                if ty_b[ty] <= nv && ke == k + 1 {
                    return a + 1;
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// At a loop (tokens: st "while", condition cs..ce, fuel fv, block bs..be),
// before its walks: 1 a fill, 2 arrays held at their caps, else 0.
@rec(ASM_MAX_DEPTH) fn as_loop(dep: u64, st: u64, cs: u64, ce: u64, bs: u64, be: u64, fv: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if sf_tt_ok == 0 || st >= MAX_TOK || as_fbs >= MAX_TOK || be >= MAX_TOK - 8 || bs == 0 || bs >= be || cs >= bs {
        as_kill();
        return 0;
    }
    let top = as_in1(st, as_fbs);
    if as_non == 0 && top == 0 {
        return 0;
    }
    if as_ucall(cs, be) {
        as_kill();
        return 0;
    }
    let fa = 0;
    if top {
        fa = as_fill(st, cs, ce, bs, be, fv);
    }
    // The arrays with a bound the body stores, and their stores.
    let na = 0;
    let ne = 0;
    let bad = as_act != 0;
    if as_non != 0 {
        let t = bs + 1;
        while t < be fuel MAX_TOK {
            if t > 0 && tok_kind[t] == TK_IDENT && sf_isp(t + 1, P_LS) && (sf_isp(t - 1, P_SEMI) || sf_isp(t - 1, P_LB) || sf_isp(t - 1, P_RB)) {
                let a = tok_val[t];
                let m = sf_match(t + 1);
                let h = 0;
                if a < SYM_CAP {
                    h = as_hi[a];
                }
                if a < SYM_CAP && a + 1 != fa && h != 0 && as_cap[a] == 0 && m < be && sf_isp(m + 1, P_EQ) {
                    if bad || ne >= AS_NE {
                        as_hi[a] = 0;
                        bad = 1;
                    } else {
                        let j = 0;
                        while j < na && as_aa[j] != a fuel AS_NA {
                            j = j + 1;
                        }
                        if j == na && na < AS_NA {
                            as_aa[na] = a;
                            as_ah[na] = h - 1;
                            na = na + 1;
                        }
                        if j == AS_NA {
                            as_hi[a] = 0;
                            bad = 1;
                        } else {
                            as_et[ne] = m + 1;
                            as_ea[ne] = a;
                            as_ec[ne] = 0;
                            if as_acc_at(t) != SF_NONE {
                                as_ec[ne] = sf_max(as_count(t, m, bs, be, fv), 1);
                            }
                            as_eg[ne] = 0;
                            as_eo[ne] = 0;
                            ne = ne + 1;
                        }
                    }
                }
            }
            t = t + 1;
        }
    }
    if bad {
        let j = 0;
        while j < na fuel AS_NA {
            as_hi[as_aa[j]] = 0;
            j = j + 1;
        }
        na = 0;
    }
    if fa != 0 {
        // The fill's array is off while the loop runs (nothing in it reads
        // A) and takes the bound of what it stores after (as_loop_end).
        as_hi[fa - 1] = 0;
        as_fa = fa;
        as_fv = 0;
    }
    if na == 0 {
        return fa != 0;
    }
    as_na = na;
    as_ne = ne;
    let ok = 0;
    let pass = 0;
    while pass < AS_PASS && ok == 0 fuel AS_PASS {
        pass = pass + 1;
        let over = 0;
        let j = 0;
        while j < na fuel AS_NA {
            let a = as_aa[j];
            let base = as_ah[j];
            let sum = 0;
            let k = 0;
            while k < ne fuel AS_NE {
                if as_ea[k] == a {
                    if as_ec[k] == 0 {
                        base = sf_max(base, as_eg[k]);
                    } else {
                        sum = sf_add64(sum, sf_mul64(as_ec[k], as_eg[k]));
                    }
                }
                k = k + 1;
            }
            let cap = sf_add64(base, sum);
            if cap >= T0_U64_MAX - 1 {
                over = 1;
            } else {
                as_set(a, cap + 1);
                as_cap[a] = 1;
            }
            j = j + 1;
        }
        let blen = 0;
        if be > cs {
            blen = be - cs;
        }
        if over || blen > as_bud {
            break;
        }
        as_bud = as_bud - blen;
        let k = 0;
        while k < ne fuel AS_NE {
            as_eo[k] = 0;
            k = k + 1;
        }
        as_act = 1;
        as_walk(dep - 1, st, cs, ce, bs, be);
        as_act = 0;
        ok = 1;
        k = 0;
        while k < ne fuel AS_NE {
            let o1 = as_eo[k];
            if o1 != 0 {
                let o = o1 - 1;
                if o > as_eg[k] {
                    ok = 0;
                    as_eg[k] = o;
                }
            }
            k = k + 1;
        }
    }
    if ok == 0 {
        let j = 0;
        while j < na fuel AS_NA {
            let a = as_aa[j];
            as_hi[a] = 0;
            as_cap[a] = 0;
            j = j + 1;
        }
        as_na = 0;
        return fa != 0;
    }
    return 2 + (fa != 0);
}

// After the loop's walks (k from as_loop): the fill's array takes its
// stores' bound; capped arrays keep their caps as bounds.
fn as_loop_end(k: u64) -> u64 {
    if k >= 2 {
        let j = 0;
        while j < as_na && j < AS_NA fuel AS_NA {
            let a = as_aa[j];
            if a < SYM_CAP {
                as_cap[a] = 0;
            }
            j = j + 1;
        }
        as_na = 0;
    }
    if (k & 1) != 0 {
        let fa = as_fa;
        as_fa = 0;
        if fa != 0 && fa <= SYM_CAP {
            if as_fv != 0 && as_fv < T0_U64_MAX {
                as_set(fa - 1, as_fv);
            } else {
                as_hi[fa - 1] = 0;
            }
        }
    }
    return 0;
}

