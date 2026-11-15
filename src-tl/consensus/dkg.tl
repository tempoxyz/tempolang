// The DKG player of the tl validator (tl0): commonware-cryptography
// 2026.10.0's Feldman/Desmedt reshare (bls12381::dkg::feldman_desmedt,
// MinSig, N3f1, Mode::NonZeroCounter) as Tempo's DKG actor runs it (tempo
// crates/consensus/src/dkg/manager), from the player's side: verify each
// dealer's dealing, acknowledge it, and at the epoch boundary combine the
// selected dealers' dealings into the share of the next epoch. Build after
// crypto (bls12381_*, sha256, sha512, ed25519, blake3, transcript),
// consensus/codec.tl, verify.tl, sign.tl and consensus/epoch.tl. Names dk_.
//
// Round (Info) of epoch e: namespace "TEMPO", round = e, previous = epoch
// e's Output (none for a full DKG), dealers = its players, players = its
// next_players, reveal V1 (T12 at the epoch's boundary). Its summary is
//   Transcript::new("_COMMONWARE_CRYPTOGRAPHY_BLS12381_DKG", V0)
//   .commit("TEMPO").commit(e as u64 BE).commit(Option<Output>)
//   .commit(dealers).commit(players)[.commit(80 01): the modes (mode 0,
//   reveal 1); nothing for reveal V0].
//
// Wire (p2p channel 5, epoch-muxed): Dealer = 00 || DealerPubMsg (the
// dealer's commitment: UInt t, t compressed G2 points) || DealerPrivMsg (a
// 32-byte big-endian scalar, nonzero, canonical); Ack = 01 || 64-byte
// ed25519 signature. A dealing from dealer d is valid when its commitment
// has t = quorum(players) coefficients, a non-identity leading one, a
// constant term equal to the previous polynomial at d + 1 (reshare), and
// commitment(me + 1) = scalar * G2. The ack signs (ed25519, empty
// commonware namespace) the summary of
//   Transcript::resume(summary).fork("ack").commit(dealer key)
//   .commit(commitment).
// A dealer's signed log (block extra data) = dealer key || commitment ||
// results (00 Map<player key, 00 ack sig | 01 revealed scalar> | 01 too
// many reveals) || signature over resume(summary).fork("log").commit(log).
//
// Finalize (Player::finalize for the boundary's outcome): the selected
// dealers are the outcome Output's dealers; our dealing from each is the
// one we acknowledged, or the scalar its log reveals for us (when we hold
// none, or its log commits to another commitment); the share is their
// Lagrange combination at 0 over x = dealer index + 1 (a full DKG sums
// them), checked against the outcome's polynomial at our index + 1.
//
//   dk_init(sk, pk)             our ed25519 secret and key (32 bytes each)
//   dk_round(e, full, out, outn, coef, t, dealers, nd, players, np, v1)
//                               start the round of epoch e (set encodings
//                               as consensus/epoch.tl keeps them)
//   dk_on_msg(from, m, n)       a channel-5 message from the member with key
//                               from: the Ack reply's length (0 none), the
//                               reply at dk_reply; dk_new = 1 for a new
//                               dealing; a dealer's dealing again gets the
//                               same ack, a different one from it none
//   dk_jfd                      where dealings are appended (fdatasync)
//                               before their ack goes out (0: nowhere);
//                               dk_replay(b, n) reapplies a journal's
//                               records of the round
//   dk_on_log(x, n)             a block's extra data: 1 when it is a dealer
//                               log of this round with a valid signature
//   dk_finish(coef, t, dealers, nd, players, np)
//                               1 when the outcome's share for us is in
//                               dk_share (32 bytes, big-endian), checked
//                               against coef; else dk_why says why not
//   dk_g2_eval(coef, t, x, out) the polynomial of t compressed G2
//                               coefficients at x, compressed into out
// and the dealer's side below (dk_deal_*).

const DK_MAXD = 64;
const DK_PUBCAP = 6400;
@slots(fe, 6) const DK_ACC = 8610;
@slots(fe, 6) const DK_TMP = 8616;
@slots(fe, 4) const DK_AFF = 8622;
@slots(fe, 2) const DK_RAW = 8626;
@slots(fe, 1) const DK_X = 8628;
@slots(fe, 1) const DK_SK = 8629;
@slots(fe, 1) const DK_S = 8641;
@slots(fe, 1) const DK_SM = 8642;
@slots(fe, 1) const DK_PR = 8643;
@slots(fe, 1) const DK_SUM = 8644;

