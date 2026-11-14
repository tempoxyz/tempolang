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
//   cwv_known(m, n)          1 for the bytes of one cwv_cert verified lately
//   cwv_seed(identity, epoch, view, seed)   a 48-byte seed signature alone
// Each returns 1 when both signatures verify. cwv_n counts pairings checks.
// The two signatures of an attestation share the signer's key, so they are
// checked together: e(s1 + r s2, g2) == e(H1 + r H2, pk) with r = b + c
// lambda bound to both signatures (32-bit b, c from sha256 of them; lambda
// = -x^2, phi's eigenvalue on G1), r s2 = b s2 + c phi(s2) in one chain of
// 32 doublings, one two-pairing check instead of two (cwv_n counts it
// once). cwv_both_lt(lt) is the same for the decoded certificate against a
// line table (node/fin.tl).
//   cwv_batch_reset()          an empty batch of certificates
//   cwv_batch_add() -> 1       adds the last cw_decode_cert'd certificate
//                              (0: a signature does not decode or is not
//                              in the subgroup)
//   cwv_batch_check(identity)  1 when every certificate added verifies
// A batch is one two-pairing check over all its certificates: each
// signature gets its own random coefficient a = b + c lambda (b, c 32-bit
// strings of window digits, getrandom, drawn at the check), and
// e(sum a_i s_i, g2) == e(h_eff sum a_i Q_i, identity) with Q_i its
// message's hash before cofactor clearing (clearing is linear, so it is
// done once, exactly); both sums are bucket-method multi-scalar
// multiplications over s, phi(s) and Q, phi(Q) (cwv_msm). Each signature
// is still decoded and subgroup-checked on its own in cwv_batch_add (a
// point of order 3 added to a signature is invisible to the pairings). A
// bad signature passes with probability at most 2^-64; why, and what is
// not batched: docs/ARCHITECTURE.md (catch-up). A failed batch says only
// that some certificate is bad (check them one by one). At most CWV_BMAX
// certificates (cwv_batch_add returns 0 past that). Message hashes are
// cached (cwv_hashq).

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
    // the cached hashes are under the namespaces being replaced
    cwv_hcache_clear();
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

// --- hashes before cofactor clearing, cached ----------------------------------

// The last CWV_HCN distinct (k, msg) hashed by cwv_hashq with msg at most
// CWV_HCL bytes, with their points: every validator's vote on a proposal
// signs the same two messages (the proposal, and the round for the seed),
// and the notarization, nullification and finalization of a round share
// the seed's. A hit compares every byte of the message, so it gives exactly
// what hashing would. cwv_hchit counts hits; cwv_hcoff = 1 turns the
// cache off (benchmarks).
const CWV_HCN = 16;
const CWV_HCL = 128;
var cwv_hck: [u64; 16];
var cwv_hcm: [u8; 2048];
var cwv_hcq: [u64; 288];
var cwv_hcnext: u64;
var cwv_hchit: u64;
var cwv_hcoff: u64;

fn cwv_hcache_clear() -> u64 {
    let e = 0;
    while e < CWV_HCN fuel 16 {
        cwv_hck[e] = 0;
        e = e + 1;
    }
    return 0;
}

