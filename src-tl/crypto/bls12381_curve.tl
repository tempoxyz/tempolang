// BLS12-381 groups in tl0 (once generated from a template, now maintained as
// source: G1 and G2 have the same shape over Fp and Fp2).
//   G1: y^2 = x^3 + 4 over Fp; G2: y^2 = x^3 + 4(u + 1) over Fp2 (M-twist).

const T_G1 = 288;
const T_G1M = 300;
const T_G2 = 320;
const T_G2M = 340;
const S_ZERO2 = 104;
const S_ONE2 = 106;

// ct-public: d a
fn ct_g1_mulb3(d: u64, a: u64) -> u64 {
    ct_fp_mul(d, a, S_B31M);
    return 0;
}

// ct-public: d a
fn ct_g2_mulb3(d: u64, a: u64) -> u64 {
    ct_fp2_mulfp(d, a, S_B31M);
    ct_fp2_mulxi(d, d);
    return 0;
}

fn curve_init() -> u64 {
    bj_init();
    ct_fp_copy(S_ZERO2, S_ZERO);
    ct_fp_copy(S_ZERO2 + 1, S_ZERO);
    ct_fp_copy(S_ONE2, S_ONE);
    ct_fp_copy(S_ONE2 + 1, S_ZERO);
    return 0;
}

// Subgroup-check temps.
const T_SG = 6560;

// ---- g1: points over fp in homogeneous projective (X:Y:Z), at slot s:
// X = s, Y = s+1, Z = s+2*1; infinity is (0:1:0). Complete addition and
// doubling for a = 0 (Renes-Costello-Batina 2016, algorithms 7 and 9), so
// the ladder has no exceptional cases.

// ct-public: d s
fn ct_g1_copy(d: u64, s: u64) -> u64 {
    ct_fp_copy(d, s);
    ct_fp_copy(d + 1, s + 1);
    ct_fp_copy(d + 2 * 1, s + 2 * 1);
    return 0;
}

// ct-public: d
fn ct_g1_set_inf(d: u64) -> u64 {
    ct_fp_copy(d, S_ZERO);
    ct_fp_copy(d + 1, S_ONE);
    ct_fp_copy(d + 2 * 1, S_ZERO);
    return 0;
}

// ct-public: d a
fn ct_g1_from_affine(d: u64, a: u64) -> u64 {
    ct_fp_copy(d, a);
    ct_fp_copy(d + 1, a + 1);
    ct_fp_copy(d + 2 * 1, S_ONE);
    return 0;
}

// ct-public: d a b
fn ct_g1_select(d: u64, bit: u64, a: u64, b: u64) -> u64 {
    ct_fp_select(d, bit, a, b);
    ct_fp_select(d + 1, bit, a + 1, b + 1);
    ct_fp_select(d + 2 * 1, bit, a + 2 * 1, b + 2 * 1);
    return 0;
}

// ct-public: d a
fn ct_g1_neg(d: u64, a: u64) -> u64 {
    ct_fp_copy(d, a);
    ct_fp_neg(d + 1, a + 1);
    ct_fp_copy(d + 2 * 1, a + 2 * 1);
    return 0;
}

// ct-public: d p q
fn ct_g1_add_tl(d: u64, p: u64, q: u64) -> u64 {
    let x1 = p;
    let y1 = p + 1;
    let z1 = p + 2 * 1;
    let x2 = q;
    let y2 = q + 1;
    let z2 = q + 2 * 1;
    let t0 = T_G1;
    let t1 = T_G1 + 1;
    let t2 = T_G1 + 2 * 1;
    let t3 = T_G1 + 3 * 1;
    let t4 = T_G1 + 4 * 1;
    let x3 = T_G1 + 5 * 1;
    let y3 = T_G1 + 6 * 1;
    let z3 = T_G1 + 7 * 1;
    ct_fp_mul(t0, x1, x2);
    ct_fp_mul(t1, y1, y2);
    ct_fp_mul(t2, z1, z2);
    ct_fp_add(t3, x1, y1);
    ct_fp_add(t4, x2, y2);
    ct_fp_mul(t3, t3, t4);
    ct_fp_add(t4, t0, t1);
    ct_fp_sub(t3, t3, t4);
    ct_fp_add(t4, y1, z1);
    ct_fp_add(x3, y2, z2);
    ct_fp_mul(t4, t4, x3);
    ct_fp_add(x3, t1, t2);
    ct_fp_sub(t4, t4, x3);
    ct_fp_add(x3, x1, z1);
    ct_fp_add(y3, x2, z2);
    ct_fp_mul(x3, x3, y3);
    ct_fp_add(y3, t0, t2);
    ct_fp_sub(y3, x3, y3);
    ct_fp_add(x3, t0, t0);
    ct_fp_add(t0, x3, t0);
    ct_g1_mulb3(t2, t2);
    ct_fp_add(z3, t1, t2);
    ct_fp_sub(t1, t1, t2);
    ct_g1_mulb3(y3, y3);
    ct_fp_mul(x3, t4, y3);
    ct_fp_mul(t2, t3, t1);
    ct_fp_sub(x3, t2, x3);
    ct_fp_mul(y3, y3, t0);
    ct_fp_mul(t1, t1, z3);
    ct_fp_add(y3, t1, y3);
    ct_fp_mul(t0, t0, t3);
    ct_fp_mul(z3, z3, t4);
    ct_fp_add(z3, z3, t0);
    ct_g1_copy(d, x3);
    return 0;
}