// dk_why
const DK_W_NOPLAYER = 1;
const DK_W_DEALER = 2;
const DK_W_MISSING = 3;
const DK_W_LAGRANGE = 4;
const DK_W_CHECK = 5;
const DK_W_ROUND = 6;

var dk_ns: [u8; 40] = "_COMMONWARE_CRYPTOGRAPHY_BLS12381_DKG";
var dk_app: [u8; 8] = "TEMPO";
var dk_lack: [u8; 4] = "ack";
var dk_llog: [u8; 4] = "log";
var dk_rhex: [u8; 72] = "73eda753299d7d483339d80809a1d80553bda402fffe5bfeffffffff00000001";

var dk_ready: u64;
var dk_sk: u64;
var dk_pk: u64;
var dk_tr: u64;
var dk_buf: u64;
var dk_sum: u64;
var dk_tmp: u64;
var dk_e1: u64;
var dk_e2: u64;
var dk_r: u64;
var dk_share: u64;
var dk_reply: u64;
var dk_jfd: u64;
var dk_jrec: u64;

var dk_on: u64;
var dk_epoch: u64;
var dk_full: u64;
var dk_pcoef: u64;
var dk_pt: u64;
var dk_dealers: u64;
var dk_nd: u64;
var dk_players: u64;
var dk_np: u64;
var dk_me: u64;
var dk_q: u64;
var dk_new: u64;
var dk_why: u64;

var dk_got: [u64; DK_MAXD];
var dk_publen: [u64; DK_MAXD];
var dk_logseen: [u64; DK_MAXD];
var dk_hasrev: [u64; DK_MAXD];
var dk_logack: [u64; DK_MAXD];   // 1 its log carries an ack of ours, 2 our ack byte for byte
var dk_pub: u64;
var dk_priv: u64;
var dk_ack: u64;
var dk_lph: u64;
var dk_rev: u64;

var dk_n_deal: u64;
var dk_n_bad: u64;
var dk_n_ack: u64;
var dk_n_logs: u64;
var dk_n_logbad: u64;
var dk_n_logack: u64;
var dk_n_rev: u64;
var dk_n_used_rev: u64;

fn dk_hexval(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    return c - 87;
}

fn dk_init(sk: u64, pk: u64) -> u64 {
    if dk_ready == 1 {
        return 0;
    }
    dk_sk = sk;
    dk_pk = pk;
    dk_tr = arena_alloc(TR_BYTES);
    dk_buf = arena_alloc(65536);
    dk_sum = arena_alloc(32);
    dk_tmp = arena_alloc(64);
    dk_e1 = arena_alloc(96);
    dk_e2 = arena_alloc(96);
    dk_r = arena_alloc(32);
    dk_share = arena_alloc(32);
    dk_reply = arena_alloc(128);
    dk_jrec = arena_alloc(DK_PUBCAP + 64);
    dk_pub = arena_alloc(DK_MAXD * DK_PUBCAP);
    dk_priv = arena_alloc(DK_MAXD * 32);
    dk_ack = arena_alloc(DK_MAXD * 64);
    dk_lph = arena_alloc(DK_MAXD * 32);
    dk_rev = arena_alloc(DK_MAXD * 32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(dk_r + i, dk_hexval(dk_rhex[2 * i]) * 16 + dk_hexval(dk_rhex[2 * i + 1]));
        i = i + 1;
    }
    dk_ready = 1;
    return 0;
}

// N3f1 quorum of n: n - (n - 1) / 3.
fn dk_quorum(n: u64) -> u64 {
    return n - (n - 1) / 3;
}

// Projective G2 point p compressed into out (96 bytes).
@slots(fe, p)
fn dk_g2_out(p: u64, out: u64) -> u64 {
    let inf = ct_g2_to_affine(DK_AFF, p);
    g2_compress(DK_RAW, DK_AFF, inf);
    cws_raw_bytes(DK_RAW, out, 48);
    cws_raw_bytes(DK_RAW + 1, out + 48, 48);
    return 0;
}

