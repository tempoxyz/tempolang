// eqx (prefix tve_): per-function functional equivalence of two tl0
// functions on top of tvx's source-side symbolic executor (src.tl). Both
// functions run on the same path (tvp_*) with shared unknowns: their
// parameters are tvx terms the target chooses, so the two runs meet in the
// same hash-consed terms. src.tl runs in its eqx mode (tvs_eqx): every
// call is inlined except to the word contracts (exec/word.tl w_mul, w_add,
// w_div), which stay opaque calls in the effect log; tve_replay then plays
// that log on a word memory of its own, with the contracts as exact u256
// operations, and resolves every load term to the store it reads.
//
// Memory model of the replay (a precondition of every eqx result): an
// address is base + constant; the bases that are a parameter, a pointer
// global's entry value (LOAD at epoch 0 of a constant address) or the
// absolute globals are pairwise disjoint regions; any other pair of
// different bases may alias (the load stays unresolved and cannot match).
//
// Target 1 (tve_spend): xe/xe_kern.tl xe_spend(g, p) against
// node/handler.tl hd_spend(d, gas, price) with price's low limb p and its
// high limbs 0:
//   (a) xe_spend(g, p) != XE_U64 implies the word at d is
//       (xe_spend(g, p), 0, 0, 0), whichever branch hd_spend takes;
//   (b) on hd_spend's u64 branches (p == 0 or its division guard)
//       xe_spend(g, p) != XE_U64;
//   (c) a quotient xe_spend returns is never XE_U64.
// Paths are refuted only by these lemmas:
//   L1 (division bound): p > 0 implies g <= floor(K/p) iff mulhi(g,p) == 0
//      and g*p <= K;
//   L2 (product limbs): the u256 product of two u64 limbs is
//      (wmul(g,p), mulhi(g,p), 0, 0), so mulhi(g,p) == 0 iff g*p < 2^64;
//   L3 (quotient bound): a / k <= floor((2^64-1)/k) < 2^64-1 for k >= 2;
// and by folding a path's own facts (a fact whose terms, with the path's
// pinned constants put in, evaluate to its negation; empty bounds).

const TVE_MW = 1024;
const TVE_MAXP = 4096;

var tve_wa: [u64; TVE_MW];
var tve_wz: [u64; TVE_MW];
var tve_wv: [u64; TVE_MW];
var tve_we: [u64; TVE_MW];
var tve_nw: u64;
var tve_mg: [u64; TVT_N];
var tve_mv: [u64; TVT_N];
var tve_gen: u64;
var tve_deep: u64;
var tve_bad: u64;       // the replay met a call it has no contract for
var tve_nh: u64;        // fresh unknowns made by the replay
var tve_xa: [u64; 4];
var tve_xb: [u64; 4];
var tve_xr: [u64; 4];
var tve_sb: u64;
var tve_so: u64;
// the contract functions' indexes + 1
var tve_fmul: u64;
var tve_fadd: u64;
var tve_fdiv: u64;
// counts over a target's paths
var tve_npaths: u64;
var tve_nfeas: u64;
var tve_nfold: u64;
var tve_nl1: u64;
var tve_nexit: u64;
var tve_ndead: u64;     // paths src.tl dropped as contradicting a checker fact (TVO_DEAD)
var tve_npre: u64;
var tve_ul1: u64;
var tve_ul2: u64;
var tve_ul3: u64;
var tve_nassume: u64;
var tve_ncmp: u64;
var tve_why: u64;       // the failed obligation: 1 (a), 2 (b), 3 (c), 4 a side trapped, 5 a side skipped, 6 budget, 7 names
var tve_skipr: u64;
var tve_rv: u64;        // xe_spend's return on the last path
var tve_d0: u64;        // hd_spend's word limbs on it
var tve_d1: u64;
var tve_d2: u64;
var tve_d3: u64;
var tve_oka: u64;      // the sides' outcome kinds on the last path
var tve_okb: u64;
var tve_tline: u64;
var tve_verbose: u64;  // eqx -v: one line per path    // the source line hd_spend's run stopped at

// ---- names ----

