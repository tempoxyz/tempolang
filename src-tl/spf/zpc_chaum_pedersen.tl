// Zone precompiles: Chaum-Pedersen DLOG-equality verification on secp256k1
// for encrypted deposits, the tl0 twin of tempoxyz/zones
// crates/precompiles/src/chaum_pedersen.rs (d62366c5, k256 0.13.4).
//
// Build: crypto/keccak.tl crypto/keccak_f.tl crypto/secp256k1.tl
// spf/zpc_chaum_pedersen.tl. Pure; works on public data (proof, points),
// so it may branch. Uses skf slots 424..429 (free in secp256k1.tl and
// below secp256k1_sign.tl's 430..) and its own points and R table
// (ZPV_PT_*, ZPV_RTAB) for zpv_shamir.
//
//   const ZPC_CP_VERIFY_GAS = 6000      charge_gas (the caller charges it)
//   zpc_recover_point(x32, parity, out64) -> 1 / 0
//       recover_point: k256 EncodedPoint::from_bytes([parity] || x) then
//       AffinePoint::from_encoded_point: parity 0x02 (even y), 0x03 (odd y)
//       or 0x05 (SEC1 compact: even y); x < p and x^3 + 7 a square.
//       out = X || Y, 32 bytes each, big-endian.
//   zpc_cp_verify(eph_x, eph_par, ss_x, ss_par, seq_x, seq_par, s32, c32)
//       -> 1 / 0, verify: s and c reduced mod n,
//       R1 = s*G - c*pubSeq, R2 = s*eph - c*ss,
//       c' = keccak256(G || eph || pubSeq || ss || R1 || R2) mod n over SEC1
//       uncompressed encodings (65 bytes; the identity is the single byte
//       0x00), and c == c'.

const ZPC_CP_VERIFY_GAS = 6000;
@slots(skf, 1) const ZPV_S0 = 424;
@slots(skf, 1) const ZPV_S1 = 425;
@slots(skf, 1) const ZPV_S2 = 426;
@slots(skf, 1) const ZPV_S3 = 427;
@slots(skf, 1) const ZPV_SS = 428;
@slots(skf, 1) const ZPV_SC = 429;

var zpv_pts: [u64; 96];
var zpv_hb: [u8; 400];
var zpv_hn: u64;

// The double-scalar multiplication this file needs, moved here when
// secp256k1.tl's ecrecover moved to its 64-bit limb engine (k6_shamir) and
// dropped its 32-bit one. Points are three consecutive skf slots X, Y, Z
// (Z = 0 is the point at infinity); the slots are free in secp256k1.tl
// (its SK_*, EC_*, PT_T, SK_TB and SK_GTAB use 0..53, 90..133 and
// 256..383); this file uses 60..87 and 400..429.
@slots(skf, 3) const ZPV_PT_G = 60;
@slots(skf, 3) const ZPV_PT_R = 63;
@slots(skf, 3) const ZPV_PT_GR = 66;
@slots(skf, 3) const ZPV_PT_ACC = 69;
@slots(skf, 3) const ZPV_PT_NEG = 72;
// zpv_pt_add's field temporaries (13 slots).
@slots(skf, 13) const ZPV_T = 75;
// Jacobian R, 3R, ..., 15R (zpv_shamir's window-5 table).
@slots(skf, 24) const ZPV_RTAB = 400;

@slots(skf, q)
fn zpv_pt_set_inf(q: u64) -> u64 {
    ct_sk_copy(q, SK_ONE);
    ct_sk_copy(q + 1, SK_ONE);
    ct_sk_copy(q + 2, SK_ZERO);
    return 0;
}

@slots(skf, q, p)
fn zpv_pt_copy(q: u64, p: u64) -> u64 {
    ct_sk_copy(q, p);
    ct_sk_copy(q + 1, p + 1);
    ct_sk_copy(q + 2, p + 2);
    return 0;
}