// Compressed G2 at a into projective slot d; 1 ok.
@slots(fe, d)
fn dk_g2_in(d: u64, a: u64) -> u64 {
    cwv_load(DK_RAW, a, 48);
    cwv_load(DK_RAW + 1, a + 48, 48);
    if g2_decompress(DK_AFF, DK_RAW) != 1 {
        return 0;
    }
    ct_g2_from_affine(d, DK_AFF);
    return 1;
}

fn dk_g2_eval(coef: u64, t: u64, x: u64, out: u64) -> u64 {
    if t == 0 {
        return 0;
    }
    if dk_g2_in(DK_ACC, coef + 96 * (t - 1)) == 0 {
        return 0;
    }
    let j = t - 1;
    while j > 0 fuel 256 {
        j = j - 1;
        fp_zero_raw(DK_X);
        fe[DK_X * NL] = x;
        ct_g2_mul(DK_ACC, DK_ACC, DK_X);
        if dk_g2_in(DK_TMP, coef + 96 * j) == 0 {
            return 0;
        }
        ct_g2_add(DK_TMP, DK_ACC, DK_TMP);
        ct_g2_copy(DK_ACC, DK_TMP);
    }
    dk_g2_out(DK_ACC, out);
    return 1;
}

// scalar (32 bytes BE at s) * G2, compressed into out.
fn dk_g2_base(s: u64, out: u64) -> u64 {
    cwv_load(DK_SK, s, 32);
    ct_g2_from_affine(DK_TMP, S_G2GEN);
    ct_g2_mul(DK_ACC, DK_TMP, DK_SK);
    dk_g2_out(DK_ACC, out);
    return 0;
}

