// Zone precompiles: Chaum-Pedersen DLOG-equality verification on secp256k1
// for encrypted deposits, the tl0 twin of tempoxyz/zones
// crates/precompiles/src/chaum_pedersen.rs (d62366c5, k256 0.13.4).
//
// Build: crypto/keccak.tl crypto/keccak_f.tl crypto/secp256k1.tl
// spf/zpc_chaum_pedersen.tl. Pure; works on public data (proof, points),
// so it may branch. Uses skf slots 424..429 (free in secp256k1.tl and
// below secp256k1_sign.tl's 430..) and PT_R, PT_ACC, PT_GR, PT_G.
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
const ZPV_S0 = 424;
const ZPV_S1 = 425;
const ZPV_S2 = 426;
const ZPV_S3 = 427;
const ZPV_SS = 428;
const ZPV_SC = 429;

var zpv_pts: [u64; 96];
var zpv_hb: [u8; 400];
var zpv_hn: u64;

// slot d = the 32 big-endian bytes at a (not reduced).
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

fn zpv_save(i: u64, slot: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        zpv_pts[i * 8 + k] = skf[slot * 8 + k];
        k = k + 1;
    }
    return 0;
}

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

// PT_R = the affine point zpv_pts[xi], zpv_pts[yi].
fn zpv_set_r(xi: u64, yi: u64) -> u64 {
    zpv_restore(PT_R, xi);
    zpv_restore(PT_R + 1, yi);
    ct_sk_copy(PT_R + 2, SK_ONE);
    return 0;
}

// zpv_pts[i..i+3] = PT_ACC (Jacobian).
fn zpv_save_acc(i: u64) -> u64 {
    zpv_save(i, PT_ACC);
    zpv_save(i + 1, PT_ACC + 1);
    zpv_save(i + 2, PT_ACC + 2);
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
    ec_shamir(ZPV_SS, ZPV_S3);
    zpv_save_acc(6);
    // A = s*eph
    zpv_set_r(0, 1);
    ec_shamir(SK_ZERO, ZPV_SS);
    zpv_save_acc(9);
    // R2 = (-c)*ss + A
    zpv_set_r(2, 3);
    ec_shamir(SK_ZERO, ZPV_S3);
    zpv_restore(PT_GR, 9);
    zpv_restore(PT_GR + 1, 10);
    zpv_restore(PT_GR + 2, 11);
    pt_add(PT_ACC, PT_ACC, PT_GR);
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
    zpv_restore(PT_G, 6);
    zpv_restore(PT_G + 1, 7);
    zpv_restore(PT_G + 2, 8);
    zpv_hash_jacobian(PT_G);
    zpv_hash_jacobian(PT_ACC);
    keccak256_mem(a, zpv_hn);
    zpv_ld(ZPV_S0, bufaddr(kout));
    ct_sc_reduce(ZPV_S1, ZPV_S0);
    return ct_sk_eq(ZPV_S1, ZPV_SC);
}
