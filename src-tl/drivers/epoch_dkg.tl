// Replays one DKG round the tl validator took part in on a live Tempo
// devnet (src-tl/consensus/fixtures/epoch_dkg.txt on stdin: our ed25519
// secret, the epoch's outcome, the dealings dealers sent us on channel 5,
// their signed logs from block extra data and the boundary's outcome)
// through consensus/epoch.tl and consensus/dkg.tl: every dealing verifies
// and is acknowledged, each dealer log's signature verifies against our
// round summary and carries our ack byte for byte (Tempo's dealers checked
// those acks before logging them), and the selected dealers' dealings
// combine into a share that matches the next epoch's polynomial at our
// index. Canaries: a tampered scalar, a tampered commitment, a tampered log
// signature, a log of another round, a missing dealing and a wrong dealing
// must each be refused. Exits 0 when all hold.

var xd_in: u64;
var xd_inn: u64;
var xd_sk: u64;
var xd_pk: u64;
var xd_o: u64;
var xd_on: u64;
var xd_fail: u64;
var xd_kd: u64;      // dealings: dealer key, message, length (kept for the canaries)
var xd_km: u64;
var xd_kn: [u64; 16];
var xd_kc: u64;
var xd_xb: u64;      // logs
var xd_xn: [u64; 16];
var xd_xh: [u64; 16];
var xd_xc: u64;
var xd_nb: u64;
var xd_nbn: u64;
var xd_tmp: u64;

fn xd_nib(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 16;
}

// Hex at p (up to a space or newline) into dst; its byte count.
fn xd_hex(p: u64, dst: u64) -> u64 {
    let n = 0;
    while p + 2 * n + 1 < xd_in + xd_inn && xd_nib(load8(p + 2 * n)) < 16 fuel 1048576 {
        store8(dst + n, xd_nib(load8(p + 2 * n)) * 16 + xd_nib(load8(p + 2 * n + 1)));
        n = n + 1;
    }
    return n;
}

fn xd_skip(p: u64) -> u64 {
    let q = p;
    while q < xd_in + xd_inn && load8(q) != 32 && load8(q) != 10 fuel 1048576 {
        q = q + 1;
    }
    while q < xd_in + xd_inn && load8(q) == 32 fuel 16 {
        q = q + 1;
    }
    return q;
}

fn xd_num(p: u64) -> u64 {
    let v = 0;
    let q = p;
    while load8(q) >= 48 && load8(q) <= 57 fuel 20 {
        v = v * 10 + load8(q) - 48;
        q = q + 1;
    }
    return v;
}