// 1 when the 32-byte big-endian scalar at s is in 1..r-1.
fn dk_scalar_ok(s: u64) -> u64 {
    if ep_cmp(s, dk_r, 32) != 0 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        if load8(s + i) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// UInt at buf + pos (canonical, 32 bits); sets cw_pos past it.
fn dk_uint(buf: u64, pos: u64, end: u64) -> u64 {
    cw_pos = pos;
    cw_end = end;
    cw_err = 0;
    return cw_uint(buf, 32);
}

fn dk_round(e: u64, full: u64, out: u64, outn: u64, coef: u64, t: u64, dealers: u64, nd: u64, players: u64, np: u64, v1: u64) -> u64 {
    dk_on = 0;
    if nd > DK_MAXD || np > DK_MAXD || outn + 64 > 65536 {
        return 0;
    }
    dk_epoch = e;
    dk_full = full;
    dk_pcoef = coef;
    dk_pt = t;
    dk_dealers = dealers;
    dk_nd = nd;
    dk_players = players;
    dk_np = np;
    dk_me = ep_set_find(players, np, dk_pk);
    dk_q = dk_quorum(np);
    let i = 0;
    while i < DK_MAXD fuel DK_MAXD {
        dk_got[i] = 0;
        dk_logseen[i] = 0;
        dk_hasrev[i] = 0;
        dk_logack[i] = 0;
        i = i + 1;
    }
    let t0 = dk_tr;
    tr_new(t0, bufaddr(dk_ns), 37, TR_V0);
    tr_commit(t0, bufaddr(dk_app), 5);
    i = 0;
    while i < 8 fuel 8 {
        store8(dk_buf + i, (e >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    tr_commit(t0, dk_buf, 8);
    if full == 1 {
        store8(dk_buf, 0);
        tr_commit(t0, dk_buf, 1);
    } else {
        store8(dk_buf, 1);
        ep_cpy(dk_buf + 1, out, outn);
        tr_commit(t0, dk_buf, outn + 1);
    }
    tr_commit(t0, dealers, 1 + 32 * nd);
    tr_commit(t0, players, 1 + 32 * np);
    if v1 == 1 {
        store8(dk_buf, 128);
        store8(dk_buf + 1, 1);
        tr_commit(t0, dk_buf, 2);
    }
    tr_summarize(t0, dk_sum);
    dk_on = 1;
    return 1;
}

// The commitment at c (UInt t, t points; n bytes in all): 1 when it has
// dk_q coefficients, a non-identity leading one and (reshare) the constant
// term of dealer d's previous share key.
fn dk_check_pub(d: u64, c: u64, n: u64) -> u64 {
    let t = dk_uint(c, 0, n);
    if cw_err != 0 || t != dk_q || cw_pos + 96 * t != n {
        return 0;
    }
    let p = c + cw_pos;
    // compressed infinity: flag bit 0x40 of the first byte
    if (load8(p + 96 * (t - 1)) & 64) != 0 {
        return 0;
    }
    if dk_full == 0 {
        if dk_g2_eval(dk_pcoef, dk_pt, d + 1, dk_e1) == 0 {
            return 0;
        }
        if ep_eq(dk_e1, p, 96) == 0 {
            return 0;
        }
    }
    return 1;
}

// commitment c (n bytes) at x = me + 1 equals scalar s * G2.
fn dk_check_priv(c: u64, n: u64, s: u64) -> u64 {
    let t = dk_uint(c, 0, n);
    if dk_g2_eval(c + cw_pos, t, dk_me + 1, dk_e1) == 0 {
        return 0;
    }
    dk_g2_base(s, dk_e2);
    return ep_eq(dk_e1, dk_e2, 96);
}

// Our ack of dealer d's commitment c (n bytes) into dk_ack + 64 d.
fn dk_sign_ack(d: u64, c: u64, n: u64) -> u64 {
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_lack), 3, dk_tr);
    tr_commit(dk_tr, ep_set_key(dk_dealers, d), 32);
    tr_commit(dk_tr, c, n);
    tr_summarize(dk_tr, dk_tmp);
    ed25519_sign_ns(dk_sk, dk_tmp, 0, dk_tmp, 32, dk_ack + 64 * d);
    return 0;
}

@effect(ack) fn dk_put_ack(d: u64) -> u64 {
    store8(dk_reply, 1);
    ep_cpy(dk_reply + 1, dk_ack + 64 * d, 64);
    return 65;
}

// Journal record: epoch, dealer, commitment length (8 bytes LE each), the
// commitment, the scalar.
fn dk_persist(d: u64) -> u64 {
    if dk_jfd == 0 {
        return 0;
    }
    let r = dk_jrec;
    ep_put64(r, dk_epoch);
    ep_put64(r + 8, d);
    ep_put64(r + 16, dk_publen[d]);
    ep_cpy(r + 24, dk_pub + DK_PUBCAP * d, dk_publen[d]);
    ep_cpy(r + 24 + dk_publen[d], dk_priv + 32 * d, 32);
    let len = 24 + dk_publen[d] + 32;
    let k = 0;
    while k < len fuel 1024 {
        let w = syscall6(SYS_WRITE, dk_jfd, r + k, len - k, 0, 0, 0);
        if slt(w, 0) == 1 || w == 0 {
            return 0;
        }
        k = k + w;
    }
    syscall6(75, dk_jfd, 0, 0, 0, 0, 0);
    return 1;
}

// A dealing (commitment c, n bytes; scalar s) from dealer d: 1 accepted.
fn dk_take(d: u64, c: u64, n: u64, s: u64) -> u64 {
    if n > DK_PUBCAP || dk_scalar_ok(s) == 0 {
        return 0;
    }
    if dk_check_pub(d, c, n) == 0 || dk_check_priv(c, n, s) == 0 {
        return 0;
    }
    ep_cpy(dk_pub + DK_PUBCAP * d, c, n);
    dk_publen[d] = n;
    ep_cpy(dk_priv + 32 * d, s, 32);
    dk_sign_ack(d, c, n);
    dk_got[d] = 1;
    return 1;
}

@run fn dk_on_msg(from: u64, m: u64, n: u64) -> u64 {
    dk_new = 0;
    if dk_on == 0 || n < 1 {
        return 0;
    }
    if load8(m) != 0 {
        // an Ack of our dealing
        dk_on_ack(from, m, n);
        return 0;
    }
    let d = ep_set_find(dk_dealers, dk_nd, from);
    if d == U64_ALL || dk_me == U64_ALL {
        dk_n_bad = dk_n_bad + 1;
        return 0;
    }
    dk_n_deal = dk_n_deal + 1;
    if dk_got[d] == 1 {
        return dk_reack(d, m, n);
    }
    return dk_fresh(d, m, n);
}

// The dealing m (n bytes) again from dealer d, whose dealing we hold (a
// dealer resends until it has our ack): the same ack; any other dealing
// from it gets none.
@grant(ack) fn dk_reack(d: u64, m: u64, n: u64) -> u64 {
    let pl = dk_publen[d];
    if n != 1 + pl + 32 || ep_eq(m + 1, dk_pub + DK_PUBCAP * d, pl) == 0 || ep_eq(m + 1 + pl, dk_priv + 32 * d, 32) == 0 {
        dk_n_bad = dk_n_bad + 1;
        return 0;
    }
    dk_n_ack = dk_n_ack + 1;
    return dk_put_ack(d);
}

// The first dealing m (n bytes) from dealer d: acked once dk_take checked
// and kept it.
@grant(ack) fn dk_fresh(d: u64, m: u64, n: u64) -> u64 {
    let t = dk_uint(m, 1, n);
    if cw_err != 0 || t == 0 || t > DK_MAXD {
        dk_n_bad = dk_n_bad + 1;
        return 0;
    }
    let cn = cw_pos - 1 + 96 * t;
    if 1 + cn + 32 != n {
        dk_n_bad = dk_n_bad + 1;
        return 0;
    }
    if dk_take(d, m + 1, cn, m + 1 + cn) == 0 {
        dk_n_bad = dk_n_bad + 1;
        return 0;
    }
    dk_persist(d);
    dk_new = 1;
    dk_n_ack = dk_n_ack + 1;
    return dk_put_ack(d);
}

fn dk_replay(b: u64, n: u64) -> u64 {
    let k = 0;
    let got = 0;
    while k + 24 <= n fuel 4096 {
        let e = ep_get64(b + k);
        let d = ep_get64(b + k + 8);
        let pl = ep_get64(b + k + 16);
        if pl > DK_PUBCAP || k + 24 + pl + 32 > n {
            return got;
        }
        if dk_on == 1 && e == dk_epoch && d < dk_nd && dk_got[d] == 0 {
            if dk_take(d, b + k + 24, pl, b + k + 24 + pl) == 1 {
                got = got + 1;
            }
        }
        k = k + 24 + pl + 32;
    }
    return got;
}

@run fn dk_on_log(x: u64, n: u64) -> u64 {
    if dk_on == 0 || n < 32 + 1 + 96 + 1 + 64 {
        return 0;
    }
    let d = ep_set_find(dk_dealers, dk_nd, x);
    if d == U64_ALL || dk_logseen[d] == 1 {
        return 0;
    }
    let t = dk_uint(x, 32, n);
    if cw_err != 0 || t == 0 || t > DK_MAXD {
        return 0;
    }
    let c = x + 32;
    let cn = cw_pos - 32 + 96 * t;
    if 32 + cn >= n {
        return 0;
    }
    let p = 32 + cn;
    let tag = load8(x + p);
    p = p + 1;
    let keys = 0;
    let nk = 0;
    let vals = 0;
    if tag == 0 {
        nk = dk_uint(x, p, n);
        if cw_err != 0 || nk > DK_MAXD {
            return 0;
        }
        keys = x + cw_pos;
        p = cw_pos + 32 * nk;
        if p > n {
            return 0;
        }
        let nv = dk_uint(x, p, n);
        if cw_err != 0 || nv != nk {
            return 0;
        }
        p = cw_pos;
        vals = p;
        let i = 0;
        while i < nk fuel DK_MAXD {
            if p >= n {
                return 0;
            }
            let vt = load8(x + p);
            if vt == 0 {
                p = p + 65;
            } else if vt == 1 {
                p = p + 33;
            } else {
                return 0;
            }
            i = i + 1;
        }
    } else if tag != 1 {
        return 0;
    }
    if p + 64 != n {
        return 0;
    }
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_llog), 3, dk_tr);
    tr_commit(dk_tr, c, p - 32);
    tr_summarize(dk_tr, dk_tmp);
    if ed25519_verify_ns(x, dk_tmp, 0, dk_tmp, 32, x + p) != 0 {
        dk_n_logbad = dk_n_logbad + 1;
        return 0;
    }
    dk_n_logs = dk_n_logs + 1;
    dk_logseen[d] = 1;
    sha256_to(c, cn, dk_lph + 32 * d);
    if tag == 0 {
        let i = 0;
        let q = vals;
        while i < nk fuel DK_MAXD {
            let vt = load8(x + q);
            if ep_eq(keys + 32 * i, dk_pk, 32) == 1 {
                if vt == 1 {
                    if dk_scalar_ok(x + q + 1) == 1 {
                        ep_cpy(dk_rev + 32 * d, x + q + 1, 32);
                        dk_hasrev[d] = 1;
                        dk_n_rev = dk_n_rev + 1;
                    }
                } else {
                    dk_logack[d] = 1;
                    dk_n_logack = dk_n_logack + 1;
                    if dk_got[d] == 1 && ep_eq(x + q + 1, dk_ack + 64 * d, 64) == 1 {
                        dk_logack[d] = 2;
                    }
                }
            }
            if vt == 0 {
                q = q + 65;
            } else {
                q = q + 33;
            }
            i = i + 1;
        }
    }
    return 1;
}