// ct-public: d p
fn ct_g1_dbl_tl(d: u64, p: u64) -> u64 {
    let x = p;
    let y = p + 1;
    let z = p + 2 * 1;
    let t0 = T_G1;
    let t1 = T_G1 + 1;
    let t2 = T_G1 + 2 * 1;
    let x3 = T_G1 + 5 * 1;
    let y3 = T_G1 + 6 * 1;
    let z3 = T_G1 + 7 * 1;
    ct_fp_sqr(t0, y);
    ct_fp_add(z3, t0, t0);
    ct_fp_add(z3, z3, z3);
    ct_fp_add(z3, z3, z3);
    ct_fp_mul(t1, y, z);
    ct_fp_sqr(t2, z);
    ct_g1_mulb3(t2, t2);
    ct_fp_mul(x3, t2, z3);
    ct_fp_add(y3, t0, t2);
    ct_fp_mul(z3, t1, z3);
    ct_fp_add(t1, t2, t2);
    ct_fp_add(t2, t1, t2);
    ct_fp_sub(t0, t0, t2);
    ct_fp_mul(y3, t0, y3);
    ct_fp_add(y3, x3, y3);
    ct_fp_mul(t1, x, y);
    ct_fp_mul(x3, t0, t1);
    ct_fp_add(x3, x3, x3);
    ct_g1_copy(d, x3);
    return 0;
}

// d = k * p, k a raw scalar slot (low 256 bits scanned), double and add
// always with a mask select: the same operations for every k.
// ct-public: d p k
fn ct_g1_mul(d: u64, p: u64, k: u64) -> u64 {
    let acc = T_G1M;
    let tmp = T_G1M + 3 * 1;
    ct_g1_set_inf(acc);
    let i = 0;
    while i < 4 fuel 4 {
        let w = fe[k * NL + 3 - i];
        let j = 0;
        while j < 64 fuel 64 {
            ct_g1_dbl(acc, acc);
            ct_g1_add(tmp, acc, p);
            ct_g1_select(acc, (w >> (63 - j)) & 1, tmp, acc);
            j = j + 1;
        }
        i = i + 1;
    }
    ct_g1_copy(d, acc);
    return 0;
}

// Affine (x, y) of p into d, d+1; returns 1 if p is infinity (then d = 0).
// ct-public: d p
fn ct_g1_to_affine(d: u64, p: u64) -> u64 {
    let zi = T_G1M + 6 * 1;
    let inf = ct_fp_eq(p + 2 * 1, S_ZERO);
    ct_fp_inv(zi, p + 2 * 1);
    ct_fp_mul(d, p, zi);
    ct_fp_mul(d + 1, p + 1, zi);
    return inf;
}

fn g1_is_inf(p: u64) -> u64 {
    return ct_fp_eq(p + 2 * 1, S_ZERO);
}

// 1 if affine (x, y) at a satisfies y^2 = x^3 + b.
fn g1_on_curve(a: u64) -> u64 {
    let t = T_G1M + 7 * 1;
    let u = T_G1M + 8 * 1;
    ct_fp_sqr(t, a);
    ct_fp_mul(t, t, a);
    ct_fp_add(t, t, S_B1M);
    ct_fp_sqr(u, a + 1);
    return ct_fp_eq(t, u);
}

// d = |x| p, |x| = 0xd201000000010000 (public; branches on its bits).
// d must not alias p.
fn g1_mul_absx(d: u64, p: u64) -> u64 {
    ct_g1_copy(d, p);
    let k = 63;
    while k > 0 fuel 63 {
        k = k - 1;
        ct_g1_dbl(d, d);
        if ((BLS_ABSX >> k) & 1) == 1 {
            ct_g1_add(d, d, p);
        }
    }
    return 0;
}