// The function index + 1 whose name is the |-separated piece k of tve_nm.
var tve_nm: [u8; 64] = "hd_spend|xe_spend|w_mul|w_add|w_div|";
fn tve_byname(k: u64) -> u64 {
    let p0 = 0;
    let n = 0;
    let i = 0;
    while i < 64 && n < k fuel 64 {
        if tve_nm[i] == '|' {
            n = n + 1;
            p0 = i + 1;
        }
        i = i + 1;
    }
    let p1 = p0;
    while p1 < 64 && tve_nm[p1] != '|' fuel 64 {
        p1 = p1 + 1;
    }
    let ln = wsub(p1, p0);
    let f = 0;
    while f < n_fl && f < MAX_FN fuel MAX_FN {
        let s = fl_sym[f];
        if s < SYM_CAP && sym_len[s] == ln {
            let a = sym_start[s];
            let j = 0;
            let same = 1;
            while j < ln && j < 64 && same == 1 fuel 64 {
                let q = wadd(a, j);
                let u = wadd(p0, j);
                if q >= POOL_CAP || u >= 64 || sym_pool[q] != tve_nm[u] {
                    same = 0;
                }
                j = j + 1;
            }
            if same == 1 {
                return f + 1;
            }
        }
        f = f + 1;
    }
    return 0;
}

// ---- running a function on given argument terms ----

