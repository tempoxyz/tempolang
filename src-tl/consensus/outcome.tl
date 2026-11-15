// The DKG outcome a boundary block carries (tl0): commonware-cryptography
// 2026.10.0's observe (bls12381::dkg::feldman_desmedt::observe, N3f1) over
// the round's dealer logs, wrapped into Tempo's OnchainDkgOutcome as its
// proposer writes it into the extra data of the epoch's last block (tempo
// crates/consensus application build -> parent_state boundary_outcome).
// Build after consensus/dkg.tl (the round is dk_round's: summary, dealers,
// players, previous polynomial). Names oc_.
//
// Logs (Tempo's DKG actor): a dealer's first signed log of the round in a
// finalized block of the epoch counts (later ones are dropped), then, for
// dealers with none, the oldest in the notarized blocks from the finalized
// tip to the boundary's parent. The caller adds them in that order
// (oc_add: first wins); oc_keep / oc_add_kept keep the finalized blocks'
// extra data across the epoch so the proposer of the boundary has them.
//
// Observe (Logs::select + Observe::reckon): in dealer order (the dealer set
// is sorted), take the first required = max(quorum(dealers), quorum of the
// previous output) logs that are usable: commitment of quorum(players)
// coefficients with a non-identity leading one and (reshare) the dealer's
// previous share key as constant term; results either "too many reveals"
// (unusable, not a fault) or exactly the round's players, every ack an
// ed25519 signature of that player over resume(summary).fork("ack")
// .commit(dealer).commit(commitment), at most max_faults(players) reveals,
// each a scalar s with commitment(player + 1) = s G2. Fewer usable logs
// than required: the round fails and the previous Output carries forward.
// revealed = the players revealed in at least reveal_threshold (V1:
// required - max_faults(previous players)) of the selected logs; the
// public polynomial = the selected commitments interpolated at 0 over
// x = dealer index + 1 (Lagrange, coefficient by coefficient), or their sum
// for a full DKG; Output = summary, Sharing (mode 0, total = players,
// polynomial), selected dealers, players, revealed.
//
// OnchainDkgOutcome = UInt(epoch + 1) || Output || next players (set) ||
// is_next_full_dkg (bool), the next players and the flag read from the
// validator config at the parent (consensus/vcfg.tl).
//
//   oc_init()                   buffers
//   oc_begin()                  forget the logs added for a round
//   oc_add(x, n)                a block's extra data: 1 when it is a signed
//                               log of the round (signature checked) from a
//                               dealer without one yet; oc_last_d its dealer
//   oc_keep(h, x, n)            keep a finalized block's extra data (height
//                               h); drops what is older than the previous
//                               epoch
//   oc_add_kept(e, below)       oc_add the kept extra data of epoch e at
//                               heights below `below`, oldest first
//   oc_observe(out)             the round's Output at out: its length, or 0
//                               when the round fails (too few usable logs);
//                               oc_nsel, oc_sel[i] the selected dealers
//   oc_outcome(out, cur, curn, next, nn, full)
//                               the boundary block's OnchainDkgOutcome for
//                               the epoch after dk_epoch (cur: the epoch's
//                               outcome, whose Output a failed round
//                               carries; next: the next players' set
//                               encoding, nn of them); its length, 0 on a
//                               malformed input

const OC_LCAP = 16384;
const OC_NK = 4096;
const OC_NK1 = 4097;
@slots(fe, 6) const OC_ACC = 8650;
@slots(fe, 6) const OC_P = 8656;
@slots(fe, 6) const OC_Q = 8662;
@slots(fe, 6) const OC_T = 8668;
@slots(fe, 1) const OC_S = 8674;

var oc_ready: u64;
var oc_dl: u64;                  // DK_MAXD logs of the round
var oc_dln: [u64; DK_MAXD];
var oc_dok: [u64; DK_MAXD];      // 0 unchecked, 1 usable, 2 unusable
// the lowest epoch whose kept logs are not dropped (the voter's: a node
// ahead of it keeps the logs of the epochs the voter has yet to enter)
var oc_floor: u64;
var oc_kn: [u64; OC_NK];
var oc_kh: [u64; OC_NK];
// each kept log in its own allocation (oc_kp, oc_kc bytes), reused by later
// logs that fit: memory follows the logs held, not OC_NK * OC_LCAP
var oc_kp: [u64; OC_NK];
var oc_kc: [u64; OC_NK];
var oc_tmp: u64;
var oc_e1: u64;
var oc_e2: u64;
var oc_last_d: u64;
@capacity(DK_MAXD, drop) var oc_nsel: u64;
var oc_sel: [u64; DK_MAXD];
var oc_nrev: [u64; DK_MAXD];