fn dk_finish(coef: u64, t: u64, dealers: u64, nd: u64, players: u64, np: u64) -> u64 {
    dk_why = 0;
    if dk_on == 0 {
        dk_why = DK_W_ROUND;
        return 0;
    }
    let me = ep_set_find(players, np, dk_pk);
    if me == U64_ALL || nd == 0 || nd > TH_MAX {
        dk_why = DK_W_NOPLAYER;
        return 0;
    }
    // the selected dealers' indices in the round's dealers
    let i = 0;
    while i < nd fuel DK_MAXD {
        let d = ep_set_find(dk_dealers, dk_nd, ep_set_key(dealers, i));
        if d == U64_ALL {
            dk_why = DK_W_DEALER;
            return 0;
        }
        th_x[i] = d + 1;
        i = i + 1;
    }
    if dk_full == 0 && th_lagrange0(nd) == 0 {
        dk_why = DK_W_LAGRANGE;
        return 0;
    }
    fr_from_u64(DK_SUM, 0);
    i = 0;
    while i < nd fuel DK_MAXD {
        let d = th_x[i] - 1;
        let s = 0;
        if dk_got[d] == 1 {
            s = dk_priv + 32 * d;
            if dk_logseen[d] == 1 {
                sha256_to(dk_pub + DK_PUBCAP * d, dk_publen[d], dk_tmp);
                if ep_eq(dk_tmp, dk_lph + 32 * d, 32) == 0 {
                    s = 0;
                }
            }
        }
        if s == 0 && dk_hasrev[d] == 1 {
            s = dk_rev + 32 * d;
            dk_n_used_rev = dk_n_used_rev + 1;
        }
        if s == 0 {
            dk_why = DK_W_MISSING;
            return 0;
        }
        cwv_load(DK_S, s, 32);
        ct_fr_to_mont(DK_SM, DK_S);
        if dk_full == 0 {
            ct_fr_mul(DK_PR, DK_SM, TH_LAM + i);
            ct_fr_add(DK_SUM, DK_SUM, DK_PR);
        } else {
            ct_fr_add(DK_SUM, DK_SUM, DK_SM);
        }
        i = i + 1;
    }
    ct_fr_from_mont(DK_S, DK_SUM);
    cws_raw_bytes(DK_S, dk_share, 32);
    if dk_g2_eval(coef, t, me + 1, dk_e1) == 0 {
        dk_why = DK_W_CHECK;
        return 0;
    }
    dk_g2_base(dk_share, dk_e2);
    if ep_eq(dk_e1, dk_e2, 96) == 0 {
        dk_why = DK_W_CHECK;
        return 0;
    }
    return 1;
}

