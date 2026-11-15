// Finalization certificates and the network identity (node lane, fin), in
// tl0: decodes Tempo's OnchainDkgOutcome from header extra data, keeps the
// network identity (G2 group public key) of each epoch, and BLS-verifies
// consensus_getFinalization certificates against it.
//
// Build after the crypto files (sha256, bls12381_consts, h2c_consts, fp,
// fpmul, tower, curve, codec, pairing, h2c, fr), consensus/codec.tl and
// consensus/verify.tl (sources.sh FIN seam).
//
// OnchainDkgOutcome (tempo crates/dkg-onchain-artifacts, commonware 2026.10
// codec), written into the extra data of the last block of epoch e - 1 (and
// of genesis for epoch 0), for epoch e:
//   epoch UInt; Output<MinSig, ed25519> = summary 32 bytes, Sharing (mode
//   u8 = 0, total u32 big-endian in 1..=65535, public polynomial as a
//   UInt-length (1..=65535) vector of compressed G2 coefficients, 96 bytes
//   each), dealers, players, revealed (ordered sets of 32-byte ed25519 keys:
//   UInt length, strictly increasing); next_players (set); is_next_full_dkg
//   (bool byte). The identity is the polynomial's constant term. A reshare
//   keeps it; a full DKG replaces it. The identity is checked as a G2 point
//   (bls_pk_lines) when first used; other coefficients and the ed25519 keys
//   are not decoded as points.
//
// A certificate (consensus_getFinalization's hex) is a simplex
// Finalization without its tag byte: Proposal (epoch, view, parent view,
// payload) and the recovered vote and seed signatures. Verified as
// commonware's bls12381_threshold::vrf scheme with namespace "TEMPO"
// (tempo crates/consensus config NAMESPACE): the vote signature over the
// proposal under TEMPO_FINALIZE, the seed signature over the round under
// TEMPO_SEED, each a MinSig signature under the epoch's identity, checked
// together as one product of two pairings (nfin_sigs) with the identity's
// line table computed once per identity (bls_pk_lines) and reused for every
// certificate (as minsig_verify_lines does).
//
//   nfin_init()                         once
//   nfin_outcome(a, n)                  1 when a..a+n is an outcome: sets
//       nfin_o_epoch, nfin_o_id (address of the 96-byte identity),
//       nfin_o_total, nfin_o_coeffs, nfin_o_players, nfin_o_next_full
//   nfin_learn(a, n)                    nfin_outcome, then registers the
//       identity for nfin_o_epoch; 0 bad, 1 new identity, 2 same as the
//       previous epoch's (reshare), 3 different (full DKG)
//   nfin_set(epoch, id)                 registers an identity (96 bytes)
//   nfin_verify(cert, n, hash, number, epoch_len)
//       0 ok, 1 bad (malformed, not this block, wrong epoch / round, or a
//       signature fails), 2 no identity for its epoch
// On presto (chain 4217) the identity of tempo's mainnet-network-identity
// (from epoch 2042) is the fallback for epochs with none registered, as
// tempo's FinalizationVerifier does (nfin_chain).

const NFIN_SLOTS = 8;
const NFIN_MAXSET = 65535;
@slots(fe, 2) const NFIN_PK = 8104;    // fe slots: identity raw (2)
const NFIN_ANCHOR_EPOCH = 2042;

var nfin_ready: u64;
var nfin_chain: u64;
var nfin_ep: [u64; NFIN_SLOTS];
var nfin_valid: [u64; NFIN_SLOTS];
var nfin_ids: u64;       // arena: 96 per slot
var nfin_next: u64;
var nfin_buf: u64;       // arena: tag byte + certificate
var nfin_ns: u64;
var nfin_tempo: [u8; 5] = "TEMPO";
var nfin_anchor_hex: [u8; 192] = "8627d33753b0d90a8eae75363d6b393ab9204076545b3af6caf831903e4bedde4374f1106551b481fb5ea35e59d51c92165c963881c718216e3e4570a307c08885af55c274f19488f709afe021ca3d9e567138ab097860d9146e895407bea182";
var nfin_anchor: u64;    // arena 96
var nfin_lt_id: u64;     // arena 96: identity whose line table is nfin_lt
var nfin_lt: u64;
var nfin_lt_ok: u64;
var nfin_n_lines: u64;   // line tables computed
var nfin_n_verify: u64;  // certificates whose signatures were checked

