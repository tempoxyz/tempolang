// net/stream.tl checks (run from the repository root, no arguments):
//  A. the SAKE / CUPS key schedule steps against the transcript fixtures
//     (tests/crypto/transcript/fixed.txt, '# SAKE V* dialer then CUPS V*':
//     the Syn and SynAck summaries, both confirmations and both cipher keys);
//  B. golden handshakes and records from commonware-stream 2026.10.0 itself
//     (tests/net/stream_vectors.txt, printed by net-shim vectors): the tl
//     dialer and the tl listener each reproduce their side's bytes exactly
//     and accept the other side's, for SAKE V0/V1 x CUPS V0/V1; every record
//     seals byte for byte and opens on the other side;
//  C. tl dialer against tl listener for all 16 version pairs (mismatched
//     SAKE fails the Syn signature, mismatched CUPS fails the first record)
//     and the rejections: timestamps outside the window, a forged SynAck
//     signature, a wrong confirmation, a low-order ephemeral key, tampered,
//     replayed and truncated records, malformed frames.

var tn_f1: [u8; 64] = "tests/crypto/transcript/fixed.txt";
var tn_f2: [u8; 64] = "tests/net/stream_vectors.txt";
var tn_lab: [u8; 16] = "net_stream";

var tn_buf: u64;
var tn_n: u64;
var tn_p: u64;
var tn_e: u64;
var tn_ts: u64;
var tn_tl: u64;
var tn_pass: u64;
var tn_fail: u64;

fn tn_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 4096 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn tn_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tn_pass = tn_pass + 1;
        return 0;
    }
    tn_fail = tn_fail + 1;
    tn_puts(bufaddr(tn_lab));
    put(' ');
    put('F');
    put('A');
    put('I');
    put('L');
    put(' ');
    put_num(id);
    put('\n');
    flush();
    return 0;
}

fn tn_load(path: u64) -> u64 {
    tn_buf = arena_alloc(4194304);
    tn_n = sys_read_file(path, tn_buf, 4194304);
    if tn_n == U64_ALL {
        tn_puts(path);
        put(' ');
        put('?');
        put('\n');
        flush();
        exit(1);
    }
    tn_p = 0;
    tn_e = 0;
    return 0;
}

// Next line: tn_p..tn_e (no newline); 0 at the end.
fn tn_line() -> u64 {
    if tn_e >= tn_n {
        return 0;
    }
    if tn_e > 0 || tn_p > 0 {
        tn_p = tn_e + 1;
    }
    if tn_p >= tn_n {
        tn_e = tn_n;
        return 0;
    }
    tn_e = tn_p;
    while tn_e < tn_n && load8(tn_buf + tn_e) != 10 fuel 4194304 {
        tn_e = tn_e + 1;
    }
    return 1;
}

fn tn_c0() -> u64 {
    if tn_p < tn_e {
        return load8(tn_buf + tn_p);
    }
    return 0;
}

// Token i of the line: tn_ts (address), tn_tl.
fn tn_tok(i: u64) -> u64 {
    let q = tn_p;
    let k = 0;
    while q < tn_e fuel 4194304 {
        while q < tn_e && load8(tn_buf + q) == 32 fuel 4194304 {
            q = q + 1;
        }
        let s = q;
        while q < tn_e && load8(tn_buf + q) != 32 fuel 4194304 {
            q = q + 1;
        }
        if k == i {
            tn_ts = tn_buf + s;
            tn_tl = q - s;
            return 1;
        }
        k = k + 1;
    }
    tn_tl = 0;
    return 0;
}

fn tn_nib(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    return c - 48;
}

// Token i as hex bytes into dst; returns the length ("-" is empty).
fn tn_hex(i: u64, dst: u64) -> u64 {
    tn_tok(i);
    if tn_tl == 1 && load8(tn_ts) == 45 {
        return 0;
    }
    let k = 0;
    while k < tn_tl / 2 fuel 4194304 {
        store8(dst + k, tn_nib(load8(tn_ts + 2 * k)) * 16 + tn_nib(load8(tn_ts + 2 * k + 1)));
        k = k + 1;
    }
    return tn_tl / 2;
}

fn tn_num(i: u64) -> u64 {
    tn_tok(i);
    let v = 0;
    let k = 0;
    while k < tn_tl fuel 32 {
        v = v * 10 + load8(tn_ts + k) - 48;
        k = k + 1;
    }
    return v;
}

fn tn_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4194304 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// --- A: fixed.txt -------------------------------------------------------------

var tn_sake: [u8; 8] = "# SAKE";

