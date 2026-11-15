// Recomputes the DKG outcomes of live Tempo boundary blocks byte for byte
// (consensus/outcome.tl, consensus/vcfg.tl; fixture on stdin, e.g.
// src-tl/consensus/fixtures/dkg_outcome.txt). Lines:
//   L <epoch length>
//   G <hex>            genesis extra data (epoch 0's outcome)
//   V <slot> <value>   validator config V2 storage (the genesis alloc;
//                      the set never changed on the devnet)
//   X <height> <hex>   a finalized block's extra data (a dealer log)
//   O <height> <hex>   a boundary block's extra data (the next outcome)
//   C <height> <hex>   the same, only as the next epoch's input (its own
//                      epoch's logs were not captured)
//   S <hex>            a dealer's ed25519 secret (devnet key), for the
//                      parse-back of a log the tl dealer signs
// For each O whose epoch's outcome is known (G or the previous O): the
// round of that epoch (dk_round), its logs in height order (first per
// dealer wins), observe, the next players and the full-DKG flag from the
// V2 storage, and the outcome compared with the block's bytes. Then, in
// the last matched epoch: our outcome parsed back by consensus/epoch.tl
// (the codec the tl validator reads Tempo's with), a log dealt and signed
// by the tl dealer (dk_deal_log, key S) read back as a log of the round
// (the codec Tempo's logs are read with); canaries: without one selected
// dealer's log the round fails and the epoch's Output carries forward
// (Tempo's rule), a log with a broken signature is refused, a log of the
// previous round is refused, a dealer's second log is ignored. Exits 0
// when all hold.

var od_in: u64;
var od_inn: u64;
var od_g: u64;
var od_gn: u64;
var od_buf: u64;
var od_out: u64;
var od_next: u64;
var od_tmp: u64;
var od_fail: u64;
var od_lines: u64;     // line starts
var od_nl: u64;
var od_vs: u64;        // V2 storage: slot, value
var od_nv: u64;
var od_cur: u64;
var od_curn: u64;
var od_have: u64;      // od_cur is the outcome of epoch od_cure
var od_cure: u64;
var od_ok: u64;
var od_bad: u64;
var od_skip: u64;
var od_sk: u64;
var od_le: u64;        // the last matched epoch: its outcome, boundary, height
var od_lcur: u64;
var od_lcurn: u64;
var od_lb: u64;
var od_lbn: u64;
var od_lh: u64;
var od_failed: u64;
var od_se: u64;        // a matched epoch with more usable logs than required
var od_scur: u64;
var od_scurn: u64;
var od_sb: u64;
var od_sbn: u64;
var od_sh: u64;

var od_m_ok: [u8; 8] = "ok   ";
var od_m_fail: [u8; 8] = "FAIL ";
var od_m_ep: [u8; 8] = "epoch ";
var od_m_logs: [u8; 8] = " logs ";
var od_m_sel: [u8; 16] = " selected ";
var od_m_rev: [u8; 16] = " revealed ";
var od_m_by: [u8; 16] = " bytes ";
var od_m_eq: [u8; 8] = " =";
var od_m_ne: [u8; 16] = " MISMATCH";
var od_m_fl: [u8; 16] = " failed round";
var od_m_sum: [u8; 32] = "outcomes matched ";
var od_m_of: [u8; 8] = " of ";
var od_m_vc: [u8; 96] = "validator config: next players are the outcomes' next players";
var od_m_pb: [u8; 96] = "outcome parses back (epoch, players, polynomial, next players)";
var od_m_dl: [u8; 96] = "tl dealer's signed log reads back as a log of the round";
var od_m_c1: [u8; 96] = "canary: a log of the previous round is refused";
var od_m_c2: [u8; 96] = "canary: with fewer logs than required the round fails, the Output carries forward";
var od_m_c5: [u8; 96] = "canary: without the first selected log the next dealer is selected";
var od_m_c5n: [u8; 96] = "canary: (no epoch with a spare log)";
var od_m_c3: [u8; 96] = "canary: a log with a broken signature is refused";
var od_m_c4: [u8; 96] = "canary: a dealer's second log is ignored";

fn od_nib(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 16;
}

fn od_hex(p: u64, dst: u64) -> u64 {
    let n = 0;
    while p + 2 * n + 1 < od_in + od_inn && od_nib(load8(p + 2 * n)) < 16 fuel 1048576 {
        store8(dst + n, od_nib(load8(p + 2 * n)) * 16 + od_nib(load8(p + 2 * n + 1)));
        n = n + 1;
    }
    return n;
}

