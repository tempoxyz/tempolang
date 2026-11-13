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
// Each returns 1 when both signatures verify. cwv_n counts pairings checks.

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

fn cwv_both(pk: u64) -> u64 {
    if cwv_pair(cw_vsig, pk, cw_kind, cw_msg, cw_msglen) != 1 {
        return 0;
    }
    return cwv_pair(cw_ssig, pk, 3, cw_round, cw_roundlen);
}

fn cwv_vote(pk: u64) -> u64 {
    return cwv_both(pk);
}

fn cwv_cert(identity: u64) -> u64 {
    return cwv_both(identity);
}