fn xd_s(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 256 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn xd_expect(ok: u64, what: u64) -> u64 {
    if ok == 1 {
        xd_s(bufaddr(xd_m_ok));
    } else {
        xd_s(bufaddr(xd_m_fail));
        xd_fail = xd_fail + 1;
    }
    xd_s(what);
    put(10);
    return 0;
}

var xd_m_ok: [u8; 8] = "ok   ";
var xd_m_fail: [u8; 8] = "FAIL ";
var xd_m_c1: [u8; 64] = "canary: dealing with a tampered scalar refused";
var xd_m_c2: [u8; 64] = "canary: dealing with a tampered commitment refused";
var xd_m_c3: [u8; 64] = "canary: log with a tampered signature refused";
var xd_m_c4: [u8; 64] = "canary: log checked against another round refused";
var xd_m_c5: [u8; 64] = "canary: finish without one selected dealing fails (missing)";
var xd_m_c6: [u8; 64] = "canary: finish with a wrong dealing fails the share check";
var xd_m_sh: [u8; 64] = "share for the next epoch matches its polynomial";
var xd_m_id: [u8; 64] = "reshare keeps the identity";
var xd_m_acks: [u8; 64] = "every log carries our ack byte for byte";

// Run the round: dk_round from the outcome, the dealings, the logs, then
// finish with the boundary's outcome; 1 when the share checks.
fn xd_round(e: u64, quiet: u64) -> u64 {
    ep_outcome(xd_o, xd_on);
    let ocn = ep_o_cn;
    let opn112 = ep_o_playersn;
    let onn112 = ep_o_nextn;
    dk_round(e, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn112), opn112, ep_o_nplayers, ep_onextw(onn112), onn112, ep_o_nnext, 1);
    if quiet == 0 {
        xd_s(bufaddr(xd_l_round));
        put_num(dk_epoch);
        xd_s(bufaddr(xd_l_d));
        put_num(dk_nd);
        xd_s(bufaddr(xd_l_p));
        put_num(dk_np);
        xd_s(bufaddr(xd_l_me));
        put_num(dk_me);
        xd_s(bufaddr(xd_l_q));
        put_num(dk_q);
        put(10);
    }
    let k = 0;
    while k < xd_kc fuel 16 {
        let r = dk_on_msg(xd_kd + 32 * k, xd_km + 1024 * k, xd_kn[k]);
        if quiet == 0 {
            xd_s(bufaddr(xd_l_k));
            put_num(dk_dfind(xd_kd + 32 * k));
            put(' ');
            if r == 0 {
                put('b');
                put('a');
                put('d');
            } else if dk_new == 1 {
                put('n');
                put('e');
                put('w');
                put(',');
                put(' ');
                put('a');
                put('c');
                put('k');
                put(' ');
                vd8(dk_reply + 1);
            } else {
                put('r');
                put('e');
                put('s');
                put('e');
                put('n');
                put('t');
                put(',');
                put(' ');
                put('s');
                put('a');
                put('m');
                put('e');
                put(' ');
                put('a');
                put('c');
                put('k');
            }
            put(10);
        }
        k = k + 1;
    }
    k = 0;
    while k < xd_xc fuel 16 {
        let r = dk_on_log(xd_xb + 4096 * k, xd_xn[k]);
        if quiet == 0 {
            let d = dk_dfind(xd_xb + 4096 * k);
            xd_s(bufaddr(xd_l_x));
            put_num(xd_xh[k]);
            xd_s(bufaddr(xd_l_xd));
            put_num(d);
            put(' ');
            if r == 1 {
                put('o');
                put('k');
                put(',');
                put(' ');
                put('o');
                put('u');
                put('r');
                put(' ');
                put('a');
                put('c');
                put('k');
                put(' ');
                if d != U64_ALL && dk_logack[d] == 2 {
                    put('=');
                } else if d != U64_ALL && dk_logack[d] == 1 {
                    put('!');
                } else {
                    put('-');
                }
            } else {
                put('b');
                put('a');
                put('d');
            }
            put(10);
        }
        k = k + 1;
    }
    ep_outcome(xd_nb, xd_nbn);
    let ocn = ep_o_cn;
    let opn211 = ep_o_playersn;
    return dk_finish(ep_coef(ocn), ocn, ep_o_t, ep_odealersw(ep_o_dealersn), ep_o_dealersn, ep_o_ndealers, ep_oplayersw(opn211), opn211, ep_o_nplayers);
}

var xd_l_round: [u8; 8] = "round ";
var xd_l_d: [u8; 16] = " dealers ";
var xd_l_p: [u8; 16] = " players ";
var xd_l_me: [u8; 8] = " me ";
var xd_l_q: [u8; 16] = " quorum ";
var xd_l_k: [u8; 16] = "dealing dealer ";
var xd_l_x: [u8; 16] = "log block ";
var xd_l_xd: [u8; 16] = " dealer ";
var xd_hexd: [u8; 16] = "0123456789abcdef";