// --- dealing ------------------------------------------------------------------
//
// The dealer's side (commonware Dealer::start / receive_player_ack /
// finalize): a polynomial of degree quorum(players) - 1 whose constant term
// is our previous share (a fresh scalar for a full DKG), its commitment
// (each coefficient times G2), each player's evaluation at its index + 1,
// the players' acks (ed25519 over resume(summary).fork("ack").commit(our
// key).commit(commitment)) and the signed log (an ack for each player that
// sent one, the evaluation revealed for the others, or too many reveals
// past max_faults(players)). The coefficients come from sha256(secret key,
// epoch, index) (512 bits reduced mod r), so a restarted dealer deals the
// same polynomial again.
//   dk_deal_start(share)        1 when we deal in this round (share: our
//                               previous share, 32 bytes BE, or 0)
//   dk_deal_msg(j)              the Dealer message for player j at
//                               dk_dmsg; its length
//   dk_on_ack(from, m, n)       a player's Ack: 1 accepted
//   dk_deal_log(out)            our SignedDealerLog at out; its length

@slots(fe, 1) const DK_A = 8645;
@slots(fe, 1) const DK_B = 8646;
@slots(fe, 1) const DK_C = 8647;
@slots(fe, 1) const DK_XM = 8648;
@slots(fe, 1) const DK_T256 = 8649;
var dk_dtag: [u8; 24] = "tempolang dkg dealer";