fn od_word(p: u64) -> u64 {
    let q = p;
    while q < od_in + od_inn && load8(q) != 32 && load8(q) != 10 fuel 1048576 {
        q = q + 1;
    }
    while q < od_in + od_inn && load8(q) == 32 fuel 16 {
        q = q + 1;
    }
    return q;
}

fn od_num(p: u64) -> u64 {
    let v = 0;
    let q = p;
    while load8(q) >= 48 && load8(q) <= 57 fuel 20 {
        v = v * 10 + load8(q) - 48;
        q = q + 1;
    }
    return v;
}

fn od_s(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 256 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn od_expect(ok: u64, what: u64) -> u64 {
    if ok == 1 {
        od_s(bufaddr(od_m_ok));
    } else {
        od_s(bufaddr(od_m_fail));
        od_fail = od_fail + 1;
    }
    od_s(what);
    put(10);
    return 0;
}

fn od_line(i: u64) -> u64 {
    return load64(od_lines + 8 * i);
}

fn vc_sload(slot32: u64, out32: u64) -> u64 {
    let i = 0;
    while i < od_nv fuel 4096 {
        if ep_eq(od_vs + 64 * i, slot32, 32) == 1 {
            ep_cpy(out32, od_vs + 64 * i + 32, 32);
            return 0;
        }
        i = i + 1;
    }
    let k = 0;
    while k < 32 fuel 32 {
        store8(out32 + k, 0);
        k = k + 1;
    }
    return 0;
}

// The round of epoch e from the outcome at od_cur, with the X lines of
// epoch e below height last added in order, skipping dealer index
// skip_d's logs (U64_ALL: none) and keeping at most maxlogs logs.
fn od_round(e: u64, last: u64, skip_d: u64, maxlogs: u64) -> u64 {
    ep_outcome(od_cur, od_curn);
    let ocn = ep_o_cn;
    let opn172 = ep_o_playersn;
    let onn172 = ep_o_nextn;
    dk_round(e, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn172), opn172, ep_o_nplayers, ep_onextw(onn172), onn172, ep_o_nnext, 1);
    oc_begin();
    let i = 0;
    while i < od_nl fuel 65536 {
        let p = od_line(i);
        if load8(p) == 88 {
            let a = od_word(p);
            let h = od_num(a);
            if h >= ep_first(e) && h < last && oc_n_logs < maxlogs {
                let n = od_hex(od_word(a), od_tmp);
                if n > 32 && dk_dfind(od_tmp) != skip_d {
                    oc_add(od_tmp, n);
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

fn od_outcome(e: u64) -> u64 {
    let nn = vc_players(od_next);
    let full = 0;
    if vc_rotation() == e + 1 {
        full = 1;
    }
    let n = oc_outcome(od_out, od_cur, od_curn, od_next, nn, full);
    od_failed = 0;
    if oc_nsel < oc_required() {
        od_failed = 1;
    }
    return n;
}

// The X line of epoch e with the lowest height (its extra data in od_tmp);
// its length, 0 when none.
fn od_first_log(e: u64) -> u64 {
    let i = 0;
    while i < od_nl fuel 65536 {
        let p = od_line(i);
        if load8(p) == 88 {
            let a = od_word(p);
            let h = od_num(a);
            if h >= ep_first(e) && h < ep_last(e) {
                return od_hex(od_word(a), od_tmp);
            }
        }
        i = i + 1;
    }
    return 0;
}

// Parse-back and canaries in the last matched epoch od_le.
fn od_checks() -> u64 {
    let e = od_le;
    let h = od_lh;
    ep_cpy(od_cur, od_lcur, od_lcurn);
    od_curn = od_lcurn;
    // our outcome read back by epoch.tl: the fields the validator uses
    od_round(e, h, U64_ALL, 1000);
    let n = od_outcome(e);
    let ok = 0;
    if ep_outcome(od_out, n) == 1 && ep_o_epoch == e + 1 {
        let pt = ep_o_t;
        let pc = ep_o_coef;
        let pn = ep_o_nnext;
        let pp = ep_o_nplayers;
        if ep_outcome(od_lb, od_lbn) == 1 && pt == ep_o_t && pn == ep_o_nnext && pp == ep_o_nplayers && ep_eq(pc, ep_o_coef, 96 * pt) == 1 {
            ok = 1;
        }
    }
    od_expect(ok, bufaddr(od_m_pb));
    // a log the tl dealer signs, read back as a log of the round
    ok = 0;
    fr_from_u64(DK_A, 7);
    ct_fr_from_mont(DK_A, DK_A);
    cws_raw_bytes(DK_A, od_tmp + 60000, 32);
    if dk_deal_start(1, od_tmp + 60000) == 1 {
        let ln = dk_deal_log(od_tmp + 32768);
        if oc_parse(od_tmp + 32768, ln) == 1 && oc_p_d == dk_d_me && dk_on_log(od_tmp + 32768, ln) == 1 {
            ok = 1;
        }
    }
    od_expect(ok, bufaddr(od_m_dl));
    // a log of the previous round
    od_round(e, h, U64_ALL, 1000);
    let pn = od_first_log(e - 1);
    od_expect(pn > 0 && oc_add(od_tmp, pn) == 0, bufaddr(od_m_c1));
    // fewer logs than required: the round fails, the Output carries
    od_round(e, h, U64_ALL, 1000);
    let req = oc_required();
    od_round(e, h, U64_ALL, req - 1);
    n = od_outcome(e);
    ok = 0;
    if od_failed == 1 && ep_outcome(od_out, n) == 1 {
        let o1 = ep_o_out;
        let o1n = ep_o_outn;
        if ep_outcome(od_cur, od_curn) == 1 && o1n == ep_o_outn && ep_eq(o1, ep_o_out, o1n) == 1 {
            if n != od_lbn || ep_eq(od_out, od_lb, n) == 0 {
                ok = 1;
            }
        }
    }
    od_expect(ok, bufaddr(od_m_c2));
    // a broken signature; a dealer's second log
    od_round(e, h, U64_ALL, 0);
    let ln = od_first_log(e);
    store8(od_tmp + ln - 1, load8(od_tmp + ln - 1) ^ 1);
    let r1 = oc_add(od_tmp, ln);
    store8(od_tmp + ln - 1, load8(od_tmp + ln - 1) ^ 1);
    od_expect(ln > 0 && r1 == 0, bufaddr(od_m_c3));
    let r2 = oc_add(od_tmp, ln);
    let r3 = oc_add(od_tmp, ln);
    od_expect(r2 == 1 && r3 == 0 && oc_n_dup == 1, bufaddr(od_m_c4));
    // a spare log: without the first selected one the next dealer is
    // selected, and the outcome differs from the block's
    if od_sbn == 0 {
        od_s(bufaddr(od_m_c5n));
        put(10);
        return 0;
    }
    ep_cpy(od_cur, od_scur, od_scurn);
    od_curn = od_scurn;
    od_round(od_se, od_sh, U64_ALL, 1000);
    od_outcome(od_se);
    let s0 = oc_sel[0];
    let last = oc_sel[oc_nsel - 1];
    od_round(od_se, od_sh, s0, 1000);
    n = od_outcome(od_se);
    ok = 0;
    if od_failed == 0 && oc_sel[oc_nsel - 1] > last && (n != od_sbn || ep_eq(od_out, od_sb, n) == 0) {
        ok = 1;
    }
    od_expect(ok, bufaddr(od_m_c5));
    return 0;
}

fn main() -> u64 {
    od_in = arena_alloc(4194304);
    while od_inn < 4194304 fuel 1048576 {
        let r = syscall6(SYS_READ, 0, od_in + od_inn, 4194304 - od_inn, 0, 0, 0);
        if slt(r, 0) == 1 || r == 0 {
            break;
        }
        od_inn = od_inn + r;
    }
    od_lines = arena_alloc(8 * 65536);
    od_vs = arena_alloc(64 * 4096);
    od_cur = arena_alloc(EP_SCAP);
    od_buf = arena_alloc(EP_SCAP);
    od_out = arena_alloc(EP_SCAP);
    od_next = arena_alloc(4096);
    od_tmp = arena_alloc(65536);
    let nsb = arena_alloc(8);
    store8(nsb, 84);
    store8(nsb + 1, 69);
    store8(nsb + 2, 77);
    store8(nsb + 3, 80);
    store8(nsb + 4, 79);
    cwv_init(nsb, 5);
    fr_init();
    keccak_init();
    od_sk = arena_alloc(32);
    od_lcur = arena_alloc(EP_SCAP);
    od_lb = arena_alloc(EP_SCAP);
    od_scur = arena_alloc(EP_SCAP);
    od_sb = arena_alloc(EP_SCAP);
    store8(od_sk, 1);
    let p = od_in;
    while p < od_in + od_inn fuel 65536 {
        store64(od_lines + 8 * od_nl, p);
        od_nl = od_nl + 1;
        let c = load8(p);
        let a = od_word(p);
        if c == 76 {
            ep_len = od_num(a);
        } else if c == 71 {
            od_curn = od_hex(a, od_cur);
            od_have = 1;
            od_cure = 0;
        } else if c == 83 {
            od_hex(a, od_sk);
        } else if c == 86 && od_nv < 4096 {
            od_hex(a, od_vs + 64 * od_nv);
            od_hex(od_word(a), od_vs + 64 * od_nv + 32);
            od_nv = od_nv + 1;
        }
        while p < od_in + od_inn && load8(p) != 10 fuel 1048576 {
            p = p + 1;
        }
        p = p + 1;
    }
    let pk = arena_alloc(32);
    ed25519_pubkey(od_sk, pk);
    dk_init(od_sk, pk);
    // every boundary in height order
    let vcok = 1;
    let i = 0;
    while i < od_nl fuel 65536 {
        let q = od_line(i);
        if load8(q) == 79 || load8(q) == 67 {
            let a = od_word(q);
            let h = od_num(a);
            let bn = od_hex(od_word(a), od_buf);
            let e = ep_of(h);
            if load8(q) == 79 && od_have == 1 && od_cure == e && h == ep_last(e) {
                od_round(e, h, U64_ALL, 1000);
                let n = od_outcome(e);
                od_s(bufaddr(od_m_ep));
                put_num(e + 1);
                od_s(bufaddr(od_m_logs));
                put_num(oc_n_logs);
                if od_failed == 1 {
                    od_s(bufaddr(od_m_fl));
                } else {
                    od_s(bufaddr(od_m_sel));
                    let k = 0;
                    while k < oc_nsel fuel 64 {
                        if k > 0 {
                            put(',');
                        }
                        put_num(oc_sel[k]);
                        k = k + 1;
                    }
                }
                od_s(bufaddr(od_m_by));
                put_num(n);
                if n == bn && ep_eq(od_out, od_buf, n) == 1 {
                    od_s(bufaddr(od_m_eq));
                    od_ok = od_ok + 1;
                    if od_failed == 0 {
                        od_le = e;
                        od_lh = h;
                        ep_cpy(od_lcur, od_cur, od_curn);
                        od_lcurn = od_curn;
                        ep_cpy(od_lb, od_buf, bn);
                        od_lbn = bn;
                        if oc_n_logs > oc_required() && od_sbn == 0 {
                            od_se = e;
                            od_sh = h;
                            ep_cpy(od_scur, od_cur, od_curn);
                            od_scurn = od_curn;
                            ep_cpy(od_sb, od_buf, bn);
                            od_sbn = bn;
                        }
                    }
                } else {
                    od_s(bufaddr(od_m_ne));
                    od_bad = od_bad + 1;
                }
                put(10);
                if ep_outcome(od_buf, bn) == 1 {
                    let nn = vc_players(od_tmp);
                    if nn != ep_o_nnext || ep_eq(od_tmp, ep_o_next, 1 + 32 * nn) == 0 {
                        vcok = 0;
                    }
                }
            } else {
                od_skip = od_skip + 1;
            }
            if ep_outcome(od_buf, bn) == 1 && ep_o_epoch == e + 1 {
                ep_cpy(od_cur, od_buf, bn);
                od_curn = bn;
                od_have = 1;
                od_cure = e + 1;
            }
        }
        i = i + 1;
    }
    od_s(bufaddr(od_m_sum));
    put_num(od_ok);
    od_s(bufaddr(od_m_of));
    put_num(od_ok + od_bad);
    put(10);
    if od_bad != 0 || od_ok == 0 {
        od_fail = od_fail + 1;
    }
    od_expect(vcok, bufaddr(od_m_vc));
    if od_lbn > 0 {
        od_checks();
    }
    flush();
    if od_fail == 0 {
        return 0;
    }
    return 1;
}
@legacy;