// Run function i's source on the current path with its parameters bound
// to tvs_cav[0..n): one tvc_out(TVC_SRC, ..). The entry span checks of i
// are not modeled (its @span is a precondition of the result).
fn tve_run(i: u64, n: u64) -> u64 {
    tvs_fn = i;
    tvs_st = 0;
    tvs_rflag = 0;
    tvs_rv = 0;
    tvs_en = 0;
    tvs_eb = 0;
    tvs_cn = n;
    tvs_nassume = 0;
    tvs_isym = 0;
    if i >= MAX_FN {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    let b = tvs_params(i, 1, 0);
    if tvs_st != 0 || b == 0 {
        tvs_stop(TSR_SYNTAX);
        return 0;
    }
    tvs_pre(TVS_DEP, i);
    if tvs_st != 0 {
        return 0;
    }
    tvs_tp = b;
    tvs_block(TVS_DEP);
    if tvs_st != 0 {
        return 0;
    }
    if tvs_rflag != 0 {
        tvc_out(TVC_SRC, TVO_RET, tvs_rv);
    } else {
        tvc_out(TVC_SRC, TVO_RET, tvt_k(0));
    }
    return 0;
}

// ---- addresses ----

// Split address t into base tve_sb and constant offset tve_so (the
// absolute base is TVT_N).
fn tve_split(t: u64) -> u64 {
    if tvt_isk(t) {
        tve_sb = TVT_N;
        tve_so = tvt_kval(t);
        return 0;
    }
    if tvt_kind(t) == TVK_LIN && tvt_ta(t) == 1 && tvt_isk(tvt_tc(t)) {
        tve_sb = tvt_tb(t);
        tve_so = tvt_kval(tvt_tc(t));
        return 0;
    }
    tve_sb = t;
    tve_so = 0;
    return 0;
}

// A region root: the absolute globals, a parameter, or a pointer global's
// entry value.
fn tve_root(b: u64) -> u64 {
    if b == TVT_N {
        return 1;
    }
    if tvt_kind(b) != TVK_VAR {
        return 0;
    }
    if tvt_ta(b) == TVV_PARAM {
        return 1;
    }
    if tvt_ta(b) == TVV_LOAD && (tvt_tb(b) >> 4) == 0 && tvt_isk(tvt_tc(b)) {
        return 1;
    }
    return 0;
}

// May [a1, a1+s1) and [a2, a2+s2) overlap?
fn tve_alias(a1: u64, s1: u64, a2: u64, s2: u64) -> u64 {
    tve_split(a1);
    let b1 = tve_sb;
    let o1 = tve_so;
    tve_split(a2);
    let b2 = tve_sb;
    let o2 = tve_so;
    if b1 == b2 {
        return wsub(o2, o1) < s1 || wsub(o1, o2) < s2;
    }
    if tve_root(b1) && tve_root(b2) {
        return 0;
    }
    return 1;
}

// The value a load of size bytes at addr reads at epoch e of the replay.
fn tve_resolve(e: u64, addr: u64, size: u64) -> u64 {
    let j = tve_nw;
    if j > TVE_MW {
        return tvt_loadvar(e, addr, size);
    }
    while j > 0 fuel TVE_MW {
        j = j - 1;
        if tve_we[j] < e {
            if tve_wa[j] == addr && tve_wz[j] == size {
                return tve_wv[j];
            }
            if tve_alias(tve_wa[j], tve_wz[j], addr, size) {
                return tvt_loadvar(e, addr, size);
            }
        }
    }
    return tvt_loadvar(0, addr, size);
}

fn tve_put(e: u64, addr: u64, size: u64, v: u64) -> u64 {
    let n = tve_nw;
    if n >= TVE_MW {
        tve_bad = 1;
        return 0;
    }
    tve_we[n] = e;
    tve_wa[n] = addr;
    tve_wz[n] = size;
    tve_wv[n] = v;
    tve_nw = n + 1;
    return 0;
}

// ---- substitution ----

// t with every load resolved by the replay and every value the path pins
// to one constant put in.
@rec(200) fn tve_sub(dep: u64, t: u64) -> u64 {
    if t <= 1 || t >= TVT_N {
        return t;
    }
    if tve_mg[t] == tve_gen {
        return tve_mv[t];
    }
    if dep == 0 {
        tve_deep = 1;
        return t;
    }
    let k = tvt_kind(t);
    if k == TVK_CONST {
        return t;
    }
    let a = tvt_ta(t);
    let b = tvt_tb(t);
    let c = tvt_tc(t);
    let r = t;
    if k == TVK_VAR {
        if a == TVV_LOAD {
            r = tve_resolve(b >> 4, tve_sub(dep - 1, c), b & 15);
        }
    } else if k == TVK_LIN {
        r = tvt_add(tvt_scale(tve_sub(dep - 1, b), a), tve_sub(dep - 1, c));
    } else if k == TVK_MUL {
        r = tvt_mul(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_AND {
        r = tvt_and(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_OR {
        r = tvt_or(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_XOR {
        r = tvt_xor(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_SHL {
        r = tvt_shl(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_SHR {
        r = tvt_shr(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_UDIV {
        r = tvt_udiv(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_UREM {
        r = tvt_urem(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_MULHI {
        r = tvt_mulhi(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_BOOL {
        r = tvt_bool(tve_sub(dep - 1, a));
    } else if k == TVK_ULT {
        r = tvt_ult(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_EQ {
        r = tvt_eq(tve_sub(dep - 1, a), tvt_k(0));
    } else if k == TVK_CADD {
        r = tvt_cadd(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_CMUL {
        r = tvt_cmul(tve_sub(dep - 1, a), tve_sub(dep - 1, b));
    } else if k == TVK_NOTP {
        r = tvt_notp(tve_sub(dep - 1, a));
    }
    if r > 1 && tvt_ispred(r) == 0 && tvt_isk(r) == 0 {
        let lo = tvp_lo(r);
        if lo == tvp_hi(r) {
            r = tvt_k(lo);
        }
    }
    tve_mg[t] = tve_gen;
    tve_mv[t] = r;
    return r;
}

fn tve_s(t: u64) -> u64 {
    return tve_sub(200, t);
}

// ---- zero limbs ----

@rec(64) fn tve_inor(dep: u64, d: u64, u: u64) -> u64 {
    if d == u {
        return 1;
    }
    if dep == 0 || tvt_kind(d) != TVK_OR {
        return 0;
    }
    return tve_inor(dep - 1, tvt_ta(d), u) || tve_inor(dep - 1, tvt_tb(d), u);
}

// u is 0 on this path: a constant, a decided EQ, or an operand of an OR a
// decided EQ says is 0 (viszero's form).
fn tve_z(u: u64) -> u64 {
    if tvt_isk(u) {
        return tvt_kval(u) == 0;
    }
    if tvp_known(tvt_eq(u, tvt_k(0))) == 1 {
        return 1;
    }
    let i = 0;
    while i < tvp_nl && i < TVP_DV fuel TVP_DV {
        let b = tvp_lp[i];
        if tvp_lv[i] == 1 && tvt_kind(b) == TVK_EQ {
            let d = tvt_ta(b);
            if tvt_kind(d) == TVK_LIN && tvt_ta(d) == 1 && tvt_isk(tvt_tc(d)) && tvt_kval(tvt_tc(d)) == 0 {
                d = tvt_tb(d);
            }
            if tve_inor(64, d, u) {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- the word contracts ----

fn tve_fresh() -> u64 {
    let n = tve_nh;
    tve_nh = wadd(n, 1);
    return tvt_havoc(2, n);
}

// The limbs of the words at a and b into tve_xa, tve_xb, as read before
// effect e.
fn tve_ld2(e: u64, a: u64, b: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        tve_xa[k] = tve_resolve(e, tvt_add(a, tvt_k(8 * k)), 8);
        tve_xb[k] = tve_resolve(e, tvt_add(b, tvt_k(8 * k)), 8);
        k = k + 1;
    }
    return 0;
}

fn tve_hz(w: u64) -> u64 {
    if w == 0 {
        return tve_z(tve_xa[1]) && tve_z(tve_xa[2]) && tve_z(tve_xa[3]);
    }
    return tve_z(tve_xb[1]) && tve_z(tve_xb[2]) && tve_z(tve_xb[3]);
}

fn tve_unknown4() -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        tve_xr[k] = tve_fresh();
        k = k + 1;
    }
    return 0;
}

// Effect e: d = a op b as u256 (op 1 w_mul, 2 w_add, 3 w_div).
fn tve_word(op: u64, e: u64, d: u64, a: u64, b: u64) -> u64 {
    tve_ld2(e, a, b);
    if op == 1 {
        if tve_hz(0) && tve_hz(1) {
            // L2: the 128-bit product's limbs
            tve_xr[0] = tvt_mul(tve_xa[0], tve_xb[0]);
            tve_xr[1] = tvt_mulhi(tve_xa[0], tve_xb[0]);
            tve_xr[2] = tvt_k(0);
            tve_xr[3] = tvt_k(0);
            tve_ul2 = wadd(tve_ul2, 1);
        } else {
            tve_unknown4();
        }
    } else if op == 2 {
        let cy = 0;
        let k = 0;
        while k < 4 fuel 4 {
            let x = tve_xa[k];
            let y = tve_xb[k];
            let v1 = tvp_decide(tvt_cadd(x, y));
            let s1 = tvt_add(x, y);
            let v2 = tvp_decide(tvt_cadd(s1, tvt_k(cy)));
            tve_xr[k] = tvt_add(s1, tvt_k(cy));
            cy = (v1 | v2) & 1;
            k = k + 1;
        }
    } else {
        let q = tve_xb[0];
        if tve_hz(1) && tvt_isk(q) && tvt_kval(q) == 0 {
            tve_xr[0] = tvt_k(0);
            tve_xr[1] = tvt_k(0);
            tve_xr[2] = tvt_k(0);
            tve_xr[3] = tvt_k(0);
        } else if tve_hz(1) && tvt_isk(q) && tve_hz(0) {
            tve_xr[0] = tvt_udiv(tve_xa[0], q);
            tve_xr[1] = tvt_k(0);
            tve_xr[2] = tvt_k(0);
            tve_xr[3] = tvt_k(0);
        } else {
            tve_unknown4();
        }
    }
    let j = 0;
    while j < 4 fuel 4 {
        tve_put(e, tvt_add(d, tvt_k(8 * j)), 8, tve_xr[j]);
        j = j + 1;
    }
    return 0;
}

// Play the source side's effect log on the replay memory.
fn tve_replay() -> u64 {
    tve_nw = 0;
    let n = tvc_ne[TVC_SRC];
    let i = 0;
    while i < n && i < TVC_NE fuel TVC_NE {
        let e = tvc_ei(TVC_SRC, i);
        let k = tvc_ek[e];
        if k == TVE_STORE {
            tve_put(i, tve_s(tvc_ea[e]), tvc_eb[e], tve_s(tvc_ec[e]));
        } else if k == TVE_CALL {
            let f = wadd(tvc_ea[e], 1);
            let s0 = wadd(TVC_NA, tvc_eb[e]);
            let op = 0;
            if f == tve_fmul {
                op = 1;
            } else if f == tve_fadd {
                op = 2;
            } else if f == tve_fdiv {
                op = 3;
            }
            if op == 0 || tvc_ec[e] != 3 || s0 >= 32766 {
                tve_bad = 1;
                return 0;
            }
            tve_word(op, i, tve_s(tvc_av[s0]), tve_s(tvc_av[s0 + 1]), tve_s(tvc_av[s0 + 2]));
        } else {
            tve_bad = 1;
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

// ---- path refutation ----

// The path's facts contradict themselves once its pinned constants are put
// in, or a term's bounds are empty.
fn tve_folded() -> u64 {
    let i = 0;
    while i < tvp_nl && i < TVP_DV fuel TVP_DV {
        let b = tvp_lp[i];
        let v = tvp_lv[i];
        let s = tve_s(b);
        if s <= 1 && s != v {
            return 1;
        }
        // x + k < c with x's bounds: [lo(x) + k, hi(x) + k] when it does not wrap
        if tvt_kind(s) == TVK_ULT && tvt_isk(tvt_tb(s)) && tvt_kind(tvt_ta(s)) == TVK_LIN {
            let l = tvt_ta(s);
            if tvt_ta(l) == 1 && tvt_isk(tvt_tc(l)) {
                let x = tvt_tb(l);
                let k = tvt_kval(tvt_tc(l));
                let c = tvt_kval(tvt_tb(s));
                let lo = tvp_lo(x);
                let hi = tvp_hi(x);
                if hi <= TVT_MAXK - k {
                    if v == 0 && wadd(hi, k) < c {
                        return 1;
                    }
                    if v == 1 && wadd(lo, k) >= c {
                        return 1;
                    }
                }
            }
        }
        i = i + 1;
    }
    let j = 0;
    while j < TVP_FH fuel TVP_FH {
        if tvp_bg[j] == tvp_gen && tvp_blo[j] > tvp_bhi[j] {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// L1 refutes the path: a fact ULT(UDIV(K, p), g) (g > K/p) with p != 0
// decided, against what the path says of mulhi(g, p) and g*p.
fn tve_l1() -> u64 {
    let i = 0;
    while i < tvp_nl && i < TVP_DV fuel TVP_DV {
        let b = tvp_lp[i];
        let v = tvp_lv[i];
        if tvt_kind(b) == TVK_ULT && tvt_kind(tvt_ta(b)) == TVK_UDIV && tvt_isk(tvt_ta(tvt_ta(b))) {
            let kk = tvt_kval(tvt_ta(tvt_ta(b)));
            let p = tvt_tb(tvt_ta(b));
            let g = tvt_tb(b);
            if tvp_known(tvt_eq(p, tvt_k(0))) == 0 {
                let hz = tvp_known(tvt_eq(tvt_mulhi(g, p), tvt_k(0)));
                let x = tvt_mul(g, p);
                if v == 0 && (hz == 0 || tvp_lo(x) > kk) {
                    return 1;
                }
                if v == 1 && hz == 1 && tvp_hi(x) <= kk {
                    return 1;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- target 1 ----

// r != 2^64-1 on this path: constant, L3 (a quotient by k >= 2), or bounds.
fn tve_notmax(r: u64) -> u64 {
    if tvt_isk(r) {
        return tvt_kval(r) != TVT_MAXK;
    }
    if tvt_kind(r) == TVK_UDIV && tvt_isk(tvt_tb(r)) && tvt_kval(tvt_tb(r)) >= 2 {
        tve_ul3 = wadd(tve_ul3, 1);
        return 1;
    }
    if tvp_known(tvt_eq(r, tvt_k(TVT_MAXK))) == 0 || tvp_hi(r) < TVT_MAXK {
        return 1;
    }
    return 0;
}

// One path of hd_spend against xe_spend: 0 ok (or excluded), else the
// failed obligation (tve_why's codes).
fn tve_spend_path(fa: u64, fb: u64) -> u64 {
    tve_gen = wadd(tve_gen, 1);
    tve_nh = 0;
    tve_bad = 0;
    tve_deep = 0;
    let dd = tvt_param(0);
    let g = tvt_param(1);
    let pr = tvt_param(2);
    let p = tvt_loadvar(0, pr, 8);
    // hd_spend's @span(d, 32, price, 32): neither word wraps the address space
    tvp_bound(dd, 0, TVT_MAXK - 32);
    tvp_bound(pr, 0, TVT_MAXK - 32);
    // xe_spend(g, p)
    tvc_side_reset(TVC_SRC);
    tvs_cav[0] = g;
    tvs_cav[1] = p;
    tve_run(fb, 2);
    let okb = tvc_ok[TVC_SRC];
    let rb = tvc_ov[TVC_SRC];
    tve_nassume = wadd(tve_nassume, tvs_nassume);
    // hd_spend(d, gas, price)
    tvc_side_reset(TVC_SRC);
    tvs_cav[0] = dd;
    tvs_cav[1] = g;
    tvs_cav[2] = pr;
    tve_run(fa, 3);
    let oka = tvc_ok[TVC_SRC];
    tve_oka = oka;
    if tvs_tp < MAX_TOK {
        tve_tline = tok_line[tvs_tp];
    }
    tve_okb = okb;
    tve_nassume = wadd(tve_nassume, tvs_nassume);
    if oka == TVO_SKIP || okb == TVO_SKIP {
        tve_skipr = tvc_ov[TVC_SRC];
        if okb == TVO_SKIP {
            tve_skipr = rb;
        }
        return 5;
    }
    tve_replay();
    if tve_bad || tve_deep {
        tve_skipr = 0;
        return 5;
    }
    if oka == TVO_DEAD || okb == TVO_DEAD {
        tve_ndead = wadd(tve_ndead, 1);
        return 0;
    }
    if oka == TVO_TRAP || okb == TVO_TRAP {
        // a trap path the path's own facts rule out
        if tve_folded() {
            tve_nfold = wadd(tve_nfold, 1);
            return 0;
        }
        return 4;
    }
    if oka == TVO_EXIT {
        // hd_tw's scratch words are unset: hd_spend writes nothing
        tve_nexit = wadd(tve_nexit, 1);
        return 0;
    }
    if oka != TVO_RET || okb != TVO_RET {
        return 4;
    }
    let ncall = 0;
    let ne = tvc_ne[TVC_SRC];
    let i = 0;
    while i < ne && i < TVC_NE fuel TVC_NE {
        if tvc_ek[tvc_ei(TVC_SRC, i)] == TVE_CALL {
            ncall = wadd(ncall, 1);
        }
        i = i + 1;
    }
    // the precondition: price's high limbs are 0
    let fits = tve_z(tvt_loadvar(0, tvt_add(pr, tvt_k(8)), 8)) && tve_z(tvt_loadvar(0, tvt_add(pr, tvt_k(16)), 8)) && tve_z(tvt_loadvar(0, tvt_add(pr, tvt_k(24)), 8));
    if tve_verbose {
        put('#');
        put(' ');
        tvp_put_path();
        put(' ');
        put_num(oka);
        put(' ');
        put_num(okb);
        put(' ');
        put_num(ncall);
        put(' ');
        put_num(fits);
        put(' ');
        put_num(tvp_nl);
        put(' ');
        tvt_put(4, tve_s(rb));
        put(10);
    }
    if fits == 0 {
        tve_npre = wadd(tve_npre, 1);
        return 0;
    }
    if tve_folded() {
        tve_nfold = wadd(tve_nfold, 1);
        return 0;
    }
    let r = tve_s(rb);
    tve_rv = r;
    tve_d0 = tve_s(tve_resolve(ne, dd, 8));
    tve_d1 = tve_s(tve_resolve(ne, tvt_add(dd, tvt_k(8)), 8));
    tve_d2 = tve_s(tve_resolve(ne, tvt_add(dd, tvt_k(16)), 8));
    tve_d3 = tve_s(tve_resolve(ne, tvt_add(dd, tvt_k(24)), 8));
    // (a), on every path the folding leaves (L1 not used)
    let rmax = tvt_isk(r) && tvt_kval(r) == TVT_MAXK;
    if rmax == 0 && tvp_known(tvt_eq(r, tvt_k(TVT_MAXK))) != 1 {
        tve_ncmp = wadd(tve_ncmp, 1);
        if tve_d0 != r || tve_z(tve_d1) == 0 || tve_z(tve_d2) == 0 || tve_z(tve_d3) == 0 {
            return 1;
        }
    }
    if tve_l1() {
        tve_nl1 = wadd(tve_nl1, 1);
        tve_ul1 = wadd(tve_ul1, 1);
        return 0;
    }
    tve_nfeas = wadd(tve_nfeas, 1);
    // (b): hd_spend's u64 branches (no word contract called)
    if ncall == 0 && (rmax || tve_notmax(r) == 0) {
        return 2;
    }
    // (c)
    if rmax == 0 && tve_notmax(r) == 0 {
        return 3;
    }
    return 0;
}

// Target 1 over every path: 0 proven, 1 a failed obligation (tve_why), 2
// not run (tve_why 5, 6 or 7).
fn tve_spend() -> u64 {
    let fa = tve_byname(0);
    let fb = tve_byname(1);
    tve_fmul = tve_byname(2);
    tve_fadd = tve_byname(3);
    tve_fdiv = tve_byname(4);
    if fa == 0 || fb == 0 || tve_fmul == 0 || tve_fadd == 0 || tve_fdiv == 0 {
        tve_why = 7;
        return 2;
    }
    tvs_eqx = 1;
    let k = 2;
    while k < 5 fuel 3 {
        let f = tve_byname(k);
        if f > 0 && f <= MAX_FN {
            let fi = f - 1;
            let s = 0;
            if fi < MAX_FN {
                s = fl_sym[fi];
            }
            if s < SYM_CAP {
                tvs_eqo[s] = 1;
            }
        }
        k = k + 1;
    }
    tvt_reset();
    tvp_fn_begin();
    tvc_full = 0;
    tve_npaths = 0;
    let q = 0;
    while q < TVE_MAXP fuel TVE_MAXP {
        tvp_path_begin();
        let v = tve_spend_path(wsub(fa, 1), wsub(fb, 1));
        if tvt_ovf || tvp_ovf || tvc_full || tvp_nondet {
            tve_why = 6;
            return 2;
        }
        tve_npaths = wadd(tve_npaths, 1);
        if v != 0 {
            tve_why = v;
            if v >= 4 {
                return 2;
            }
            return 1;
        }
        if tvp_next() == 0 {
            return 0;
        }
        q = q + 1;
    }
    tve_why = 6;
    return 2;
}

// ---- lemma spot checks ----

// L1, L2 and L3 on boundary values (the lemmas are proven by hand: q =
// floor(K/p) gives q*p <= K < (q+1)*p, and multiplication is monotone);
// the number of cases checked, or 0 when one fails.
@total fn tve_spv(i: u64) -> u64 {
    if i == 0 {
        return 1;
    }
    if i == 1 {
        return 2;
    }
    if i == 2 {
        return 3;
    }
    if i == 3 {
        return 7;
    }
    if i == 4 {
        return 999999999999;
    }
    if i == 5 {
        return 1000000000000;
    }
    if i == 6 {
        return 1000000000001;
    }
    if i == 7 {
        return 4294967295;
    }
    if i == 8 {
        return 4294967296;
    }
    if i == 9 {
        return 4294967297;
    }
    if i == 10 {
        return 9223372036854775808;
    }
    if i == 11 {
        return 18446744073709551615;
    }
    if i == 12 {
        return 18446744072709551616;
    }
    if i == 13 {
        return 18446744072709551615;
    }
    if i == 14 {
        return 9223372036354775808;
    }
    if i == 15 {
        return 6148914690903183872;
    }
    if i == 16 {
        return 1000000;
    }
    if i == 17 {
        return 1000000000;
    }
    if i == 18 {
        return 123456789012345;
    }
    if i == 19 {
        return 18446744073;
    }
    if i == 20 {
        return 18446744074;
    }
    if i == 21 {
        return 2147483648;
    }
    if i == 22 {
        return 65537;
    }
    if i == 23 {
        return 11400714819323198485;
    }
    return 1;
}
fn tve_spot() -> u64 {
    let kk = 18446744073709551615 - 999999999999;
    let n = 0;
    let i = 0;
    while i < 24 fuel 24 {
        let p = tve_spv(i);
        let q = kk / p;
        let j = 0;
        while j < 7 fuel 7 {
            let g = 0;
            if j == 1 {
                g = 1;
            } else if j == 2 {
                g = wsub(q, 1);
            } else if j == 3 {
                g = q;
            } else if j == 4 {
                g = wadd(q, 1);
            } else if j == 5 {
                g = 18446744073709551615;
            } else if j == 6 {
                g = wmul(q, 2);
            }
            let lhs = g <= q;
            let rhs = mulhi(g, p) == 0 && wmul(g, p) <= kk;
            if lhs != rhs {
                return 0;
            }
            // L2: mulhi == 0 iff the product divides back
            let fits = wmul(g, p) / p == g;
            if (mulhi(g, p) == 0) != fits {
                return 0;
            }
            n = wadd(n, 2);
            j = j + 1;
        }
        i = i + 1;
    }
    // L3 at the scale: the largest quotient is below the sentinel
    if (kk + 999999999999) / 1000000000000 >= 18446744073709551615 || 18446744073709551615 / 2 >= 18446744073709551615 {
        return 0;
    }
    return wadd(n, 1);
}
