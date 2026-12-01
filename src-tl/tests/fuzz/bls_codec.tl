// fz target bls_codec: BLS12-381 point encoding (crypto/bls12381_codec.tl:
// g1_decompress, g1_compress, g2_decompress, g2_compress, with fp2_sqrt /
// fp2_sqrt_gen behind G2), ZCash / IETF compressed form.
//
// Input byte 0 (mod 6) selects the mode, the rest is its data (zero-padded):
//   0  48 bytes decoded as a compressed G1 point
//   1  96 bytes decoded as a compressed G2 point
//   2  32 bytes a scalar k: k * G1 compressed, then decoded (mode 0's checks too)
//   3  32 bytes a scalar k: k * G2 likewise
//   4  as 0 with the flags forced to compressed, finite (sign bit from
//      input) and x's top byte below p's, so x < p
//   5  as 1 likewise (c0's top byte too)
// Decode checks (bcz_g1 / bcz_g2):
//  accepted point:  on the curve; compresses back to the same bytes exactly;
//                   the sign-flipped encoding decodes to (x, -y)
//  infinity:        only c0 00..00, and compress(infinity) is those bytes
//  rejected:        an independent reason exists: no compression flag, an
//                   infinity flag with other bits set, x >= p (byte compare
//                   against p written here), or x^3 + b a non-square (Euler's
//                   criterion; for G2 on the norm a0^2 + a1^2) - computed with
//                   both fp_pow_pub (JIT) and fp_pow_pub_tl (differential)
// fz_fail codes:
//  201 G1 infinity accepted for bytes other than c0 00..
//  202 G1 compress(infinity) != c0 00..
//  203 G1 decoded point not on the curve
//  204 G1 compress(decompress(b)) != b
//  205 G1 accepted with flags other than compressed, finite
//  206 G1 sign-flipped encoding rejected    207 ... not (x, -y)
//  208 G1 c0 00.. not decoded as infinity
//  209 G1 sign-flipped rejected encoding accepted
//  210 G1 rejected though x < p and x^3 + 4 is a square
//  211..220 the same for G2 (211 inf, 212 compress inf, 213 on curve,
//           214 round trip, 215 flags, 216 flip rejected, 217 flip value,
//           218 c0 00.. not infinity, 219 flip accepted, 220 square rejected)
//  221 G1 k*G compress then decompress not accepted (or wrong kind)
//  222 G1 k*G decoded != k*G               223 G1 decoded k*G not in subgroup
//  224 G1 compress(-P) differs from compress(P) other than in the sign bit
//  226..229 the same for G2
//  231 fp_pow_pub != fp_pow_pub_tl (Euler criterion)

@slots(fe, 2) const BCZ_RAW = 12824;
@slots(fe, 2) const BCZ_RAW2 = 12826;
@slots(fe, 4) const BCZ_A = 12828;
@slots(fe, 4) const BCZ_A2 = 12832;
@slots(fe, 4) const BCZ_G1 = 12836;
@slots(fe, 2) const BCZ_X = 12840;
@slots(fe, 8) const BCZ_T = 12844;
@slots(fe, 1) const BCZ_K = 12852;
@slots(fe, 6) const BCZ_J = 12856;
@slots(fe, 6) const BCZ_J2 = 12862;
@slots(fe, 6) const BCZ_J3 = 12868;