// q = p1 + p2 (add-1998-cmo-2), public data: branches on the special cases
// and takes the mixed path (four multiplications fewer) when p2 has Z = 1.
@slots(skf, q, p1, p2)
fn zpv_pt_add(q: u64, p1: u64, p2: u64) -> u64 {
    if ct_sk_iszero(p1 + 2) == 1 {
        zpv_pt_copy(q, p2);
        return 0;
    }
    if ct_sk_iszero(p2 + 2) == 1 {
        zpv_pt_copy(q, p1);
        return 0;
    }
    let z1z1 = ZPV_T + 0;
    let z2z2 = ZPV_T + 1;
    let u1 = ZPV_T + 2;
    let u2 = ZPV_T + 3;
    let s1 = ZPV_T + 4;
    let s2 = ZPV_T + 5;
    let h = ZPV_T + 6;
    let r = ZPV_T + 7;
    let h2 = ZPV_T + 8;
    let h3 = ZPV_T + 9;
    let v = ZPV_T + 10;
    let x3 = ZPV_T + 11;
    let w = ZPV_T + 12;
    let mixed = ct_sk_eq(p2 + 2, SK_ONE);
    ct_fe_sqr(z1z1, p1 + 2);
    if mixed == 1 {
        ct_sk_copy(u1, p1);
        ct_sk_copy(s1, p1 + 1);
    } else {
        ct_fe_sqr(z2z2, p2 + 2);
        ct_fe_mul(u1, p1, z2z2);
        ct_fe_mul(s1, p1 + 1, p2 + 2);
        ct_fe_mul(s1, s1, z2z2);
    }
    ct_fe_mul(u2, p2, z1z1);
    ct_fe_mul(s2, p2 + 1, p1 + 2);
    ct_fe_mul(s2, s2, z1z1);
    ct_fe_sub(h, u2, u1);
    ct_fe_sub(r, s2, s1);
    if ct_sk_iszero(h) == 1 {
        if ct_sk_iszero(r) == 1 {
            ct_pt_dbl(q, p1);
            return 0;
        }
        zpv_pt_set_inf(q);
        return 0;
    }
    ct_fe_sqr(h2, h);
    ct_fe_mul(h3, h, h2);
    ct_fe_mul(v, u1, h2);
    ct_fe_sqr(x3, r);
    ct_fe_sub(x3, x3, h3);
    ct_fe_sub(x3, x3, v);
    ct_fe_sub(x3, x3, v);
    if mixed == 1 {
        ct_fe_mul(q + 2, p1 + 2, h);
    } else {
        ct_fe_mul(w, p1 + 2, p2 + 2);
        ct_fe_mul(q + 2, w, h);
    }
    ct_fe_sub(w, v, x3);
    ct_fe_mul(w, w, r);
    ct_fe_mul(s1, s1, h3);
    ct_fe_sub(q + 1, w, s1);
    ct_sk_copy(q, x3);
    return 0;
}

// ZPV_PT_ACC += (neg ? -1 : 1) * (lam ? lambda : 1) * the point (x, y, z);
// z is SK_ONE for an affine table entry.
@slots(skf, x, y, z)
fn zpv_add_signed(x: u64, y: u64, z: u64, neg: u64, lam: u64) -> u64 {
    if lam == 1 {
        ct_fe_mul(ZPV_PT_NEG, x, SK_BETA);
    } else {
        ct_sk_copy(ZPV_PT_NEG, x);
    }
    if neg == 1 {
        ct_fe_sub(ZPV_PT_NEG + 1, SK_ZERO, y);
    } else {
        ct_sk_copy(ZPV_PT_NEG + 1, y);
    }
    ct_sk_copy(ZPV_PT_NEG + 2, z);
    zpv_pt_add(ZPV_PT_ACC, ZPV_PT_ACC, ZPV_PT_NEG);
    return 0;
}

// ZPV_PT_ACC = u1 * G + u2 * R (ZPV_PT_R holds R); public. GLV (ec_split):
// u1 = a1 + a2 * lambda and u2 = b1 + b2 * lambda with halves of at most
// 128 bits, so one pass of ~130 doublings adds the four wNAF streams
// (ec_wnaf) a1 * G, a2 * (lambda G) over secp256k1.tl's affine SK_GTAB
// (window 8) and b1 * R, b2 * (lambda R) over ZPV_RTAB (window 5);
// lambda (x, y) = (beta x, y).
@slots(skf, u1, u2)
fn zpv_shamir(u1: u64, u2: u64) -> u64 {
    zpv_pt_copy(ZPV_RTAB, ZPV_PT_R);
    ct_pt_dbl(ZPV_PT_GR, ZPV_PT_R);
    let j = 1;
    while j < 8 fuel 7 {
        zpv_pt_add(ZPV_RTAB + 3 * j, ZPV_RTAB + 3 * j - 3, ZPV_PT_GR);
        j = j + 1;
    }
    let ng = ec_split(u1, EC_A1, EC_A2);
    let nr = ec_split(u2, EC_B1, EC_B2);
    ec_wnaf(0, EC_A1, 8, EC_NBITS);
    ec_wnaf(1, EC_A2, 8, EC_NBITS);
    ec_wnaf(2, EC_B1, 5, EC_NBITS);
    ec_wnaf(3, EC_B2, 5, EC_NBITS);
    let top = 0;
    let k = 0;
    while k <= EC_NBITS fuel 133 {
        if (ec_naf[k] | ec_naf[264 + k] | ec_naf[528 + k] | ec_naf[792 + k]) != 0 {
            top = k;
        }
        k = k + 1;
    }
    zpv_pt_set_inf(ZPV_PT_ACC);
    let i = 0;
    while i <= top fuel 133 {
        k = top - i;
        if ct_sk_iszero(ZPV_PT_ACC + 2) == 0 {
            ct_pt_dbl(ZPV_PT_ACC, ZPV_PT_ACC);
        }
        let c = ec_naf[k];
        if c != 0 {
            let e = SK_GTAB + 2 * (c >> 2);
            zpv_add_signed(e, e + 1, SK_ONE, (c & 1) ^ (ng & 1), 0);
        }
        c = ec_naf[264 + k];
        if c != 0 {
            let e = SK_GTAB + 2 * (c >> 2);
            zpv_add_signed(e, e + 1, SK_ONE, (c & 1) ^ (ng >> 1), 1);
        }
        c = ec_naf[528 + k];
        if c != 0 {
            let f = ZPV_RTAB + 3 * (c >> 2);
            zpv_add_signed(f, f + 1, f + 2, (c & 1) ^ (nr & 1), 0);
        }
        c = ec_naf[792 + k];
        if c != 0 {
            let f = ZPV_RTAB + 3 * (c >> 2);
            zpv_add_signed(f, f + 1, f + 2, (c & 1) ^ (nr >> 1), 1);
        }
        i = i + 1;
    }
    return 0;
}

