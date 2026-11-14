// Certificate assembly, as commonware's Simplex voter does it: t (2f+1)
// votes of one kind for one view (notarize or finalize for the same
// proposal, or nullify) recover the certificate's vote signature and seed
// signature (threshold_recover_bytes: Lagrange at 0 over any t valid
// partials gives the one threshold signature, so the bytes equal every
// other honest validator's certificate). The certificate is checked with
// cwv_cert against the identity before it leaves, so a bad partial (votes
// are BLS-checked later, when the loop is idle) never yields a bad
// certificate: the failing signer set is remembered and cct_drop of a signer
// found faulty tries again without it. A queued vote whose partials built a
// verified certificate (the same bytes, both the vote's and the seed's) is
// proven by it and skips its own check (cct_proven): a bad partial changes
// the recovered signature, so only bad partials of one mask cancelling each
// other could pass, and the certificate is valid either way. A queued vote
// whose (view, kind) already has a verified certificate (made, or received)
// is not checked at all (cct_moot): its partials can no longer build one,
// and commonware's voter drops such votes too.
// Each (view, kind) goes out once:
// assembled, or the first verified certificate received (forwarded, as
// commonware broadcasts whatever certificate it holds, once).
//
// Build after codec.tl, verify.tl, sign.tl and simplex.tl (cct_drain).
//   cct_init(ident, t, epoch)      identity (96-byte G2), threshold, epoch
//   cct_vote(msg, len)             a received or own vote (commonware bytes)
//   cct_got(kind, view, msg, len)  a verified certificate from the network
//   cct_drop(signer)               the signer is faulty: forget its partials
//   cct_proven()                   1 when the last cw_decode_vote'd vote's
//                                 partials built a verified certificate
//   cct_moot()                     1 when its (view, kind) has a verified
//                                 certificate
//   cct_drain(now)                 hand queued certificates to the voter
//                                 (sx_on_cert); only between handlers,
//                                 never while the voter's outbound queue
//                                 is being filled
// The driver defines fn cert_send(buf, len) -> u64 (broadcast on channel 1).

const CT_W = 64;
const CT_E = 192;
const CT_N = 16;
const CT_REC = 128;
const CT_VS = 8178;
const CT_SS = 8179;
const CT_Q = 8;

var cct_view: [u64; CT_W];
var cct_seedok: [u64; CT_W];
var cct_mask: [u64; CT_E];
var cct_fail: [u64; CT_E];
var cct_done: [u64; CT_E];
var cct_par: [u64; 3072];
var cct_buf: u64;
var cct_seed: u64;
var cct_out: u64;
var cct_sig: u64;
var cct_ident: u64;
var cct_t: u64;
var cct_epoch: u64;
var cct_qn: u64;
var cct_qkind: [u64; CT_Q];
var cct_qview: [u64; CT_Q];
var cct_qpar: [u64; CT_Q];
var cct_qlen: [u64; CT_Q];
var cct_qbuf: u64;
var cct_made: [u64; 3];
var cct_fwd: [u64; 3];
var cct_vok: u64;
var cct_vbad: u64;
// The signers whose vote partials built entry i's certificate, whose seed
// partials built slot e's seed signature, and the entry holding those.
var cct_ok: [u64; CT_E];
var cct_sok: [u64; CT_W];
var cct_si: [u64; CT_W];

fn cct_init(ident: u64, t: u64, epoch: u64) -> u64 {
    cct_ident = ident;
    cct_t = t;
    cct_epoch = epoch;
    if cct_buf == 0 {
        cct_buf = arena_alloc(CT_E * CT_N * CT_REC);
        cct_seed = arena_alloc(CT_W * 48);
        cct_out = arena_alloc(256);
        cct_sig = arena_alloc(96);
        cct_qbuf = arena_alloc(CT_Q * 256);
    }
    let e = 0;
    while e < CT_W fuel CT_W {
        cct_view[e] = 0;
        e = e + 1;
    }
    cct_qn = 0;
    return 0;
}

