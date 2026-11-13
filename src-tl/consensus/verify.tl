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
// A batch is one two-pairing check over all its certificates: each one's
// attestation sums (s1 + r s2, H1 + r H2) weighted by a random 64-bit
// coefficient (getrandom), summed, then checked as one; a failed batch says
// only that some certificate is bad (check them one by one).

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

const CWV_S1 = 8150;
const CWV_S2 = 8152;
const CWV_J1 = 8154;
const CWV_J2 = 8157;
const CWV_J3 = 8160;
const CWV_H1 = 8163;
const CWV_SA = 8165;
const CWV_HA = 8167;
var cwv_rb: [u8; 96];

// Decompress and subgroup-check the 48-byte signature at sig into affine a
// and projective j; 1 ok.
fn cwv_g1(sig: u64, a: u64, j: u64) -> u64 {
    cwv_load(CWV_SIG, sig, 48);
    if g1_decompress(a, CWV_SIG) != 1 {
        return 0;
    }
    ct_g1_from_affine(j, a);
    return g1_in_subgroup(j);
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
    // H1 + r H2
    cwv_hash(cw_kind, cw_msg, cw_msglen);
    ct_fp_copy(CWV_H1, H_T + 32);
    ct_fp_copy(CWV_H1 + 1, H_T + 33);
    cwv_hash(3, cw_round, cw_roundlen);
    ct_g1_from_affine(CWV_J3, H_T + 32);
    g1_mul_u64_pub(CWV_J3, CWV_J3, r);
    ct_g1_from_affine(H_P + 6, CWV_H1);
    ct_g1_add(H_P + 9, H_P + 6, CWV_J3);
    ct_g1_to_affine(CWV_HA, H_P + 9);
    // s1 + r s2
    g1_mul_u64_pub(CWV_J2, CWV_J2, r);
    ct_g1_add(H_P + 6, CWV_J1, CWV_J2);
    if ct_g1_to_affine(CWV_SA, H_P + 6) == 1 {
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

const CWV_BS = 8180;
const CWV_BH = 8183;
const CWV_BT = 8186;
const CWV_BU = 8189;
var cwv_bn: u64;
var cwv_rnd8: [u8; 8];

fn cwv_batch_reset() -> u64 {
    cwv_bn = 0;
    return 0;
}

fn cwv_batch_add() -> u64 {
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
    // the batch coefficient
    syscall6(318, bufaddr(cwv_rnd8), 8, 0, 0, 0, 0);
    let c = load64(bufaddr(cwv_rnd8)) | 1;
    // c (H1 + r H2)
    cwv_hash(cw_kind, cw_msg, cw_msglen);
    ct_fp_copy(CWV_H1, H_T + 32);
    ct_fp_copy(CWV_H1 + 1, H_T + 33);
    cwv_hash(3, cw_round, cw_roundlen);
    ct_g1_from_affine(CWV_J3, H_T + 32);
    g1_mul_u64_pub(CWV_J3, CWV_J3, r);
    ct_g1_from_affine(CWV_BT, CWV_H1);
    ct_g1_add(CWV_BU, CWV_BT, CWV_J3);
    g1_mul_u64_pub(CWV_BU, CWV_BU, c);
    if cwv_bn == 0 {
        ct_g1_copy(CWV_BH, CWV_BU);
    } else {
        ct_g1_add(CWV_BT, CWV_BH, CWV_BU);
        ct_g1_copy(CWV_BH, CWV_BT);
    }
    // c (s1 + r s2)
    g1_mul_u64_pub(CWV_J2, CWV_J2, r);
    ct_g1_add(CWV_BU, CWV_J1, CWV_J2);
    g1_mul_u64_pub(CWV_BU, CWV_BU, c);
    if cwv_bn == 0 {
        ct_g1_copy(CWV_BS, CWV_BU);
    } else {
        ct_g1_add(CWV_BT, CWV_BS, CWV_BU);
        ct_g1_copy(CWV_BS, CWV_BT);
    }
    cwv_bn = cwv_bn + 1;
    return 1;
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
    ct_g1_to_affine(CWV_HA, CWV_BH);
    if ct_g1_to_affine(CWV_SA, CWV_BS) == 1 {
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