// slot d = the 32 big-endian bytes at a (not reduced).
@slots(skf, d)
fn zpv_ld(d: u64, a: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let o = a + 28 - 4 * k;
        skf[d * 8 + k] = (load8(o) << 24) | (load8(o + 1) << 16) | (load8(o + 2) << 8) | load8(o + 3);
        k = k + 1;
    }
    return 0;
}

// 32 big-endian bytes of the limbs at zpv_pts[8 i ..] (or skf slot when
// from_slot is 1) to a.
fn zpv_st(a: u64, i: u64, from_slot: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let o = a + 28 - 4 * k;
        let x = 0;
        if from_slot == 1 {
            x = skf[i * 8 + k];
        } else {
            x = zpv_pts[i * 8 + k];
        }
        store8(o, (x >> 24) & 255);
        store8(o + 1, (x >> 16) & 255);
        store8(o + 2, (x >> 8) & 255);
        store8(o + 3, x & 255);
        k = k + 1;
    }
    return 0;
}

@slots(skf, slot)
fn zpv_save(i: u64, slot: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        zpv_pts[i * 8 + k] = skf[slot * 8 + k];
        k = k + 1;
    }
    return 0;
}

@slots(skf, slot)
fn zpv_restore(slot: u64, i: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        skf[slot * 8 + k] = zpv_pts[i * 8 + k];
        k = k + 1;
    }
    return 0;
}

// Recover the point (x at address xa, SEC1 tag parity) into zpv_pts[xi],
// zpv_pts[yi]; 1, or 0 when the encoding is not a curve point.
fn zpv_recover_slots(xa: u64, parity: u64, xi: u64, yi: u64) -> u64 {
    sk_init();
    if parity != 2 && parity != 3 && parity != 5 {
        return 0;
    }
    zpv_ld(ZPV_S0, xa);
    if ct_sk_lt(ZPV_S0, SK_P) == 0 {
        return 0;
    }
    ct_fe_sqr(ZPV_S1, ZPV_S0);
    ct_fe_mul(ZPV_S1, ZPV_S1, ZPV_S0);
    ct_fe_add(ZPV_S1, ZPV_S1, SK_B7);
    ct_fe_sqrt(ZPV_S2, ZPV_S1);
    ct_fe_sqr(ZPV_S3, ZPV_S2);
    if ct_sk_eq(ZPV_S3, ZPV_S1) == 0 {
        return 0;
    }
    let odd = 0;
    if parity == 3 {
        odd = 1;
    }
    if (skf[ZPV_S2 * 8] & 1) != odd {
        ct_fe_sub(ZPV_S2, SK_ZERO, ZPV_S2);
    }
    zpv_save(xi, ZPV_S0);
    zpv_save(yi, ZPV_S2);
    return 1;
}

fn zpc_recover_point(xa: u64, parity: u64, out64: u64) -> u64 {
    if zpv_recover_slots(xa, parity, 0, 1) == 0 {
        return 0;
    }
    zpv_st(out64, 0, 0);
    zpv_st(out64 + 32, 1, 0);
    return 1;
}