fn tn_starts(lit: u64, n: u64) -> u64 {
    if tn_e - tn_p < n {
        return 0;
    }
    return tn_eq(tn_buf + tn_p, lit, n);
}

fn tn_part_a() -> u64 {
    tn_load(bufaddr(tn_f1));
    let c = arena_alloc(NS_BYTES);
    let ns = arena_alloc(4096);
    let cs = arena_alloc(512);
    let ss = arena_alloc(128);
    let fs = arena_alloc(128);
    let ks = arena_alloc(128);
    let got = arena_alloc(64);
    let blocks = 0;
    let more = tn_line();
    while more == 1 fuel 100000 {
        if tn_starts(bufaddr(tn_sake), 6) == 0 {
            more = tn_line();
            continue;
        }
        // one block: N, f, then c/s/F/n lines until the next '#'
        tn_line();
        let sv = tn_num(1);
        let nsn = tn_hex(2, ns);
        let nc = 0;
        let nsum = 0;
        let nf = 0;
        let nk = 0;
        let cv = 0;
        more = tn_line();
        while more == 1 && tn_c0() != 35 fuel 100 {
            let t = tn_c0();
            if t == 99 {
                tn_tok(1);
                if tn_tl == 2 {
                    // a mode packet ([1]) commit: not data
                    if nc == 7 {
                        cv = 1;
                    }
                } else {
                    tn_hex(1, cs + 32 * nc);
                    nc = nc + 1;
                }
            }
            if t == 115 {
                tn_hex(1, ss + 32 * nsum);
                nsum = nsum + 1;
            }
            if t == 70 {
                tn_hex(2, fs + 32 * nf);
                nf = nf + 1;
            }
            if t == 110 {
                tn_hex(3, ks + 32 * nk);
                nk = nk + 1;
            }
            more = tn_line();
        }
        tn_check(nc == 7 && nsum == 2 && nf == 2 && nk == 2, 100 + blocks);
        // the commits in order: V1 td pkl pkd epkd tl epkl ss; V0 td pkl epkd pkd tl epkl ss
        let td = mem_get_be64(cs);
        let pkl = cs + 32;
        let pkd = cs + 64;
        let epkd = cs + 96;
        if sv == 0 {
            epkd = cs + 64;
            pkd = cs + 96;
        }
        let tl = mem_get_be64(cs + 128);
        store64(c + NS_SV, sv);
        store64(c + NS_CV, cv);
        ns_ks_start(c, ns, nsn);
        ns_ks_syn(c, td, pkl, pkd, epkd);
        tn_check(tn_eq(c + NS_SUM, ss, 32), 110 + blocks);
        ns_ks_syn_post(c, pkd);
        ns_ks_synack(c, tl, cs + 160);
        tn_check(tn_eq(c + NS_SUM, ss + 32, 32), 120 + blocks);
        ns_ks_secret(c, cs + 192, got, got + 32);
        tn_check(tn_eq(got, fs, 64), 130 + blocks);
        ns_ks_cups(c, got, got + 32);
        tn_check(tn_eq(got, ks, 64), 140 + blocks);
        blocks = blocks + 1;
    }
    tn_check(blocks == 4, 150);
    return 0;
}

// --- B: commonware golden vectors ---------------------------------------------

var tn_dk: u64;
var tn_lk: u64;

