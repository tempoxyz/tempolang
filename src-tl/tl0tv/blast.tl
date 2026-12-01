// tl0tv/blast.tl: terms (tl0tv/term.tl) to an and-inverter graph
// (tl0tv/sat.tl), bit by bit: each term becomes 64 literals, its bits from
// the least significant. Every operator is exact: ripple-carry sums and
// differences, comparators by the borrow chain, array multipliers for the
// low and the high half, restoring division, barrel shifters. A load of
// memory is an unknown value of its own (64 or 8 input bits), and two
// loads of the same size and memory version read equal values when their
// addresses are equal (tvb_ackermann): memory as an uninterpreted function
// of version and address, which can only allow more behaviours than the
// machine has, so an unsatisfiable query stays a proof.

const TVB_POOL = 16777216;
const TVB_STK = 65536;
const TVB_LDS = 4096;
const TVB_STEPS = 16777216;

var tvb_base: [u64; TVT_CAP];
var tvb_bits: [u64; TVB_POOL];
var tvb_n: u64;
var tvb_stk: [u64; TVB_STK];
var tvb_lds: [u64; TVB_LDS];
@capacity(TVB_LDS, drop) var tvb_nlds: u64;
var tvb_fail: u64;
// scratch rows of 128 literals (products, division)
var tvb_ra: [u64; 128];
var tvb_rb: [u64; 128];
var tvb_rc: [u64; 128];

@total fn tvb_reset() -> u64 {
    // only the terms blasted so far have a base
    let t = 0;
    while t < tvt_n && t < TVT_CAP fuel TVT_CAP {
        tvb_base[t] = 0;
        t = t + 1;
    }
    tvb_n = 0;
    tvb_nlds = 0;
    tvb_fail = 0;
    return 0;
}

// Bit i of blasted term t.
@total fn tvb_bit(t: u64, i: u64) -> u64 {
    if t >= TVT_CAP || i >= 64 {
        return TVS_FALSE;
    }
    let b = tvb_base[t];
    if b == 0 || b > TVB_POOL - 64 {
        return TVS_FALSE;
    }
    return tvb_bits[b - 1 + i];
}

// A fresh row of 64 bits for term t: its base index.
@total fn tvb_row(t: u64) -> u64 {
    let b = tvb_n;
    if t >= TVT_CAP || b > TVB_POOL - 64 {
        tvb_fail = 1;
        return 0;
    }
    tvb_n = b + 64;
    tvb_base[t] = b + 1;
    return b;
}
@total fn tvb_put(b: u64, i: u64, l: u64) -> u64 {
    if i < 64 && b <= TVB_POOL - 64 {
        tvb_bits[b + i] = l;
    }
    return 0;
}

@total fn tvb_ra_get(i: u64) -> u64 {
    if i >= 128 {
        return TVS_FALSE;
    }
    return tvb_ra[i];
}

// A full adder's sum and carry (tvb_cy).
var tvb_cy: u64;
@total fn tvb_fa(a: u64, b: u64, c: u64) -> u64 {
    let x = tvs_xor(a, b);
    tvb_cy = tvs_or(tvs_and(a, b), tvs_and(c, x));
    return tvs_xor(x, c);
}

// Whether every operand of t is blasted (else pushes them, 0).
@capacity(TVB_STK, drop) var tvb_sp: u64;
@total fn tvb_need(t: u64) -> u64 {
    let op = tvt_op(t);
    if op == TO_K || op == TO_VAR {
        return 1;
    }
    let ok = 1;
    let a = tvt_a(t);
    let b = tvt_b(t);
    let c = tvt_c(t);
    if a != 0 && a < TVT_CAP && tvb_base[a] == 0 {
        tvb_push(a);
        ok = 0;
    }
    if op != TO_LD64 && op != TO_LD8 && op != TO_BSWAP {
        if b != 0 && b < TVT_CAP && tvb_base[b] == 0 {
            tvb_push(b);
            ok = 0;
        }
    }
    if op == TO_ITE && c != 0 && c < TVT_CAP && tvb_base[c] == 0 {
        tvb_push(c);
        ok = 0;
    }
    return ok;
}
@total fn tvb_push(t: u64) -> u64 {
    if tvb_sp >= TVB_STK {
        tvb_fail = 1;
        return 0;
    }
    tvb_stk[tvb_sp] = t;
    tvb_sp = tvb_sp + 1;
    return 0;
}