// the parsed log (oc_parse)
var oc_p_d: u64;
var oc_p_c: u64;
var oc_p_cn: u64;
var oc_p_t: u64;
var oc_p_tag: u64;
var oc_p_keys: u64;
var oc_p_nk: u64;
var oc_p_vals: u64;

var oc_n_logs: u64;
var oc_n_bad: u64;
var oc_n_dup: u64;

@once fn oc_init() -> u64 {
    if oc_ready == 1 {
        return 0;
    }
    oc_dl = arena_alloc(DK_MAXD * OC_LCAP);
    oc_tmp = arena_alloc(64);
    oc_e1 = arena_alloc(96);
    oc_e2 = arena_alloc(96);
    oc_ready = 1;
    return 0;
}

fn oc_begin() -> u64 {
    oc_init();
    let i = 0;
    while i < DK_MAXD fuel DK_MAXD {
        oc_dln[i] = 0;
        oc_dok[i] = 0;
        i = i + 1;
    }
    oc_nsel = 0;
    oc_n_logs = 0;
    oc_n_bad = 0;
    oc_n_dup = 0;
    return 0;
}

// The signed log at x (n bytes) against the round: fills oc_p_*; 1 when it
// decodes and its signature verifies.
fn oc_parse(x: u64, n: u64) -> u64 {
    if dk_on == 0 || n < 32 + 1 + 96 + 1 + 64 {
        return 0;
    }
    let d = ep_set_find(dk_dealers, dk_nd, x);
    if d == U64_ALL {
        return 0;
    }
    let t = dk_uint(x, 32, n);
    if cw_err != 0 || t == 0 || t > DK_MAXD {
        return 0;
    }
    let cn = cw_pos - 32 + 96 * t;
    if 32 + cn >= n {
        return 0;
    }
    let p = 32 + cn;
    let tag = load8(x + p);
    p = p + 1;
    oc_p_nk = 0;
    if tag == 0 {
        let nk = dk_uint(x, p, n);
        if cw_err != 0 || nk > DK_MAXD {
            return 0;
        }
        oc_p_keys = x + cw_pos;
        p = cw_pos + 32 * nk;
        if p > n {
            return 0;
        }
        let nv = dk_uint(x, p, n);
        if cw_err != 0 || nv != nk {
            return 0;
        }
        p = cw_pos;
        oc_p_vals = x + p;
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
        oc_p_nk = nk;
    } else if tag != 1 {
        return 0;
    }
    if p + 64 != n {
        return 0;
    }
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_llog), 3, dk_tr);
    tr_commit(dk_tr, x + 32, p - 32);
    tr_summarize(dk_tr, oc_tmp);
    if ed25519_verify_ns(x, oc_tmp, 0, oc_tmp, 32, x + p) != 0 {
        return 0;
    }
    oc_p_d = d;
    oc_p_c = x + 32;
    oc_p_cn = cn;
    oc_p_t = t;
    oc_p_tag = tag;
    return 1;
}

fn oc_add(x: u64, n: u64) -> u64 {
    oc_init();
    oc_last_d = U64_ALL;
    if n > OC_LCAP || oc_parse(x, n) == 0 {
        oc_n_bad = oc_n_bad + 1;
        return 0;
    }
    oc_last_d = oc_p_d;
    if oc_dln[oc_p_d] != 0 {
        oc_n_dup = oc_n_dup + 1;
        return 0;
    }
    ep_cpy(oc_dl + OC_LCAP * oc_p_d, x, n);
    oc_dln[oc_p_d] = n;
    oc_dok[oc_p_d] = 0;
    oc_n_logs = oc_n_logs + 1;
    return 1;
}

fn oc_keep(h: u64, x: u64, n: u64) -> u64 {
    oc_init();
    if n == 0 || n > OC_LCAP {
        return 0;
    }
    let e = ep_of(h);
    let i = 0;
    let free = U64_ALL;
    while i < OC_NK fuel OC_NK {
        if oc_kn[i] != 0 {
            if oc_kh[i] == h {
                return 0;
            }
            if ep_of(oc_kh[i]) + 1 < e && ep_of(oc_kh[i]) < oc_floor {
                oc_kn[i] = 0;
            }
        }
        if oc_kn[i] == 0 && free == U64_ALL {
            free = i;
        }
        i = i + 1;
    }
    if free == U64_ALL {
        return 0;
    }
    if oc_kc[free] < n {
        let c = (n + 2047) & 0xfffffffffffff800;
        oc_kp[free] = arena_alloc(c);
        oc_kc[free] = c;
    }
    ep_cpy(oc_kp[free], x, n);
    oc_kn[free] = n;
    oc_kh[free] = h;
    return 1;
}

