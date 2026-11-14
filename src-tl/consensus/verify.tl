// BLS verification of commonware simplex votes and certificates (tl0), over
// lane/crypto's MinSig primitives (crypto/bls12381_*.tl, read-only):
// Tempo's bls12381_threshold::vrf scheme signs every vote twice with the
// signer's share, the vote under namespace || suffix and the seed (the
// round) under namespace || "_SEED"; a certificate carries both recovered
// signatures, checked against the network identity (the group key).
//
// Build after the crypto files (rt, sha256, bls12381_consts,
// bls12381_h2c_consts, fp, fpmul, tower, curve, codec, pairing, h2c, fr) and
// consensus/codec.tl. Keys are compressed G2 points (96 bytes), at addresses.
//   cwv_init(ns, nslen)      once: crypto tables and the four namespaces
//   cwv_vote(pk)             the last cw_decode_vote'd vote, both signatures
//   cwv_cert(identity)       the last cw_decode_cert'd certificate
//   cwv_seed(identity, epoch, view, seed)   a 48-byte seed signature alone
// Each returns 1 when both signatures verify. cwv_n counts pairings checks.
// The two signatures of an attestation share the signer's key, so they are
// checked together: e(s1 + r s2, g2) == e(H1 + r H2, pk) with r a 64-bit
// coefficient bound to both signatures (sha256 of them), one two-pairing
// check instead of two (cwv_n counts it once).
//   cwv_batch_reset()          an empty batch of certificates
//   cwv_batch_add() -> 1       adds the last cw_decode_cert'd certificate
//                              (0: a signature does not decode or is not
//                              in the subgroup)
//   cwv_batch_check(identity)  1 when every certificate added verifies
// A batch is one two-pairing check over all its certificates: each
// signature gets its own random 64-bit coefficient (getrandom), and
// e(sum a_i s_i, g2) == e(h_eff sum a_i Q_i, identity) with Q_i its
// message's hash before cofactor clearing (clearing is linear, so it is
// done once, exactly); both sums are multi-scalar multiplications (bucket
// method) in cwv_batch_check. Each signature is still decoded and
// subgroup-checked on its own in cwv_batch_add. A failed batch says only
// that some certificate is bad (check them one by one). At most CWV_BMAX
// certificates (cwv_batch_add returns 0 past that).

const CWV_SIG = 8100;
const CWV_SEED = 8101;
const CWV_PK = 8102;

var cwv_ns: u64;
var cwv_nslen: [u64; 4];
var cwv_n: u64;
var cwv_ready: u64;
var cwv_suffix: [u8; 40] = "_NOTARIZE_NULLIFY__FINALIZE_SEED________";

// Namespace k (0 notarize, 1 nullify, 2 finalize, 3 seed) at cwv_ns + 64 k.
fn cwv_init(ns: u64, nslen: u64) -> u64 {
    if cwv_ready == 0 {
        bls_init();
        curve_init();
        pairing_init();
        h2c_init();
        cwv_ns = arena_alloc(256);
        cwv_ready = 1;
    }
    let k = 0;
    while k < 4 fuel 4 {
        let a = cwv_ns + 64 * k;
        let i = 0;
        while i < nslen fuel 48 {
            store8(a + i, load8(ns + i));
            i = i + 1;
        }
        let off = 0;
        let sl = 9;
        if k == 1 {
            off = 9;
            sl = 8;
        } else if k == 2 {
            off = 18;
            sl = 9;
        } else if k == 3 {
            off = 27;
            sl = 5;
        }
        let j = 0;
        while j < sl fuel 9 {
            store8(a + nslen + j, cwv_suffix[off + j]);
            j = j + 1;
        }
        cwv_nslen[k] = nslen + sl;
        k = k + 1;
    }
    return 0;
}

// Raw slot d from n big-endian bytes at a.
fn cwv_load(d: u64, a: u64, n: u64) -> u64 {
    fp_zero_raw(d);
    let i = 0;
    while i < n fuel 48 {
        let b = load8(a + i);
        fp_push_hex(d, b >> 4);
        fp_push_hex(d, b & 15);
        i = i + 1;
    }
    return 0;
}

fn cwv_pair(sig: u64, pk: u64, k: u64, msg: u64, mlen: u64) -> u64 {
    cwv_load(CWV_SIG, sig, 48);
    cwv_load(CWV_PK, pk, 48);
    cwv_load(CWV_PK + 1, pk + 48, 48);
    cwv_n = cwv_n + 1;
    return minsig_verify_ns(CWV_SIG, CWV_PK, cwv_ns + 64 * k, cwv_nslen[k], msg, mlen);
}