// Blast t and everything below it.
@total fn tvb_blast(t: u64) -> u64 {
    if t == 0 || t >= TVT_CAP {
        tvb_fail = 1;
        return 0;
    }
    if tvb_base[t] != 0 {
        return 1;
    }
    tvb_sp = 0;
    tvb_push(t);
    let n = 0;
    while tvb_sp > 0 && tvb_fail == 0 && n < TVB_STEPS fuel TVB_STEPS {
        let x = tvb_stk[tvb_sp - 1];
        if x >= TVT_CAP || tvb_base[x] != 0 {
            tvb_sp = tvb_sp - 1;
        } else if tvb_need(x) {
            if tvb_sp > 0 {
                tvb_sp = tvb_sp - 1;
            }
            tvb_one(x);
        }
        n = n + 1;
    }
    return tvb_fail == 0;
}

// Blast term t, whose operands are blasted.
@total fn tvb_one(t: u64) -> u64 {
    let op = tvt_op(t);
    let a = tvt_a(t);
    let b = tvt_b(t);
    let r = tvb_row(t);
    if tvb_fail {
        return 0;
    }
    let i = 0;
    if op == TO_K {
        let v = tvt_v(t);
        while i < 64 fuel 64 {
            tvb_put(r, i, (v >> i) & 1);
            i = i + 1;
        }
        return 0;
    }
    if op == TO_VAR || op == TO_LD64 || op == TO_LD8 {
        let w = 64;
        if op == TO_LD8 {
            w = 8;
        }
        while i < 64 fuel 64 {
            if i < w {
                tvb_put(r, i, tvs_input());
            } else {
                tvb_put(r, i, TVS_FALSE);
            }
            i = i + 1;
        }
        if op != TO_VAR {
            if tvb_nlds >= TVB_LDS {
                tvb_fail = 1;
                return 0;
            }
            tvb_lds[tvb_nlds] = t;
            tvb_nlds = tvb_nlds + 1;
        }
        return 0;
    }
    if op == TO_ADD || op == TO_SUB {
        let c = TVS_FALSE;
        if op == TO_SUB {
            c = TVS_TRUE;
        }
        while i < 64 fuel 64 {
            let y = tvb_bit(b, i);
            if op == TO_SUB {
                y = tvs_not(y);
            }
            tvb_put(r, i, tvb_fa(tvb_bit(a, i), y, c));
            c = tvb_cy;
            i = i + 1;
        }
        return 0;
    }
    if op == TO_AND || op == TO_OR || op == TO_XOR {
        while i < 64 fuel 64 {
            let x = tvb_bit(a, i);
            let y = tvb_bit(b, i);
            let z = tvs_and(x, y);
            if op == TO_OR {
                z = tvs_or(x, y);
            } else if op == TO_XOR {
                z = tvs_xor(x, y);
            }
            tvb_put(r, i, z);
            i = i + 1;
        }
        return 0;
    }
    if op == TO_EQ || op == TO_ULT || op == TO_SLT {
        let e = TVS_TRUE;
        let lt = TVS_FALSE;
        while i < 64 fuel 64 {
            let x = tvb_bit(a, i);
            let y = tvb_bit(b, i);
            if op == TO_SLT && i == 63 {
                x = tvs_not(x);
                y = tvs_not(y);
            }
            let q = tvs_xnor(x, y);
            e = tvs_and(e, q);
            lt = tvs_or(tvs_and(tvs_not(x), y), tvs_and(q, lt));
            i = i + 1;
        }
        let z = lt;
        if op == TO_EQ {
            z = e;
        }
        tvb_put(r, 0, z);
        i = 1;
        while i < 64 fuel 64 {
            tvb_put(r, i, TVS_FALSE);
            i = i + 1;
        }
        return 0;
    }
    if op == TO_ITE {
        let c = tvb_truth(a);
        let y = tvt_c(t);
        while i < 64 fuel 64 {
            tvb_put(r, i, tvs_mux(c, tvb_bit(b, i), tvb_bit(y, i)));
            i = i + 1;
        }
        return 0;
    }
    if op == TO_BSWAP {
        while i < 64 fuel 64 {
            let j = (7 - (i >> 3)) * 8 + (i & 7);
            tvb_put(r, i, tvb_bit(a, j));
            i = i + 1;
        }
        return 0;
    }
    if op == TO_SHL || op == TO_SHR || op == TO_SAR || op == TO_ROTL {
        return tvb_shift(r, op, a, b);
    }
    if op == TO_MUL || op == TO_MULH {
        return tvb_mul(r, op, a, b);
    }
    if op == TO_UDIV || op == TO_UREM {
        return tvb_div(r, op, a, b);
    }
    tvb_fail = 1;
    return 0;
}

