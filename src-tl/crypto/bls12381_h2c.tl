// BLS12-381 hash_to_G1 (RFC 9380, suite BLS12381G1_XMD:SHA-256_SSWU_RO_)
// and MinSig verification over message bytes, in tl0.
//
// Build after bls12381_h2c_consts.tl, crypto/sha256.tl and the other
// bls12381_*.tl files; call h2c_init() after bls_init/curve_init/
// pairing_init. Messages, DSTs and outputs are byte strings at arena
// addresses. Hashing to the curve works on public data (messages being
// signed or verified), so this file branches; it calls the ct_ field and
// group code where that is the natural primitive.
//
//   expand_message_xmd(msg, mlen, dst, dlen, n, out)   n <= 8160 bytes; out
//       must have room for ceil(n/32)*32 bytes; dlen <= 255.
//   hash_to_field_g1(d, msg, mlen, dst, dlen)          u0, u1 at slots d, d+1
//   map_to_curve_g1(d, u)                              affine E1 point (iso
//       mapped, not cofactor-cleared) at d, d+1
//   hash_to_g1(d, msg, mlen, dst, dlen)                affine H(m) at d, d+1
//   minsig_verify_msg(sig, pk, msg, mlen)              commonware MinSig
//       verify (DST BLS_SIG_BLS12381G1_XMD:SHA-256_SSWU_RO_POP_) of the
//       exact message bytes; sig/pk raw compressed slots as minsig_verify.
//   minsig_verify_ns(sig, pk, ns, nslen, msg, mlen)    same over commonware's
//       union_unique(ns, msg) = varint(nslen) || ns || msg.
//
// A denominator of the isogeny map is zero only with probability ~2^-380;
// that case (which RFC 9380 maps to the identity) is not special-cased.

const H_K = 1024;
const H_KR = 1024;
const H_T = 1100;
const H_P = 1160;
// sqrt(-Z) (h2c_init) and the powers xd^j of map_to_curve_g1_proj.
const H_SQMZ = 1145;
const H_XDP = 12808;
// the two map outputs of h2c_q (projective)
const H_Q = 1172;

var h2c_buf: u64;
var h2c_dstpop: u64;
var h2c_ready: u64;
var bls_dst_pop: [u8; 43] = "BLS_SIG_BLS12381G1_XMD:SHA-256_SSWU_RO_POP_";

// Raw value of h2c constant k into slot d.
fn h2c_load_k(d: u64, k: u64) -> u64 {
    fp_zero_raw(d);
    let i = 0;
    while i < 96 fuel 96 {
        fp_push_hex(d, hexval(bls_hkhex[k * 96 + i]));
        i = i + 1;
    }
    return 0;
}

fn h2c_init() -> u64 {
    let i = 0;
    while i < HK_COUNT fuel 64 {
        h2c_load_k(H_K + i, i);
        i = i + 1;
    }
    i = 0;
    while i < HK_NMONT fuel 64 {
        ct_fp_to_mont(H_K + i, H_K + i);
        i = i + 1;
    }
    ct_fp_neg(H_SQMZ, H_K + HK_Z);
    ct_fp_sqrt_cand(H_SQMZ, H_SQMZ);
    fr_init();
    h2c_buf = arena_alloc(1024);
    h2c_dstpop = arena_alloc(64);
    i = 0;
    while i < 43 fuel 43 {
        store8(h2c_dstpop + i, bls_dst_pop[i]);
        i = i + 1;
    }
    h2c_ready = 1;
    return 0;
}

// h2c_buf layout: [0, 64) zeros (never written), [64, 96) b0, [96, 128)
// b0 ^ b_{i-1}, [128, 144) small byte strings, [256, 512) hash_to_field
// uniform bytes, [512, 528) varint scratch.