// The entry of view v (resetting a slot of an older view), or U64_ALL for
// a view older than its slot's. A vote's view comes off the wire before its
// signature is checked, so with near = 1 (votes) only views within CT_W of
// the voter's current view take a slot: one vote far ahead would otherwise
// claim its slot for good (every later view of that slot is older) and a
// single member could stop certificate assembly with CT_W such votes.
// Verified certificates (near = 0) may be anywhere.
fn cct_entry(v: u64, near: u64) -> u64 {
    if near == 1 {
        let cur = sx_view[sx_inst];
        if v == 0 || (v > cur && v - cur >= CT_W) || (v < cur && cur - v >= CT_W) {
            return U64_ALL;
        }
    }
    let e = v % CT_W;
    if cct_view[e] == v {
        return e;
    }
    if cct_view[e] > v {
        return U64_ALL;
    }
    cct_view[e] = v;
    cct_seedok[e] = 0;
    cct_sok[e] = 0;
    let k = 0;
    while k < 3 fuel 3 {
        cct_ok[e * 3 + k] = 0;
        cct_mask[e * 3 + k] = 0;
        cct_fail[e * 3 + k] = 0;
        cct_done[e * 3 + k] = 0;
        k = k + 1;
    }
    return e;
}

// Signer s's record in entry i: payload 32, vote signature 48, seed 48.
fn cct_rec(i: u64, s: u64) -> u64 {
    return cct_buf + (i * CT_N + s) * CT_REC;
}