var dk_d_on: u64;
var dk_d_me: u64;
var dk_dpoly: u64;
var dk_dcom: u64;
var dk_dcomn: u64;
var dk_dpriv: u64;
var dk_dack: u64;
var dk_dacked: [u64; DK_MAXD];
var dk_dsum: u64;
var dk_dmsg: u64;
var dk_n_dacks: u64;
var dk_n_dackbad: u64;

// Scalar i of the round's polynomial (32 bytes BE at out).
fn dk_rand(i: u64, out: u64) -> u64 {
    let b = dk_buf;
    ep_cpy(b, dk_sk, 32);
    ep_put64(b + 32, dk_epoch);
    ep_put64(b + 40, i);
    ep_cpy(b + 48, bufaddr(dk_dtag), 20);
    store8(b + 68, 0);
    sha256_to(b, 69, b + 128);
    store8(b + 68, 1);
    sha256_to(b, 69, b + 160);
    // hi 2^256 + lo mod r, in Montgomery form: M(lo) + M(hi) M(2^256) / R
    fr_from_u64(DK_T256, 4294967296);
    ct_fr_mul(DK_T256, DK_T256, DK_T256);
    ct_fr_mul(DK_T256, DK_T256, DK_T256);
    ct_fr_mul(DK_T256, DK_T256, DK_T256);
    cwv_load(DK_A, b + 128, 32);
    ct_fr_to_mont(DK_A, DK_A);
    cwv_load(DK_B, b + 160, 32);
    ct_fr_to_mont(DK_B, DK_B);
    ct_fr_mul(DK_C, DK_A, DK_T256);
    ct_fr_add(DK_C, DK_C, DK_B);
    ct_fr_from_mont(DK_A, DK_C);
    cws_raw_bytes(DK_A, out, 32);
    return 0;
}

// Our polynomial at x (32 bytes BE into out): Horner over Fr.
fn dk_deval(x: u64, out: u64) -> u64 {
    fr_from_u64(DK_XM, x);
    cwv_load(DK_C, dk_dpoly + 32 * (dk_q - 1), 32);
    ct_fr_to_mont(DK_C, DK_C);
    let k = dk_q - 1;
    while k > 0 fuel 256 {
        k = k - 1;
        ct_fr_mul(DK_C, DK_C, DK_XM);
        cwv_load(DK_A, dk_dpoly + 32 * k, 32);
        ct_fr_to_mont(DK_A, DK_A);
        ct_fr_add(DK_C, DK_C, DK_A);
    }
    ct_fr_from_mont(DK_A, DK_C);
    cws_raw_bytes(DK_A, out, 32);
    return 0;
}