// expand_message_xmd over the concatenation of up to three pieces.
fn xmd3(a1: u64, l1: u64, a2: u64, l2: u64, a3: u64, l3: u64, dst: u64, dlen: u64, n: u64, out: u64) -> u64 {
    let zb = h2c_buf;
    let b0 = h2c_buf + 64;
    let bx = h2c_buf + 96;
    let sb = h2c_buf + 128;
    let ell = (n + 31) / 32;
    store8(sb, n >> 8);
    store8(sb + 1, n & 255);
    store8(sb + 2, 0);
    store8(sb + 3, dlen);
    sha256_init();
    sha256_update(zb, 64);
    sha256_update(a1, l1);
    sha256_update(a2, l2);
    sha256_update(a3, l3);
    sha256_update(sb, 3);
    sha256_update(dst, dlen);
    sha256_update(sb + 3, 1);
    sha256_final();
    let j = 0;
    while j < 32 fuel 32 {
        store8(b0 + j, s2out[j]);
        j = j + 1;
    }
    let i = 1;
    while i <= ell fuel 255 {
        j = 0;
        while j < 32 fuel 32 {
            let prev = 0;
            if i > 1 {
                prev = load8(out + (i - 2) * 32 + j);
            }
            store8(bx + j, load8(b0 + j) ^ prev);
            j = j + 1;
        }
        store8(sb + 4, i);
        sha256_init();
        sha256_update(bx, 32);
        sha256_update(sb + 4, 1);
        sha256_update(dst, dlen);
        sha256_update(sb + 3, 1);
        sha256_final();
        j = 0;
        while j < 32 fuel 32 {
            store8(out + (i - 1) * 32 + j, s2out[j]);
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn expand_message_xmd(msg: u64, mlen: u64, dst: u64, dlen: u64, n: u64, out: u64) -> u64 {
    return xmd3(msg, mlen, msg, 0, msg, 0, dst, dlen, n, out);
}

// Raw slot d = the nb big-endian bytes at addr (nb <= 48).
fn fp_raw_from_bytes(d: u64, addr: u64, nb: u64) -> u64 {
    fp_zero_raw(d);
    let i = 0;
    while i < nb fuel 48 {
        let b = load8(addr + i);
        fp_push_hex(d, b >> 4);
        fp_push_hex(d, b & 15);
        i = i + 1;
    }
    return 0;
}

// u0, u1 (Montgomery) at d, d+1 from 128 uniform bytes at ub.
fn h2c_field_from_uniform(d: u64, ub: u64) -> u64 {
    let i = 0;
    while i < 2 fuel 2 {
        fp_raw_from_bytes(H_T, ub + 64 * i, 32);
        fp_raw_from_bytes(H_T + 1, ub + 64 * i + 32, 32);
        ct_fp_to_mont(H_T, H_T);
        ct_fp_to_mont(H_T + 1, H_T + 1);
        ct_fp_mul(H_T, H_T, H_K + HK_M256);
        ct_fp_add(d + i, H_T, H_T + 1);
        i = i + 1;
    }
    return 0;
}

fn hash_to_field_g1(d: u64, msg: u64, mlen: u64, dst: u64, dlen: u64) -> u64 {
    let ub = h2c_buf + 256;
    expand_message_xmd(msg, mlen, dst, dlen, 128, ub);
    h2c_field_from_uniform(d, ub);
    return 0;
}

// sgn0 of a Montgomery Fp slot: parity of its canonical value.
fn fp_sgn0(a: u64) -> u64 {
    ct_fp_from_mont(H_T + 2, a);
    return fe[(H_T + 2) * NL] & 1;
}

// d = x^3 + A' x + B' on E1'.
fn h2c_gx(d: u64, x: u64) -> u64 {
    ct_fp_sqr(H_T + 3, x);
    ct_fp_add(H_T + 3, H_T + 3, H_K + HK_A);
    ct_fp_mul(H_T + 3, H_T + 3, x);
    ct_fp_add(d, H_T + 3, H_K + HK_B);
    return 0;
}

// Horner: d = sum_i k[base + i] x^i over n coefficients (d may not alias x).
fn h2c_poly(d: u64, base: u64, n: u64, x: u64) -> u64 {
    ct_fp_copy(d, H_K + base + n - 1);
    let i = n - 1;
    while i > 0 fuel 16 {
        i = i - 1;
        ct_fp_mul(d, d, x);
        ct_fp_add(d, d, H_K + base + i);
    }
    return 0;
}

// Homogeneous Horner: d = sum_i k[base + i] xn^i xd^(n-1-i) over n
// coefficients, xd^j at H_XDP + j (d may not alias xn).
fn h2c_hpoly(d: u64, base: u64, n: u64, xn: u64) -> u64 {
    ct_fp_copy(d, H_K + base + n - 1);
    let i = n - 1;
    while i > 0 fuel 16 {
        i = i - 1;
        ct_fp_mul(d, d, xn);
        ct_fp_mul(H_T + 15, H_K + base + i, H_XDP + n - 1 - i);
        ct_fp_add(d, d, H_T + 15);
    }
    return 0;
}

// Simplified SWU onto E1' then the 11-isogeny to E1 (RFC 9380 6.6.2, 6.6.3)
// into the projective point d (3 slots), with no inversion: the straight-
// line SSWU of RFC 9380 F.2 with sqrt_ratio for p = 3 mod 4 (F.2.1.2, one
// exponentiation for both candidate roots) leaves x = xn / xd, and the
// isogeny is evaluated on (xn, xd) homogeneously. Inputs are public.
fn map_to_curve_g1_proj(d: u64, u: u64) -> u64 {
    let tv1 = H_T + 3;
    let tv2 = H_T + 4;
    let tv3 = H_T + 5;
    let tv4 = H_T + 6;
    let tv5 = H_T + 7;
    let tv6 = H_T + 8;
    let x = H_T + 9;
    let y = H_T + 10;
    let t = H_T + 11;
    let y1 = H_T + 12;
    ct_fp_sqr(tv1, u);
    ct_fp_mul(tv1, tv1, H_K + HK_Z);
    ct_fp_sqr(tv2, tv1);
    ct_fp_add(tv2, tv2, tv1);
    ct_fp_add(tv3, tv2, S_ONE);
    ct_fp_mul(tv3, tv3, H_K + HK_B);
    if ct_fp_is_zero(tv2) == 1 {
        ct_fp_copy(tv4, H_K + HK_Z);
    } else {
        ct_fp_neg(tv4, tv2);
    }
    ct_fp_mul(tv4, tv4, H_K + HK_A);
    ct_fp_sqr(tv2, tv3);
    ct_fp_sqr(tv6, tv4);
    ct_fp_mul(tv5, tv6, H_K + HK_A);
    ct_fp_add(tv2, tv2, tv5);
    ct_fp_mul(tv2, tv2, tv3);
    ct_fp_mul(tv6, tv6, tv4);
    ct_fp_mul(tv5, tv6, H_K + HK_B);
    ct_fp_add(tv2, tv2, tv5);
    // sqrt_ratio(tv2, tv6): y1 = u v (u v^3)^((p-3)/4)
    ct_fp_sqr(t, tv6);
    ct_fp_mul(tv5, tv2, tv6);
    ct_fp_mul(t, t, tv5);
    fp_pow_pub(y1, t, S_PM34);
    ct_fp_mul(y1, y1, tv5);
    ct_fp_sqr(t, y1);
    ct_fp_mul(t, t, tv6);
    if ct_fp_eq(t, tv2) == 1 {
        ct_fp_copy(x, tv3);
        ct_fp_copy(y, y1);
    } else {
        ct_fp_mul(y1, y1, H_SQMZ);
        ct_fp_mul(x, tv1, tv3);
        ct_fp_mul(y, tv1, u);
        ct_fp_mul(y, y, y1);
    }
    if fp_sgn0(u) != fp_sgn0(y) {
        ct_fp_neg(y, y);
    }
    // isogeny on x = xn / xd (xn = x, xd = tv4)
    ct_fp_copy(H_XDP, S_ONE);
    let j = 1;
    while j < 16 fuel 15 {
        ct_fp_mul(H_XDP + j, H_XDP + j - 1, tv4);
        j = j + 1;
    }
    let xn = H_T + 16;
    let xd = H_T + 17;
    let yn = H_T + 18;
    let yd = H_T + 19;
    h2c_hpoly(xn, HK_XNUM0, HK_XNUM_N, x);
    h2c_hpoly(xd, HK_XDEN0, HK_XDEN_N, x);
    ct_fp_mul(xd, xd, tv4);
    h2c_hpoly(yn, HK_YNUM0, HK_YNUM_N, x);
    h2c_hpoly(yd, HK_YDEN0, HK_YDEN_N, x);
    // (xn / xd, y yn / yd) = (xn yd : y yn xd : xd yd)
    ct_fp_mul(d, xn, yd);
    ct_fp_mul(t, y, yn);
    ct_fp_mul(d + 1, t, xd);
    ct_fp_mul(d + 2, xd, yd);
    return 0;
}

// map_to_curve_g1 as an affine point d, d+1.
fn map_to_curve_g1(d: u64, u: u64) -> u64 {
    map_to_curve_g1_proj(H_T + 20, u);
    ct_g1_to_affine(d, H_T + 20);
    return 0;
}

// d = k p (projective, 3 slots) for a public 64-bit k; d may alias p.
fn g1_mul_u64_pub(d: u64, p: u64, k: u64) -> u64 {
    let acc = H_P;
    let b = H_P + 3;
    ct_g1_copy(b, p);
    ct_g1_set_inf(acc);
    let i = 64;
    while i > 0 fuel 64 {
        i = i - 1;
        ct_g1_dbl(acc, acc);
        if ((k >> i) & 1) == 1 {
            ct_g1_add(acc, acc, b);
        }
    }
    ct_g1_copy(d, acc);
    return 0;
}

const H_EFF_G1 = 0xd201000000010001;

// Affine (x, y) of the projective point p into d, d+1 for public p (one
// variable-time exponentiation); returns 1 if p is infinity (then d = 0).
fn h2c_to_affine_pub(d: u64, p: u64) -> u64 {
    let zi = H_T + 56;
    let inf = ct_fp_eq(p + 2, S_ZERO);
    fp_pow_pub(zi, p + 2, K_PM2);
    ct_fp_mul(d, p, zi);
    ct_fp_mul(d + 1, p + 1, zi);
    return inf;
}

// The sum of the two maps of u0, u1 (slots u, u+1), projective at d (3
// slots, not in H_Q..H_Q+5): H(m) before cofactor clearing. Clearing is
// linear, so a batch sums these with its coefficients and clears once.
fn h2c_q(d: u64, u: u64) -> u64 {
    map_to_curve_g1_proj(H_Q, u);
    map_to_curve_g1_proj(H_Q + 3, u + 1);
    ct_g1_add(d, H_Q, H_Q + 3);
    return 0;
}

// Affine H(m) at d, d+1 from u0, u1 at slots u, u+1; returns 1 if the
// result is the point at infinity (negligible probability).
fn h2c_finish(d: u64, u: u64) -> u64 {
    let q = H_P + 6;
    h2c_q(q, u);
    g1_mul_u64_pub(q, q, H_EFF_G1);
    return h2c_to_affine_pub(d, q);
}

fn hash_to_g1(d: u64, msg: u64, mlen: u64, dst: u64, dlen: u64) -> u64 {
    hash_to_field_g1(H_T + 30, msg, mlen, dst, dlen);
    return h2c_finish(d, H_T + 30);
}

fn minsig_verify_msg(sig: u64, pk: u64, msg: u64, mlen: u64) -> u64 {
    hash_to_g1(H_T + 32, msg, mlen, h2c_dstpop, 43);
    return minsig_verify(sig, pk, H_T + 32);
}

// commonware union_unique(ns, msg): LEB128 varint of nslen, ns, msg.
fn minsig_verify_ns(sig: u64, pk: u64, ns: u64, nslen: u64, msg: u64, mlen: u64) -> u64 {
    let vb = h2c_buf + 512;
    let v = nslen;
    let k = 0;
    while v >= 128 fuel 10 {
        store8(vb + k, (v & 127) | 128);
        v = v >> 7;
        k = k + 1;
    }
    store8(vb + k, v);
    let ub = h2c_buf + 256;
    xmd3(vb, k + 1, ns, nslen, msg, mlen, h2c_dstpop, 43, 128, ub);
    h2c_field_from_uniform(H_T + 30, ub);
    h2c_finish(H_T + 32, H_T + 30);
    return minsig_verify(sig, pk, H_T + 32);
}

