// tempolang::prover (src/prover.rs) in tl0: Fourier-Motzkin infeasible()
// and prove_nonneg() over fixed tables, no heap. Build after rt.tl, u256.tl
// and num.tl. A linear form c + sum(a[i] * x_i) is a row of 49 I512 slots
// (c, then a[0..48]) in num.tl's pool: two tables of MAX_ROWS rows (the
// current rows and the next round's), and a scratch row. Each answer is
// "proved" (1) only when the Rust prover proves it too: the same variable
// choice, row order, integer tightening, duplicate dropping, overflow and
// MAX_ROWS cut-offs. Tested by tests/selfhost_prover.rs through
// src-tl/drivers/prover.tl.

const MAX_VARS = 48;
const MAX_ROWS = 4096;
const LW = 49;
const TABLE = 200704;
// The scratch row, after both tables.
const P_ROW = 401408;
const HS = 8192;
const HS_MASK = 8191;

// Duplicate filter for one round's new rows: row index + 1, 0 when empty.
var p_hs: [u64; HS];
// gcd operands and result, 128-bit as lo/hi.
var ga_lo: u64;
var ga_hi: u64;
var gb_lo: u64;
var gb_hi: u64;

// The first slot of row r of table t.
fn p_row(t: u64, r: u64) -> u64 {
    return t * TABLE + r * LW;
}

fn p_zero_row(b: u64) -> u64 {
    let e = 0;
    while e < LW fuel LW {
        i_zero(b + e);
        e = e + 1;
    }
    return 0;
}

fn p_copy_row(d: u64, a: u64) -> u64 {
    let e = 0;
    while e < LW fuel LW {
        i_copy(d + e, a + e);
        e = e + 1;
    }
    return 0;
}