var nfin_o_epoch: u64;
var nfin_o_id: u64;
var nfin_o_total: u64;
var nfin_o_coeffs: u64;
var nfin_o_players: u64;
var nfin_o_next_full: u64;

// Round monotonicity across verified certificates.
var nfin_seen: u64;
var nfin_r_epoch: u64;
var nfin_r_view: u64;

@total fn nfin_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    return wsub(c, 87);
}

fn nfin_init() -> u64 {
    if nfin_ready == 1 {
        return 0;
    }
    nfin_ns = arena_alloc(8);
    let i = 0;
    while i < 5 fuel 5 {
        store8(nfin_ns + i, nfin_tempo[i]);
        i = i + 1;
    }
    cwv_init(nfin_ns, 5);
    nfin_ids = arena_alloc(96 * NFIN_SLOTS);
    nfin_buf = arena_alloc(4096);
    nfin_anchor = arena_alloc(96);
    nfin_lt_id = arena_alloc(96);
    i = 0;
    while i < 96 fuel 96 {
        store8(nfin_anchor + i, nfin_hexval(nfin_anchor_hex[2 * i]) * 16 + nfin_hexval(nfin_anchor_hex[2 * i + 1]));
        i = i + 1;
    }
    nfin_ready = 1;
    return 0;
}

@total @span(a, n, b, n) @pre(n <= 4096) fn nfin_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// -1 / 0 / 1 as 0 / 1 / 2: a < b, equal, a > b over n bytes.
@total @span(a, n, b, n) @pre(n <= 64) fn nfin_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

// UInt length then n strictly increasing 32-byte keys at cw_pos of buf;
// returns n (cw_err set on any violation).
@span(buf, bn) fn nfin_set_keys(buf: u64, bn: u64, lo: u64) -> u64 {
    let n = cw_uint_s(buf, bn, 32);
    if cw_err != 0 || n < lo || n > NFIN_MAXSET {
        cw_err = 1;
        return 0;
    }
    let k = 0;
    while k < n fuel 65536 {
        let p = cw_pos;
        if cw_take(32) == 0 {
            return 0;
        }
        if k > 0 && nfin_cmp(wsub(wadd(buf, p), 32), wadd(buf, p), 32) != 0 {
            cw_err = 1;
            return 0;
        }
        k = k + 1;
    }
    return n;
}

@span(a, n) fn nfin_outcome(a: u64, n: u64) -> u64 {
    cw_pos = 0;
    cw_end = n;
    cw_err = 0;
    nfin_o_epoch = cw_uint_s(a, n, 64);
    if cw_take(32) == 0 || cw_err != 0 {
        return 0;
    }
    // Sharing: mode (v0: NonZeroCounter only), total, polynomial
    if cw_pos + 5 > n || load8(a + cw_pos) != 0 {
        return 0;
    }
    let t = 0;
    let i = 1;
    while i < 5 fuel 4 {
        t = t * 256 + load8(a + cw_pos + i);
        i = i + 1;
    }
    cw_pos = cw_pos + 5;
    if t == 0 || t > NFIN_MAXSET {
        return 0;
    }
    nfin_o_total = t;
    let c = cw_uint_s(a, n, 32);
    if cw_err != 0 || c == 0 || c > NFIN_MAXSET {
        return 0;
    }
    nfin_o_coeffs = c;
    nfin_o_id = a + cw_pos;
    if cw_take(96 * c) == 0 {
        return 0;
    }
    nfin_set_keys(a, n, 1);
    nfin_o_players = nfin_set_keys(a, n, 1);
    nfin_set_keys(a, n, 0);
    nfin_set_keys(a, n, 1);
    if cw_err != 0 || cw_pos + 1 != n {
        return 0;
    }
    let b = load8(a + cw_pos);
    if b > 1 {
        return 0;
    }
    nfin_o_next_full = b;
    return 1;
}

// Slot of epoch's identity, or NFIN_SLOTS.
@total fn nfin_find(epoch: u64) -> u64 {
    let i = 0;
    while i < NFIN_SLOTS fuel NFIN_SLOTS {
        if nfin_valid[i] == 1 && nfin_ep[i] == epoch {
            return i;
        }
        i = i + 1;
    }
    return NFIN_SLOTS;
}

