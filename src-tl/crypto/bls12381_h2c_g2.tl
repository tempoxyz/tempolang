// BLS12-381 hash_to_G2 (RFC 9380, suite BLS12381G2_XMD:SHA-256_SSWU_RO_)
// and the G1/G2 helpers EIP-2537 needs, in tl0.
//
// Build after bls12381_h2c_g2_consts.tl and every other bls12381_*.tl file
// (it uses h2c's expand_message_xmd and field reduction); call h2g_init()
// after h2c_init(). Inputs are public (precompile arguments, messages), so
// this file branches; it calls the ct_ field and group code.
//
//   h2g_map(d, u)                  u Fp2 at u, u+1 (Montgomery) -> affine E2
//       point (SSWU on E2': y^2 = x^3 + 240i x + 1012(1+i), then the
//       3-isogeny; not cofactor-cleared) at d..d+3
//   h2g_clear(d, p)                d = h_eff p (projective, 6 slots) by
//       Budroni-Pintore with psi (RFC 9380 G.3); d may alias p
//   hash_to_g2(d, msg, mlen, dst, dlen)   affine H(m) at d..d+3; returns 1
//       if the result is infinity (negligible probability)
//   g2_psi(d, p)                   the untwist-Frobenius-twist endomorphism
//   g1_in_g1(p) / g2_in_g2(p)      subgroup tests by endomorphism (Scott,
//       "A note on group membership tests for G1, G2 and GT", 2021):
//       phi(P) == -x^2 P on G1, psi(P) == x P on G2 (p projective)
//   g2_mul_u64_pub(d, p, k)        d = k p for a public 64-bit k
//
// Slots: constants at H2G_K (47), temps H2G_T..H2G_T+59, points
// H2G_P..H2G_P+59 (all inside 3720..3899, owned by this file).

const H2G_K = 3720;
const H2G_T = 3770;
const H2G_P = 3840;
const H2G_ABSX = 0xd201000000010000;

var h2g_ready: u64;

fn h2g_init() -> u64 {
    let i = 0;
    while i < H2K_COUNT fuel 64 {
        let d = H2G_K + i;
        fp_zero_raw(d);
        let j = 0;
        while j < 96 fuel 96 {
            fp_push_hex(d, hexval(h2g_khex[i * 96 + j]));
            j = j + 1;
        }
        ct_fp_to_mont(d, d);
        i = i + 1;
    }
    h2g_ready = 1;
    return 0;
}

// sgn0 of an Fp2 slot pair (RFC 9380 4.1).
fn fp2_sgn0(a: u64) -> u64 {
    let s0 = fp_sgn0(a);
    let z0 = ct_fp_is_zero(a);
    let s1 = fp_sgn0(a + 1);
    return s0 | (z0 & s1);
}

// d = x^3 + A' x + B' on E2' (d may not alias x).
fn h2g_gx(d: u64, x: u64) -> u64 {
    ct_fp2_sqr(d, x);
    ct_fp2_add(d, d, H2G_K + H2K_A);
    ct_fp2_mul(d, d, x);
    ct_fp2_add(d, d, H2G_K + H2K_B);
    return 0;
}

// Horner over the 4 Fp2 coefficients at H2G_K + base (ascending degree).
fn h2g_poly(d: u64, base: u64, x: u64) -> u64 {
    ct_fp2_copy(d, H2G_K + base + 6);
    let i = 3;
    while i > 0 fuel 3 {
        i = i - 1;
        ct_fp2_mul(d, d, x);
        ct_fp2_add(d, d, H2G_K + base + 2 * i);
    }
    return 0;
}

fn h2g_map(d: u64, u: u64) -> u64 {
    let tv1 = H2G_T;
    let zu2 = H2G_T + 2;
    let x1 = H2G_T + 4;
    let gx = H2G_T + 6;
    let y = H2G_T + 8;
    let x = H2G_T + 10;
    let t = H2G_T + 12;
    ct_fp2_sqr(zu2, u);
    ct_fp2_mul(zu2, zu2, H2G_K + H2K_Z);
    ct_fp2_add(tv1, zu2, S_ONE2);
    ct_fp2_mul(tv1, tv1, zu2);
    if ct_fp2_eq(tv1, S_ZERO2) == 1 {
        ct_fp2_copy(x1, H2G_K + H2K_BZA);
    } else {
        ct_fp2_inv(tv1, tv1);
        ct_fp2_add(tv1, tv1, S_ONE2);
        ct_fp2_mul(x1, H2G_K + H2K_MBA, tv1);
    }
    h2g_gx(gx, x1);
    if fp2_sqrt(y, gx) == 1 {
        ct_fp2_copy(x, x1);
    } else {
        ct_fp2_mul(x, zu2, x1);
        h2g_gx(gx, x);
        fp2_sqrt(y, gx);
    }
    if fp2_sgn0(u) != fp2_sgn0(y) {
        ct_fp2_neg(y, y);
    }
    let xn = H2G_T + 14;
    let xd = H2G_T + 16;
    let yn = H2G_T + 18;
    let yd = H2G_T + 20;
    h2g_poly(xn, H2K_XN0, x);
    h2g_poly(xd, H2K_XD0, x);
    h2g_poly(yn, H2K_YN0, x);
    h2g_poly(yd, H2K_YD0, x);
    ct_fp2_mul(t, xd, yd);
    ct_fp2_inv(t, t);
    ct_fp2_mul(xn, xn, yd);
    ct_fp2_mul(d, xn, t);
    ct_fp2_mul(yn, yn, xd);
    ct_fp2_mul(yn, yn, y);
    ct_fp2_mul(d + 2, yn, t);
    return 0;
}