fn p_is_constant(b: u64) -> u64 {
    let i = 0;
    while i < MAX_VARS fuel MAX_VARS {
        if !i_is_zero(b + 1 + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn p_shr_a() -> u64 {
    ga_lo = (ga_lo >> 1) | (ga_hi << 63);
    ga_hi = ga_hi >> 1;
    return 0;
}

fn p_shr_b() -> u64 {
    gb_lo = (gb_lo >> 1) | (gb_hi << 63);
    gb_hi = gb_hi >> 1;
    return 0;
}

// ga = gcd(ga, gb) for nonzero 128-bit ga, gb: Euclid when both fit a
// u64, else binary gcd.
fn p_gcd() -> u64 {
    if ga_hi == 0 && gb_hi == 0 {
        while gb_lo != 0 fuel 200 {
            let t = ga_lo % gb_lo;
            ga_lo = gb_lo;
            gb_lo = t;
        }
        return 0;
    }
    let shift = 0;
    while ((ga_lo | gb_lo) & 1) == 0 fuel 128 {
        p_shr_a();
        p_shr_b();
        shift = shift + 1;
    }
    while (ga_lo & 1) == 0 fuel 128 {
        p_shr_a();
    }
    while gb_lo != 0 || gb_hi != 0 fuel 1000 {
        while (gb_lo & 1) == 0 fuel 128 {
            p_shr_b();
        }
        if ga_hi > gb_hi || (ga_hi == gb_hi && ga_lo > gb_lo) {
            let t = ga_lo;
            ga_lo = gb_lo;
            gb_lo = t;
            t = ga_hi;
            ga_hi = gb_hi;
            gb_hi = t;
        }
        let lo = sub64(gb_lo, ga_lo, 0);
        gb_hi = sub64(gb_hi, ga_hi, u_carry);
        gb_lo = lo;
    }
    while shift > 0 fuel 128 {
        ga_hi = (ga_hi << 1) | (ga_lo >> 63);
        ga_lo = ga_lo << 1;
        shift = shift - 1;
    }
    return 0;
}

// tighten: divide row b by the gcd of its coefficients and floor the
// constant, when every coefficient fits an i128 and 1 < gcd < 2^64.
fn p_tighten(b: u64) -> u64 {
    ga_lo = 0;
    ga_hi = 0;
    let i = 0;
    while i < MAX_VARS fuel MAX_VARS {
        let s = b + 1 + i;
        if !i_fits128(s) {
            return 0;
        }
        let lo = w[s * 8];
        let hi = w[s * 8 + 1];
        if hi >> 63 {
            let nl = sub64(0, lo, 0);
            hi = sub64(0, hi, u_carry);
            lo = nl;
        }
        if lo != 0 || hi != 0 {
            if ga_lo == 0 && ga_hi == 0 {
                ga_lo = lo;
                ga_hi = hi;
            } else {
                gb_lo = lo;
                gb_hi = hi;
                p_gcd();
            }
        }
        i = i + 1;
    }
    if ga_hi != 0 || ga_lo <= 1 {
        return 0;
    }
    let g = ga_lo;
    i = 0;
    while i < MAX_VARS fuel MAX_VARS {
        i_div_floor(b + 1 + i, b + 1 + i, g);
        i = i + 1;
    }
    i_div_floor(b, b, g);
    return 1;
}

// P_ROW = p * -n.a[v] + n * p.a[v]; 1 on overflow.
fn p_combine(pb: u64, nb: u64, v: u64) -> u64 {
    if i_neg(I_T4, nb + 1 + v) {
        return 1;
    }
    let e = 0;
    while e < LW fuel LW {
        if i_mul(P_ROW + e, pb + e, I_T4) {
            return 1;
        }
        if i_mul(I_T5, nb + e, pb + 1 + v) {
            return 1;
        }
        if i_add(P_ROW + e, P_ROW + e, I_T5) {
            return 1;
        }
        e = e + 1;
    }
    return 0;
}

fn p_hash(b: u64) -> u64 {
    let h = 0;
    let j = 0;
    while j < LW * 8 fuel 392 {
        h = ((h << 5) | (h >> 59)) ^ w[b * 8 + j];
        j = j + 1;
    }
    return h & HS_MASK;
}

fn p_row_eq(a: u64, b: u64) -> u64 {
    let j = 0;
    while j < LW * 8 fuel 392 {
        if w[a * 8 + j] != w[b * 8 + j] {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Record P_ROW as row n of table t unless an equal new row is there:
// 1 if it is new (HashSet::insert).
fn p_insert(t: u64, n: u64) -> u64 {
    let h = p_hash(P_ROW);
    while p_hs[h] != 0 fuel HS {
        if p_row_eq(p_row(t, p_hs[h] - 1), P_ROW) {
            return 0;
        }
        h = (h + 1) & HS_MASK;
    }
    p_hs[h] = n + 1;
    return 1;
}

// 1 only if rows 0..n of table 0 (each "row >= 0") have no integer
// solution. The rows are consumed.
fn infeasible(n: u64) -> u64 {
    let k = 0;
    let r = 0;
    while r < n fuel MAX_ROWS {
        let b = p_row(0, r);
        p_tighten(b);
        if p_is_constant(b) {
            if i_is_neg(b) {
                return 1;
            }
        } else {
            if k != r {
                p_copy_row(p_row(0, k), b);
            }
            k = k + 1;
        }
        r = r + 1;
    }
    let cur = 0;
    let nr = k;
    let round = 0;
    while round < MAX_VARS fuel MAX_VARS {
        if nr == 0 {
            return 0;
        }
        // The variable whose elimination makes the fewest new rows.
        let best = MAX_VARS;
        let best_cost = U64_MAX;
        let v = 0;
        while v < MAX_VARS fuel MAX_VARS {
            let pos = 0;
            let neg = 0;
            r = 0;
            while r < nr fuel MAX_ROWS {
                let s = p_row(cur, r) + 1 + v;
                if i_is_neg(s) {
                    neg = neg + 1;
                } else if !i_is_zero(s) {
                    pos = pos + 1;
                }
                r = r + 1;
            }
            if pos + neg != 0 && pos * neg < best_cost {
                best_cost = pos * neg;
                best = v;
            }
            v = v + 1;
        }
        if best == MAX_VARS {
            return 0;
        }
        v = best;
        let nt = 1 - cur;
        let nn = 0;
        r = 0;
        while r < nr fuel MAX_ROWS {
            let b = p_row(cur, r);
            if i_is_zero(b + 1 + v) {
                p_copy_row(p_row(nt, nn), b);
                nn = nn + 1;
            }
            r = r + 1;
        }
        let i = 0;
        while i < HS fuel HS {
            p_hs[i] = 0;
            i = i + 1;
        }
        let p = 0;
        while p < nr fuel MAX_ROWS {
            let pb = p_row(cur, p);
            if i_is_pos(pb + 1 + v) {
                let q = 0;
                while q < nr fuel MAX_ROWS {
                    let nb = p_row(cur, q);
                    if i_is_neg(nb + 1 + v) {
                        if p_combine(pb, nb, v) {
                            return 0;
                        }
                        p_tighten(P_ROW);
                        if p_is_constant(P_ROW) {
                            if i_is_neg(P_ROW) {
                                return 1;
                            }
                        } else if p_insert(nt, nn) {
                            if nn >= MAX_ROWS {
                                return 0;
                            }
                            p_copy_row(p_row(nt, nn), P_ROW);
                            nn = nn + 1;
                        }
                    }
                    q = q + 1;
                }
            }
            p = p + 1;
        }
        cur = nt;
        nr = nn;
        round = round + 1;
    }
    return 0;
}

// 1 only if facts (rows 0..n of table 0) imply goal >= 0, the goal being
// row n: adds -goal - 1 >= 0 and asks infeasible. n < MAX_ROWS.
fn prove_nonneg(n: u64) -> u64 {
    let g = p_row(0, n);
    let e = 0;
    while e < LW fuel LW {
        if i_neg(g + e, g + e) {
            return 0;
        }
        e = e + 1;
    }
    i_minus_one(I_T4);
    if i_add(g, g, I_T4) {
        return 0;
    }
    return infeasible(n + 1);
}