// Term t is not 0, as one literal.
@total fn tvb_truth(t: u64) -> u64 {
    let z = TVS_FALSE;
    let i = 0;
    while i < 64 fuel 64 {
        z = tvs_or(z, tvb_bit(t, i));
        i = i + 1;
    }
    return z;
}

// Shifts and rotations: six stages, stage k shifting by 2^k when bit k of
// the count is set.
@total fn tvb_shift(r: u64, op: u64, a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        tvb_ra[i] = tvb_bit(a, i);
        i = i + 1;
    }
    let sign = tvb_bit(a, 63);
    let k = 0;
    while k < 6 fuel 6 {
        let s = tvb_bit(b, k);
        let d = 1 << k;
        i = 0;
        while i < 64 fuel 64 {
            let src = TVS_FALSE;
            if op == TO_SHL {
                if i >= d {
                    src = tvb_ra_get(i - d);
                }
            } else if op == TO_ROTL {
                src = tvb_ra_get((i + 64 - d) & 63);
            } else {
                if i + d < 64 {
                    src = tvb_ra_get(i + d);
                } else if op == TO_SAR {
                    src = sign;
                }
            }
            tvb_rb[i] = tvs_mux(s, src, tvb_ra_get(i));
            i = i + 1;
        }
        i = 0;
        while i < 64 fuel 64 {
            tvb_ra[i] = tvb_rb[i];
            i = i + 1;
        }
        k = k + 1;
    }
    i = 0;
    while i < 64 fuel 64 {
        tvb_put(r, i, tvb_ra[i]);
        i = i + 1;
    }
    return 0;
}

// Products: the 128-bit (MULH) or 64-bit (MUL) sum of the partial
// products a * b_j << j, row by row.
@total fn tvb_mul(r: u64, op: u64, a: u64, b: u64) -> u64 {
    let w = 64;
    if op == TO_MULH {
        w = 128;
    }
    let i = 0;
    while i < 128 fuel 128 {
        tvb_ra[i] = TVS_FALSE;
        i = i + 1;
    }
    let j = 0;
    while j < 64 fuel 64 {
        let bj = tvb_bit(b, j);
        if bj != TVS_FALSE {
            let c = TVS_FALSE;
            let u = 0;
            while u < 128 && j + u < w && j + u < 128 fuel 128 {
                let p = TVS_FALSE;
                if u < 64 {
                    p = tvs_and(tvb_bit(a, u), bj);
                }
                let x = j + u;
                if x < 128 {
                    tvb_ra[x] = tvb_fa(tvb_ra[x], p, c);
                    c = tvb_cy;
                }
                u = u + 1;
            }
        }
        j = j + 1;
    }
    i = 0;
    while i < 64 fuel 64 {
        if op == TO_MULH {
            tvb_put(r, i, tvb_ra_get(i + 64));
        } else {
            tvb_put(r, i, tvb_ra[i]);
        }
        i = i + 1;
    }
    return 0;
}

// Restoring division: the remainder row (65 bits) takes a's bits from the
// top; each step subtracts b where it fits, the quotient bit says whether
// it did. a / 0 is 0 and a % 0 is a (tvt_fold).
@total fn tvb_div(r: u64, op: u64, a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 128 fuel 128 {
        tvb_ra[i] = TVS_FALSE;
        tvb_rc[i] = TVS_FALSE;
        i = i + 1;
    }
    let k = 64;
    while k > 0 fuel 64 {
        k = k - 1;
        // ra = (ra << 1) | a_k over 65 bits
        i = 64;
        while i > 0 fuel 64 {
            tvb_ra[i] = tvb_ra[i - 1];
            i = i - 1;
        }
        tvb_ra[0] = tvb_bit(a, k);
        // rb = ra - b (65 bits); the borrow out says ra < b
        let c = TVS_TRUE;
        i = 0;
        while i < 65 fuel 65 {
            let y = TVS_TRUE;
            if i < 64 {
                y = tvs_not(tvb_bit(b, i));
            }
            tvb_rb[i] = tvb_fa(tvb_ra[i], y, c);
            c = tvb_cy;
            i = i + 1;
        }
        // c is 1 when there was no borrow: b fits
        tvb_rc[k] = c;
        i = 0;
        while i < 65 fuel 65 {
            tvb_ra[i] = tvs_mux(c, tvb_rb[i], tvb_ra[i]);
            i = i + 1;
        }
    }
    let bz = TVS_TRUE;
    i = 0;
    while i < 64 fuel 64 {
        bz = tvs_and(bz, tvs_not(tvb_bit(b, i)));
        i = i + 1;
    }
    i = 0;
    while i < 64 fuel 64 {
        if op == TO_UDIV {
            tvb_put(r, i, tvs_and(tvs_not(bz), tvb_rc[i]));
        } else {
            tvb_put(r, i, tvb_ra[i]);
        }
        i = i + 1;
    }
    return 0;
}