// H(union_unique(ns_k, msg)) into H_T + 32 (affine G1), as minsig_verify_ns.
fn cwv_hash(k: u64, msg: u64, mlen: u64) -> u64 {
    let ns = cwv_ns + 64 * k;
    let nslen = cwv_nslen[k];
    let vb = h2c_buf + 512;
    let v = nslen;
    let n = 0;
    while v >= 128 fuel 10 {
        store8(vb + n, (v & 127) | 128);
        v = v >> 7;
        n = n + 1;
    }
    store8(vb + n, v);
    let ub = h2c_buf + 256;
    xmd3(vb, n + 1, ns, nslen, msg, mlen, h2c_dstpop, 43, 128, ub);
    h2c_field_from_uniform(H_T + 30, ub);
    h2c_finish(H_T + 32, H_T + 30);
    return 0;
}

// The same hash before cofactor clearing, projective at d (3 slots).
fn cwv_hashq(k: u64, msg: u64, mlen: u64, d: u64) -> u64 {
    let ns = cwv_ns + 64 * k;
    let nslen = cwv_nslen[k];
    let vb = h2c_buf + 512;
    let v = nslen;
    let n = 0;
    while v >= 128 fuel 10 {
        store8(vb + n, (v & 127) | 128);
        v = v >> 7;
        n = n + 1;
    }
    store8(vb + n, v);
    let ub = h2c_buf + 256;
    xmd3(vb, n + 1, ns, nslen, msg, mlen, h2c_dstpop, 43, 128, ub);
    h2c_field_from_uniform(H_T + 30, ub);
    h2c_q(d, H_T + 30);
    return 0;
}

const CWV_S1 = 8150;
const CWV_S2 = 8152;
const CWV_J1 = 8154;
const CWV_J2 = 8157;
const CWV_J3 = 8160;
const CWV_Q2 = 8163;
const CWV_SA = 8166;
const CWV_HA = 8168;
var cwv_rb: [u8; 96];