fn cct_same(a: u64, b: u64) -> u64 {
    let j = 0;
    while j < 32 fuel 32 {
        if load8(a + j) != load8(b + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn cct_cpy(d: u64, s: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 256 {
        store8(d + j, load8(s + j));
        j = j + 1;
    }
    return 0;
}

// Recover from the signers of mask m (at most t) the partials at offset off
// of entry i's records into raw slot slot, then 48 bytes at out; 1 ok.
fn cct_recover(i: u64, m: u64, off: u64, slot: u64, out: u64) -> u64 {
    let k = 0;
    let s = 0;
    while s < CT_N && k < cct_t fuel CT_N {
        if ((m >> s) & 1) == 1 {
            cwv_load(TH_CSIG + k, cct_rec(i, s) + off, 48);
            th_idx[k] = s;
            k = k + 1;
        }
        s = s + 1;
    }
    if threshold_recover_bytes(slot, k) != 1 {
        return 0;
    }
    cws_raw_bytes(slot, out, 48);
    return 1;
}

// Try entry i with the proposal of signer c; 1 when a certificate was made.
fn cct_try(i: u64, c: u64) -> u64 {
    if cct_done[i] == 1 || ((cct_mask[i] >> c) & 1) == 0 {
        return 0;
    }
    let e = i / 3;
    let kind = VoteKind(i % 3);
    let rc = cct_rec(i, c);
    let m = 0;
    let n = 0;
    let s = 0;
    while s < CT_N fuel CT_N {
        if ((cct_mask[i] >> s) & 1) == 1 {
            if kind == VoteKind.Nullify || (cct_par[i * CT_N + s] == cct_par[i * CT_N + c] && cct_same(cct_rec(i, s), rc) == 1) {
                if n < cct_t {
                    m = m | (1 << s);
                }
                n = n + 1;
            }
        }
        s = s + 1;
    }
    if n < cct_t || m == cct_fail[i] {
        return 0;
    }
    cct_fail[i] = m;
    if cct_recover(i, m, 32, CT_VS, cct_sig) == 0 {
        cct_vbad = cct_vbad + 1;
        return 0;
    }
    // one seed signature per view, whatever the kind
    let fresh = cct_seedok[e] == 0;
    if fresh == 1 {
        if cct_recover(i, m, 80, CT_SS, cct_seed + 48 * e) == 0 {
            cct_vbad = cct_vbad + 1;
            return 0;
        }
    }
    cct_cpy(cct_sig + 48, cct_seed + 48 * e, 48);
    let v = cct_view[e];
    let par = cct_par[i * CT_N + c];
    let len = cw_encode_cert(cct_out, kind, cct_epoch, v, par, rc, cct_sig, cct_sig + 48);
    if cw_decode_cert(cct_out, len) == 1 {
        let ok = cwv_cert(cct_ident);
        if ok == 1 {
            return cct_keep(ok, i, e, m, fresh, kind, v, par, len);
        }
    }
    cct_seedok[e] = 0;
    cct_vbad = cct_vbad + 1;
    return 0;
}

// Certificate i (made from signers m, the round's entry e, its seed new
// when fresh) verified (a CertOk comes only from cwv_cert, tl0c/units.tl):
// record it and send it, so no path sends an unverified certificate.
fn cct_keep(ok: CertOk, i: u64, e: u64, m: u64, fresh: u64, kind: u64, v: u64, par: u64, len: u64) -> u64 {
    cct_seedok[e] = 1;
    cct_ok[i] = m;
    if fresh == 1 {
        cct_sok[e] = m;
        cct_si[e] = i;
    }
    cct_vok = cct_vok + 1;
    cct_done[i] = 1;
    cct_made[kind] = cct_made[kind] + 1;
    cert_send(cct_out, len);
    if cct_qn < CT_Q {
        cct_cpy(cct_qbuf + 256 * cct_qn, cct_out, len);
        cct_qkind[cct_qn] = kind;
        cct_qview[cct_qn] = v;
        cct_qpar[cct_qn] = par;
        cct_qlen[cct_qn] = len;
        cct_qn = cct_qn + 1;
    }
    return 1;
}

fn cct_vote(msg: u64, len: u64) -> u64 {
    if cct_t == 0 || cw_decode_vote(msg, len) == 0 {
        return 0;
    }
    if cw_epoch != cct_epoch || cw_signer >= CT_N {
        return 0;
    }
    let e = cct_entry(cw_view, 1);
    if e == U64_ALL {
        return 0;
    }
    let i = e * 3 + cw_kind;
    let s = cw_signer;
    if cct_done[i] == 1 || ((cct_mask[i] >> s) & 1) == 1 {
        return 0;
    }
    let r = cct_rec(i, s);
    cct_cpy(r, cw_payload, 32);
    cct_cpy(r + 32, cw_vsig, 48);
    cct_cpy(r + 80, cw_ssig, 48);
    cct_par[i * CT_N + s] = cw_parent;
    cct_mask[i] = cct_mask[i] | (1 << s);
    return cct_try(i, s);
}

fn cct_eq(a: u64, b: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 48 {
        if load8(a + j) != load8(b + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn cct_proven() -> u64 {
    if cct_t == 0 || cw_epoch != cct_epoch || cw_signer >= CT_N || cw_kind > VoteKind.Finalize {
        return 0;
    }
    let e = cw_view % CT_W;
    if cct_view[e] != cw_view {
        return 0;
    }
    let i = e * 3 + cw_kind;
    let s = cw_signer;
    if ((cct_ok[i] >> s) & 1) == 0 || ((cct_sok[e] >> s) & 1) == 0 {
        return 0;
    }
    let r = cct_rec(i, s);
    if cct_par[i * CT_N + s] != cw_parent || cct_same(r, cw_payload) == 0 || cct_eq(r + 32, cw_vsig, 48) == 0 {
        return 0;
    }
    return cct_eq(cct_rec(cct_si[e], s) + 80, cw_ssig, 48);
}

fn cct_moot() -> u64 {
    if cct_t == 0 || cw_epoch != cct_epoch || cw_kind > VoteKind.Finalize {
        return 0;
    }
    let e = cw_view % CT_W;
    if cct_view[e] != cw_view {
        return 0;
    }
    return cct_done[e * 3 + cw_kind];
}

fn cct_got(kind: VoteKind, view: u64, msg: u64, len: u64) -> u64 {
    if cct_t == 0 || kind > VoteKind.Finalize {
        return 0;
    }
    let e = cct_entry(view, 0);
    if e == U64_ALL {
        return 0;
    }
    let i = e * 3 + kind;
    if cct_done[i] == 1 {
        return 0;
    }
    cct_done[i] = 1;
    cct_fwd[kind] = cct_fwd[kind] + 1;
    cert_send(msg, len);
    return 1;
}

fn cct_drop(s: u64) -> u64 {
    if s >= CT_N {
        return 0;
    }
    let i = 0;
    while i < CT_E fuel CT_E {
        if cct_done[i] == 0 && ((cct_mask[i] >> s) & 1) == 1 {
            cct_mask[i] = cct_mask[i] & (U64_ALL ^ (1 << s));
            let c = 0;
            while c < CT_N && cct_done[i] == 0 fuel CT_N {
                cct_try(i, c);
                c = c + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn cct_drain(now: u64) -> u64 {
    let n = cct_qn;
    cct_qn = 0;
    let q = 0;
    while q < n fuel CT_Q {
        let b = cct_qbuf + 256 * q;
        if cw_decode_cert(b, cct_qlen[q]) == 1 {
            sx_on_cert(now, VoteKind(cct_qkind[q]), cct_epoch, cct_qview[q], cct_qpar[q], cw_payload, b, cct_qlen[q]);
        }
        q = q + 1;
    }
    return n;
}
@legacy;