fn tn_part_b() -> u64 {
    tn_load(bufaddr(tn_f2));
    let cd = arena_alloc(NS_BYTES);
    let cl = arena_alloc(NS_BYTES);
    let dsk = arena_alloc(32);
    let lsk = arena_alloc(32);
    let ns = arena_alloc(4096);
    let ed = arena_alloc(32);
    let el = arena_alloc(32);
    let fr = arena_alloc(8192);
    let msg = arena_alloc(8192);
    let rec = arena_alloc(8192);
    let out = arena_alloc(8192);
    let syn = arena_alloc(256);
    let fsyn = arena_alloc(256);
    let ack = arena_alloc(64);
    let cases = 0;
    let recs = 0;
    let nsn = 0;
    let sv = 0;
    let cv = 0;
    let td = 0;
    let tl = 0;
    let nd = 0;
    let ok = 0;
    let dsyn = arena_alloc(256);
    let dack = arena_alloc(64);
    let dpre = arena_alloc(64);
    while tn_line() == 1 fuel 100000 {
        let t = tn_c0();
        if t == 86 {
            sv = tn_num(1);
            cv = tn_num(2);
            nd = 0;
        }
        if t == 75 {
            tn_hex(1, dsk);
            tn_hex(2, lsk);
        }
        if t == 78 {
            nsn = tn_hex(1, ns);
        }
        if t == 84 {
            td = tn_num(1);
            tl = tn_num(2);
        }
        if t == 69 {
            tn_hex(1, ed);
            tn_hex(2, el);
            ns_init(cd, sv, cv, dsk, td, tl, tl + 1, ed);
            ns_init(cl, sv, cv, lsk, tl, td, td + 1, el);
        }
        if t == 68 {
            let n = tn_hex(1, fr);
            if nd == 0 {
                // prelude: the dialer's public key
                let k = ns_frame_s(out, 8192, cd + NS_PK, 32);
                tn_check(k == n && tn_eq(out, fr, n), 200 + cases);
                ns_copy(dpre, fr, n);
            }
            if nd == 1 {
                let k = ns_dial_start(cd, ns, nsn, cl + NS_PK, syn);
                let m = ns_frame_s(fsyn, 256, syn, k);
                tn_check(m == n && tn_eq(fsyn, fr, n), 210 + cases);
                ns_copy(dsyn, fr, n);
            }
            if nd == 2 {
                ns_copy(dack, fr, n);
            }
            nd = nd + 1;
        }
        if t == 76 {
            let n = tn_hex(1, fr);
            // listener: prelude, Syn -> SynAck
            let o = ns_unframe(dpre, 33, 32);
            tn_check(o == 1 && tn_eq(dpre + 1, cd + NS_PK, 32), 220 + cases);
            o = ns_unframe(dsyn, 1 + NS_SYN, NS_SYN);
            tn_check(o == 1, 230 + cases);
            let r = ns_listen_start(cl, ns, nsn, dpre + 1, dsyn + 1, syn);
            tn_check(r == 0, 240 + cases);
            let m = ns_frame_s(fsyn, 256, syn, NS_SYNACK);
            tn_check(m == n && tn_eq(fsyn, fr, n), 250 + cases);
            // dialer: SynAck -> Ack
            o = ns_unframe(fr, n, NS_SYNACK);
            tn_check(o == 2, 260 + cases);
            r = ns_dial_end(cd, fr + o, ack);
            tn_check(r == 0, 270 + cases);
            m = ns_frame_s(fsyn, 256, ack, NS_ACK);
            tn_check(m == 33 && tn_eq(fsyn, dack, 33), 280 + cases);
            // listener: Ack
            r = ns_listen_end(cl, dack + 1);
            tn_check(r == 0, 290 + cases);
            cases = cases + 1;
        }
        if t == 100 || t == 108 {
            let mn = tn_hex(1, msg);
            let rn = tn_hex(2, rec);
            let s = cd;
            let d = cl;
            if t == 108 {
                s = cl;
                d = cd;
            }
            let k = ns_seal(s, msg, mn, out);
            tn_check(k == rn && tn_eq(out, rec, rn), 300 + recs);
            let p = ns_open(d, rec, rn, out);
            tn_check(p == mn && tn_eq(out, msg, mn), 400 + recs);
            recs = recs + 1;
        }
    }
    tn_check(cases == 4 && recs == 24, 299);
    return 0;
}

// --- C: tl against tl ----------------------------------------------------------

var tn_cd: u64;
var tn_cl: u64;
var tn_ns: [u8; 16] = "TEMPO_P2P";
var tn_syn: u64;
var tn_sa: u64;
var tn_ack: u64;

fn tn_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 37 + i * 11 + 5) & 255);
        i = i + 1;
    }
    return 0;
}

var tn_ka: u64;
var tn_kb: u64;
var tn_ea: u64;
var tn_eb: u64;

// A fresh pair; returns the first failing step's code (0 when both finished):
// 10 + listen_start's code, 20 + dial_end's, 30 + listen_end's.
fn tn_pair(svd: u64, cvd: u64, svl: u64, cvl: u64, td: u64, lo_d: u64, hi_d: u64, tl: u64, lo_l: u64, hi_l: u64, tamper: u64) -> u64 {
    ns_init(tn_cd, svd, cvd, tn_ka, td, lo_d, hi_d, tn_ea);
    ns_init(tn_cl, svl, cvl, tn_kb, tl, lo_l, hi_l, tn_eb);
    ns_dial_start(tn_cd, bufaddr(tn_ns), 9, tn_cl + NS_PK, tn_syn);
    if tamper == 1 {
        store8(tn_syn + 50, load8(tn_syn + 50) ^ 1);
    }
    let r = ns_listen_start(tn_cl, bufaddr(tn_ns), 9, tn_cd + NS_PK, tn_syn, tn_sa);
    if r != 0 {
        return 10 + r;
    }
    if tamper == 2 {
        store8(tn_sa + 60, load8(tn_sa + 60) ^ 1);
    }
    if tamper == 3 {
        store8(tn_sa + 110, load8(tn_sa + 110) ^ 1);
    }
    r = ns_dial_end(tn_cd, tn_sa, tn_ack);
    if r != 0 {
        return 20 + r;
    }
    if tamper == 4 {
        store8(tn_ack + 3, load8(tn_ack + 3) ^ 128);
    }
    r = ns_listen_end(tn_cl, tn_ack);
    if r != 0 {
        return 30 + r;
    }
    return 0;
}