// 1 if the projective point p is in the order-r subgroup, by the
// endomorphism test (Bowe: sigma(p) = -x^2 p, sigma(x, y) = (beta x, y)) instead of r * p = O.
fn g1_in_subgroup(p: u64) -> u64 {
    let t = T_SG + 0;
    let u = t + 3 * 1;
    let w = u + 3 * 1;
    g1_mul_absx(u, p);
    g1_mul_absx(t, u);
    ct_g1_copy(u, t);
    ct_fp_mul(w, p, S_BETA);
    ct_fp_copy(w + 1, p + 1);
    ct_fp_copy(w + 2, p + 2);
    ct_g1_add(w, w, u);
    return g1_is_inf(w);
}


// ---- g2: points over fp2 in homogeneous projective (X:Y:Z), at slot s:
// X = s, Y = s+2, Z = s+2*2; infinity is (0:1:0). Complete addition and
// doubling for a = 0 (Renes-Costello-Batina 2016, algorithms 7 and 9), so
// the ladder has no exceptional cases.

// ct-public: d s
fn ct_g2_copy(d: u64, s: u64) -> u64 {
    ct_fp2_copy(d, s);
    ct_fp2_copy(d + 2, s + 2);
    ct_fp2_copy(d + 2 * 2, s + 2 * 2);
    return 0;
}

// ct-public: d
fn ct_g2_set_inf(d: u64) -> u64 {
    ct_fp2_copy(d, S_ZERO2);
    ct_fp2_copy(d + 2, S_ONE2);
    ct_fp2_copy(d + 2 * 2, S_ZERO2);
    return 0;
}

// ct-public: d a
fn ct_g2_from_affine(d: u64, a: u64) -> u64 {
    ct_fp2_copy(d, a);
    ct_fp2_copy(d + 2, a + 2);
    ct_fp2_copy(d + 2 * 2, S_ONE2);
    return 0;
}

// ct-public: d a b
fn ct_g2_select(d: u64, bit: u64, a: u64, b: u64) -> u64 {
    ct_fp2_select(d, bit, a, b);
    ct_fp2_select(d + 2, bit, a + 2, b + 2);
    ct_fp2_select(d + 2 * 2, bit, a + 2 * 2, b + 2 * 2);
    return 0;
}

// ct-public: d a
fn ct_g2_neg(d: u64, a: u64) -> u64 {
    ct_fp2_copy(d, a);
    ct_fp2_neg(d + 2, a + 2);
    ct_fp2_copy(d + 2 * 2, a + 2 * 2);
    return 0;
}

// ct-public: d p q
fn ct_g2_add_tl(d: u64, p: u64, q: u64) -> u64 {
    let x1 = p;
    let y1 = p + 2;
    let z1 = p + 2 * 2;
    let x2 = q;
    let y2 = q + 2;
    let z2 = q + 2 * 2;
    let t0 = T_G2;
    let t1 = T_G2 + 2;
    let t2 = T_G2 + 2 * 2;
    let t3 = T_G2 + 3 * 2;
    let t4 = T_G2 + 4 * 2;
    let x3 = T_G2 + 5 * 2;
    let y3 = T_G2 + 6 * 2;
    let z3 = T_G2 + 7 * 2;
    ct_fp2_mul(t0, x1, x2);
    ct_fp2_mul(t1, y1, y2);
    ct_fp2_mul(t2, z1, z2);
    ct_fp2_add(t3, x1, y1);
    ct_fp2_add(t4, x2, y2);
    ct_fp2_mul(t3, t3, t4);
    ct_fp2_add(t4, t0, t1);
    ct_fp2_sub(t3, t3, t4);
    ct_fp2_add(t4, y1, z1);
    ct_fp2_add(x3, y2, z2);
    ct_fp2_mul(t4, t4, x3);
    ct_fp2_add(x3, t1, t2);
    ct_fp2_sub(t4, t4, x3);
    ct_fp2_add(x3, x1, z1);
    ct_fp2_add(y3, x2, z2);
    ct_fp2_mul(x3, x3, y3);
    ct_fp2_add(y3, t0, t2);
    ct_fp2_sub(y3, x3, y3);
    ct_fp2_add(x3, t0, t0);
    ct_fp2_add(t0, x3, t0);
    ct_g2_mulb3(t2, t2);
    ct_fp2_add(z3, t1, t2);
    ct_fp2_sub(t1, t1, t2);
    ct_g2_mulb3(y3, y3);
    ct_fp2_mul(x3, t4, y3);
    ct_fp2_mul(t2, t3, t1);
    ct_fp2_sub(x3, t2, x3);
    ct_fp2_mul(y3, y3, t0);
    ct_fp2_mul(t1, t1, z3);
    ct_fp2_add(y3, t1, y3);
    ct_fp2_mul(t0, t0, t3);
    ct_fp2_mul(z3, z3, t4);
    ct_fp2_add(z3, z3, t0);
    ct_g2_copy(d, x3);
    return 0;
}