fn dk_deal_start(share: u64) -> u64 {
    dk_d_on = 0;
    if dk_on == 0 || dk_q == 0 || dk_q > DK_MAXD {
        return 0;
    }
    dk_d_me = ep_set_find(dk_dealers, dk_nd, dk_pk);
    if dk_d_me == U64_ALL || (dk_full == 0 && share == 0) {
        return 0;
    }
    if dk_dpoly == 0 {
        dk_dpoly = arena_alloc(DK_MAXD * 32);
        dk_dcom = arena_alloc(DK_PUBCAP);
        dk_dpriv = arena_alloc(DK_MAXD * 32);
        dk_dack = arena_alloc(DK_MAXD * 64);
        dk_dsum = arena_alloc(32);
        dk_dmsg = arena_alloc(DK_PUBCAP + 64);
    }
    let i = 0;
    while i < dk_q fuel DK_MAXD {
        if i == 0 && dk_full == 0 {
            ep_cpy(dk_dpoly, share, 32);
        } else {
            dk_rand(i, dk_dpoly + 32 * i);
        }
        i = i + 1;
    }
    store8(dk_dcom, dk_q);
    i = 0;
    while i < dk_q fuel DK_MAXD {
        dk_g2_base(dk_dpoly + 32 * i, dk_dcom + 1 + 96 * i);
        i = i + 1;
    }
    dk_dcomn = 1 + 96 * dk_q;
    i = 0;
    while i < dk_np fuel DK_MAXD {
        dk_deval(i + 1, dk_dpriv + 32 * i);
        dk_dacked[i] = 0;
        i = i + 1;
    }
    dk_n_dacks = 0;
    dk_n_dackbad = 0;
    // the summary each player's ack signs
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_lack), 3, dk_tr);
    tr_commit(dk_tr, dk_pk, 32);
    tr_commit(dk_tr, dk_dcom, dk_dcomn);
    tr_summarize(dk_tr, dk_dsum);
    // our own player takes our dealing directly
    if dk_me != U64_ALL && dk_got[dk_d_me] == 0 {
        if dk_take(dk_d_me, dk_dcom, dk_dcomn, dk_dpriv + 32 * dk_me) == 1 {
            dk_persist(dk_d_me);
        }
    }
    if dk_me != U64_ALL && dk_got[dk_d_me] == 1 {
        ep_cpy(dk_dack + 64 * dk_me, dk_ack + 64 * dk_d_me, 64);
        dk_dacked[dk_me] = 1;
        dk_n_dacks = dk_n_dacks + 1;
    }
    dk_d_on = 1;
    return 1;
}

fn dk_deal_msg(j: u64) -> u64 {
    if dk_d_on == 0 || j >= dk_np {
        return 0;
    }
    store8(dk_dmsg, 0);
    ep_cpy(dk_dmsg + 1, dk_dcom, dk_dcomn);
    ep_cpy(dk_dmsg + 1 + dk_dcomn, dk_dpriv + 32 * j, 32);
    return 1 + dk_dcomn + 32;
}

@run fn dk_on_ack(from: u64, m: u64, n: u64) -> u64 {
    if dk_d_on == 0 || n != 65 || load8(m) != 1 {
        return 0;
    }
    let j = ep_set_find(dk_players, dk_np, from);
    if j == U64_ALL {
        dk_n_dackbad = dk_n_dackbad + 1;
        return 0;
    }
    if dk_dacked[j] == 1 {
        return 1;
    }
    if ed25519_verify_ns(from, dk_tmp, 0, dk_dsum, 32, m + 1) != 0 {
        dk_n_dackbad = dk_n_dackbad + 1;
        return 0;
    }
    ep_cpy(dk_dack + 64 * j, m + 1, 64);
    dk_dacked[j] = 1;
    dk_n_dacks = dk_n_dacks + 1;
    return 1;
}

fn dk_deal_log(out: u64) -> u64 {
    if dk_d_on == 0 {
        return 0;
    }
    ep_cpy(out, dk_pk, 32);
    ep_cpy(out + 32, dk_dcom, dk_dcomn);
    let p = 32 + dk_dcomn;
    let reveals = dk_np - dk_n_dacks;
    if reveals > (dk_np - 1) / 3 {
        store8(out + p, 1);
        p = p + 1;
    } else {
        store8(out + p, 0);
        store8(out + p + 1, dk_np);
        p = p + 2;
        ep_cpy(out + p, dk_players + 1, 32 * dk_np);
        p = p + 32 * dk_np;
        store8(out + p, dk_np);
        p = p + 1;
        let j = 0;
        while j < dk_np fuel DK_MAXD {
            if dk_dacked[j] == 1 {
                store8(out + p, 0);
                ep_cpy(out + p + 1, dk_dack + 64 * j, 64);
                p = p + 65;
            } else {
                store8(out + p, 1);
                ep_cpy(out + p + 1, dk_dpriv + 32 * j, 32);
                p = p + 33;
            }
            j = j + 1;
        }
    }
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_llog), 3, dk_tr);
    tr_commit(dk_tr, out + 32, p - 32);
    tr_summarize(dk_tr, dk_tmp);
    ed25519_sign_ns(dk_sk, dk_tmp, 0, dk_tmp, 32, out + p);
    return p + 64;
}

@legacy;