// The first 8 bytes at a in hex.
fn vd8(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        put(xd_hexd[load8(a + i) >> 4]);
        put(xd_hexd[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    xd_in = arena_alloc(1048576);
    while xd_inn < 1048576 fuel 1048576 {
        let r = syscall6(SYS_READ, 0, xd_in + xd_inn, 1048576 - xd_inn, 0, 0, 0);
        if slt(r, 0) == 1 || r == 0 {
            break;
        }
        xd_inn = xd_inn + r;
    }
    xd_sk = arena_alloc(32);
    xd_pk = arena_alloc(32);
    xd_o = arena_alloc(32768);
    xd_nb = arena_alloc(32768);
    xd_kd = arena_alloc(32 * 16);
    xd_km = arena_alloc(1024 * 16);
    xd_xb = arena_alloc(4096 * 16);
    xd_tmp = arena_alloc(4096);
    let nsb = arena_alloc(8);
    store8(nsb, 84);
    store8(nsb + 1, 69);
    store8(nsb + 2, 77);
    store8(nsb + 3, 80);
    store8(nsb + 4, 79);
    cwv_init(nsb, 5);
    fr_init();
    // lines
    let p = xd_in;
    let e0 = 0;
    while p < xd_in + xd_inn fuel 4096 {
        let c = load8(p);
        let a = xd_skip(p);
        if c == 83 {
            xd_hex(a, xd_sk);
        } else if c == 79 {
            xd_on = xd_hex(a, xd_o);
        } else if c == 75 && xd_kc < 16 {
            xd_hex(a, xd_kd + 32 * xd_kc);
            xd_kn[xd_kc] = xd_hex(xd_skip(a), xd_km + 1024 * xd_kc);
            xd_kc = xd_kc + 1;
        } else if c == 88 {
            let h = xd_num(a);
            let b = xd_skip(a);
            let n = xd_hex(b, xd_tmp);
            if ep_outcome(xd_tmp, n) == 1 {
                ep_cpy(xd_nb, xd_tmp, n);
                xd_nbn = n;
            } else if xd_xc < 16 {
                ep_cpy(xd_xb + 4096 * xd_xc, xd_tmp, n);
                xd_xn[xd_xc] = n;
                xd_xh[xd_xc] = h;
                xd_xc = xd_xc + 1;
            }
        }
        while p < xd_in + xd_inn && load8(p) != 10 fuel 1048576 {
            p = p + 1;
        }
        p = p + 1;
    }
    ed25519_pubkey(xd_sk, xd_pk);
    dk_init(xd_sk, xd_pk);
    if ep_outcome(xd_o, xd_on) != 1 || xd_nbn == 0 {
        xd_s(bufaddr(xd_m_fail));
        put(10);
        flush();
        return 1;
    }
    e0 = ep_o_epoch;
    let id0 = arena_alloc(96);
    ep_cpy(id0, ep_o_coef, 96);
    // the round as it happened
    let ok = xd_round(e0, 0);
    let opn306 = ep_o_playersn;
    let me = ep_set_find(ep_oplayersw(opn306), opn306, ep_o_nplayers, xd_pk);
    xd_expect(ok, bufaddr(xd_m_sh));
    xd_expect(ep_eq(ep_o_coef, id0, 96), bufaddr(xd_m_id));
    let all = 1;
    let d = 0;
    while d < dk_nd fuel 64 {
        if dk_logseen[d] == 1 && dk_logack[d] != 2 {
            all = 0;
        }
        d = d + 1;
    }
    if dk_n_logs == 0 {
        all = 0;
    }
    xd_expect(all, bufaddr(xd_m_acks));
    xd_s(bufaddr(xd_l_me));
    put_num(me);
    put(' ');
    // the share's public key (not the share)
    dk_g2_base(dk_share, xd_tmp);
    vd8(xd_tmp);
    put(10);
    let sh8 = arena_alloc(32);
    ep_cpy(sh8, dk_share, 32);
    // dealing in the next round with that share
    xd_dealer(e0 + 1, sh8);
    // canaries
    xd_round(e0, 1);
    let m0 = xd_km;
    let d0 = dk_dfind(xd_kd);
    dk_got[d0] = 0;
    let lb = load8(m0 + xd_kn[0] - 1);
    store8(m0 + xd_kn[0] - 1, lb ^ 1);
    xd_expect(1 - min1(dk_on_msg(xd_kd, m0, xd_kn[0])), bufaddr(xd_m_c1));
    store8(m0 + xd_kn[0] - 1, lb);
    dk_got[d0] = 0;
    let cb = load8(m0 + 100);
    store8(m0 + 100, cb ^ 4);
    xd_expect(1 - min1(dk_on_msg(xd_kd, m0, xd_kn[0])), bufaddr(xd_m_c2));
    store8(m0 + 100, cb);
    let x0 = xd_xb;
    let sb = load8(x0 + xd_xn[0] - 1);
    store8(x0 + xd_xn[0] - 1, sb ^ 1);
    xd_expect(1 - dk_on_log(x0, xd_xn[0]), bufaddr(xd_m_c3));
    store8(x0 + xd_xn[0] - 1, sb);
    // another round: the same logs under epoch e0 + 1's summary
    ep_outcome(xd_o, xd_on);
    let ocn = ep_o_cn;
    let opn354 = ep_o_playersn;
    let onn354 = ep_o_nextn;
    dk_round(e0 + 1, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn354), opn354, ep_o_nplayers, ep_onextw(onn354), onn354, ep_o_nnext, 1);
    xd_expect(1 - dk_on_log(x0, xd_xn[0]), bufaddr(xd_m_c4));
    // a selected dealer's dealing missing (no reveal for us in its log)
    xd_round(e0, 1);
    ep_outcome(xd_nb, xd_nbn);
    let s0 = dk_dfind(ep_set_key(ep_odealersw(ep_o_dealersn), ep_o_dealersn, 0));
    dk_got[s0] = 0;
    let ocn = ep_o_cn;
    let opn362 = ep_o_playersn;
    xd_expect(1 - dk_finish(ep_coef(ocn), ocn, ep_o_t, ep_odealersw(ep_o_dealersn), ep_o_dealersn, ep_o_ndealers, ep_oplayersw(opn362), opn362, ep_o_nplayers), bufaddr(xd_m_c5));
    let why5 = dk_why;
    // a wrong scalar kept for it (as if storage were corrupted)
    dk_got[s0] = 1;
    let pb = load8(dk_priv + 32 * s0 + 31);
    store8(dk_priv + 32 * s0 + 31, pb ^ 1);
    dk_logseen[s0] = 0;
    let ocn = ep_o_cn;
    let opn370 = ep_o_playersn;
    xd_expect(1 - dk_finish(ep_coef(ocn), ocn, ep_o_t, ep_odealersw(ep_o_dealersn), ep_o_dealersn, ep_o_ndealers, ep_oplayersw(opn370), opn370, ep_o_nplayers), bufaddr(xd_m_c6));
    put_num(why5);
    put(' ');
    put_num(dk_why);
    put(10);
    flush();
    if xd_fail != 0 {
        return 1;
    }
    return 0;
}

var xd_m_d1: [u8; 64] = "dealer: our dealing passes our player's checks";
var xd_m_d2: [u8; 64] = "dealer: every player's evaluation matches the commitment";
var xd_m_d3: [u8; 64] = "dealer: our signed log verifies as a dealer log";
var xd_m_d4: [u8; 64] = "dealer: a forged ack is refused";
var xd_m_d5: [u8; 64] = "dealer: the same polynomial after a restart";

// The round of epoch e (previous = the boundary's outcome) dealt by us.
fn xd_dealer(e: u64, share: u64) -> u64 {
    ep_outcome(xd_nb, xd_nbn);
    let ocn = ep_o_cn;
    let opn392 = ep_o_playersn;
    let onn392 = ep_o_nextn;
    dk_round(e, ep_o_full, ep_o_out, ep_o_outn, ep_coef(ocn), ocn, ep_o_t, ep_oplayersw(opn392), opn392, ep_o_nplayers, ep_onextw(onn392), onn392, ep_o_nnext, 1);
    let ok = dk_deal_start(1, share);
    let d = dk_d_me;
    let c1 = 0;
    if ok == 1 && dk_got[d] == 1 {
        c1 = 1;
    }
    xd_expect(c1, bufaddr(xd_m_d1));
    let all = ok;
    let j = 0;
    while j < dk_np fuel 64 {
        let n = dk_deal_msg(j);
        if n == 0 || dk_g2_eval(dk_dmsg + 2, 96 * dk_q, dk_q, j + 1, xd_tmp) == 0 {
            all = 0;
        } else {
            dk_g2_base(dk_dmsg + 1 + dk_dcomn, xd_tmp + 96);
            if ep_eq(xd_tmp, xd_tmp + 96, 96) == 0 {
                all = 0;
            }
        }
        j = j + 1;
    }
    xd_expect(all, bufaddr(xd_m_d2));
    let lg = arena_alloc(8192);
    let ln = dk_deal_log(lg);
    xd_expect(dk_on_log(lg, ln), bufaddr(xd_m_d3));
    // an ack from player 0 signed over the wrong summary
    let fk = arena_alloc(80);
    store8(fk, 1);
    ep_cpy(fk + 1, dk_ack + 64 * d, 64);
    let p0 = dk_pkey(0);
    xd_expect(1 - dk_on_ack(p0, fk, 65), bufaddr(xd_m_d4));
    let c0 = arena_alloc(96);
    ep_cpy(c0, dk_dcom + 1 + 96 * (dk_q - 1), 96);
    dk_deal_start(1, share);
    xd_expect(ep_eq(c0, dk_dcom + 1 + 96 * (dk_q - 1), 96), bufaddr(xd_m_d5));
    put('d');
    put(' ');
    put_num(d);
    put(' ');
    vd8(dk_dcom + 1 + 96 * (dk_q - 1));
    put(' ');
    put_num(ln);
    put(10);
    return 0;
}

fn min1(v: u64) -> u64 {
    if v > 0 {
        return 1;
    }
    return 0;
}
@legacy;
