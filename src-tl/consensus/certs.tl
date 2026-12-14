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
@slots(fe, 1) const CT_VS = 8178;
@slots(fe, 1) const CT_SS = 8179;
const CT_Q = 8;

var cct_view: [View; CT_W];
var cct_seedok: [u64; CT_W];
var cct_mask: [u64; CT_E];
var cct_fail: [u64; CT_E];
var cct_done: [u64; CT_E];
var cct_par: [View; 3072];
var cct_buf: u64;
var cct_seed: u64;
var cct_out: u64;
var cct_sig: u64;
@span(96) var cct_ident: u64;
var cct_t: u64;
var cct_epoch: Epoch;
@capacity(CT_Q, drop, 512) var cct_qn: u64;
var cct_qkind: [u64; CT_Q];
var cct_qview: [View; CT_Q];
var cct_qpar: [View; CT_Q];
var cct_qlen: [Len; CT_Q];
var cct_qbuf: u64;
var cct_made: [u64; 3];
var cct_fwd: [u64; 3];
var cct_vok: u64;
var cct_vbad: u64;
// The signers whose vote partials built entry i's certificate, whose seed
// partials built slot e's seed signature, and the entry holding those.
var cct_ok: [u64; CT_E];
var cct_sok: [u64; CT_W];
@range(191) var cct_si: [u64; CT_W];

// Sizes of the arena buffers below.
const CT_BUFN = 393216;
const CT_SEEDN = 3072;
const CT_QBN = 2048;

@trusted("node hook: defined by the node or driver") fn cct_send_h(buf: u64, len: Len) -> u64 {
    return cert_send(buf, len);
}

@slots(fe, slot)
@total fn cct_recover_x(slot: u64, k: u64) -> u64 {
    if slot < NSLOT {
        return threshold_recover_bytes(slot, k);
    }
    return 0;
}

// x + 1 for a counter (halts at U64_ALL, as the old overflow trap did).
fn cct_inc(x: u64) -> u64 {
    if x == U64_ALL {
        rt_fatal(70);
        return x;
    }
    return x + 1;
}

@span(ident, 96) fn cct_init(ident: u64, t: u64, epoch: Epoch) -> u64 {
    cct_ident = ident;
    cct_t = t;
    cct_epoch = epoch;
    if cct_buf == 0 {
        cct_buf = mem_alloc8(CT_BUFN);
        cct_seed = mem_alloc8(CT_SEEDN);
        cct_out = mem_alloc8(256);
        cct_sig = mem_alloc8(96);
        cct_qbuf = mem_alloc8(CT_QBN);
    }
    let e = 0;
    while e < CT_W fuel CT_W {
        cct_view[e] = 0;
        e = e + 1;
    }
    cct_qn = 0;
    return 0;
}