// d = psi(p), projective: (c1 conj(X), c2 conj(Y), conj(Z)); d may alias p.
fn g2_psi(d: u64, p: u64) -> u64 {
    ct_fp2_conj(d, p);
    ct_fp2_mul(d, d, H2G_K + H2K_PSIX);
    ct_fp2_conj(d + 2, p + 2);
    ct_fp2_mul(d + 2, d + 2, H2G_K + H2K_PSIY);
    ct_fp2_conj(d + 4, p + 4);
    return 0;
}

// d = k p (projective, 6 slots) for a public 64-bit k; d may alias p.
fn g2_mul_u64_pub(d: u64, p: u64, k: u64) -> u64 {
    let acc = H2G_P + 48;
    let b = H2G_P + 54;
    ct_g2_copy(b, p);
    ct_g2_set_inf(acc);
    let i = 64;
    while i > 0 fuel 64 {
        i = i - 1;
        ct_g2_dbl(acc, acc);
        if ((k >> i) & 1) == 1 {
            ct_g2_add(acc, acc, b);
        }
    }
    ct_g2_copy(d, acc);
    return 0;
}

// d = x p with x = -0xd201000000010000 (the BLS parameter).
fn g2_mul_x(d: u64, p: u64) -> u64 {
    g2_mul_u64_pub(d, p, H2G_ABSX);
    ct_g2_neg(d, d);
    return 0;
}

// h_eff p = [x^2 - x - 1] p + [x - 1] psi(p) + psi^2(2 p) (RFC 9380 G.3).
fn h2g_clear(d: u64, p: u64) -> u64 {
    let t1 = H2G_P;
    let t2 = H2G_P + 6;
    let t3 = H2G_P + 12;
    let pp = H2G_P + 18;
    ct_g2_copy(pp, p);
    g2_mul_x(t1, pp);
    g2_psi(t2, pp);
    ct_g2_dbl(t3, pp);
    g2_psi(t3, t3);
    g2_psi(t3, t3);
    ct_g2_neg(t2, t2);
    ct_g2_add(t3, t3, t2);
    ct_g2_neg(t2, t2);
    ct_g2_add(t2, t1, t2);
    g2_mul_x(t2, t2);
    ct_g2_add(t3, t3, t2);
    ct_g2_neg(t1, t1);
    ct_g2_add(t3, t3, t1);
    ct_g2_neg(pp, pp);
    ct_g2_add(d, t3, pp);
    return 0;
}

// Projective equality (either may be infinity).
fn g1_proj_eq(a: u64, b: u64) -> u64 {
    let t = H2G_T + 30;
    ct_fp_mul(t, a, b + 2);
    ct_fp_mul(t + 1, b, a + 2);
    if ct_fp_eq(t, t + 1) == 0 {
        return 0;
    }
    ct_fp_mul(t, a + 1, b + 2);
    ct_fp_mul(t + 1, b + 1, a + 2);
    return ct_fp_eq(t, t + 1);
}

fn g2_proj_eq(a: u64, b: u64) -> u64 {
    let t = H2G_T + 32;
    ct_fp2_mul(t, a, b + 4);
    ct_fp2_mul(t + 2, b, a + 4);
    if ct_fp2_eq(t, t + 2) == 0 {
        return 0;
    }
    ct_fp2_mul(t, a + 2, b + 4);
    ct_fp2_mul(t + 2, b + 2, a + 4);
    return ct_fp2_eq(t, t + 2);
}

// 1 if the on-curve projective G1 point p is in G1: phi(p) == -x^2 p.
fn g1_in_g1(p: u64) -> u64 {
    let q = H2G_P + 24;
    let f = H2G_P + 27;
    g1_mul_u64_pub(q, p, H2G_ABSX);
    g1_mul_u64_pub(q, q, H2G_ABSX);
    ct_g1_neg(q, q);
    ct_fp_mul(f, p, H2G_K + H2K_BETA);
    ct_fp_copy(f + 1, p + 1);
    ct_fp_copy(f + 2, p + 2);
    return g1_proj_eq(f, q);
}

// 1 if the on-curve projective G2 point p is in G2: psi(p) == x p.
fn g2_in_g2(p: u64) -> u64 {
    let q = H2G_P + 24;
    let f = H2G_P + 30;
    g2_mul_x(q, p);
    g2_psi(f, p);
    return g2_proj_eq(f, q);
}

fn hash_to_g2(d: u64, msg: u64, mlen: u64, dst: u64, dlen: u64) -> u64 {
    let ub = h2c_buf + 256;
    let u = H2G_T + 40;
    let q = H2G_P + 36;
    expand_message_xmd(msg, mlen, dst, dlen, 256, ub);
    h2c_field_from_uniform(u, ub);
    h2c_field_from_uniform(u + 2, ub + 128);
    h2g_map(H2G_T + 44, u);
    ct_g2_from_affine(q, H2G_T + 44);
    h2g_map(H2G_T + 44, u + 2);
    ct_g2_from_affine(q + 6, H2G_T + 44);
    ct_g2_add(q, q, q + 6);
    h2g_clear(q, q);
    return ct_g2_to_affine(d, q);
}

