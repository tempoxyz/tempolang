// Share keys and partial signatures of Tempo's bls12381_threshold::vrf
// (MinSig: signatures in G1, keys in G2), the signing side of
// consensus/verify.tl. Build after verify.tl (and codec.tl).
//
//   cws_poly(coef, t)        the DKG public polynomial: t compressed G2
//                            coefficients (96 bytes each) at coef, as
//                            genesis extraData and each DKG outcome carry
//                            them (coefficient 0 is the network identity)
//   cws_share_pk(i, out)     participant i's share key, the polynomial at
//                            x = i + 1 (Horner over G2), 96 bytes into out
//   cws_set_share(sk)        our share's 32-byte big-endian scalar
//   cws_my_pk(out)           sk * G2, to check the share against the
//                            polynomial
//   cws_sign(k, msg, mlen, out)
//                            48-byte partial signature into out over
//                            union_unique(ns || suffix_k, msg) (k as in
//                            cwv_init: 0 notarize, 1 nullify, 2 finalize,
//                            3 seed), deterministic, as commonware's
//                            partial_sign_message
//   cws_vote(out, kind, epoch, view, parent, dig, me)
//                            a signed Vote (vote and seed signatures) in
//                            commonware's encoding into out; its length
//
// Slots 8110..8149 (verify.tl uses 8150..8169).

const CWS_ACC = 8110;
const CWS_TMP = 8116;
const CWS_AFF = 8122;
const CWS_RAW = 8126;
const CWS_X = 8128;
const CWS_SK = 8130;
const CWS_G1 = 8132;
const CWS_G1B = 8135;
const CWS_G1A = 8138;
const CWS_G1R = 8140;

var cws_coef: u64;
var cws_t: u64;
var cws_msg: u64;
var cws_have_sk: u64;

fn cws_poly(coef: u64, t: u64) -> u64 {
    cws_coef = coef;
    cws_t = t;
    return 0;
}

// Big-endian bytes of raw slot s (nb bytes, nb <= 48) into out.
fn cws_raw_bytes(s: u64, out: u64, nb: u64) -> u64 {
    let b = 0;
    while b < nb fuel 48 {
        let bit = (nb - 1 - b) * 8;
        let li = bit / BFP_LW;
        let sh = bit % BFP_LW;
        let v = fe[s * NL + li] >> sh;
        if sh > BFP_LW - 8 && li < NL - 1 {
            v = v | (fe[s * NL + li + 1] << (BFP_LW - sh));
        }
        store8(out + b, v & 255);
        b = b + 1;
    }
    return 0;
}

// Decompress coefficient j into affine CWS_AFF; 1 ok.
fn cws_coef_load(j: u64) -> u64 {
    let a = cws_coef + 96 * j;
    cwv_load(CWS_RAW, a, 48);
    cwv_load(CWS_RAW + 1, a + 48, 48);
    if g2_decompress(CWS_AFF, CWS_RAW) != 1 {
        return 0;
    }
    return 1;
}

// Projective G2 point p compressed into 96 bytes at out.
fn cws_g2_out(p: u64, out: u64) -> u64 {
    let inf = ct_g2_to_affine(CWS_AFF, p);
    g2_compress(CWS_RAW, CWS_AFF, inf);
    cws_raw_bytes(CWS_RAW, out, 48);
    cws_raw_bytes(CWS_RAW + 1, out + 48, 48);
    return 0;
}

fn cws_share_pk(i: u64, out: u64) -> u64 {
    if cws_t == 0 {
        return 0;
    }
    fp_zero_raw(CWS_X);
    fe[CWS_X * NL] = i + 1;
    if cws_coef_load(cws_t - 1) == 0 {
        return 0;
    }
    ct_g2_from_affine(CWS_ACC, CWS_AFF);
    let j = cws_t - 1;
    while j > 0 fuel 64 {
        j = j - 1;
        ct_g2_mul(CWS_ACC, CWS_ACC, CWS_X);
        if cws_coef_load(j) == 0 {
            return 0;
        }
        ct_g2_from_affine(CWS_TMP, CWS_AFF);
        ct_g2_add(CWS_TMP, CWS_ACC, CWS_TMP);
        ct_g2_copy(CWS_ACC, CWS_TMP);
    }
    cws_g2_out(CWS_ACC, out);
    return 1;
}

fn cws_set_share(sk: u64) -> u64 {
    cwv_load(CWS_SK, sk, 32);
    cws_have_sk = 1;
    return 0;
}

// Our share's public key sk * G2 into out (96 bytes).
fn cws_my_pk(out: u64) -> u64 {
    ct_g2_from_affine(CWS_TMP, S_G2GEN);
    ct_g2_mul(CWS_ACC, CWS_TMP, CWS_SK);
    cws_g2_out(CWS_ACC, out);
    return 0;
}

fn cws_sign(k: u64, msg: u64, mlen: u64, out: u64) -> u64 {
    if cws_have_sk == 0 {
        return 0;
    }
    cwv_hash(k, msg, mlen);
    ct_g1_from_affine(CWS_G1, H_T + 32);
    ct_g1_mul(CWS_G1B, CWS_G1, CWS_SK);
    let inf = ct_g1_to_affine(CWS_G1A, CWS_G1B);
    g1_compress(CWS_G1R, CWS_G1A, inf);
    cws_raw_bytes(CWS_G1R, out, 48);
    return 1;
}

fn cws_vote(out: u64, kind: u64, epoch: u64, view: u64, parent: u64, dig: u64, me: u64) -> u64 {
    if cws_msg == 0 {
        cws_msg = arena_alloc(256);
    }
    let vs = cws_msg + 128;
    let ss = cws_msg + 176;
    let mlen = 0;
    if kind == CW_NULLIFY {
        mlen = cw_encode_round(cws_msg, 0, epoch, view);
    } else {
        mlen = cw_encode_proposal(cws_msg, 0, epoch, view, parent, dig);
    }
    if cws_sign(kind, cws_msg, mlen, vs) == 0 {
        return 0;
    }
    let rl = cw_encode_round(cws_msg + 64, 0, epoch, view);
    cws_sign(3, cws_msg + 64, rl, ss);
    return cw_encode_vote(out, kind, epoch, view, parent, dig, me, vs, ss);
}