// The mappings cct_init made (their only assignments, together, sizes fixed).
@span(return, 96) fn cct_identp() -> u64 {
    if cct_ident == 0 { rt_fatal(70); return 0; }
    return cct_ident;
}
@span(return, CT_BUFN) fn cct_bufp() -> u64 {
    if cct_buf == 0 { rt_fatal(70); exit(70); }
    return cct_buf;
}
@span(return, CT_SEEDN) fn cct_seedp() -> u64 {
    if cct_seed == 0 { rt_fatal(70); exit(70); }
    return cct_seed;
}
// View v's seed signature into out (48 bytes) when a verified certificate
// of v carried it (cwv_cert checks the seed with the vote signature); 0
// otherwise. The seed is a threshold signature, unique, so it is the seed
// any t valid partials recover.
@span(out, 48) fn cct_seed_of(v: View, out: u64) -> u64 {
    let e = v % CT_W;
    if cct_t == 0 || cct_view[e] != v || cct_seedok[e] != 1 {
        return 0;
    }
    cct_cpy(out, cw_win(cct_seedp(), CT_SEEDN, 48 * e, 48), 48);
    return 1;
}
@span(return, 256) fn cct_outp() -> u64 {
    if cct_out == 0 { rt_fatal(70); exit(70); }
    return cct_out;
}
@span(return, 96) fn cct_sigp() -> u64 {
    if cct_sig == 0 { rt_fatal(70); exit(70); }
    return cct_sig;
}
@span(return, CT_QBN) fn cct_qbufp() -> u64 {
    if cct_qbuf == 0 { rt_fatal(70); exit(70); }
    return cct_qbuf;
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
        let far = 0;
        if v == 0 {
            far = 1;
        }
        if v > cur {
            if v - cur >= CT_W {
                far = 1;
            }
        }
        if v < cur {
            if cur - v >= CT_W {
                far = 1;
            }
        }
        if far == 1 {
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
@span(return, CT_REC) @pre(i < CT_E && s < CT_N) fn cct_rec(i: u64, s: u64) -> u64 {
    return cw_win(cct_bufp(), CT_BUFN, (i * CT_N + s) * CT_REC, CT_REC);
}

// Byte off of signer s's record in entry i.
@span(return, 48) @pre(i < CT_E && s < CT_N && off <= 80) fn cct_at(i: u64, s: u64, off: Off) -> u64 {
    return cw_win(cct_rec(i, s), CT_REC, off, 48);
}

@span(d, n, s, n) @pre(n <= 256) fn cct_cpy(d: u64, s: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 256 {
        mem_st8(d, n, j, mem_ld8(s, n, j) & 255);
        j = j + 1;
    }
    return 0;
}

// Recover from the signers of mask m (at most t) the partials at offset off
// of entry i's records into raw slot slot, then 48 bytes at out; 1 ok.
@slots(fe, slot)
@span(out, 48) @pre(i < CT_E && off <= 80) fn cct_recover(i: u64, m: u64, off: Off, slot: u64, out: u64) -> u64 {
    let t = cct_t;
    let k = 0;
    let s = 0;
    while s < CT_N && k < t fuel CT_N {
        // k <= s < CT_N: the guard never fires
        if ((m >> s) & 1) == 1 && k < CT_N {
            cwv_load(TH_CSIG + k, cct_at(i, s, off), 48);
            th_idx[k] = s;
            k = k + 1;
        }
        s = s + 1;
    }
    if cct_recover_x(slot, k) != 1 {
        return 0;
    }
    cws_raw_bytes(slot, out, 48);
    return 1;
}

// Try entry i with the proposal of signer c; 1 when a certificate was made.
@pre(i < CT_E && c < CT_N) fn cct_try(i: u64, c: u64) -> u64 {
    if cct_done[i] == 1 || ((cct_mask[i] >> c) & 1) == 0 {
        return 0;
    }
    let t = cct_t;
    let e = i / 3;
    let kind = VoteKind(i % 3);
    let rc = cct_rec(i, c);
    let m = 0;
    let n = 0;
    let s = 0;
    while s < CT_N fuel CT_N {
        if ((cct_mask[i] >> s) & 1) == 1 {
            if kind == VoteKind.Nullify || (cct_par[i * CT_N + s] == cct_par[i * CT_N + c] && mem_eq(cct_rec(i, s), rc, 32) == 1) {
                if n < t {
                    m = m | (1 << s);
                }
                // n <= s < CT_N
                if n < CT_N {
                    n = n + 1;
                }
            }
        }
        s = s + 1;
    }
    if n < t || m == cct_fail[i] {
        return 0;
    }
    cct_fail[i] = m;
    if cct_recover(i, m, 32, CT_VS, cw_win(cct_sigp(), 96, 0, 48)) == 0 {
        cct_vbad = cct_inc(cct_vbad);
        return 0;
    }
    // one seed signature per view, whatever the kind
    let seed = cw_win(cct_seedp(), CT_SEEDN, 48 * e, 48);
    let fresh = cct_seedok[e] == 0;
    if fresh == 1 {
        if cct_recover(i, m, 80, CT_SS, seed) == 0 {
            cct_vbad = cct_inc(cct_vbad);
            return 0;
        }
    }
    let sig2 = cw_win(cct_sigp(), 96, 48, 48);
    cct_cpy(sig2, seed, 48);
    let v = cct_view[e];
    let par = cct_par[i * CT_N + c];
    let co = cct_outp();
    let len = cw_encode_cert(cw_win(co, 256, 0, CW_VMAX), kind, cct_epoch, v, par, rc, cw_win(cct_sigp(), 96, 0, 48), sig2);
    if cw_decode_cert(cw_win(co, 256, 0, len), len) == 1 {
        let ok = cwv_cert(cct_identp());
        if ok == 1 {
            return cct_keep(ok, i, e, m, fresh, kind, v, par, len);
        }
    }
    cct_seedok[e] = 0;
    cct_vbad = cct_inc(cct_vbad);
    return 0;
}

// Certificate i (made from signers m, the round's entry e, its seed new
// when fresh) verified (a CertOk comes only from cwv_cert, tl0c/units.tl):
// record it and send it, so no path sends an unverified certificate.
@pre(i < CT_E && e < CT_W && kind <= 2) fn cct_keep(ok: CertOk, i: u64, e: u64, m: u64, fresh: u64, kind: u64, v: View, par: View, len: Len) -> u64 {
    cct_seedok[e] = 1;
    cct_ok[i] = m;
    if fresh == 1 {
        cct_sok[e] = m;
        cct_si[e] = i;
    }
    cct_vok = cct_inc(cct_vok);
    cct_done[i] = 1;
    cct_made[kind] = cct_inc(cct_made[kind]);
    cct_send_h(cct_out, len);
    let qn = cct_qn;
    // can't happen: a certificate fits cct_out's 256 bytes
    if len > 256 {
        rt_fatal(70);
        return 1;
    }
    if qn < CT_Q {
        cct_cpy(cw_win(cct_qbufp(), CT_QBN, 256 * qn, len), cw_win(cct_outp(), 256, 0, len), len);
        cct_qkind[qn] = kind;
        cct_qview[qn] = v;
        cct_qpar[qn] = par;
        cct_qlen[qn] = len;
        cct_qn = qn + 1;
    }
    return 1;
}

// ---- vote checks on a forked checker ----
//
// With a checker (the driver forks it and sets cct_aq, a shared ring of
// CT_AQN slots), the driver's queued-vote checks (drivers/sx_validator.tl
// vq_check: up to CT_AVN votes a batch, each with its signer's share key)
// go there instead of running their pairing checks on this thread: the
// checker checks the batch as vq_check would (one batch check, then one by
// one when it fails, cct_awork) and writes a mask of the votes that
// verified; cct_apoll (between handlers) counts them and drops the signer
// of each one that did not (cct_drop), as vq_one does, and leaves its
// sender in cct_abad for the driver. A full ring checks on this thread. A
// slot: its sequence + 1 (posted last), the checker's done sequence + 1
// (written last), the mask, the votes' count, then per vote at 64 + 320 k
// its length, sender, signer, share key (96 bytes at + 32) and bytes (at
// + 128). The wake word follows the slots.
const CT_AQN = 16;
const CT_AQS = 2048;
const CT_AQB = 32832;             // CT_AQN * CT_AQS + 64
const CT_AVN = 4;
const CT_AVS = 320;
@span(CT_AQB) var cct_aq: u64;
var cct_ah: u64;                  // batches posted
var cct_at: u64;                  // masks taken back
var cct_akick: u64;               // 1: posted since the checker was last woken
var cct_av_ok: u64;               // votes the checker verified, not yet counted by the driver
var cct_av_bad: u64;              // votes it failed, not yet counted
var cct_abad: u64;                // senders of failed votes (bit per sender), not yet taken

@span(return, CT_AQS) fn cct_aslot(t: u64) -> u64 {
    if cct_aq == 0 {
        rt_fatal(70);
        exit(70);
    }
    return mem_sl(cct_aq, CT_AQB, (t % CT_AQN) * CT_AQS, CT_AQS);
}

@span(return, 8) fn cct_awake() -> u64 {
    if cct_aq == 0 {
        rt_fatal(70);
        exit(70);
    }
    return mem_sl(cct_aq, CT_AQB, CT_AQN * CT_AQS, 8);
}

// Vote k of the next batch: 1 when there is room for the batch (a checker
// and a free slot).
fn cct_avroom() -> u64 {
    if cct_aq == 0 || wsub(cct_ah, cct_at) >= CT_AQN {
        return 0;
    }
    return 1;
}

// Vote k (len bytes at m, from sender from, signer sg, share key pk) into
// the next batch's slot.
@span(m, len, pk, 96) @pre(k < CT_AVN && len <= 192) fn cct_avadd(k: u64, m: u64, len: Len, from: u64, sg: u64, pk: u64) -> u64 {
    let s = cct_aslot(cct_ah);
    let v = mem_sl(s, CT_AQS, 64 + CT_AVS * k, CT_AVS);
    store64(v, len);
    store64(mem_sl(v, CT_AVS, 8, 8), from);
    store64(mem_sl(v, CT_AVS, 16, 8), sg);
    cct_cpy(mem_sl(v, CT_AVS, 32, 96), pk, 96);
    cct_cpy(mem_sl(v, CT_AVS, 128, len), m, len);
    return 1;
}

// The batch of n votes (cct_avadd's) posted to the checker.
@pre(n >= 1 && n <= CT_AVN) fn cct_avpost(n: u64) -> u64 {
    let t = cct_ah;
    let s = cct_aslot(t);
    store64(mem_sl(s, CT_AQS, 24, 8), n);
    store64(mem_sl(s, CT_AQS, 16, 8), 0);
    store64(s, wadd(t, 1));           // posted last
    cct_ah = wadd(t, 1);
    cct_akick = 1;
    return 1;
}

// The checker's masks back, in order: each vote that did not verify
// drops its signer. How many batches.
fn cct_apoll() -> u64 {
    if cct_aq == 0 {
        return 0;
    }
    let b = 0;
    while cct_at != cct_ah && b < CT_AQN fuel CT_AQN {
        let t = cct_at;
        let s = cct_aslot(t);
        if load64(mem_sl(s, CT_AQS, 8, 8)) != wadd(t, 1) {
            return b;
        }
        cct_at = wadd(t, 1);
        b = b + 1;
        let n = load64(mem_sl(s, CT_AQS, 24, 8));
        let mk = load64(mem_sl(s, CT_AQS, 16, 8));
        let k = 0;
        while k < n && k < CT_AVN fuel CT_AVN {
            if ((mk >> k) & 1) == 1 {
                cct_av_ok = wadd(cct_av_ok, 1);
            } else {
                let v = mem_sl(s, CT_AQS, 64 + CT_AVS * k, CT_AVS);
                cct_av_bad = wadd(cct_av_bad, 1);
                let fr = load64(mem_sl(v, CT_AVS, 8, 8));
                if fr < 64 {
                    cct_abad = cct_abad | (1 << fr);
                }
                cct_drop(load64(mem_sl(v, CT_AVS, 16, 8)));
            }
            k = k + 1;
        }
    }
    return b;
}

// The checker: slot t's batch checked if it was posted. 1 when it was.
fn cct_awork(t: u64) -> u64 {
    let s = cct_aslot(t);
    if load64(s) != wadd(t, 1) {
        return 0;
    }
    let n = load64(mem_sl(s, CT_AQS, 24, 8));
    if n > CT_AVN {
        n = 0;
    }
    let mk = 0;
    let ok = 1;
    if n >= 2 {
        cwv_vb_reset();
        let k = 0;
        while k < n && k < CT_AVN && ok == 1 fuel CT_AVN {
            let v = mem_sl(s, CT_AQS, 64 + CT_AVS * k, CT_AVS);
            let len = load64(v);
            if len > 192 || cw_decode_vote(mem_sl(v, CT_AVS, 128, len), len) == 0 || cwv_vb_add(mem_sl(v, CT_AVS, 32, 96)) != 1 {
                ok = 0;
            }
            k = k + 1;
        }
        if ok == 1 && cwv_vb_check() == 1 {
            mk = (1 << n) - 1;
        }
    }
    if mk == 0 {
        let k = 0;
        while k < n && k < CT_AVN fuel CT_AVN {
            let v = mem_sl(s, CT_AQS, 64 + CT_AVS * k, CT_AVS);
            let len = load64(v);
            if len <= 192 && cw_decode_vote(mem_sl(v, CT_AVS, 128, len), len) == 1 && cwv_vote(mem_sl(v, CT_AVS, 32, 96)) == 1 {
                mk = mk | (1 << k);
            }
            k = k + 1;
        }
    }
    store64(mem_sl(s, CT_AQS, 16, 8), mk);
    store64(mem_sl(s, CT_AQS, 8, 8), wadd(t, 1));   // written last
    return 1;
}

@span(msg, len) fn cct_vote(msg: u64, len: Len) -> u64 {
    if cct_t == 0 || cw_decode_vote(msg, len) == 0 {
        return 0;
    }
    let s = cw_signer;
    let kind = cw_kind;
    if cw_epoch != cct_epoch || s >= CT_N {
        return 0;
    }
    // can't happen: a decoded vote's kind is at most 2
    if kind > VoteKind.Finalize {
        rt_fatal(70);
        return 0;
    }
    let e = cct_entry(cw_view, 1);
    if e >= CT_W {
        return 0;
    }
    let i = e * 3 + kind;
    if cct_done[i] == 1 || ((cct_mask[i] >> s) & 1) == 1 {
        return 0;
    }
    cct_cpy(cct_at(i, s, 0), cw_payload_s(), 32);
    cct_cpy(cct_at(i, s, 32), cw_vsig_s(), 48);
    cct_cpy(cct_at(i, s, 80), cw_ssig_s(), 48);
    cct_par[i * CT_N + s] = cw_parent;
    cct_mask[i] = cct_mask[i] | (1 << s);
    return cct_try(i, s);
}

@span(a, n, b, n) @pre(n <= 48) fn cct_eq(a: u64, b: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 48 {
        if mem_ld8(a, n, j) != mem_ld8(b, n, j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn cct_proven() -> u64 {
    let s = cw_signer;
    let kind = cw_kind;
    if cct_t == 0 || cw_epoch != cct_epoch || s >= CT_N || kind > VoteKind.Finalize {
        return 0;
    }
    let e = cw_view % CT_W;
    if cct_view[e] != cw_view {
        return 0;
    }
    let i = e * 3 + kind;
    if ((cct_ok[i] >> s) & 1) == 0 || ((cct_sok[e] >> s) & 1) == 0 {
        return 0;
    }
    let r = cct_rec(i, s);
    if cct_par[i * CT_N + s] != cw_parent || mem_eq(r, cw_payload_s(), 32) == 0 || cct_eq(cct_at(i, s, 32), cw_vsig_s(), 48) == 0 {
        return 0;
    }
    return cct_eq(cct_at(cct_si[e], s, 80), cw_ssig_s(), 48);
}

fn cct_moot() -> u64 {
    let kind = cw_kind;
    if cct_t == 0 || cw_epoch != cct_epoch || kind > VoteKind.Finalize {
        return 0;
    }
    let e = cw_view % CT_W;
    if cct_view[e] != cw_view {
        return 0;
    }
    return cct_done[e * 3 + kind];
}

@after(cwv_cert) fn cct_got(kind: VoteKind, view: View, msg: u64, len: Len) -> u64 {
    if cct_t == 0 || kind > VoteKind.Finalize {
        return 0;
    }
    let e = cct_entry(view, 0);
    if e >= CT_W {
        return 0;
    }
    let i = e * 3 + kind;
    if cct_done[i] == 1 {
        return 0;
    }
    cct_done[i] = 1;
    cct_fwd[kind] = cct_inc(cct_fwd[kind]);
    cct_send_h(msg, len);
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

@drain(CT_Q) fn cct_drain(now: u64) -> u64 {
    let n = cct_qn;
    cct_qn = 0;
    let q = 0;
    while q < n fuel CT_Q {
        let ql = cct_qlen[q];
        let b = cw_win(cct_qbufp(), CT_QBN, 256 * q, ql);
        if cw_decode_cert(b, ql) == 1 {
            sx_on_cert(now, VoteKind(cct_qkind[q]), cct_epoch, cct_qview[q], cct_qpar[q], cw_payload_s(), b, ql);
        }
        q = q + 1;
    }
    return n;
}

@deterministic;