// ct-public: d p
fn ct_g2_dbl_tl(d: u64, p: u64) -> u64 {
    let x = p;
    let y = p + 2;
    let z = p + 2 * 2;
    let t0 = T_G2;
    let t1 = T_G2 + 2;
    let t2 = T_G2 + 2 * 2;
    let x3 = T_G2 + 5 * 2;
    let y3 = T_G2 + 6 * 2;
    let z3 = T_G2 + 7 * 2;
    ct_fp2_sqr(t0, y);
    ct_fp2_add(z3, t0, t0);
    ct_fp2_add(z3, z3, z3);
    ct_fp2_add(z3, z3, z3);
    ct_fp2_mul(t1, y, z);
    ct_fp2_sqr(t2, z);
    ct_g2_mulb3(t2, t2);
    ct_fp2_mul(x3, t2, z3);
    ct_fp2_add(y3, t0, t2);
    ct_fp2_mul(z3, t1, z3);
    ct_fp2_add(t1, t2, t2);
    ct_fp2_add(t2, t1, t2);
    ct_fp2_sub(t0, t0, t2);
    ct_fp2_mul(y3, t0, y3);
    ct_fp2_add(y3, x3, y3);
    ct_fp2_mul(t1, x, y);
    ct_fp2_mul(x3, t0, t1);
    ct_fp2_add(x3, x3, x3);
    ct_g2_copy(d, x3);
    return 0;
}

// d = k * p, k a raw scalar slot (low 256 bits scanned), double and add
// always with a mask select: the same operations for every k.
// ct-public: d p k
fn ct_g2_mul(d: u64, p: u64, k: u64) -> u64 {
    let acc = T_G2M;
    let tmp = T_G2M + 3 * 2;
    ct_g2_set_inf(acc);
    let i = 0;
    while i < 4 fuel 4 {
        let w = fe[k * NL + 3 - i];
        let j = 0;
        while j < 64 fuel 64 {
            ct_g2_dbl(acc, acc);
            ct_g2_add(tmp, acc, p);
            ct_g2_select(acc, (w >> (63 - j)) & 1, tmp, acc);
            j = j + 1;
        }
        i = i + 1;
    }
    ct_g2_copy(d, acc);
    return 0;
}

// Affine (x, y) of p into d, d+2; returns 1 if p is infinity (then d = 0).
// ct-public: d p
fn ct_g2_to_affine(d: u64, p: u64) -> u64 {
    let zi = T_G2M + 6 * 2;
    let inf = ct_fp2_eq(p + 2 * 2, S_ZERO2);
    ct_fp2_inv(zi, p + 2 * 2);
    ct_fp2_mul(d, p, zi);
    ct_fp2_mul(d + 2, p + 2, zi);
    return inf;
}

fn g2_is_inf(p: u64) -> u64 {
    return ct_fp2_eq(p + 2 * 2, S_ZERO2);
}

// 1 if affine (x, y) at a satisfies y^2 = x^3 + b.
fn g2_on_curve(a: u64) -> u64 {
    let t = T_G2M + 7 * 2;
    let u = T_G2M + 8 * 2;
    ct_fp2_sqr(t, a);
    ct_fp2_mul(t, t, a);
    ct_fp2_add(t, t, S_B2M);
    ct_fp2_sqr(u, a + 2);
    return ct_fp2_eq(t, u);
}

// d = |x| p, |x| = 0xd201000000010000 (public; branches on its bits).
// d must not alias p.
fn g2_mul_absx(d: u64, p: u64) -> u64 {
    ct_g2_copy(d, p);
    let k = 63;
    while k > 0 fuel 63 {
        k = k - 1;
        ct_g2_dbl(d, d);
        if ((BLS_ABSX >> k) & 1) == 1 {
            ct_g2_add(d, d, p);
        }
    }
    return 0;
}