// Equal blasted terms x and y, as one literal.
@total fn tvb_eqlit(x: u64, y: u64) -> u64 {
    let e = TVS_TRUE;
    let i = 0;
    while i < 64 fuel 64 {
        e = tvs_and(e, tvs_xnor(tvb_bit(x, i), tvb_bit(y, i)));
        i = i + 1;
    }
    return e;
}

// Address term a as a base and a constant offset: x + k is (x, k), a
// constant k is (0, k), anything else (a, 0). tvb_ofs is the offset.
var tvb_ofs: u64;
@total fn tvb_split(a: u64) -> u64 {
    if tvt_isk(a) {
        tvb_ofs = tvt_v(a);
        return 0;
    }
    if tvt_op(a) == TO_ADD && tvt_isk(tvt_b(a)) {
        tvb_ofs = tvt_v(tvt_b(a));
        return tvt_a(a);
    }
    tvb_ofs = 0;
    return a;
}

// Two addresses that cannot be equal: the same base, different offsets
// (x + k1 = x + k2 exactly when k1 = k2, mod 2^64).
@total fn tvb_apart(a: u64, b: u64) -> u64 {
    let xa = tvb_split(a);
    let ka = tvb_ofs;
    let xb = tvb_split(b);
    return xa == xb && ka != tvb_ofs;
}

// Functional consistency of the loads: equal size, version and address
// give equal values (no constraint for addresses that cannot be equal).
@total fn tvb_ackermann() -> u64 {
    let c = TVS_TRUE;
    let i = 0;
    let n = tvb_nlds;
    while i < n && i < TVB_LDS fuel TVB_LDS {
        let x = tvb_lds[i];
        let j = i + 1;
        while j < n && j < TVB_LDS fuel TVB_LDS {
            let y = tvb_lds[j];
            if tvt_op(x) == tvt_op(y) && tvt_v(x) == tvt_v(y) && !tvb_apart(tvt_a(x), tvt_a(y)) {
                let ea = tvb_eqlit(tvt_a(x), tvt_a(y));
                c = tvs_and(c, tvs_or(tvs_not(ea), tvb_eqlit(x, y)));
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return c;
}

// The value of blasted term t in the model of the last satisfiable solve.
@total fn tvb_value(t: u64) -> u64 {
    if t >= TVT_CAP || tvb_base[t] == 0 {
        return 0;
    }
    let v = 0;
    let i = 0;
    while i < 64 fuel 64 {
        if tvs_model(tvb_bit(t, i)) {
            v = v | (1 << i);
        }
        i = i + 1;
    }
    return v;
}

var tvb_conflicts: u64;
var tvb_nr: [u64; 4];
var tvb_nbf: u64;
// solver calls for the function being checked, and whether it ran out
const TVB_QMAX = 4000;
var tvb_nq: u64;
var tvb_over: u64;
// Is boolean term q satisfiable (with the loads consistent)? 1 yes (a
// model), 0 no (certified by the solver's checked proof), 2 unknown.
@total fn tvb_sat(q: u64, budget: u64) -> u64 {
    if tvt_isk(q) {
        return tvt_v(q) != 0;
    }
    // a function's work budget: past it every query is unknown
    let nq = tvb_nq;
    if nq >= TVB_QMAX {
        tvb_over = 1;
        return 2;
    }
    tvb_nq = nq + 1;
    if !tvb_blast(q) {
        tvb_nbf = wadd(tvb_nbf, 1);
        return 2;
    }
    let root = tvs_and(tvb_truth(q), tvb_ackermann());
    let r = tvs_solve(root, budget);
    tvb_conflicts = wadd(tvb_conflicts, tvs_n_conflicts);
    if r < 4 {
        tvb_nr[r] = wadd(tvb_nr[r], 1);
    }
    if r == 3 {
        return 2;
    }
    return r;
}