fn oc_add_kept(e: u64, below: u64) -> u64 {
    oc_init();
    let lo = ep_first(e);
    let got = 0;
    let done = 0;
    // oldest first: each round the lowest height above the last one taken
    let last = 0;
    let first = 1;
    while done == 0 fuel OC_NK1 {
        let best = U64_ALL;
        let i = 0;
        while i < OC_NK fuel OC_NK {
            let h = oc_kh[i];
            if oc_kn[i] != 0 && h >= lo && h < below && (first == 1 || h > last) {
                if best == U64_ALL || h < oc_kh[best] {
                    best = i;
                }
            }
            i = i + 1;
        }
        if best == U64_ALL {
            done = 1;
        } else {
            last = oc_kh[best];
            first = 0;
            got = got + oc_add(oc_kp[best], oc_kn[best]);
        }
    }
    return got;
}

// Dealer d's log: 1 usable (Available), 0 not.
fn oc_check(d: u64) -> u64 {
    if oc_dok[d] != 0 {
        if oc_dok[d] == 1 {
            return 1;
        }
        return 0;
    }
    oc_dok[d] = 2;
    let x = oc_dl + OC_LCAP * d;
    if oc_parse(x, oc_dln[d]) == 0 || oc_p_d != d {
        return 0;
    }
    if oc_p_tag != 0 || dk_check_pub(d, oc_p_c, oc_p_cn) == 0 {
        return 0;
    }
    if oc_p_nk != dk_np {
        return 0;
    }
    let j = 0;
    while j < dk_np fuel DK_MAXD {
        if ep_eq(oc_p_keys + 32 * j, ep_set_key(dk_players, j), 32) == 0 {
            return 0;
        }
        j = j + 1;
    }
    // the summary each player's ack signs
    tr_resume(dk_tr, dk_sum, TR_V0);
    tr_fork(dk_tr, bufaddr(dk_lack), 3, dk_tr);
    tr_commit(dk_tr, x, 32);
    tr_commit(dk_tr, oc_p_c, oc_p_cn);
    tr_summarize(dk_tr, oc_tmp + 32);
    let reveals = 0;
    let q = oc_p_vals;
    j = 0;
    while j < dk_np fuel DK_MAXD {
        if load8(q) == 0 {
            if ed25519_verify_ns(oc_p_keys + 32 * j, oc_tmp, 0, oc_tmp + 32, 32, q + 1) != 0 {
                return 0;
            }
            q = q + 65;
        } else {
            reveals = reveals + 1;
            if reveals > (dk_np - 1) / 3 {
                return 0;
            }
            if ep_cmp(q + 1, dk_r, 32) != 0 {
                return 0;
            }
            let hl = dk_uint(oc_p_c, 0, oc_p_cn);
            if dk_g2_eval(oc_p_c + cw_pos, hl, j + 1, oc_e1) == 0 {
                return 0;
            }
            dk_g2_base(q + 1, oc_e2);
            if ep_eq(oc_e1, oc_e2, 96) == 0 {
                return 0;
            }
            q = q + 33;
        }
        j = j + 1;
    }
    oc_dok[d] = 1;
    return 1;
}

// Required commitments: max(quorum(dealers), quorum of the previous output).
fn oc_required() -> u64 {
    let r = dk_quorum(dk_nd);
    if dk_full == 0 && dk_pt > r {
        r = dk_pt;
    }
    return r;
}

// Compressed G2 at a into slot d (projective); 1 ok.
@slots(fe, d)
fn oc_g2_in(d: u64, a: u64) -> u64 {
    if dk_g2_in(DK_TMP, a) == 0 {
        return 0;
    }
    ct_g2_copy(d, DK_TMP);
    return 1;
}