// Subgroup check of the affine point a (on the curve, not infinity): the
// endomorphism test of g1_in_subgroup, sigma(a) = -x^2 a, with x^2 a in
// Jacobian coordinates (cheaper doublings) by one double-and-add chain over
// x^2 (128 bits) adding a in mixed form. Doubling has no exceptional case
// (G1's curve has no point of order 2); an addition acc + a is exceptional
// only when acc = k a = +-a or infinity for some 1 < k < 2^128, which no
// point of order r allows, so such a point is refused there. 1 ok.
const CWV_SG = T_SG + 30;
const CWV_X2H = 0xac45a4010001a402;
const CWV_X2L = 0x0000000100000000;
fn cwv_in_subgroup(a: u64) -> u64 {
    let x = CWV_SG;
    let y = CWV_SG + 1;
    let z = CWV_SG + 2;
    let t0 = CWV_SG + 3;
    let t1 = CWV_SG + 4;
    let t2 = CWV_SG + 5;
    let t3 = CWV_SG + 6;
    let t4 = CWV_SG + 7;
    let t5 = CWV_SG + 8;
    let t6 = CWV_SG + 9;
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
            bit = (CWV_X2H >> (i - 64)) & 1;
        } else {
            bit = (CWV_X2L >> i) & 1;
        }
        if bit == 1 {
            // madd-2007-bl: 7M + 4S
            ct_fp_sqr(t0, z);
            ct_fp_mul(t1, a, t0);
            ct_fp_mul(t2, a + 1, z);
            ct_fp_mul(t2, t2, t0);
            ct_fp_sub(t1, t1, x);
            if ct_fp_is_zero(t1) == 1 {
                return 0;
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
    if ct_fp_is_zero(z) == 1 {
        return 0;
    }
    // x^2 a == (beta x_a, -y_a): X == beta x_a Z^2, Y == -y_a Z^3
    ct_fp_sqr(t0, z);
    ct_fp_mul(t1, a, S_BETA);
    ct_fp_mul(t1, t1, t0);
    if ct_fp_eq(x, t1) == 0 {
        return 0;
    }
    ct_fp_mul(t0, t0, z);
    ct_fp_neg(t1, a + 1);
    ct_fp_mul(t1, t1, t0);
    return ct_fp_eq(y, t1);
}

// Decompress and subgroup-check the 48-byte signature at sig into affine a
// and projective j; 1 ok.
fn cwv_g1(sig: u64, a: u64, j: u64) -> u64 {
    cwv_load(CWV_SIG, sig, 48);
    if g1_decompress(a, CWV_SIG) != 1 {
        return 0;
    }
    ct_g1_from_affine(j, a);
    return cwv_in_subgroup(a);
}

fn cwv_both(pk: u64) -> u64 {
    cwv_load(CWV_PK, pk, 48);
    cwv_load(CWV_PK + 1, pk + 48, 48);
    let lt = bls_pk_lines(CWV_PK);
    if lt == 0 {
        return 0;
    }
    if cwv_g1(cw_vsig, CWV_S1, CWV_J1) != 1 || cwv_g1(cw_ssig, CWV_S2, CWV_J2) != 1 {
        return 0;
    }
    let i = 0;
    while i < 48 fuel 48 {
        cwv_rb[i] = load8(cw_vsig + i);
        cwv_rb[48 + i] = load8(cw_ssig + i);
        i = i + 1;
    }
    sha256_mem(bufaddr(cwv_rb), 96);
    let r = 1;
    i = 0;
    while i < 8 fuel 8 {
        r = (r << 8) | s2out[i];
        i = i + 1;
    }
    r = r | 1;
    // H1 + r H2 = h_eff (Q1 + r Q2), one cofactor clearing
    cwv_hashq(cw_kind, cw_msg, cw_msglen, CWV_J3);
    cwv_hashq(3, cw_round, cw_roundlen, CWV_Q2);
    g1_mul_u64_pub(CWV_Q2, CWV_Q2, r);
    ct_g1_add(H_P + 6, CWV_J3, CWV_Q2);
    g1_mul_u64_pub(H_P + 6, H_P + 6, H_EFF_G1);
    h2c_to_affine_pub(CWV_HA, H_P + 6);
    // s1 + r s2
    g1_mul_u64_pub(CWV_J2, CWV_J2, r);
    ct_g1_add(H_P + 6, CWV_J1, CWV_J2);
    if h2c_to_affine_pub(CWV_SA, H_P + 6) == 1 {
        return 0;
    }
    ct_fp_copy(PAIR_P, CWV_SA);
    ct_fp_neg(PAIR_P + 1, CWV_SA + 1);
    ct_fp_copy(PAIR_P + 2, CWV_HA);
    ct_fp_copy(PAIR_P + 3, CWV_HA + 1);
    bl_lb[0] = bl_gen_lines();
    bl_lb[1] = lt;
    cwv_n = cwv_n + 1;
    return pairing_check_multi(2);
}

fn cwv_vote(pk: u64) -> u64 {
    return cwv_both(pk);
}

fn cwv_cert(identity: u64) -> u64 {
    return cwv_both(identity);
}

// A seed signature (48 bytes at seed) of round (epoch, view) against the
// identity: 1 when it verifies. A seed recovered from votes whose partials
// were not checked yet must pass this before it elects a leader.
var cwv_rnd: [u8; 32];
fn cwv_seed(identity: u64, epoch: u64, view: u64, seed: u64) -> u64 {
    let n = cw_encode_round(bufaddr(cwv_rnd), 0, epoch, view);
    return cwv_pair(seed, identity, 3, bufaddr(cwv_rnd), n);
}


// --- batches -------------------------------------------------------------------

// Per certificate i: points 4i (s1), 4i+1 (s2), 4i+2 (Q1), 4i+3 (Q2),
// projective, NL limbs per coordinate (CWV_PW = 3 NL), in cwv_bp; coefficients a_i (s1, Q1)
// and b_i (s2, Q2) at cwv_bsc[2i], cwv_bsc[2i + 1]. Buckets in cwv_bk.
const CWV_BMAX = 64;
const CWV_PW = 18;
const CWV_BS = 8180;
const CWV_BH = 8183;
const CWV_BT = 8186;
const CWV_BU = 8189;
// buckets, running and window sums: the threshold MSM's scratch slots
// (bls12381_fr.tl; only live inside one call of either)
const CWV_BKT = TH_BKT;
const CWV_RUN = TH_MSMT;
const CWV_SUM = TH_MSMT + 3;
var cwv_bn: u64;
var cwv_rnd8: [u8; 16];
var cwv_bp: [u64; 4608];
var cwv_bsc: [u64; 128];
var cwv_bke: [u64; 64];

fn cwv_batch_reset() -> u64 {
    cwv_bn = 0;
    return 0;
}

// Point slot s (3 slots) into array a at element e, and back.
fn cwv_put(e: u64, s: u64) -> u64 {
    let i = 0;
    while i < CWV_PW fuel 18 {
        cwv_bp[e * CWV_PW + i] = fe[s * NL + i];
        i = i + 1;
    }
    return 0;
}

fn cwv_get(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < CWV_PW fuel 18 {
        fe[s * NL + i] = cwv_bp[e * CWV_PW + i];
        i = i + 1;
    }
    return 0;
}

fn cwv_batch_add() -> u64 {
    if cwv_bn >= CWV_BMAX {
        return 0;
    }
    if cwv_g1(cw_vsig, CWV_S1, CWV_J1) != 1 || cwv_g1(cw_ssig, CWV_S2, CWV_J2) != 1 {
        return 0;
    }
    // the two coefficients
    syscall6(318, bufaddr(cwv_rnd8), 16, 0, 0, 0, 0);
    let i = 2 * cwv_bn;
    cwv_bsc[i] = load64(bufaddr(cwv_rnd8)) | 1;
    cwv_bsc[i + 1] = load64(bufaddr(cwv_rnd8) + 8) | 1;
    cwv_hashq(cw_kind, cw_msg, cw_msglen, CWV_J3);
    cwv_hashq(3, cw_round, cw_roundlen, CWV_Q2);
    let e = 4 * cwv_bn;
    cwv_put(e, CWV_J1);
    cwv_put(e + 1, CWV_J2);
    cwv_put(e + 2, CWV_J3);
    cwv_put(e + 3, CWV_Q2);
    cwv_bn = cwv_bn + 1;
    return 1;
}

// d = sum_j k_j P_j over the batch's signatures (side 0) or hashes (side
// 1), k_j its coefficients: windows of w bits from the top, each one's
// points summed into 2^w - 1 buckets by digit and the buckets combined by
// running sums; w minimizes the additions for the batch's size.
fn cwv_msm(side: u64, d: u64) -> u64 {
    let n = 2 * cwv_bn;
    let w = 1;
    let best = 0;
    let c = 1;
    while c <= 6 fuel 6 {
        let nb = (1 << c) - 1;
        let cost = ((64 + c - 1) / c) * (((n * nb) << 6 >> c) + (nb << 7)) + (64 << 6);
        if c == 1 || cost < best {
            best = cost;
            w = c;
        }
        c = c + 1;
    }
    let nb = (1 << w) - 1;
    let have = 0;
    let j = (64 + w - 1) / w;
    while j > 0 fuel 64 {
        j = j - 1;
        if have == 1 {
            let k = 0;
            while k < w fuel 6 {
                ct_g1_dbl(d, d);
                k = k + 1;
            }
        }
        let b = 1;
        while b <= nb fuel 63 {
            cwv_bke[b] = 0;
            b = b + 1;
        }
        let p = 0;
        while p < n fuel 128 {
            let g = (cwv_bsc[p] >> (j * w)) & nb;
            if g != 0 {
                let e = 4 * (p >> 1) + 2 * side + (p & 1);
                let bk = CWV_BKT + 3 * (g - 1);
                if cwv_bke[g] == 0 {
                    cwv_get(bk, e);
                    cwv_bke[g] = 1;
                } else {
                    cwv_get(CWV_BT, e);
                    ct_g1_add(bk, bk, CWV_BT);
                }
            }
            p = p + 1;
        }
        // sum_b b * bucket_b = sum over b of (bucket_nb + ... + bucket_b)
        let hr = 0;
        let hs = 0;
        b = nb;
        while b > 0 fuel 63 {
            if cwv_bke[b] == 1 {
                if hr == 1 {
                    ct_g1_add(CWV_RUN, CWV_RUN, CWV_BKT + 3 * (b - 1));
                } else {
                    ct_g1_copy(CWV_RUN, CWV_BKT + 3 * (b - 1));
                    hr = 1;
                }
            }
            if hr == 1 {
                if hs == 1 {
                    ct_g1_add(CWV_SUM, CWV_SUM, CWV_RUN);
                } else {
                    ct_g1_copy(CWV_SUM, CWV_RUN);
                    hs = 1;
                }
            }
            b = b - 1;
        }
        if hs == 1 {
            if have == 1 {
                ct_g1_add(d, d, CWV_SUM);
            } else {
                ct_g1_copy(d, CWV_SUM);
                have = 1;
            }
        }
    }
    if have == 0 {
        ct_g1_set_inf(d);
    }
    return 0;
}

fn cwv_batch_check(identity: u64) -> u64 {
    if cwv_bn == 0 {
        return 0;
    }
    cwv_load(CWV_PK, identity, 48);
    cwv_load(CWV_PK + 1, identity + 48, 48);
    let lt = bls_pk_lines(CWV_PK);
    if lt == 0 {
        return 0;
    }
    cwv_msm(0, CWV_BS);
    cwv_msm(1, CWV_BH);
    g1_mul_u64_pub(CWV_BH, CWV_BH, H_EFF_G1);
    h2c_to_affine_pub(CWV_HA, CWV_BH);
    if h2c_to_affine_pub(CWV_SA, CWV_BS) == 1 {
        return 0;
    }
    ct_fp_copy(PAIR_P, CWV_SA);
    ct_fp_neg(PAIR_P + 1, CWV_SA + 1);
    ct_fp_copy(PAIR_P + 2, CWV_HA);
    ct_fp_copy(PAIR_P + 3, CWV_HA + 1);
    bl_lb[0] = bl_gen_lines();
    bl_lb[1] = lt;
    cwv_n = cwv_n + 1;
    return pairing_check_multi(2);
}