var bcz_ready: u64;
var bcz_in: u64;     // 128 bytes: the mode's data, zero-padded
var bcz_b: u64;      // 128 bytes: scratch encodings
var bcz_c: u64;      // 128 bytes
var bcz_pb: [u8; 48];
var bcz_phex: [u8; 100] = "1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab";
var bcz_ghex: [u8; 100] = "97f1d3a73197d7942695638c4fa9ac0fc3688c4f9774b905a14e3a3f171bac586c55e83ff97a1aeffb3af00adb22c6bb";

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_hx(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    return c - 48;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_init() -> u64 {
    if bcz_ready != 0 {
        return 0;
    }
    bls_init();
    curve_init();
    pairing_init();
    bcz_in = arena_alloc(128);
    bcz_b = arena_alloc(128);
    bcz_c = arena_alloc(128);
    let i = 0;
    while i < 48 fuel 48 {
        bcz_pb[i] = bcz_hx(bcz_phex[2 * i]) * 16 + bcz_hx(bcz_phex[2 * i + 1]);
        store8(bcz_b + i, bcz_hx(bcz_ghex[2 * i]) * 16 + bcz_hx(bcz_ghex[2 * i + 1]));
        i = i + 1;
    }
    fp_raw_from_bytes(BCZ_RAW, bcz_b, 48);
    if g1_decompress(BCZ_G1, BCZ_RAW) != 1 {
        exit(3);                        // the generator must decode
    }
    bcz_ready = 1;
    return 0;
}

// 1 when the 48 big-endian bytes at a, top three bits cleared, are >= p.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_ge_p(a: u64) -> u64 {
    let i = 0;
    while i < 48 fuel 48 {
        let x = load8(a + i);
        if i == 0 {
            x = x & 31;
        }
        if x > bcz_pb[i] {
            return 1;
        }
        if x < bcz_pb[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 128 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// 1 when the n bytes at a are c0 00 .. 00
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_is_inf_enc(a: u64, n: u64) -> u64 {
    if load8(a) != 192 {
        return 0;
    }
    let i = 1;
    while i < n fuel 128 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// 1 when raw slot s is the 48 big-endian bytes at a
@slots(fe, s)
@pre(s < NSLOT)
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_raw_is(s: u64, a: u64) -> u64 {
    let i = 0;
    while i < 48 fuel 48 {
        if fp_raw_byte(s, 47 - i) != load8(a + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@slots(fe, s)
@pre(s < NSLOT)
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_raw_out(a: u64, s: u64) -> u64 {
    let i = 0;
    while i < 48 fuel 48 {
        store8(a + i, fp_raw_byte(s, 47 - i));
        i = i + 1;
    }
    return 0;
}

// Euler's criterion on Montgomery slot a: 1 square (or zero), 0 not;
// both pow implementations must agree.
@slots(fe, a)
@pre(a < NSLOT)
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_is_sq(a: u64) -> u64 {
    if ct_fp_is_zero(a) == 1 {
        return 1;
    }
    fp_pow_pub(BCZ_T + 6, a, K_HALF);
    fp_pow_pub_tl(BCZ_T + 7, a, K_HALF);
    if ct_fp_eq(BCZ_T + 6, BCZ_T + 7) == 0 {
        fz_fail(231);
    }
    return ct_fp_eq(BCZ_T + 6, S_ONE);
}

// The decode checks for the 48 bytes at a; returns decompress's result
// (the point at BCZ_A).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_g1(a: u64) -> u64 {
    fp_raw_from_bytes(BCZ_RAW, a, 48);
    let r = g1_decompress(BCZ_A, BCZ_RAW);
    let b0 = load8(a);
    if r == 2 {
        if bcz_is_inf_enc(a, 48) == 0 {
            fz_fail(201);
        }
        g1_compress(BCZ_RAW2, BCZ_A, 1);
        if bcz_raw_is(BCZ_RAW2, a) == 0 {
            fz_fail(202);
        }
        return 2;
    }
    if r == 1 {
        if g1_on_curve(BCZ_A) != 1 {
            fz_fail(203);
        }
        g1_compress(BCZ_RAW2, BCZ_A, 0);
        if bcz_raw_is(BCZ_RAW2, a) == 0 {
            fz_fail(204);
        }
        if (b0 & 192) != 128 {
            fz_fail(205);
        }
        bcz_cp(bcz_c, a, 48);
        store8(bcz_c, b0 ^ 32);
        fp_raw_from_bytes(BCZ_RAW2, bcz_c, 48);
        if g1_decompress(BCZ_A2, BCZ_RAW2) != 1 {
            fz_fail(206);
        }
        ct_fp_neg(BCZ_T, BCZ_A + 1);
        if ct_fp_eq(BCZ_A2, BCZ_A) != 1 || ct_fp_eq(BCZ_A2 + 1, BCZ_T) != 1 {
            fz_fail(207);
        }
        return 1;
    }
    if r != 0 {
        fz_fail(203);
    }
    // rejected: find an independent reason
    if (b0 & 128) == 0 {
        return 0;
    }
    if (b0 & 64) != 0 {
        if bcz_is_inf_enc(a, 48) == 1 {
            fz_fail(208);
        }
        return 0;
    }
    if bcz_ge_p(a) == 1 {
        return 0;
    }
    bcz_cp(bcz_c, a, 48);
    store8(bcz_c, b0 ^ 32);
    fp_raw_from_bytes(BCZ_RAW2, bcz_c, 48);
    if g1_decompress(BCZ_A2, BCZ_RAW2) != 0 {
        fz_fail(209);
    }
    store8(bcz_c, b0 & 31);
    fp_raw_from_bytes(BCZ_X, bcz_c, 48);
    ct_fp_to_mont(BCZ_T, BCZ_X);
    ct_fp_sqr(BCZ_T + 1, BCZ_T);
    ct_fp_mul(BCZ_T + 1, BCZ_T + 1, BCZ_T);
    ct_fp_add(BCZ_T + 1, BCZ_T + 1, S_B1M);
    if bcz_is_sq(BCZ_T + 1) == 1 {
        fz_fail(210);
    }
    return 0;
}

// G2: c1 (with the flags) in the first 48 bytes, c0 in the next 48.
@slots(fe, s)
@pre(s < BFP_NS2)
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_g2_load(s: u64, a: u64) -> u64 {
    fp_raw_from_bytes(s, a, 48);
    fp_raw_from_bytes(s + 1, a + 48, 48);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_g2(a: u64) -> u64 {
    bcz_g2_load(BCZ_RAW, a);
    let r = g2_decompress(BCZ_A, BCZ_RAW);
    let b0 = load8(a);
    if r == 2 {
        if bcz_is_inf_enc(a, 96) == 0 {
            fz_fail(211);
        }
        g2_compress(BCZ_RAW2, BCZ_A, 1);
        if bcz_raw_is(BCZ_RAW2, a) == 0 || bcz_raw_is(BCZ_RAW2 + 1, a + 48) == 0 {
            fz_fail(212);
        }
        return 2;
    }
    if r == 1 {
        if g2_on_curve(BCZ_A) != 1 {
            fz_fail(213);
        }
        g2_compress(BCZ_RAW2, BCZ_A, 0);
        if bcz_raw_is(BCZ_RAW2, a) == 0 || bcz_raw_is(BCZ_RAW2 + 1, a + 48) == 0 {
            fz_fail(214);
        }
        if (b0 & 192) != 128 {
            fz_fail(215);
        }
        bcz_cp(bcz_c, a, 96);
        store8(bcz_c, b0 ^ 32);
        bcz_g2_load(BCZ_RAW2, bcz_c);
        if g2_decompress(BCZ_A2, BCZ_RAW2) != 1 {
            fz_fail(216);
        }
        ct_fp2_neg(BCZ_T, BCZ_A + 2);
        if ct_fp2_eq(BCZ_A2, BCZ_A) != 1 || ct_fp2_eq(BCZ_A2 + 2, BCZ_T) != 1 {
            fz_fail(217);
        }
        return 1;
    }
    if r != 0 {
        fz_fail(213);
    }
    if (b0 & 128) == 0 {
        return 0;
    }
    if (b0 & 64) != 0 {
        if bcz_is_inf_enc(a, 96) == 1 {
            fz_fail(218);
        }
        return 0;
    }
    if bcz_ge_p(a) == 1 {
        return 0;
    }
    // c0 has no flag bits: >= p also when any of its top three bits is set
    if (load8(a + 48) & 224) != 0 || bcz_ge_p(a + 48) == 1 {
        return 0;
    }
    bcz_cp(bcz_c, a, 96);
    store8(bcz_c, b0 ^ 32);
    bcz_g2_load(BCZ_RAW2, bcz_c);
    if g2_decompress(BCZ_A2, BCZ_RAW2) != 0 {
        fz_fail(219);
    }
    // x = c0 + c1 u (Montgomery at BCZ_T, BCZ_T + 1); rhs = x^3 + 4(1 + u)
    store8(bcz_c, b0 & 31);
    bcz_g2_load(BCZ_X, bcz_c);
    ct_fp_to_mont(BCZ_T, BCZ_X + 1);
    ct_fp_to_mont(BCZ_T + 1, BCZ_X);
    ct_fp2_sqr(BCZ_T + 2, BCZ_T);
    ct_fp2_mul(BCZ_T + 2, BCZ_T + 2, BCZ_T);
    ct_fp2_add(BCZ_T + 2, BCZ_T + 2, S_B2M);
    // a square in Fp2 (p = 3 mod 4) iff its norm a0^2 + a1^2 is one in Fp
    ct_fp_sqr(BCZ_T + 4, BCZ_T + 2);
    ct_fp_sqr(BCZ_T + 5, BCZ_T + 3);
    ct_fp_add(BCZ_T + 4, BCZ_T + 4, BCZ_T + 5);
    if bcz_is_sq(BCZ_T + 4) == 1 {
        fz_fail(220);
    }
    return 0;
}

// Raw scalar slot BCZ_K from the 32 bytes at a, below 2^254 (< r).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_scalar(a: u64) -> u64 {
    bcz_cp(bcz_c, a, 32);
    store8(bcz_c, load8(a) & 63);
    fp_raw_from_bytes(BCZ_K, bcz_c, 32);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_g1_mul(a: u64) -> u64 {
    bcz_scalar(a);
    ct_g1_from_affine(BCZ_J, BCZ_G1);
    ct_g1_mul(BCZ_J2, BCZ_J, BCZ_K);
    let inf = ct_g1_to_affine(BCZ_A2, BCZ_J2);
    ct_fp_copy(BCZ_X, BCZ_A2);
    ct_fp_copy(BCZ_X + 1, BCZ_A2 + 1);
    g1_compress(BCZ_RAW2, BCZ_A2, inf);
    bcz_raw_out(bcz_b, BCZ_RAW2);
    let r = bcz_g1(bcz_b);
    if (inf == 1 && r != 2) || (inf == 0 && r != 1) {
        fz_fail(221);
    }
    if inf == 1 {
        return 0;
    }
    if ct_fp_eq(BCZ_A, BCZ_X) != 1 || ct_fp_eq(BCZ_A + 1, BCZ_X + 1) != 1 {
        fz_fail(222);
    }
    ct_g1_from_affine(BCZ_J3, BCZ_A);
    if g1_in_subgroup(BCZ_J3) != 1 {
        fz_fail(223);
    }
    ct_fp_neg(BCZ_A2 + 1, BCZ_X + 1);
    ct_fp_copy(BCZ_A2, BCZ_X);
    g1_compress(BCZ_RAW2, BCZ_A2, 0);
    bcz_raw_out(bcz_c, BCZ_RAW2);
    let i = 0;
    while i < 48 fuel 48 {
        let d = load8(bcz_b + i) ^ load8(bcz_c + i);
        if (i == 0 && d != 32) || (i > 0 && d != 0) {
            fz_fail(224);
        }
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_g2_mul(a: u64) -> u64 {
    bcz_scalar(a);
    ct_g2_from_affine(BCZ_J, S_G2GEN);
    ct_g2_mul(BCZ_J2, BCZ_J, BCZ_K);
    let inf = ct_g2_to_affine(BCZ_A2, BCZ_J2);
    ct_fp2_copy(BCZ_T + 4, BCZ_A2);
    ct_fp2_copy(BCZ_T + 6, BCZ_A2 + 2);
    g2_compress(BCZ_RAW2, BCZ_A2, inf);
    bcz_raw_out(bcz_b, BCZ_RAW2);
    bcz_raw_out(bcz_b + 48, BCZ_RAW2 + 1);
    let r = bcz_g2(bcz_b);
    if (inf == 1 && r != 2) || (inf == 0 && r != 1) {
        fz_fail(226);
    }
    if inf == 1 {
        return 0;
    }
    if ct_fp2_eq(BCZ_A, BCZ_T + 4) != 1 || ct_fp2_eq(BCZ_A + 2, BCZ_T + 6) != 1 {
        fz_fail(227);
    }
    ct_g2_from_affine(BCZ_J3, BCZ_A);
    if g2_in_subgroup(BCZ_J3) != 1 {
        fz_fail(228);
    }
    ct_fp2_copy(BCZ_A2, BCZ_T + 4);
    ct_fp2_neg(BCZ_A2 + 2, BCZ_T + 6);
    g2_compress(BCZ_RAW2, BCZ_A2, 0);
    bcz_raw_out(bcz_c, BCZ_RAW2);
    bcz_raw_out(bcz_c + 48, BCZ_RAW2 + 1);
    let i = 0;
    while i < 96 fuel 96 {
        let d = load8(bcz_b + i) ^ load8(bcz_c + i);
        if (i == 0 && d != 32) || (i > 0 && d != 0) {
            fz_fail(229);
        }
        i = i + 1;
    }
    return 0;
}

// Flags compressed and finite (the sign bit kept), x's top byte below p's
// (0x1a) so x < p.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn bcz_force(a: u64) -> u64 {
    let b = load8(a);
    store8(a, 128 | (b & 32) | ((b & 31) % 26));
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    bcz_init();
    if n == 0 {
        return 0;
    }
    let mode = load8(p) % 6;
    let i = 0;
    while i < 128 fuel 128 {
        let x = 0;
        if i + 1 < n {
            x = load8(p + 1 + i);
        }
        store8(bcz_in + i, x);
        i = i + 1;
    }
    if mode == 0 {
        bcz_g1(bcz_in);
    } else if mode == 1 {
        bcz_g2(bcz_in);
    } else if mode == 2 {
        bcz_g1_mul(bcz_in);
    } else if mode == 3 {
        bcz_g2_mul(bcz_in);
    } else if mode == 4 {
        bcz_force(bcz_in);
        bcz_g1(bcz_in);
    } else {
        bcz_force(bcz_in);
        let t = load8(bcz_in + 48);
        store8(bcz_in + 48, (t & 31) % 26);
        bcz_g2(bcz_in);
    }
    return 0;
}