fn cwv_memeq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 16 {
        if load64(a + i) != load64(b + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < n fuel 8 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The same hash before cofactor clearing, projective at d (3 slots):
// map(u0) + map(u1), whose h_eff multiple is H.
fn cwv_hashq(k: u64, msg: u64, mlen: u64, d: u64) -> u64 {
    let key = (1 << 40) | (k << 32) | mlen;
    if mlen <= CWV_HCL && cwv_hcoff == 0 {
        let e = 0;
        while e < CWV_HCN fuel 16 {
            if cwv_hck[e] == key && cwv_memeq(bufaddr(cwv_hcm) + CWV_HCL * e, msg, mlen) == 1 {
                let i = 0;
                while i < CWV_PW fuel 18 {
                    fe[d * NL + i] = cwv_hcq[e * CWV_PW + i];
                    i = i + 1;
                }
                cwv_hchit = cwv_hchit + 1;
                return 0;
            }
            e = e + 1;
        }
    }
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
    if mlen <= CWV_HCL && cwv_hcoff == 0 {
        let e = cwv_hcnext;
        cwv_hck[e] = 0;
        let i = 0;
        while i < mlen fuel 128 {
            store8(bufaddr(cwv_hcm) + CWV_HCL * e + i, load8(msg + i));
            i = i + 1;
        }
        i = 0;
        while i < CWV_PW fuel 18 {
            cwv_hcq[e * CWV_PW + i] = fe[d * NL + i];
            i = i + 1;
        }
        cwv_hck[e] = key;
        cwv_hcnext = (e + 1) % CWV_HCN;
    }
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
const CWV_BS = 8180;
const CWV_BH = 8183;
const CWV_BT = 8186;
const CWV_BU = 8189;
// buckets, running and window sums: the threshold MSM's scratch slots
// (bls12381_fr.tl; only live inside one call of either); cwv_both's
// table for cwv_glv and its result in the same buckets
const CWV_BKT = TH_BKT;
const CWV_RUN = TH_MSMT;
const CWV_SUM = TH_MSMT + 3;
const CWV_GT = TH_BKT;
const CWV_GA = TH_BKT + 9;
const CWV_PW = 18;
var cwv_rb: [u8; 96];

// Subgroup check of the affine point a (on the curve, not infinity): the
// endomorphism test of g1_in_subgroup, sigma(a) = -x^2 a, with x^2 a in
// Jacobian coordinates (cheaper doublings) by one double-and-add chain over
// x^2 adding a in mixed form (g1_mul_x2_jac, which refuses the points that
// meet an exceptional addition: none of order r does). 1 ok.
const CWV_SG = T_SG + 30;
fn cwv_in_subgroup(a: u64) -> u64 {
    let x = CWV_SG;
    let y = CWV_SG + 1;
    let z = CWV_SG + 2;
    let t0 = CWV_SG + 3;
    let t1 = CWV_SG + 4;
    if g1_mul_x2_jac(x, a, t0) == 0 {
        return 0;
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

// phi(s) = (beta X : Y : Z) into d: the endomorphism of cwv_in_subgroup,
// [lambda] on G1 with lambda = -x^2 mod r (lambda^2 + lambda + 1 = 0 mod r).
fn cwv_phi(d: u64, s: u64) -> u64 {
    ct_fp_mul(d, s, S_BETA);
    ct_fp_copy(d + 1, s + 1);
    ct_fp_copy(d + 2, s + 2);
    return 0;
}

// d = b p + c phi(p) for the projective point p and public b, c < 2^32:
// one chain of 32 doublings over the joint bits of b and c, adding from
// the table p, phi(p), p + phi(p) at t (9 slots); d, p, t distinct. On G1
// that is (b + c lambda) p, a 64-bit-entropy multiplier for half the
// doublings of a 64-bit scalar.
fn cwv_glv(d: u64, p: u64, b: u64, c: u64, t: u64) -> u64 {
    ct_g1_copy(t, p);
    cwv_phi(t + 3, p);
    ct_g1_add(t + 6, t, t + 3);
    ct_g1_set_inf(d);
    let have = 0;
    let i = 32;
    while i > 0 fuel 32 {
        i = i - 1;
        if have == 1 {
            ct_g1_dbl(d, d);
        }
        let s = ((b >> i) & 1) | (((c >> i) & 1) << 1);
        if s != 0 {
            if have == 1 {
                ct_g1_add(d, d, t + 3 * (s - 1));
            } else {
                ct_g1_copy(d, t + 3 * (s - 1));
                have = 1;
            }
        }
    }
    return 0;
}

// Affine a, b (2 slots each) of the projective points p, q with one
// inversion (Montgomery's trick: 1/(Zp Zq) times Zq and times Zp); 1 when
// either is infinity (nothing written). Temps CWV_BT..CWV_BT + 2.
fn cwv_aff2(a: u64, p: u64, b: u64, q: u64) -> u64 {
    if ct_fp_is_zero(p + 2) == 1 || ct_fp_is_zero(q + 2) == 1 {
        return 1;
    }
    let t = CWV_BT;
    ct_fp_mul(t, p + 2, q + 2);
    ct_fp_inv(t + 1, t);
    ct_fp_mul(t + 2, t + 1, q + 2);
    ct_fp_mul(t + 1, t + 1, p + 2);
    ct_fp_mul(a, p, t + 2);
    ct_fp_mul(a + 1, p + 1, t + 2);
    ct_fp_mul(b, q, t + 1);
    ct_fp_mul(b + 1, q + 1, t + 1);
    return 0;
}

// e(-sa, g2) e(ha, pk) == 1 for the affine CWV_SA, CWV_HA and pk's line
// table lt: one product of two pairings.
fn cwv_pcheck(lt: u64) -> u64 {
    ct_fp_copy(PAIR_P, CWV_SA);
    ct_fp_neg(PAIR_P + 1, CWV_SA + 1);
    ct_fp_copy(PAIR_P + 2, CWV_HA);
    ct_fp_copy(PAIR_P + 3, CWV_HA + 1);
    bl_lb[0] = bl_gen_lines();
    bl_lb[1] = lt;
    cwv_n = cwv_n + 1;
    return pairing_check_multi(2);
}

// Both signatures of the decoded vote or certificate against the line
// table lt: r = b + c lambda from sha256 of the two signatures (b odd, so
// r != 0), S = s1 + r s2 = s1 + b s2 + c phi(s2) and H1 + r H2 = h_eff (Q1
// + b Q2 + c phi(Q2)) (phi commutes with h_eff, and is lambda on G1).
fn cwv_both_lt(lt: u64) -> u64 {
    if cwv_both_pts() != 1 {
        return 0;
    }
    g1_mul_u64_pub(CWV_BH, CWV_BH, H_EFF_G1);
    if cwv_aff2(CWV_SA, CWV_BS, CWV_HA, CWV_BH) == 1 {
        return 0;
    }
    return cwv_pcheck(lt);
}

// S = s1 + r s2 into CWV_BS and Q1 + r Q2 (before cofactor clearing) into
// CWV_BH for the decoded vote or certificate (cwv_both_lt); 0 when a
// signature does not decode or is not in the subgroup.
fn cwv_both_pts() -> u64 {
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
    let b = 0;
    let c = 0;
    i = 0;
    while i < 4 fuel 4 {
        b = (b << 8) | s2out[i];
        c = (c << 8) | s2out[4 + i];
        i = i + 1;
    }
    b = b | 1;
    cwv_glv(CWV_GA, CWV_J2, b, c, CWV_GT);
    ct_g1_add(CWV_BS, CWV_J1, CWV_GA);
    cwv_hashq(cw_kind, cw_msg, cw_msglen, CWV_J3);
    cwv_hashq(3, cw_round, cw_roundlen, CWV_Q2);
    cwv_glv(CWV_GA, CWV_Q2, b, c, CWV_GT);
    ct_g1_add(CWV_BH, CWV_J3, CWV_GA);
    return 1;
}

fn cwv_both(pk: u64) -> u64 {
    cwv_load(CWV_PK, pk, 48);
    cwv_load(CWV_PK + 1, pk + 48, 48);
    let lt = bls_pk_lines(CWV_PK);
    if lt == 0 {
        return 0;
    }
    return cwv_both_lt(lt);
}

fn cwv_vote(pk: u64) -> u64 {
    return cwv_both(pk);
}

// A CertOk is made only in this file: by cwv_cert when the decoded
// certificate verifies, or by cwv_known for bytes cwv_cert verified before.
sealed CertOk;

// The last CWV_KN certificates cwv_cert verified, as their bytes (at most
// CWV_KCAP each), so a path that got a certificate from one that checked
// it (the voter's store, a forward) shows it verified without a pairing.
// A batch (cwv_batch_check) that verifies keeps its certificates too, so
// the ring holds a whole catch-up batch.
const CWV_KN = 64;
const CWV_KCAP = 256;
var cwv_kbuf: [u8; 16384];
var cwv_klen: [u64; 64];
var cwv_knext: u64;

fn cwv_kkeep(m: u64, n: u64) -> u64 {
    if m == 0 || n == 0 || n > CWV_KCAP {
        return 0;
    }
    let d = bufaddr(cwv_kbuf) + CWV_KCAP * cwv_knext;
    let i = 0;
    while i < n fuel CWV_KCAP {
        store8(d + i, load8(m + i));
        i = i + 1;
    }
    cwv_klen[cwv_knext] = n;
    cwv_knext = (cwv_knext + 1) % CWV_KN;
    return 1;
}

fn cwv_cert(identity: u64) -> CertOk {
    let ok = cwv_both(identity);
    if ok == 1 {
        cwv_kkeep(cw_cbuf, cw_clen);
    }
    return ok;
}

// 1 when the n bytes at m are a certificate cwv_cert verified (one of the
// last CWV_KN), else 0.
fn cwv_known(m: u64, n: u64) -> CertOk {
    if n == 0 || n > CWV_KCAP {
        return 0;
    }
    let k = 0;
    while k < CWV_KN fuel CWV_KN {
        if cwv_klen[k] == n {
            let d = bufaddr(cwv_kbuf) + CWV_KCAP * k;
            let i = 0;
            while i < n && load8(d + i) == load8(m + i) fuel CWV_KCAP {
                i = i + 1;
            }
            if i == n {
                return 1;
            }
        }
        k = k + 1;
    }
    return 0;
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

// Per certificate i, points 4i .. 4i + 3 of side 0: s1, phi(s1), s2,
// phi(s2), and of side 1: Q1, phi(Q1), Q2, phi(Q2), projective, at element
// 256 side + p of cwv_bp (CWV_PW limbs each). Coefficient a = b + c lambda
// per signature, the same for its hash: b's digits weigh s and Q, c's
// phi(s) and phi(Q). Digits are drawn per window and point in
// cwv_batch_check (cwv_dg, window j's at j n).
const CWV_BMAX = 64;
var cwv_bn: u64;
var cwv_bp: [u64; 9216];
var cwv_dg: [u8; 8192];
var cwv_bw: [u64; 32];
var cwv_bj: u64;
var cwv_bke: [u64; 72];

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

// Each added certificate's bytes, kept for cwv_known once the batch checks.
var cwv_bptr: [u64; 64];
var cwv_blen: [u64; 64];

fn cwv_batch_add() -> u64 {
    if cwv_bn >= CWV_BMAX {
        return 0;
    }
    if cwv_g1(cw_vsig, CWV_S1, CWV_J1) != 1 || cwv_g1(cw_ssig, CWV_S2, CWV_J2) != 1 {
        return 0;
    }
    cwv_hashq(cw_kind, cw_msg, cw_msglen, CWV_J3);
    cwv_hashq(3, cw_round, cw_roundlen, CWV_Q2);
    let e = 4 * cwv_bn;
    cwv_put(e, CWV_J1);
    cwv_phi(CWV_BT, CWV_J1);
    cwv_put(e + 1, CWV_BT);
    cwv_put(e + 2, CWV_J2);
    cwv_phi(CWV_BT, CWV_J2);
    cwv_put(e + 3, CWV_BT);
    cwv_put(256 + e, CWV_J3);
    cwv_phi(CWV_BT, CWV_J3);
    cwv_put(256 + e + 1, CWV_BT);
    cwv_put(256 + e + 2, CWV_Q2);
    cwv_phi(CWV_BT, CWV_Q2);
    cwv_put(256 + e + 3, CWV_BT);
    cwv_bptr[cwv_bn] = cw_cbuf;
    cwv_blen[cwv_bn] = cw_clen;
    cwv_bn = cwv_bn + 1;
    return 1;
}

// Additions (in 1/64ths) of one w-bit window over n points: n (1 - 2^-w)
// into buckets, about 2^(w-1) to combine them, one into the sum.
fn cwv_wcost(n: u64, w: u64) -> u64 {
    return ((n * ((1 << w) - 1)) << 6 >> w) + ((1 << (w - 1)) << 6) + 64;
}

// The windows for n points: cwv_bj widths cwv_bw[j] from the least
// significant, 32 bits in all, each w but the top one (the rest), w
// minimizing the additions plus the doublings (about half an addition).
fn cwv_windows(n: u64) -> u64 {
    let best = 0;
    let bw = 1;
    let w = 1;
    while w <= 7 fuel 7 {
        let j = (32 + w - 1) / w;
        let top = 32 - (j - 1) * w;
        let cost = (j - 1) * cwv_wcost(n, w) + cwv_wcost(n, top) + (32 - top) * 30;
        if w == 1 || cost < best {
            best = cost;
            bw = w;
        }
        w = w + 1;
    }
    let j = (32 + bw - 1) / bw;
    let i = 0;
    while i < j fuel 32 {
        cwv_bw[i] = bw;
        i = i + 1;
    }
    cwv_bw[j - 1] = 32 - (j - 1) * bw;
    cwv_bj = j;
    return 0;
}

// One random byte per window and point (getrandom); window j's low w bits
// v code the digit v - (2^(w-1) - 1), in [1 - 2^(w-1), 2^(w-1)]: a
// complete residue system mod 2^w, so distinct digit strings give distinct
// b (and c). 0 when getrandom fails, or when a signature's b and c are
// both 0 (probability 2^-64 each; a = b + c lambda is 0 only then): the
// batch then fails and its caller checks one by one, so no coefficient is
// ever 0.
fn cwv_digits(n: u64) -> u64 {
    let total = cwv_bj * n;
    let off = 0;
    while off < total fuel 8192 {
        let k = total - off;
        if k > 256 {
            k = 256;
        }
        let got = syscall6(318, bufaddr(cwv_dg) + off, k, 0, 0, 0, 0);
        if got == 0 || got > k {
            return 0;
        }
        off = off + got;
    }
    // points 2i (b's digits) and 2i + 1 (c's) of signature i
    let p = 0;
    while p < n fuel 128 {
        let z = 1;
        let j = 0;
        while j < cwv_bj && z == 1 fuel 32 {
            let mask = (1 << cwv_bw[j]) - 1;
            let a = bufaddr(cwv_dg) + j * n + p;
            if (load8(a) & mask) != (mask >> 1) || (load8(a + 1) & mask) != (mask >> 1) {
                z = 0;
            }
            j = j + 1;
        }
        if z == 1 {
            return 0;
        }
        p = p + 2;
    }
    return 1;
}

// d = sum_p (b_p + c_p phi) P_p over side's points: windows from the top,
// each one's points added into 2^(w-1) buckets by the digit's magnitude
// (negated for a negative digit, skipped for 0) and the buckets combined
// by running sums, the window sums joined by w doublings each.
fn cwv_msm(side: u64, d: u64) -> u64 {
    let n = 4 * cwv_bn;
    let have = 0;
    let j = cwv_bj;
    while j > 0 fuel 32 {
        j = j - 1;
        let w = cwv_bw[j];
        if have == 1 {
            let k = 0;
            while k < w fuel 8 {
                ct_g1_dbl(d, d);
                k = k + 1;
            }
        }
        let nb = 1 << (w - 1);
        let half = nb - 1;
        let mask = (1 << w) - 1;
        let b = 1;
        while b <= nb fuel 64 {
            cwv_bke[b] = 0;
            b = b + 1;
        }
        let p = 0;
        while p < n fuel 256 {
            let v = load8(bufaddr(cwv_dg) + j * n + p) & mask;
            if v != half {
                let g = 0;
                let neg = 0;
                if v > half {
                    g = v - half;
                } else {
                    g = half - v;
                    neg = 1;
                }
                let e = 256 * side + p;
                let bk = CWV_BKT + 3 * (g - 1);
                if cwv_bke[g] == 0 {
                    cwv_get(bk, e);
                    if neg == 1 {
                        ct_fp_neg(bk + 1, bk + 1);
                    }
                    cwv_bke[g] = 1;
                } else {
                    cwv_get(CWV_BT, e);
                    if neg == 1 {
                        ct_fp_neg(CWV_BT + 1, CWV_BT + 1);
                    }
                    ct_g1_add(bk, bk, CWV_BT);
                }
            }
            p = p + 1;
        }
        // sum_g g * bucket_g = sum over g of (bucket_nb + ... + bucket_g)
        let hr = 0;
        let hs = 0;
        b = nb;
        while b > 0 fuel 64 {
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
    cwv_windows(4 * cwv_bn);
    if cwv_digits(4 * cwv_bn) != 1 {
        return 0;
    }
    cwv_msm(0, CWV_BS);
    cwv_msm(1, CWV_BH);
    g1_mul_u64_pub(CWV_BH, CWV_BH, H_EFF_G1);
    if cwv_aff2(CWV_SA, CWV_BS, CWV_HA, CWV_BH) == 1 {
        return 0;
    }
    let ok = cwv_pcheck(lt);
    if ok == 1 {
        let k = 0;
        while k < cwv_bn fuel CWV_BMAX {
            cwv_kkeep(cwv_bptr[k], cwv_blen[k]);
            k = k + 1;
        }
    }
    return ok;
}

// --- vote batches ---------------------------------------------------------------

// Up to CWV_VBMAX decoded votes of one epoch, each against its signer's
// share key, as one product of pairings:
//   e(-sum a_i S_i, g2) prod_i e(a_i h_eff H_i, pk_i) == 1
// with S_i, H_i the vote's cwv_both_pts points (its two signatures, and
// their hashes, joined by its own r), a_0 = 1 and a_i = b_i + c_i lambda
// (b_i odd, b_i and c_i 32-bit, getrandom) for the others: one Miller loop
// over n + 1 pairs (every G2 side from a line table: bl_gen_lines and the
// keys' bls_pk_lines) and one final exponentiation, instead of a two-pair
// loop and a final exponentiation per vote. A batch holding a bad vote
// passes with probability about 2^-63 (as cwv_batch_check's); a failed
// batch says only that some vote is bad, so the caller checks them one by
// one (cwv_vote) and the verdict of every vote is the one-by-one verdict.
// pairing_check_multi takes at most 4 pairs, so 3 votes.
//   cwv_vb_reset()          an empty batch
//   cwv_vb_add(pk) -> 1     adds the last cw_decode_vote'd vote against the
//                           96-byte share key pk (0: full, a bad key, or a
//                           signature that does not decode or is not in
//                           the subgroup)
//   cwv_vb_check() -> 1     every vote added verifies (0 for an empty one)
const CWV_VBMAX = 3;
var cwv_vbn: u64;
var cwv_vbp: [u64; 108];
var cwv_vba: [u64; 48];
var cwv_vbk: [u8; 288];
var cwv_vblt: [u64; 3];
var cwv_vbr: [u8; 24];
var cwv_vbat: u64;

fn cwv_vb_reset() -> u64 {
    cwv_vbn = 0;
    return 0;
}

// Projective point slot s into element e of cwv_vbp (S_i at 2i, H_i at
// 2i + 1), and back.
fn cwv_vb_put(e: u64, s: u64) -> u64 {
    let i = 0;
    while i < CWV_PW fuel 18 {
        cwv_vbp[e * CWV_PW + i] = fe[s * NL + i];
        i = i + 1;
    }
    return 0;
}

fn cwv_vb_get(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < CWV_PW fuel 18 {
        fe[s * NL + i] = cwv_vbp[e * CWV_PW + i];
        i = i + 1;
    }
    return 0;
}

// Affine of the projective point p into pair j of cwv_vba (2 slots), y
// negated when neg is 1; 0 when p is infinity.
fn cwv_vb_aff(j: u64, p: u64, neg: u64) -> u64 {
    if ct_fp_is_zero(p + 2) == 1 {
        return 0;
    }
    ct_fp_inv(CWV_BT, p + 2);
    ct_fp_mul(CWV_BT + 1, p, CWV_BT);
    ct_fp_mul(CWV_BT + 2, p + 1, CWV_BT);
    if neg == 1 {
        ct_fp_neg(CWV_BT + 2, CWV_BT + 2);
    }
    let i = 0;
    while i < 2 * NL fuel 12 {
        cwv_vba[j * 2 * NL + i] = fe[(CWV_BT + 1) * NL + i];
        i = i + 1;
    }
    return 1;
}

fn cwv_vb_add(pk: u64) -> u64 {
    if cwv_vbn >= CWV_VBMAX {
        return 0;
    }
    cwv_load(CWV_PK, pk, 48);
    cwv_load(CWV_PK + 1, pk + 48, 48);
    if bls_pk_lines(CWV_PK) == 0 {
        return 0;
    }
    if cwv_both_pts() != 1 {
        return 0;
    }
    let n = cwv_vbn;
    cwv_vb_put(2 * n, CWV_BS);
    cwv_vb_put(2 * n + 1, CWV_BH);
    let i = 0;
    while i < 96 fuel 96 {
        cwv_vbk[96 * n + i] = load8(pk + i);
        i = i + 1;
    }
    cwv_vbn = n + 1;
    return 1;
}

// The keys' line tables, all live at once: a key found in the cache may sit
// in the entry a later key's miss replaces, so the tables are fetched until
// one pass changes none (a pass of hits replaces nothing). 1 when stable.
fn cwv_vb_lines() -> u64 {
    let pass = 0;
    while pass < 4 fuel 4 {
        let same = 1;
        let i = 0;
        while i < cwv_vbn fuel 3 {
            cwv_load(CWV_PK, bufaddr(cwv_vbk) + 96 * i, 48);
            cwv_load(CWV_PK + 1, bufaddr(cwv_vbk) + 96 * i + 48, 48);
            let lt = bls_pk_lines(CWV_PK);
            if lt == 0 {
                return 0;
            }
            if pass == 0 || cwv_vblt[i] != lt {
                same = 0;
            }
            cwv_vblt[i] = lt;
            i = i + 1;
        }
        if same == 1 {
            return 1;
        }
        pass = pass + 1;
    }
    return 0;
}

fn cwv_vb_u32(o: u64) -> u64 {
    return load8(bufaddr(cwv_vbr) + o) | (load8(bufaddr(cwv_vbr) + o + 1) << 8) | (load8(bufaddr(cwv_vbr) + o + 2) << 16) | (load8(bufaddr(cwv_vbr) + o + 3) << 24);
}

fn cwv_vb_check() -> u64 {
    let n = cwv_vbn;
    if n == 0 {
        return 0;
    }
    if syscall6(318, bufaddr(cwv_vbr), 24, 0, 0, 0, 0) != 24 {
        return 0;
    }
    let gl = bl_gen_lines();
    if cwv_vb_lines() != 1 {
        return 0;
    }
    // sum a_i S_i into CWV_BS, a_i H_i back into element 2i + 1
    cwv_vb_get(CWV_BS, 0);
    let i = 1;
    while i < n fuel 3 {
        let b = cwv_vb_u32(8 * i) | 1;
        let c = cwv_vb_u32(8 * i + 4);
        cwv_vb_get(CWV_BU, 2 * i);
        cwv_glv(CWV_GA, CWV_BU, b, c, CWV_GT);
        ct_g1_add(CWV_BS, CWV_BS, CWV_GA);
        cwv_vb_get(CWV_BU, 2 * i + 1);
        cwv_glv(CWV_GA, CWV_BU, b, c, CWV_GT);
        cwv_vb_put(2 * i + 1, CWV_GA);
        i = i + 1;
    }
    if cwv_vb_aff(0, CWV_BS, 1) != 1 {
        return 0;
    }
    i = 0;
    while i < n fuel 3 {
        cwv_vb_get(CWV_BH, 2 * i + 1);
        g1_mul_u64_pub(CWV_BH, CWV_BH, H_EFF_G1);
        if cwv_vb_aff(i + 1, CWV_BH, 0) != 1 {
            return 0;
        }
        i = i + 1;
    }
    let k = 0;
    while k < 2 * NL * (n + 1) fuel 48 {
        fe[PAIR_P * NL + k] = cwv_vba[k];
        k = k + 1;
    }
    bl_lb[0] = gl;
    i = 0;
    while i < n fuel 3 {
        bl_lb[i + 1] = cwv_vblt[i];
        i = i + 1;
    }
    cwv_n = cwv_n + 1;
    cwv_vbat = cwv_vbat + 1;
    return pairing_check_multi(n + 1);
}

@legacy;
