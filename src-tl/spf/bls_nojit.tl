// SPF core: src-tl/crypto/bls12381_jit.tl's names without generated code
// (docs/ARCHITECTURE.md, Zone SPF: no mmap, no mprotect, no call2). Listed in
// src-tl/spf/build.d in place of bls12381_jit.tl: bj_init leaves bj_on 0 and
// each dispatching function runs its tl0 body, as bls12381_jit.tl does on a
// CPU without BMI2 / ADX.

var bj_on: u64;

fn bj_init() -> u64 {
    return 0;
}

@slots(fe, d, a, b)
@total
@pre(d < NSLOT && a < NSLOT && b < NSLOT)
fn ct_fp_mul(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp_mul_tl(d, a, b);
}

@slots(fe, d, a)
@total
@pre(d < NSLOT && a < NSLOT)
fn ct_fp_sqr(d: u64, a: u64) -> u64 {
    return ct_fp_sqr_tl(d, a);
}

@slots(fe, d, a, b, c, e)
@total
@pre(d < NSLOT && a < NSLOT && b < NSLOT && c < NSLOT && e < NSLOT)
fn ct_fp_mul2(d: u64, a: u64, b: u64, c: u64, e: u64) -> u64 {
    return ct_fp_mul2_tl(d, a, b, c, e);
}

@slots(fe, d, a, b)
@total
@pre(d < NSLOT && a < NSLOT && b < NSLOT)
fn ct_fp_add(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp_add_tl(d, a, b);
}

@slots(fe, d, a, b)
@total
@pre(d < NSLOT && a < NSLOT && b < NSLOT)
fn ct_fp_sub(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp_sub_tl(d, a, b);
}

@slots(fe, d, a, b)
@total
@pre(d < NSLOT && a < NSLOT && b < NSLOT)
fn ct_fp_addnr(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp_addnr_tl(d, a, b);
}

@slots(fe, d, a, b)
@total
@pre(d < BFP_NS2 && a < BFP_NS2 && b < BFP_NS2)
fn ct_fp2_mul(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp2_mul_tl(d, a, b);
}

@slots(fe, d, a)
@total
@pre(d < BFP_NS2 && a < BFP_NS2)
fn ct_fp2_sqr(d: u64, a: u64) -> u64 {
    return ct_fp2_sqr_tl(d, a);
}

@slots(fe, d, a, b)
@total
@pre(d < BFP_NS6 && a < BFP_NS6 && b < BFP_NS6)
fn ct_fp6_mul(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp6_mul_tl(d, a, b);
}

@slots(fe, d, a, b)
@total
@pre(d < BFP_NS12 && a < BFP_NS12 && b < BFP_NS12)
fn ct_fp12_mul(d: u64, a: u64, b: u64) -> u64 {
    return ct_fp12_mul_tl(d, a, b);
}

@slots(fe, d, a)
@total
@pre(d < BFP_NS12 && a < BFP_NS12)
fn ct_fp12_sqr(d: u64, a: u64) -> u64 {
    return ct_fp12_sqr_tl(d, a);
}

@slots(fe, d, p, q)
@total
@pre(d < BFP_NS3 && p < BFP_NS3 && q < BFP_NS3)
fn ct_g1_add(d: u64, p: u64, q: u64) -> u64 {
    return ct_g1_add_tl(d, p, q);
}

@slots(fe, d, p)
@total
@pre(d < BFP_NS3 && p < BFP_NS3)
fn ct_g1_dbl(d: u64, p: u64) -> u64 {
    return ct_g1_dbl_tl(d, p);
}

@slots(fe, d, p, q)
@total
@pre(d < BFP_NS6 && p < BFP_NS6 && q < BFP_NS6)
fn ct_g2_add(d: u64, p: u64, q: u64) -> u64 {
    return ct_g2_add_tl(d, p, q);
}

@slots(fe, d, p)
@total
@pre(d < BFP_NS6 && p < BFP_NS6)
fn ct_g2_dbl(d: u64, p: u64) -> u64 {
    return ct_g2_dbl_tl(d, p);
}

@slots(fe, d, a)
@total
@pre(d < NSLOT && a < NSLOT)
fn ct_fp_inv(d: u64, a: u64) -> u64 {
    return ct_fp_inv_tl(d, a);
}

@slots(fe, d, a)
@total
@pre(d < NSLOT && a < NSLOT)
fn ct_fp_sqrt_cand(d: u64, a: u64) -> u64 {
    return ct_fp_sqrt_cand_tl(d, a);
}

@slots(fe, d, a)
@total
@pre(d < BFP_NS12 && a < BFP_NS12)
fn bp_cyc_sqr(d: u64, a: u64) -> u64 {
    return bp_cyc_sqr_tl(d, a);
}

@slots(fe, f, l)
@total
@pre(f < BFP_NS12 && l < BFP_NS12)
fn bp_fp12_mul_line(f: u64, l: u64) -> u64 {
    return bp_fp12_mul_line_tl(f, l);
}

@slots(fe, d, a, e)
@total
@pre(d < NSLOT && a < NSLOT && e < NSLOT)
fn fp_pow_pub(d: u64, a: u64, e: u64) -> u64 {
    return fp_pow_pub_tl(d, a, e);
}

@slots(fe, d, a, t)
fn g1_mul_x2_jac(d: u64, a: u64, t: u64) -> u64 {
    return g1_mul_x2_jac_tl(d, a, t);
}

@slots(fe, t, l, p)
fn ml_dbl(t: u64, l: u64, p: u64) -> u64 {
    return ml_dbl_tl(t, l, p);
}

@slots(fe, t, l, q, p)
fn ml_add(t: u64, l: u64, q: u64, p: u64) -> u64 {
    return ml_add_tl(t, l, q, p);
}

@slots(fe, d, a, t)
fn g2_mul_absx_jac(d: u64, a: u64, t: u64) -> u64 {
    return g2_mul_absx_jac_tl(d, a, t);
}

@slots(fe, d, b)
@total
@pre(lvl >= 1 && lvl <= 2 && d < BFP_NS7 && b < BFP_NS6)
fn h2c_mul_jac(lvl: u64, d: u64, b: u64) -> u64 {
    if lvl == 1 {
        return h2c_mul_jac_tl(1, d, b, H_EFF_G1);
    }
    return h2c_mul_jac_tl(2, d, b, BLS_ABSX);
}

@slots(fe, d, t, b)
@total
// d < BFP_NS6, not BFP_NS3: ct_sm_lookup_tl serves G2 too.
@pre(d < BFP_NS6 && t < BFP_NS96 && b < NSLOT)
fn ct_g1_lookup(d: u64, t: u64, b: u64) -> u64 {
    return ct_sm_lookup_tl(d, t, b, 16, 3);
}

@slots(fe, d, t, b)
@total
@pre(d < BFP_NS6 && t < BFP_NS96 && b < NSLOT)
fn ct_g2_lookup(d: u64, t: u64, b: u64) -> u64 {
    return ct_sm_lookup_tl(d, t, b, 8, 6);
}
@legacy;