fn nfin_set(epoch: u64, id: u64) -> u64 {
    let s = nfin_find(epoch);
    if s == NFIN_SLOTS {
        s = nfin_next;
        nfin_next = (nfin_next + 1) % NFIN_SLOTS;
    }
    nfin_ep[s] = epoch;
    nfin_valid[s] = 1;
    let i = 0;
    while i < 96 fuel 96 {
        store8(nfin_ids + 96 * s + i, load8(id + i));
        i = i + 1;
    }
    return 0;
}

@span(a, n) fn nfin_learn(a: u64, n: u64) -> u64 {
    if nfin_outcome(a, n) == 0 {
        return 0;
    }
    let r = 1;
    if nfin_o_epoch > 0 {
        let p = nfin_find(nfin_o_epoch - 1);
        if p < NFIN_SLOTS {
            r = 3;
            if nfin_eq(nfin_ids + 96 * p, nfin_o_id, 96) == 1 {
                r = 2;
            }
        }
    }
    nfin_set(nfin_o_epoch, nfin_o_id);
    return r;
}

// Address of epoch's identity, or 0.
@total fn nfin_identity(epoch: u64) -> u64 {
    let s = nfin_find(epoch);
    if s < NFIN_SLOTS {
        return nfin_ids + 96 * s;
    }
    if nfin_chain == 4217 && epoch >= NFIN_ANCHOR_EPOCH {
        return nfin_anchor;
    }
    return 0;
}

// Line table of the identity at id (0 if it is not a valid G2 key),
// recomputed only when the identity changes.
fn nfin_lines(id: u64) -> u64 {
    if nfin_lt_ok == 1 && nfin_eq(nfin_lt_id, id, 96) == 1 {
        return nfin_lt;
    }
    let i = 0;
    while i < 96 fuel 96 {
        store8(nfin_lt_id + i, load8(id + i));
        i = i + 1;
    }
    cwv_load(NFIN_PK, id, 48);
    cwv_load(NFIN_PK + 1, id + 48, 48);
    nfin_lt = bls_pk_lines(NFIN_PK);
    nfin_lt_ok = 1;
    nfin_n_lines = nfin_n_lines + 1;
    return nfin_lt;
}

// Both signatures of the decoded certificate against line table lt, as one
// product of two pairings (consensus/verify.tl's cwv_both_lt): with r fixed
// by the two signatures (sha256), e(s_vote + r s_seed, G2) == e(H_vote +
// r H_seed, identity), which holds for a forged pair only with probability
// about 2^-63; each signature decoded and checked in G1 first.
@total fn nfin_sigs(cert: u64, n: u64, lt: u64) -> u64 {
    return cwv_both_lt(lt);
}

fn nfin_verify(cert: u64, n: u64, hash: u64, number: u64, epoch_len: u64) -> u64 {
    if n + 1 > 4096 {
        return 1;
    }
    store8(nfin_buf, VoteKind.Finalize);
    let i = 0;
    while i < n fuel 4096 {
        store8(nfin_buf + 1 + i, load8(cert + i));
        i = i + 1;
    }
    if cw_decode_cert(nfin_buf, n + 1) == 0 {
        return 1;
    }
    if nfin_eq(cw_payload, hash, 32) == 0 {
        return 1;
    }
    if epoch_len != 0 && cw_epoch != number / epoch_len {
        return 1;
    }
    if cw_parent >= cw_view {
        return 1;
    }
    if nfin_seen == 1 && (cw_epoch < nfin_r_epoch || (cw_epoch == nfin_r_epoch && cw_view <= nfin_r_view)) {
        return 1;
    }
    let id = nfin_identity(cw_epoch);
    if id == 0 {
        return 2;
    }
    let lt = nfin_lines(id);
    if lt == 0 {
        return 1;
    }
    nfin_n_verify = nfin_n_verify + 1;
    if nfin_sigs(cert, n, lt) != 1 {
        return 1;
    }
    nfin_seen = 1;
    nfin_r_epoch = cw_epoch;
    nfin_r_view = cw_view;
    return 0;
}
@legacy;