// Append the uncompressed SEC1 encoding of affine zpv_pts[xi], zpv_pts[yi].
fn zpv_hash_affine(xi: u64, yi: u64) -> u64 {
    let a = bufaddr(zpv_hb) + zpv_hn;
    store8(a, 4);
    zpv_st(a + 1, xi, 0);
    zpv_st(a + 33, yi, 0);
    zpv_hn = zpv_hn + 65;
    return 0;
}

// Append the SEC1 encoding of the Jacobian point in slots p, p+1, p+2:
// the byte 0x00 for the identity, else 0x04 || x || y. Clobbers ZPV_S0..S3.
@slots(skf, p)
fn zpv_hash_jacobian(p: u64) -> u64 {
    let a = bufaddr(zpv_hb) + zpv_hn;
    if ct_sk_iszero(p + 2) == 1 {
        store8(a, 0);
        zpv_hn = zpv_hn + 1;
        return 0;
    }
    ct_fe_inv(ZPV_S0, p + 2);
    ct_fe_sqr(ZPV_S1, ZPV_S0);
    ct_fe_mul(ZPV_S2, p, ZPV_S1);
    ct_fe_mul(ZPV_S1, ZPV_S1, ZPV_S0);
    ct_fe_mul(ZPV_S3, p + 1, ZPV_S1);
    store8(a, 4);
    zpv_st(a + 1, ZPV_S2, 1);
    zpv_st(a + 33, ZPV_S3, 1);
    zpv_hn = zpv_hn + 65;
    return 0;
}

// ZPV_PT_R = the affine point zpv_pts[xi], zpv_pts[yi].
fn zpv_set_r(xi: u64, yi: u64) -> u64 {
    zpv_restore(ZPV_PT_R, xi);
    zpv_restore(ZPV_PT_R + 1, yi);
    ct_sk_copy(ZPV_PT_R + 2, SK_ONE);
    return 0;
}

// zpv_pts[i..i+3] = ZPV_PT_ACC (Jacobian).
fn zpv_save_acc(i: u64) -> u64 {
    zpv_save(i, ZPV_PT_ACC);
    zpv_save(i + 1, ZPV_PT_ACC + 1);
    zpv_save(i + 2, ZPV_PT_ACC + 2);
    return 0;
}

fn zpc_cp_verify(eph_x: u64, eph_par: u64, ss_x: u64, ss_par: u64, seq_x: u64, seq_par: u64, s32: u64, c32: u64) -> u64 {
    if zpv_recover_slots(eph_x, eph_par, 0, 1) == 0 {
        return 0;
    }
    if zpv_recover_slots(ss_x, ss_par, 2, 3) == 0 {
        return 0;
    }
    if zpv_recover_slots(seq_x, seq_par, 4, 5) == 0 {
        return 0;
    }
    zpv_ld(ZPV_S0, s32);
    ct_sc_reduce(ZPV_SS, ZPV_S0);
    zpv_ld(ZPV_S0, c32);
    ct_sc_reduce(ZPV_SC, ZPV_S0);
    // ZPV_S3 = -c mod n
    ct_sc_sub(ZPV_S3, SK_ZERO, ZPV_SC);
    // R1 = s*G + (-c)*pubSeq
    zpv_set_r(4, 5);
    zpv_shamir(ZPV_SS, ZPV_S3);
    zpv_save_acc(6);
    // A = s*eph
    zpv_set_r(0, 1);
    zpv_shamir(SK_ZERO, ZPV_SS);
    zpv_save_acc(9);
    // R2 = (-c)*ss + A
    zpv_set_r(2, 3);
    zpv_shamir(SK_ZERO, ZPV_S3);
    zpv_restore(ZPV_PT_GR, 9);
    zpv_restore(ZPV_PT_GR + 1, 10);
    zpv_restore(ZPV_PT_GR + 2, 11);
    zpv_pt_add(ZPV_PT_ACC, ZPV_PT_ACC, ZPV_PT_GR);
    // challenge
    zpv_hn = 0;
    let a = bufaddr(zpv_hb);
    store8(a, 4);
    zpv_st(a + 1, SK_GX, 1);
    zpv_st(a + 33, SK_GY, 1);
    zpv_hn = 65;
    zpv_hash_affine(0, 1);
    zpv_hash_affine(4, 5);
    zpv_hash_affine(2, 3);
    zpv_restore(ZPV_PT_G, 6);
    zpv_restore(ZPV_PT_G + 1, 7);
    zpv_restore(ZPV_PT_G + 2, 8);
    zpv_hash_jacobian(ZPV_PT_G);
    zpv_hash_jacobian(ZPV_PT_ACC);
    keccak256_mem(a, zpv_hn);
    zpv_ld(ZPV_S0, bufaddr(kout));
    ct_sc_reduce(ZPV_S1, ZPV_S0);
    return ct_sk_eq(ZPV_S1, ZPV_SC);
}
@legacy;