fn oc_observe(out: u64) -> u64 {
    oc_init();
    oc_nsel = 0;
    if dk_on == 0 || dk_np == 0 {
        return 0;
    }
    let req = oc_required();
    let d = 0;
    while d < dk_nd && oc_nsel < req && oc_nsel < DK_MAXD fuel DK_MAXD {
        if oc_dln[d] != 0 && oc_check(d) == 1 {
            oc_sel[oc_nsel] = d;
            oc_nsel = oc_nsel + 1;
        }
        d = d + 1;
    }
    if oc_nsel < req || oc_nsel == 0 || oc_nsel > TH_MAX {
        return 0;
    }
    let t = dk_q;
    // revealed: players revealed in at least reveal_threshold selected logs
    let mf = (dk_nd - 1) / 3;
    let thr = req - mf;
    let j = 0;
    while j < dk_np fuel DK_MAXD {
        oc_nrev[j] = 0;
        j = j + 1;
    }
    let i = 0;
    while i < oc_nsel fuel DK_MAXD {
        oc_parse(oc_dl + OC_LCAP * oc_sel[i], oc_dln[oc_sel[i]]);
        let q = oc_p_vals;
        j = 0;
        while j < dk_np fuel DK_MAXD {
            if load8(q) == 0 {
                q = q + 65;
            } else {
                oc_nrev[j] = oc_nrev[j] + 1;
                q = q + 33;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    // summary, Sharing (mode, total, polynomial)
    ep_cpy(out, dk_sum, 32);
    let p = 32;
    store8(out + p, 0);
    store8(out + p + 1, (dk_np >> 24) & 255);
    store8(out + p + 2, (dk_np >> 16) & 255);
    store8(out + p + 3, (dk_np >> 8) & 255);
    store8(out + p + 4, dk_np & 255);
    p = cw_put_uint(out, p + 5, t);
    if dk_full == 0 {
        i = 0;
        while i < oc_nsel fuel DK_MAXD {
            th_x[i] = oc_sel[i] + 1;
            i = i + 1;
        }
        if th_lagrange0(oc_nsel) == 0 {
            return 0;
        }
    }
    let k = 0;
    while k < t fuel DK_MAXD {
        ct_g2_set_inf(OC_ACC);
        i = 0;
        while i < oc_nsel fuel DK_MAXD {
            let x = oc_dl + OC_LCAP * oc_sel[i];
            let hl = dk_uint(x, 32, oc_dln[oc_sel[i]]);
            if hl != t {
                return 0;
            }
            if oc_g2_in(OC_P, x + cw_pos + 96 * k) == 0 {
                return 0;
            }
            if dk_full == 0 {
                ct_fr_from_mont(OC_S, TH_LAM + i);
                ct_g2_mul(OC_Q, OC_P, OC_S);
                ct_g2_add(OC_T, OC_ACC, OC_Q);
            } else {
                ct_g2_add(OC_T, OC_ACC, OC_P);
            }
            ct_g2_copy(OC_ACC, OC_T);
            i = i + 1;
        }
        dk_g2_out(OC_ACC, out + p);
        p = p + 96;
        k = k + 1;
    }
    // selected dealers, players, revealed
    p = cw_put_uint(out, p, oc_nsel);
    i = 0;
    while i < oc_nsel fuel DK_MAXD {
        ep_cpy(out + p, ep_set_key(dk_dealers, oc_sel[i]), 32);
        p = p + 32;
        i = i + 1;
    }
    p = cw_put_uint(out, p, dk_np);
    ep_cpy(out + p, dk_players + 1, 32 * dk_np);
    p = p + 32 * dk_np;
    let nr = 0;
    j = 0;
    while j < dk_np fuel DK_MAXD {
        if oc_nrev[j] >= thr {
            nr = nr + 1;
        }
        j = j + 1;
    }
    p = cw_put_uint(out, p, nr);
    j = 0;
    while j < dk_np fuel DK_MAXD {
        if oc_nrev[j] >= thr {
            ep_cpy(out + p, ep_set_key(dk_players, j), 32);
            p = p + 32;
        }
        j = j + 1;
    }
    return p;
}

fn oc_outcome(out: u64, cur: u64, curn: u64, next: u64, nn: u64, full: u64) -> u64 {
    if ep_outcome(cur, curn) != 1 || nn == 0 || nn >= 128 {
        return 0;
    }
    let co = ep_o_out;
    let con = ep_o_outn;
    let p = cw_put_uint(out, 0, dk_epoch + 1);
    let n = oc_observe(out + p);
    if n == 0 {
        ep_cpy(out + p, co, con);
        n = con;
    }
    p = p + n;
    ep_cpy(out + p, next, 1 + 32 * nn);
    p = p + 1 + 32 * nn;
    store8(out + p, full);
    return p + 1;
}
@legacy;