var tn_hello: [u8; 16] = "hello tempo";

// 1 when a message goes each way.
fn tn_roundtrip(buf: u64, out: u64) -> u64 {
    let k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
    let p = ns_open(tn_cl, buf, k, out);
    if p != 11 || tn_eq(out, bufaddr(tn_hello), 11) == 0 {
        return 0;
    }
    k = ns_seal(tn_cl, bufaddr(tn_hello), 5, buf);
    p = ns_open(tn_cd, buf, k, out);
    return p == 5 && tn_eq(out, bufaddr(tn_hello), 5);
}

fn tn_part_c() -> u64 {
    tn_cd = arena_alloc(NS_BYTES);
    tn_cl = arena_alloc(NS_BYTES);
    tn_syn = arena_alloc(256);
    tn_sa = arena_alloc(256);
    tn_ack = arena_alloc(64);
    tn_ka = arena_alloc(32);
    tn_kb = arena_alloc(32);
    tn_ea = arena_alloc(32);
    tn_eb = arena_alloc(32);
    tn_key(tn_ka, 1);
    tn_key(tn_kb, 2);
    tn_key(tn_ea, 3);
    tn_key(tn_eb, 4);
    let buf = arena_alloc(4096);
    let out = arena_alloc(4096);
    let T = 1762000000000;
    let i = 0;
    while i < 16 fuel 16 {
        let svd = i & 1;
        let cvd = (i >> 1) & 1;
        let svl = (i >> 2) & 1;
        let cvl = (i >> 3) & 1;
        let r = tn_pair(svd, cvd, svl, cvl, T, T, T + 5000, T + 3, T - 10000, T + 5000, 0);
        if svd != svl {
            tn_check(r == 10 + NS_E_SIG, 500 + i);
        } else {
            tn_check(r == 0, 520 + i);
            if cvd == cvl {
                tn_check(tn_roundtrip(buf, out), 540 + i);
            } else {
                let k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
                tn_check(ns_open(tn_cl, buf, k, out) == NS_FAIL, 560 + i);
            }
        }
        i = i + 1;
    }
    // timestamps: the listener's window excludes the dialer's time, then the reverse
    tn_check(tn_pair(0, 0, 0, 0, T, T, T + 5000, T + 3, T + 1, T + 5000, 0) == 10 + NS_E_TIME, 600);
    tn_check(tn_pair(0, 0, 0, 0, T, T + 4, T + 5000, T + 3, T - 10000, T + 5000, 0) == 20 + NS_E_TIME, 601);
    tn_check(tn_pair(0, 0, 0, 0, T, T, T + 3, T + 3, T - 10000, T + 5000, 0) == 20 + NS_E_TIME, 602);
    // forged Syn signature, forged SynAck signature, wrong confirmations
    tn_check(tn_pair(0, 0, 0, 0, T, T, T + 5000, T + 3, T - 10000, T + 5000, 1) == 10 + NS_E_SIG, 603);
    tn_check(tn_pair(1, 1, 1, 1, T, T, T + 5000, T + 3, T - 10000, T + 5000, 2) == 20 + NS_E_SIG, 604);
    tn_check(tn_pair(0, 0, 0, 0, T, T, T + 5000, T + 3, T - 10000, T + 5000, 3) == 20 + NS_E_CONF, 605);
    tn_check(tn_pair(1, 0, 1, 0, T, T, T + 5000, T + 3, T - 10000, T + 5000, 4) == 30 + NS_E_CONF, 606);
    // the wrong listener identity: the dialer expects key b, a third key answers
    ns_init(tn_cd, 0, 0, tn_ka, T, T, T + 5000, tn_ea);
    ns_init(tn_cl, 0, 0, tn_ka, T + 3, T - 10000, T + 5000, tn_eb);
    let third = arena_alloc(NS_BYTES);
    ns_init(third, 0, 0, tn_kb, T, T, T + 5000, tn_ea);
    ns_dial_start(tn_cd, bufaddr(tn_ns), 9, third + NS_PK, tn_syn);
    tn_check(ns_listen_start(tn_cl, bufaddr(tn_ns), 9, tn_cd + NS_PK, tn_syn, tn_sa) == NS_E_SIG, 607);
    // a low-order ephemeral key (u = 0 and u = 1) in the Syn
    ns_init(tn_cd, 1, 1, tn_ka, T, T, T + 5000, tn_ea);
    ns_init(tn_cl, 1, 1, tn_kb, T + 3, T - 10000, T + 5000, tn_eb);
    ns_dial_start(tn_cd, bufaddr(tn_ns), 9, tn_cl + NS_PK, tn_syn);
    // re-sign a Syn with epk = 0 (as a malicious dialer would)
    let z = 0;
    while z < 32 fuel 32 {
        store8(tn_cd + NS_EPK + z, 0);
        z = z + 1;
    }
    ns_dial_start(tn_cd, bufaddr(tn_ns), 9, tn_cl + NS_PK, tn_syn);
    tn_check(ns_listen_start(tn_cl, bufaddr(tn_ns), 9, tn_cd + NS_PK, tn_syn, tn_sa) == NS_E_EPK, 608);
    // records: tamper, replay, truncate, wrong length prefix; V0 and V1
    let cvv = 0;
    while cvv < 2 fuel 2 {
        tn_check(tn_pair(0, cvv, 0, cvv, T, T, T + 5000, T + 3, T - 10000, T + 5000, 0) == 0, 610 + cvv);
        let k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
        store8(buf + k - 1, load8(buf + k - 1) ^ 1);
        tn_check(ns_open(tn_cl, buf, k, out) == NS_FAIL, 612 + cvv);
        // dead after a failure: even a valid next record fails
        k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
        tn_check(ns_open(tn_cl, buf, k, out) == NS_FAIL, 614 + cvv);
        tn_pair(0, cvv, 0, cvv, T, T, T + 5000, T + 3, T - 10000, T + 5000, 0);
        k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
        tn_check(ns_open(tn_cl, buf, k, out) == 11, 616 + cvv);
        tn_check(ns_open(tn_cl, buf, k, out) == NS_FAIL, 618 + cvv);
        tn_pair(0, cvv, 0, cvv, T, T, T + 5000, T + 3, T - 10000, T + 5000, 0);
        k = ns_seal(tn_cd, bufaddr(tn_hello), 11, buf);
        tn_check(ns_open(tn_cl, buf, k - 1, out) == NS_FAIL, 620 + cvv);
        cvv = cvv + 1;
    }
    // a 70000-byte message (3-byte V0 prefix)
    tn_pair(0, 0, 0, 0, T, T, T + 5000, T + 3, T - 10000, T + 5000, 0);
    let big = arena_alloc(70000);
    let bigr = arena_alloc(70100);
    let bigo = arena_alloc(70000);
    let q = 0;
    while q < 70000 fuel 70000 {
        store8(big + q, (q * 7) & 255);
        q = q + 1;
    }
    let k = ns_seal(tn_cd, big, 70000, bigr);
    tn_check(k == 3 + 70016, 630);
    tn_check(ns_open(tn_cl, bigr, k, bigo) == 70000 && tn_eq(big, bigo, 70000), 631);
    // frames: non-canonical varint, wrong length, trailing bytes
    store8(buf, 160);
    store8(buf + 1, 0);
    tn_check(ns_unframe(buf, 2, 32) == NS_FAIL, 640);
    ns_frame_s(buf, 4096, tn_sa, 31);
    tn_check(ns_unframe(buf, 32, 32) == NS_FAIL, 641);
    ns_frame_s(buf, 4096, tn_sa, 32);
    tn_check(ns_unframe(buf, 34, 32) == NS_FAIL, 642);
    tn_check(ns_unframe(buf, 33, 32) == 1, 643);
    ns_frame_s(buf, 4096, tn_sa, 136);
    tn_check(load8(buf) == 136 && load8(buf + 1) == 1 && ns_unframe(buf, 138, 136) == 2, 644);
    return 0;
}

fn main() -> u64 {
    tn_part_a();
    tn_part_b();
    tn_part_c();
    tn_puts(bufaddr(tn_lab));
    put(' ');
    put_num(tn_pass);
    put('/');
    put_num(tn_pass + tn_fail);
    put('\n');
    flush();
    if tn_fail != 0 {
        return 1;
    }
    return 0;
}
@legacy;