// 1 if the projective point p is in the order-r subgroup, by the
// endomorphism test (Scott: psi(p) = x p = -|x| p) instead of r * p = O.
fn g2_in_subgroup(p: u64) -> u64 {
    let t = T_SG + 10;
    let u = t + 3 * 2;
    let w = u + 3 * 2;
    g2_mul_absx(u, p);
    ct_fp2_conj(w, p);
    ct_fp2_mul(w, w, S_PSIX);
    ct_fp2_conj(w + 2, p + 2);
    ct_fp2_mul(w + 2, w + 2, S_PSIY);
    ct_fp2_conj(w + 4, p + 4);
    ct_g2_add(w, w, u);
    return g2_is_inf(w);
}


// x^2 = 0xac45a4010001a402_0000000100000000 (128 bits), for the G1 subgroup
// check by the endomorphism (sigma(a) = -x^2 a).
const G1_X2H = 0xac45a4010001a402;
const G1_X2L = 0x0000000100000000;

// g1_mul_x2_jac's tl0 body (bls12381_jit.tl dispatches): x^2 a in Jacobian
// coordinates by one double-and-add chain over x^2 adding a in mixed form.
// Doubling has no exceptional case (G1's curve has no point of order 2);
// an addition acc + a is exceptional only when acc = k a = +-a or infinity
// for some 1 < k < 2^128, which no point of order r allows; such an a gives
// 0. Temps t..t+6.
fn g1_mul_x2_jac_tl(d: u64, a: u64, t: u64) -> u64 {
    let x = d;
    let y = d + 1;
    let z = d + 2;
    let t0 = t;
    let t1 = t + 1;
    let t2 = t + 2;
    let t3 = t + 3;
    let t4 = t + 4;
    let t5 = t + 5;
    let t6 = t + 6;
    let ok = 1;
    ct_fp_copy(x, a);
    ct_fp_copy(y, a + 1);
    ct_fp_copy(z, S_ONE);
    let i = 127;
    while i > 0 fuel 127 {
        i = i - 1;
        // dbl-2009-l: 2M + 5S
        ct_fp_mul(t5, y, z);
        ct_fp_add(z, t5, t5);
        ct_fp_sqr(t0, x);
        ct_fp_sqr(t1, y);
        ct_fp_sqr(t2, t1);
        ct_fp_add(t3, x, t1);
        ct_fp_sqr(t3, t3);
        ct_fp_sub(t3, t3, t0);
        ct_fp_sub(t3, t3, t2);
        ct_fp_add(t3, t3, t3);
        ct_fp_add(t4, t0, t0);
        ct_fp_add(t4, t4, t0);
        ct_fp_sqr(t5, t4);
        ct_fp_sub(x, t5, t3);
        ct_fp_sub(x, x, t3);
        ct_fp_sub(t3, t3, x);
        ct_fp_mul(y, t4, t3);
        ct_fp_add(t2, t2, t2);
        ct_fp_add(t2, t2, t2);
        ct_fp_add(t2, t2, t2);
        ct_fp_sub(y, y, t2);
        let bit = 0;
        if i >= 64 {
            bit = (G1_X2H >> (i - 64)) & 1;
        } else {
            bit = (G1_X2L >> i) & 1;
        }
        if bit == 1 {
            // madd-2007-bl: 7M + 4S
            ct_fp_sqr(t0, z);
            ct_fp_mul(t1, a, t0);
            ct_fp_mul(t2, a + 1, z);
            ct_fp_mul(t2, t2, t0);
            ct_fp_sub(t1, t1, x);
            if ct_fp_is_zero(t1) == 1 {
                ok = 0;
            }
            ct_fp_sqr(t3, t1);
            ct_fp_add(t4, t3, t3);
            ct_fp_add(t4, t4, t4);
            ct_fp_mul(t5, t1, t4);
            ct_fp_sub(t2, t2, y);
            ct_fp_add(t2, t2, t2);
            ct_fp_mul(t6, x, t4);
            ct_fp_add(z, z, t1);
            ct_fp_sqr(z, z);
            ct_fp_sub(z, z, t0);
            ct_fp_sub(z, z, t3);
            ct_fp_sqr(x, t2);
            ct_fp_sub(x, x, t5);
            ct_fp_sub(x, x, t6);
            ct_fp_sub(x, x, t6);
            ct_fp_sub(t6, t6, x);
            ct_fp_mul(t6, t2, t6);
            ct_fp_mul(t5, y, t5);
            ct_fp_add(t5, t5, t5);
            ct_fp_sub(y, t6, t5);
        }
    }
    return ok;
}

